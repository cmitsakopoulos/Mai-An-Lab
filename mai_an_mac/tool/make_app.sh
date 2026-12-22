#!/bin/bash
# Builds "Mai An Companion.app": a double-clickable wrapper around maian.
#
#   tool/make_app.sh            build into build/
#   tool/make_app.sh --install  also install to ~/Applications (Spotlight and
#                               Launchpad find it) and restart a running copy
#   tool/make_app.sh --release  the build for GitHub: no paths from this
#                               checkout in the app, plus
#                               build/Mai-An-Companion-<version>-macOS-<arch>.zip
#                               and its .sha256 (mai_an_mac/install.sh
#                               fetches those)
#
# Opening the app starts `maian serve` in the background (no Terminal
# window; the log is ~/Library/Logs/MaiAn/companion.log) and opens the
# control page. Opening it again while it runs just reopens the page; the
# page's Quit button stops it.
#
# New phone builds: the app watches this checkout's
# mai_an_flutter/build/app/outputs/flutter-apk/app-release.apk, so
# `flutter build apk` there is enough to offer the build to the phone.
set -euo pipefail

install=0 release=0
for a in "$@"; do
  case $a in
    --install) install=1 ;;
    --release) release=1 ;;
    *) echo "Unknown option: $a" >&2; exit 2 ;;
  esac
done

# Signing. A developer build is signed with a stable local certificate
# (tool/sign_identity.sh makes it once), so macOS keeps remembering the
# Keychain and folder access it was given: an ad-hoc signature changes
# every build, the prompts come back, and the server waits on them unseen.
# A release stays ad hoc: the certificate never leaves this Mac.
SIGN=(--sign -)
if ((!release)); then
  if id=$(bash "$(dirname "$0")/sign_identity.sh" 2>/dev/null); then
    SIGN=(--sign "$(sed -n 1p <<<"$id")" --keychain "$(sed -n 2p <<<"$id")")
  else
    echo "Note: no local signing identity (tool/sign_identity.sh): signing ad hoc, so macOS may ask again" >&2
  fi
fi

cd "$(dirname "$0")/.."
NAME="Mai An Companion"
APP="build/$NAME.app"
VERSION=$(sed -n 's/^version: *//p' pubspec.yaml)
PROJECT="$(cd .. && pwd)/mai_an_flutter"
APK_DIR="$PROJECT/build/app/outputs/flutter-apk"
# The Soulseek engine's project (its signed APK ships with each app update).
ENGINE_DIR="$(cd .. && pwd)/soulseek_engine"
HOME_DIR="${MAIAN_HOME:-$HOME/Library/Application Support/MaiAn}"

dart pub get >/dev/null
mkdir -p build

# The Soulseek engine for this Mac (5.2 F2), built and signed on every
# build: a dev key for developer builds, the release key for --release
# (missing anything fails a release; a dev build without .NET ships none).
HOST_ENV=$(bash tool/host_engine.sh "$( ((release)) && echo release || echo dev)")
while IFS= read -r line; do
  [[ -n $line ]] && export "${line?}"
done <<<"$HOST_ENV"
# `dart build cli`, not `dart compile exe`: package:sqlite3 has a build hook,
# which `compile exe` refuses. The hook links macOS's own libsqlite3
# (pubspec.yaml), so the bundle is the one binary.
if ((release)); then
  # The binary keeps each source file's path for stack traces: compile a
  # copy in a neutral folder so this Mac's home path isn't in it. Only the
  # phone app's lib/ comes along (src/shared.dart re-exports parts of it),
  # and the shared mai_an_core package (a path dependency since 4.0).
  SRC=/tmp/maian-release/Mai-An-Lab
  rm -rf /tmp/maian-release && mkdir -p "$SRC/mai_an_flutter"
  rsync -a --exclude build --exclude .dart_tool ./ "$SRC/mai_an_mac/"
  rsync -a --exclude build --exclude .dart_tool ../mai_an_core/ "$SRC/mai_an_core/"
  rsync -a ../mai_an_flutter/lib "$SRC/mai_an_flutter/"
  sh tool/stage_engine.sh key "$SRC/mai_an_mac/src/host_engine_key.dart"
  (cd "$SRC/mai_an_mac" && dart pub get >/dev/null &&
    dart build cli -t bin/maian.dart -o build/cli >/dev/null)
  cp "$SRC/mai_an_mac/build/cli/bundle/bin/maian" build/maian
  rm -rf /tmp/maian-release
else
  # The engine's public key goes into the binary for this build only.
  KEY_FILE=src/host_engine_key.dart
  cp "$KEY_FILE" build/host_engine_key.dart.orig
  trap 'cp build/host_engine_key.dart.orig "$KEY_FILE"' EXIT
  sh tool/stage_engine.sh key "$KEY_FILE"
  dart build cli -t bin/maian.dart -o build/cli >/dev/null
  cp build/host_engine_key.dart.orig "$KEY_FILE"
  cp build/cli/bundle/bin/maian build/maian
