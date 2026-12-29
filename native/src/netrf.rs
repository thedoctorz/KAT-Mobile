//! NetRF client: a HackRF running RocketGod's NetRF firmware
//! (<https://github.com/RocketGod-git/netrf-hackrf>) presents itself to the phone as a USB Ethernet
//! (CDC-NCM) adapter, so an iPhone — which cannot drive a USB radio directly — reaches it over plain
//! UDP. This is the receive path KAT Mobile uses on iOS, in place of the Android USB layer
//! (`HackRfUsb.kt`). Transmit is not part of NetRF; on iOS that goes through the Flipper over
//! Bluetooth ([crate::mobile_ble]).
//!
//! Protocol (reverse-engineered from `firmware/hackrf_usb/netrf_net.c` and the `tools/netrf_*.py`
//! clients), all integers big-endian, UDP port 7700 at 10.77.0.1:
//!
//! - Control: request `"NR" 0x01 <cmd> <body>`, reply `"NR" 0x01 (<cmd>|0x80) <body>`.
//!   `H` hello (banner), `F` u64 freq Hz, `R` u32 rate + u32 divider, `W` u32 filter Hz,
//!   `L`/`V`/`A`/`B` u8 (LNA dB, VGA dB, amp 0/1, bias tee 0/1), `M` u8 mode (0 off, 1 rx) + u16
//!   dst_port + u16 payload, `T` stats, `X` stop test stream.
//! - IQ stream (device → host `dst_port`): `"NRD1"` + u32 seq + u32 shortfalls + raw interleaved
//!   8-bit signed IQ — exactly [`IqFormat::Cs8`], the HackRF's native format and KAT's default, so it
//!   feeds the existing receive pipeline with no conversion.
//!
//! The client owns two UDP sockets: one for control (short timeout, request/reply) and one bound to
//! an ephemeral port for the inbound IQ stream.

use std::io::{self, ErrorKind};
use std::net::{Ipv4Addr, SocketAddr, SocketAddrV4, UdpSocket};
use std::time::Duration;

use crate::mobile_rx::{ReceiveOutput, ReceiveSession};
use crate::radio::dsp::IqFormat;

/// The NetRF firmware's fixed address and control port.
pub const DEVICE_IP: Ipv4Addr = Ipv4Addr::new(10, 77, 0, 1);
pub const CONTROL_PORT: u16 = 7700;
/// Bytes of header before the IQ in an `NRD1` packet: tag(4) + seq(4) + shortfalls(4).
pub const IQ_HEADER: usize = 12;
/// Payload bytes per IQ packet we ask the device for (fits one standard Ethernet frame; the firmware
/// clamps to 64..=1400 and rounds down to an even number so a sample is never split).
pub const DEFAULT_PAYLOAD: u16 = 1400;

const PROTO: [u8; 3] = [b'N', b'R', 0x01];

/// A NetRF radio reached over UDP.
pub struct NetRf {
    ctrl: UdpSocket,
    data: UdpSocket,
    device: SocketAddr,
    data_port: u16,
    payload: u16,
    /// Next expected stream sequence number, for drop counting.
    expect_seq: Option<u32>,
    pub dropped_packets: u64,
    pub radio_shortfalls: u32,
}

impl NetRf {
    /// Open a control channel to the NetRF device at `device_ip` and confirm it answers `H`. A short
    /// control timeout keeps a missing or wrong device from blocking the UI.
    pub fn open(device_ip: Ipv4Addr) -> io::Result<Self> {
        Self::open_addr(SocketAddr::from((device_ip, CONTROL_PORT)))
    }

    /// As [`open`], but to an explicit address — the tests point this at a stand-in device on
    /// localhost.
    pub fn open_addr(device: SocketAddr) -> io::Result<Self> {
        let ctrl = UdpSocket::bind(SocketAddr::from((Ipv4Addr::UNSPECIFIED, 0)))?;
        ctrl.set_read_timeout(Some(Duration::from_millis(1000)))?;
        let data = UdpSocket::bind(SocketAddr::from((Ipv4Addr::UNSPECIFIED, 0)))?;
        data.set_read_timeout(Some(Duration::from_millis(500)))?;
        let data_port = match data.local_addr()? {
            SocketAddr::V4(a) => a.port(),
            SocketAddr::V6(a) => a.port(),
        };
        let net = Self {
            ctrl,
            data,
            device,
            data_port,
            payload: DEFAULT_PAYLOAD,
            expect_seq: None,
            dropped_packets: 0,
            radio_shortfalls: 0,
        };
        let banner = net.hello()?;
        if !banner.starts_with("NetRF") {
            return Err(io::Error::new(ErrorKind::InvalidData, format!("not a NetRF device: {banner:?}")));
        }
        Ok(net)
    }

