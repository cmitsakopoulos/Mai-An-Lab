#!/bin/bash
# Installs (or updates) Mai An Companion from the latest GitHub release,
# on a Mac or on Linux.
#
#   curl -fsSL https://raw.githubusercontent.com/cmitsakopoulos/Mai-An-Lab/master/mai_an_mac/install.sh | bash
#
# On Linux (x86-64 or arm64, with systemd), in order:
#   1. Downloads Mai-An-Companion-<version>-linux-<arch>.tar.gz and its
#      .sha256 from the latest release, and refuses to go on unless they
#      match.
#   2. Stops a running companion, puts it in ~/.local/share/mai-an-companion
#      and links ~/.local/bin/maian to it (your data in
#      ~/.local/share/maian is kept).
#   3. Checks for ffmpeg and libusb, and offers to install what's missing
#      with apt or dnf (sudo asks for your password).
#   4. Offers to add the udev rule that lets it open a phone on a USB
#      cable (sudo again), and adds you to the plugdev group.
#   5. With a desktop: adds Mai An Companion to your apps. It runs while its
#      page is open and stops when you close it; nothing starts by itself.
#      Without one (a server): starts it as a systemd user service, and asks
#      systemd to keep it running when you're not logged in ("lingering").
#      A computer that already has the service keeps it.
# Nothing else runs as root, and only when you say yes.
#
# On a Mac, in order (read it first; it's short):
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
#   bash install.sh --from F      Linux: install the archive F (built with
#                                 tool/make_linux.sh; its .sha256 beside it)
#   bash install.sh --help        show these; nothing is installed
set -euo pipefail

REPO="cmitsakopoulos/Mai-An-Lab"
say() { printf '\033[1m%s\033[0m\n' "$*"; }
fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

