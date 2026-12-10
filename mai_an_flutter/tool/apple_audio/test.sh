#!/bin/bash
# Render the same AVAudioMix used by the iOS player with macOS AVFoundation.
set -euo pipefail
cd "$(dirname "$0")"
src=../../packages/just_audio/darwin/just_audio/Sources/just_audio
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
ffmpeg -loglevel error -f lavfi -i 'sine=frequency=1000:sample_rate=48000:duration=1' -ac 2 "$scratch/tone.wav"
clang -O2 -fobjc-arc -Wno-deprecated-declarations -I"$src" render_test.m \
  "$src/MaianEqualizer.m" "$src/MaianPunch.m" -framework AVFoundation \
  -framework Foundation -framework MediaToolbox -framework CoreMedia -o "$scratch/render"
"$scratch/render" "$scratch/tone.wav"
