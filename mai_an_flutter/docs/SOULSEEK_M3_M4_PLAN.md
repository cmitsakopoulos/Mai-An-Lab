# Soulseek M3 and M4: the minimal full client

Status: 2026-11-30 (late). Step 0 passed on the phone, step 2 done, M3 and M4 (steps 6–7) built and tested on the Mac, neither yet run on the phone. Start with **Handoff** below. Extends `SOULSEEK_INVESTIGATION.md` §9. Evidence IDs (R…, P…, C…, E…) refer to that document's evidence log.

**Goal:** the smallest client that meets the network's rules, so the engine may log in to the official server. The rules require the "full range of features": chat, search, wishlist, download, upload and privileges (R1, R2). Search and download exist. M3 adds upload. M4 adds chat, wishlist and privileges, and switches the server.

**What stays the same:** the engine is headless. Every screen is in Mai-An. The VPN lock, the visibility rules, no linger and offline-by-default (D3–D5, D8) apply to everything below. Each feature works only while a session the user started is online.

**What "minimal" means:** each feature in its simplest useful form, built on Soulseek.NET calls that already exist (verified against Soulseek.NET 10.0.2's API docs). Nothing here extends the protocol (P1).

## Decisions (2026-11-30)

| # | Question | Decision |
|---|---|---|
| Q1 | What is shared? | **A dedicated folder, `Music/Soulseek Share`, that the user fills on purpose.** Sharing means uploading to strangers, which carries more legal risk than downloading (R4). The official server is refused while the folder is empty. |
| Q2 | Upload limits | **No speed cap, on any network.** No rule asks for one. **Slots stay capped**, for the peers' sake, not the policy's: every running upload splits the phone's upstream, so many slots means every peer gets a trickle and some time out, while a few slots at full speed finish faster (and the waiting peers see their queue position). Defaults: 3 slots on Wi-Fi, 1 on cellular, 1 per user, adjustable in Settings up to 10. |
| Q3 | Private messages from strangers | **Show all.** M4's features are built **discreetly**: they live inside the Soulseek sheet, not in Mai-An's main navigation, and nothing interrupts the user (no heads-up notifications; an unread badge on the sheet). They exist to make the client complete, not to change the app. |
| Q4 | Do uploads keep a session alive? | **No** (D5 as it stands). Leaving ends the session; any upload in progress is cut, as when you close stock Soulseek. |

## Step 0: run what exists on a phone

Nothing has run on a phone yet. M3 and M4 roughly triple the engine's network surface, so the base must be proven first:

1. **A test path that works on any Wi-Fi.** Install Tailscale on the Mac and the phone, and make the Mac the phone's exit node. The phone stays on a full tunnel (which the VPN check requires) and reaches Soulfind at the Mac's Tailscale address. Build with `./build.sh <mac-tailscale-ip>:2242`.
2. Spikes S1–S4 from the investigation: the engine starts from the background, the VPN binding holds (`tcpdump` on the non-VPN interface), the notification can't be hidden, and the sockets honour the binding.
3. Login, search and download from the phone against TestPeer.

## M3: sharing and uploads

### The share index

- **Mai-An builds it.** It scans the share folder with the existing scanner (`lib/scan/`), and sends the engine one entry per audio file: the virtual path the network sees (`@@maian\Artist\Album\01 - Title.flac`), the real path, the size, and the audio attributes (length, bitrate, sample rate, bit depth).
- **It's sent before every `connect`,** in chunks of at most 64 KB (the one-way binder buffer, as for search results). The engine keeps it in memory only. Nothing is stored between sessions.
- **The engine needs read access to the files.** It's a separate app and has no storage permission today. Add `READ_MEDIA_AUDIO` (Android 13+) and `READ_EXTERNAL_STORAGE` (12 and older), granted once through a small trampoline activity in the engine. The same activity is the S1 fallback for the battery exemption, so it's needed anyway. If the permission is missing, the engine refuses `connect` with a reason Mai-An shows.

### Answering the network

All of these are Soulseek.NET options (E2) that the engine fills in:

| Option | Behaviour |
|---|---|
| `searchResponseResolver` | Match the query against the index (all words, case-insensitive). **Drop any result containing an excluded phrase** the server sent (`ExcludedSearchPhrasesReceived`); Soulseek.NET says this filtering is mandatory (P8). At most 100 files per answer. |
| `browseResponseResolver`, `directoryContentsResolver` | The index as folders, with the same excluded-phrase filter. |
| `userInfoResolver` | A one-line description ("Mai-An for Android"), the number of upload slots, the queue length and whether a slot is free. No picture. |
| `enqueueDownload` | The security boundary. Look up the requested name **in the index, by exact match**. If it isn't there, refuse with "File not shared." Never build a path from what the peer sent. If it's there, add it to the upload queue. |
| `placeInQueueResolver` | The position in our queue. |

After login, `SetSharedCountsAsync` sends the folder and file counts. After each upload, `SendUploadSpeedAsync` reports the speed.

### The upload queue (the engine's code, per S6)

- **One queue, privileged users first.** Track privileged users with the `PrivilegedUserListReceived` and `PrivilegeNotificationReceived` events, and check unknown ones with `GetUserPrivilegedAsync`.
- **Runs uploads with `UploadAsync`.** Slots are enforced with `SlotAwaiter`. No speed cap (Q2). The file is reopened from the index entry and checked again at the moment the upload starts: it still exists, is still the indexed size, and **with symlinks resolved** is still inside the share folder (the index checks paths as text, so a link inside the folder could point anywhere).
- **Slot limits from Q2,** switched between the Wi-Fi and cellular values when the network type changes.
- **The queue lives only for the session.** When the session ends, it's dropped; the peers ask again next time, as with stock clients.

### Distributed network

Turn `enableDistributedNetwork` back on, so others' searches reach us and our shares can be found. Keep `acceptDistributedChildren` off, so the phone never relays searches for others (E3, E4). Its traffic goes through the same bound VPN.

### Mai-An

- **Settings → Account → Soulseek:** the share folder, the file count, a "Rescan" button, and the upload limits.
- **Soulseek sheet:** an Uploads list (user, file, progress), each with Cancel. The ongoing notification counts uploads too.

### Done when

On Soulfind, TestPeer can search our shares, browse them and download a file. A request for a file that isn't in the index (including `..\` and absolute paths) is refused. With two peers queued, the privileged one goes first. Excluded phrases never appear in our answers.

## M4: chat, wishlist, privileges, then the official server

### Private messages

- **In the engine:** `PrivateMessageReceived` is passed to Mai-An. `AcknowledgePrivateMessageAsync` is called only after Mai-An confirms it stored the message, so nothing is lost if Mai-An is frozen. The server re-sends unacknowledged messages at the next login. Sending uses `SendPrivateMessageAsync`.
- **In Mai-An:** a Messages page inside the Soulseek sheet, with conversations and a thread, stored in Mai-An's database. New messages show only as an unread badge on the sheet (Q3).

### Rooms

- **In the engine:** the room list (`RoomListReceived` at login, `GetRoomListAsync` to refresh), `JoinRoomAsync`, `LeaveRoomAsync` and `SendRoomMessageAsync`. `RoomMessageReceived`, `RoomJoined` and `RoomLeft` are passed to Mai-An. Private room invitations stay off.
- **In Mai-An:** a Rooms page inside the Soulseek sheet, with the list (searchable, sorted by user count), one joined room at a time, its messages and its user count. No tickers and no room administration.

### Wishlist

- **In Mai-An:** a list of saved searches in the Soulseek sheet ("Save as wishlist" on a search). It's sent to the engine before `connect`.
- **In the engine:** while online, one wishlist search every `ServerInfo.WishlistInterval` seconds (usually 12 minutes, E5), cycling through the terms, with `SearchScope.Wishlist`. New results go to Mai-An, which marks the term with a badge. This runs only inside sessions (D8).

### Privileges

- `GetPrivilegesAsync` after login: days left, shown in the Soulseek sheet and Settings.
- Privileged users go first in our upload queue (built in M3). Privilege notifications are acknowledged automatically (the Soulseek.NET default).
- **Buying privileges** links out to the Soulseek website. Giving them to others is left out.

### User info

A sheet opened from a search result or a chat. It shows `GetUserInfoAsync` (description, slots, queue), the user's status, and buttons to message them or browse their files (`BrowseAsync`, shown with the existing results UI).

### Identity and licence (C2)

1. Choose an unused client minor version and tell the protocol doc's maintainers, so it's listed (P9). Replace the placeholder in `soulseek_engine/src/Session.cs`.
2. Add an About screen in Mai-An with the engine's licence and Soulseek.NET's legal notices. Add a THIRD_PARTY.md row.
3. Read the full §7 text of Soulseek.NET's LICENSE (still open from the investigation).

### Switching to the official server

Only after everything above passes on Soulfind:
1. Set `OfficialAllowed = true` and build with `server.slsknet.org:2271`. Soulfind builds stay possible for testing.
2. The engine refuses the official server when the share index is empty (Q1).
3. The 30 s reconnect floor and backoff are already in Mai-An (R8). One account, chosen by the user (R7).
4. Optional: email the Soulseek admins a short note about Mai-An.

### Done when

On Soulfind, two accounts can message each other (including while one is offline), join and talk in a room, and get a wishlist hit. Privilege days show. Then one supervised login to the official server, with `tcpdump` confirming nothing leaves outside the VPN.

## Engine contract: API version 2

The current AIDL has one call per feature. Adding a dozen more means changing the hand-written `CallbackProxy`, `SoulseekEngineLink.kt` and the Dart engine for each. Instead, version 2 adds one general call and one general callback, and keeps the version 1 calls as they are:

```
// ISoulseekEngine
String call(String method, String argsJson);      // returns a JSON result, or {"error": "..."}

// ISoulseekEngineCallback (oneway)
void onEvent(String type, String json);           // every new event, at most ~64 KB each
```

Methods: `setShares` (chunked), `setUploadLimits`, `cancelUpload`, `sendMessage`, `ackMessage`, `roomList`, `joinRoom`, `leaveRoom`, `sayInRoom`, `setWishlist`, `privileges`, `userInfo`, `browse`.

Events: `upload`, `message`, `roomList`, `roomMessage`, `roomUser`, `wishlistResult`, `privileges`.

Each method and event gets a row in `SOULSEEK_ENGINE_CONTRACT.md`, with its JSON. Both sides move to API version 2 together, and Mai-An refuses a version 1 engine.

## Progress

- **Step 2 (API version 2) done, 2026-11-30:** `call` / `onEvent` on both sides; the engine's dispatch in `soulseek_engine/src/Calls.cs` (tested by `tools/CallsTest`); Mai-An's `NativeSoulseekEngine.call` and `events` (tested in `test/soulseek_native_engine_test.dart`). Contract §6.
- **M3 built, not yet run on the phone:** Mai-An lists the share folder (`lib/soulseek/soulseek_shares.dart`), sends it with the upload limits before each login, asks Android for the engine's read access when needed, and shows uploads in the Soulseek sheet (only when there are any); Settings → Account → Soulseek sharing has the folder, Rescan and the slots. The engine answers searches and browses from the list (`ShareIndex.cs`), queues uploads (`UploadSlots.cs`, privileged first) and serves only exact names, re-checked at open with links resolved (`SessionShares.cs`). Mac tests: `tools/ShareIndexTest`, `tools/UploadSlotsTest`, `tools/CallsTest`; Flutter: `test/soulseek_shares_test.dart` and the session tests. Next on the phone: TestPeer searches, browses and downloads our share (Done when, above).
- **Step 0 on the phone (Pixel 8, Android 17), 2026-11-30:** through Tailscale with the Mac as exit node, the engine logged in to Soulfind in ~1 s, searched (3 files from the test peer) and downloaded a FLAC byte-identical to the source (MD5 match) into `Music/Soulseek/`, published in MediaStore. Mai-An's gates behaved: no linger (offline the moment the app left the screen), the 30 s reconnect floor, and "engine stopped" when the engine was replaced. Android's per-app accounting shows the engine's Wi-Fi bytes match its VPN bytes (the tunnel's own traffic attributed back), so nothing left outside the VPN. Three bugs only the phone could show, fixed: (1) inbound peer sockets were refused because a connected socket can't be bound (now checked by local address = the VPN's, with Android's `tcp_fwmark_accept=1` keeping replies on the VPN); (2) trimming removed `TaskCompletionSource<T>` members Soulseek.NET reaches through `dynamic`, failing every download (`Trimming.xml`); (3) MediaStore's stream has no position, which Soulseek.NET reads when a download ends (`CountingStream`). Still to check: S3 (the notification can't be hidden) by hand.

- **M4 built (steps 6–7), not yet run on the phone, 2026-11-30 (late):**
  - Engine: `src/SessionChat.cs` (messages, one room, wishlist loop, privileges, user info, browse; ack only on Mai-An's word), pure parts in `src/Chat.cs` (tested by `tools/ChatTest`). Privileged users not on the login list are now asked once per session (`GetUserPrivilegedAsync`), closing that M3 gap.
  - Mai-An: `lib/soulseek/soulseek_store.dart` (messages and wishlist in `<data>/soulseek_chat.json`, written before the ack, never in state exports), `soulseek_chat.dart` (events and calls), `soulseek_chat_ui.dart` (Community section in the Soulseek sheet: Messages, thread, Rooms, room, Wishlist, files view, user sheet). The dock pill says "Soulseek · N new" while online; nothing else interrupts (Q3). Search gained a "Save to Soulseek wishlist" header action and a person button on Soulseek folder results (the user sheet: info, Message, Browse files). Tests: `test/soulseek_chat_test.dart`.
  - Checked against Soulfind with two TestPeers (`chat` mode): messages both ways, offline messages replayed at login, room join/echo/list, privileges, user info.
  - **Found on Soulfind:** (1) its message ids are random 32-bit, so about half arrive negative and Soulseek.NET refuses to acknowledge them; the engine skips those acks and Mai-An's store keeps such a message once by id (it is replayed every login on Soulfind; the official server's ids may never reach 2^31). (2) Servers drop chat messages with a line break, silently; the engine refuses them and Mai-An sends line breaks as spaces. (3) TestPeer hooked messages after logging in and missed replays; fixed (the engine hooks before login).
  - Not built: the About screen with licences (moved to step 8 with the client version).

## Handoff (end of 2026-11-30)

For the next session. Read this, then `SOULSEEK_ENGINE_CONTRACT.md` §6.

### Where things stand

- **Branch `flutter-port`, not pushed.** Commits: `66f3ee7` (phone fixes), `a2c3a0a` (API v2, share index, this plan), `73d0bb6` (M3), `67b992d` (TestPeer browse/probe). Working tree clean.
- **Done:** step 0 on the phone (login, search, byte-identical download), step 2 (API v2), M3 code on both sides with tests.
- **Not done:** M3 and M4 on the phone (next), step 8 (client version, licences, official server), the S3 check (swipe away the "Soulseek is online" notification while online; it must come back).

### The test rig

- **Soulfind** on the Mac: `~/Developer/soulfind/bin/soulfind -d soulfind.db -p 2242`, run from `~/Developer/soulfind-data` (local patch: skips `sqlite3_config` SINGLETHREAD, which fails on macOS). The previous session ran it with a fresh database each time (`rm -f soulfind.db` first); accounts are created on first login.
- **Tailscale:** the Mac is `100.122.228.64` and advertises an exit node (`/Applications/Tailscale.app/Contents/MacOS/Tailscale set --advertise-exit-node`); the phone (`pixel-8`, `100.91.59.77`) uses it. The engine's VPN check passes because the exit node gives a full tunnel. On the user's public Wi-Fi, devices can't reach each other directly, so this is the only path.
- **Engine build:** `soulseek_engine/build.sh 100.122.228.64:2242`. **TestPeer** must log in to the Mac's Tailscale address too (not `127.0.0.1`), or the phone can't reach it: `dotnet tools/TestPeer/bin/Release/net10.0/TestPeer.dll share --server 100.122.228.64:2242 --user peer1 --pass test --listen 50001 --dir ~/Developer/soulseek_test_share` (three FLAC sine tones). The background processes from the last session may be gone; check with `pgrep -fl soulfind` and `pgrep -fl TestPeer`.
- **Phone:** Pixel 8, Android 17, over USB with `adb`. Mai-An's package is `com.mitsakopoulos.maianlab.mai_an_lab.port`; build with `flutter build apk --release` and `adb install -r`. Both apps are signed with `~/.android/debug.keystore`. Mai-An's Soulseek account is `oogabooga420`, which Soulfind registers on first login.
- **Mac-side tests:** `dotnet run --project tools/<CallsTest|ShareIndexTest|UploadSlotsTest|RouteCoverageTest>` in `soulseek_engine/` (exit code = failures); Flutter: `test/soulseek_test.dart`, `test/soulseek_native_engine_test.dart`, `test/soulseek_shares_test.dart`.

### Next: M3 on the phone

1. Start Soulfind and TestPeer (above), build and install both APKs, keep the phone on Tailscale with the Mac as exit node.
2. Put two or three tracks in `/storage/emulated/0/Music/Soulseek Share` (e.g. `adb push` the test tones into an `Artist/Album` folder). Settings → Account → Soulseek sharing → Rescan shows the count.
3. Go online in Mai-An. The first time, Android asks for the engine's music access (its `PermissionActivity`); after Allow, go online again.
4. From the Mac, as another user (`--user probe --pass test --listen 50002`):
   - `search --query <word in a shared name>`: the phone answers.
   - `browse --target oogabooga420`: folders, files, and user info ("Mai-An for Android", slots).
   - `search … --download /tmp/out`: the file arrives intact (compare MD5); the Uploads list appears in Mai-An's Soulseek sheet.
   - `probe --target oogabooga420 --known '<an exact @@maian\… name>'`: exit 0 means every hostile name was refused. (Against the Mac's TestPeer it reports one case-changed name served: that's TestPeer's case-insensitive lookup, not the engine.)
5. Check what only the phone shows: the engine's log (`adb logcat SoulseekEngine:V '*:S'`), whether TestPeer's request reaches the phone's listener (inbound sockets must pass `VpnGate.BindSocket`'s local-address check), and that going offline cuts an upload in progress.

### Next after M3: M4 on the phone

With both new APKs installed and online:
1. From the Mac: `dotnet tools/TestPeer/bin/Release/net10.0/TestPeer.dll chat --server 100.122.228.64:2242 --user probe --pass test --listen 50002 --target oogabooga420 --room maian-test`. The phone gets a message (Soulseek sheet → Community → Messages shows 1 unread, the pill says "1 new"); reply from the phone and TestPeer prints `PM … echo` lines back.
2. Rooms → `maian-test` → say something: TestPeer prints it. Leave, rejoin, go offline: the room is gone.
3. Wishlist: save a word from a test tone's name (Search on Soulseek → bookmark icon). With TestPeer `share` running as `peer1`, a hit arrives after one server interval: 12 minutes on Soulfind (`wish_interval` in `src/defines.d`), so stay online and in the app that long.
4. Search on Soulseek → a folder's person button → Browse files: peer1's tones; download one.
5. Message the phone while it's offline, then go online: it arrives once (whatever its id's sign).

