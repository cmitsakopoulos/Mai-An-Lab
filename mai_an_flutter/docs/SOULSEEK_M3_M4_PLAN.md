# Soulseek M3 and M4: what's left

Status: 2026-12-01. **The engine works on the real Soulseek network** (step 8.5 passed, see §4). M3 (sharing, uploads) and M4 (messages, rooms, wishlist, privileges, user info, browse) are built and tested on the Mac; their Soulfind phone checks (§1, §2) still haven't run. This file keeps only the remaining work. The full design, decisions and progress log are in git: `git show 6551b98:mai_an_flutter/docs/SOULSEEK_M3_M4_PLAN.md`. Background: `SOULSEEK_INVESTIGATION.md` §9 (evidence IDs R…, P…, C…, E…). Wire format: `SOULSEEK_ENGINE_CONTRACT.md` §6.

**Goal:** the smallest client that meets the network's rules (chat, search, wishlist, download, upload, privileges; R1, R2), so the engine may log in to the official server. Fail-closed VPN, no linger, offline by default (D3–D5, D8) apply to everything. M4 stays discreet (Q3): inside the Soulseek sheet only, unread badges, no notifications.

## Where things stand

- **Branch `flutter-port`, not pushed.** M4 is `6551b98`; this trimmed plan is the commit after it. Before it: `73d0bb6` (M3), `67b992d` (TestPeer browse/probe).
- **Done on the phone:** step 0 (login, search, byte-identical download through Tailscale).
- **Where the code is:**
  - Engine (`soulseek_engine/src/`): `SessionShares.cs` + `ShareIndex.cs` + `UploadSlots.cs` (M3), `SessionChat.cs` + `Chat.cs` (M4), dispatch in `Calls.cs` / `SessionCalls.cs`.
  - Mai-An (`lib/soulseek/`): `soulseek_shares.dart` (M3), `soulseek_store.dart` + `soulseek_chat.dart` + `soulseek_chat_ui.dart` (M4); messages and wishlist live in `<data>/soulseek_chat.json`, never in state exports.
- **Both APKs are built** for `100.122.228.64:2242` but not installed. The Search redesign (§5) is committed after `d633ff8`; its phone check is §5a.

## 1. M3 on the phone (next)

1. Start Soulfind and TestPeer (see Test rig), install both APKs, phone on Tailscale with the Mac as exit node.
2. Put two or three tracks in `/storage/emulated/0/Music/Soulseek Share` (`adb push` the test tones into `Artist/Album`). Settings → Account → Soulseek sharing → Rescan shows the count.
3. Go online. The first time, Android asks for the engine's music access (`PermissionActivity`); allow, go online again.
4. From the Mac as another user (`--user probe --pass test --listen 50002`):
   - `search --query <word in a shared name>`: the phone answers.
   - `browse --target oogabooga420`: folders, files, user info ("Mai-An for Android", slots).
   - `search … --download /tmp/out`: file arrives intact (MD5); the Uploads list appears in the Soulseek sheet.
   - `probe --target oogabooga420 --known '<exact @@maian\… name>'`: exit 0 = every hostile name refused. (Against the Mac's own TestPeer one case-changed name is served; that's TestPeer, not the engine.)
