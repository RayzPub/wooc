#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export MACOSX_DEPLOYMENT_TARGET=12.0
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
export CARGO_TARGET_DIR="$PWD/target"

target=""
if [[ $# -gt 0 ]]; then
  case "$1" in
    arm64|aarch64|aarch64-apple-darwin)
      target="aarch64-apple-darwin"
      arch="arm64"
      ;;
    x86_64|amd64|x86_64-apple-darwin)
      target="x86_64-apple-darwin"
      arch="x86_64"
      ;;
    *)
      echo "Unsupported macOS architecture/target: $1 (expected arm64 or x86_64)" >&2
      exit 1
      ;;
  esac
else
  arch="$(uname -m)"
fi

if [[ -n "$target" ]]; then
  cargo build --release --locked --bin wooc --target "$target"
  bin="target/$target/release/wooc"
else
  cargo build --release --locked --bin wooc
  bin="target/release/wooc"
fi

app="dist/macos/wooc.app"
zip="dist/macos/wooc-macos-${arch}.zip"
rm -rf "$app" "$zip"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp platforms/macos/wooc.icns "$app/Contents/Resources/"
plutil -lint platforms/macos/Info.plist
cp platforms/macos/Info.plist "$app/Contents/"
install -m 755 "$bin" "$app/Contents/MacOS/"
lipo -archs "$app/Contents/MacOS/wooc" | grep -qx "$arch"
codesign --force --sign - "$app"
codesign --verify --strict --verbose "$app"
ditto -c -k --keepParent "$app" "$zip"
