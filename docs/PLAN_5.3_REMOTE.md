# Away from home: streaming and sync over the remote link (5.3.0)

Status (2026-12-22): R1–R4 and R6–R10 built and committed (b683bda);
R5 waits on the user. R10's Local/Hybrid/Streamed presets were then
replaced by per-device sync modes: `docs/PLAN_5.3_HYBRID.md` (H0–H5,
all built). Part of 5.3.0 (latent bugs found while asking why remote
streaming never worked).

Goal: out of the house, the phone streams from and syncs with the Mac (or a
home server) reliably and for free. Free means n0's public relays as the
only relay, and doing everything we can to avoid needing them.

Out of scope (decided 2026-12-21): paid relays, a VPS or Oracle relay,
Tailscale, a separate plain streaming port. iroh already makes the direct
path when the network allows it. This plan fixes what stops that and is
honest when it can't.

## What we found (2026-12-21)

- **The link comes up, but every session was relayed.** The Companion
  journal (`/api/link/journal`) shows 24 remote connections and no direct
  path. None ever upgraded from relay to direct.
- **Wrong home relay.** In this session both ends homed on n0's US-East
  relay (`use1-1`, ~200 ms through it). From the Mac's network, Frankfurt
  (`euc1-1`) answers `/ping` in 68 ms and US-East in 288 ms. The Mac's log
  shows Frankfurt lookups failing around wake ("Failed host lookup"), so
  the relay was probably chosen before the network was up and never
  re-chosen. Every relayed byte then goes Europe → US → Europe.
- **The Mac's network isn't the problem.** STUN from the Mac: UDP works, and
  the mapped port equals the local port from three servers. That's the
  easy kind of NAT for hole punching.
- **Both devices on one public Wi-Fi.** Client isolation stops them talking
  to each other, and the shared public address isn't looped back
  (hairpinning). Relay only is expected here. Only the cable does better.
- **Almost nothing moved.** The session at 18:17 carried 55 KB up and 72 KB
  down (heartbeats only), so no stream and no sync round happened. The
  phone said it didn't stream even with Streaming set to Always.
