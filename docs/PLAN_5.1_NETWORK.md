# 5.1: the Network

Draft, 2026-12-10, on `network/5.1` (cut from the 5.0.0 release, 7a0fe1d).
Nothing built. Steps will be logged here as in PLAN_5.0.md.

**Scope: the Android app and the Mac Companion** (in either role, Companion
or server). Nothing else is designed, built or tested here.

Two goals, in this order of engineering weight:

1. **The link never surprises you.** Devices stay connected through
   changes of path (cable pulled, Wi-Fi lost, home → away), transfers and
   streams carry on or resume by themselves, and every change shows on
   screen within a second or two. A phone in a pocket, screen off, nothing
   playing, can still be reached.
2. **Network becomes a graph**: devices as nodes, the links between them
   as styled edges, a menu on each node holding what the Network page and
   the Sync screen offer today.

The graph is the visible half; it is only as good as the state behind it,
so the link work comes first and the graph is drawn from its events.

## What the user decided (2026-12-10)

- **Q1. Every network path goes through iroh**, Wi-Fi included, as long as
  transfers are as fast as plain HTTP on the LAN. One transport instead of
  three is the point: less code, and no reconnect when the path changes.
- **Q2. Waking a sleeping phone: Google's push (Firebase Cloud Messaging)**,
  the way Gmail and WhatsApp stay reachable. How the computer gets to send
  it is open (Q5 below).
- **Q3. No battery-exemption prompt.** Try without it first; add it only if
  the Pixel shows it is needed.
- **Q4. Stay reachable's auto-off is unchanged**: the existing selector
  (until turned off, or a timer) stays.
- **Mac Companion and Android only.** Code shared with other platforms is
  left working: nothing that exists for them is removed.

## What exists (5.0.0)

