#!/bin/bash
# The host side of the real-app simulator trial (integration_test/
# iphone_auto_connect_trial_test.dart): loopback Soulfind, the relay the app
# logs in through (PORT), the resolver (PORT+1), PEERS synthetic peers in
# groups (peers.py, CROWD=S,A for the crowded query) and the slow album peer.
# Runs until stopped. Usage: sim_fixture.sh OUT PEERS
set -euo pipefail
out=$1 peers=$2
here=$(cd "$(dirname "$0")" && pwd)
port=${PORT:-44652}
server=$((port + 10))
mkdir -p "$out"
ulimit -n 10240
DYLD_LIBRARY_PATH="$(brew --prefix sqlite)/lib" "$SOULFIND" -d "$out/server.db" -p "$server" >"$out/soulfind.log" 2>&1 &
pids=$!
trap 'kill $pids 2>/dev/null || true' EXIT
until nc -z 127.0.0.1 "$server" 2>/dev/null; do sleep 0.2; done
python3 "$here/relay.py" "$port" "$server" >"$out/relay.log" 2>&1 & pids="$pids $!"
python3 "$here/dns.py" $((port + 1)) >"$out/dns.log" 2>&1 & pids="$pids $!"
CROWD=${CROWD:-0,0} "$PEER_PYTHON" "$here/peers.py" "$peers" $((port + 400)) "$server" >"$out/peers.log" 2>&1 & pids="$pids $!"
[[ -f "$out/slow.flac" ]] || ffmpeg -v error -f lavfi -i "anoisesrc=d=40:c=pink:a=0.3" -c:a flac "$out/slow.flac"
SLOW_PORT=$((port + 300)) SLOW_SERVER=$server "$PEER_PYTHON" "$here/slow_peer.py" "$out/slow.flac" >"$out/slow.log" 2>&1 & pids="$pids $!"
until grep -q '"started"' "$out/peers.log" 2>/dev/null; do sleep 0.5; done
echo "fixture ready: app port $port, resolver $((port + 1)), album size $(stat -f %z "$out/slow.flac")"
wait
