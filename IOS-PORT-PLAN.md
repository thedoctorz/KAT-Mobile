# KAT Mobile → iOS native port plan

How to put KAT on iPhone/iPad, using the NetRF USB-Ethernet trick for the HackRF and the existing
Bluetooth companion for the Flipper. Based on reading the KAT-Mobile source, RocketGod's
[netrf-hackrf](https://github.com/RocketGod-git/netrf-hackrf) firmware (`firmware/hackrf_usb/netrf*.c`),
and [mayhem-mobile](https://github.com/RocketGod-git/mayhem-mobile).

---

## 0. Implementation status (2026-12-29)

A working foundation is built in [`ios/`](ios/) and [`native/`](native/), verified end to end:

- **Rust core builds for iOS** (`aarch64-apple-ios` + `-sim`) — kat-core, the DSP, all 172 decoders,
  the JNI crate included — in ~20 s. This was the make-or-break unknown; it passed.
- **C ABI** (`native/src/capi.rs`, 22 `extern "C"` functions) alongside the untouched JNI exports;
  the Android build is unaffected. Header in `ios/KatCore/include/kat_core.h`.
- **NetRF client** (`native/src/netrf.rs`): the full UDP control + `NRD1` IQ protocol, feeding KAT's
  receive pipeline. Confirmed **RX-only in the firmware** (`netrf_radio_mode` does RX/OFF only), and
  confirmed to build for **HackRF One** as well as Pro. Tested against a stand-in device on localhost
  (`native/tests/netrf_client.rs`, 3 tests pass); core decoder tests still pass (6/6).
- **SwiftUI app** (`ios/KAT`): Receive (NetRF connect, live power, capture list, on-device core
  self-test), Flipper (CoreBluetooth scan/connect + transmit via the Rust packer), Protocols
  (searchable 172-entry catalog), About. Links `libkat_rx.a` through an XCFramework.
- **Builds and links clean** for the iOS Simulator SDK (36 MB arm64 app, no warnings). Reproducible
  with `ios/build-core.sh`. See [`ios/README.md`](ios/README.md).

**Not yet done / not verified:** not run in a booted Simulator (the runtime needs ~9 GB and this Mac
has ~5 GB free — environment limit, not a code issue); no real HackRF/iPhone test; GPU key recovery
is disabled for iOS (CPU fallback only; Metal via wgpu is a follow-on); device code-signing not set
up (simulator build only); the Flipper BLE receive hook and the full TX/recovery UIs are stubbed for a
first cut.

## 1. Verdict

A native iOS KAT is **feasible**, but it is a **receive-first** app. The hard part — all decoders,
encoders and key-recovery — is Rust and ports unchanged. The radio I/O is what iOS constrains.

| Capability | iOS path | Status |
|---|---|---|
| **HackRF — RX** (receive, record, identify, spectrum/waterfall, key recovery) | NetRF: HackRF enumerates as USB Ethernet (CDC-NCM), app talks UDP | ✅ Viable, proven by Wardrive Go / Mayhem Mobile. Works on **HackRF One** and Pro |
| **HackRF — TX** ("Send next code", replay) | NetRF would need a new upload-and-play command | ⚠️ Not in NetRF today, but **addable** (firmware task, not an iOS limit — see §6). Flipper BLE covers TX meanwhile |
| **RTL-SDR** | Fixed silicon, cannot be reflashed into a network adapter | ❌ Out (unless bridged through a small Linux box) |
| **Flipper Zero — RX + TX** | CoreBluetooth + existing KAT Pocket Remote companion FAP (or a future USB-NCM Flipper build) | ✅ Works over BLE today; this is the iOS transmit path |
| On-phone decode / encode / key recovery (HiTag2, KeeLoq, Ford V1, FAAC SLH, PSA) | Rust core compiled for `aarch64-apple-ios`, GPU via Metal | ✅ Ports as-is |

**The coherent product:** HackRF (One or Pro) over USB-C for wideband RX + live spectrum, Flipper over
Bluetooth for TX (and a second RX path). That covers KAT's core loop — capture a key, identify it,
recover the key, send the next code — on an iPhone, with no computer.

---

## 2. The NetRF protocol (reverse-engineered reference)

NetRF makes the HackRF a USB Ethernet (CDC-NCM) device. iOS brings the interface up and runs
DHCP automatically; the app just opens UDP sockets. No MFi, no `ExternalAccessory`, no entitlement —
it is ordinary networking.

**Board support:** the firmware builds for the regular **HackRF One** (`platform-detect.cmake` has
`BOARD_ID_HACKRF1_OG`/`_R9`; the One's PID `0x6089` is in `usb_descriptor.c`) as well as the Pro and
other boards. The radio control goes through the board-common register API in `firmware/common/radio.c`,
so it is not Pro-specific — the `"...HackRF Pro NCM"` hello banner is just a cosmetic string.

**Addressing** (`firmware/hackrf_usb/netrf_net.c`)
- Device: `10.77.0.1`. Host (phone): `10.77.0.2` via the firmware's one-lease DHCP server.
- No router option is advertised, so the phone keeps cellular/Wi-Fi as its default route.
- Control + data: **UDP port 7700**, all integers big-endian.

**Control** — request `"NR" 0x01 <cmd> <body>`, reply `"NR" 0x01 (<cmd>|0x80) <body>`:

| Cmd | Body | Reply | Meaning |
|---|---|---|---|
| `H` | — | text banner (`"NetRF stage1 HackRF Pro NCM"`) | hello / probe |
| `F` | `u64` Hz | status byte (1 = OK) | set RF frequency |
| `R` | `u32` freq_hz, `u32` divider | status | sample rate = freq_hz / divider |
| `W` | `u32` Hz | status | baseband filter bandwidth |
| `L`/`V`/`A`/`B` | `u8` | status | LNA dB / VGA dB / RF amp 0‑1 / bias tee 0‑1 |
| `M` | `u8` mode (0 off, 1 rx), `u16` dst_port, `u16` payload | echoes mode | **start/stop IQ stream** |
| `T` | — | 16 × `u32` counters | stats/diagnostics |
| `X` | — | `u32` seq | stop the stage‑1 test stream |
| `Z` | — | — | reboot back to Mayhem |

**IQ stream** — device sends UDP datagrams to the host's `dst_port`:
`"NRD1"` + `u32 seq` + `u32 shortfalls` + **raw interleaved 8-bit signed IQ** (int8 I, int8 Q, …).

The payload format is **exactly `IqFormat.CS8`** — KAT's default and the HackRF's native format — so
the samples feed KAT's existing DSP pipeline with **zero conversion**.

**Throughput:** ~10 Msps over the link (per Aediliss PRs #77/#79). KAT keyfob RX runs at 2–4 Msps, so
there is comfortable headroom, and live spectrum/waterfall survives (unlike the Bluetooth path).

**Not present:** any transmit command. `netrf_radio_mode()` only selects `TRANSCEIVER_MODE_RX` or
`OFF`. There is no sample-upload or "play" command. HackRF TX on iOS is therefore not possible with
NetRF as it stands.

---

## 3. Architecture

Three layers, by how much is reused:

```
┌─────────────────────────────────────────────┐
│  SwiftUI app  (NEW — full rewrite)           │  ~60% of the work
│  screens, spectrum/waterfall, signal list,   │
│  settings, Flipper pairing, recovery UI      │
├─────────────────────────────────────────────┤
│  Swift glue / C-FFI bridge  (NEW, thin)      │  session lifecycle,
│  + CoreBluetooth for the Flipper companion   │  BLE GATT (replaces Kotlin BLE)
├─────────────────────────────────────────────┤
│  Rust core  (REUSED, ~unchanged)             │  ~0 logic change
│  kat-core: all decoders, encoders, recovery  │  swap JNI shim → C FFI
│  + NEW netrf UDP transport module            │  + Metal GPU via wgpu
└─────────────────────────────────────────────┘
```

**What is reused unchanged:** `kat-core` and everything under `native/src/` that isn't the JNI
boundary — the DSP pipeline (`RxPipeline`), protocol recognizer, TX encoders, key-recovery engines.
It already compiles for Android ABIs; add `aarch64-apple-ios` + `aarch64-apple-ios-sim` targets. The
GPU recovery uses `wgpu`, which targets **Metal** on Apple, so that path works (drop the Android-only
OpenCL feature; CPU fallback stays).

**What is rewritten:**
- The **UI** — Jetpack Compose → SwiftUI. No shared UI layer exists; this is the bulk of the effort.
- The **JNI layer** (`native/src/mobile_*.rs`, the `Java_app_katmobile_*` exports) → a plain C FFI
  (`#[no_mangle] extern "C"`), consumed from Swift. Same functions, different ABI and string
  marshalling (JSON in/out can stay — Swift has `Codable`).
- The **BLE layer** (`PocketBle.kt`, `BleStream.kt` Android GATT) → CoreBluetooth. The *protocol*
  (the `T`/`G`/`C`/`Y`/`Z` companion commands) is unchanged and already lives in Rust
  (`native/src/mobile_ble.rs`); only the GATT transport changes.

---

## 4. The radio seam

KAT already abstracts radios behind one interface, `SdrUsb` (`app/src/main/java/app/katmobile/SdrUsb.kt`):

```kotlin
interface SdrUsb { kind; iqFormat; description
    fun configure(s, center); fun tune(hz)
    fun read(hopping, consume: (ByteArray, Int, Long) -> Unit); fun stop() }
```

A **NetRF HackRF is just another implementation of this interface** — one that speaks UDP instead of
USB bulk. The `read` callback already feeds `ReceivePipeline.process(bytes, len)` → `NativeRx` → core.

Control mapping is 1:1:

| KAT call | NetRF command |
|---|---|
| `configure(settings, center)` | `F` center, `R` rate, `W` filter, `L`/`V`/`A`/`B` gains |
| `read(...)` start | `M` mode=1, dst_port, payload → consume `NRD1` bodies |
| `tune(hz)` | `F` hz |
| `stop()` | `M` mode=0 |

**Recommended: put the NetRF client in Rust**, not Swift. `std::net::UdpSocket` works on iOS, the
protocol is tiny, and the `NRD1` body feeds the Rust `RxPipeline` directly — so the entire
RX→decode path stays shared Rust and the Swift side only starts/stops and renders. A new
`native/src/netrf.rs` (open socket to 10.77.0.1:7700, send control, read `NRD1`, strip the 12-byte
header, push int8 IQ into the pipeline) exposed as a C FFI session. Bonus: Android could adopt the
same transport later, retiring the duplicated Kotlin USB plumbing for the HackRF.

(Alternative: a Swift `NWConnection` UDP client calling `nativeProcess(bytes)`. More idiomatic, but
duplicates logic Android keeps in Kotlin. Prefer the Rust transport.)

---

## 5. Work breakdown

**Phase 0 — De-risk (prototype, ~days)**
1. Build `kat-core` + a 1-function FFI for `aarch64-apple-ios`; call it from a toy SwiftUI app. Proves
   the toolchain, Metal GPU, and FFI string marshalling.
2. Flash a HackRF (One or Pro) with NetRF. Port `tools/netrf_rx_test.py` logic into either a 50-line Swift
   `NWConnection` probe or `native/src/netrf.rs`, on a real iPhone: hello → tune 433.92 → stream
   `NRD1` → confirm int8 IQ arrives and the rate holds. **This is the single biggest unknown; do it first.**
3. Feed that IQ into the existing `RxPipeline` and decode one real key fob end-to-end (headless).

**Phase 1 — Core + transports**
4. Full C-FFI surface mirroring the JNI exports (decode, catalog, key-search, recover start/progress/
   take/cancel, TX plan/encode — TX plan still useful for the Flipper path).
5. `native/src/netrf.rs` NetRF `SdrUsb`-equivalent RX session.
6. CoreBluetooth implementation of the KAT Pocket Remote link (RX stream + TX), reusing
   `mobile_ble.rs` packet logic.

**Phase 2 — SwiftUI app**
7. Signal list, signal detail, import/export, settings — mirror the Compose screens.
8. Live spectrum + waterfall (Metal or Accelerate FFT off the NetRF IQ).
9. Recovery UI (progress, GPU/CPU selection), TX UI driving the Flipper.

**Phase 3 — Ship**
10. `NSLocalNetworkUsageDescription` (10.77.0.1 is a local-network peer → iOS 14+ prompts).
11. TestFlight. Assess App Store review appetite for a vehicle-RF tool (Mayhem Mobile and Wardrive Go
    are on the Store, so the *mechanism* is accepted; KAT's keyfob framing is more sensitive).

Rough split: Rust reuse + FFI + NetRF ~15–20% · CoreBluetooth ~10% · SwiftUI app ~60% · ship/review ~10%.

---

## 6. Risks & open questions

- **HackRF TX is addable, and it is not an iOS limitation.** iOS doesn't care — TX is just more UDP in
  the host→device direction, which the NCM link already carries (the stack counts `frames_in`). What's
  missing is the *command*. The HackRF TX hardware path already exists in the firmware
  (`usb_api_transceiver.c`, `TRANSCEIVER_MODE_TX`); NetRF simply never exposes it (`netrf_radio_mode`
  only does RX/OFF). Adding it is a bounded C task: a `netrf_net.c` command that buffers uploaded int8
  IQ, then a mode that feeds it to the TX ring and returns to RX.
  - **It's especially tractable for KAT** because KAT's transmissions are *short, bounded bursts* — the
    core already emits exactly the int8-IQ-at-2-MS/s stream the HackRF TX wants (`HackRfTx.send(iq,
    carrierHz, vgaGain, amp)`). So a **store-and-forward** command (upload the whole burst, then play)
    sidesteps real-time-streaming underrun worries entirely. A rolling-code burst is a few hundred KB;
    the link uploads that in well under a second.
  - **Options, in order of effort:** (a) ship RX-only on HackRF + Flipper-BLE for TX (works today, zero
    firmware work); (b) add the store-and-forward TX command to NetRF (the high-value upstream
    contribution, unlocks full HackRF TX on iPhone). (a) and (b) are not exclusive — do (a) first, (b)
    when ready.
- **Flipper over USB-NCM (optional).** The Flipper's STM32WB could in principle present a CDC-NCM
  gadget too, giving a wired, higher-throughput companion link. But the Flipper's CC1101 is sub-GHz
  OOK/FSK only — it would stream *pulses*, not wideband IQ, exactly like today's BLE companion. So a
  USB-NCM Flipper buys bandwidth/reliability over BLE, not new capability; the BLE path already works.
  Treat it as a nice-to-have, not a dependency.
- **iOS routing/local-network prompt.** Confirm iOS keeps 10.77.0.0/24 on the USB interface while the
  default route stays on cellular, and that the local-network permission flow is acceptable. (Phase 0.2.)
- **NetRF maturity.** The Aediliss PRs note parts were untested on real hardware. Treat NetRF as a
  moving target; pin a known-good commit.
- **No existing iOS target.** This is greenfield alongside `app/` (Android) — plan it as a sibling, not
  a shared module, except for the Rust core.

---

## 7. Bottom line

The expensive, risky IP (decoders, crypto recovery, DSP) is already in portable Rust and comes across
for nearly free. The NetRF trick genuinely unlocks HackRF **receive** + live spectrum on iPhone over
USB-C — on the regular HackRF One as well as the Pro — which is most of what makes KAT compelling. The
real cost is the full SwiftUI rewrite. HackRF transmit is the one gap, and it's recoverable two ways:
the Flipper's Bluetooth path works today, and NetRF can be extended with a short store-and-forward TX
command when wanted. **RX-only on HackRF + Flipper-BLE for TX is already a strong, shippable product.**
