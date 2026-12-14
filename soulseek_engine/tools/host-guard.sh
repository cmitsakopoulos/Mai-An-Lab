#!/bin/sh
# The host engine in its guarded VPN mode on this computer (HOST.md §4, §6):
# tools/HostGuardTest's local scenario, the engine bound to the loopback
# interface against loopback fixtures. Nothing leaves this computer.
#
#   tools/host-guard.sh                    build (framework-dependent) and test
#   tools/host-guard.sh --published FILE   a published engine built for 127.0.0.1:22420
set -eu
cd "$(dirname "$0")/.."
port=22420
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 DOTNET_ROLL_FORWARD=Major
if [ "${1:-}" = "--published" ]; then
  engine="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
else
  dotnet build host -c Release -p:SoulseekServer="127.0.0.1:$port" -nologo -v quiet
  engine="$(pwd)/host/bin/Release/net10.0/maian-soulseek-engine.dll"
fi
lo="lo0"; [ "$(uname)" = "Linux" ] && lo="lo"
dotnet run --project tools/HostGuardTest -c Release -- --scenario local --vpn-if "$lo" --engine "$engine" --port "$port"
