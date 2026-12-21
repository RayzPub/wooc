#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export MACOSX_DEPLOYMENT_TARGET=12.0
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
export CARGO_TARGET_DIR="$PWD/target"
cargo build --release --locked --bin wooc
app="dist/macos/wooc.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp platforms/macos/wooc.icns "$app/Contents/Resources/"
plutil -lint platforms/macos/Info.plist
cp platforms/macos/Info.plist "$app/Contents/"
install -m 755 target/release/wooc "$app/Contents/MacOS/"
codesign --force --sign - "$app"
codesign --verify --strict --verbose "$app"
ditto -c -k --keepParent "$app" "dist/macos/wooc-macos-$(uname -m).zip"
