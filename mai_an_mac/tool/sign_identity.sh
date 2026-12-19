#!/bin/bash
# A stable code-signing identity for developer builds of the Companion.
#
# Ad-hoc signatures change with every build, so macOS treats each rebuild
# as a new app: the Keychain and folder-access prompts come back and the
# server waits on them, unseen. A self-signed certificate that stays the
# same keeps the app's identity, so macOS remembers what was allowed.
#
# The certificate lives in its own keychain with a password stored beside
# it, so signing never prompts (and works for agents and scripts). It is
# made once; later runs only unlock it. Prints the identity's SHA-1 for
# codesign, and the keychain path on a second line.
#
#   tool/sign_identity.sh            make (if needed) and print
#   tool/sign_identity.sh --remove   delete the keychain and its password
set -euo pipefail

NAME="Mai An Companion (local)"
DIR="$HOME/Library/Application Support/MaiAn/dev-signing"
KC="$HOME/Library/Keychains/maian-dev-sign.keychain-db"
PASS_FILE="$DIR/keychain.pass"

if [[ ${1:-} == --remove ]]; then
  security delete-keychain "$KC" 2>/dev/null || true
  rm -rf "$DIR"
  echo "Removed the local signing identity" >&2
  exit 0
fi

mkdir -p "$DIR"
chmod 700 "$DIR"

if [[ ! -f $KC || ! -f $PASS_FILE ]]; then
  security delete-keychain "$KC" 2>/dev/null || true
  (umask 077; /usr/bin/openssl rand -hex 24 >"$PASS_FILE")
  PASS=$(cat "$PASS_FILE")
  TMP=$(mktemp -d)
  trap 'rm -rf "$TMP"' EXIT
  cat >"$TMP/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cert.cnf" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -name "$NAME" -out "$TMP/id.p12" -passout pass:maian 2>/dev/null
  security create-keychain -p "$PASS" "$KC"
  security set-keychain-settings "$KC"   # no auto-lock
  security unlock-keychain -p "$PASS" "$KC"
  security import "$TMP/id.p12" -k "$KC" -P maian -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PASS" "$KC" >/dev/null
  # codesign finds identities through the user's keychain search list.
  LIST=$(security list-keychains -d user | tr -d '"' | xargs)
  # shellcheck disable=SC2086
  security list-keychains -d user -s $LIST "$KC"
  echo "Made the local signing identity \"$NAME\" (once)" >&2
fi

security unlock-keychain -p "$(cat "$PASS_FILE")" "$KC"
if ! security list-keychains -d user | grep -qF "$KC"; then
  LIST=$(security list-keychains -d user | tr -d '"' | xargs)
  # shellcheck disable=SC2086
  security list-keychains -d user -s $LIST "$KC"
fi
HASH=$(security find-certificate -c "$NAME" -Z "$KC" | awk '/SHA-1 hash:/{print $3; exit}')
[[ -n $HASH ]] || { echo "No signing certificate in $KC" >&2; exit 1; }
echo "$HASH"
echo "$KC"
