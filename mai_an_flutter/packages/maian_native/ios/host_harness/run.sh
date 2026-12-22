#!/bin/sh
# Builds the real TranscodeBridge.swift for the Mac against Shims.swift and
# runs main.swift's checks with synthetic audio in a temporary directory,
# then removes the build and the audio. Usage: ./run.sh [keep-dir]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
build=$(mktemp -d "${TMPDIR:-/tmp}/maian_aac_harness_build.XXXXXX")
trap 'rm -rf "$build"' EXIT
# The bridge as it ships, minus the two imports the shims stand in for.
sed -e '/^import Flutter$/d' -e '/^import UIKit$/d' \
  "$here/../Classes/TranscodeBridge.swift" > "$build/TranscodeBridge.swift"
xcrun swiftc -O -module-name HostHarness -o "$build/harness" \
  "$here/Shims.swift" "$build/TranscodeBridge.swift" "$here/main.swift"
"$build/harness" "$@"
