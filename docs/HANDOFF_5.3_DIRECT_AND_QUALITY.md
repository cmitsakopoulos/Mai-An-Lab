# Handoff: direct connections first, and stream quality you choose (5.3)

Written 2026-12-22 for an agent starting with no context. Branch
`ios/5.3`, last commit `b2ab23f`.

**Status (2026-12-22, later):** features 1 and 2 are built and committed,
but **untested on devices**. They wait for the user's device test. What landed, row by row, is in
`docs/LOG_5.3_FIXES.md` (D1.1–D1.4, Q2.1–Q2.9). One gap remains: the
phone converts for the Mac on Android only. iOS needs a Swift `toAac`
bridge.

**This is the only active plan.** Every earlier plan and handoff is in
`docs/archive/`, kept as history. Read them for background only. Where
they disagree with this file, this file wins.

The user says two agreed features never landed. They are right:

1. **The relay finds the device, then a direct connection carries the
   music.** Today the first contact always goes through the relay. A
   direct path forms only if hole punching wins afterwards, and getting
   direct across different networks hasn't had serious work.
2. **Stream at a quality the user picks** on metered networks (mobile
   data, limited Wi-Fi), and have a choice made in the player stick for
   the following songs. Today there is one hidden variant (AAC 256),
   picked only on a "slow" link, and the player's pick lasts one song.

The user's decisions of 2026-12-22 are written into sections 3 and 4.
Build to them; don't reopen them.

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
- **Privacy:** never publish a user's IP addresses (no unfiltered pkarr or
  DNS records, nothing public). Addresses travel only between a
  household's own devices, inside the encrypted link.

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

The user decided (2026-12-22):

- **The relay is for discovery and light sync only.** It finds the other
  device, swaps addresses and carries small messages. Music goes over a
  direct path.
- **Never publish anyone's address.** Keep iroh's `relay_only()` filter.
  Don't publish to n0's DNS or anywhere else. Addresses move only between
  one household's own devices, inside the encrypted link.
- **Making direct connections work across different networks is the main
  job.** Treat it as the core of this plan, not a polish item.

**Why it matters most for a home server.** Direct works when at least one
side can take an unsolicited packet: a forwarded or UPnP-mapped port, an
easy NAT, or IPv6 with a stateful firewall that hole punching opens.
Mobile networks are often carrier-grade NAT, so the phone side is usually
the hard one. A home Mac or Linux server with a fixed, mapped port is what
lets the phone get direct from almost anywhere. That is the user's goal:
"a private server at home, leave the country, direct regardless". When
both sides sit behind symmetric NATs, nothing free gets direct. Say so
plainly in the status.

1. **Dial known addresses first.** The phone dials the computer with the
   addresses it already knows (`EndpointAddr::with_ip_addr`, or iroh
   1.5's equivalent):
   - the computer's last public address and port (from its `my_addrs` /
     net report, e.g. `46.193.1.23:48945`), IPv4 and IPv6;
   - its LAN addresses.

   The first packet then goes direct, and the relay is only a fallback.
   To do this:
   - the computer sends its current addresses over the link whenever they
     change (ping or hello field);
   - the phone stores them per computer (next to `companion_known` /
     `p2p_mac`), never anywhere public;
   - `Tunnel::start` / `hold` add them to the `EndpointAddr`.

   Changes: Rust FFI signature, Dart callers on the phone
   (`mai_an_flutter/lib/network/…`, look for where the tunnel starts) and
   the server pick (`_pickRemote` in `sync_manager.dart`, plan 5.3 R6).
   Same in reverse: the computer stores the phone's addresses, for when
   the Mac plays phone songs.
2. **Make port mapping real and visible on the home side.**
   - Mac and Linux server:
     - confirm the `portmapper` feature maps the fixed port 48945 through
       UPnP, PCP or NAT-PMP;
     - report the result in the tunnel status (mapped yes or no, external
       port, protocol);
     - show it on the Network page.
   - Give the Linux server the fixed port too (R3 is Mac-only today).
   - Show the router hint (forward UDP 48945) only when mapping failed
     *and* a dial from outside didn't reach the computer.
3. **IPv6.** Many mobile carriers and home ISPs hand out IPv6. It has no
   NAT, only a firewall, which hole punching usually opens. Make sure:
   - v6 addresses are in the shared set;
   - the net report's UDP v6 result is shown;
   - the test matrix includes v6-only mobile networks.

   This is likely the biggest free win on mobile data.