### Known gaps in M3 (small, decide whether to fix)

- The slot limit follows Wi-Fi or mobile data when each upload is queued and at login, not on a network-change event.
- The status notification is refreshed on download changes only, so its "N uploading" count can lag.
- The battery-exemption fallback the plan pinned on the same trampoline activity isn't there; `PermissionActivity` asks only for music access.
- `SendUploadSpeedAsync` reports each finished upload's average speed; there's no smoothing.

### Lessons from the phone (keep in mind for M4)

- Test on the phone early: the three bugs it found (connected inbound sockets, trimming removing members Soulseek.NET reaches through `dynamic`, MediaStore's position-less stream) were invisible on the Mac. Any new Soulseek.NET feature used through `dynamic` or reflection may need `Trimming.xml`.
- Soulseek.NET's error messages arrive as resource keys in the trimmed build (`Arg_NotSupportedException`); the engine's own messages are what users should see.
- Mai-An going offline when the app leaves the screen is correct (no linger); a swipe to the home screen during a test ends the session.

### Working with the user

- The USB cable has been flaky; check `adb devices` before each step. The user doesn't want wireless debugging on public networks: don't suggest it.
- The phone locks; `adb shell svc power stayon usb` keeps it awake during a test, and `svc power stayon false` restores it afterwards (the previous session did both).
- Don't screenshot the notification shade (it shows personal messages); prefer `uiautomator dump` for reading the screen.
- The user prefers that work continues while they're away from the phone (Mac-testable work, UI), and that phone steps wait for them.

## Order of work

| # | Work | Depends on |
|---|---|---|
| 1 | Step 0: Tailscale path, phone spikes S1–S4 | — |
| 2 | API version 2: `call` / `onEvent` on both sides, tests over the scripted wire | 1 |
| 3 | M3 engine: storage permission, index, resolvers, upload queue, distributed network | 2 |
| 4 | M3 Mai-An: share settings, index builder, Uploads list | 2 |
| 5 | TestPeer: search, browse and download from the phone; hostile filenames | 3 |
| 6 | M4 engine: messages, rooms, wishlist, privileges, user info (built) | 3 |
| 7 | M4 Mai-An: Messages, Rooms, Wishlist, user info sheet (built; About moves to 8) | 6 |
| 8 | Identity and licence (with the About screen); official server switch; supervised first login | 7 |
| 9 | Redesign the whole Search interface: controls and look (the user's request, 2026-11-30) | 8 |
