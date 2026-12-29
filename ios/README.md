# KAT Mobile for iOS (native)

A native SwiftUI port of KAT Mobile for iPhone and iPad. It runs KAT's own Rust signal core — the
decoders, encoders and key-recovery engines in [`../native`](../native) — behind a Swift UI, with two
radio paths that work within iOS's constraints:

- **HackRF (One or Pro) over USB-C**, using RocketGod's [NetRF](https://github.com/RocketGod-git/netrf-hackrf)
  firmware. NetRF makes the HackRF present itself as a USB Ethernet (CDC-NCM) adapter, so iOS — which
  cannot drive a USB radio directly — reaches it over plain UDP sockets at `10.77.0.1:7700`. **Receive
  only** (NetRF exposes no transmit command).
- **Flipper Zero over Bluetooth**, using the existing KAT Pocket Remote companion. This is the iOS
  **transmit** path ("Send next code", replay) and a second receive path, over CoreBluetooth.

RTL-SDR is not supported on iOS: it is fixed-silicon USB and cannot be re-flashed into a network device.

## Layout

```
ios/
  KatCore/include/kat_core.h   C ABI for the Rust core (src/capi.rs)
  KatCore/KatCore.xcframework  built from native/target by build-core.sh (git-ignored)
  KAT/KAT-Bridging-Header.h    exposes the C ABI to Swift
  KAT/Core/                    KatCore (FFI + models), NetRFReceiver, FlipperBluetooth
  KAT/App/                     SwiftUI: Receive, Flipper, Protocols, About, SelfTest
  project.yml                  xcodegen spec
  build-core.sh                builds the Rust slices + xcframework + project
```

## Build

Prerequisites: Xcode, Rust via rustup, and `xcodegen` (`brew install xcodegen`).

```sh
cd ios
./build-core.sh            # Rust core (debug) → KatCore.xcframework → KAT.xcodeproj
open KAT.xcodeproj         # or build from the command line:
xcodebuild -project KAT.xcodeproj -target KAT -sdk iphonesimulator \
  -configuration Debug CODE_SIGNING_ALLOWED=NO build
```

Running in the Simulator needs an iOS simulator runtime installed (Xcode ▸ Settings ▸ Components, or
`xcodebuild -downloadPlatform iOS`). The app's **About ▸ Receive ▸ Run core self-test** decodes a
synthetic Princeton signal through the Rust core with no radio attached, to confirm the FFI works.

## The C ABI

The Swift app links `libkat_rx.a` (inside the xcframework) and calls the C functions declared in
`KatCore/include/kat_core.h`, defined in `../native/src/capi.rs`. These mirror the Android JNI
exports and return the same JSON shapes, so the two apps stay in step. The Android build is unchanged:
it still uses the JNI functions in the same crate.
