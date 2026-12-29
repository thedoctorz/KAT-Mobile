//! C ABI for the KAT core, used by the iOS (Swift) app, in place of the Android JNI layer. Every
//! function is `extern "C"`, catches panics, and never unwinds across the FFI boundary. Strings
//! returned to the caller are heap `CString`s the caller must release with [`kat_string_free`]; byte
//! buffers with [`kat_bytes_free`]. Sessions are opaque handles opened and closed in pairs.
//!
//! The Swift side declares these in a bridging header and links `libkat_rx.a`. The JSON shapes match
//! the Android app's (the same `serde` types), so the two UIs stay in step.

use std::ffi::{c_char, CStr, CString};
use std::net::Ipv4Addr;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::ptr;

use crate::mobile_ble::{ble_rx_preset, ble_transmission, rx_preset_is_fm, BleStream};
use crate::mobile_tx::{decode as tx_decode, export_preset, key_search, plan, tx_actions, tx_iq, Decode, PresetRequest, TxRequest};
use crate::netrf::NetRfReceiver;

/// A heap byte buffer handed to the caller (IQ, encoded frames). Free with [`kat_bytes_free`].
#[repr(C)]
pub struct KatBytes {
    pub data: *mut u8,
    pub len: usize,
}

impl KatBytes {
    fn from_vec(mut v: Vec<u8>) -> Self {
        v.shrink_to_fit();
        let data = v.as_mut_ptr();
        let len = v.len();
        std::mem::forget(v);
        KatBytes { data, len }
    }

    fn empty() -> Self {
        KatBytes { data: ptr::null_mut(), len: 0 }
    }
}

fn to_c_string(s: String) -> *mut c_char {
    CString::new(s).unwrap_or_else(|_| CString::new("").unwrap()).into_raw()
}

/// Reads a borrowed C string into an owned `String`. `None` for a null or non-UTF-8 pointer.
unsafe fn from_c_string(p: *const c_char) -> Option<String> {
    if p.is_null() {
        return None;
    }
    CStr::from_ptr(p).to_str().ok().map(str::to_owned)
}

unsafe fn slice_i32<'a>(ptr: *const i32, len: usize) -> &'a [i32] {
    if ptr.is_null() || len == 0 {
        &[]
    } else {
        std::slice::from_raw_parts(ptr, len)
    }
}

/// Runs `f`, catching panics; returns a C string of its JSON/text result, or `fallback` on panic.
fn guard_string(f: impl FnOnce() -> String, fallback: &str) -> *mut c_char {
    let out = catch_unwind(AssertUnwindSafe(f)).unwrap_or_else(|_| fallback.to_string());
    to_c_string(out)
}

// ── memory ─────────────────────────────────────────────────────────────────────────────────────

/// Release a C string returned by this library.
#[no_mangle]
pub extern "C" fn kat_string_free(p: *mut c_char) {
    if !p.is_null() {
        unsafe { drop(CString::from_raw(p)) };
    }
}

/// Release a [`KatBytes`] buffer returned by this library.
#[no_mangle]
pub extern "C" fn kat_bytes_free(b: KatBytes) {
    if !b.data.is_null() && b.len != 0 {
        unsafe { drop(Vec::from_raw_parts(b.data, b.len, b.len)) };
    }
}

// ── core ───────────────────────────────────────────────────────────────────────────────────────

/// The kat-core version this build links.
#[no_mangle]
pub extern "C" fn kat_core_version() -> *mut c_char {
    to_c_string(env!("CARGO_PKG_VERSION").to_string())
}

/// Point the core at the app's key folder and load the user's recovered keys from it. Returns a
/// one-line status.
#[no_mangle]
pub extern "C" fn kat_set_config_dir(dir: *const c_char) -> *mut c_char {
    guard_string(
        || match unsafe { from_c_string(dir) } {
            Some(d) => crate::use_config_dir(std::path::PathBuf::from(d)),
            None => "No key folder given".to_string(),
        },
        "Could not load the key folder",
    )
}

