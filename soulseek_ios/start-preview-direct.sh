#!/bin/bash
# Runs the isolated Soulfind and independent sharing peer for the private preview.
set -euo pipefail
root="${1:-$HOME/orca/artifacts/soulseek-ios-preview/direct}"
host="${MAIAN_SOULFIND_HOST:-$(ipconfig getifaddr en0)}"
cd "$root"
if lsof -nP -iTCP:32642 -iTCP:32646 -sTCP:LISTEN >/dev/null; then
  echo "The direct fixture ports 32642 or 32646 are already in use." >&2
  exit 1
fi
server_pid=
peer_pid=
cleanup() {
  if [[ -n "$peer_pid" ]]; then kill "$peer_pid" 2>/dev/null || true; fi
  if [[ -n "$server_pid" ]]; then kill "$server_pid" 2>/dev/null || true; fi
}
trap cleanup EXIT
trap 'exit 0' INT TERM
DYLD_LIBRARY_PATH="$(brew --prefix sqlite)/lib" ./soulfind -p 32642 -d "$root/server.db" > "$root/server.log" 2>&1 &
server_pid=$!
for ((i=0; i<50; i++)); do
  kill -0 "$server_pid"
  if lsof -nP -a -p "$server_pid" -iTCP:32642 -sTCP:LISTEN >/dev/null; then break; fi
  sleep 0.1
done
DOTNET_ROLL_FORWARD=Major dotnet "$root/peer/TestPeer.dll" share \
  --server "$host:32642" --listen 32646 --user direct_tagged \
  --pass fixture-only --dir "$root/share" > "$root/peer.log" 2>&1 &
peer_pid=$!
echo "Direct preview on $host:32642. Search for Direct fixture tagged."
wait "$peer_pid"
