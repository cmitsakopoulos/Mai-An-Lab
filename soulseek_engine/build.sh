#!/bin/sh
# Builds the engine APK.
#
#   ./build.sh --release     the real network (server.slsknet.org:2271):
#                            the build that ships
#   ./build.sh               testing: Soulfind on this Mac's Wi-Fi address,
#                            port 2242
#   ./build.sh host:port     another server
#
# The APK lands in bin/Release/net10.0-android/android-arm64/, signed with
# Mai-An's release key (mai_an_flutter/android/key.properties), as the
# engine must be. The Mac companion finds it there and offers it to the
# phone with the next app update. On the official servers the engine
# refuses to log in with an empty share (src/ServerConfig.cs).
set -eu
cd "$(dirname "$0")"

server="${1:-}"
[ "$server" = "--release" ] && server="server.slsknet.org:2271"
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

# Mai-An's key. Passwords go through the environment (env:), never argv.
props="../mai_an_flutter/android/key.properties"
prop() { sed -n "s/^$1=//p" "$props" | head -1; }
if [ ! -f "$props" ]; then
  echo "No $props: Mai-An's signing key is missing (see mai_an_flutter/docs/RELEASE_PLAN.md, A1)." >&2
  exit 1
fi
export MAIAN_STORE_PASS="$(prop storePassword)" MAIAN_KEY_PASS="$(prop keyPassword)"

echo "Building the Soulseek engine for server $server"
dotnet build -c Release -p:SoulseekServer="$server" \
  -p:AndroidSigningKeyStore="$(prop storeFile)" \
  -p:AndroidSigningKeyAlias="$(prop keyAlias)" \
  -p:AndroidSigningStorePass=env:MAIAN_STORE_PASS \
  -p:AndroidSigningKeyPass=env:MAIAN_KEY_PASS \
  -nologo -v quiet
apk="bin/Release/net10.0-android/android-arm64/com.maian.soulseek_engine-Signed.apk"
echo "Built $apk"
