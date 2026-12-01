#!/bin/sh
# Builds the engine APK for testing against Soulfind on this Mac.
#
#   ./build.sh               server = this Mac's Wi-Fi address, port 2242
#   ./build.sh host:port     another server (server.slsknet.org:2271 for
#                            the real network; see SOULSEEK_M3_M4_PLAN.md)
#
# The APK lands in bin/Release/net10.0-android/android-arm64/, signed with
# ~/.android/debug.keystore (Mai-An's key). The Mac companion finds it there
# and offers it to the phone with the next app update. On the official
# servers the engine refuses to log in with an empty share
# (src/ServerConfig.cs).
set -eu
cd "$(dirname "$0")"

server="${1:-}"
if [ -z "$server" ]; then
  ip="$(ipconfig getifaddr en0 2>/dev/null || true)"
  if [ -z "$ip" ]; then
    echo "No Wi-Fi address on en0. Pass the server: ./build.sh host:port" >&2
    exit 1
  fi
  server="$ip:2242"
fi

export DOTNET_ROOT="${DOTNET_ROOT:-$HOME/.dotnet}"
export PATH="$DOTNET_ROOT:$PATH"
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1

echo "Building the Soulseek engine for server $server"
dotnet build -c Release -p:SoulseekServer="$server" -nologo -v quiet
apk="bin/Release/net10.0-android/android-arm64/com.maian.soulseek_engine-Signed.apk"
echo "Built $apk"
