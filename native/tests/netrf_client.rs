//! NetRF client tests against a stand-in device on localhost, so the UDP protocol is exercised with
//! no hardware (as NetRF's own `tools/netrf_test.py` exercises a real device). Covers the control
//! handshake, rejection of a non-NetRF peer, and an in-order IQ stream with drop/shortfall counting.

use std::net::{SocketAddr, UdpSocket};
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, Instant};

use kat_rx::netrf::{NetRf, IQ_HEADER};

const PROTO: [u8; 3] = [b'N', b'R', 0x01];

/// A minimal NetRF device: answers control, and once told to stream (`M` mode 1) sends `NRD1`
/// packets whose body is a byte ramp from the sequence number, so continuity and drops are checkable.
fn spawn_fake(banner: &'static [u8]) -> (SocketAddr, mpsc::Sender<()>) {
    let sock = UdpSocket::bind("127.0.0.1:0").unwrap();
    sock.set_read_timeout(Some(Duration::from_millis(20))).unwrap();
    let addr = sock.local_addr().unwrap();
    let (stop_tx, stop_rx) = mpsc::channel::<()>();
    thread::spawn(move || {
        let mut buf = [0u8; 2048];
        let mut streaming: Option<(SocketAddr, u16, u32)> = None;
        loop {
            if stop_rx.try_recv().is_ok() {
                return;
            }
            if let Ok((n, from)) = sock.recv_from(&mut buf) {
                if n >= 4 && buf[0..3] == PROTO {
                    let cmd = buf[3];
                    let reply = |body: &[u8]| {
                        let mut p = vec![b'N', b'R', 0x01, cmd | 0x80];
                        p.extend_from_slice(body);
                        let _ = sock.send_to(&p, from);
                    };
                    match cmd {
                        b'H' => reply(banner),
                        b'F' | b'R' | b'W' | b'L' | b'V' | b'A' | b'B' => reply(&[1]),
                        b'M' => {
                            let mode = buf[4];
                            let port = u16::from_be_bytes([buf[5], buf[6]]);
                            let payload = u16::from_be_bytes([buf[7], buf[8]]);
                            streaming = (mode == 1).then_some((SocketAddr::new(from.ip(), port), payload, 0));
                            reply(&[mode]);
                        }
                        _ => {}
                    }
                }
            }
            if let Some((host, payload, seq)) = streaming {
                for k in 0..4u32 {
                    let s = seq + k;
                    let mut p = Vec::with_capacity(IQ_HEADER + payload as usize);
                    p.extend_from_slice(b"NRD1");
                    p.extend_from_slice(&s.to_be_bytes());
                    p.extend_from_slice(&7u32.to_be_bytes()); // shortfalls
                    for i in 0..payload {
                        p.push((s as u8).wrapping_add(i as u8));
                    }
                    let _ = sock.send_to(&p, host);
                }
                streaming = Some((host, payload, seq + 4));
                thread::sleep(Duration::from_millis(5));
            }
        }
    });
    (addr, stop_tx)
}

#[test]
fn control_handshake_and_configure() {
    let (addr, stop) = spawn_fake(b"NetRF stand-in v1");
    let net = NetRf::open_addr(addr).expect("open");
    assert!(net.hello().unwrap().starts_with("NetRF"));
    net.set_frequency(433_920_000).unwrap();
    net.set_sample_rate(2_000_000).unwrap();
    net.configure(315_000_000, 2_000_000, 32, 30, true).unwrap();
    let _ = stop.send(());
}

#[test]
fn rejects_a_non_netrf_banner() {
    let (addr, stop) = spawn_fake(b"totally not a radio");
    assert!(NetRf::open_addr(addr).is_err(), "a peer that does not say NetRF must be refused");
    let _ = stop.send(());
}

#[test]
fn streams_iq_in_order_with_shortfalls() {
    let (addr, stop) = spawn_fake(b"NetRF stand-in v1");
    let mut net = NetRf::open_addr(addr).expect("open");
    net.start_rx().unwrap();
    let mut buf = vec![0u8; 2048];
    let mut got = 0;
    let mut ramp_ok = true;
    let deadline = Instant::now() + Duration::from_secs(3);
    while got < 8 && Instant::now() < deadline {
        if let Some(iq) = net.read_packet(&mut buf).unwrap() {
            for (i, &b) in iq.iter().enumerate() {
                if b as u8 != (iq[0] as u8).wrapping_add(i as u8) {
                    ramp_ok = false;
                }
            }
            got += 1;
        }
    }
    net.stop_rx().unwrap();
    let _ = stop.send(());
    assert!(got >= 8, "received only {got} IQ packets");
    assert!(ramp_ok, "IQ body ramp mismatch");
    assert_eq!(net.radio_shortfalls, 7);
}