/// The protocol catalog as a JSON array (same shape as the Android `nativeCatalog`).
#[no_mangle]
pub extern "C" fn kat_catalog() -> *mut c_char {
    guard_string(|| serde_json::to_string(&crate::catalog()).unwrap_or_else(|_| "[]".into()), "[]")
}

/// Identify and decode the protocols in a burst. `pulses` are signed µs durations (positive while
/// high). Returns a JSON array of decodes (same shape as the Android `nativeDecode`).
#[no_mangle]
pub extern "C" fn kat_decode(pulses: *const i32, len: usize, frequency: u64, fm: bool, receive_path: bool) -> *mut c_char {
    guard_string(
        || {
            let values = unsafe { slice_i32(pulses, len) };
            match tx_decode(values, frequency, fm, receive_path) {
                Ok(v) => serde_json::to_string(&v).unwrap_or_else(|_| "[]".into()),
                Err(_) => "[]".into(),
            }
        },
        "[]",
    )
}

/// What a capture can transmit (a `Decode` as JSON → a `TxActions` as JSON).
#[no_mangle]
pub extern "C" fn kat_tx_actions(decode_json: *const c_char) -> *mut c_char {
    guard_string(
        || {
            let text = unsafe { from_c_string(decode_json) }.unwrap_or_default();
            match serde_json::from_str::<Decode>(&text) {
                Ok(d) => serde_json::to_string(&tx_actions(&d)).unwrap_or_else(|_| "null".into()),
                Err(_) => "null".into(),
            }
        },
        "null",
    )
}

/// Plan one transmission (a `TxRequest` as JSON → `{ok, plan?, error?}` as JSON).
#[no_mangle]
pub extern "C" fn kat_tx_plan(request_json: *const c_char) -> *mut c_char {
    guard_string(
        || {
            let text = unsafe { from_c_string(request_json) }.unwrap_or_default();
            let result = serde_json::from_str::<TxRequest>(&text).map_err(|e| format!("Invalid request: {e}")).and_then(|req| plan(&req));
            match result {
                Ok(p) => serde_json::json!({ "ok": true, "plan": p }).to_string(),
                Err(e) => serde_json::json!({ "ok": false, "error": e }).to_string(),
            }
        },
        r#"{"ok":false,"error":"The encoder failed"}"#,
    )
}

/// The preset a saved file should carry for a capture (a `PresetRequest` as JSON → `PresetReply`
/// JSON, or "" to fall back to the app's own choice).
#[no_mangle]
pub extern "C" fn kat_export_preset(request_json: *const c_char) -> *mut c_char {
    guard_string(
        || {
            let text = unsafe { from_c_string(request_json) }.unwrap_or_default();
            match serde_json::from_str::<PresetRequest>(&text) {
                Ok(req) => serde_json::to_string(&export_preset(&req)).unwrap_or_default(),
                Err(_) => String::new(),
            }
        },
        "",
    )
}

/// PSA key search on a capture (a `Decode` as JSON → `KeySearchResult` JSON). Seconds of CPU work;
/// call off the UI thread.
#[no_mangle]
pub extern "C" fn kat_key_search(decode_json: *const c_char) -> *mut c_char {
    guard_string(
        || {
            let text = unsafe { from_c_string(decode_json) }.unwrap_or_default();
            match serde_json::from_str::<Decode>(&text).map_err(|e| e.to_string()).and_then(|d| key_search(&d)) {
                Ok(r) => serde_json::to_string(&r).unwrap_or_else(|_| "null".into()),
                Err(e) => serde_json::json!({ "result": "error", "error": e }).to_string(),
            }
        },
        r#"{"result":"error","error":"key search failed"}"#,
    )
}

/// Decode a KAT `.fob` file's text to a `Decode` as JSON (or "").
#[no_mangle]
pub extern "C" fn kat_fob_decode(text: *const c_char) -> *mut c_char {
    guard_string(
        || {
            let text = unsafe { from_c_string(text) }.unwrap_or_default();
            crate::mobile_tx::fob_decode(&text).map(|d| serde_json::to_string(&d).unwrap_or_default()).unwrap_or_default()
        },
        "",
    )
}