- **Unexplained:** `remote.error` = "handshake: … authentication". Some key
  was refused. Find whose (old phone key, the iPhone SE, a friend's device).
- **Not the cause (checked in code):** streaming and the library sync have
  no remote-only gate. `streamDevices()` uses the current client, which is
  the tunnel, and `_shareWithMac` runs on any path. While playing, the
  tunnel stays up in the background (`_keepUp` includes `_playing`).
  Streaming's default is "On Wi-Fi only", which refuses on mobile data
  with a message. The user had it on Always.

## Live test (2026-12-21, 19:25–19:28, both on the public Wi-Fi)

- **The relay is the speed limit, not the Wi-Fi.** The Mac's own line
  measured 12.7 MB/s down and 6.6 MB/s up. Through the relay the phone
  pulled "All Hope Is Gone" (FLAC 24/96, 106 MB, 4:44) at one 512 KB part
  every ~4.3 s: **~120 KB/s, about 1 Mbit/s**. The song needs ~375 KB/s.
  Playback outruns the fetch about 3 to 1, hence "starts, then pauses".
  Over 75 s, 8.9 MB moved Mac → phone and 0.2 MB back.
- **The parts are fetched one after another.** `SongStream` asks for one
  512 KB part (plus one speculative part) at a time, and `fileRange` opens
  a new `HttpClient` per part. On a 200 ms relay that adds a round trip or
  two per part, but the ~1 Mbit/s ceiling (n0's public relays are
  rate-limited) dominates. More parallel parts won't beat it, but smaller
  copies will (R4).
- **Quality wasn't stepped down.** On Wi-Fi `planStream` uses
  `CopyRule.here` (the original 24/96 FLAC) even though the path is a
  relay. R4 must key on *relayed*, not only on *metered*.
- **Phone → Mac streaming wasn't exercised.** The only stream was the
  phone pulling from the Mac. The Mac's player pulling from the phone
  (`file.range` RPC, blob upload, "Stream from the phone?" ask on a costly
  link) goes through the same relay with more round trips per part, so it
  will be slower still. Test it separately.
- **Still never direct.** The link journal (500 events) shows `path` label
  changes only, never `p2p.path.open` or `path.selected`. Expected on this
  Wi-Fi (isolation, no hairpinning). Away from home it's unproven why.
  The phone's own `my_addrs` are needed (logcat, or show them in R2).
- **Queue as the Mac sees it:** `current: 45, total: 2`. The phone sends
  only the rows from the playing one onwards (`upcoming()`), so with 47
  rows, repeat all and row 45 playing, the Mac shows 2 rows while the
  phone's queue sheet shows 47. The playing row is a Mac song
  (`song:<uid>`), the next a phone path. Confirm with the user which part
  "doesn't update" before changing it (R5).

## Stages

### R0. Reproduce with both logs open

Find out why stream and sync fail on a connected relayed link before
changing anything.

- Phone in front, relayed link up. Play a song that is only on the Mac,
  then change a playlist. Watch the Mac journal, `companion.log`, and the
  phone's logcat (tag `maian-p2p` plus Flutter).
- Note the error the phone shows, whether `/api/v1/file` is reached on the
  Mac, and whether a sync round starts (`info['sync']` present?).
- Check range fetches over a 200 ms relayed link: 512 KB chunks, a 20 s
  timeout per range, the connect timeout (`_transferConnect`).
- Find the source of the "authentication" handshake error.
- Write the findings into this plan. They may add stages.

### R1. Choose the relay again after wake and network change

- Live test: the wake theory is wrong, see above. Keep the health-check
  fix and the region display. Look at why iroh's probe prefers US-East
  from here (maybe Frankfurt's QUIC/UDP probe fails on this Wi-Fi while
  HTTPS works) before forcing a relay.
- After macOS wake, a network change (`p2p.net.change`), or a failed relay
  check, have iroh re-run its relay choice, or restart the endpoint when
  the home relay is clearly worse (lookup failed at start, or a much
  nearer relay answers). Same on the phone after a network change.
- Investigate first: iroh 1.5 already re-checks relays on network change.
  Find out why it stayed on `use1-1`. If the endpoint was bound while DNS
  failed, bind after the network is up instead.
- Fix the Mac's relay health check. It pings a fixed URL (`euc1-1`) rather
  than the relay in use (`home_relay`), so its warnings and the real state
  disagree.
- Show the home relay's region on the Network page ("Relay: Frankfurt,
  45 ms").

**Found and built 2026-12-21 (uncommitted).**
- Why US East: iroh's net report races a QUIC address probe (QAD, UDP
  7842) to every relay and keeps only those latencies. From this network
  the probes to euc1 (Frankfurt) and aps1 time out; use1 and usw1 answer.
  The HTTPS probes reach all four (euc1 ~78 ms, the best) but iroh drops
  them once any QAD answers. So the Mac homes on use1 (~85 ms). The cost
  is small: the relay's ~1 Mbit/s cap, not the region, made playback
  pause. No forced relay: a user who wants one can still set it.
- Built: the health check follows `home_relay` and retries once (3 s)
  before warning; a failed DNS lookup says so plainly; the Network page
  names the relay's region.

### R2. Say which path, and why (item 1)

- Phone and Mac show **Direct** or **Relayed**, already in `pathLabel`, plus
  the reason when relayed, from what the endpoint knows:
  - Mac: whether automatic port opening worked (UPnP/PCP/NAT-PMP), IPv6
    present, UDP blocked.
  - Phone: on mobile data (likely carrier NAT), same network as the Mac but
    still relayed (likely client isolation: "This Wi-Fi keeps devices
    apart. Use the cable for speed.").
- Keep a short history per network (Wi-Fi name or "mobile data") of whether
  direct worked, so "never direct from anywhere" is visible at a glance.
- Network page (graph) and the Sync screen. No new notifications.

**Built 2026-12-21 (uncommitted).** iroh's network report (feature
`unstable-net-report`) goes into the tunnel status as `net` (UDP v4/v6,
symmetric NAT, public address, captive portal, relay latencies), plus the
peer's known addresses (`peer_addrs`). `p2pWhyRelayed` names, in order:
captive portal, UDP blocked, client isolation (the peer sits at our own
public IPv4), symmetric NAT. Shown on the Mac's Remote settings ("This
network") and in the phone's Sync status; on mobile data with nothing
else known, "mobile data networks usually keep devices from reaching each
other directly".
- Per-network history (built 2026-12-21): the phone remembers, per
  network (public IPv4 without port, plus Wi-Fi / mobile data), whether
  it ever got a direct path (`p2p_paths_seen`, last 10 networks). The
  relay reason adds "direct from this network before", "never direct
  from this network (N links)", or, after several networks and never
  direct, "the computer may need its remote port forwarded".