# Checked before anything is downloaded or stopped: a mistyped option must
# not install the latest release over what is here.
usage() {
  cat <<'EOF'
Installs or updates Mai An Companion.

  bash install.sh               the latest release from GitHub
  bash install.sh --from FILE   Linux: this archive, its .sha256 beside it
  bash install.sh --uninstall   remove the app (your data stays)
  bash install.sh --help        show this; nothing is installed
EOF
}
refuse() {
  printf 'Error: %s Nothing was changed.\n\n' "$*" >&2
  usage >&2
  exit 2
}
case ${1:-} in
  -h | --help) usage; exit 0 ;;
  --uninstall) (($# == 1)) || refuse "--uninstall takes nothing after it." ;;
  --from)
    [[ $(uname -s) == Linux ]] || refuse "--from works on Linux only."
    (($# == 2)) || refuse "--from needs one archive."
    ;;
  *) (($# == 0)) || refuse "Unknown option: $1." ;;
esac

# ── Linux ───────────────────────────────────────────────────────────────────
# Asks yes or no on the terminal; no terminal (a script), no.
ask() {
  { : </dev/tty; } 2>/dev/null || return 1
  local a
  read -r -p "$1 [Y/n] " a </dev/tty || return 1
  [[ ${a:-y} == [yY]* ]]
}

# The distribution's package for each tool, and how to install it.
pkg_install() {
  if command -v apt-get >/dev/null; then
    sudo apt-get install -y "$@"
  elif command -v dnf >/dev/null; then
    sudo dnf install -y "$@"
  else
    return 1
  fi
}

linux_main() {
  local data="${XDG_DATA_HOME:-$HOME/.local/share}"
  local dest="$data/mai-an-companion" bin="$HOME/.local/bin"
  local home_dir="${MAIAN_HOME:-$data/maian}" unit=maian.service
  local has_systemd=0
  systemctl --user show-environment >/dev/null 2>&1 && has_systemd=1

  # The companions running from $dest, whichever way they were started
  # (`maian mcp` belongs to the app that opened it).
  running_linux() {
    local p exe mine
    mine=$(readlink -m "$dest/bin/maian")
    for p in /proc/[0-9]*; do
      exe=$(readlink "$p/exe" 2>/dev/null) || continue
      [[ ${exe% (deleted)} == "$mine" ]] || continue
      [[ $(tr '\0' '\n' 2>/dev/null <"$p/cmdline" | sed -n 2p) == mcp ]] && continue
      echo "${p#/proc/}"
    done
    return 0
  }
  # True once none is left, within $1 seconds.
  gone_linux() {
    local i
    for ((i = 0; i < $1 * 5; i++)); do
      [[ -z $(running_linux) ]] && return 0
      sleep 0.2
    done
    return 1
  }

  stop_linux() {
    if ((has_systemd)) && systemctl --user is-active --quiet $unit; then
      say "Stopping the running companion…"
      systemctl --user stop $unit || true
    fi
    local port
    port=$(cat "$home_dir/ui.port" 2>/dev/null || echo 8946)
    if curl -fsS -o /dev/null --max-time 1 "http://127.0.0.1:$port/" 2>/dev/null; then
      curl -fsS -o /dev/null --max-time 3 -X POST -H 'x-maian: 1' \
        "http://127.0.0.1:$port/api/quit" 2>/dev/null || true
      gone_linux 12 && return 0
    fi
    # One that doesn't answer, or uses another folder or port.
    local sig p
    for sig in TERM KILL; do
      [[ -z $(running_linux) ]] && return 0
      say "Ending a companion that is still running…"
      for p in $(running_linux); do
        kill -s $sig "$p" 2>/dev/null || true
        kill -s CONT "$p" 2>/dev/null || true
      done
      gone_linux 12 && return 0
    done
    fail "A companion is still running (process $(running_linux | tr '\n' ' '))."
  }

  local app="$data/applications/mai-an-companion.desktop"
  local png="$data/icons/hicolor/256x256/apps/mai-an-companion.png"
  if [[ ${1:-} == --uninstall ]]; then
    rm -f "$app" "$png"
    [[ -x $dest/bin/maian ]] && "$dest/bin/maian" service off >/dev/null 2>&1 || true
    stop_linux
    rm -rf "$dest"
    [[ -L $bin/maian ]] && rm -f "$bin/maian"
    say "Removed $dest. Your data is still in $home_dir."
    [[ -f /etc/udev/rules.d/70-maian-phone.rules ]] &&
      echo "The USB rule stays; remove it with: sudo rm /etc/udev/rules.d/70-maian-phone.rules"
    return 0
  fi

  # ── 1. download and check ──
  local arch
  case $(uname -m) in
    x86_64 | amd64) arch=x64 ;;
    aarch64 | arm64) arch=arm64 ;;
    *) fail "No Linux build for $(uname -m) yet (x86-64 and arm64 only)." ;;
  esac
  command -v curl >/dev/null || fail "curl is needed."
  local json url tag want got
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  if [[ ${1:-} == --from ]]; then
    [[ -f ${2:-} && -f $2.sha256 ]] || fail "--from needs an archive with its .sha256 beside it."
    cp "$2" "$tmp/c.tar.gz"
    want=$(awk '{print $1}' "$2.sha256")
  else
    say "Finding the latest release…"
    json=$(curl -fsSL -H 'Accept: application/vnd.github+json' \
      "https://api.github.com/repos/$REPO/releases/latest") ||
      fail "Couldn't reach GitHub."
    url=$(printf '%s' "$json" |
      grep -oE "\"browser_download_url\": *\"[^\"]*-linux-$arch\\.tar\\.gz\"" | head -1 |
      sed -E 's/.*"(https[^"]+)"$/\1/')
    [[ -n $url ]] || fail "The latest release has no Linux $arch build."
    tag=$(printf '%s' "$json" | grep -oE '"tag_name": *"[^"]+"' | head -1 |
      sed -E 's/.*"([^"]+)"$/\1/')
    say "Downloading Mai An Companion ${tag}…"
    curl -fL --progress-bar -o "$tmp/c.tar.gz" "$url" || fail "Download failed."
    want=$(curl -fsSL "$url.sha256" | awk '{print $1}') ||
      fail "The release has no checksum; not installing."
  fi
  got=$(sha256sum "$tmp/c.tar.gz" | awk '{print $1}')
  [[ -n $want && $want == "$got" ]] || fail "Checksum mismatch; not installing."
  echo "Checksum OK."

  # ── 2. install ──
  mkdir -p "$tmp/x"
  tar -xzf "$tmp/c.tar.gz" -C "$tmp/x"
  [[ -x $tmp/x/mai-an-companion/bin/maian ]] || fail "The archive has no bin/maian."
  stop_linux
  mkdir -p "$data" "$bin"
  rm -rf "$dest.old"
  [[ -d $dest ]] && mv "$dest" "$dest.old"
  mv "$tmp/x/mai-an-companion" "$dest"
  rm -rf "$dest.old"
  ln -sfn "$dest/bin/maian" "$bin/maian"
  say "Installed $dest"
  case ":$PATH:" in *":$bin:"*) ;; *) echo "($bin isn't on your PATH: run it as $bin/maian)" ;; esac

  # ── 3. Linux runtime tools ──
  local need=() names=()
  command -v ffmpeg >/dev/null || { need+=(ffmpeg); names+=("ffmpeg (audio analysis, AAC)"); }
  if [[ ! -x /usr/sbin/ip && ! -x /sbin/ip && ! -x /usr/bin/ip ]]; then
    if command -v apt-get >/dev/null; then need+=(iproute2); else need+=(iproute); fi
    names+=("ip (VPN route verification for downloads)")
  fi
  # Not grep -q: it stops reading at the match, ldconfig then dies of a
  # closed pipe, and pipefail calls the library missing.
  if ! { ldconfig -p 2>/dev/null || /sbin/ldconfig -p 2>/dev/null; } | grep 'libusb-1\.0\.so\.0' >/dev/null; then
    if command -v apt-get >/dev/null; then need+=(libusb-1.0-0); else need+=(libusb1); fi
    names+=("libusb (the phone on a USB cable)")
  fi
  if ((${#need[@]})); then
    echo
    echo "Missing: ${names[*]}. Everything else works without them."
    if ask "Install ${need[*]} now (with sudo)?"; then
      pkg_install "${need[@]}" || echo "Couldn't install them; install ${need[*]} with your package manager." >&2
    else
      echo "Install later with your package manager: ${need[*]}"
    fi
  fi

  # ── 4. USB ──
  local rule=/etc/udev/rules.d/70-maian-phone.rules
  if ! cmp -s "$dest/share/70-maian-phone.rules" "$rule" 2>/dev/null; then
    echo
    echo "To use the phone on a USB cable, Mai An needs a udev rule that lets you"
    echo "open phones (it lists phone makers only), and you in the plugdev group."
    if ask "Add them now (with sudo)?"; then
      sudo install -m 644 "$dest/share/70-maian-phone.rules" "$rule" &&
        { getent group plugdev >/dev/null || sudo groupadd -r plugdev; } &&
        sudo usermod -aG plugdev "$USER" &&
        { sudo udevadm control --reload-rules; sudo udevadm trigger --subsystem-match=usb; } ||
        echo "That didn't work; Wi-Fi and the remote link still do." >&2
    fi
  fi

  # ── 5. run ──
  echo
  local desktop=0 service=0
  [[ -n ${DISPLAY:-}${WAYLAND_DISPLAY:-} && -f $dest/share/mai-an-companion.desktop ]] && desktop=1
  [[ -e ${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/default.target.wants/$unit ]] && service=1
  if ((desktop)); then
    mkdir -p "${app%/*}" "${png%/*}"
    sed "s|@BIN@|$dest/bin/maian|" "$dest/share/mai-an-companion.desktop" >"$app"
    cp "$dest/share/mai-an-companion.png" "$png"
    update-desktop-database "${app%/*}" 2>/dev/null || true
  fi
  if ((desktop && !service)); then
    say "Mai An Companion is in your apps."
    echo "It runs while its page is open and stops when you close it."
    echo "To have it always on, as a server: $dest/bin/maian server on"
    echo "On the phone: Hub → Devices & Sync."
    return 0
  fi
  if ((has_systemd)); then
    "$dest/bin/maian" service on >/dev/null ||
      fail "systemd didn't take the service; start it with  $dest/bin/maian serve --headless"
    systemctl --user restart $unit
    if [[ $(loginctl show-user "$USER" -p Linger --value 2>/dev/null) != yes ]]; then
      loginctl enable-linger "$USER" 2>/dev/null ||
        { ask "Keep it running when you're logged out (with sudo)?" &&
          sudo loginctl enable-linger "$USER"; } ||
        echo "It runs while you're logged in. To keep it running: sudo loginctl enable-linger $USER"
    fi
    say "Mai An Companion is running (systemctl --user status maian)."
    echo "Its log: journalctl --user -u maian -f"
  else
    say "No systemd user session here: start it with  $dest/bin/maian serve --headless"
  fi
  local port
  port=$(cat "$home_dir/ui.port" 2>/dev/null || echo 8946)
  echo
  echo "On your phone: Hub → Devices & Sync → Add a computer → Find it nearby."
  if ((has_systemd)); then "$dest/bin/maian" pin 2>/dev/null | sed 's/^/  /' || true; fi
  echo "Your other devices then know it too. The PIN again: $dest/bin/maian pin"
  echo
  echo "Its page: http://localhost:$port here. For another computer's browser:"
  echo "  $dest/bin/maian page-link"
}

if [[ $(uname -s) == Linux ]]; then
  linux_main "$@"
  exit 0
fi

NAME="Mai An Companion"
APPS="$HOME/Applications"
DEST="$APPS/$NAME.app"
HOME_DIR="${MAIAN_HOME:-$HOME/Library/Application Support/MaiAn}"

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
[[ $(uname -s) == Darwin ]] || fail "Mai An Companion runs on macOS and Linux."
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
