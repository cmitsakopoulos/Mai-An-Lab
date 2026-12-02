#!/usr/bin/env bash
# One-off: move everything from the pre-release app "Mai An (port)"
# (com.mitsakopoulos.maianlab.mai_an_lab.port) into "Mai An"
# (com.mitsakopoulos.maianlab.mai_an_lab) on the connected phone: library,
# playlists, play counts, settings, EQ, queue, chats, Soulseek, Companion
# pairing. The whole files/ folder is copied, not a state bundle.
#
#   tool/migrate_port.sh              do it
#   tool/migrate_port.sh --dry-run    copy and rewrite only; on the phone,
#                                     only step 1 happens
#   tool/migrate_port.sh --from TAR   start at step 2 from a copy made
#                                     earlier (if step 4 was interrupted)
#   tool/migrate_port.sh --yes        don't ask before uninstalling
#
# Needs the phone plugged in with USB debugging on, the release key
# (android/key.properties), and the engine built with
# `soulseek_engine/build.sh --release`. Installing STOPS PLAYBACK.
#
#   1. Installs a debug build of this code under the old ID, over the
#      installed one (same debug key, so the data stays). Release builds
#      can't be read over adb; debug builds can (run-as).
#   2. Copies its files/ folder to the Mac (kept in
#      tools/state_backups/port_files_<time>.tar), checks every database,
#      and rewrites stored paths that name the old package.
#   3. Uninstalls the port and the old Soulseek engine, after asking. They
#      are signed with the old debug key, and Android won't install an app
#      signed with another key while they declare the same engine
#      permission. Music the engine downloaded stays in Music/Soulseek.
#   4. Installs a debug build of Mai An, puts the files in place, installs
#      the release build over it (data kept), then the new engine, grants
#      the permissions the old apps had, and starts Mai An.
set -euo pipefail

OLD=com.mitsakopoulos.maianlab.mai_an_lab.port
NEW=com.mitsakopoulos.maianlab.mai_an_lab
ENGINE=com.maian.soulseek_engine
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$(cd "$HERE/.." && pwd)"
REPO="$(cd "$APP/.." && pwd)"
APK_DIR="$APP/build/app/outputs/flutter-apk"
ENGINE_APK="$REPO/soulseek_engine/bin/Release/net10.0-android/android-arm64/$ENGINE-Signed.apk"

dry=0 from="" yes=0
while (($#)); do
  case $1 in
    --dry-run) dry=1 ;;
    --yes) yes=1 ;;
    --from) from=${2:?--from needs a .tar}; shift ;;
    -h|--help) sed -n '2,31p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1 (see --help)" >&2; exit 2 ;;
  esac
  shift
done

SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android}}"
ADB="${ADB:-$SDK/platform-tools/adb}"
[[ -x $ADB ]] || ADB="$(command -v adb)" || { echo "No adb found" >&2; exit 1; }
command -v sqlite3 >/dev/null || { echo "Needs sqlite3" >&2; exit 1; }
[[ -f "$APP/android/key.properties" ]] || {
  echo "No android/key.properties: Mai An would be signed with the debug key." >&2
  exit 1
}
if [[ ! -f $ENGINE_APK ]]; then
  echo "No engine build at $ENGINE_APK" >&2
  echo "Run soulseek_engine/build.sh --release first." >&2
  exit 1
fi

"$ADB" get-state >/dev/null 2>&1 || {
  echo "No device. Plug the phone in (unlocked, USB debugging on)." >&2
  exit 1
}
installed() { "$ADB" shell pm list packages "$1" | tr -d '\r' | grep -qx "package:$1"; }
version_code() {
  "$ADB" shell dumpsys package "$1" | tr -d '\r' |
    sed -n 's/.*versionCode=\([0-9]*\).*/\1/p' | head -1
}
granted() {
  "$ADB" shell dumpsys package "$1" | tr -d '\r' |
    grep -q "android.permission.$2: granted=true"
}

cd "$APP"

if [[ -n $from ]]; then
  [[ -s $from ]] || { echo "No such copy: $from" >&2; exit 1; }
  BACKUP="$from"
  echo "1-2/4 Using the copy $BACKUP"