### R3. Fixed port and a port-forward hint (item 2)

- Mac and Linux server: a setting "Remote port" (default: a fixed number we
  pick, any free UDP port above 10000), bound with iroh's bind-address
  option instead of a random port. Automatic port opening keeps running on
  top of it.
- When R2's data shows automatic opening failed and the phone never gets a
  direct path from outside: a one-line hint, "Forward UDP port N on your
  router to this computer (10.x.x.x)", with an ⓘ sheet explaining it.
- Verification comes from the phone: the next time it's away, a direct path
  confirms the forward ("Reachable from outside: yes, seen 21 Dec from
  mobile data").
- Note in the ⓘ sheet: ISPs with carrier NAT give no public IPv4, so no
  forward can work. Then IPv6 is the way in.

**Built 2026-12-21 (uncommitted), Mac only.** Default UDP port 48945
(setting `p2p_port`, 0 = any), bound with iroh's `bind_addr`; a taken
port falls back to a random one and says so (`port_error`). Remote
settings: "Remote port (UDP)" with a hint to forward it while relayed.
Live probe: the router keeps the port (seen outside as
46.193.1.23:48945, not symmetric), so one forward is enough. The phone
binds no fixed port.
- Verification (built): the Mac notes when the phone came straight in
  from a public address (`p2p_outside_seen`). Remote settings say
  "Reachable from outside: the phone came straight in, last on …", or
  add "It did come straight in on …" to the relay hint.

### R4. Gentle relay mode (item 3)

When the path is relayed, stay well inside n0's free limits and keep music
playing:

- Choose copies as on mobile data (`CopyRule.smallest`).
- Fetch the whole next song ahead (as `prefetch` does on Wi-Fi) so a slow
  patch doesn't stop playback.
- Heavy jobs (offload, big transfers) keep the existing "Heavy jobs away
  from home" ask, with the estimate saying "relayed (slow)".
- Messages say what's happening: "Streaming over a relay: slower, smaller
  copies", not a generic failure.
- Measure the real relay rate from the parts already fetched
  (`onFetched` gives bytes and ms) and pick a copy that fits it (24/96
  FLAC needs ~3 Mbit/s; the relay gave ~1).
- Reuse one HTTP client per stream instead of one per 512 KB part.
- Converted copies when there's no small enough file: see R7.
- Live test 2026-12-21: the "song not on this device" path works. The
  phone played a Mac-only song (`song:<uid>`), 8.9 MB arrived in 75 s. It's
  only too slow. In that window the Mac never asked the phone for a file
  (no `file.range` traffic, no Mac-side stream recorded).

**Built 2026-12-21 (uncommitted).**
- A slow path where no holder can convert picks the smallest copy, as on
  mobile data (`planStream`). The Mac's player marks a relayed phone as
  slow, so it takes the phone's smallest copy, or a computer's first.
- The phone's file parts share one HTTP client (dropped on any failure).
- Not built: measuring the live relay rate. With R7's AAC 256 (~0.26
  Mbit/s) and the smallest-copy rule it no longer decides whether music
  plays.
- Fetch-ahead over a slow link (built): when the next song's source is
  slow, the phone waits for the playing song's stream to finish (up to
  45 s) before fetching the next, so the two don't split the relay.

### R5. Queue on the Mac while the phone plays

- The Mac gets `upcoming()` only (rows from the playing one on, no wrap
  for repeat all). Decide with the user what the Mac should show, then
  fix whatever "doesn't update" turns out to mean (delay over the relay,
  missing rows, or a wrong playing row).

## The household goal: any device streams from any other, from anywhere

A phone on public Wi-Fi abroad, with the server at home, must always
play. The path decides the quality, never whether it plays.

| Server's home line | Wi-Fi lets UDP out | Wi-Fi blocks UDP |
|---|---|---|
| UDP port forwarded (R3) or opened by UPnP/PCP | direct, full quality: the phone dials a known address, its own NAT doesn't matter | relay |
| No forward, easy NAT | usually direct after the relay introduces them | relay |
| No forward, strict NAT | relay, unless the phone's network is easy | relay |
| ISP carrier NAT (no public IPv4) | IPv6 if both ends have it, else relay | relay |
| Any, Wi-Fi login page not done | nothing, not even the relay | nothing |

