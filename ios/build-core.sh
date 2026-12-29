#!/usr/bin/env bash
# Build the KAT Rust core for iOS (device + simulator) and assemble KatCore.xcframework, then
# generate the Xcode project. Run from the ios/ directory. Requires rustup, the iOS Rust targets,
# Xcode, and xcodegen (brew install xcodegen).
#
#   ./build-core.sh            # debug slices
#   ./build-core.sh release    # release slices (lto, stripped)
set -euo pipefail

PROFILE="${1:-debug}"
cd "$(dirname "$0")"
NATIVE="$(cd ../native && pwd)"

CARGO_FLAGS=(--no-default-features --lib)
if [[ "$PROFILE" == "release" ]]; then CARGO_FLAGS+=(--release); fi

echo "==> Rust targets"
rustup target add aarch64-apple-ios aarch64-apple-ios-sim >/dev/null

echo "==> Building core for device (aarch64-apple-ios)"
( cd "$NATIVE" && cargo build --target aarch64-apple-ios "${CARGO_FLAGS[@]}" )
echo "==> Building core for simulator (aarch64-apple-ios-sim)"
( cd "$NATIVE" && cargo build --target aarch64-apple-ios-sim "${CARGO_FLAGS[@]}" )

DEV="$NATIVE/target/aarch64-apple-ios/$PROFILE/libkat_rx.a"
SIM="$NATIVE/target/aarch64-apple-ios-sim/$PROFILE/libkat_rx.a"

echo "==> Assembling KatCore.xcframework"
rm -rf KatCore/KatCore.xcframework
xcodebuild -create-xcframework \
  -library "$SIM" -headers KatCore/include \
  -library "$DEV" -headers KatCore/include \
  -output KatCore/KatCore.xcframework >/dev/null

echo "==> Generating Xcode project"
xcodegen generate

echo "Done. Open KAT.xcodeproj, or build for the simulator with:"
echo "  xcodebuild -project KAT.xcodeproj -target KAT -sdk iphonesimulator -configuration Debug CODE_SIGNING_ALLOWED=NO build"
