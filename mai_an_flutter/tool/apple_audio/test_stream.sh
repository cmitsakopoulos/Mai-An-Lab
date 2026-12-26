#!/bin/bash
# Run the iOS plugin on an already booted simulator, without installing an app.
set -euo pipefail
cd "$(dirname "$0")"
: "${FLUTTER_ROOT:?Set FLUTTER_ROOT to the Flutter SDK directory}"
device=${1:?Pass the UUID of a booted iOS simulator}
src=../../packages/just_audio/darwin/just_audio/Sources/just_audio
framework="$FLUTTER_ROOT/bin/cache/artifacts/engine/ios/Flutter.xcframework/ios-arm64_x86_64-simulator"
scratch=$(mktemp -d /tmp/maian-stream.XXXXXXXX)
trap 'rm -rf "$scratch"' EXIT
cc=(xcrun --sdk iphonesimulator clang -target "$(uname -m)-apple-ios17.0-simulator"
    -isysroot "$(xcrun --sdk iphonesimulator --show-sdk-path)" -O2 -fobjc-arc -Wno-deprecated-declarations
    -I"$src" -F"$framework")
sources=()
for file in "$src"/*.m; do
    if [[ "$file" != "$src/MaianEqualizer.m" ]]; then
        sources+=("$file")
    fi
done
"${cc[@]}" -DMTAudioProcessingTapCreate=ProbeCreateTap \
    -DMTAudioProcessingTapGetSourceAudio=ProbeSourceAudio -c "$src/MaianEqualizer.m" -o "$scratch/eq.o"
"${cc[@]}" stream_test.m "${sources[@]}" "$scratch/eq.o" -framework Flutter -Wl,-rpath,"$framework" \
    -framework Foundation -framework AVFoundation -framework MediaToolbox -framework CoreMedia -o "$scratch/stream"
# The last 12 seconds alternate a quiet tone and a rise to the original level.
ffmpeg -loglevel error -f lavfi -i 'sine=frequency=1000:sample_rate=48000:duration=120' \
    -af "volume='if(lt(t,108)+gte(mod(t,1),0.8),1,0.1)':eval=frame" -sample_fmt s16 "$scratch/tone.flac"
python3 stream_fixture.py "$scratch/tone.flac" xcrun simctl spawn "$device" "$scratch/stream"
