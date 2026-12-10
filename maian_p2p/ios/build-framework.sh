#!/bin/bash
# Called by ../build.sh. Package a dynamic framework so dart:ffi can open
# the same library from the UI isolate and each short-lived worker isolate.
set -euo pipefail
cd "$(dirname "$0")/.."
xcrun --sdk iphoneos --show-sdk-path >/dev/null
xcrun --sdk iphonesimulator --show-sdk-path >/dev/null
export IPHONEOS_DEPLOYMENT_TARGET=17.0
targets=(aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios)
for target in "${targets[@]}"; do
  cargo build --locked --release --lib --target "$target" --target-dir target
done

scratch=$(mktemp -d "$PWD/target/ios-framework.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
framework() {
  local platform=$1
  shift
  local dir="$scratch/$platform/MaianP2P.framework"
  mkdir -p "$dir"
  xcrun lipo -create "$@" -output "$dir/MaianP2P"
  xcrun install_name_tool -id @rpath/MaianP2P.framework/MaianP2P "$dir/MaianP2P"
  cat > "$dir/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>lab.maian.p2p</string>
<key>CFBundleExecutable</key><string>MaianP2P</string>
<key>CFBundleName</key><string>MaianP2P</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>$IPHONEOS_DEPLOYMENT_TARGET</string>
<key>CFBundleSupportedPlatforms</key><array><string>$platform</string></array>
</dict></plist>
PLIST
}
framework iPhoneOS target/aarch64-apple-ios/release/libmaian_p2p.dylib
framework iPhoneSimulator target/{aarch64-apple-ios-sim,x86_64-apple-ios}/release/libmaian_p2p.dylib
xcodebuild -create-xcframework \
  -framework "$scratch/iPhoneOS/MaianP2P.framework" \
  -framework "$scratch/iPhoneSimulator/MaianP2P.framework" \
  -output "$scratch/MaianP2P.xcframework"

# ditto preserves the bundle layout on repeat builds.
ditto "$scratch/MaianP2P.xcframework" ios/MaianP2P.xcframework
