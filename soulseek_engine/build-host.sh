#!/bin/sh
# Builds the host engine (plan 5.2, O9; HOST.md §5): one self-contained,
# single-file maian-soulseek-engine per platform, and a manifest the
# Companion checks before it runs one.
#
#   ./build-host.sh --release [rid ...]   the real network (server.slsknet.org:2271)
#   ./build-host.sh host:port [rid ...]   a test server, e.g. 127.0.0.1:22420
#
# rids: osx-arm64 linux-x64 linux-arm64 (default: osx-arm64 only; Linux
# ships no engine since 5.2 D16, but the code still builds there).
# Output: dist/host/<engineVersion>/<rid>/maian-soulseek-engine (+ LICENSE),
# dist/host/<engineVersion>/manifest.json, and manifest.json.sig when
# MAIAN_HOST_SIGNING_KEY names an Ed25519 private key (PEM). The key's
# passphrase, if any, comes from MAIAN_HOST_SIGNING_PASS (env:, never argv).
set -eu
cd "$(dirname "$0")"

server="${1:-}"
if [ -z "$server" ]; then
  echo "usage: ./build-host.sh --release|host:port [osx-arm64] [linux-x64] [linux-arm64]" >&2
  exit 2
fi
shift
[ "$server" = "--release" ] && server="server.slsknet.org:2271"
rids="${*:-osx-arm64}"

export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1

# One version for every platform in this build: minutes since 2026-01-01 UTC.
version="${ENGINE_VERSION:-$(( ($(date -u +%s) - 1767225600) / 60 ))}"
out="dist/host/$version"
rm -rf "$out"
mkdir -p "$out"

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}
size() { wc -c < "$1" | tr -d ' '; }
json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }

files=""
for rid in $rids; do
  case "$rid" in
    osx-arm64|linux-x64|linux-arm64) ;;
    *) echo "Unknown platform $rid" >&2; exit 2 ;;
  esac
  echo "Building the host engine $version for $rid, server $server"
  dotnet publish host -c Release -r "$rid" \
    -p:SoulseekServer="$server" -p:EngineVersion="$version" \
    -o "$out/$rid" -nologo -v quiet
  bin="$out/$rid/maian-soulseek-engine"
  [ -f "$bin" ] || { echo "No $bin" >&2; exit 1; }
  for f in "$bin" "$out/$rid/LICENSE"; do
    rel="${f#"$out"/}"
    entry="{\"rid\":\"$rid\",\"path\":\"$(json_escape "$rel")\",\"size\":$(size "$f"),\"sha256\":\"$(sha256 "$f")\"}"
    files="${files:+$files,}$entry"
  done
done

cat > "$out/manifest.json" <<EOF
{"name":"maian-soulseek-engine","engineVersion":$version,"apiVersion":2,"server":"$(json_escape "$server")","builtAt":"$(date -u +%Y-%m-%dT%H:%M:%SZ)","files":[$files]}
EOF

if [ -n "${MAIAN_HOST_SIGNING_KEY:-}" ]; then
  passin=""
  [ -n "${MAIAN_HOST_SIGNING_PASS:-}" ] && passin="-passin env:MAIAN_HOST_SIGNING_PASS"
  raw_signature="$(mktemp "$out/.manifest-signature.XXXXXX")"
  trap 'unlink "$raw_signature"' EXIT
  # shellcheck disable=SC2086
  openssl pkeyutl -sign -rawin -inkey "$MAIAN_HOST_SIGNING_KEY" $passin \
    -in "$out/manifest.json" -out "$raw_signature"
  openssl base64 -A -in "$raw_signature" -out "$out/manifest.json.sig"
  echo "Signed $out/manifest.json"
else
  echo "Not signed: set MAIAN_HOST_SIGNING_KEY to sign the manifest."
fi
echo "Built $out"
