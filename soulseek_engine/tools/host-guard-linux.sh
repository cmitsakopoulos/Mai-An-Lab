#!/bin/sh
# The published host engine in its guarded VPN mode on Linux (HOST.md §4, §6),
# in throwaway ubuntu:24.04 containers, never with a route out:
#
#   local:  one container, no network at all; the engine bound to lo.
#   remote: an internal Docker network; fixtures (server + peer) in one
#           container, the engine in another, bound to eth0 and given the
#           server's numeric address (its build names a server it can't
#           resolve). Mid-download the script disconnects the engine's
#           container from the network: the session must end at once.
#
#   tools/host-guard-linux.sh [linux-arm64] [linux-x64]
set -eu
cd "$(dirname "$0")/.."
rids="${*:-linux-arm64 linux-x64}"
port=22420
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
ENGINE_VERSION=2 ./build-host.sh "127.0.0.1:$port" $rids        # local: a loopback server build
ENGINE_VERSION=3 ./build-host.sh "fixture.test:$port" $rids     # remote: a name it must not resolve
net="maian-guard-$$"
docker network create --internal "$net" >/dev/null
cleanup() { docker rm -f "fx-$$" "eng-$$" >/dev/null 2>&1 || true; docker network rm "$net" >/dev/null 2>&1 || true; }
trap cleanup EXIT
status=0
for rid in $rids; do
  case "$rid" in linux-arm64) platform=linux/arm64 ;; linux-x64) platform=linux/amd64 ;;
    *) echo "Not a Linux platform: $rid" >&2; exit 2 ;; esac
  for p in HostGuardTest FixtureServer; do
    dotnet publish "tools/$p" -c Release -r "$rid" --self-contained -o "dist/guardtest/$rid/$p" -nologo -v quiet
  done
  t="$PWD/dist/guardtest/$rid"

  echo "== $rid local ($platform, --network none)"
  docker run --rm --platform "$platform" --network none --user 65534:65534 --cap-drop ALL \
    -v "$PWD/dist/host/2/$rid:/eng:ro" -v "$t:/t:ro" \
    ubuntu:24.04 /t/HostGuardTest/HostGuardTest --scenario local --vpn-if lo --engine /eng/maian-soulseek-engine --port "$port" \
    || status=1

  echo "== $rid remote ($platform, internal network, interface pulled mid-job)"
  docker rm -f "fx-$$" "eng-$$" >/dev/null 2>&1 || true
  docker run -d --name "fx-$$" --platform "$platform" --network "$net" -v "$t:/t:ro" \
    ubuntu:24.04 /t/FixtureServer/FixtureServer --bind auto --port "$port" --with-peer >/dev/null
  fx="$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "fx-$$")"
  i=0; until docker logs "fx-$$" 2>&1 | grep -q '^ready'; do i=$((i+1)); [ $i -gt 60 ] && break; sleep 1; done
  docker run -d --name "eng-$$" --platform "$platform" --network "$net" --user 65534:65534 --cap-drop ALL \
    -v "$PWD/dist/host/3/$rid:/eng:ro" -v "$t:/t:ro" \
    ubuntu:24.04 /t/HostGuardTest/HostGuardTest --scenario remote --vpn-if eth0 --fixtures "$fx" \
    --engine /eng/maian-soulseek-engine --port "$port" >/dev/null
  i=0; until docker logs "eng-$$" 2>&1 | grep -q READY_FOR_LOSS; do
    i=$((i+1)); if [ $i -gt 180 ] || [ "$(docker inspect -f '{{.State.Running}}' "eng-$$")" != true ]; then break; fi; sleep 1
  done
  docker network disconnect "$net" "eng-$$" 2>/dev/null && echo "     (disconnected the engine's container from $net)"
  code="$(docker wait "eng-$$")"
  docker logs "eng-$$" 2>&1 | grep -v '^READY_FOR_LOSS'
  [ "$code" = 0 ] || status=1
done
exit $status