- **Paths:** USB cable (AOA mux to loopback), the same Wi-Fi (plain HTTP to
  the computer's address, found by beacon or saved address), and the
  remote link (iroh: a local TCP port tunnelled to the computer; iroh does
  hole punching and relays). `maian_p2p` already reads `conn.paths()` with
  RTTs, but only when polled through `status`.
- **The link is tied to its path.** The phone's `CompanionSyncManager`
  probes every 4 s, heartbeats every 15 s, drops after 2 misses (4 while the
  live socket is up), checks once a minute whether home Wi-Fi answers again,
  and treats each path as a different address. A path change is a drop and a
  new connection, so a transfer in flight fails and is retried later.
- **Resume:** downloads to the phone resume by Range (`.part` pieces, A5).
  Uploads (Send to computer, offload audio) start over.
- **Stay reachable:** Quick Settings tile, `connectedDevice` foreground
  service, a partial wake lock (4.3.0), auto-off by the timer selector and
  battery. It keeps the link to *one* computer, and only over the remote
  link. No push: with it off, a phone in the background cannot be reached.
- **Network page** (Companion): a hub-and-spoke picture with this computer
  in the middle, cards per device, then tabs. The phone has Sync → Network.

## Part 1: the link

### One session per device, many paths

Today "connected" means "an address answered". Instead, each pair of
devices has **one session**, keyed by the device keys from 5.0 C.1, that
lives through any number of paths:

```
Session(phone ↔ server)
  ├─ cable        down
  ├─ Wi-Fi        up    4 ms   38 MB/s   ← in use
  ├─ direct       up   41 ms    6 MB/s
  └─ relay (fra)  up   88 ms    1 MB/s
```

Requests, transfers and streams belong to the session, not to a path. When
the path in use fails, the session moves to the next one; work in flight
resumes from its last byte; the UI shows the move. The session ends only
when every path has been gone for a while, and even then the work waits
(it does not fail) until the device is back.

**iroh carries every network path (Q1).** iroh already moves one QUIC
connection between relay, direct internet and LAN addresses without the
app noticing, and reports each path with its RTT. With Wi-Fi through it
too, "home → away" is not a reconnect: it is a path change inside one
connection. What goes away: the beacon-found HTTP address as a separate
link, the probe loop, the REST heartbeat, the "home again?" check, and the
code that switches between them. What stays: the cable, which iroh cannot
see (it remains a path of the same session, on loopback as today), and
plain HTTP for opening the Companion's page in a browser.

The condition: N0 measures iroh against plain HTTP on the same Wi-Fi. If
iroh is slower, N1 tunes it (QUIC window and buffer sizes, several streams
per transfer) before switching; Wi-Fi does not move to iroh until it is
as fast.

**First measurement (2026-12-10, `maian_p2p/tool/link_bench.sh`, both ends
on one MacBook Air, direct path, RTT 0.1 ms):** plain HTTP ~5,000 MB/s;
iroh **~45–50 MB/s** (~380 Mbit/s) per tunnel, costing ~18 CPU-seconds
per GiB on each end. What the profile shows and what was tried:

- The sending thread spends ~90% of its time inside the kernel's UDP send:
  macOS has no UDP segmentation offload, so every ~1.2 KB QUIC packet is
  sent on its own, where TCP hands the network card 64 KB at a time.
- iroh's `fast-apple-datapath` feature (on in `Cargo.toml`) does nothing
  in iroh 1.5: nothing calls `noq_udp::UdpSocketState::set_apple_fast_path`.
  Patching netwatch to call it (batched `sendmsg_x`) gave no gain: the cost
  is per packet in the kernel, not per syscall.
- `opt-level = "z"` costs under 10% (49 MB/s at `opt-level 3`).
- Four streams in one tunnel: still ~44 MB/s in all. Two separate
  tunnels at once: ~40 MB/s each, ~80 in all. The cap is per endpoint (one
  socket, one sending thread), not the machine's.

So on the Mac, iroh caps one phone's transfers at about Wi-Fi 5 speed. If
the Pixel bench (`maian_p2p/tool/link_bench_phone.sh`, real Wi-Fi) shows
plain HTTP faster than that, N1 keeps **bulk transfers on plain HTTP over
the LAN**, bound to the session (the session picks the path; iroh still
carries control, liveness and everything off the LAN), rather than
moving them into iroh. Android sends with UDP GSO, so phone → Mac may not
have this cap: the phone bench measures Mac → phone first.

**Pixel 8 ↔ MacBook Air (2026-12-10, `link_bench_phone.sh`, the Mac on
the Pixel's hotspot: one Wi-Fi hop, direct path, RTT ~6 ms), Mac → phone,
256 MiB × 3:** plain HTTP **93–97 MB/s**; iroh **34–37 MB/s**; the tunnel
used 16 CPU-s per GiB on the Mac and 18 on the phone. iroh is ~2.7×
slower on a link both can fill. **Decision for N1: bulk transfers on the
LAN stay on plain HTTP**, owned by the session (it picks the path and
moves a transfer when the path changes); iroh carries control, liveness
and everything away from home. Still to measure: through a home router,
and phone → Mac.

### What "a constant ping" costs, and what to do instead

Bytes are not the cost; **radio wake-ups** are. A ping every 2 s keeps a
phone's radio from ever sleeping. So:

- **Events, not polling.** Path changes come from iroh (its path watcher,
  exposed through the FFI as events) and from the OS (Android
  `ConnectivityManager.NetworkCallback`, macOS `NWPathMonitor`), which say
  "Wi-Fi lost" before any ping could. A change triggers one immediate check
  of every path.
- **Liveness by tier**:
  | State | Check | Why |
  |---|---|---|
  | App open, or a transfer/stream running | QUIC keep-alive ~3 s; the UI is told within one RTT of a path change | The user is looking; the radio is up anyway |
  | Background, Stay reachable on | QUIC keep-alive ~25 s, no app-level ping | Just under common NAT timeouts |
  | Background, Stay reachable off | No connection; reachable by push (below) | Battery |

### Transfers and streams that ride through

- Every transfer (both directions, including uploads and offload audio)
  is a resumable job: offset, hash, attempts, state.
- States the UI can show: *running · via Wi-Fi*, *moving to relay…*,
  *waiting for the server (retrying in 20 s)*, *resumed at 63%*, *done*,
  and only after a real refusal (disk full, file gone, refused), *failed
  because …*.
- Retries back off (2 s → 5 → 15 → 60, then on the next path event).
  Nothing needs a "Retry" tap; it remains as "Retry now".
- A transfer started on Wi-Fi that finds itself on mobile data or a relay
  follows the existing *Heavy jobs away from home* choice: pause and ask,
  carry on, or wait for home.
- Streaming already has read-ahead; a path change must not empty it. The
  player reopens the range on the new path before the buffer runs out.

### Reachable when asleep: push (Q2)

Gmail and WhatsApp are battery-optimised and still reachable because they
hold no connection of their own: Google Play services keeps one for every
app, and a high-priority Firebase message wakes the app. Mai An does the
same:

1. The phone registers with Firebase and gives its token to the household
   (synced to paired devices only, like the shared credentials).
2. A computer that needs the phone (send it songs, play on it, ask its
   VPN-gated search, push an update) sends a push carrying **only "wake
   up, <device id>"**: no song names, no catalogue, nothing readable.
3. The phone wakes, opens its session over iroh, does the work, shows what
   it is doing as a notification ("Receiving 3 songs from the server"),
   and closes after the idle timeout.

Android lets a high-priority push start a foreground service, so the work
is not cut off. It does ration high-priority pushes that never lead to a
visible notification, so each wake shows one; that is honest anyway.

That leaves two levels, both automatic:

- **Wakeable** (always, no switch): no connection, ~no battery; reached in
  a few seconds by push.
- **Stay reachable** (the tile, as today): a live connection; reached at
  once, and needed for live work such as the computer controlling playback
  on the phone.

**Rules for the push, because the app also runs Soulseek:**

- The push says nothing: no song, search, file or catalogue data, only
  "wake up" and a device id. Everything else goes over iroh, which Google
  never sees.
- Google still sees metadata: that this phone has Mai An, and when it is
  woken. That is the price of Q2.
- The wake channel is one small interface (`WakeChannel`), with Firebase as
  its first implementation, so it can be swapped (for UnifiedPush/ntfy on
  the server) without touching the rest.
- If Firebase is withdrawn, nothing breaks: phones stop being wakeable and
  fall back to Stay reachable and the server queue.
- The Firebase project lives in a Google account made for Mai An, not the
  developer's personal one.
- One wake per sleep, not one per action: a computer sends no second wake
  to a phone it is already waking (60 s), and the woken phone collects
  everything queued for it. Firebase's limits (240 a minute and 5,000 an
  hour per device; checked 2026-12-10) are then never approached.

Push needs Google Play services on the phone. Without them (or with no
internet), actions aimed at a sleeping phone **wait on the server** and
show as "will happen when the phone is back", rather than failing. The
same queue covers a push that did not arrive.

### Every way to reach a phone (researched 2026-12-10)

Android leaves five ways in. They are layers, not rivals:

| Way | Reach | Delay | Battery | Needs |
|---|---|---|---|---|
| **Our own connection in a foreground service** (Stay reachable) | anywhere | instant | depends on how it is kept (below) | the notification that is already there |
| **Firebase push** | anywhere | seconds | ~nothing (Play services' connection) | Play services, the gateway (Q5) |
| **UnifiedPush** (ntfy, Sunup, NextPush as distributor) | anywhere | seconds | one more app's connection, shared by every UnifiedPush app | the user installs a distributor |
| **Companion device** (Android `CompanionDeviceManager`, the computer associated by Bluetooth) | in Bluetooth range | seconds | ~nothing (the system watches) | Bluetooth on; the computer advertises |
| **Periodic check-in** (WorkManager) | anywhere | 15 min to hours in Doze | small | nothing |

Findings that change the design:

- **A foreground service keeps its network in Doze.** Android lists "a
  process in the foreground, as an activity or foreground service" among
  the exemptions; `connectedDevice` services have no time limit (Android
  15's 6-hour cap is for `dataSync` and `mediaProcessing`). So the shape of
  Stay reachable is right; what it costs is the problem.
- **The cost is how the connection is kept, not that it exists.** Three
  things in today's Stay reachable are expensive:
  - a **partial wake lock held the whole time** (4.3.0), which keeps the
    CPU from ever sleeping. A socket in a foreground service does not need
    it: an arriving packet wakes the CPU. The wake lock should be taken
    only while work runs.
  - **UDP** (QUIC): mobile carriers drop UDP mappings after 20–120 s, so UDP
    needs frequent keep-alives. TCP mappings last minutes to 30 min.
  - **iroh's relay pings every 15 s**, set by the relay server. That is
    one radio wake every 15 s.
  
  So Stay reachable gets a **standby** state: when nothing has happened for
  a while, the phone keeps a single TLS-over-TCP connection with a long
  keep-alive that adapts to the network (start at 4 min, back off on
  failure), and brings up full iroh only when the other end rings. Where
  that TCP connection ends: our self-hosted relay (A6), where we control the
  ping, or the server directly when it is reachable. With n0's relays (15 s
  pings) standby is not possible over the relay.
- **UnifiedPush needs no gateway.** The phone gets a URL from the
  distributor; a computer rings it with a plain HTTPS POST (encrypted per
  RFC 8291). No key to hide, so none of Q5's problem. A UnifiedPush
  distributor still holds its own connection, so it saves battery only if
  the user already runs one for other apps.
- **The companion-device route is the home automation.** After the user
  associates the computer once (a system dialog), Android binds our service
  when the computer comes into Bluetooth range, and lets us start a
  foreground service from the background. "Phone comes home → syncs, takes
  its transfers, goes back to sleep" with no switch and no push. The
  association also allows `REQUEST_COMPANION_RUN_IN_BACKGROUND`, the
  battery exemption without the settings prompt (Q3: not requested unless
  the Pixel shows it is needed). The Mac advertises over Bluetooth LE.
- **Check-in** stays as the backstop that drains the server queue.

So the order of tries, all automatic: cable → Bluetooth presence (home) →
live session if Stay reachable → push (Firebase, else UnifiedPush) →
the server queue, drained at the next check-in or connection.

### Stay reachable, for real

The 4.3.0 fixes came from reading code and were never checked on the
Pixel with the screen off. **N0 finds out why it drops first.** Suspects:

- Doze itself: tested on the Pixel with `adb shell dumpsys deviceidle
  force-idle`, with and without the wake lock, on Wi-Fi and mobile data.
- Wi-Fi power save with the screen off (fix: a low-latency `WifiLock`
  while reachable).
- NAT mappings expiring between keep-alives (fix: the 25 s keep-alive).
- Doze or the app standby bucket. Per Q3, no exemption prompt: the Pixel
  test decides whether one is needed.
- It targets one computer: with a server, reachable should mean
  *reachable by the household*, through whichever member is up, preferring
  the server.

If push works as hoped, Stay reachable is needed less often, and a drop is
no longer the end of the world: the computer falls back to a push.

## Part 2: the graph

### What it shows

- **Nodes** are devices. Icon by role (phone, Companion, server). Size by
  how much music it holds. A ring around it fills with **how far its
  catalogue is in sync** (its version vector against the newest change it
  could know about): a full ring is in sync, a gap is "N changes behind".
  Offline nodes are hollow and dimmed, with "last seen" and "wakeable" when
  a push can reach them.
- **Edges** are sessions, styled by the path in use:
  | Path | Style |
  |---|---|
  | Cable | thick solid |
  | Same Wi-Fi | solid |
  | Direct over the internet | dashed |
  | Through a relay | dotted, bending through a small relay node labelled with its region |
  | Asleep, wakeable by push | faint, with a small bell |
  | Known, not reachable | faint hairline |
  Label: delay, and the speed when something moves.
- **Movement**: when a transfer or stream runs, particles flow along the
  edge in its direction; their pace follows the speed. A path change is
  animated: the edge restyles in place, so the user *sees* Wi-Fi → relay.

### Lenses instead of more edges

With a few devices and several kinds of edge, extra edges for file sharing
and sync turn the picture into a hairball. So one graph, restyled by a
switch above it:

- **Connections** (default): paths, delay, speed, as above.
- **Sync**: edges show what each pair still owes the other (changes,
  files waiting); the rings carry the headline.
- **Music**: edge weight is how many songs two devices share; a node's
  badge is songs that exist *only* there (the last-copy rule made visible:
  "312 songs only on the phone").
- **Activity**: only what moves now and in the last hour.

Speed is shown in every lens as a label and particle pace.

### Acting on a node

**A click (or tap) on a node opens its menu**; right-click on the
Companion and long-press on the phone do the same. Click rather than
right-click alone, because the phone has no right-click and the menu must
be found without being told. The menu gathers what is spread over cards,
tabs and Sync today:

- *Now*: Sync now · Play here / Plays on · Stream from · Send music to…
- *Its music*: What it keeps · Free up space · Songs only here
- *Its link*: Prefer cable / Wi-Fi · Try a direct path · Use this one (pin) · Wake it
- *Care*: Health · Updates · Problem reports · Transfers and jobs
- *The device*: Rename · Role (Companion / server) · Remove from household

Clicking an **edge** opens the path: every path of that session with its
state, delay and speed, the relay in use, and the last changes ("Wi-Fi
lost 14:02, moved to relay in 0.8 s, resumed 2 transfers").

The cards and tabs below the graph stay, slimmed: Activity and history are
still a list.

### How it is drawn

- **One model, two painters.** `/api/v1/network` (and its event stream)
  returns the graph: nodes, sessions, paths, lens data. The Companion's
  page draws it in SVG with a small layout of our own; the phone draws the
  same model with a `CustomPainter`. No graph library: a household is a
  handful of nodes, so the layout is fixed (this device or the server in
  the middle, others around it) with a little spring for feel, Obsidian's
  look without its physics.
- The model is the same whichever device you look from, apart from which
  node is "here".

## Automation: what the user no longer does

- **Connecting**: nothing to tap; sessions open themselves to every
  household member reachable, by the best path.
- **Choosing a path**: automatic, by measured delay and speed, cable
  first; the user may pin.
- **Retrying**: transfers and streams resume themselves.
- **Reaching a sleeping phone**: a push wakes it; failing that, the action
  waits on the server.
- **Noticing trouble**: the graph and the journal say what changed and
  why, in words ("the relay in Frankfurt stopped answering; using
  direct").

## Shared code

The Dart sync code, `maian_p2p` and its build are shared with platforms
outside this plan's scope. Changes here keep what exists for them: no
platform branch, build step or file is removed, and the other developer's
branch is merged in before each stage.

## Stages

| Stage | What | Notes |
|---|---|---|
| N0 | **Measure first.** A link journal on the phone and the Companion (path events, network changes, screen and Doze state, keep-alive misses, transfer stalls) shown on the Companion's page; a harness that pulls the cable, drops Wi-Fi and switches networks and times recovery; iroh against plain HTTP on the same Wi-Fi (speed, CPU, battery); Stay reachable with the screen off for an hour on the Pixel | Decides how N1 switches Wi-Fi to iroh and what N3 fixes |
| N1 | **Sessions and path events**: `maian_p2p` emits path changes (an event callback over FFI); a session per device on the phone and the Companion; OS network callbacks; tiered keep-alive; Wi-Fi through iroh once it is as fast; the probe loop, REST heartbeat and home check removed | The biggest stage; most of the code it removes is in `sync_manager.dart` |
| N2 | **Work that rides through**: resumable uploads and offload; transfers and streams bound to sessions; back-off; the states above; tests that inject path loss mid-transfer | Pixel and Companion test matrix |
| N3 | **Reachable when asleep**: the `WakeChannel` with Firebase (per Q5) and UnifiedPush; Stay reachable's standby (one TCP connection, adaptive keep-alive, wake lock only while working); companion-device association and Bluetooth presence (the Mac advertises); check-in as backstop; the server queue; the fixes N0 points to; reachable to the household | Android + Companion. Largest unknowns: battery, measured in N0 |
| N4 | **The graph model**: `/api/v1/network` v2 and its events; sync and music lens data from core | Core + Companion server |
| N5 | **The graph on the Companion's page**: SVG, lenses, node and edge menus, the slimmed cards | |
| N6 | **The graph on the phone**: replaces Sync → Network | |

**N1 as built (2026-12-10, `network/5.1`):**

- N1.1 `maian_p2p/src/paths.rs`: a per-tunnel event log (conn.up/down,
  path.open/closed/selected with kind, address and RTT, net.change), read
  by `maian_p2p_events(handle, since, wait_ms)`, which blocks until
  something happens: a helper isolate waits on it, so nothing polls and no
  callback can reach a dead isolate. `maian_p2p_network_change` tells iroh
  the OS saw a change. Both looked up optionally (an older library still
  loads). Locally: relay → direct in ~50 ms after connecting.
- N1.2 `lib/sync/sync_paths.dart` (a part of the sync manager): Android's
  network callback (N0's LinkWatch) and the tunnel's events act at once:
  a Wi-Fi link is checked with one ping (not after two 15 s heartbeats),
  a phone back on Wi-Fi looks now, one on the remote link tries home, and
  a direct path to a private address moves the session to the LAN.
- N1.3: looking backs off (4 s for a minute, 15 s to 5 min, then 60 s),
  cut short by any event; with the live socket up (its own 20 s ping is
  the witness) REST pings once a minute instead of every 15 s, and a
  dropped socket checks at once.
- N1.4: the Companion journals the serve tunnel's events instead of
  reading its status every 2 s.

Not done in N1, and why: Wi-Fi does not move into iroh (measured 2.7×
slower); the QUIC keep-alive tiers stay iroh's defaults (5 s, path idle
15 s) until N3 measures Stay reachable's battery, since iroh sets them
per endpoint at start; the session as one object per device with all
its paths is the graph's model and lands with N4.

**N2 as built (2026-12-10, `network/5.1`):**

- N2.1 `lib/network/ride_through.dart`: a download from the computer or
  a Send to computer that loses its link says so, asks the computer at
  once (one ping: a gone link is noticed in seconds), pauses 2/5/15/60 s,
  waits for the link and carries on, on the path the session uses now
  (the URL is rebased) and from the bytes already on disk. A real "no"
  fails at once; the link away for 10 minutes fails as before; pushes
  that fail four times while the computer answers stop.
- N2.2: the DSP offload carries on in the same run with the tracks not
  yet stored, on the session's current client; four losses in a row
  with nothing stored stop it, keeping what was done. Any wait ends at
  once when sync is turned off.
- N2.3: a streamed song (phone and Companion share `song_stream.dart`)
  asks the same device again after 1 s and 3 s before the next device
  with the same file; the Companion's computer-to-computer fetch asks
  again after 2/5/15 s when every holder's link dropped.

Not done in N2, and why: uploads restart the file instead of resuming
at a byte offset (one track is tens of MB, seconds on Wi-Fi; resuming
needs a new upload protocol on both ends, so a link-protocol bump; worth
it only if relay sends prove slow on the Pixel); a transfer that moves
from Wi-Fi to mobile data mid-run does not yet ask the *Heavy jobs away
from home* question again (it lands with N3's session states, which
the dock and graph show); the dock's words are plain text ("The link
dropped… Carrying on in 5 s", "Waiting for the computer…"), not the
graph's states, which come with N4.

**N3 so far (2026-12-10, `network/5.1`):**

- N3.1 `wake_gateway/` (Cloudflare Worker): keeps nothing. A phone trades
  its Firebase token for a *wake ticket* (the token sealed with the
  gateway's AES key); holding the ticket is what lets a computer wake that
  phone, so the household check is the ticket itself: the phone gives it
  only to computers it is paired with. `/wake` sends an empty
  high-priority message; one per ticket per 20 s; a dead token answers
  410 and the computer forgets the ticket. The Companion keeps tickets
  with the device keys (never listed) and wakes a phone that is not in
  touch when songs are queued for it, once a minute at most.
- N3.2 the phone: Firebase Messaging started from the gateway's options
  (no google-services file); a wake starts a short foreground service
  with a notification and a wake lock *only while it runs*; the link stays
  up as with Stay reachable until the computer was reached and nothing
  moved for 30 s (5 minutes at most).

To use it: deploy the gateway (wake_gateway/README.md: a Firebase project
in a Mai An Google account, a Cloudflare account), then set
`kWakeGateway` in `lib/network/wake_channel.dart`.

Deployed 2026-12-10: Firebase project `mai-an-a3bb6`, the gateway at
`maian-wake.maian-wake-gateway.workers.dev` (its two secrets set with
wrangler; never in git), `kWakeGateway` set.

- N3.3: a phone paired with the shared key from before 5.0 (no key of its
  own) gives its ticket too (the Companion had refused it, so nothing
  woke). The Companion wakes the phone and waits up to 25 s when its page
  opens, for playback controls, for phone methods someone acts with
  (searches, downloads, sends; not what a page only reads), and for a
  song only the phone holds. A woken phone stays while it is used:
  music playing, something moving, a request in the last 3 minutes, a
  page open (10 minutes); past an hour only music holds it. Wake.kt's own
  5-minute limit is renewed while Dart keeps it.
- N3.4: the Companion says what waits: Home "Waking Pixel 8…" with *Wake
  it*; Search, Soulseek and Jarvis wake the phone instead of "Phone is
  offline"; sends say "Goes when the phone is back".

Not done in N3, and why: Stay reachable's standby (wake lock only while
working, long keep-alive) waits for the Pixel's screen-off hour, since
the always-held lock fixed real drops on 2026-12-05, and wake-ups now
cover the phone being asleep; Bluetooth presence (the Mac would have to
advertise over BLE, which needs a native macOS part, and Android's
companion-device pairing) and UnifiedPush (for phones without Google
Play services) add nothing for a Pixel with wake-ups working: both stay
behind `WakeChannel` for later.

**N4 as built (2026-12-10, `network/5.1`):**

- `mai_an_core/lib/src/network_graph.dart`: the model both painters
  draw. Nodes (here, up, asleep or away; wakeable; last seen; songs,
  songs only there, changes behind), edges from this device to each
  other one (path: cable, lan, direct, relay, asleep, none; delay; the
  relay; what flows and how fast; songs the two share). `musicSpread`
  is one query over each song's devices; `changesNotSeen` counts sync
  log rows past a device's last pull.
- The Companion builds it from what it already knows (clients and
  their address, the serve tunnel's selected path, computer peers,
  wake tickets, streams and transfers) and serves it as `graph` (v 2)
  in `/api/v1/network` and at `/api/network/graph` for its page.

Not done in N4, and why: the graph has no event stream of its own; the
page already gets a state event on every change and fetches the graph
then (N5). Edges between two *other* devices are not drawn: this
device only knows its own links, and the phone's view (N6) supplies
the rest from its side.

**N5 as built (2026-12-10, `network/5.1`):**

- `src/ui/net_graph.dart` (`/js/netgraph.js`): one SVG, patched in place
  by device, so a path change restyles its edge (and a node glides to a
  new place) instead of redrawing. This computer in the middle, phones to
  the left, computers to the right. Edges: cable thick, Wi-Fi solid,
  direct dashed, relay dotted and bowed through a relay dot with its
  host, asleep faint with a bell, not reached a hairline; delay and speed
  on the edge. Particles run along an edge while a stream (yellow) or a
  transfer (teal) moves, faster as more moves, in its direction. Nodes
  sized by songs; the ring is sync (full in sync, a gap and amber when
  behind); away devices hollow and dimmed.
- Lenses above it (remembered): Connections, Sync (rings to the front,
  "N to send" on edges), Music (edges by songs shared, "N only here"
  badges), Activity (only what moves).
- A click on a device: a line on its link, music and sync, *Wake it*
  for a sleeping phone, *Its link*, then the menus the cards had. A click
  on a link: its path, delay, relay, what moves, songs on both, the last
  five journal lines about it, and the whole journal.
- The spoke picture stays for a page whose catalogue is not open yet.

Not done in N5, and why: the cards below the graph are unchanged (they
carry health, storage and versions the graph does not; slimming them
waits for the user's look at the graph); no spring physics (positions
are fixed and animate between layouts, which reads calmer with a handful
of devices).

**N6 as built (2026-12-10, `network/5.1`):**

- `lib/network/household_graph.dart`: the same model, read from `graph`
  in `/api/v1/network`, drawn with a `CustomPainter`: the same layout,
  edge styles, rings, badges and lenses as the Companion's page;
  particles tick only while something moves. The computer the phone is
  connected to is in the middle (the model is its view); this phone is
  outlined in the accent and called "This phone".
- Sync → Network shows the graph in place of a row per device (a
  computer before 5.1 sends no graph and keeps the rows). A tap (or long
  press) on a device opens a sheet: its link, songs and songs only there,
  how far behind, last seen, and *Use this computer* for a computer the
  phone is paired with; on a link: its path, delay, relay, what moves and
  songs on both.
- From N2: a download from the computer or a Send to computer that drops
  and comes back on a costlier path (a relay, mobile data) follows *Heavy
  jobs away from home* again: *Ask* asks "Carry on …?", *Only on home
  network* stops a download (the computer offers it again), *Always*
  carries on. A path no costlier than the one the job started on goes on
  without asking.

Not done in N6, and why: no node actions on the phone beyond *Use this
computer* (wake, sync and role live on the computer, which the phone
reaches through its page); the phone's own view of other phones (edges
not through the computer) needs phone-to-phone links, which don't exist.

**What is left for 5.1.0:** the Pixel checks of N1–N6 (path events and
instant checks, ride-through, wake-ups on the shared key, both graphs),
the screen-off hour that decides Stay reachable's standby, then the
release when the user says.

Order: N0, N1, N2, N3 for the link; N4 can start beside N1, since the model
is mostly what N1 emits; N5 and N6 last. One release, 5.1.0, when all of it
has been checked on the Pixel and a Companion (one as Companion, one as
server).

## Open questions

- **Q5. Who sends the push.** *Decided 2026-12-10: (a), the gateway.* Firebase only accepts pushes signed with the
  Firebase project's service-account key, and that key cannot ship inside
  the app: the repository is public, GitHub's secret scanning would flag
  it, and anyone holding it could push to every Mai An phone. Two ways:
  - **(a) A tiny push gateway** hosted for Mai An (a Cloudflare Worker:
    free for 100,000 requests a day with no card; Firebase Functions need
    the pay-as-you-go plan) holds the key and forwards a wake
    only when the request is signed by a device of the same household. It
    sees device ids and timing, nothing else. One more hosted dependency,
    like n0's relays (accepted in D1). Recommended.
  - **(b) Bring your own Firebase project**: each user creates one and
    pastes its key into Settings. No shared service, but a setup few will
    do.
- **Q6. Google Play services** (*decided 2026-12-10: acceptable*): the phone then depends on them for
  wake-ups (the app still works without them, via the server queue). The
  Pixel has them; is that dependency acceptable?