The relay always works (HTTPS, port 443), so relayed plus converted
copies (R7) is the floor: AAC 256 that never stalls.

### R6. Away from home, the phone links to the server first

- Found in code: the phone keeps **one** computer's key
  (`companion_p2p_mac`, the last one it paired or enrolled with), and
  away from home `streamDevices()` offers only that link. If that's the
  Mac, the server's songs can't be reached. The Mac's songs can't be
  reached either, when the remote link goes to the server.
- Keep the key of every household computer (enrolled at home, as today,
  with each one it meets). Away, dial in this order: the server (role
  `server`), then the last computer used, then the others.
- Songs held on another computer are fetched **by the linked computer
  for the phone** (computer-to-computer fetch exists in `peer_fetch`), so
  one remote link reaches the whole household. The server is the stable
  hub, and the Mac isn't needed once its songs are on the server.
- Later, if needed: a second remote link at the same time (phone ↔ Mac
  directly when that path is direct and the server's is relayed).
- Settle with the user: should the phone hand over to the Mac when the
  Mac becomes reachable and the server isn't? Default: yes, any household
  computer is better than none.

**Built 2026-12-21 (uncommitted).**
- The phone already keeps every computer's remote key (`companion_known`,
  `p2p_mac`). Away, each time away first dials the server; after two
  missed rounds it moves to the next computer, last used first
  (`_pickRemote`). Default for the open question: yes, any household
  computer is better than none.
- Away, the phone lists every other known computer as a source "X via
  Y", fetched by the linked computer (`/api/v1/file?…&for=<uid>`, phones
  only, ≤ 4 MB a part, converted copies passed through with `as`). Marked
  slow, so the linked computer's own copy comes first (R8).
- Not built, on purpose for 5.3: moving from a Mac to the server while
  linked. The linked Mac already fetches the server's songs for the
  phone, failover moves on when it drops, and switching would interrupt
  playback. A second remote link at once: later, if needed.

### R7. Converted copies when the path is slow

- `CopyRule.smallest` only chooses among files that exist, and
  `/api/v1/file` serves them as they are. A relayed 24/96 FLAC (~3 Mbit/s)
  can never keep up with a ~1 Mbit/s relay.
- The sending computer (server or Mac, ffmpeg present) converts the song
  for the stream: AAC 256 kbit/s by default, kept in its stream cache, and
  serves ranges of that. ~1–2 s per song. Asked for with a parameter on
  `/api/v1/file` and `file.range` (`as=aac256`), chosen by the receiver
  from the measured rate (R4).
- Direct path or LAN: originals as today.
- The phone can't convert: the Mac pulling from the phone gets originals
  (most phone files are AAC/MP3 already).
- Player label: "AAC 256 · relayed"; the quality button still offers
  "Original (may pause)".

**Built 2026-12-21 (uncommitted).**
- Core: `StreamDevice.slow` and `fetchConverted`; `planStream` picks the
  `aac256` variant when the holder is slow, can convert, and the copy is
  lossless or over 320 kbps. No variant when a copy is pinned or with
  `original: true`. A converted plan has its own cache key
  (`<key>.aac256`), no hash, and comes only from the holder.
  Keep-from-cache never keeps it.
- Mac: `/api/v1/file?as=aac256` converts once with ffmpeg into
  `cache/lite/` (shared between asks, 1 GB cap, least recently used goes
  first). It sends `x-converted: aac256` and no `x-sha256`, and Activity
  shows "AAC 256". Without ffmpeg, or when conversion fails, it answers
  409.
- Phone: slow = remote and (relayed or metered). The first part waits up
  to 120 s for the conversion. A 409 marks that computer as can't convert
  for this run. A failed converted stream retries once with the original.
- Quality menu: while converted, the copy isn't ticked. Its detail says
  "Playing as AAC 256 on this link · tap for the original (may pause)",
  and tapping it pins the original.
- Not done: the rate isn't measured yet (R4), so the choice comes from
  relayed/metered alone. Mac→Mac pulls don't convert yet (comes with R6).
  The client is not reused per stream yet (CompanionClient has no close
  hook).
- Tests: core `copies_test` (variant rules), Mac `lite_copies_test` and
  `server_test` "a converted copy for a thin link", phone
  `streaming_test` (converted plus fallback).