fi

# The icon: drawn by tool/make_icon.dart, packed by macOS's own tools.
ICONSET=build/AppIcon.iconset
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
dart run tool/make_icon.dart build/icon_1024.png 1024
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon_1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d build/icon_1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o build/AppIcon.icns

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp build/maian "$APP/Contents/Resources/maian"
# A dev build keeps logins in private files, not the Keychain, which would
# ask for the password after every rebuild (see isDevBuild).
((release)) || : > "$APP/Contents/Resources/dev-build"
# Ship the guarded download transport beside maian. End users need neither
# Python nor the compiler used here.
sh tool/stage_engine.sh bundle "$APP/Contents/Resources/soulseek" "osx-arm64"
# Not re-signed here: the manifest pins the engine's exact bytes (dotnet
# publish already signs it ad hoc on macOS).
if [[ ! -f "$APP/Contents/Resources/soulseek/osx-arm64/maian-soulseek-engine" ]] && ((release)); then
  echo "The Soulseek engine is missing: a release needs it (5.2 F2)" >&2
  exit 1
fi
sh tool/vpn/build.sh "$APP/Contents/Resources/maian-vpn"
codesign --force "${SIGN[@]}" "$APP/Contents/Resources/maian-vpn"
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# libusb, for the phone over a USB cable (src/usb_host.dart looks next to
# the binary first). It links only macOS's own frameworks, so the copy runs
# anywhere; without it the USB tile says to install it.
LIBUSB=""
for d in /opt/homebrew/lib /usr/local/lib /opt/local/lib; do
  [[ -f "$d/libusb-1.0.0.dylib" ]] && { LIBUSB="$d/libusb-1.0.0.dylib"; break; }
done
if [[ -n "$LIBUSB" ]]; then
  cp -L "$LIBUSB" "$APP/Contents/Resources/libusb-1.0.0.dylib"
  chmod u+w "$APP/Contents/Resources/libusb-1.0.0.dylib"
  install_name_tool -id @loader_path/libusb-1.0.0.dylib \
    "$APP/Contents/Resources/libusb-1.0.0.dylib" 2>/dev/null || true
  codesign --force "${SIGN[@]}" "$APP/Contents/Resources/libusb-1.0.0.dylib" >/dev/null 2>&1 || true
  # LGPL-2.1: its licence ships with it.
  lic="$(cd "$(dirname "$(realpath "$LIBUSB")")/.." && pwd)/COPYING"
  [[ -f $lic ]] && cp "$lic" "$APP/Contents/Resources/libusb-COPYING.txt"
elif ((release)); then
  echo "libusb not found (brew install libusb): a release needs the USB cable link" >&2
  exit 1
else
  echo "Note: libusb not found (brew install libusb): the app builds without USB" >&2
fi
# maian_p2p, the remote link (src/p2p_host.dart looks next to the binary).
# Built here when rustup's cargo is around; a release requires it.
P2P=../maian_p2p/target/release/libmaian_p2p.dylib
../maian_p2p/build.sh --mac >/dev/null 2>&1 || true
if [[ -f $P2P ]]; then
  cp "$P2P" "$APP/Contents/Resources/libmaian_p2p.dylib"
  chmod u+w "$APP/Contents/Resources/libmaian_p2p.dylib"
  install_name_tool -id @loader_path/libmaian_p2p.dylib \
    "$APP/Contents/Resources/libmaian_p2p.dylib" 2>/dev/null || true
  codesign --force "${SIGN[@]}" "$APP/Contents/Resources/libmaian_p2p.dylib" >/dev/null 2>&1 || true
  [[ -f ../maian_p2p/THIRD_PARTY_LICENSES.txt ]] &&
    cp ../maian_p2p/THIRD_PARTY_LICENSES.txt "$APP/Contents/Resources/maian_p2p-LICENSES.txt"
elif ((release)); then
  echo "maian_p2p not built (maian_p2p/build.sh --mac): a release needs the remote link" >&2
  exit 1
else
  echo "Note: maian_p2p not built (maian_p2p/build.sh --mac): the app builds without the remote link" >&2
fi
# MaiAnNotify, the notifications (tool/notify): next to the launcher, so
# they carry the app's name and icon. Without it maian falls back to
# AppleScript's (shown as Script Editor, no buttons).
if clang -fobjc-arc -O2 -mmacosx-version-min=11.0 -framework AppKit \
    -framework UserNotifications tool/notify/MaiAnNotify.m \
    -o "$APP/Contents/MacOS/MaiAnNotify" 2>/dev/null; then
  codesign --force "${SIGN[@]}" "$APP/Contents/MacOS/MaiAnNotify" >/dev/null 2>&1 || true