5. Phone-only checks: `adb logcat SoulseekEngine:V '*:S'`; TestPeer's request reaches the phone's listener (inbound sockets pass `VpnGate.BindSocket`'s local-address check); going offline cuts an upload in progress.

**Done when:** TestPeer searches, browses and downloads our share; names outside the index (`..\`, absolute paths) are refused; excluded phrases never appear in our answers.

## 2. M4 on the phone

1. `dotnet tools/TestPeer/bin/Release/net10.0/TestPeer.dll chat --server 100.122.228.64:2242 --user probe --pass test --listen 50002 --target oogabooga420 --room maian-test`. The phone gets a message (Soulseek sheet → Community → Messages shows 1 unread; the pill says "1 new"). Reply from the phone; TestPeer prints the echo.
2. Rooms → `maian-test` → say something: TestPeer prints it. Leave, rejoin, go offline: the room is gone.
3. Wishlist: Search on Soulseek → bookmark icon saves a word from a test tone's name. With TestPeer `share` running as `peer1`, a hit arrives after one interval: **12 minutes** on Soulfind, so stay online and in the app that long.
4. Search on Soulseek → a folder's person button → Browse files: peer1's tones; download one.
5. Message the phone while it's offline, then go online: it arrives once.

**Done when:** two accounts message each other (including offline), talk in a room, get a wishlist hit, and privilege days show.

**Soulfind quirks already handled:** its message ids are random 32-bit, so about half are negative and Soulseek.NET won't ack them. The engine skips those acks; Mai-An dedupes by id (they replay every login on Soulfind). Messages with a line break are dropped silently by servers: the engine refuses them, Mai-An sends line breaks as spaces. Max 2048 bytes.

## 3. S3 check (by hand)

While online, swipe away the "Soulseek is online" notification: it must come back.

## 4. Step 8: identity, licence, official server

**Progress 2026-12-01:** 2, 3 and 4 done (not yet committed). 4: `ServerConfig.ShareRequirement` refuses the official server with nothing shared, and a session there ends (reason `shares`) if the share is emptied; Mac test `tools/ServerConfigTest`. 2: Settings → About → Soulseek engine (notice, disclaimer, full licence sheet), the licence in the Licenses page, `soulseek_engine/LICENSE` and `assets/LICENSE` in the engine APK, `THIRD_PARTY.md` row. 3: the Additional Terms are read in full (from the NuGet package); we use the library unmodified, so what applies is notices in the UI (2a), the licence with every copy (2d), a unique client version (5), no endorsement claim (4e). **1 done:** the client version is `20261201` (above slskd's literal range 760–7699999; `52031` was first proposed but is inside it), a setting in Settings → Account → Soulseek ("Client version"), sent with `setClientVersion` before each login; both sides refuse 100, 760–7699999, 9999. The user chose not to register it for now: the licence asks for a good-faith uniqueness check (done) and a change if a clash is reported, not registration. Register it if Mai-An is ever given to others.

1. Choose an unused client minor version, tell the protocol doc's maintainers so it's listed (P9), and replace the placeholder `7601` in `soulseek_engine/src/Session.cs`.
2. About screen in Mai-An: the engine's licence and Soulseek.NET's legal notices; a `THIRD_PARTY.md` row.
3. Read the full §7 of Soulseek.NET's LICENSE (open since the investigation).
4. **Not built yet:** the engine must refuse the official server while the share index is empty (Q1: sharing is required there). Add it to the login path next to the `OfficialAllowed` check in `src/ServerConfig.cs`, with a reason Mai-An shows.
5. Only after 1–4 and everything above passes on Soulfind: `OfficialAllowed = true`, build with `server.slsknet.org:2271` (Soulfind builds stay possible). The 30 s reconnect floor and backoff are already in Mai-An (R8); one account, chosen by the user (R7). One supervised login, with `tcpdump` confirming nothing leaves outside the VPN. Optional: a short note to the Soulseek admins.

**Never touch the real network before this step, and only with the user present.**

**8.5 passed 2026-12-01** (Pixel 8, ProtonVPN on mobile data, the user's own account, client version 20261201). Logged in to `server.slsknet.org` (208.76.170.59:2271), listener on `10.2.0.2:59032`; all 223 engine sockets had local address 10.2.0.2 (checked from `/proc/net/tcp*` by the engine's uid, instead of tcpdump); going offline ended the session at once. Found and fixed on the real network: `VpnGate.BindSocket` leaked the dup'd fd of every outgoing socket (`ParcelFileDescriptor` must be `Close()`d on the Java side; it caused ~21k CloseGuard warnings and constant GCs); `userInfo` timed out because the official server doesn't answer a plain status request for an unknown name (now uses the watch request, then unwatches; adds files/folders/speed); Soulseek.NET's `messageTimeout` raised from 5 s to 12 s. The fixed build hasn't been re-run on the phone yet. **The M3 hostile-name probe (§1 step 4) has still never run on the phone.**

Builds are now for the real server; for Soulfind tests rebuild with `./build.sh 100.122.228.64:2242`.

## 5. Step 9: redesign the Search interface

The user's request: once Soulseek is done, improve the controls and look of the whole Search screen (`lib/search/`).

**First pass done (2026-11-30, committed, not yet seen on the phone; see 5a):**
- Source switch: the three pills are now one chip (`SourcePickerChip` in `lib/search/search_toolbar.dart`) that opens an animated anchored menu with each source's status (Ready / Not set up / Soulseek Online, Offline…).
- Sort and filter (`lib/search/search_refine.dart`, `SearchRefine`): sort chip + filter button with a badge in the same row, a "Sort & filter" sheet. Qobuz/Deezer: best match, title, artist, newest, oldest; hide what I already have. Soulseek: best, quality, size, speed, queue, title, artist, user; lossless only, free slot only, formats, lowest bitrate. All: filter within results. The sort and standing filters persist per source (`search_refine_<source>` in prefs); the text filter resets with each search. File filters also thin a folder's files when it's opened or downloaded.
- Smaller fixes: a Stop button on the Soulseek progress card (keeps what arrived), no Artists tab on Soulseek and "Folders" instead of Albums, the person button on Soulseek track rows too, a shown/total count, "filters hide everything" state with Clear, source-aware search hint, section headers no longer overflow on narrow phones.
- Tests: `test/search_refine_test.dart`, plus Soulseek sort/filter, stop, and a 340 px screen test in `test/soulseek_test.dart`.

Still open for the redesign: results reshuffle while Soulseek answers stream in; no ownership badges on Soulseek results (so no "hide what I have" there); the wishlist action is still a header icon.

### 5a. Handoff: check the first pass on the phone

Committed in the commit after `d633ff8`. Unit and widget tests pass (Flutter Search + Soulseek: 110), but nobody has seen it on a device. Your job: run the checks below on the Pixel 8, record what you find here (✅ / ❌ + one line each), fix small problems with a test that covers them, and leave anything larger listed under "Still open". Commit only when the user asks.

**Setup**
1. `adb devices` (flaky cable). `adb shell svc power stayon usb`.
2. The APK at `build/app/outputs/flutter-apk/app-release.apk` was built from this commit. If anything in `lib/` is newer, rebuild with `flutter build apk --release`. Then `adb install -r` it.
3. Soulseek needs the test rig (see Test rig): Soulfind and TestPeer `share` as `peer1`, phone on Tailscale with the Mac as exit node. Check with `pgrep -fl soulfind` / `pgrep -fl TestPeer`; start whichever is missing.
4. The test share has only three FLAC tones, which is too little to exercise the filters. Before starting TestPeer, add a lossy file and a second folder, e.g. `ffmpeg -f lavfi -i sine=f=440:d=20 -b:a 192k "~/Developer/soulseek_test_share/Other Artist - Mixed/01 - Sine Tone 4.mp3"` plus a 320k MP3 and an `.m4a` in the same folder. Then restart TestPeer so it rescans.
5. Watch `adb logcat flutter:V '*:S'` for exceptions. Release builds don't draw overflow stripes, so look for clipped text on screen too. Screenshots: `adb exec-out screencap -p > shot.png` (app only; never the notification shade), or `uiautomator dump` for text.

**Checks**

| # | Where | Do | Expect |
|---|---|---|---|
| 1 | Search tab, top | Look | One chip "● Qobuz ⌄" (or the current source), no row of three pills |
| 2 | Source chip | Tap | Menu grows out of the chip, rows slide in one after another, chevron turns; each row has a status (Ready / Not set up; Soulseek: Ready when offline, Online / Connecting… while connected); current source marked |
| 3 | Menu | Pick another source | Chip updates, menu closes, that source's cached results come back |
| 4 | Menu | Tap outside; and Android back | Closes, source unchanged |
| 5 | Qobuz or Deezer (if credentials set) | Search a common artist | Row shows the count, a sort icon and a filter button |
| 6 | Sort | Pick Title, then Newest, Oldest | Chip shows the label; list reorders; unknown years last both ways |
| 7 | Filter sheet | Type in "Within these results" | Count reads "N of M", badge shows 1, bottom button "Show N results" |
| 8 | Filter sheet | Search something you own, turn on "Hide what I already have" | Owned rows gone |
| 9 | Filter sheet | Narrow to nothing | Empty state "filters hide everything" with Clear filters, which works |
| 10 | Persistence | Set a sort + Hide owned, kill the app, reopen, search | Sort and Hide owned kept; text filter empty. A new search also clears the text filter |
| 11 | Soulseek | Search "sine" | Hint reads "Search Soulseek: artist, album, file…"; tabs have no Artists, "Folders" instead of Albums |
| 12 | Soulseek progress card | Tap **Stop** while answers arrive | Results stay, card goes away, no more arrive |
| 13 | Soulseek sorts | Quality, Size, Speed, Queue, User | Each reorders sensibly (FLAC above 320k above 192k for Quality) |
| 14 | Soulseek filters | Lossless only; then Formats MP3; then Lowest bitrate 256; then Free slot only | Lossless: only FLAC; MP3: only MP3s; 256: the 192k MP3 is gone and FLAC stays; the badge counts the groups |
| 15 | Folder with "Lossless only" on | Open the mixed folder; download it | Only lossless files are listed and downloaded |
| 16 | Soulseek track row | Person button | User sheet opens (info / message / browse) |
| 17 | Narrow screen | `adb shell wm density 560`, repeat 1, 5, 7, 11; then `adb shell wm density reset` | Nothing clipped or overlapping; chip name ellipsizes; count shrinks |
| 18 | Feel | Open and close menu and sheet a few times | Smooth, no jank, matches the app's frosted style; also check light theme if the app has one |

**Done when:** every row is ✅ or has a fix or a note under "Still open". Afterwards, tell the user the results, `adb shell svc power stayon false`, and remove the extra test files from the share if you added them.

**Still open, 2026-12-14.** Rows 1–18 await Pixel access. The Mac fixture ran the Search interactions at 412 and 340 logical px, including the mixed-folder download request. The baseline records the observation and outstanding device action for each row. [§5a outcomes and before screenshots](../../docs/images/search-5.1/README.md)

## 6. Step 10: Search results without the bloat (user's request 2026-12-01)

After the real-network test the user wants bugs ironed out and the Search UI simplified:
1. The Soulseek status pill (with go offline) sits over the results and gets in the way. Move it out of the results' way.
2. No "hero" cards on the first results page: the Tracks / Folders switch is already at the top, so the overview page repeats it.
3. Results are hard to read. Use the Library list view's row design for Search results so the app is consistent, and move extra detail (bitrate, size, user, slots, queue, user actions) into a Search-specific long press, like the Library's long press.

**First pass built 2026-12-01 (not committed, not yet seen on the phone):** `SoulseekDockPill` is a small centred capsule (dot, "Soulseek", short status, unread count; Go offline lives in the sheet it opens). `SearchViewMode.all`, the hero card, Top Songs and the album/artist shelves are gone: Soulseek opens on Folders | Tracks, the others on Tracks | Albums | Artists. `SearchResultRow` is drawn like `TrackRow` / the Library tiles (format badge or kind icon, title, "artist · album" or "artist · N files", length, one download button, chevron). Long press opens `showSearchResultMenu` (`lib/search/search_result_menu.dart`): a card with quality (bit depth, kHz, kbps), size, length, who shares it, their queue and speed, the folder; then Preview, Download, Select…, and the Soulseek user (info, browse, message). Tapping a Soulseek file (nothing to preview) opens the same sheet.

## Known gaps (small, decide whether to fix)

- The upload slot limit follows Wi-Fi/mobile at login and when each upload is queued, not on a network-change event.
- The status notification refreshes on download changes only, so "N uploading" can lag.
- No battery-exemption fallback in `PermissionActivity` (it asks only for music access).
- `SendUploadSpeedAsync` reports each upload's average speed, unsmoothed.

## Test rig

- **Soulfind** on the Mac: from `~/Developer/soulfind-data`, `rm -f soulfind.db && ~/Developer/soulfind/bin/soulfind -d soulfind.db -p 2242` (locally patched to skip `sqlite3_config` SINGLETHREAD). Accounts are created on first login.
- **Tailscale:** the Mac `100.122.228.64` is the exit node; the phone `pixel-8` (`100.91.59.77`) uses it, which also satisfies the VPN check. On the user's public Wi-Fi this is the only path.
- **TestPeer** must use the Tailscale address, not `127.0.0.1`: `dotnet tools/TestPeer/bin/Release/net10.0/TestPeer.dll share --server 100.122.228.64:2242 --user peer1 --pass test --listen 50001 --dir ~/Developer/soulseek_test_share` (three FLAC sine tones). Modes: `share`, `search`, `browse`, `probe`, `chat`; usage at the top of `tools/TestPeer/Program.cs`. Check running ones with `pgrep -fl soulfind` / `pgrep -fl TestPeer`.
- **Builds:** engine `soulseek_engine/build.sh 100.122.228.64:2242` → `bin/Release/net10.0-android/android-arm64/com.maian.soulseek_engine-Signed.apk`. Mai-An `flutter build apk --release` → `build/app/outputs/flutter-apk/app-release.apk`, package `com.mitsakopoulos.maianlab.mai_an_lab.port`. Both signed with `~/.android/debug.keystore`; `adb install -r`. Mai-An's Soulseek account: `oogabooga420`.
- **Mac tests:** in `soulseek_engine/`, `dotnet run --project tools/<CallsTest|ShareIndexTest|UploadSlotsTest|ChatTest|RouteCoverageTest>` (exit code = failures). Flutter: `test/soulseek_test.dart`, `soulseek_native_engine_test.dart`, `soulseek_shares_test.dart`, `soulseek_chat_test.dart` (83 pass). Failing tests not ours: `download_dock_test`, `scan_real_test`, `settings_search_test`.

## Lessons from the phone

- The phone finds what the Mac can't (inbound sockets, trimming, MediaStore streams). Anything Soulseek.NET reaches through `dynamic` or reflection may need `Trimming.xml`.
- In the trimmed build Soulseek.NET's errors arrive as resource keys; show the engine's own messages.
- Leaving the app ends the session (no linger), so a swipe home mid-test ends it.

## Working with the user

- Check `adb devices` before each step (flaky cable). Don't suggest wireless debugging on public networks.
- `adb shell svc power stayon usb` during a test; `svc power stayon false` afterwards.
- Don't screenshot the notification shade; use `uiautomator dump`.
- Phone steps wait for the user; meanwhile continue Mac-testable work.
- Commit only when asked.
