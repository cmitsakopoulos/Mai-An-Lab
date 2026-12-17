#!/bin/bash
# One SearchPressure run: loopback Soulfind, PEERS synthetic peers and the
# harness with its descriptor limit at FD_LIMIT. Output in OUT.
# Usage: run.sh OUT PEERS FD_LIMIT [EXPECT]
# Needs SOULFIND (the Soulfind binary), PEER_PYTHON (a Python with
# pynicotine) and a build of this project.
set -euo pipefail
out=$1 peers=$2 limit=$3 expect=${4:-}
here=$(cd "$(dirname "$0")" && pwd)
port=${PORT:-41652}
mkdir -p "$out"
ulimit -n 10240
DYLD_LIBRARY_PATH="$(brew --prefix sqlite)/lib" "$SOULFIND" -d "$out/server.db" -p "$port" >"$out/soulfind.log" 2>&1 &
server=$!
until nc -z 127.0.0.1 "$port" 2>/dev/null; do sleep 0.2; done
"$PEER_PYTHON" "$here/peers.py" "$peers" $((port + 400)) "$port" >"$out/peers.log" 2>&1 &
crowd=$!
python3 "$here/relay.py" $((port + 5)) "$port" >"$out/relay.log" 2>&1 &
relay=$!
until nc -z 127.0.0.1 $((port + 5)) 2>/dev/null; do sleep 0.2; done
slow_size=0
if [[ -n "${SLOW:-}" ]]; then
  # One generated recording, served slowly while the searches run.
  [[ -f "$out/slow.flac" ]] || ffmpeg -v error -f lavfi -i "anoisesrc=d=40:c=pink:a=0.3" -c:a flac "$out/slow.flac"
  slow_size=$(stat -f %z "$out/slow.flac")
  SLOW_PORT=$((port + 300)) SLOW_SERVER=$port "$PEER_PYTHON" "$here/slow_peer.py" "$out/slow.flac" >"$out/slow.log" 2>&1 &
  slow=$!
  trap 'kill $crowd $relay $server $slow 2>/dev/null || true' EXIT
fi
trap 'kill $crowd $relay $server 2>/dev/null || true' EXIT
until grep -q '"started"' "$out/peers.log" 2>/dev/null; do sleep 0.5; done
sleep ${SETTLE:-8}
SLOW_SIZE=$slow_size PEERS="$peers" DOTNET_ThreadPool_ThreadTimeoutMs=600000 dotnet "${HARNESS_DLL:-$here/bin/Debug/net11.0/SearchPressure.dll}" "$out/work" $((port + 5)) $((port + 1)) "$limit" $expect \
  >"$out/harness.log" 2>&1
status=$?
grep -E '"stage":"(limits|online|search|after-first|before-delayed|ended|PASS|FAIL)"' "$out/harness.log" || true
exit $status