4. **Recover quickly when a network changes.**
   - On every Android network callback (Wi-Fi ↔ data, VPN up/down, roam),
     call `Tunnel.network_change()` and re-dial with the known addresses.
   - Measure **time to direct** after connect and after each change, and
     journal it.
   - Today's 3 s on mobile data is the bar: aim for under a second when
     the home side has a mapped port.
   - If a session stays relayed, keep retrying direct in the background:
     check iroh's hole-punch retry interval and shorten it if needed.
     Don't wait for the next reconnect.
5. **Streaming when only the relay is left.** Confirmed: songs still
   play, at the fixed **Optimised** quality (AAC 256), whatever the
   network or the dropdown, because the relay carries ~1 Mbit/s. An OS
   notification says so. The status says "Through the relay: no direct path
   (reason)". When direct forms, the next song goes back to the normal
   quality. Background copies never use the relay.
6. **Say it plainly.** The phone's Sync status and the Network graph
   already show Direct/Relayed and why (5.3 R2). Add one line for the dial
   result. For example: "Reached Studio Mac directly at its home address"
   vs "Through the relay: Studio Mac's router didn't let us in (both sides
   behind strict NAT)". Include NAT type and v4/v6 for both ends.

### Acceptance

- Unit tests in `maian_p2p` with `RelayMode::Disabled`: two endpoints
  where the dialler knows only the key plus an IP address still connect.
  This proves the dial doesn't need the relay. See `friends.rs` tests
  around line 676 for the pattern.
- A test that the published address info stays relay-only (no IPs
  published).
- Dart tests:
  - the computer's addresses go into the phone's store from a ping, and
    the dial includes them;
  - a network change triggers a re-dial.
- Device tests with the user, across different networks (the matrix in
  `docs/archive/PLAN_5.3_REMOTE.md`, plus v6-only mobile and a hotel or
  café Wi-Fi). The journal records time to direct for each. Phone on
  mobile data with the Mac at home (port mapped) → direct with **no relay
  phase**, or one under a second.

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

### What the user decided (2026-12-22)

Keep it simple. One switch, one dropdown, and the player's choice
**sticks**.

**Settings → Streaming:**

| Control | What it does | Default |
|---|---|---|
| Switch: **Stream originals on metered networks** | On: metered networks get originals too. Off: they get the quality below. | Off |
| Dropdown: **Quality on metered networks** (shown while the switch is off) | The highest encoding streamed on a metered network: CD (FLAC 16/44.1) · AAC 320 · AAC 256 · AAC 192 | AAC 320 |

- **Metered** means mobile data **or** a Wi-Fi the system marks as metered
  or limited (a hotspot, a capped plan).
  - Android: `ConnectivityManager.isActiveNetworkMetered`, already wired
    as `activeNetworkMetered` (`AppChannels.kt`, `sync.meteredProbe` in
    `main.dart`). Use that, not "is it mobile data".
  - Mac: not detected today. Add macOS's "expensive" / "constrained" path
    flags (`NWPath.isExpensive`, `isConstrained`: hotspot, Low Data Mode)
    through the Companion's Swift shell.
  - A stream counts as metered when **either end** is metered. The phone
    already sends its network state; make the Mac use it (today the Mac
    only knows "relayed", `phoneThin`).
- **Unmetered networks always stream the original.** No setting for that.
- **Never upscale:** a copy already at or below the chosen quality streams
  as it is.
- **Relay only** (no direct path): play at **Optimised** (AAC 256, fixed),
  even on an unmetered network, with an OS notification (see feature 1,
  point 5).
- This **replaces** *On slow connections* (`StreamSlow`, `stream_slow`)
  and the "slow" notion in `planStream`. **No Automatic tier, no
  measured-rate picking.** Migration: `stream_slow=original` → switch on;
  `small` → switch off, AAC 320.

**Sticky choice from the player:**

- The player's quality menu lists Original plus the dropdown tiers.
- Picking anything other than what the setting would give **becomes the
  quality for the songs that follow** (the rest of the queue, skips, the
  next album), not just this song.
- It lasts until the user picks again in the player or changes the
  setting, and it clears when the network switches between metered and
  unmetered, with an OS notification (confirmed).
- Show it plainly: the player's quality chip reads "AAC 320 · your
  choice", with a one-tap "Back to the setting".
- Store it as a pref (e.g. `stream_quality_override`) so it survives the
  player rebuilding and app restarts within that network.
- Today's per-song `pin` in `planStream` stays for picking a specific
  *copy*. The sticky override is about *quality*.

### How to build it