/// The HackRF transmit waveform for a plan's pulses: interleaved 8-bit I/Q at KAT's TX sample rate.
/// (On iOS this is used for the Flipper-over-Bluetooth path's own packing; a HackRF on NetRF is
/// receive-only.) Empty on error.
#[no_mangle]
pub extern "C" fn kat_tx_iq(pulses: *const i32, len: usize, fsk: bool, deviation_hz: f64) -> KatBytes {
    catch_unwind(AssertUnwindSafe(|| {
        let values = unsafe { slice_i32(pulses, len) };
        match tx_iq(values, fsk, deviation_hz) {
            Ok(bytes) => KatBytes::from_vec(bytes),
            Err(_) => KatBytes::empty(),
        }
    }))
    .unwrap_or_else(|_| KatBytes::empty())
}

// ── Flipper over Bluetooth (CoreBluetooth on the Swift side) ─────────────────────────────────────

/// A `BleTransmission` as JSON for the KAT Pocket Remote (the `Y`/`Z` packets), or `{"error": …}`.
#[no_mangle]
pub extern "C" fn kat_ble_transmission(pulses: *const i32, len: usize, frequency: u32, fsk: bool, deviation_hz: f64) -> *mut c_char {
    guard_string(
        || {
            let values = unsafe { slice_i32(pulses, len) };
            match ble_transmission(values, frequency, fsk.then_some(deviation_hz)) {
                Ok(t) => serde_json::json!({
                    "uploads": t.uploads.iter().map(|u| hex(u)).collect::<Vec<_>>(),
                    "play": hex(&t.play), "air_us": t.air_us, "words": t.words,
                })
                .to_string(),
                Err(e) => serde_json::json!({ "error": e }).to_string(),
            }
        },
        r#"{"error":"transmission packing failed"}"#,
    )
}

/// A receiver's `C` preset packet for the Remote: `{"packet": hex, "fm": bool}` or `{"error": …}`.
#[no_mangle]
pub extern "C" fn kat_ble_rx_preset(role: u8, name: *const c_char) -> *mut c_char {
    guard_string(
        || {
            let name = unsafe { from_c_string(name) }.unwrap_or_default();
            match ble_rx_preset(role, &name).and_then(|packet| Ok((packet, rx_preset_is_fm(&name)?))) {
                Ok((packet, fm)) => serde_json::json!({ "packet": hex(&packet), "fm": fm }).to_string(),
                Err(e) => serde_json::json!({ "error": e }).to_string(),
            }
        },
        r#"{"error":"preset packing failed"}"#,
    )
}

/// An open Flipper-over-Bluetooth pulse stream (one receiver).
pub struct BleStreamHandle(BleStream);

/// Open a Bluetooth pulse stream for `receiver` (0 the AM/only radio, 1 the FM radio) at `frequency`.
#[no_mangle]
pub extern "C" fn kat_ble_stream_open(frequency: u32, fm: bool, receiver: u8) -> *mut BleStreamHandle {
    catch_unwind(|| Box::into_raw(Box::new(BleStreamHandle(BleStream::new(frequency, fm, receiver))))).unwrap_or(ptr::null_mut())
}

