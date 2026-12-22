#!/usr/bin/env bash
# Build a reproducible, unsigned arm64 iOS .ipa of Mai An for sideloading
# (SideStore, AltStore, Sideloadly) plus its matching .sha256 checksum.
#
# Usage:
#   scripts/build_ios_unsigned_ipa.sh [options]
#
# Options:
#   --build-name <ver>           Override CFBundleShortVersionString (default: pubspec.yaml)
#   --build-number <num>         Override CFBundleVersion (default: pubspec.yaml)
#   --output-dir <dir>           Output directory (default: mai_an_flutter/build/ios/unsigned-ipa)
#   --p2p-xcframework <path>     Stage a prebuilt MaianP2P.xcframework instead of compiling Rust
#   --direct-xcframework <path>  Stage a prebuilt MaianDirect.xcframework instead of compiling .NET
#   --rebuild-frameworks         Force rebuilding MaianP2P / MaianDirect XCFrameworks
#   --offline                    Run flutter pub get --offline (uses local pub cache)
#   --no-direct                  Build with MAIAN_IOS_DIRECT=0 (omit MaianDirect.framework)
#   --no-p2p                     Build with MAIAN_IOS_P2P=0 (omit MaianP2P.framework)
#   -h, --help                   Show this help message
#
# Before anything is written to the output directory, the staged app is checked
# by scripts/ios_ipa_privacy_check.py for personal build paths (home folders,
# also URL-encoded, UTF-16 or compressed). A finding or a failed inspection stops
# the run and leaves any earlier .ipa/.sha256 untouched. Build from a neutral
# location (see docs/IOS_SIDELOADING.md) so the check passes.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_DIR="$REPO_ROOT/mai_an_flutter"
PUBSPEC="$APP_DIR/pubspec.yaml"

BUILD_NAME=""
BUILD_NUMBER=""
OUTPUT_DIR="$APP_DIR/build/ios/unsigned-ipa"
P2P_XCFRAMEWORK_SRC=""
DIRECT_XCFRAMEWORK_SRC=""
REBUILD_FRAMEWORKS=0
OFFLINE=0
MAIAN_IOS_P2P="${MAIAN_IOS_P2P:-1}"
MAIAN_IOS_DIRECT="${MAIAN_IOS_DIRECT:-1}"