    /// One control request/reply. Retries a few times, since the control exchange is on an unreliable
    /// datagram socket. Returns the reply body (after the 4-byte header).
    fn request(&self, cmd: u8, body: &[u8]) -> io::Result<Vec<u8>> {
        let mut packet = Vec::with_capacity(4 + body.len());
        packet.extend_from_slice(&PROTO);
        packet.push(cmd);
        packet.extend_from_slice(body);
        let mut buf = [0u8; 2048];
        let mut last_err = io::Error::new(ErrorKind::TimedOut, "no reply");
        for _ in 0..4 {
            self.ctrl.send_to(&packet, self.device)?;
            match self.ctrl.recv_from(&mut buf) {
                Ok((n, _)) if n >= 4 && buf[0..3] == PROTO && buf[3] == cmd | 0x80 => return Ok(buf[4..n].to_vec()),
                Ok(_) => continue, // stray / mismatched datagram; try again
                Err(e) if e.kind() == ErrorKind::TimedOut || e.kind() == ErrorKind::WouldBlock => {
                    last_err = e;
                    continue;
                }
                Err(e) => return Err(e),
            }
        }
        Err(last_err)
    }

    /// A control request whose reply is a single radio status byte (1 = OK). Maps any other value to
    /// an error so a rejected tune or gain is visible.
    fn request_status(&self, cmd: u8, body: &[u8]) -> io::Result<()> {
        let reply = self.request(cmd, body)?;
        match reply.first() {
            Some(1) => Ok(()),
            Some(code) => Err(io::Error::new(ErrorKind::Other, format!("NetRF command {} rejected (status {code})", cmd as char))),
            None => Err(io::Error::new(ErrorKind::InvalidData, format!("NetRF command {} gave no status", cmd as char))),
        }
    }

    pub fn hello(&self) -> io::Result<String> {
        Ok(String::from_utf8_lossy(&self.request(b'H', &[])?).into_owned())
    }

    pub fn set_frequency(&self, hz: u64) -> io::Result<()> {
        self.request_status(b'F', &hz.to_be_bytes())
    }

    /// Sample rate as the firmware's fractional pair (rate = freq_hz / divider); KAT uses an integer
    /// rate, so divider is 1.
    pub fn set_sample_rate(&self, hz: u32) -> io::Result<()> {
        let mut body = [0u8; 8];
        body[0..4].copy_from_slice(&hz.to_be_bytes());
        body[4..8].copy_from_slice(&1u32.to_be_bytes());
        self.request_status(b'R', &body)
    }

    pub fn set_filter_bandwidth(&self, hz: u32) -> io::Result<()> {
        self.request_status(b'W', &hz.to_be_bytes())
    }

    pub fn set_lna_gain(&self, db: u8) -> io::Result<()> {
        self.request_status(b'L', &[db])
    }

    pub fn set_vga_gain(&self, db: u8) -> io::Result<()> {
        self.request_status(b'V', &[db])
    }

    pub fn set_amp(&self, on: bool) -> io::Result<()> {
        self.request_status(b'A', &[on as u8])
    }

    pub fn set_bias_tee(&self, on: bool) -> io::Result<()> {
        self.request_status(b'B', &[on as u8])
    }

    /// Start (`mode` = 1) or stop (0) the IQ stream to our data port. On start the device echoes the
    /// mode byte.
    fn set_mode(&self, mode: u8) -> io::Result<()> {
        let mut body = Vec::with_capacity(5);
        body.push(mode);
        body.extend_from_slice(&self.data_port.to_be_bytes());
        body.extend_from_slice(&self.payload.to_be_bytes());
        self.request(b'M', &body)?;
        Ok(())
    }

    /// Begin streaming IQ. Call after [`configure`]/[`set_frequency`].
    pub fn start_rx(&mut self) -> io::Result<()> {
        self.expect_seq = None;
        self.set_mode(1)
    }

    pub fn stop_rx(&mut self) -> io::Result<()> {
        self.set_mode(0)
    }

    /// Apply the common receive settings in one call (frequency, rate, filter, gains), as the Android
    /// `SdrUsb.configure` does.
    pub fn configure(&self, frequency_hz: u64, sample_rate_hz: u32, lna_db: u8, vga_db: u8, amp: bool) -> io::Result<()> {
        self.set_frequency(frequency_hz)?;
        self.set_sample_rate(sample_rate_hz)?;
        // A baseband filter at ~0.75× the rate, as libhackrf's default and NetRF's own test client.
        self.set_filter_bandwidth((sample_rate_hz as f64 * 0.75) as u32)?;
        self.set_lna_gain(lna_db)?;
        self.set_vga_gain(vga_db)?;
        self.set_amp(amp)?;
        Ok(())
    }

