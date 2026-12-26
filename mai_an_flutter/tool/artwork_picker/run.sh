#!/bin/sh
# Run from a checkout on a Mac with Flutter, CocoaPods (xcodeproj
# gem), Xcode and an iOS simulator runtime. Only the newly created device
# receives the test app and synthetic images.
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/artwork-ui.XXXXXX")
device=
cleanup() {
  if [ -n "$device" ]; then
    xcrun simctl shutdown "$device" || true
    xcrun simctl delete "$device"
  fi
  rm -rf "$work"
}
trap cleanup EXIT
# Build both the app and the UI test from the same committed revision.
git -C .. archive HEAD mai_an_flutter mai_an_core | tar -xf - -C "$work"
here="$work/mai_an_flutter/tool/artwork_picker"
cp "$here/ArtworkUITests.swift" "$work/"
(
  cd "$work"
  if ! ruby -rxcodeproj -e '' 2>/dev/null && command -v brew >/dev/null; then
    export GEM_HOME="$(brew --prefix cocoapods)/libexec"
  fi
  ruby "$here/project.rb"
)
(
  cd "$work/mai_an_flutter"
  flutter pub get --offline
  MAIAN_IOS_P2P=0 MAIAN_IOS_DIRECT=0 flutter build ios --simulator --debug \
    --no-pub --no-codesign -t tool/artwork_picker/main.dart
)
cd "$work"
xcodebuild -project PhotoChecks.xcodeproj -scheme PhotoChecks -jobs 1 \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath Derived \
  CODE_SIGNING_ALLOWED=NO ARCHS="$(uname -m)" ONLY_ACTIVE_ARCH=YES build-for-testing
device=$(xcrun simctl create ArtworkFixture com.apple.CoreSimulator.SimDeviceType.iPhone-16)
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device"
xcrun simctl addmedia "$device" Magenta.png Cyan.png
xcrun simctl install "$device" mai_an_flutter/build/ios/iphonesimulator/Runner.app
xcodebuild test-without-building -xctestrun Derived/Build/Products/*.xctestrun \
  -destination "platform=iOS Simulator,id=$device" -jobs 1 -parallel-testing-enabled NO