### R8. Choose the source by path, not only by file

- When several devices hold a song, rank by: whole in cache > this
  device > direct path > LAN > relayed, then by quality within a rank.
  A direct server beats a relayed Mac. A relayed server with a
  converted copy beats a relayed Mac sending a 24/96 original.
- `planStream` gets each source's path (direct/relayed, measured rate)
  next to its copies. The quality button shows the route per copy.

**Built 2026-12-21 (uncommitted).** In `planStream`, when the best copy
sits behind a slow path: a copy on a fast-path device first, else the
holder converts (R7), else the smallest copy (R4). A copy picked in the
menu plays as picked. The quality menu names the route per copy
("via Box · slow link", "slow link"; on the Mac "relayed").

### R9. Log why the Mac's player gave up

- Live test 2026-12-21: the user played a phone-only song on the Mac's
  player. The Mac never sent `file.range` to the phone (no request
  traffic, no Mac-side stream recorded), and `companion.log` says
  nothing.
- Log each `resolve`/`prepare` outcome for streamed songs to
  `companion.log` and the link journal: the copy chosen, the device, and
  the reason when refused ("Pixel 8 isn't reachable", "The phone asks
  first", a timeout). Show the reason on the player too, not only "It
  couldn't be streamed".
- **Built 2026-12-21 (uncommitted):** `MacPlayback.log` → `_note`. One
  line per resolve refusal and per prepare (asks first, couldn't stream,
  streaming from X ready in N ms). The player toast carries the reason.
- Then repeat the test with both logs open and fix what it shows. Suspects:
  `phoneLive()` false while the live link is up remotely, the "Stream from
  the phone?" ask not shown or answered, `_wakeIfOnlyOnPhone` waiting,
  or the Mac playing its own copy of a song both have.

### R10. Local, Streamed, Hybrid (settings words, decided 2026-12-21)

"How your library works" opens with three presets in place of the old
keep-mode list. Each sets the two existing settings:

| Preset | Keeps here | Streams (phone) |
|---|---|---|
| **Local** | Everything | Off |
| **Hybrid** (default) | What I mark | On Wi-Fi only |
| **Streamed** | Only what I add | Always |

- Any other pair shows as **Custom**. The two settings stay below the
  presets ("Keeps on this phone", "Stream songs"), so changing one is the
  adjust step.
- Hybrid is the default: an unset phone keep mode now reads as What I
  mark (with nothing marked, that fetches nothing more than before).
  Stream mode already defaulted to Wi-Fi. A set pref is kept as it is.
  Core's `KeepMode.parse` is unchanged, so the Mac's default stays put.
- "Remote" is not used, because it already names the away link.
- The Mac gets the same three words for its keep mode (Local = Everything,
  Hybrid = What I mark, Streamed = Only what I add). It has no stream-mode
  switch, so its presets are just the keep mode.

Priorities, in the Streaming section on both:

- **Stream from first**: The server (default), Best copy, or a named
  computer. A song comes from that device when it holds a playable copy
  and is connected; a slow path still gives way to a fast one (R8). The
  same device goes first in the away dial order (R6).
- **On slow connections**: Smaller copies (AAC 256, default; R7, R4) or
  Original quality (never converted; it may pause on a relay).

## Test matrix (on devices, before 5.3.0)

| Phone on | Mac/server on | Expect |
|---|---|---|
| same public Wi-Fi | public Wi-Fi | relayed, isolation hint, stream + sync work |
| mobile data | home, auto port opening works | direct |
| mobile data | home, port forwarded by hand (R3) | direct |
| mobile data | home, no forward, no UPnP | relayed, forward hint, stream + sync work |
| hotel/office Wi-Fi blocking UDP | home | relayed, stream + sync work |
| any | Mac just woke from sleep | nearest relay chosen (R1) |
| phone on public Wi-Fi abroad | server at home, UDP forwarded | direct, original quality (R3, R6) |
| phone on public Wi-Fi abroad | server at home, no forward, UDP blocked | relayed, AAC 256, no stalls (R7) |
| phone away | song only on the Mac, phone linked to the server | server fetches it for the phone (R6) |
| Mac player, phone remote | song only on the phone | plays, or says why not (R9) |

## Open questions

- ~~Default remote port number.~~ 48945 (R3).
- Whether the Linux server (never run yet) gets R3 in 5.3.0 or only the
  Mac.
