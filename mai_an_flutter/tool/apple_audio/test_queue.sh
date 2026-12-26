#!/bin/bash
# Queued songs through the plugin's own player on macOS: no gap, every sample,
# and Punch's meter on the song that is heard. No simulator, no sound, nothing
# beyond 127.0.0.1. Its clocks are real: run it alone. Names pick scenarios.
set -euo pipefail
cd "$(dirname "$0")"
src=../../packages/just_audio/darwin/just_audio/Sources/just_audio
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/src" "$scratch/songs"
cp -R "$src"/ "$scratch/src"
# The parts that only the iPhone builds, here too.
sed -i '' 's/^#if TARGET_OS_IOS$/#if 1/' "$scratch"/src/*.m
sources=()
for file in "$scratch"/src/*.m; do
  # queue_test.m includes this one, to run the same effects by hand.
  [[ "$file" == */MaianEqualizer.m ]] || sources+=("$file")
done
frameworks=(-framework AVFoundation -framework Foundation -framework MediaToolbox -framework CoreMedia -framework CoreAudio)
clang -O2 -fobjc-arc -dynamiclib queue/capture.m "${frameworks[@]}" -o "$scratch/capture.dylib"
clang -O2 -fobjc-arc -Wno-deprecated-declarations -Wno-objc-protocol-method-implementation -Iqueue/stubs -I"$scratch/src" -include queue/stubs/plugin.h \
  queue_test.m "${sources[@]}" "$scratch/capture.dylib" "${frameworks[@]}" -o "$scratch/queue"
python3 queue/run.py "$scratch/queue" "$scratch/capture.dylib" "$scratch/songs" "$@"
