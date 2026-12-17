#!/bin/bash
# Build the embedded protocol engine for arm64 devices and Apple Silicon simulators.
set -euo pipefail
cd "$(dirname "$0")"
export IPHONEOS_DEPLOYMENT_TARGET=17.0
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
# Keep the patch and the exact upstream revision available for corresponding source.
revision=94fba7d4056796af067e6d7b2a8628099723cd26
git -C "$scratch" init -q upstream
git -C "$scratch/upstream" fetch -q --depth=1 https://github.com/jpdillingham/Soulseek.NET "$revision"
git -C "$scratch/upstream" checkout -q --detach "$revision"
git -C "$scratch/upstream" apply "$PWD/protocol/typed-waiter.patch"
git -C "$scratch/upstream" apply "$PWD/../soulseek_engine/tools/CompanionLive/protocol/passive.patch"
git -C "$scratch/upstream" apply "$PWD/protocol/filename-encoding.patch"
git -C "$scratch/upstream" apply "$PWD/protocol/peer-activity.patch"
git -C "$scratch/upstream" apply "$PWD/protocol/search-stages.patch"
framework() {
  local rid=$1 platform=$2
  local dir="$scratch/$platform/MaianDirect.framework"
  dotnet publish "-p:DirectProtocolSource=$scratch/upstream/src" MaianDirect.csproj -r "$rid" -c Release
  mkdir -p "$dir"
  cp "bin/Release/net11.0/$rid/publish/libMaianDirect.dylib" "$dir/MaianDirect"
  xcrun install_name_tool -id @rpath/MaianDirect.framework/MaianDirect "$dir/MaianDirect"
  cp "$scratch/upstream/LICENSE" "$dir/LICENSE"
  cp "$scratch/upstream/NOTICE" "$dir/UPSTREAM-NOTICE"
  cp NOTICE "$dir/NOTICE"
  cat > "$dir/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>lab.maian.direct</string>
<key>CFBundleExecutable</key><string>MaianDirect</string>
<key>CFBundleName</key><string>MaianDirect</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>$IPHONEOS_DEPLOYMENT_TARGET</string>
<key>CFBundleSupportedPlatforms</key><array><string>$platform</string></array>
</dict></plist>
PLIST
}
framework iossimulator-arm64 iPhoneSimulator
framework ios-arm64 iPhoneOS
xcodebuild -create-xcframework \
  -framework "$scratch/iPhoneOS/MaianDirect.framework" \
  -framework "$scratch/iPhoneSimulator/MaianDirect.framework" \
  -output "$scratch/MaianDirect.xcframework"
ditto "$scratch/MaianDirect.xcframework" MaianDirect.xcframework
