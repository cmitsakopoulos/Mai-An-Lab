#!/bin/sh
# Builds the real MaianNotifications.swift for the Mac against host shims and
# runs notifications_main.swift's checks without signing or a device.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
build=$(mktemp -d "${TMPDIR:-/tmp}/maian_notif_harness_build.XXXXXX")
trap 'rm -rf "$build"' EXIT
sed -e '/^import Flutter$/d' -e '/^import UIKit$/d' -e 's/, \.ephemeral//g' \
  "$here/../Classes/MaianNotifications.swift" > "$build/MaianNotifications.swift"
xcrun swiftc -O -module-name NotificationsHarness -o "$build/harness" \
  "$here/Shims.swift" "$build/MaianNotifications.swift" "$here/notifications_main.swift"
"$build/harness" "$@"
