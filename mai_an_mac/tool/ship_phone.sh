#!/bin/bash
# Build the phone app and put it on the phone, in one go:
#   tool/ship_phone.sh            raise +N, build, offer, wait for "installed"
#   tool/ship_phone.sh --no-bump  build the same +N again
#   tool/ship_phone.sh --no-wait  stop once the phone has been offered it
#
# The running Companion does the work (its Updates page shows the same build):
# it raises +N in pubspec.yaml and kAppBuildNumber, rebuilds the link library
# (maian_p2p) when its source changed, runs flutter build apk, offers the APK
# and wakes the phone. The Companion is opened first if it isn't running.
set -euo pipefail
cd "$(dirname "$0")/.."

home="${MAIAN_HOME:-$HOME/Library/Application Support/MaiAn}"
answering() {
  local port
  port=$(cat "$home/ui.port" 2>/dev/null) || return 1
  curl -s -m 2 -o /dev/null -H 'x-maian: 1' "http://127.0.0.1:$port/api/state"
}

if ! answering; then
  echo "Opening Mai An Companion…"
  if [ -d "$HOME/Applications/Mai An Companion.app" ]; then
    open "$HOME/Applications/Mai An Companion.app"
  else
    open -a "Mai An Companion"
  fi
  for _ in $(seq 1 60); do
    sleep 1
    answering && break
  done
  answering || { echo "The Companion did not start." >&2; exit 1; }
fi

args=("$@")
case " ${args[*]-} " in
  *" --no-bump "*|*" --bump "*) ;;
  *) args=(--bump "${args[@]+"${args[@]}"}") ;;
esac
exec dart run bin/maian.dart build "${args[@]}"
