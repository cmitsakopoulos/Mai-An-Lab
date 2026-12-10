#!/bin/bash
# Plan 5.1, N0: iroh against plain HTTP between the phone and this Mac, on
# the same Wi-Fi: the measurement Q1 waits for ("as long as the speeds stay
# the same").
#
#   maian_p2p/tool/link_bench_phone.sh [MiB] [runs]     defaults: 256 MiB, 3
#
# Needs the phone on adb (USB debugging) and on the Mac's Wi-Fi, and the
# Android build of the tool:
#   ANDROID_NDK_HOME=… cargo ndk -t arm64-v8a --platform 24 build --release --bin maian-p2p
#
# The Mac serves a file over HTTP and through `maian-p2p serve`; the phone
# fetches it straight and through `maian-p2p dial` (the code the app runs).
# Mac → phone only: the direction that is slow on the Mac (see
# link_bench.sh). Prints MB/s per run and the CPU seconds each end used.
# MAC_IP=… overrides the address the phone fetches from (default: en0's).
set -euo pipefail
cd "$(dirname "$0")/.."
mib=${1:-256}
runs=${2:-3}
bin=target/release/maian-p2p
pbin=target/aarch64-linux-android/release/maian-p2p
dir=/data/local/tmp
[[ -x $bin && -f $pbin ]] || { echo "build both first (see the top of this file)" >&2; exit 1; }
[[ $(adb get-state 2>/dev/null) == device ]] || { echo "no phone on adb" >&2; exit 1; }
mac_ip=${MAC_IP:-$(ipconfig getifaddr en0 || true)}
[[ -n $mac_ip ]] || { echo "no address on en0: set MAC_IP" >&2; exit 1; }

tmp=$(mktemp -d)
pids=()
ppid_dial=
cleanup() {
  [[ -n $ppid_dial ]] && adb shell "kill $ppid_dial" 2>/dev/null || true
  adb shell "rm -f $dir/maian-p2p $dir/maian-dial.log" 2>/dev/null || true
  for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done
  rm -rf "$tmp"
}
trap cleanup EXIT

port() { python3 -c 'import socket;s=socket.socket();s.bind(("",0));print(s.getsockname()[1])'; }
http=$(port)
local_http=$(port)
tun=40765

mkfile -n "${mib}m" "$tmp/blob"
# Two servers: the LAN one for plain HTTP, a loopback one behind the tunnel
# (the app's tunnel also targets loopback).
python3 -m http.server "$http" --bind 0.0.0.0 --directory "$tmp" >/dev/null 2>&1 &
pids+=($!)
python3 -m http.server "$local_http" --bind 127.0.0.1 --directory "$tmp" >/dev/null 2>&1 &
pids+=($!)

s_out=$("$bin" keygen)
s_secret=$(awk '$1=="secret"{print $2}' <<<"$s_out")
s_id=$(awk '$1=="id"{print $2}' <<<"$s_out")
"$bin" serve "$s_secret" "127.0.0.1:$local_http" '*' >"$tmp/serve.log" 2>&1 &
serve_pid=$!; pids+=($serve_pid)

adb push "$pbin" "$dir/maian-p2p" >/dev/null
adb shell "chmod 755 $dir/maian-p2p"
d_secret=$(adb shell "$dir/maian-p2p keygen" | awk '$1=="secret"{print $2}' | tr -d '\r')
ppid_dial=$(adb shell "cd $dir && (nohup ./maian-p2p dial $d_secret $s_id 127.0.0.1:$tun > maian-dial.log 2>&1 &) ; sleep 1; pidof maian-p2p" | tr -d '\r' | awk '{print $1}')
[[ -n $ppid_dial ]] || { echo "dial did not start on the phone"; exit 1; }

echo "phone: $(adb shell getprop ro.product.model | tr -d '\r'), Mac at $mac_ip"
# Which of the phone's interfaces reaches the Mac: its Wi-Fi (wlan0) or its
# hotspot, with the Mac as a client (ap_*).
via=$(adb shell "ip route get $mac_ip" | tr -d '\r' | awk '{for(i=1;i<NF;i++) if($i=="dev") print $(i+1)}' | head -1)
case $via in
  wlan*) echo "via the phone's Wi-Fi ($via): $(adb shell dumpsys wifi | grep -m1 mWifiInfo | grep -oE '(Wi-Fi standard|Link speed|Frequency): [^,]+' | head -3 | paste -sd, -)" ;;
  ap*)   echo "via the phone's hotspot ($via), the Mac a client of it" ;;
  *)     echo "via ${via:-?}" ;;
esac
echo "waiting for a direct path…"
for _ in $(seq 1 30); do
  sleep 2
  adb shell "tail -1 $dir/maian-dial.log" | grep -q '"selected":{[^}]*"kind":"direct"' && break
done
adb shell "tail -1 $dir/maian-dial.log" | grep -q '"selected":{[^}]*"kind":"direct"' \
  || { echo "no direct path after 60 s:"; adb shell "tail -1 $dir/maian-dial.log"; exit 1; }
adb shell "tail -1 $dir/maian-dial.log" | python3 -c 'import json,sys; p=json.loads(sys.stdin.read())["path"]["selected"]; print("path:", p["addr"], p["rtt_ms"], "ms")'

mac_cpu() { ps -o time= -p "$1" | awk -F'[:.]' '{ if (NF==4) print $1*3600+$2*60+$3+$4/100; else print $1*60+$2+$3/100 }'; }
# utime + stime, in the kernel's 100 Hz ticks.
phone_cpu() { adb shell "cat /proc/$1/stat" | awk '{print ($14+$15)/100}'; }
fetch() { adb shell "$dir/maian-p2p fetch $1 /blob" | tr -d '\r' | awk '{print $(NF-1)}'; }

echo "$mib MiB, $runs runs, Mac → phone (MB/s)"
printf 'plain HTTP: '
for _ in $(seq "$runs"); do printf '%s ' "$(fetch "$mac_ip:$http")"; done; echo
a0=$(mac_cpu $serve_pid); b0=$(phone_cpu "$ppid_dial")
printf 'iroh:       '
for _ in $(seq "$runs"); do printf '%s ' "$(fetch "127.0.0.1:$tun")"; done; echo
a1=$(mac_cpu $serve_pid); b1=$(phone_cpu "$ppid_dial")
awk -v a0="$a0" -v a1="$a1" -v b0="$b0" -v b1="$b1" -v n="$runs" -v m="$mib" \
  'BEGIN { g=n*m/1024; printf "tunnel CPU per GiB: Mac %.1f s, phone %.1f s\n", (a1-a0)/g, (b1-b0)/g }'
