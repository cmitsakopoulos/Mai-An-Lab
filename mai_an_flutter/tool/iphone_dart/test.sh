#!/bin/bash
# Runs a test with the app's own iPhone branches: a copy of the app in which
# Platform.isIOS is true (iphone_io.dart). On this computer, with no
# simulator, iPhone or network.
#   FLUTTER=/path/to/flutter tool/iphone_dart/test.sh [test ...]
# OLD=<commit> takes the app's code from that commit and the tests from here,
# to see them fail on it. KEEP=<new folder> keeps the copy.
set -euo pipefail
cd "$(dirname "$0")"
here=$PWD
top=$(git rev-parse --show-toplevel)
flutter=${FLUTTER:-flutter}
tests=("$@")
[[ $# -gt 0 ]] || tests=(test/iphone_sound_test.dart)
if [[ -n "${KEEP:-}" ]]; then
    mkdir "$KEEP"
    copy=$(cd "$KEEP" && pwd)
else
    copy=$(mktemp -d)
    trap 'rm -rf "$copy"' EXIT
fi
if [[ -n "${OLD:-}" ]]; then
    git -C "$top" archive "$OLD" mai_an_flutter mai_an_core | tar -x -C "$copy"
    rsync -a --delete "$top/mai_an_flutter/test/" "$copy/mai_an_flutter/test/"
else
    (cd "$top" && git ls-files -z -co --exclude-standard mai_an_flutter mai_an_core | rsync -a --from0 --files-from=- . "$copy/")
fi
cd "$copy/mai_an_flutter"
cp "$here/iphone_io.dart" packages/maian_native/lib/
find lib packages/maian_native/lib "${tests[@]}" -name '*.dart' ! -name iphone_io.dart -exec \
    perl -pi -e "s{^import 'dart:io'}{import 'package:maian_native/iphone_io.dart'}" {} +
"$flutter" pub get --offline > pub.log || { cat pub.log; exit 1; }
"$flutter" test --no-pub "${tests[@]}"