    /// Receive one IQ datagram, if one arrives before the data socket's timeout. Returns the raw
    /// 8-bit-signed IQ body (without the 12-byte header), or `Ok(None)` on timeout. Updates the drop
    /// and radio-shortfall counters.
    pub fn read_packet<'b>(&mut self, buf: &'b mut [u8]) -> io::Result<Option<&'b [u8]>> {
        match self.data.recv_from(buf) {
            Ok((n, _)) => {
                if n < IQ_HEADER || &buf[0..4] != b"NRD1" {
                    return Ok(None); // not an IQ packet (e.g. a stale NRD0 test datagram)
                }
                let seq = u32::from_be_bytes([buf[4], buf[5], buf[6], buf[7]]);
                self.radio_shortfalls = u32::from_be_bytes([buf[8], buf[9], buf[10], buf[11]]);
                if let Some(expected) = self.expect_seq {
                    if seq > expected {
                        self.dropped_packets += u64::from(seq - expected);
                    }
                }
                self.expect_seq = Some(seq.wrapping_add(1));
                Ok(Some(&buf[IQ_HEADER..n]))
            }
            Err(e) if e.kind() == ErrorKind::TimedOut || e.kind() == ErrorKind::WouldBlock => Ok(None),
            Err(e) => Err(e),
        }
    }
}

/// A NetRF HackRF wired to KAT's receive pipeline: reads IQ datagrams and feeds the unmodified
/// desktop-KAT DSP, so burst detection and slicing happen in Rust exactly as on Android. The iOS app
/// drives [`poll`] on a background thread and renders what it returns.
pub struct NetRfReceiver {
    net: NetRf,
    rx: ReceiveSession,
    sample_rate: u32,
    frequency: u32,
}

impl NetRfReceiver {
    /// Open, configure and start a receiver. `sample_rate` is the HackRF rate (NetRF streams
    /// [`IqFormat::Cs8`]); `lna_db`/`vga_db` are the HackRF's RX gains; `amp` the front-end amplifier.
    pub fn start(
        device_ip: Ipv4Addr,
        frequency_hz: u32,
        sample_rate: u32,
        lna_db: u8,
        vga_db: u8,
        amp: bool,
    ) -> io::Result<Self> {
        let mut net = NetRf::open(device_ip)?;
        net.configure(u64::from(frequency_hz), sample_rate, lna_db, vga_db, amp)?;
        let rx = ReceiveSession::with_format(sample_rate, frequency_hz, 0.0, IqFormat::Cs8);
        net.start_rx()?;
        Ok(Self { net, rx, sample_rate, frequency: frequency_hz })
    }

    pub fn frequency(&self) -> u32 {
        self.frequency
    }

    /// Retune without tearing down the stream (as `SdrUsb.tune`): stop, set frequency, reset the
    /// pipeline for the new centre, restart.
    pub fn tune(&mut self, frequency_hz: u32) -> io::Result<()> {
        self.net.stop_rx()?;
        self.net.set_frequency(u64::from(frequency_hz))?;
        self.frequency = frequency_hz;
        self.rx = ReceiveSession::with_format(self.sample_rate, frequency_hz, 0.0, IqFormat::Cs8);
        self.net.start_rx()
    }

    /// Drain the IQ packets waiting now (up to `max_packets`, so one call is bounded) through the DSP
    /// and return what the pipeline produced: whether a signal is present, the power level, and any
    /// bursts cut out. The caller loops this; bursts are then run through [`crate::mobile_tx::decode`]
    /// for protocol identity.
    pub fn poll(&mut self, max_packets: usize) -> io::Result<ReceiveOutput> {
        let mut buf = vec![0u8; usize::from(DEFAULT_PAYLOAD) + IQ_HEADER + 64];
        let mut last = ReceiveOutput { active: false, power_db: -100.0, bursts: Vec::new() };
        let mut any = false;
        for _ in 0..max_packets {
            match self.net.read_packet(&mut buf)? {
                Some(iq) => {
                    // NRD1 carries signed 8-bit IQ; the pipeline reads it as Cs8.
                    let bytes: Vec<u8> = iq.iter().map(|&b| b as u8).collect();
                    let out = self.rx.process(&bytes);
                    last.active = out.active;
                    last.power_db = out.power_db;
                    last.bursts.extend(out.bursts);
                    any = true;
                }
                None => break,
            }
        }
        let _ = any;
        Ok(last)
    }

    pub fn dropped_packets(&self) -> u64 {
        self.net.dropped_packets
    }

    pub fn radio_shortfalls(&self) -> u32 {
        self.net.radio_shortfalls
    }
}

impl Drop for NetRfReceiver {
    fn drop(&mut self) {
        let _ = self.net.stop_rx();
    }
}
