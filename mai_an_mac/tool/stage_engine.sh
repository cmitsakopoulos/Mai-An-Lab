#!/bin/sh
# The signer retains the private key. Only the raw, base64 public key enters
# the isolated release tree. Without a package the host advertises no engine.
set -eu
if [ -z "${MAIAN_HOST_PACKAGE:-}" ]; then exit 0; fi
: "${MAIAN_HOST_PUBLIC_KEY:?A signed engine package requires a pinned public key}"
case "$MAIAN_HOST_PUBLIC_KEY" in
  *[!a-zA-Z0-9+/=]*) echo "Invalid Ed25519 public key" >&2; exit 1 ;;
esac
[ "${#MAIAN_HOST_PUBLIC_KEY}" -eq 44 ] || exit 1
if [ "$1" = key ]; then
  printf "const hostEnginePublicKey = '%s';\n" "$MAIAN_HOST_PUBLIC_KEY" >"$2"
else
  mkdir -p "$2/$3"
  cp "$MAIAN_HOST_PACKAGE/manifest.json" "$MAIAN_HOST_PACKAGE/manifest.json.sig" "$2/"
  cp "$MAIAN_HOST_PACKAGE/$3/maian-soulseek-engine" "$MAIAN_HOST_PACKAGE/$3/LICENSE" "$2/$3/"
  chmod 755 "$2/$3/maian-soulseek-engine"
fi
