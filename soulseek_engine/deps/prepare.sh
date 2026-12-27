#!/bin/sh
# The library's source for every engine build (Android and the hosts): the
# revision recorded in Soulseek 10.0.2's NuGet metadata, with our patches:
#   bind-listener.patch  the listener uses ConfigureSocket too
#   close-race.patch     upstream's fix for a crash while disconnecting (#983);
#                        drop it once a release has it
set -eu
revision=94fba7d4056796af067e6d7b2a8628099723cd26
digest=680de365b25377b7f37dd80a46761269bc70cb18bf9168ad39d8de84d9465cf4
out=$1
here="$(dirname "$0")"
fresh() {
  [ -f "$out/.prepared" ] && [ "$(cat "$out/.prepared")" = "$revision" ] || return 1
  for f in "$here/bind-listener.patch" "$here/close-race.patch" "$0"; do
    [ "$out/.prepared" -nt "$f" ] || return 1
  done
}
if fresh; then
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
for p in bind-listener close-race; do patch -s -d "$work" -p1 < "$here/$p.patch"; done
printf '%s\n' "$revision" > "$work/.prepared"
rm -rf "$out"
mv "$work" "$out"
