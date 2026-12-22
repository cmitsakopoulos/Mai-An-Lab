# Handoff: direct connections first, and stream quality you choose (5.3)

Written 2026-12-22 for an agent starting with no context. Branch
`ios/5.3`, last commit `b2ab23f`. Nothing in this handoff is built yet.

**This is the only active plan.** Every earlier plan and handoff is in
`docs/archive/`, kept as history. Read them for background only. Where
they disagree with this file, this file wins.

The user says two agreed features never landed. They are right:

1. **The relay finds the device, then a direct connection carries the
   music.** Today the first contact always goes through the relay. A
   direct path forms only if hole punching wins afterwards.
2. **Stream at a quality the user picks** (for example AAC 256 or AAC 320)
   because the connection is bad or to save data. Today there is one
   hidden variant (AAC 256), picked only on a "slow" link, and one switch
   that turns it off.

Other features depend on these two; they are listed at the end.

---

## 1. Rules for working here

- **Free only.** No paid relay, VPS, Tailscale or Cloudflare. n0's public
  iroh relays are the only relay (a self-hosted relay URL setting exists
  for people who want one; don't build on it).
- **Stay on branch `ios/5.3`.** Android and Mac are the targets. Don't
  delete iOS code. Phone UI and sync are shared Dart, so iOS follows.
- **Mac parity:** the Mac Companion may do anything the phone UI can,
  with the same confirmations.
- **Never** curl the Companion on port 8945 from localhost: it makes a
  ghost phone. Use 8946 (the control page) for local checks.
- **No builds without the user present.** No APK and no Companion builds
  when working alone; verify with tests, analyzers and `cargo check`.
  With the user present, after a commit: push, then run
  `mai_an_mac/tool/make_app.sh --install` (reinstalls the Companion). If
  the Rust changed, run `maian_p2p/build.sh` first. The user builds the
  APK from the Companion's builder; don't run `ship_phone.sh` unless
  asked.
- **Commits:** git handle `cmitsakopoulos`. End each message with
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Commit only
  when the user asks, then push.
- **No version bumps** unless the user asks.
- **Log every change in two places:**
  - `docs/LOG_5.3_FIXES.md`: a new section on top, one table row per
    change, with an iOS column (Raul mirrors it).
  - `CHANGELOG.md` under [Unreleased]: user-facing wording.
- **Wording:** don't use "Remote" in settings text, because it names the
  away link. Settings explanations go in ⓘ sheets.
- The user's email address is private. Keep it out of every external
  request.

### Checks and their known failures

| Where | Command | Known failures (ignore) |
|---|---|---|
| `mai_an_flutter` | `flutter analyze lib test` | 2 `onReorder` deprecation infos |
| `mai_an_flutter` | `flutter test` (~1760 tests, ~2 min) | 6 in `companion_transport_test.dart` |
| `mai_an_mac` | `dart analyze`, `dart test` | 1: `background_upload_interop_test.dart` |
| `mai_an_core` | `dart test` | none |
| `maian_p2p` | `cargo check`, `cargo test` | none known |

Don't run `dart format` over whole folders: it reformats unrelated files.
Format only the files you touched.

---

## 2. How the system fits together (only what you need)

- **Apps:** Android phone app (`mai_an_flutter`), Mac Companion
  (`mai_an_mac`: Dart server plus a web UI in `src/ui/*.dart` that emits
  JS), and a headless Linux server (same code as the Companion, role
  `server`; never run on real hardware yet). Shared logic is in
  `mai_an_core`.
- **One catalogue everywhere.** Files are spread across devices. Each
  device picks **Mirror**, **Mirror at lower res** or **Independent**
  (`docs/archive/PLAN_5.3_HYBRID.md`). A song this device lacks is grey and
  streams.
- **The link:** `maian_p2p` (Rust, iroh 1.5) gives a local TCP port that
  tunnels to the Mac over QUIC. On the LAN or the USB cable the phone uses
  plain HTTP instead (faster: ~97 vs ~35 MB/s). Away from home it is the
  iroh tunnel: direct when hole punching works, else relayed.
- **Streaming, phone ← computer:** `GET /api/v1/file` with ranges
  (`CompanionClient.fileRange`, `mai_an_flutter/lib/sync/companion_client.dart`).
  `as=aac256` asks the computer to convert first.
- **Streaming, computer ← phone:** RPC `file.range` over the live link
  (`mai_an_flutter/lib/sync/file_range_rpc.dart`; Mac side `phoneRange` in
  `mai_an_mac/src/playback.dart`). No conversion in this direction.
- **Choosing what streams:** `planStream` in
  `mai_an_core/lib/src/song_stream.dart` picks the copy and the source,
  and whether it is the `aac256` variant.

### Decisions the user already made (don't reopen)

- **Stream songs** (Off / On Wi-Fi only / Always) alone decides whether
  songs play over mobile data, in both directions. A relay alone never
  asks a question.
- **Background copies** (Mirror fills, marked songs) run only on Wi-Fi or
  the cable, never on mobile data.
- **No presets.** The three sync choices replaced Local / Hybrid /
  Streamed.
- **Out of scope:** paid relays, a VPS, Tailscale, and a separate plain
  streaming port.

---

## 3. Feature 1: direct connection first

### What happens today (verified in code, 2026-12-22)

- `maian_p2p/src/tunnel.rs` `Tunnel::start`:
  - builds the endpoint with `presets::N0` (or `Minimal` plus a custom
    relay);
  - on the Mac, binds the fixed UDP port 48945 (setting `p2p_port`, 5.3
    R3); the phone binds a random port.
- The phone dials with `EndpointAddr::new(peer)`: **the key only** (plus
  the relay URL when a custom relay is set). No IP addresses.
- `presets::N0` publishes our address to n0's DNS with the
  `PkarrPublisher` default filter, `AddrFilter::relay_only()`. See iroh
  1.5.0 `src/address_lookup/pkarr.rs` lines 23, 171 and 215. **So the
  only thing the phone can learn about the Mac is its home relay.** Every
  connection starts relayed. iroh then hole-punches in the background, and
  the path moves to direct only if that wins.
- Router port opening (`portmapper` feature) runs on desktop builds only
  (`maian_p2p/Cargo.toml`). The Mac's tunnel status already has:
  - `my_addrs`: its own addresses, including the public one from the net
    report;
  - `net`: UDP v4/v6, symmetric NAT, public address, captive portal,
    relay latencies;
  - `peer_addrs`.
- The phone remembers, per network, whether it ever got a direct path
  (`p2p_paths_seen`). The Mac remembers when the phone came straight in
  from outside (`p2p_outside_seen`).
- Path events (`paths.rs`, plan 5.1 N1) are journalled. Streams follow
  the link across path changes (5.3 C2).

### What the live tests showed (2026-12-21)

- Phone on mobile data, Mac on public Wi-Fi: **a direct path formed about
  3 s after the switch**, to the Mac's public address on 48945 (~42 ms).
  So hole punching and the fixed port work.
- Both devices on the same public Wi-Fi: always relayed. Client isolation
  plus no hairpinning; nothing free beats that except the cable or the
  Mac joining the phone's hotspot.
- The relay carries about **1 Mbit/s** (~120 KB/s). A 24/96 FLAC needs
  ~3 Mbit/s and CD FLAC ~1 Mbit/s, so originals pause over the relay.
  AAC 256 (~0.26 Mbit/s) plays.

### What's missing

1. **Dial known addresses first.** The phone should dial the Mac with the
   addresses it already knows (`EndpointAddr::with_ip_addr`, or iroh 1.5's
   equivalent):
   - the Mac's last public address and port (from its `my_addrs` / net
     report, e.g. `46.193.1.23:48945`);
   - its LAN addresses.

   When the Mac's port is forwarded or opened by UPnP/PCP, the first
   packet then goes direct and the relay is only a fallback. To do this:
   - the Mac sends its current addresses over the link whenever they
     change (ping or hello field);
   - the phone stores them per computer (next to `companion_known` /
     `p2p_mac`);
   - `Tunnel::start` / `hold` add them to the `EndpointAddr`.

   Changes: Rust FFI signature, Dart callers on the phone
   (`mai_an_flutter/lib/network/…`, look for where the tunnel starts) and
   the server pick (`_pickRemote` in `sync_manager.dart`, plan 5.3 R6).
