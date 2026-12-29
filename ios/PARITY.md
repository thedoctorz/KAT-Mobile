# KAT Mobile — Android → iOS parity

Tracking the full native port. The Android app is **~21,400 lines of Kotlin across ~110 screens**
plus the shared Rust core. The Rust core (`native/`) is reused unchanged on iOS through a C ABI, so
every decode/encode/key capability is already available; the work is porting the Kotlin/Compose UI
and the Android-platform plumbing to SwiftUI + iOS frameworks.

Status legend: ✅ done · 🔨 portable, not yet built · 🚫 blocked by the iOS platform (with the
workaround already in place, where one exists).

## Radio I/O

| Android capability | iOS status | Notes |
|---|---|---|
| HackRF over **USB OTG** (direct) | 🚫 → ✅ via NetRF | iOS has no USB-host API for arbitrary USB devices. Workaround in place: **NetRF** (HackRF presents as USB-Ethernet/CDC-NCM); RX works today. |
| HackRF **transmit** | 🚫 (RX-only today) | NetRF firmware exposes no TX command. Needs a firmware addition (store-and-forward TX); until then HackRF TX is unavailable on iOS. TX parity is via Flipper. |
| **RTL-SDR** over USB OTG | 🚫 no workaround | Fixed-silicon USB dongle; cannot be re-flashed into a network device, and iOS can't open it over USB. No path to parity on stock iOS. |
| Flipper Zero over **USB CLI** | 🚫 → ✅ via BLE | iOS can't open USB serial to the Flipper. Workaround in place: the **KAT Pocket Remote** companion over Bluetooth does the same job (RX + TX). |
| Flipper Zero over **Bluetooth** (companion) | 🔨 (connect/scan ✅) | CoreBluetooth central connects/scans and can transmit; RX streaming hook, Dual RX, preset selection still to port. |
| NetRF RX pipeline (burst detect, AM/FM slicers, decode) | ✅ | Runs the shared Rust `receive` pipeline over the C ABI. |

## Core signal features (all backed by the reused Rust core)

| Capability | iOS status | Notes |
|---|---|---|
| Protocol catalog (172 protocols) | ✅ | `CatalogView`. |
| Decode a burst → protocol/bits/CRC/serial/button/counter | ✅ | `kat_decode`. |
| Decode detail / analysis view | ✅ | `DecodeDetailView`. |
| **Key recovery** (PSA BF, etc.) | ✅ | `kat_key_search` wired into the detail view. |
| GPU-accelerated key recovery (`NativeRecover`) | 🔨 | CPU path works; Metal (via wgpu) acceleration is a follow-on (`--no-default-features` today). |
| **Transmit**: Replay / car buttons / Send-next-code | ✅ (via Flipper) | `kat_tx_actions` + `kat_tx_plan`; rolling-code advance handled. HackRF TX blocked (see above). |
| Fixed-code recognizers (Nexus/TFA, Princeton, CAME, Nice FLO) | 🔨 | Small Kotlin recognizer to re-implement in Swift (`kat_fob_decode` covers the core part). |
| Paste / import a frame to decode (`.sub`, hex, `.fob`) | ✅ | Import picker on Signals: `.sub`/`.fob`/hex decoded through the core, library JSON merged by identity; export shares the whole library. |

## Signals, library, history

| Capability | iOS status | Android source |
|---|---|---|
| Live view: spectrum, waterfall, signal level, data rate | 🔨 | `LiveCards`, `DisplayPanel`, `FlipperSpectrum` |
| Signal history grouped by protocol, repeat counting | 🔨 | `SignalHistory`, `SignalLibrary`, `LibraryViews`, `CaptureGroups` |
| Capture groups + group export (PDF / `kat-signal-group-v1` ZIP) | 🔨 | `GroupExport`, `GroupPdf` |
| Fine protocol / review | 🔨 | `FineProtocol`, `FineHistory`, `FineReview` |

## IQ recording & IQ Studio (largest group)

