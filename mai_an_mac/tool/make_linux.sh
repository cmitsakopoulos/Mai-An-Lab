#!/bin/bash
# Builds the Companion for Linux (5.0 B.3), on a Linux machine of the
# processor it is for (CI's runners build both; see .github/workflows):
#
#   tool/make_linux.sh   build/Mai-An-Companion-<version>-linux-<arch>.tar.gz
#                        and its .sha256, arch x64 or arm64
#
# The archive holds one folder, mai-an-companion/:
#
#   bin/maian                    the Companion (`maian serve`)
#   lib/                         its libraries: SQLite (the sqlite3
#                                package's own build) and libmaian_p2p.so,
#                                the remote link. libusb is the system's.
#   share/70-maian-phone.rules   the udev rule for the phone over USB
#   share/mai-an-companion.*     the app icon and its launcher
#   VERSION, LICENSE.txt, *-LICENSES.txt
#
# install.sh unpacks it into ~/.local/share/mai-an-companion and links
# ~/.local/bin/maian to it; the page's Update swaps the folder (B.5).
#
# No Soulseek engine and no VPN helper (5.2 D16): Linux is always the
# server, and a server never logs in to Soulseek.
#
# No paths from this checkout are left in it: the code is compiled from a
# copy in a neutral folder, as tool/make_app.sh --release does.
set -euo pipefail

cd "$(dirname "$0")/.."
[[ $(uname -s) == Linux ]] || { echo "Builds on Linux only (this is $(uname -s))" >&2; exit 1; }
case $(uname -m) in
  x86_64 | amd64) ARCH=x64 ;;
  aarch64 | arm64) ARCH=arm64 ;;
  *) echo "No Linux bundle for $(uname -m)" >&2; exit 1 ;;
esac
VERSION=$(sed -n 's/^version: *//p' pubspec.yaml)
VERSION=${VERSION%%+*}
NAME="Mai-An-Companion-$VERSION-linux-$ARCH"
OUT=build/linux/mai-an-companion

# The remote link: built here, required.
../maian_p2p/build.sh --linux >/dev/null
P2P=../maian_p2p/target/release/libmaian_p2p.so
[[ -f $P2P ]] || { echo "maian_p2p did not build" >&2; exit 1; }

# The binary, compiled from a neutral copy. Only the phone app's lib/ comes
# along (src/shared.dart re-exports parts of it), and mai_an_core.
SRC=/tmp/maian-release/Mai-An-Lab
rm -rf /tmp/maian-release && mkdir -p "$SRC/mai_an_flutter"
rsync -a --exclude build --exclude .dart_tool ./ "$SRC/mai_an_mac/"
rsync -a --exclude build --exclude .dart_tool ../mai_an_core/ "$SRC/mai_an_core/"
rsync -a ../mai_an_flutter/lib "$SRC/mai_an_flutter/"
sh tool/stage_engine.sh key "$SRC/mai_an_mac/src/host_engine_key.dart"
(cd "$SRC/mai_an_mac" && dart pub get >/dev/null &&
  dart build cli -t bin/maian.dart -o build/cli >/dev/null &&
  dart run tool/make_icon.dart build/icon.png 256 >/dev/null)

rm -rf build/linux && mkdir -p "$OUT/bin" "$OUT/lib" "$OUT/share"
# `dart build cli` lays out bin/ and lib/ and points the binary at ../lib.
cp "$SRC/mai_an_mac/build/cli/bundle/bin/maian" "$OUT/bin/maian"
if [[ -d "$SRC/mai_an_mac/build/cli/bundle/lib" ]]; then
  cp -R "$SRC/mai_an_mac/build/cli/bundle/lib/." "$OUT/lib/"
fi
cp "$SRC/mai_an_mac/build/icon.png" "$OUT/share/mai-an-companion.png"
rm -rf /tmp/maian-release
cp tool/linux/mai-an-companion.desktop "$OUT/share/"
cp "$P2P" "$OUT/lib/libmaian_p2p.so"
strip --strip-unneeded "$OUT/lib/libmaian_p2p.so" 2>/dev/null || true
cp tool/linux/70-maian-phone.rules "$OUT/share/"
cp ../LICENSE "$OUT/LICENSE.txt"
[[ -f ../maian_p2p/THIRD_PARTY_LICENSES.txt ]] &&
  cp ../maian_p2p/THIRD_PARTY_LICENSES.txt "$OUT/maian_p2p-LICENSES.txt"
echo "$VERSION" >"$OUT/VERSION"

for f in "$OUT/bin/soulseek" "$OUT/bin/maian-vpn"; do
  [[ ! -e $f ]] || { echo "The Linux bundle must not ship $f (5.2 D16)" >&2; exit 1; }
done

# The bundle must not name this machine's home or checkout.
if grep -rlF "$HOME" "$OUT" >/dev/null 2>&1; then
  echo "The bundle still names $HOME:" >&2
  grep -rlF "$HOME" "$OUT" >&2
  exit 1
fi
# It runs: the version it reports is the one it is named for.
got=$("$OUT/bin/maian" --version 2>/dev/null || true)
[[ $got == *"$VERSION"* ]] || { echo "bin/maian --version said: $got" >&2; exit 1; }

(cd build/linux && tar --owner=0 --group=0 -czf "../$NAME.tar.gz" mai-an-companion)
(cd build && sha256sum "$NAME.tar.gz" >"$NAME.tar.gz.sha256")
echo "Release: build/$NAME.tar.gz ($(du -h "build/$NAME.tar.gz" | cut -f1)), build/$NAME.tar.gz.sha256"
