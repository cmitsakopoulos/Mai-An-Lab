#!/bin/bash
# Plan 5.1, N0: how much the iroh tunnel costs against plain HTTP.
#
#   maian_p2p/tool/link_bench.sh [MiB] [runs]     defaults: 512 MiB, 3 runs
#
# On one Mac: a file served over HTTP, fetched straight and then through
# `maian-p2p serve` + `dial` (the same code the apps use). Both ends share
# the machine, so this is iroh's ceiling (QUIC, encryption, copying), not
# Wi-Fi. The phone's bench (Settings → Developer) measures the real link.
#
# Prints MB/s per run and the CPU seconds the two tunnel processes used.
set -euo pipefail
cd "$(dirname "$0")/.."
mib=${1:-512}
runs=${2:-3}
bin=${BIN:-target/release/maian-p2p}
[[ -x $bin ]] || { echo "build it first: cargo build --release --bin maian-p2p" >&2; exit 1; }

tmp=$(mktemp -d)
pids=()
cleanup() { for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done; rm -rf "$tmp"; }
trap cleanup EXIT
[[ -n ${KEEP_LOGS:-} ]] && trap 'cp "$tmp"/*.log "$KEEP_LOGS"/; cleanup' EXIT

port() { python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])'; }
http=$(port)
tun=$(port)

mkfile -n "${mib}m" "$tmp/blob" 2>/dev/null || dd if=/dev/zero of="$tmp/blob" bs=1m count="$mib" 2>/dev/null
python3 -m http.server "$http" --bind 127.0.0.1 --directory "$tmp" >/dev/null 2>&1 &
pids+=($!)

key() { "$bin" keygen | awk -v k="$1" '$1==k{print $2}'; }
s_out=$("$bin" keygen); s_secret=$(awk '$1=="secret"{print $2}' <<<"$s_out"); s_id=$(awk '$1=="id"{print $2}' <<<"$s_out")
d_secret=$(key secret)

"$bin" serve "$s_secret" "127.0.0.1:$http" '*' >"$tmp/serve.log" 2>&1 &
serve_pid=$!; pids+=($serve_pid)
"$bin" dial "$d_secret" "$s_id" "127.0.0.1:$tun" >"$tmp/dial.log" 2>&1 &
dial_pid=$!; pids+=($dial_pid)

echo "waiting for a direct path…"
for _ in $(seq 1 30); do
  sleep 2
  grep -q '"selected":{[^}]*"kind":"direct"' "$tmp/dial.log" && break
done
grep -q '"selected":{[^}]*"kind":"direct"' "$tmp/dial.log" \
  || { echo "no direct path after 60 s:"; tail -2 "$tmp/dial.log"; exit 1; }

cpu() { ps -o time= -p "$1" | awk -F'[:.]' '{ if (NF==4) print $1*3600+$2*60+$3+$4/100; else print $1*60+$2+$3/100 }'; }
# PAR=n fetches n copies at once and reports their total.
fetch() {
  local i
  for i in $(seq "${PAR:-1}"); do curl -s -o /dev/null -w '%{speed_download}\n' "http://127.0.0.1:$1/blob" & done | awk '{t+=$1} END {printf "%.0f", t/1e6}'
}

echo "$mib MiB, $runs runs, ${PAR:-1} at once (MB/s)"
printf 'plain HTTP: '
for _ in $(seq "$runs"); do printf '%s ' "$(fetch "$http")"; done; echo
a0=$(cpu $serve_pid); b0=$(cpu $dial_pid)
printf 'iroh:       '
for _ in $(seq "$runs"); do printf '%s ' "$(fetch "$tun")"; done; echo
a1=$(cpu $serve_pid); b1=$(cpu $dial_pid)
awk -v a0="$a0" -v a1="$a1" -v b0="$b0" -v b1="$b1" -v n="$((runs * ${PAR:-1}))" -v m="$mib" \
  'BEGIN { printf "tunnel CPU: serve %.1f s, dial %.1f s for %d MiB (%.2f s per GiB, both ends)\n", a1-a0, b1-b0, n*m, (a1-a0+b1-b0)/(n*m/1024) }'
