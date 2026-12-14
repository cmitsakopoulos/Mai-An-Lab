#!/bin/sh
# Runs the host interop test (HOST.md §6) on Linux in throwaway containers:
# the published self-contained engine and a self-contained HostInteropTest
# in plain ubuntu:24.04, with no network at all (--network none).
#
#   tools/host-interop-linux.sh [linux-arm64] [linux-x64]
#
# Needs Docker. On an Apple-silicon Mac, linux-x64 runs under emulation.
set -eu
cd "$(dirname "$0")/.."
rids="${*:-linux-arm64 linux-x64}"
port=22420
version=1
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
ENGINE_VERSION=$version ./build-host.sh "127.0.0.1:$port" $rids
status=0
for rid in $rids; do
  case "$rid" in linux-arm64) platform=linux/arm64 ;; linux-x64) platform=linux/amd64 ;;
    *) echo "Not a Linux platform: $rid" >&2; exit 2 ;; esac
  dotnet publish tools/HostInteropTest -c Release -r "$rid" --self-contained \
    -p:InvariantGlobalization=true -o "dist/interop/$rid" -nologo -v quiet
  echo "== $rid ($platform)"
  docker run --rm --platform "$platform" --network none \
    -v "$PWD/dist/host/$version/$rid:/eng:ro" -v "$PWD/dist/interop/$rid:/t:ro" \
    ubuntu:24.04 /t/HostInteropTest --engine /eng/maian-soulseek-engine --port "$port" || status=1
done
exit $status
