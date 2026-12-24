#!/bin/bash
# The Soulseek engine for tool/make_app.sh (5.2 F2) and, since 5.3,
# tool/make_linux.sh: builds the host engine for one platform (osx-arm64
# unless named) when its sources changed, signs its manifest, and prints two
# lines for them to export:
#
#   MAIAN_HOST_PACKAGE=<dist/host/<version>>
#   MAIAN_HOST_PUBLIC_KEY=<raw Ed25519 public key, base64>
#
#   tool/host_engine.sh dev [linux-x64|linux-arm64]
#                                 a developer build: signed with a dev key
#                                 made on first use (~/.config/mai-an), which
#                                 only dev builds trust. No .NET SDK: prints
#                                 nothing, and the build ships no engine.
#   tool/host_engine.sh release [linux-x64|linux-arm64]
#                                 signed with the release key, kept beside
#                                 the APK's (MAIAN_HOST_SIGNING_KEY, default
#                                 ~/Documents/MaiAn-Signing/maian-host-engine.pem).
#                                 Anything missing fails the release.
#
# The private keys never enter this repo or the app. docs/RELEASING.md says
# how to make and back up the release key.
set -euo pipefail

mode=${1:-}
[[ $mode == dev || $mode == release ]] || { echo "usage: $0 dev|release [platform]" >&2; exit 2; }
rid=${2:-osx-arm64}
cd "$(dirname "$0")/../../soulseek_engine"

fail() {
  if [[ $mode == release ]]; then echo "$1" >&2; exit 1; fi
  echo "No Soulseek engine in this build: $1" >&2
  exit 0
}

if [[ $mode == release ]]; then
  key=${MAIAN_HOST_SIGNING_KEY:-$HOME/Documents/MaiAn-Signing/maian-host-engine.pem}
  [[ -f $key ]] || fail "The engine's release key is missing: $key (see docs/RELEASING.md)."
else
  key=${MAIAN_HOST_DEV_KEY:-$HOME/.config/mai-an/host-engine-dev.pem}
  if [[ ! -f $key ]]; then
    mkdir -p "$(dirname "$key")"
    (umask 077 && openssl genpkey -algorithm ed25519 -out "$key")
    echo "Made a dev signing key for the Soulseek engine: $key" >&2
  fi
fi

export DOTNET_ROOT="${DOTNET_ROOT:-$HOME/.dotnet}"
export PATH="$DOTNET_ROOT:$PATH"
command -v dotnet >/dev/null || fail "the .NET SDK is not installed (dotnet)."

# The raw 32-byte public key: the last 32 bytes of its DER form.
public=$(openssl pkey -in "$key" -pubout -outform DER | tail -c 32 | openssl base64 -A)
[[ ${#public} -eq 44 ]] || fail "could not read the public key of $key."

# Reuse the newest build if it was signed by this key and no source is newer.
latest=$(ls -1d dist/host/*/ 2>/dev/null | sort -t/ -k3 -n | tail -1 || true)
latest=${latest%/}
fresh=0
if [[ -n $latest && -f $latest/manifest.json.sig && -f $latest/$rid/maian-soulseek-engine ]]; then
  sig=$(mktemp)
  trap 'rm -f "$sig"' EXIT
  openssl base64 -d -A -in "$latest/manifest.json.sig" -out "$sig"
  if openssl pkeyutl -verify -rawin -inkey "$key" -in "$latest/manifest.json" -sigfile "$sig" >/dev/null 2>&1 &&
    grep -q '"server":"server.slsknet.org:2271"' "$latest/manifest.json" &&
    [[ -z $(find src/Core host/src host/*.csproj deps Directory.Build.props -newer "$latest/manifest.json" -type f 2>/dev/null | head -1) ]]; then
    fresh=1
  fi
fi
if ((!fresh)); then
  echo "Building the Soulseek engine for $rid…" >&2
  MAIAN_HOST_SIGNING_KEY=$key ./build-host.sh --release "$rid" >&2
  latest=$(ls -1d dist/host/*/ | sort -t/ -k3 -n | tail -1)
  latest=${latest%/}
fi
[[ -f $latest/manifest.json.sig ]] || fail "the engine's manifest was not signed."

echo "MAIAN_HOST_PACKAGE=$(pwd)/$latest"
echo "MAIAN_HOST_PUBLIC_KEY=$public"