2. **Optional, ask the user first:** publish direct addresses to n0's
   DNS (`PkarrPublisher` with `AddrFilter::unfiltered()`), so a phone
   that never saw the Mac's public address can still dial it directly.
   Cost: the Mac's public IP is published under its key on n0's DNS.
   Point 1 gives most of the gain without this.
3. **Wait for direct before a heavy stream starts.** For the first
   seconds after connecting, a large original can wait up to ~3 s for
   hole punching to finish (`paths.rs` already sees `path.selected`),
   rather than locking in at relay speed. Make the quality choice (feature
   2) re-evaluate when the path changes mid-song: relay → direct should
   move the *next* song back to the original, and ideally the current one
   at the next part boundary.
4. **Say it plainly.** The phone's Sync status and the Network graph
   already show Direct/Relayed and why (5.3 R2). Add one line for the
   dial result: "Reached Studio Mac directly at its home address" vs
   "Through the relay: its home address didn't answer". Show the router
   hint (forward UDP 48945) only when the address was dialled and didn't
   answer.
5. **Linux server:** R3's fixed port is Mac-only (open question in
   `docs/archive/PLAN_5.3_REMOTE.md`). The server is the stable hub away from
   home, so it needs the same fixed port and address sharing.

### Acceptance

- Unit tests in `maian_p2p` with `RelayMode::Disabled`: two endpoints
  where the dialler knows only the key plus an IP address still connect
  (proves the dial doesn't need the relay). See `friends.rs` tests around
  line 676 for the pattern.
- Dart tests: the Mac's addresses go into the phone's store from a ping,
  and the dial includes them.
- Device test (with the user): phone on mobile data, Mac at home with the
  port forwarded or UPnP on → the journal shows a direct path with **no
  relay phase**, or one under a second.

---

## 4. Feature 2: stream quality the user picks

### What happens today (verified in code)

- Phone setting **On slow connections** (`StreamSlow` in
  `mai_an_flutter/lib/stream/streamer.dart`, pref `stream_slow`):
  `small` (default: AAC 256, else the smallest file) or `original`. It
  appears in Settings → Streaming (`sync_hub.dart` ~line 856). The Mac
  has the same pair (`stream_slow`, `page_household.dart` ~line 116,
  `server.dart` ~line 1126).
- "Slow" means:
  - phone: `linkCost.costly`, i.e. relayed **or** mobile data
    (`streamDevices`, `sync_manager.dart` ~line 1160);
  - Mac: phone relayed only (`phoneThin`, `server.dart` ~line 952). The
    Mac can't tell whether the phone is on mobile data.
- `planStream` (`song_stream.dart` ~line 480):
  - Wi-Fi rule: best copy. Mobile data rule: smallest copy.
  - Over a slow path, in order: a copy on a fast device, else the holder
    converts to **`aac256` (hard-coded)**, else the smallest copy.
  - It converts only when the copy is lossless or above 320 kbps
    (`worthConverting`).
- Conversion happens on the computer:
  - `/api/v1/file?as=aac256` runs ffmpeg into `cache/lite/`
    (`mai_an_mac/src/lite_copies.dart`, 1 GB, LRU);
  - the answer is 409 without ffmpeg; the phone then remembers that
    device as `_noConvert`.
- The quality menu on the phone lists copies. While converted it says
  "Playing as AAC 256 on this link · tap for the original" (pins the
  original).
- **The phone can convert.** `mai_an_flutter/lib/convert/transcoder.dart`
  (Android MediaCodec, iOS AudioToolbox, AAC 192/256/320) is used for
  Convert copies and Mirror at lower res. The 5.3 R7 note "the phone
  can't convert" is out of date. But `file.range` has no `as` parameter,
  so the Mac playing a phone song always gets the original.
- Formats already defined: `FormatProfile` in
  `mai_an_core/lib/src/formats.dart` (`high` = AAC 320, `aac256`,
  `aac192`, CD FLAC), with ffmpeg arguments. Mac `src/ffmpeg.dart` maps
  `aac320`/`aac256`/`aac192`.
- Not built: measuring the real link rate (R4); reusing one HTTP client
  per stream (R7 note).

### What the user asked for

Pick the streaming quality yourself: for a bad connection, or to save
data, on purpose, not only when the app decides the link is "slow". The
user's example: "AAC 256 or 356 kbps". There is no 356 kbps tier; read it
as **AAC 320**, and confirm with the user.

### Proposed design (confirm with the user before building)

Replace *On slow connections* with **Streaming quality**, two pickers:

| Picker | Options | Default |
|---|---|---|
| On Wi-Fi and the cable | Original · CD (FLAC 16/44.1) · AAC 320 · AAC 256 · AAC 192 | Original |
| On mobile data and slow links (relay) | same list, plus **Automatic** (fits the measured rate) | Automatic |

- **Same quality everywhere:** one setting for every device.
  - The phone asks for it when streaming from a computer.
  - The Mac's player asks for it when streaming from the phone or another
    computer.
- **Never upscale.** A copy already at or below the chosen quality
  streams as it is (`worthConverting` becomes "above the chosen
  quality").
- **The wire carries any format:** `as` takes a format wire value
  (`aac320`, `aac256`, `aac192`, `cd`), not just `aac256`. `fill.dart`'s
  `convertedCopy` already parses format profiles; follow it.
- **Cache key per variant** (`<key>.<variant>`), as today.
- **Automatic** uses the measured rate:
  - measure from `onFetched` (bytes and ms per part, already reported);
  - pick the highest tier that fits with headroom (roughly ≤ 70% of the
    rate);
  - re-check at each song boundary.
- **Quality menu (player):** list the stream tiers next to the copies
  ("AAC 320 · converted on Studio Mac"). Picking one pins it for this
  play only, like pinning a copy today (`pin` in `planStream`). Show the
  route and the measured rate.
- **Phone converts for the Mac:** add `as` to `file.range`. The phone
  converts with `transcoder.dart` into a small cache, then serves ranges
  of the result. The first part may wait for the whole conversion (the
  phone side of R7's 120 s first-part wait). Mind the battery floor
  (`kTranscodeDefaultLowBatteryFloor`) and refuse with `StreamRefused`
  when converting isn't possible.
- **Mac → Mac pulls** (the server fetching for the phone, R6
  `for=<uid>`) pass `as` through; this is partly there ("converted copies
  passed through with `as`"). Check it.
- **Data saver:** "On mobile data: AAC 192" is the simplest data saver.
  Don't add a separate switch.
- **Mac parity:** the same two pickers on the Mac (`page_household.dart`
  streaming section), stored in its settings, used by `MacPlayback`. The
  phone's pickers must also be in the phone's settings manifest
  (`settings_rpc.dart`), so the Mac can set them for the phone.
- **Migration:** `stream_slow=original` becomes slow-link quality =
  Original. `small` becomes Automatic.

### Acceptance

- Core `copies_test` / `song_stream` tests: each tier, never upscaled,
  pinned tier wins, Automatic follows a given rate.
- Mac `lite_copies_test` and `server_test`: `as=aac320` / `aac192` / `cd`
  convert and cache per variant; an unknown `as` answers 400.
- Phone `streaming_test`: picker values reach `fileRange(as:)`; a 409
  falls back to the original.
- Phone `file_range_test`: `as` converts once, serves ranges, and refuses
  on low battery.
- Device test (with the user):
  - relay → Automatic picks AAC 256 or lower and never pauses;
  - Wi-Fi = Original;
  - the Mac playing a phone FLAC over the relay gets AAC.

---

## 5. Also unfinished, and depending on these

From `docs/archive/PLAN_5.3_REMOTE.md` (read it for detail):

- **R4 rate measurement:** the base for Automatic (feature 2).
- **R7:** reuse one HTTP client per stream (`CompanionClient` has no
  close hook); Mac→Mac conversion.
- **R5:** the Mac's view of the phone's queue. It receives only
  `upcoming()` (rows from the playing one on, no wrap for repeat all), so
  it shows 2 rows where the phone has 47. Ask the user what "doesn't
  update" means before changing it.
- **R3 on the Linux server** (open question).
- **The test matrix** at the end of `docs/archive/PLAN_5.3_REMOTE.md` has never been
  run end to end.
- **Known risk from C1–C6, untested:** ExoPlayer's 8 s read timeout
  against C2's 20 s wait for the link to come back mid-stream.
- Since H0, the phone refuses `file.range` with `{refused, message}`;
  `bg: true` (fill) requests are refused on mobile data whatever Stream
  songs says. Keep both rules when adding `as`.

## 6. Where to read more

- `docs/archive/PLAN_5.3_REMOTE.md`: findings, R1–R10, test matrix.
- `docs/archive/PLAN_5.3_HYBRID.md`: sync choices, one fill loop, Keep (H0–H5,
  all built).
- `docs/archive/PLAN_5.3_CONNECT.md`: link settings and fluidity (C1–C6).
- `docs/LOG_5.3_FIXES.md`: what changed, newest on top.
- `docs/archive/HANDOFF_REMOTE_STREAMING.md`: the original away-from-home
  problem, kept as history.

## 7. Suggested order

1. Ask the user the three open questions:
   - AAC 320 for "356"?
   - the two-picker design?
   - publish direct addresses to n0's DNS, yes or no?
2. Feature 1, point 1 (dial known addresses), with Rust tests. Smallest
   change, biggest effect away from home.
3. Feature 2: `as` takes any tier (core plus Mac), then the pickers
   (phone, Mac, manifest), then the quality menu.
4. R4 rate measurement → Automatic.
5. `file.range` with `as` (phone converts for the Mac).
6. Feature 1, points 3–5.
7. Log every stage in `LOG_5.3_FIXES.md` and `CHANGELOG.md`. Device-test
   with the user using the matrix in `docs/archive/PLAN_5.3_REMOTE.md`.