usage() {
  sed -n '2,24p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

log() {
  echo "==> $*"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --build-name)
      [[ $# -ge 2 ]] || die "--build-name requires a value"
      BUILD_NAME="$2"
      shift 2
      ;;
    --build-number)
      [[ $# -ge 2 ]] || die "--build-number requires a value"
      BUILD_NUMBER="$2"
      shift 2
      ;;
    --output-dir)
      [[ $# -ge 2 ]] || die "--output-dir requires a value"
      OUTPUT_DIR="$2"
      shift 2
      ;;
    --p2p-xcframework)
      [[ $# -ge 2 ]] || die "--p2p-xcframework requires a path"
      P2P_XCFRAMEWORK_SRC="$2"
      shift 2
      ;;
    --direct-xcframework)
      [[ $# -ge 2 ]] || die "--direct-xcframework requires a path"
      DIRECT_XCFRAMEWORK_SRC="$2"
      shift 2
      ;;
    --rebuild-frameworks)
      REBUILD_FRAMEWORKS=1
      shift
      ;;
    --offline)
      OFFLINE=1
      shift
      ;;
    --no-direct)
      MAIAN_IOS_DIRECT=0
      shift
      ;;
    --no-p2p)
      MAIAN_IOS_P2P=0
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "Unknown option: $1 (run with --help for usage)"
      ;;
  esac
done

[[ "$(uname -s)" == "Darwin" ]] || die "iOS builds require macOS with Xcode"
[[ -f "$PUBSPEC" ]] || die "pubspec.yaml not found at $PUBSPEC"

# Parse version: X.Y.Z+N from pubspec.yaml for defaults.
PUBSPEC_VERSION_LINE="$(awk '/^version:[[:space:]]*/ { print $2; exit }' "$PUBSPEC")"
[[ -n "$PUBSPEC_VERSION_LINE" ]] || die "Could not parse version from $PUBSPEC"
DEFAULT_BUILD_NAME="${PUBSPEC_VERSION_LINE%%+*}"
DEFAULT_BUILD_NUMBER="${PUBSPEC_VERSION_LINE#*+}"
if [[ "$DEFAULT_BUILD_NUMBER" == "$PUBSPEC_VERSION_LINE" ]]; then
  DEFAULT_BUILD_NUMBER="1"
fi

BUILD_NAME="${BUILD_NAME:-$DEFAULT_BUILD_NAME}"
BUILD_NUMBER="${BUILD_NUMBER:-$DEFAULT_BUILD_NUMBER}"

[[ "$BUILD_NAME" =~ ^[0-9]+(\.[0-9]+){1,2}(-[0-9A-Za-z.-]+)?$ ]] || die "Invalid --build-name: $BUILD_NAME"
[[ "$BUILD_NUMBER" =~ ^[0-9]+$ ]] || die "Invalid --build-number (must be an integer): $BUILD_NUMBER"

# Ensure Xcode iPhoneOS SDK is active.
IOS_SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || true)"
[[ -n "$IOS_SDK_PATH" && -d "$IOS_SDK_PATH" ]] || die "Xcode iPhoneOS SDK not found. Select Xcode in Xcode -> Settings -> Locations -> Command Line Tools."

# Locate Flutter SDK if not already on PATH.
find_flutter() {
  if command -v flutter >/dev/null 2>&1; then
    command -v flutter
    return 0
  fi
  local candidates=()
  if [[ -n "${FLUTTER_ROOT:-}" && -x "$FLUTTER_ROOT/bin/flutter" ]]; then
    candidates+=("$FLUTTER_ROOT/bin/flutter")
  fi
  if [[ -x "$HOME/flutter/3.44.8/bin/flutter" ]]; then
    candidates+=("$HOME/flutter/3.44.8/bin/flutter")
  fi
  local dir
  for dir in "$HOME"/flutter/*/bin/flutter "$HOME/flutter/bin/flutter" "$HOME/development/flutter/bin/flutter" "$HOME/fvm/default/bin/flutter" "/opt/homebrew/share/flutter/bin/flutter" "/opt/homebrew/bin/flutter"; do
    [[ -x "$dir" ]] && candidates+=("$dir")
  done
  if [[ ${#candidates[@]} -gt 0 ]]; then
    echo "${candidates[0]}"
    return 0
  fi
  return 1
}

FLUTTER_BIN="$(find_flutter)" || die "flutter not found on PATH (or under ~/flutter). Add Flutter to PATH or set FLUTTER_ROOT."
export PATH="$(dirname "$FLUTTER_BIN"):$PATH"

# Unset mismatched Ruby/gem environment variables if CocoaPods fails under them
# (common when chruby/rbenv exports GEM_PATH/GEM_HOME alongside Homebrew CocoaPods).
command -v pod >/dev/null 2>&1 || die "CocoaPods (pod) not found on PATH"
if ! pod --version >/dev/null 2>&1; then
  log "CocoaPods failed with current Ruby/gem env; unsetting GEM_PATH/GEM_HOME/RUBY_* variables"
  unset GEM_PATH GEM_HOME GEM_ROOT RUBY_ROOT RUBY_VERSION RUBY_ENGINE RUBYOPT || true
  pod --version >/dev/null 2>&1 || die "pod --version still fails after clearing GEM_PATH/GEM_HOME"
fi

POD_VERSION="$(pod --version)"
log "Environment: Flutter=$(flutter --version | head -n 1), CocoaPods=$POD_VERSION, SDK=$(basename "$IOS_SDK_PATH")"
log "Config: version=$BUILD_NAME build=$BUILD_NUMBER MAIAN_IOS_P2P=$MAIAN_IOS_P2P MAIAN_IOS_DIRECT=$MAIAN_IOS_DIRECT"

# Preserve clean tracked Podfile.lock / macOS Flutter xcconfigs (and hide any local
# personal Signing.xcconfig) so unsigned release builds never leak personal team/bundle
# settings or generated Podfile/xcconfig churn into git status.
STAGING_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/maian-ios-ipa.XXXXXX")"
SIGNING_XCCONFIG="$APP_DIR/ios/Flutter/Signing.xcconfig"
MACOS_PODFILE="$APP_DIR/macos/Podfile"
RESTORE_SIGNING_XCCONFIG=0
REMOVE_MACOS_PODFILE=0
RESTORE_TRACKED_FILES=()

if git -C "$REPO_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  for rel_path in \
    "mai_an_flutter/ios/Podfile.lock" \
    "mai_an_flutter/macos/Flutter/Flutter-Debug.xcconfig" \
    "mai_an_flutter/macos/Flutter/Flutter-Release.xcconfig"; do
    if [[ -f "$REPO_ROOT/$rel_path" ]] && git -C "$REPO_ROOT" diff --quiet -- "$rel_path" 2>/dev/null; then
      mkdir -p "$STAGING_ROOT/orig/$(dirname "$rel_path")"
      cp "$REPO_ROOT/$rel_path" "$STAGING_ROOT/orig/$rel_path"
      RESTORE_TRACKED_FILES+=("$rel_path")
    fi
  done
  if [[ ! -e "$MACOS_PODFILE" ]]; then
    REMOVE_MACOS_PODFILE=1
  fi
fi
if [[ -f "$SIGNING_XCCONFIG" ]]; then
  log "Temporarily stashing local ios/Flutter/Signing.xcconfig for unsigned release build"
  mv "$SIGNING_XCCONFIG" "$STAGING_ROOT/Signing.xcconfig.orig"
  RESTORE_SIGNING_XCCONFIG=1
fi

cleanup() {
  if [[ "$RESTORE_SIGNING_XCCONFIG" -eq 1 && -f "$STAGING_ROOT/Signing.xcconfig.orig" ]]; then
    mv "$STAGING_ROOT/Signing.xcconfig.orig" "$SIGNING_XCCONFIG"
  fi
  local rel_path
  for rel_path in "${RESTORE_TRACKED_FILES[@]:-}"; do
    if [[ -n "$rel_path" && -f "$STAGING_ROOT/orig/$rel_path" ]]; then
      cp "$STAGING_ROOT/orig/$rel_path" "$REPO_ROOT/$rel_path"
    fi
  done
  if [[ "$REMOVE_MACOS_PODFILE" -eq 1 && -f "$MACOS_PODFILE" ]]; then
    rm -f "$MACOS_PODFILE"
  fi
  if [[ -n "${IPA_PATH:-}" ]]; then
    rm -f "$IPA_PATH.partial.$$" "$SHA_PATH.partial.$$"
  fi
  rm -rf "$STAGING_ROOT"
}
trap 'exit 130' INT
trap 'exit 143' TERM
trap cleanup EXIT

# 1. Ensure required native XCFrameworks are built or staged.
P2P_XCFRAMEWORK="$REPO_ROOT/maian_p2p/ios/MaianP2P.xcframework"
DIRECT_XCFRAMEWORK="$REPO_ROOT/soulseek_ios/MaianDirect.xcframework"

if [[ "$MAIAN_IOS_P2P" == "1" ]]; then
  if [[ -n "$P2P_XCFRAMEWORK_SRC" ]]; then
    [[ -d "$P2P_XCFRAMEWORK_SRC" ]] || die "Prebuilt MaianP2P.xcframework not found: $P2P_XCFRAMEWORK_SRC"
    log "Staging MaianP2P.xcframework from $P2P_XCFRAMEWORK_SRC"
    rm -rf "$P2P_XCFRAMEWORK"
    ditto "$P2P_XCFRAMEWORK_SRC" "$P2P_XCFRAMEWORK"
  elif [[ "$REBUILD_FRAMEWORKS" -eq 1 || ! -d "$P2P_XCFRAMEWORK" ]]; then
    if command -v cargo >/dev/null 2>&1; then
      CARGO_VER="$(cargo --version | awk '{print $2}')"
      CARGO_MAJOR="${CARGO_VER%%.*}"
      CARGO_MINOR="$(echo "$CARGO_VER" | cut -d. -f2)"
      if [[ "$CARGO_MAJOR" -lt 1 || ( "$CARGO_MAJOR" -eq 1 && "$CARGO_MINOR" -lt 85 ) ]]; then
        die "maian_p2p requires Rust edition 2024 (Cargo >= 1.85), found Cargo $CARGO_VER. Run 'rustup update stable' or pass --p2p-xcframework <path>."
      fi
    fi
    log "Building MaianP2P.xcframework (maian_p2p/build.sh --ios)"
    "$REPO_ROOT/maian_p2p/build.sh" --ios
  else
    log "Using existing MaianP2P.xcframework (pass --rebuild-frameworks to rebuild)"
  fi
  [[ -d "$P2P_XCFRAMEWORK" ]] || die "Missing $P2P_XCFRAMEWORK after build"
fi

if [[ "$MAIAN_IOS_DIRECT" == "1" ]]; then
  if [[ -n "$DIRECT_XCFRAMEWORK_SRC" ]]; then
    [[ -d "$DIRECT_XCFRAMEWORK_SRC" ]] || die "Prebuilt MaianDirect.xcframework not found: $DIRECT_XCFRAMEWORK_SRC"
    log "Staging MaianDirect.xcframework from $DIRECT_XCFRAMEWORK_SRC"
    rm -rf "$DIRECT_XCFRAMEWORK"
    ditto "$DIRECT_XCFRAMEWORK_SRC" "$DIRECT_XCFRAMEWORK"
  elif [[ "$REBUILD_FRAMEWORKS" -eq 1 || ! -d "$DIRECT_XCFRAMEWORK" ]]; then
    log "Building MaianDirect.xcframework (soulseek_ios/build.sh)"
    "$REPO_ROOT/soulseek_ios/build.sh"
  else
    log "Using existing MaianDirect.xcframework (pass --rebuild-frameworks to rebuild)"
  fi
  [[ -d "$DIRECT_XCFRAMEWORK" ]] || die "Missing $DIRECT_XCFRAMEWORK after build"
fi

# 2. Resolve Dart dependencies, CocoaPods, and build Release arm64 Runner.app without code signing.
export MAIAN_IOS_P2P
export MAIAN_IOS_DIRECT

log "Running flutter pub get"
if [[ "$OFFLINE" -eq 1 ]]; then
  (cd "$APP_DIR" && flutter pub get --offline)
else
  if ! (cd "$APP_DIR" && flutter pub get); then
    log "Online flutter pub get failed; retrying with --offline"
    (cd "$APP_DIR" && flutter pub get --offline)
  fi
fi

log "Running pod install (MAIAN_IOS_P2P=$MAIAN_IOS_P2P MAIAN_IOS_DIRECT=$MAIAN_IOS_DIRECT)"
(cd "$APP_DIR/ios" && pod install)

log "Building Release arm64 iOS app (--no-codesign)"
(
  cd "$APP_DIR"
  flutter build ios \
    --release \
    --no-codesign \
    --no-pub \
    --build-name "$BUILD_NAME" \
    --build-number "$BUILD_NUMBER"
)

RUNNER_APP="$APP_DIR/build/ios/iphoneos/Runner.app"
[[ -d "$RUNNER_APP" && ! -L "$RUNNER_APP" ]] || die "Expected built app folder at $RUNNER_APP"

# 2b. Read-only file-type preflight before anything copies or reads the app.
#     find uses lstat and opens only folders: symlinks are not followed (they
#     are kept as bundle links and their targets are checked in step 4f), and
#     special files (FIFOs, sockets, devices) are rejected without opening
#     them, since ditto would block on a FIFO. Names and paths are not printed
#     (find errors are silenced; its failure status still stops the run).
SPECIAL_COUNT="$(find "$RUNNER_APP" ! -type f ! -type d ! -type l -print0 2>/dev/null | tr -cd '\000' | wc -c | tr -d ' ')" \
  || die "Could not inspect file types in the built app; nothing was written."
[[ "$SPECIAL_COUNT" == "0" ]] \
  || die "The built app holds $SPECIAL_COUNT unsupported special file(s) (FIFO, socket or device); nothing was written."

# 3. Copy Runner.app into a clean Payload/ staging folder and strip any signing artifacts.
PAYLOAD_DIR="$STAGING_ROOT/Payload"
STAGED_APP="$PAYLOAD_DIR/Runner.app"
mkdir -p "$PAYLOAD_DIR"
log "Staging Payload/Runner.app"
ditto "$RUNNER_APP" "$STAGED_APP"

log "Stripping any _CodeSignature directories and embedded.mobileprovision files"
find "$STAGED_APP" -name "_CodeSignature" -type d -prune -exec rm -rf {} +
find "$STAGED_APP" -name "embedded.mobileprovision" \( -type f -o -type l \) -delete
find "$STAGED_APP" -name ".DS_Store" -type f -delete
chmod -R u+rwX,go+rX,go-w "$STAGED_APP"

# 4. Strict pre-packaging verification of Payload/Runner.app.
log "Verifying Payload/Runner.app"

verify_device_arm64() {
  local binary="$1"
  local label="$2"
  [[ -f "$binary" ]] || die "Missing binary for $label: $binary"
  local archs
  archs="$(lipo -archs "$binary" 2>/dev/null || true)"
  [[ " $archs " == *" arm64 "* ]] || die "$label binary is not arm64 (got: ${archs:-unknown})"
  local build_info
  build_info="$(otool -l "$binary" | awk '/LC_BUILD_VERSION/,/ntools/' || true)"
  if [[ "$build_info" == *"IOSSIMULATOR"* || "$build_info" == *"platform 7"* ]]; then
    die "$label binary is built for iOS Simulator instead of iOS device (arm64)"
  fi
  if [[ "$build_info" != *"platform IOS"* && "$build_info" != *"platform 2"* ]]; then
    # Fallback check for legacy LC_VERSION_MIN_IPHONEOS
    if ! otool -l "$binary" | grep -q "LC_VERSION_MIN_IPHONEOS"; then
      die "$label binary does not declare iOS device platform in Mach-O load commands"
    fi
  fi
}

# 4a. Confirm zero signature, provisioning profile, or paid entitlement remnants (R3).
LEFTOVER_SIGS="$(find "$STAGED_APP" \( -name "_CodeSignature" -o -name "embedded.mobileprovision" \) -print)"
[[ -z "$LEFTOVER_SIGS" ]] || die "Found unstripped signing artifacts:\n$LEFTOVER_SIGS"
if grep -q "CODE_SIGN_ENTITLEMENTS" "$APP_DIR/ios/Runner.xcodeproj/project.pbxproj"; then
  die "Runner.xcodeproj declares CODE_SIGN_ENTITLEMENTS; free-account sideloaded builds require zero paid entitlements (R3)"
fi

# 4b. Verify main Runner executable is arm64 device binary.
verify_device_arm64 "$STAGED_APP/Runner" "Runner"

# 4c. Verify Info.plist metadata and URL scheme.
INFO_PLIST="$STAGED_APP/Info.plist"
[[ -f "$INFO_PLIST" ]] || die "Missing Info.plist at $INFO_PLIST"

PLIST_SHORT_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST" 2>/dev/null || true)"
PLIST_BUILD_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INFO_PLIST" 2>/dev/null || true)"
PLIST_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INFO_PLIST" 2>/dev/null || true)"

[[ "$PLIST_SHORT_VER" == "$BUILD_NAME" ]] || die "Info.plist CFBundleShortVersionString='$PLIST_SHORT_VER' != expected '$BUILD_NAME'"
[[ "$PLIST_BUILD_VER" == "$BUILD_NUMBER" ]] || die "Info.plist CFBundleVersion='$PLIST_BUILD_VER' != expected '$BUILD_NUMBER'"
[[ -n "$PLIST_BUNDLE_ID" ]] || die "Info.plist CFBundleIdentifier is empty"

if ! /usr/libexec/PlistBuddy -c 'Print :CFBundleURLTypes' "$INFO_PLIST" 2>/dev/null | grep -Eq '^[[:space:]]*maian[[:space:]]*$'; then
  die "Info.plist CFBundleURLTypes is missing the 'maian' URL scheme"
fi

# 4d. Verify MaianP2P.framework (device arm64 + maian_friends_* C exports).
if [[ "$MAIAN_IOS_P2P" == "1" ]]; then
  P2P_BIN="$STAGED_APP/Frameworks/MaianP2P.framework/MaianP2P"
  verify_device_arm64 "$P2P_BIN" "MaianP2P.framework"
  P2P_EXPORTS="$(nm -gU "$P2P_BIN" 2>/dev/null || true)"
  REQUIRED_FRIENDS_SYMBOLS=(
    maian_friends_start
    maian_friends_set
    maian_friends_status
    maian_friends_next
    maian_friends_reply
    maian_friends_request
    maian_friends_network_change
    maian_friends_stop
  )
  for sym in "${REQUIRED_FRIENDS_SYMBOLS[@]}"; do
    if ! grep -Eq "(^|[[:space:]])_?${sym}$" <<<"$P2P_EXPORTS"; then
      die "MaianP2P.framework is missing exported symbol: $sym"
    fi
  done
  log "Verified MaianP2P.framework (device arm64, ${#REQUIRED_FRIENDS_SYMBOLS[@]} maian_friends_* exports present)"
fi

# 4e. Verify MaianDirect.framework (device arm64).
if [[ "$MAIAN_IOS_DIRECT" == "1" ]]; then
  DIRECT_BIN="$STAGED_APP/Frameworks/MaianDirect.framework/MaianDirect"
  verify_device_arm64 "$DIRECT_BIN" "MaianDirect.framework"
  log "Verified MaianDirect.framework (device arm64)"
fi

# 4f. Fail closed on personal build paths (debug stabs, App.framework file:// URLs,
#     SDK / pub cache / DerivedData / checkout paths). Read-only: nothing is
#     stripped or rewritten. Exit 1 = findings, 2 = inspection failed; both stop
#     the run before the output directory is touched. Findings never print the
#     matching text.
PYTHON3="$(xcrun --find python3 2>/dev/null || command -v python3 || true)"
[[ -n "$PYTHON3" && -x "$PYTHON3" ]] || die "python3 not found (needed for the privacy check)"
PRIVACY_CHECK="$SCRIPT_DIR/ios_ipa_privacy_check.py"
[[ -f "$PRIVACY_CHECK" ]] || die "Missing $PRIVACY_CHECK"
log "Checking Payload/Runner.app for personal build paths"
PRIVACY_STATUS=0
"$PYTHON3" -I "$PRIVACY_CHECK" "$STAGED_APP" || PRIVACY_STATUS=$?
if [[ "$PRIVACY_STATUS" -ne 0 ]]; then
  die "Privacy check failed (status $PRIVACY_STATUS); nothing was written. Rebuild from a neutral location as described in docs/IOS_SIDELOADING.md."
fi

# 5. Package .ipa and write matching .sha256 checksum file.
#    Both are built inside the staging folder first and only moved into the
#    output directory once complete, so a failure never leaves a partial file
#    or removes an earlier output.
IPA_NAME="Mai-An-${BUILD_NAME}-${BUILD_NUMBER}-ios-arm64-unsigned.ipa"
STAGED_IPA="$STAGING_ROOT/out/$IPA_NAME"
mkdir -p "$STAGING_ROOT/out"
log "Packaging $IPA_NAME"
(cd "$STAGING_ROOT" && zip -qry "$STAGED_IPA" Payload)
(cd "$STAGING_ROOT/out" && shasum -a 256 "$IPA_NAME" > "${IPA_NAME}.sha256")

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
IPA_PATH="$OUTPUT_DIR/$IPA_NAME"
SHA_PATH="${IPA_PATH}.sha256"
# Copy next to the destination (same file system), then rename into place.
cp "$STAGED_IPA" "$IPA_PATH.partial.$$"
cp "$STAGED_IPA.sha256" "$SHA_PATH.partial.$$"
mv -f "$IPA_PATH.partial.$$" "$IPA_PATH"
mv -f "$SHA_PATH.partial.$$" "$SHA_PATH"
log "Wrote $IPA_PATH"

IPA_BYTES="$(stat -f%z "$IPA_PATH")"
IPA_SHA256="$(awk '{print $1}' "$SHA_PATH")"

echo ""
echo "============================================================"
echo "Unsigned iOS IPA ready:"
echo "  File:        $IPA_PATH"
echo "  Checksum:    $SHA_PATH"
echo "  Bundle ID:   $PLIST_BUNDLE_ID"
echo "  Version:     $PLIST_SHORT_VER (build $PLIST_BUILD_VER)"
echo "  Size:        $IPA_BYTES bytes"
echo "  SHA-256:     $IPA_SHA256"
echo "  Frameworks:  MAIAN_IOS_P2P=$MAIAN_IOS_P2P, MAIAN_IOS_DIRECT=$MAIAN_IOS_DIRECT"
echo "============================================================"