| Capability | iOS status | Android source |
|---|---|---|
| Record raw CS8/CU8 IQ with storage quota | 🔨 | `IqPersistence`, `IqStudioData`, `RecordingActions` |
| Analyze CS8/C8, CU8, C16/CS16, CF32 files | 🔨 | `IqFileReader`, `RecordingDoctor` |
| IQ player (playback, A/B, FFT stepping, zoom, fullscreen) | 🔨 | `IqPlayer`, `IqControls`, `IqPlayerSettings`, `StudioControls` |
| Spectrum persistence / peak hold / freeze | 🔨 | `IqDensity`, `IqPreview` |
| Annotations (Note/Review/Event, SigMF) | 🔨 | `IqNotes`, `IqNotePanel`, `IqTrigger`, `IqClip` |
| Snapshot gallery, compare, PDF report | 🔨 | `IqGallery`, `IqReport`, `IqExport` |
| SigMF import/export | 🔨 | `Sigmf`, `SigmfImport` |
| Research assistant (inspect + local ZIP) | 🔨 | `ResearchUi`, `ResearchPackage` |

## Scanning / multi-radio

| Capability | iOS status | Notes |
|---|---|---|
| Frequency hopping (fixed dwell) | ✅ | Sweeps the common bands (300–915 MHz) with a configurable dwell while the pipeline keeps decoding. |
| Dual / Triple RX | 🔨→partial | Needs two radios; NetRF is single-device on iOS, so Dual via HackRF+Flipper-BLE only. |
| Sweep | 🔨 | `SweepControls`, `SweepPlan` |
| RF lab measurement | 🔨 | `LabMeasurement`, `LabReceiver`, `LabReport`, `RfLabDialog` |

## Flipper companion extras

| Capability | iOS status | Android source |
|---|---|---|
| Companion install/update over BLE (SHA-256 checked) | 🔨 | `CompanionCheck/Package/Storage`, `VerifiedApk`, `FlipperFlow` |
| Flipper Screen mirror (display + keys over BLE) | 🔨 | `FlipperScreen`, `FlipperReports`, `FlipperPresets` |
| Background RX with screen locked | 🔨 | iOS: BLE background mode + a background task; different model from Android foreground service. |

## Platform plumbing

| Capability | iOS status | Notes |
|---|---|---|
| Encrypted session vault (AES-GCM, Keystore) | 🔨 | iOS: Keychain + CryptoKit. `Vault`, `VaultUi`, `VaultStyle`, `PinEnvelope` |
| App lock (PIN/biometric) | 🔨 | iOS: LocalAuthentication. `AppLock`, `LockedFiles` |
| Themes / appearance | ✅ | Light/dark/system theme + accent colour, persisted and applied app-wide. |
| Settings (radio, demod, gains, TX power, toggles) | 🔨 | spread across `MainActivity`, `Demodulation`, `RxGain`, `AdaptiveGain` |
| Check for updates | 🔨 | `OfficialUpdates` |
| Long-Range Remote RX over MQTT | 🔨 | `RemoteRx`, `RemoteSetup`, `RemoteJournal`, `DeviceLinks` |
| Health panels (RX health, battery, recording doctor) | 🔨 | `HealthPanel`, `RxHealth`, `PhoneBattery` |
| Bug report | 🔨 | `BugReport` |
| Location tag | 🔨 | iOS: CoreLocation. `LocationTag` |

## Summary

- **The entire signal engine is ported** (shared Rust core, reused as-is): decode, catalog, key
  recovery, encode/transmit planning, IQ tx, fob decode — the parts that make KAT *KAT*.
- **The primary end-to-end workflow runs**: receive on a HackRF (USB-C/NetRF) → capture → analyze →
  recover key → transmit via Flipper.
- **Most remaining work is UI porting** of self-contained feature groups (🔨) — mechanical, not
  blocked, and each verifiable on its own.
- **Three things cannot reach literal parity on stock iOS** and are called out honestly:
  RTL-SDR-over-USB (no workaround), HackRF transmit (needs a NetRF firmware TX command), and the
  direct-USB forms of HackRF/Flipper (functionally replaced by NetRF and the BLE companion).
