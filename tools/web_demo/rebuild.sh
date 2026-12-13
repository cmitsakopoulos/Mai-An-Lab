#!/bin/bash
# Quick rebuild into the existing work dir.
set -e
H=$(cd "$(dirname "$0")" && pwd)
rsync -a "$H/overlay/" "$H/work/mai_an_flutter/"
cp "$H"/shims/lib/*.dart "$H/work/maian_web_shims/lib/"
cp "$H/shims/pubspec.yaml" "$H/work/maian_web_shims/"
cd "$H/work/mai_an_flutter"
[ -n "${FLUTTER:-}" ] && export PATH=$FLUTTER:$PATH
flutter build web ${1:---profile} -t lib/main_demo.dart --no-web-resources-cdn 2>&1 | grep -E "Error|error|✓" | grep -v "^#" | head -20
cp "$H"/assets/*/sqlite3.wasm build/web/