elif ((release)); then
  echo "MaiAnNotify did not build (xcode-select --install): a release needs it" >&2
  exit 1
else
  echo "Note: MaiAnNotify did not build: notifications fall back to AppleScript" >&2
fi
# MaiAnPower (tool/power): sleep, screen lock and user switch, so Soulseek
# logs out then (5.2 D21). Without it only idle and the window close it.
if clang -fobjc-arc -O2 -mmacosx-version-min=11.0 -framework AppKit \
    tool/power/MaiAnPower.m -o "$APP/Contents/MacOS/MaiAnPower" 2>/dev/null; then
  codesign --force "${SIGN[@]}" "$APP/Contents/MacOS/MaiAnPower" >/dev/null 2>&1 || true
elif ((release)); then
  echo "MaiAnPower did not build (xcode-select --install): a release needs it" >&2
  exit 1
else
  echo "Note: MaiAnPower did not build: Soulseek won't log out on sleep or lock" >&2
fi
# MaiAnNet (tool/net): whether this Mac's network is metered, for the
# stream quality on metered networks (5.3). Without it the Mac counts as
# unmetered and only the phone's network decides.
if clang -fobjc-arc -O2 -mmacosx-version-min=11.0 -framework Foundation \
    -framework Network tool/net/MaiAnNet.m \
    -o "$APP/Contents/MacOS/MaiAnNet" 2>/dev/null; then
  codesign --force "${SIGN[@]}" "$APP/Contents/MacOS/MaiAnNet" >/dev/null 2>&1 || true
elif ((release)); then
  echo "MaiAnNet did not build (xcode-select --install): a release needs it" >&2
  exit 1
else
  echo "Note: MaiAnNet did not build: the Mac's own metered network isn't seen" >&2
fi
cp ../LICENSE "$APP/Contents/Resources/LICENSE.txt"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>lab.maian.companion</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleShortVersionString</key><string>${VERSION%%+*}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleExecutable</key><string>launch</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>11.0</string>
  <key>LSUIElement</key><true/>
  <key>NSLocalNetworkUsageDescription</key>
  <string>Mai An Companion finds your phone on the local network to sync music, run audio analysis and send app updates.</string>
</dict>
</plist>
PLIST

# The app's entry point: reopen the page if this version already runs;
# replace an older one; else start maian in the background. Extra arguments
# (--no-open from the login item) are passed on.
cat > "$APP/Contents/MacOS/launch" <<'LAUNCH'
#!/bin/bash
RES="$(cd "$(dirname "$0")/../Resources" && pwd)"
HOME_DIR="${MAIAN_HOME:-$HOME/Library/Application Support/MaiAn}"
LOGS="$HOME/Library/Logs/MaiAn"
VERSION="@VERSION@"
PORT=$(cat "$HOME_DIR/ui.port" 2>/dev/null || echo 8946)

up() { curl -fsS -o /dev/null --max-time 1 "http://127.0.0.1:$1/" 2>/dev/null; }
running_version() {
  curl -fsS --max-time 2 -H 'x-maian: 1' "http://127.0.0.1:$1/api/state" 2>/dev/null |
    grep -o '"version":"[^"]*"' | head -1 | cut -d'"' -f4
}
# Ask it to quit; a companion too old to have Quit is stopped by its PID
# (only a process named maian, only the one on our port).
stop_companion() {
  curl -fsS -o /dev/null --max-time 3 -X POST -H 'x-maian: 1' \
    "http://127.0.0.1:$1/api/quit" 2>/dev/null || true
  for _ in $(seq 1 25); do up "$1" || return 0; sleep 0.2; done
  for p in $(lsof -nP -t -iTCP:"$1" -sTCP:LISTEN 2>/dev/null); do
    [[ "$(ps -o comm= -p "$p")" == *maian ]] && kill "$p"
  done
  for _ in $(seq 1 25); do up "$1" || return 0; sleep 0.2; done
  return 1
}

if up "$PORT"; then
  if [[ "$(running_version "$PORT")" == "$VERSION" ]]; then
    [[ " $* " == *" --no-open "* ]] || open "http://localhost:$PORT/"
    exit 0
  fi
  stop_companion "$PORT" || {
    osascript -e 'display alert "Mai An Companion" message "An older companion is still running and would not stop. Quit it (or restart the Mac) and open the app again."' >/dev/null 2>&1
    exit 1
  }
fi
mkdir -p "$LOGS"
LOG="$LOGS/companion.log"
# Keep one old log, so a long-running Mac doesn't grow it forever.
if [[ -f "$LOG" && $(stat -f %z "$LOG") -gt 5000000 ]]; then
  mv -f "$LOG" "$LOG.1"
