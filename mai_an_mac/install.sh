#!/bin/bash
# Installs (or updates) Mai An Companion from the latest GitHub release.
#
#   curl -fsSL https://raw.githubusercontent.com/cmitsakopoulos/Mai-An-Lab/master/mai_an_mac/install.sh | bash
#
# What it does, in order (read it first; it's short):
#   1. Checks this is an Apple-silicon Mac on macOS 11 or later.
#   2. Finds the latest release on GitHub and downloads
#      Mai-An-Companion-<version>-macOS-arm64.zip and its .sha256.
#   3. Refuses to go on unless the zip's SHA-256 matches.
#   4. Stops a running companion, then puts "Mai An Companion.app" in
#      ~/Applications (your data in ~/Library/Application Support/MaiAn
#      is kept).
#   5. Offers to install ffmpeg with Homebrew if it's missing (needed for
#      audio analysis and AAC conversion).
#   6. Opens the app: its page appears in your browser.
#
# The app isn't signed with an Apple Developer ID. Files fetched with curl
# aren't marked as downloaded from the internet, so macOS doesn't stop it
# on first open; a zip downloaded in a browser needs System Settings →
# Privacy & Security → Open Anyway once. The source is all in this
# repository.
#
#   bash install.sh --uninstall   remove the app (your data stays)
set -euo pipefail

REPO="cmitsakopoulos/Mai-An-Lab"
NAME="Mai An Companion"
APPS="$HOME/Applications"
DEST="$APPS/$NAME.app"
HOME_DIR="${MAIAN_HOME:-$HOME/Library/Application Support/MaiAn}"

say() { printf '\033[1m%s\033[0m\n' "$*"; }
fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

# Ask the running companion to quit, so the old binary isn't left serving.
stop_running() {
  local port
  port=$(cat "$HOME_DIR/ui.port" 2>/dev/null || echo 8946)
  if curl -fsS -o /dev/null --max-time 1 "http://127.0.0.1:$port/" 2>/dev/null; then
    say "Stopping the running companion…"
    curl -fsS -o /dev/null --max-time 3 -X POST -H 'x-maian: 1' \
      "http://127.0.0.1:$port/api/quit" 2>/dev/null || true
    for _ in $(seq 1 25); do
      curl -fsS -o /dev/null --max-time 1 "http://127.0.0.1:$port/" 2>/dev/null || return 0
      sleep 0.2
    done
    echo "It didn't stop; quit it from its page and run this again." >&2
    exit 1
  fi
}

if [[ ${1:-} == --uninstall ]]; then
  stop_running
  rm -rf "$DEST"
  [[ -L "$HOME/Desktop/$NAME" ]] && rm -f "$HOME/Desktop/$NAME"
  say "Removed $DEST. Your data is still in $HOME_DIR."
  exit 0
fi

# ── 1. this Mac ─────────────────────────────────────────────────────────────
[[ $(uname -s) == Darwin ]] || fail "Mai An Companion runs on macOS."
[[ $(uname -m) == arm64 ]] || fail "This build is for Apple-silicon Macs (M1 or later)."
major=$(sw_vers -productVersion | cut -d. -f1)
((major >= 11)) || fail "Needs macOS 11 or later."

# ── 2. the latest release ───────────────────────────────────────────────────
say "Finding the latest release…"
json=$(curl -fsSL -H 'Accept: application/vnd.github+json' \
  "https://api.github.com/repos/$REPO/releases/latest") ||
  fail "Couldn't reach GitHub."
zip_url=$(printf '%s' "$json" |
  grep -oE '"browser_download_url": *"[^"]*-macOS-arm64\.zip"' | head -1 |
  sed -E 's/.*"(https[^"]+)"$/\1/')
[[ -n $zip_url ]] || fail "The latest release has no Mac app."
tag=$(printf '%s' "$json" | grep -oE '"tag_name": *"[^"]+"' | head -1 |
  sed -E 's/.*"([^"]+)"$/\1/')

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
say "Downloading Mai An Companion ${tag}…"
curl -fL --progress-bar -o "$tmp/app.zip" "$zip_url" || fail "Download failed."

# ── 3. checksum ─────────────────────────────────────────────────────────────
want=$(curl -fsSL "$zip_url.sha256" | awk '{print $1}') ||
  fail "The release has no checksum; not installing."
got=$(shasum -a 256 "$tmp/app.zip" | awk '{print $1}')
[[ -n $want && $want == "$got" ]] || fail "Checksum mismatch; not installing."
echo "Checksum OK."

# ── 4. install ──────────────────────────────────────────────────────────────
ditto -x -k "$tmp/app.zip" "$tmp/x"
[[ -d "$tmp/x/$NAME.app" ]] || fail "The zip has no $NAME.app."
stop_running
mkdir -p "$APPS"
rm -rf "$DEST"
mv "$tmp/x/$NAME.app" "$DEST"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
  -f "$DEST" >/dev/null 2>&1 || true
say "Installed $DEST"

# ── 5. ffmpeg ───────────────────────────────────────────────────────────────
has_ffmpeg() {
  command -v ffmpeg >/dev/null || [[ -x /opt/homebrew/bin/ffmpeg || -x /usr/local/bin/ffmpeg ]]
}
if ! has_ffmpeg; then
  echo
  echo "ffmpeg isn't installed. The companion needs it to analyse audio for the"
  echo "phone and to convert tracks to AAC; everything else works without it."
  brew=$(command -v brew || ls /opt/homebrew/bin/brew 2>/dev/null || true)
  if [[ -n $brew && -r /dev/tty ]]; then
    read -r -p "Install it with Homebrew now? [Y/n] " a </dev/tty || a=n
    if [[ ${a:-y} == [yY]* ]]; then
      "$brew" install ffmpeg || echo "Homebrew couldn't install ffmpeg; try: brew install ffmpeg" >&2
    fi
  elif [[ -n $brew ]]; then
    echo "Install it with: brew install ffmpeg"
  else
    echo "Install Homebrew (https://brew.sh), then: brew install ffmpeg"
  fi
fi

# ── 6. open ─────────────────────────────────────────────────────────────────
open "$DEST"
echo
say "Mai An Companion is running; its page opens in your browser."
echo "On the phone: Settings → Companion & Sync, or plug in the USB cable."
echo "macOS may ask once to allow incoming connections and local network access: allow both."