else
  installed "$OLD" || { echo "$OLD is not installed: nothing to move." >&2; exit 1; }
  ours=$(sed -n 's/^version: *[^+]*+//p' "$APP/pubspec.yaml")
  theirs=$(version_code "$OLD")
  if [[ -n $theirs ]] && ((theirs > ours)); then
    echo "The installed port is versionCode $theirs, newer than this checkout's $ours." >&2
    echo "Raise the +N in pubspec.yaml above $theirs and run again." >&2
    exit 1
  fi

  # ── 1. make the old app readable ──────────────────────────────────────────
  if ! "$ADB" shell "run-as $OLD true" 2>/dev/null; then
    echo "1/4 Installing a debuggable copy of the port (to read its data)…"
    ORG_GRADLE_PROJECT_maianLegacyPort=true \
      flutter build apk --debug --target-platform android-arm64 >/dev/null
    "$ADB" install -r "$APK_DIR/app-debug.apk" >/dev/null
    "$ADB" shell "run-as $OLD true" || { echo "run-as still refused for $OLD" >&2; exit 1; }
  else
    echo "1/4 The port is already a debug build."
  fi

  # ── 2a. copy ──────────────────────────────────────────────────────────────
  "$ADB" shell am force-stop "$OLD"
  BACKUP="$REPO/tools/state_backups/port_files_$(date +%Y%m%d_%H%M%S).tar"
  mkdir -p "$(dirname "$BACKUP")"
  "$ADB" exec-out run-as "$OLD" tar -cf - files >"$BACKUP"
  [[ -s $BACKUP ]] || { echo "Copied nothing from $OLD" >&2; exit 1; }
fi
echo "2/4 $(tar -tf "$BACKUP" | grep -vc '/$') files ($(du -h "$BACKUP" | cut -f1)), kept in $BACKUP"

# ── 2b. check and rewrite ───────────────────────────────────────────────────
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
tar -xf "$BACKUP" -C "$TMP"
[[ -f $TMP/files/data/library.db ]] || { echo "The copy has no files/data/library.db" >&2; exit 1; }
# A file's first 15 bytes, no pipe (pipefail and an early-exiting grep
# would turn SIGPIPE into "not a database").
is_sqlite() { [[ $(LC_ALL=C head -c 15 "$1") == "SQLite format 3" ]]; }

# SQLite: fold each WAL into its database, check it, then rewrite TEXT
# values that name the old package (stored paths into the private folder).
while IFS= read -r -d '' db; do
  is_sqlite "$db" || continue
  sqlite3 "$db" 'PRAGMA wal_checkpoint(TRUNCATE); PRAGMA journal_mode=DELETE;' >/dev/null
  rm -f "$db-wal" "$db-shm"
  ok=$(sqlite3 "$db" 'PRAGMA integrity_check' | head -1)
  [[ $ok == ok ]] || { echo "${db#$TMP/} fails its integrity check: $ok" >&2; exit 1; }
  n=0
  # Plain tables only: full-text indexes (virtual tables and their shadow
  # tables) follow through the app's own triggers, which need
  # trusted_schema (off in macOS's sqlite3).
  for t in $(sqlite3 "$db" "SELECT name FROM sqlite_master t WHERE type='table' AND name NOT LIKE 'sqlite_%' AND sql NOT LIKE 'CREATE VIRTUAL%' AND NOT EXISTS (SELECT 1 FROM sqlite_master v WHERE v.sql LIKE 'CREATE VIRTUAL%' AND t.name LIKE v.name || '\\_%' ESCAPE '\\')"); do
    for c in $(sqlite3 "$db" "SELECT name FROM pragma_table_info('$t') WHERE upper(type) LIKE '%TEXT%' OR type=''"); do
      k=$(sqlite3 "$db" "PRAGMA trusted_schema=ON; UPDATE \"$t\" SET \"$c\" = replace(\"$c\", '$OLD', '$NEW') WHERE typeof(\"$c\")='text' AND instr(\"$c\", '$OLD') > 0; SELECT changes();")
      n=$((n + k))
    done
  done
  echo "    ${db#$TMP/}: intact; $n stored paths rewritten"
