#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
if [[ ! -x "$DEVELOPER_DIR/usr/bin/xcodebuild" ]]; then
  echo "Missing full Xcode at $DEVELOPER_DIR. Set DEVELOPER_DIR to its Contents/Developer directory." >&2
  exit 1
fi
xcodebuild -version
xcrun --sdk iphonesimulator --show-sdk-version
device="${1:-$(xcrun simctl list devices available | awk -F '[()]' '/iPhone/ && /Booted|Shutdown/ {if (!first) first=$(NF-3); if (/Booted/) {first=$(NF-3);exit}} END {print first}')}"
if [[ -z "$device" ]]; then
  echo "No iPhone simulator. Install the iOS runtime with xcodebuild -downloadPlatform iOS -architectureVariant universal and create an iPhone in Xcode." >&2
  exit 1
fi
out="$PWD/../../target/ios/simulator"
xcodebuild -project Wooc.xcodeproj -scheme Wooc -configuration Debug \
  -destination "platform=iOS Simulator,id=$device" -derivedDataPath "$out" build
app="$out/Build/Products/Debug-iphonesimulator/Wooc.app"
test -x "$app/PlugIns/WoocKeyboard.appex/WoocKeyboard"
dest="$PWD/../../dist/ios/simulator"
mkdir -p "$dest"
ditto -c -k --keepParent "$app" "$dest/wooc-ios-simulator.zip"
xcrun simctl bootstatus "$device" -b
open "$DEVELOPER_DIR/Applications/Simulator.app" --args -CurrentDeviceUDID "$device"
xcrun simctl install "$device" "$app"
xcrun simctl launch "$device" org.wooc.iosdemo
