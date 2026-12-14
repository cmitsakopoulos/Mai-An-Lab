#!/bin/sh
# Builds the host engine for the loopback fixture server and runs
# tools/HostInteropTest against it (HOST.md §6). Nothing leaves this computer.
#
#   tools/host-interop.sh                    build (framework-dependent) and test
#   tools/host-interop.sh --published FILE   test a published engine binary,
#                                            built with ./build-host.sh 127.0.0.1:22420
set -eu
cd "$(dirname "$0")/.."
port=22420
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
# The tools target .NET 10; a newer runtime runs them too.
export DOTNET_ROLL_FORWARD=Major

if [ "${1:-}" = "--published" ]; then
  engine="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
else
  dotnet build host -c Release -p:SoulseekServer="127.0.0.1:$port" -nologo -v quiet
  engine="$(pwd)/host/bin/Release/net10.0/maian-soulseek-engine.dll"
fi
dotnet run --project tools/HostInteropTest -c Release -- --engine "$engine" --port "$port"