fi
nohup "$RES/maian" serve @DEFAULTS@ \
  "$@" >>"$LOG" 2>&1 </dev/null &
disown
LAUNCH
# A developer build watches this checkout's app and engine builds; a release
# carries no paths from this Mac (the page's Advanced section can still be
# pointed at a project).
DEFAULTS=""
if ((!release)); then
  DEFAULTS="--default-watch-apk \"$APK_DIR\" --default-watch-engine \"$ENGINE_DIR\" --default-flutter-project \"$PROJECT\""
fi
sed -i '' -e "s#@VERSION@#${VERSION%%+*}#" -e "s#@DEFAULTS@#$DEFAULTS#" \
  "$APP/Contents/MacOS/launch"

chmod +x "$APP/Contents/MacOS/launch" "$APP/Contents/Resources/maian"
codesign --force "${SIGN[@]}" "$APP/Contents/Resources/maian" >/dev/null 2>&1 || true
codesign --force "${SIGN[@]}" "$APP" >/dev/null 2>&1 || true
echo "Built $APP ($VERSION)"

if ((release)); then
  if grep -rlF "$HOME" "$APP" >/dev/null 2>&1; then
    echo "The release app still names $HOME:" >&2
    grep -rlF "$HOME" "$APP" >&2
    exit 1
  fi
  ZIP="build/Mai-An-Companion-${VERSION%%+*}-macOS-$(uname -m).zip"
  rm -f "$ZIP"
  ditto -c -k --keepParent "$APP" "$ZIP"
  (cd build && shasum -a 256 "$(basename "$ZIP")" >"$(basename "$ZIP").sha256")
  echo "Release: $ZIP ($(du -h "$ZIP" | cut -f1)), $ZIP.sha256"
fi

if ((install)); then
  DEST="$HOME/Applications/$NAME.app"
  # A running copy keeps serving the OLD binary until it stops: stop it
  # (by PID if it is too old to have Quit), install, start the new one.
  PORT=$(cat "$HOME_DIR/ui.port" 2>/dev/null || echo 8946)
  was_running=0
  if curl -fsS -o /dev/null --max-time 1 "http://127.0.0.1:$PORT/" 2>/dev/null; then
    was_running=1
    # Its PIDs, to wait for them to exit: the page stops answering before
    # the process lets go of the phone's port (8945), and a new copy started
    # in that gap moves the phone to 8946.
    old_pids=""
    for p in $(lsof -nP -t -iTCP:"$PORT" -sTCP:LISTEN 2>/dev/null); do
      [[ "$(ps -o comm= -p "$p")" == *maian ]] && old_pids="$old_pids $p"
    done
    curl -fsS -o /dev/null --max-time 3 -X POST -H 'x-maian: 1' \
      "http://127.0.0.1:$PORT/api/quit" 2>/dev/null || true
    stopped=0
    for _ in $(seq 1 25); do
      curl -fsS -o /dev/null --max-time 1 "http://127.0.0.1:$PORT/" 2>/dev/null || { stopped=1; break; }
      sleep 0.2
    done
    if [[ $stopped == 0 ]]; then
      for p in $(lsof -nP -t -iTCP:"$PORT" -sTCP:LISTEN 2>/dev/null); do
        if [[ "$(ps -o comm= -p "$p")" == *maian ]]; then
          echo "Stopping the old companion (PID $p)"
          kill "$p"
        fi
      done
      for _ in $(seq 1 25); do
        curl -fsS -o /dev/null --max-time 1 "http://127.0.0.1:$PORT/" 2>/dev/null || { stopped=1; break; }
        sleep 0.2
      done
    fi
    for p in $old_pids; do
      for _ in $(seq 1 50); do kill -0 "$p" 2>/dev/null || break; sleep 0.2; done
      kill -0 "$p" 2>/dev/null && { echo "Stopping the old companion (PID $p)"; kill "$p"; sleep 1; }
    done
    [[ $stopped == 1 ]] || echo "Warning: the running companion did not stop; quit it before opening the app" >&2
  fi
  mkdir -p "$HOME/Applications"
  rm -rf "$DEST"
  cp -R "$APP" "$HOME/Applications/"
  # Finder and Spotlight pick up the new icon.
  touch "$DEST"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" >/dev/null 2>&1 || true
  [[ -e "$HOME/Desktop/$NAME" ]] || ln -s "$DEST" "$HOME/Desktop/$NAME"
  echo "Installed $DEST"
  if [[ $was_running == 1 ]]; then
    open -a "$DEST"
    echo "Started the new companion; its page opens in your browser"
  else
    echo "Open it from Spotlight, Launchpad or ~/Applications"
  fi
fi
