#!/bin/sh
# Build the host from the source revision recorded in Soulseek 10.0.2's
# NuGet metadata, with the listener changed to use ConfigureSocket.
set -eu
revision=94fba7d4056796af067e6d7b2a8628099723cd26
digest=680de365b25377b7f37dd80a46761269bc70cb18bf9168ad39d8de84d9465cf4
out=$1
patch_file="$(dirname "$0")/bind-listener.patch"
if [ -f "$out/.prepared" ] && [ "$out/.prepared" -nt "$patch_file" ] &&
    [ "$out/.prepared" -nt "$0" ] && [ "$(cat "$out/.prepared")" = "$revision" ]; then
  exit 0
fi
mkdir -p "$(dirname "$out")"
work="$(mktemp -d "$(dirname "$out")/soulseek-source.XXXXXX")"
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 2 --max-time 60 \
  "https://codeload.github.com/jpdillingham/Soulseek.NET/tar.gz/$revision" -o "$work/source.tar.gz"
if command -v sha256sum >/dev/null 2>&1; then
  actual="$(sha256sum "$work/source.tar.gz" | cut -d' ' -f1)"
else
  actual="$(shasum -a 256 "$work/source.tar.gz" | cut -d' ' -f1)"
fi
[ "$actual" = "$digest" ] || { echo "Soulseek.NET source failed SHA-256 verification." >&2; exit 1; }
tar -xzf "$work/source.tar.gz" -C "$work" --strip-components=1
patch -s -d "$work" -p1 < "$patch_file"
printf '%s\n' "$revision" > "$work/.prepared"
rm -rf "$out"
mv "$work" "$out"