/// Feed one `G` reply; returns a `StreamOutput` as JSON (its `error` says why a reply was rejected).
#[no_mangle]
pub extern "C" fn kat_ble_stream_reply(handle: *mut BleStreamHandle, reply: *const u8, len: usize) -> *mut c_char {
    guard_string(
        || {
            let Some(h) = (unsafe { handle.as_mut() }) else {
                return r#"{"error":"the Bluetooth stream is closed","bursts":[]}"#.to_string();
            };
            let bytes = if reply.is_null() || len == 0 { &[][..] } else { unsafe { std::slice::from_raw_parts(reply, len) } };
            match h.0.push_reply(bytes) {
                Ok(out) => serde_json::to_string(&out).unwrap_or_else(|_| r#"{"bursts":[]}"#.into()),
                Err(e) => serde_json::json!({ "error": e, "bursts": [] }).to_string(),
            }
        },
        r#"{"error":"reply failed","bursts":[]}"#,
    )
}

/// End the stream: its last bursts as a `StreamOutput` JSON. Does not free the handle.
#[no_mangle]
pub extern "C" fn kat_ble_stream_flush(handle: *mut BleStreamHandle) -> *mut c_char {
    guard_string(
        || match unsafe { handle.as_mut() } {
            Some(h) => serde_json::json!({ "bursts": h.0.flush() }).to_string(),
            None => r#"{"bursts":[]}"#.to_string(),
        },
        r#"{"bursts":[]}"#,
    )
}

/// Close and free a Bluetooth stream handle.
#[no_mangle]
pub extern "C" fn kat_ble_stream_close(handle: *mut BleStreamHandle) {
    if !handle.is_null() {
        let _ = catch_unwind(AssertUnwindSafe(|| unsafe { drop(Box::from_raw(handle)) }));
    }
}

// ── HackRF over NetRF (USB-C / CDC-NCM on iOS) ───────────────────────────────────────────────────

/// An open NetRF receiver (control channel + IQ stream + the receive pipeline).
pub struct NetRfHandle(NetRfReceiver);

/// Open, configure and start a NetRF HackRF receiver. `ip` is the device address ("10.77.0.1" for a
/// real device). Returns null if the device does not answer.
#[no_mangle]
pub extern "C" fn kat_netrf_open(
    ip: *const c_char,
    frequency_hz: u32,
    sample_rate: u32,
    lna_db: u8,
    vga_db: u8,
    amp: bool,
) -> *mut NetRfHandle {
    catch_unwind(AssertUnwindSafe(|| {
        let ip = unsafe { from_c_string(ip) }?;
        let addr: Ipv4Addr = ip.parse().ok()?;
        NetRfReceiver::start(addr, frequency_hz, sample_rate, lna_db, vga_db, amp).ok().map(|r| Box::into_raw(Box::new(NetRfHandle(r))))
    }))
    .ok()
    .flatten()
    .unwrap_or(ptr::null_mut())
}

/// Drain up to `max_packets` IQ datagrams through the pipeline; returns a `ReceiveOutput` as JSON
/// (`{active, powerDb, bursts}`). The caller runs `kat_decode` on each burst's pulses for protocol
/// identity. On a socket error returns `{"error": …}`.
#[no_mangle]
pub extern "C" fn kat_netrf_poll(handle: *mut NetRfHandle, max_packets: usize) -> *mut c_char {
    guard_string(
        || match unsafe { handle.as_mut() } {
            Some(h) => match h.0.poll(max_packets.clamp(1, 4096)) {
                Ok(out) => serde_json::to_string(&out).unwrap_or_else(|_| empty_rx()),
                Err(e) => serde_json::json!({ "error": e.to_string() }).to_string(),
            },
            None => empty_rx(),
        },
        &empty_rx(),
    )
}

/// Retune a running NetRF receiver. Returns true on success.
#[no_mangle]
pub extern "C" fn kat_netrf_tune(handle: *mut NetRfHandle, frequency_hz: u32) -> bool {
    catch_unwind(AssertUnwindSafe(|| match unsafe { handle.as_mut() } {
        Some(h) => h.0.tune(frequency_hz).is_ok(),
        None => false,
    }))
    .unwrap_or(false)
}

/// Link health: `{droppedPackets, radioShortfalls, frequency}` as JSON.
#[no_mangle]
pub extern "C" fn kat_netrf_stats(handle: *mut NetRfHandle) -> *mut c_char {
    guard_string(
        || match unsafe { handle.as_ref() } {
            Some(h) => serde_json::json!({
                "droppedPackets": h.0.dropped_packets(),
                "radioShortfalls": h.0.radio_shortfalls(),
                "frequency": h.0.frequency(),
            })
            .to_string(),
            None => "null".to_string(),
        },
        "null",
    )
}

/// Stop and free a NetRF receiver (sends the stream-stop command on drop).
#[no_mangle]
pub extern "C" fn kat_netrf_close(handle: *mut NetRfHandle) {
    if !handle.is_null() {
        let _ = catch_unwind(AssertUnwindSafe(|| unsafe { drop(Box::from_raw(handle)) }));
    }
}

fn empty_rx() -> String {
    r#"{"active":false,"powerDb":-100.0,"bursts":[]}"#.to_string()
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}