- **The wire carries any tier:** `as` takes a format wire value
  (`aac320`, `aac256`, `aac192`, `cd`), not just `aac256`. `fill.dart`'s
  `convertedCopy` already parses format profiles; follow it. An unknown
  `as` answers 400.
- **`planStream`** takes `quality` (Original or a `FormatProfile`) instead
  of the `slow` / `original` flags:
  - it converts only when the copy is above that quality
    (`worthConverting` becomes "above the chosen quality");
  - it prefers an existing copy at or below the quality (no conversion)
    over converting;
  - `StreamPlan.label` comes from the profile (no hard-coded
    "AAC 256").
- **Cache key per variant** (`<key>.<variant>`), as today.
- **Phone converts for the Mac:** add `as` to `file.range`.
  - The phone converts with `transcoder.dart` into a small cache, then
    serves ranges of the result.
  - The first part may wait for the whole conversion (the phone side of
    R7's 120 s first-part wait).
  - Mind the battery floor (`kTranscodeDefaultLowBatteryFloor`) and
    refuse with `StreamRefused` when converting isn't possible. The Mac
    then falls back to the original only on an unmetered direct path;
    otherwise it says why it can't play.
- **Mac → Mac pulls** (the server fetching for the phone, R6 `for=<uid>`)
  pass `as` through. This is partly there; check it.
- **Mac parity:** the same switch and dropdown on the Mac
  (`page_household.dart` streaming section, replacing `stream_slow`),
  used by `MacPlayback`, with the same sticky choice in the Mac player.
  Add the phone's switch and dropdown to the phone's settings manifest
  (`settings_rpc.dart`), so the Mac can set them for the phone.
- The ⓘ sheet explains "metered" in one sentence. No "Remote" in the
  text.

### Acceptance

- Core `song_stream` tests:
  - unmetered → original;
  - metered + switch off → the dropdown tier;
  - never upscales;
  - an existing smaller copy is preferred over converting;
  - relay-only → Optimised (AAC 256), whatever the dropdown;
  - the sticky override wins over the setting.
- Mac `lite_copies_test` and `server_test`: `as=aac320` / `aac192` / `cd`
  convert and cache per variant; an unknown `as` answers 400.
- Phone `streaming_test`:
  - the setting reaches `fileRange(as:)`;
  - a player pick carries over to the next song;
  - a metered ↔ unmetered change clears it and notifies;
  - a 409 falls back correctly.
- Phone `file_range_test`: `as` converts once, serves ranges, and refuses
  on low battery.
- Migration test from `stream_slow`.
- Device tests with the user:
  - mobile data → AAC 320 by default;
  - pick AAC 320 in the player → the next three songs stay AAC 320;
  - home Wi-Fi → original;
  - metered hotspot Wi-Fi → treated as metered;
  - the Mac playing a phone FLAC while the phone is on data → AAC.

---

## 5. Also unfinished, and depending on these

From `docs/archive/PLAN_5.3_REMOTE.md` (read it for detail):

- **R4 rate measurement:** no longer drives quality (no Automatic tier). Keep the
  measured rate in the stream log and the quality menu only, if cheap.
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

1. Feature 1, point 1 (dial known addresses, both directions), with Rust
   tests. Smallest change, biggest effect away from home.
2. Feature 1, points 2–4 (port mapping visible, Linux fixed port, IPv6,
   fast recovery and time to direct).
3. Feature 2:
   1. `as` takes any tier (core plus Mac), and `planStream` takes a
      quality;
   2. the switch and the dropdown, with migration (phone, Mac,
      manifest);
   3. the sticky player choice;
   4. metered detection on the Mac.
4. `file.range` with `as` (the phone converts for the Mac).
5. Feature 1, points 5–6 (relay-only fallback, plain status).
6. Log every stage in `docs/LOG_5.3_FIXES.md` and `CHANGELOG.md`.
   Device-test with the user using the matrix in
   `docs/archive/PLAN_5.3_REMOTE.md`, plus the network cases in section 3.

Confirmed by the user (2026-12-22, second round):

- **Dropdown default: AAC 320.** Migration `stream_slow=small` → switch
  off, AAC 320.
- **The sticky choice clears on a metered ↔ unmetered change**, and an OS
  notification says so ("Back to your streaming setting: you're on Wi-Fi
  now, songs stream as originals").
- **Relay only:** songs play at a fixed **Optimised** quality (AAC 256),
  whatever the dropdown or the switch says, and an OS notification says
  why ("Through the relay: playing Optimised (AAC 256) until a direct path
  forms"). The user's words: "let's ensure that doesn't happen", so
  feature 1 is what keeps this rare.
