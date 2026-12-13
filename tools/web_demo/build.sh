#!/bin/bash
# Builds the Mai An phone app's real UI for the web, with a demo backend.
# Usage: build.sh [Mai-An-Lab checkout] [--release|--profile]
# Needs flutter on PATH (or FLUTTER=/path/to/flutter/bin) and gh for the SQLite WASM.
set -euo pipefail
[ -n "${FLUTTER:-}" ] && export PATH=$FLUTTER:$PATH
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=$(cd "${1:-$HERE/../..}" && pwd)
OUT=$HERE/work
rm -rf "$OUT" && mkdir -p "$OUT"
rsync -a --exclude build --exclude .dart_tool --exclude android --exclude ios --exclude macos \
  "$SRC/mai_an_flutter" "$SRC/mai_an_core" "$OUT/"
cp -R "$HERE/shims" "$OUT/maian_web_shims"
rsync -a "$HERE/overlay/" "$OUT/mai_an_flutter/"
python3 "$HERE/web_patches.py" "$OUT"
# Point the platform imports at the web stand-ins.
find "$OUT/mai_an_flutter/lib" "$OUT/mai_an_core/lib" -name '*.dart' -print0 | xargs -0 perl -pi -e '
  s#import \x27dart:io\x27#import \x27package:maian_web_shims/io.dart\x27#;
  s#import \x27dart:isolate\x27#import \x27package:maian_web_shims/isolate.dart\x27#;
  s#import \x27dart:ffi\x27;#import \x27package:maian_web_shims/ffi.dart\x27;#;
  s#import \x27package:ffi/ffi.dart\x27;##;
  s#import \x27package:sqlite3/sqlite3.dart\x27#import \x27package:maian_web_shims/sqlite3.dart\x27#;
'
for p in mai_an_flutter mai_an_core; do
  perl -0pi -e 's#\ndependencies:\n#\ndependencies:\n  maian_web_shims:\n    path: ../maian_web_shims\n#' "$OUT/$p/pubspec.yaml"
done
cd "$OUT/mai_an_flutter"
flutter create --platforms web --project-name mai_an_lab . >/dev/null
flutter pub get >/dev/null
flutter build web "${2:---release}" -t lib/main_demo.dart --no-web-resources-cdn
# The WASM build of SQLite that matches the locked package version.
V=$(awk '/^  sqlite3:/{f=1} f&&/version:/{gsub(/"/,"",$2);print $2;exit}' pubspec.lock)
mkdir -p "$HERE/assets/$V"
[ -f "$HERE/assets/$V/sqlite3.wasm" ] || gh release download "sqlite3-$V" -R simolus3/sqlite3.dart -p sqlite3.wasm -D "$HERE/assets/$V"
cp "$HERE/assets/$V/sqlite3.wasm" build/web/
