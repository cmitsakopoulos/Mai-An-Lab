#!/bin/bash
# Punch and the EQ on the iPhone against Android's and the Companion's own sources, on
# synthetic sound. Needs node and numpy, and for Android's a JDK and
# KOTLINC=/path/to/kotlinc (2.1 was used; without it that half is skipped).
# KEEP=folder keeps the scenarios and what came out.
set -euo pipefail
cd "$(dirname "$0")"
app=../../..
src=$app/packages/just_audio/darwin/just_audio/Sources/just_audio
android=$app/packages/maian_native/android/src/main/kotlin/com/flet/flet_audio_service/PunchProcessor.kt
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
out=${KEEP:-$scratch/out}
mkdir -p "$out"
python3 parity.py write "$out"
python3 eq.py write "$scratch/eq.json"
jobs=()
{ clang -O2 -fobjc-arc -I"$src" iphone.m -framework Foundation -o "$scratch/iphone" && "$scratch/iphone" "$out"; } & jobs+=($!)
{ clang -O2 -fobjc-arc -Wno-deprecated-declarations -I"$src" eq_iphone.m -framework AVFoundation -framework Foundation \
    -framework MediaToolbox -framework CoreMedia -o "$scratch/eq" && "$scratch/eq" "$scratch/eq.json" > "$scratch/eq.iphone"; } & jobs+=($!)
node eq_companion.mjs "$scratch/eq.json" $app/../mai_an_mac/src/ui/sound_graph.dart > "$scratch/eq.companion" & jobs+=($!)
node companion.mjs "$out" $app/../mai_an_mac/src/ui/punch_worklet.dart & jobs+=($!)
if [[ -n "${KOTLINC:-}" ]]; then
    { "$KOTLINC" -nowarn stubs/*.kt "$android" Reference.kt -include-runtime -d "$scratch/ref.jar" &&
        java -cp "$scratch/ref.jar" ReferenceKt "$out"; } & jobs+=($!)
fi
for job in "${jobs[@]}"; do wait "$job"; done
result=0
python3 parity.py check "$out" || result=1
python3 eq.py check "$scratch/eq.json" "$scratch/eq.iphone" "$scratch/eq.companion" || result=1
exit $result