done < <(find "$TMP/files" -type f ! -name '*-wal' ! -name '*-shm' -print0)
echo "    $(sqlite3 "$TMP/files/data/library.db" 'SELECT count(*) FROM tracks') tracks in the library"

# Text files (JSON, TOML): the same rewrite.
while IFS= read -r f; do
  if is_sqlite "$f"; then continue; fi
  if LC_ALL=C grep -Iq . "$f"; then
    LC_ALL=C sed -i '' "s/${OLD//./\\.}/$NEW/g" "$f"
    echo "    ${f#$TMP/}: paths rewritten"
  else
    echo "    ${f#$TMP/}: binary, names the old package; left as is" >&2
  fi
done < <(LC_ALL=C grep -rlF "$OLD" "$TMP/files" || true)

# No AppleDouble ._ files or Mac extended attributes in the archive.
(cd "$TMP" && COPYFILE_DISABLE=1 tar --no-xattrs -cf "$TMP/new_files.tar" files)

if ((dry)); then
  echo "Dry run: stopping here. Nothing else changed on the phone."
  exit 0
fi

# Build both before removing anything, so a failed build leaves the old apps.
echo "    Building Mai An (debug, then release)…"
flutter build apk --debug --target-platform android-arm64 >/dev/null
cp "$APK_DIR/app-debug.apk" "$TMP/mai_an_debug.apk"
flutter build apk --release --target-platform android-arm64 >/dev/null

# ── 3. remove the old apps ──────────────────────────────────────────────────
engine_share=0
if installed "$ENGINE" && granted "$ENGINE" READ_MEDIA_AUDIO; then engine_share=1; fi
mic=1
if installed "$OLD" && ! granted "$OLD" RECORD_AUDIO; then mic=0; fi
echo
echo "Next: uninstall \"Mai An (port)\" and the old Soulseek engine, then install"
echo "Mai An with the port's data. The copy stays in $BACKUP;"
echo "if anything fails from here, run: $0 --from '$BACKUP'"
if ((!yes)); then
  read -r -p "Continue? [y/N] " a
  [[ $a == [yY] ]] || exit 1
fi
echo "3/4 Uninstalling the old apps…"
for p in "$OLD" "$ENGINE" "$NEW"; do
  # NEW too: a Mai An installed earlier with another key can't be updated.
  if installed "$p"; then "$ADB" uninstall "$p" >/dev/null; echo "    removed $p"; fi
done

# ── 4. into Mai An ──────────────────────────────────────────────────────────
echo "4/4 Installing Mai An and moving the data in…"
"$ADB" install "$TMP/mai_an_debug.apk" >/dev/null
"$ADB" shell am force-stop "$NEW"
"$ADB" push "$TMP/new_files.tar" /data/local/tmp/maian_files.tar >/dev/null
"$ADB" shell "run-as $NEW sh -c 'rm -rf files && tar -xf /data/local/tmp/maian_files.tar'"
"$ADB" shell rm -f /data/local/tmp/maian_files.tar
"$ADB" install -r "$APK_DIR/app-release.apk" >/dev/null
"$ADB" install "$ENGINE_APK" >/dev/null
echo "    Mai An and the Soulseek engine installed"
perms=(READ_MEDIA_AUDIO POST_NOTIFICATIONS READ_EXTERNAL_STORAGE)
((mic)) && perms+=(RECORD_AUDIO)
for p in "${perms[@]}"; do
  "$ADB" shell pm grant "$NEW" "android.permission.$p" 2>/dev/null || true
done
"$ADB" shell appops set "$NEW" MANAGE_EXTERNAL_STORAGE allow || true
if ((engine_share)); then
  "$ADB" shell pm grant "$ENGINE" android.permission.READ_MEDIA_AUDIO 2>/dev/null || true
fi
"$ADB" shell monkey -p "$NEW" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
cat <<EOF

Done. "Mai An" is running with the port's data. Check the library, playlists,
settings, Soulseek and the Mac connection.
Permissions the port had were granted again. App updates from the Mac need
"Install unknown apps" allowed once more, when the first one is offered.
EOF
