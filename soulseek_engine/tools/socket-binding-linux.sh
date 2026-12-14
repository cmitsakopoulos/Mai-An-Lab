#!/bin/sh
# tools/SocketBindingTest on Linux (SO_BINDTODEVICE), in two throwaway
# containers on an internal Docker network (no route out): a far peer that
# listens, and the test, which must reach it only through eth0.
#
#   tools/socket-binding-linux.sh [linux-arm64] [linux-x64]
set -eu
cd "$(dirname "$0")/.."
rids="${*:-linux-arm64 linux-x64}"
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
net=maian-bindtest-$$
docker network create --internal "$net" >/dev/null
cleanup() { docker rm -f "far-$$" >/dev/null 2>&1 || true; docker network rm "$net" >/dev/null 2>&1 || true; }
trap cleanup EXIT
status=0
for rid in $rids; do
  case "$rid" in linux-arm64) platform=linux/arm64 ;; linux-x64) platform=linux/amd64 ;;
    *) echo "Not a Linux platform: $rid" >&2; exit 2 ;; esac
  dotnet publish tools/SocketBindingTest -c Release -r "$rid" --self-contained -o "dist/bindtest/$rid" -nologo -v quiet
  docker rm -f "far-$$" >/dev/null 2>&1 || true
  docker run -d --name "far-$$" --platform "$platform" --network "$net" \
    -v "$PWD/dist/bindtest/$rid:/t:ro" ubuntu:24.04 /t/SocketBindingTest --serve 9000 >/dev/null
  far_ip="$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "far-$$")"
  echo "== $rid ($platform), far peer $far_ip:9000"
  docker run --rm --platform "$platform" --network "$net" -v "$PWD/dist/bindtest/$rid:/t:ro" \
    ubuntu:24.04 /t/SocketBindingTest --peer "$far_ip:9000" --far-if eth0 || status=1
done
exit $status
