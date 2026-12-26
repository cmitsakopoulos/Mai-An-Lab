#!/bin/bash
# The live bitrate and the clock after a seek, on macOS AVFoundation with a
# synthetic song. No simulator, no sound, nothing beyond 127.0.0.1.
# Then the same question to the plugin's own player, through a small queue.
set -euo pipefail
cd "$(dirname "$0")"
src=../../packages/just_audio/darwin/just_audio/Sources/just_audio
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
clang -O2 -fobjc-arc -Wall -Wno-deprecated-declarations -I"$src" bitrate_test.m "$src/MaianBitrate.m" \
  -framework AVFoundation -framework Foundation -framework MediaToolbox -framework CoreMedia -o "$scratch/bitrate"
players=()
for file in "$src"/*.m; do
  # The plugin's entry needs all of Flutter; the player doesn't.
  [[ "$file" == */JustAudioPlugin.m ]] || players+=("$file")
done
clang -O2 -fobjc-arc -Wno-deprecated-declarations -Istubs -I"$src" bitrate_player_test.m "${players[@]}" \
  -framework AVFoundation -framework Foundation -framework MediaToolbox -framework CoreMedia -o "$scratch/player"
python3 bitrate_test.py "$scratch/bitrate" "$scratch/player" "$scratch"
