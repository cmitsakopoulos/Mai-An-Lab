#!/bin/bash
# Punch between Dart and the iPhone's engine, on macOS: no simulator, no
# playback, no Flutter SDK. SRC=folder tests other just_audio sources (an
# older commit's, to see the checks fail there).
set -euo pipefail
cd "$(dirname "$0")"
src=${SRC:-../../packages/just_audio/darwin/just_audio/Sources/just_audio}
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
clang -O2 -fobjc-arc -Wno-deprecated-declarations -Wno-incomplete-implementation -Ibridge_stubs -I"$src" -I"$src/include/just_audio" \
    bridge_test.m "$src/MaianEqualizer.m" "$src/MaianPunch.m" -framework AVFoundation -framework Foundation \
    -framework MediaToolbox -framework CoreMedia -o "$scratch/bridge"
TMPDIR="$scratch/" "$scratch/bridge"
