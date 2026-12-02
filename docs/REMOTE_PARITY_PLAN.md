# Plan: full control from the Mac, and a link that works anywhere

Status: draft for review, 2026-12-02. Nothing is built yet. Remote comes
first (phase A). The decisions are at the end.

Two goals:

1. **Parity.** From the Mac, the user can do anything the phone's own screens
   can do: settings, playlists, stations and random walks, search (local,
   online sources, Soulseek), metadata editing, EQ/Punch, library upkeep. The
   Mac can also run heavy work for the phone. This follows the parity rule:
   same powers and the same confirmations. The only limits are Android
   consents that have to be tapped on the phone, and rules the phone enforces
   itself, such as the Soulseek VPN gate.
2. **Anywhere.** The phone and the Mac reach each other over the internet: on
   public Wi-Fi that isolates clients, on cellular behind CGNAT, and with the
   phone on ProtonVPN. There's no port forwarding and no account to sign up
   for.

## Where we start

- The phone is the source of truth and always dials the Mac. The Mac never
  connects to the phone. The Mac keeps a mirror (`companion.db`) that the
  phone's change log feeds. Mac edits go back as intents, and are queued while
  the phone is away.
- Transport: plain HTTP on `0.0.0.0:8945` with a bearer token. Pairing uses a
  4-digit PIN. Download URLs carry the token in the query string. Loopback is
  trusted with no token: that path serves `adb reverse` and the AOA cable.
- Live link: one WebSocket, opened by the phone. Its frames are mostly `poke`
  (which means "go fetch over REST") plus `cmd` and `ack` for playback and
  queue control.
- The Mac can already do: library browse, playlists (every op), now playing,
  queue, transfers, updates, health and DSP analysis.
- The Mac can't yet do: settings, metadata, stations and walks, search,
  downloads, Soulseek, EQ/Punch, scan and maintenance, the assistant.
- The page is `ui_script.dart`: about 1.7k lines of JavaScript inside a Dart
  string. It also keeps the page on localhost only, with Host and Origin
  checks. Keep those.

## Critical evaluation (read before the steps)

**1. Parity should be one mechanism, not N ports of the phone UI.** (Agreed
2026-12-02.)
Hand-building each feature twice (Flutter on the phone, HTML/JS on the Mac)
would mean 4–5 new hand-made pages, and the Mac page is already the weakest
code in the repo. Do this instead:

- A generic **RPC layer** on the live link: `call` / `result` / `event`. This
  is the same shape as Soulseek engine API v2, so we've built it once already.
- Phone-side handlers call the same controllers that the phone screens use.
- **Manifest-driven** UI wherever it fits. Settings come from a schema the
  phone publishes, and the Mac renders forms from it generically.

Only things that are visual by nature get a hand-made Mac view: the walk
graph, the metadata table and search results.

**2. The internet changes the security model, so fix it first.**
Today's link is acceptable on a home LAN and weak elsewhere:

- The token travels in clear text, which matters on exactly the public Wi-Fi
  the user is on.
- A 4-digit PIN guards pairing.
- Settings hold secrets: the Gemini key, source logins, the Soulseek account.

Once the Mac can change settings, start Soulseek or delete playlists, that
link has to be end-to-end encrypted and pinned to the paired device's key. The
parity rule already says this: fix secrets on the wire by encrypting, not by
forbidding.

**3. Don't build two secure transports.**
If we add TLS/Noise to the LAN link and later add a P2P library for the
internet, we maintain two crypto paths. A mature P2P library already gives
encrypted, key-authenticated connections, and it uses direct LAN paths when
they exist. So the P2P spike comes **first**: its result decides how the LAN
link gets encrypted.

**4. Use a proven P2P stack, and don't write NAT traversal.**
This is the same lesson as Soulseek, where we reused Soulseek.NET as a
separate engine.

| Option | Verdict |
|---|---|
| **iroh 1.0** (Rust, QUIC). You dial a public key, not an IP. It hole-punches and falls back to relays over HTTPS. n0 runs free public relays, and you can self-host `iroh-relay`. The wire is stable from 1.0. | **Recommended.** No account, no coordination server. Identity is just an Ed25519 key, which is exactly what pairing needs. A thin Rust cdylib reached over `dart:ffi` on both sides fits how libusb is already bundled. |
| Userspace Tailscale (tsnet / libtailscale) | Workable: it runs without VpnService, so it coexists with ProtonVPN. But every user needs a tailnet account (or Headscale), a Go toolchain on both builds, and a bigger binary. That's a poor fit for an open-source app. |
| Tailscale / WireGuard **apps** | Out for the product. Android allows **one VPN at a time**, and ProtonVPN is required for Soulseek. (Fine as a dev shortcut; see step 1.) |
| WebRTC data channels | Needs our own signalling server, TURN for UDP-blocked networks, and a C++ library on a pure-Dart Mac. It's iroh's job, done by hand. |
| libp2p | The Dart implementations are immature, and it still needs relays. |
| **The Soulseek network** | **No.** It's a server-mediated file network with rules (R1), not a messaging layer. Tunnelling private traffic through it would break its rules and tie the companion to the account. Reuse the experience (separate engine, fail-closed, contract doc), not the protocol. |
| Port-forward 8945 on the home router | No. It exposes the server to the internet and breaks on CGNAT. |

**5. Reachability is the phone's choice, and that's a feature.**
The phone dials out, so the Mac reaches it only when the phone allows it.
That puts the owner in charge of when the phone can be controlled from
afar, the same "offline by default, visible while online" stance the
Soulseek engine takes. It needs no push service (no FCM, no Google
dependency, no server). The phone is reachable:

- while Mai An is open;
- while it's playing (the playback service is already a foreground service);
- while "Stay reachable" is on. A foreground notification shows it's on,
  and one tap ends it.

The rest of the time, edits made on the Mac queue and apply when the phone
next connects, as playlists already do. The Mac page says plainly when the
phone isn't reachable, and why.

**6. The protocol is chatty for the internet.**
"Poke, then fetch over REST" costs extra round trips. That's free on a LAN,
but 100–300 ms per hop over a relay. Two fixes:

- Reads come from the Mac's mirror. Most already do.
- Live operations (search, walks) use RPC calls and streamed events, not
  polling.

Transfers have no `Range` resume today, so a 40 MB FLAC that drops on a train
starts over. Add resume before relying on remote transfers.

**7. Offload anywhere, and say what it costs.**
Every job can run over any path. Some jobs move a lot of data:

- Audio analysis and transcoding need the audio. Over a relay or cellular
  they're slower and use mobile data.
- Graph building, layout and batch metadata AI move little data.

Nothing is forbidden. Heavy jobs on a metered or relayed path show a notice
before they start, with the estimated data and the path. The user decides.
A setting, "Heavy jobs away from home", picks between *Ask each time*
(the default), *Always* and *Only on home network/USB*. Measure which phone
jobs are actually slow before building offload for them.

**8. Scope honesty.**
This is the biggest piece of work since the port: several releases, not one
branch. Under docs/RELEASING.md each phase ships on its own as a minor version
with a link-protocol bump. The new things must stay optional: older phones
and Macs keep working through the existing `can` capability list.

## Steps

Sizes: S = a session, M = a few sessions, L = a week or more of sessions.

**Order (decided 2026-12-02): remote first.** Once the phone can reach the Mac
from anywhere, every later step reaches the phone as an ordinary update
offer, wherever the phone is.

### Phase A: remote

**A4 Reachability (M).** The phone decides when it can be reached. Three
levels, each a deliberate choice:

| Level | What runs | How quickly the Mac's changes arrive | Cost |
|---|---|---|---|
| **Off** (the default away from home) | Nothing. | At the next connection. Mac edits queue, as playlists do now. | None. |
| **Live** (Stay reachable) | A foreground service holds one QUIC connection to the Mac. | At once. | Keepalives; A1 measures how much. |

(Deferred, D2: a **Check-in** level, where WorkManager opens the link every
15–60 min with no notification. Revisit after A8.)

Mai An is Live anyway while it's open or playing, as it is today.

The switch lives in the notification system, so turning it on or off never
needs the app:

- **A Quick Settings tile, "Mai An Remote".** Tap to toggle Live; long-press
  for the Companion settings. When it's off, nothing shows and nothing runs.
- **Actions on the Live notification:** *Turn off* and *+1 hour*, and a line
  saying how long until it turns itself off.
- **Auto-off,** whichever comes first:
  - a timer (default 1 h; the setting includes *Never*);
  - Battery Saver turning on;
  - the battery falling below a threshold (default 15%).

  When Live turns itself off, it drops to Off.
- **Quiet while Live.** Changes are sent when they happen; nothing polls.
  When no Mac page is open, the Mac tells the phone, and the phone stops
  sending now-playing ticks until a page opens again.
- An update offer that arrives while Live posts an "Update ready"
  notification with an *Install* action.

Later, optional: the Mac "rings the doorbell" through UnifiedPush (ntfy, no
Google) to wake a phone that's Off. It's left out for now, because it adds a
server and an app.

**A5 Transfers and updates over the link (M).**
- Transfers resume with `Range`. That includes APK downloads, which run 50 MB
  or more.
- Large transfers on a metered or relayed path follow the notice-and-setting
  rule from point 7.
- Art is sent downscaled.

**A6 Relays (D1) (S).** n0's public relays are the default. An optional
self-hosted `iroh-relay` URL is set on the Mac page and reaches the phone in
the pairing QR code, or later over the link. The relay operator sees which
node ids talk and when, but never the content.

**A7 Failure UX (S).**
- The Mac page says why it can't reach the phone: Remote is off on the
  phone, the phone hasn't been seen since hh:mm, or the relay is down. It
  also lists what's queued.
- The phone shows the same status in Companion & Sync.

**A8 Acceptance.**
- Setup: the phone away from home, on isolating public Wi-Fi with ProtonVPN
  on, and then on cellular.
- In each setting: the phone installs a build offered on the Mac, a playlist
  edit made on the Mac lands, and a track goes both ways.
- Then a week of daily use before phase B starts.
- After that, the plain LAN carrier and the PIN-only pairing are dropped (a
  major version under the link rules).

### Phase B: parity (sent to the phone over the remote link)

**B1 RPC on the live link (M).** Link protocol 2:

| Frame | Shape |
|---|---|
| `call` | `{id, m, p}` |
| `result` | `{id, ok, data \| err}` |
| `event` | `{sub, data}`, plus `cancel {id}` |

The phone keeps a method registry, versioned per method and advertised in
`can`. Large payloads stay on REST, fetched by handle. Existing `cmd`/`ack`
frames become RPC methods.

**B2 Page architecture (M).**
- Split `ui_script.dart` into one module per page plus shared components:
  table, sheet, form-from-manifest, confirm dialog, toast, event stream.
- Confirmation texts come from the phone through RPC, so both sides say the
  same thing.
- Still no JS build toolchain.

**B3 Settings (M).**
- The phone publishes a manifest generated from the settings_kit sections.
  Each entry has: key, type, label, help (the ⓘ text), constraints, confirm
  text, and `phoneOnly` with a reason (Android permission, SAF folder picker,
  VPN consent, notifications).
- Writes are `settings.set {key, value, baseRev}`; a stale `baseRev` is
  refused and the Mac refreshes.
- Secrets are **write-only** from the Mac: it can set or clear them, and
  never reads them back.

**B4 EQ / Punch / DSP (S).** Live sliders, debounced, using the same
validation as the phone.

**B5 Metadata editing (L).**
- The Mac reads from its mirror. `meta.apply {edits[], baseRev}` goes through
  the phone's metadata_service, so the tag writer stays on the phone.
- Conflicts are shown, not overwritten.
- Batch edits, and the workbench audit list.
- MusicBrainz, Qobuz and AI lookups run as RPC calls on the phone (or as Mac
  jobs, in phase C).

**B6 Search & downloads (M).**
- Local search runs on the Mac's mirror, so it's instant.
- Online sources and Soulseek run as RPC calls with streamed result events.
- A download goes into the phone's queue and shows on Transfers.
- Soulseek from the Mac follows the parity rule: going online is allowed, the
  phone enforces the VPN gate, and the phone's loud notification still shows.
  The Mac shows the same banner and every state change. Chat stays on the
  phone in the first cut.

**B7 Stations & random walks (M).**
- The phone runs the walk and returns a trace: seed, each step, the
  candidates and scores, and why each step was chosen. station.dart and
  artist_graph.dart need an explain output for this.
- The Mac draws the path over the artist/genre graph on a canvas. "Play
  this walk" and "Save as playlist" reuse the existing ops.

**B8 Library upkeep (S).** Rescan, remove missing, duplicates, analysis
status. Most of this is RPC wrappers.

**B9 Assistant (later, optional).** Decide after B3–B8. It's
conversational, and the phone's screen may stay the better place for it.

### Phase C: offload as jobs (M)

- Measure first: list the phone jobs over ~10 s on the Pixel.
- Job model: the phone defines a job and its inputs, the Mac runs it, and the
  phone verifies and stores the result. The Mac runs the same Dart through
  `shared.dart`, so results are identical.
- Each job declares its weight: an estimate of the data it moves.
  - Heavy: audio analysis, transcoding.
  - Light: graph build, layout, batch metadata AI.
- Light jobs always run. A heavy job on a metered or relayed path follows the
  "Heavy jobs away from home" setting: *Ask each time* (the default; the
  notice shows the data estimate and the path), *Always*, or *Only on home
  network/USB*. A heavy job that's waiting says so on both sides, and runs
  when the phone is home.

## Not doing

- A Flutter macOS rewrite of the Mac app (it would need Xcode, signing and a
  big refactor to put a remote data layer under the phone widgets).
- Syncing the SQLite file between the devices (already agreed against).
- Home-grown NAT traversal, WebRTC, libp2p, or Soulseek as the transport.
- The Mac dialing the phone. The phone stays the dialer, even though iroh
  could dial either way: it keeps the battery under the phone's control.

## Risks

| Risk | Mitigation |
|---|---|
| Rust in both builds (toolchain, NDK cross-build, reproducible `--release`, licences: iroh is MIT/Apache) | The 0.2 spike measures it, with a pinned toolchain. |
| The Dart binding is ours to maintain | Keep the C surface tiny (about 6 calls). |
| The Mac looks broken when the phone simply isn't reachable | The Mac page names the reason (phone closed, not playing, Stay reachable off) and lists what's queued. |
| Surprise mobile data use | The notice before heavy jobs and transfers, with an estimate and the path. |
| Relay metadata (who talks to whom, when) is visible to the relay operator; content stays E2E | The self-host option (D1). |
| Opening a remote-control surface | Pinned keys, no loopback trust for P2P, the Host/Origin checks on the page kept, and an audit log on the phone of what the Mac changed. |
| Scope creep | Ship per step. Each one gets a CHANGELOG entry, tests, and a Pixel check. |

## Progress (branch `remote/phase-a`)

- **A0 done.** `mai_an_mac/tool/link_check.py` names the path the phone
  uses (USB, Tailscale direct/relayed, hotspot, LAN) and logs it with
  `--watch`. First finding: with the Mac on the Pixel's hotspot,
  Tailscale was relayed through Paris/Frankfurt (~80–100 ms) while the
  hotspot itself answered in ~8–26 ms.
- **A1 built, awaiting the Pixel matrix.** `maian_p2p` (iroh 1.5, Rust)
  is a TCP-over-QUIC tunnel with a five-call C surface (keygen, start,
  status, stop, free; JSON in and out), so REST, WebSocket and transfers
  run over it unchanged. That also covers A3's carrier design.
  - Mac: `P2pHost` serves the enrolled phone's key into a loopback
    listener that is never trusted for being on loopback.
  - Phone: `RemoteLink` enrolls at home (a stopgap until A2's QR code)
    and dials when neither USB nor the LAN answers, while the app is open
    or playing.
  - Measured on the Mac: found by key alone, relay → direct upgrade,
    ~1 ms HTTP round trips, unpaired key refused.
  - Sizes: originally 6.1 MB (Mac dylib) / 8.2 MB (Android .so), growing to
    8.4 MB / 9.5 MB with `panic = "unwind"` and QR. Trimmed with
    `opt-level = "z"`, dropping iroh's `metrics` everywhere and `portmapper`
    on Android: now 6.8 MB (Mac dylib) and 8.2 MB (Android .so).
  - Still to measure on the Pixel: direct vs relayed per network, RTT,
    throughput, idle battery per hour, and whether Android lets iroh list
    interfaces. Without that list it would be relay-only.
  - Rust crates' licences: generated by `maian_p2p/collect_licenses.py` into
    `maian_p2p/THIRD_PARTY_LICENSES.txt`, bundled in the phone app
    (`assets/licenses/maian_p2p_LICENSES.txt`, registered in
    `LicenseRegistry`) and in the Mac app (`Contents/Resources/maian_p2p-LICENSES.txt`).
- **A2 built, awaiting the Pixel check.**
  - The serve gate changes while running (`maian_p2p_set`). While a code
    is shown, keys that aren't paired are let in, but their streams reach
    only a loopback pairing socket that is told the caller's key (`peer
    <id>\n`). The PIN endpoint is never reachable from the internet.
  - Code: `maian://pair?v=1&id=<mac key>&s=<128-bit secret>&n=<name>`,
    5 minutes, single use, withdrawn after 5 wrong secrets. The right
    secret pins the caller's key and returns the token.
  - QR is in `maian_p2p` (the `qrcode` crate draws it, `rqrr` decodes
    camera frames), so the phone uses the `camera` plugin (CameraX) with
    no ML Kit or Play services. APK +1.4 MB.
  - The phone's secret is sealed by an AES-GCM key in Android Keystore
    (`KeyVault.kt`). A plain key from A1 is sealed and wiped on first use.
    A sealed key that won't open (data restored on another device) makes
    a new identity, which re-pairs.
  - Kept for now: enroll over LAN/USB (it auto-pins phones that were
    PIN-paired before A2). The USB fallback for pairing without a camera
    is enroll over the cable, which already works.
  - The Mac's key stays in settings (`companion.db`, next to the pairing
    token, inside `~/Library/Application Support`, which is 0700).
    Keychain would add little for a key the companion must read
    unattended.

- **A4 built, awaiting the Pixel check.**
  - `ReachableService` (foreground, type connectedDevice, no wake lock)
    keeps the app's Flutter engine alive, and starts it with no screen
    when the "Mai An Remote" tile is tapped with the app closed (through
    audio_service's cached engine; again if Android destroys it). The
    app's method channels moved to `AppChannels.kt` so a screenless
    engine can still unseal the key. A tile tap that Android won't let
    start a foreground service falls back to an invisible activity.
  - A restarted engine first calls `maian_p2p_stop_all`: a tunnel left
    by the previous engine would hold the same key.
  - Auto-off in Kotlin (`Reachable.kt`): timer (inexact alarm, so up to a
    few minutes late in Doze), Battery Saver turning on, battery falling
    under the floor. A Saver or low battery already present when turned
    on doesn't count.
  - Quiet while Live: the Mac sends `watch {on}` on the live link when the
    first page opens and 10 s after the last one closes; the phone rests
    its 5 s position ticks meanwhile. No protocol bump (old phones ignore
    the frame, old Macs never send it).
  - Update offers poked while Live go to an "Update ready" notification;
    its tap opens the prompt.
  - Found and fixed on the way: the Mac's page event stream never
    noticed a closed page (a flush to it never completed), so each closed
    page left a stream running. It now owns the socket and sees it close.
  - To measure on the Pixel: whether the tile may start the service
    directly (Android 14+), drain per hour while Live with the screen off,
    and whether the link survives Doze without a wake lock.

- **A5 built, awaiting the Pixel check.**
  - Resume: the Mac answers `Range`/`If-Range` on tracks and app/engine
    APKs (206/416; the ETag is size-mtime for tracks, sha256 for APKs). A
    phone track download that drops keeps a hidden piece
    (`.<name>.<track key>.<etag>.part` in the download folder) and the next
    try fetches only the rest; a changed file starts over. Cancels and
    refusals drop the piece, and pieces a week old are pruned. APKs resume
    from `<apk>.part`, named by version and hash.
  - The cost of a path (`LinkCost`): only over the remote tunnel, relayed
    (iroh's selected path) and/or metered (Android's
    `isActiveNetworkMetered`, which answers for the network under a VPN).
    USB, the LAN and a direct path on Wi-Fi cost nothing and ask nothing.
  - "Heavy jobs away from home" (Companion → Transfers from Mac):
    - *Ask each time* (default): tracks the Mac sends are offered in the
      dialog with "About 120 MB, through a relay, on mobile data." instead
      of downloading on their own; Send to Mac and Offload to Mac ask with
      the size first; the update prompt shows the line.
    - *Always*: as at home.
    - *Only on home network or USB*: tracks from the Mac and automatic
      analysis wait (the Sync screen says how many); anything started by
      hand still asks.
  - The Mac now puts each transfer's `size` (the encode when there is one)
    in the pending list.
  - Art needed nothing: the phone already sends a 512 px JPEG once per
    album.
  - Not done: resuming uploads (Send to Mac, offload audio); an upload that
    drops is sent again whole. The Mac page doesn't show the cost yet (A7
    adds the path there).

- **A6 built, awaiting the Pixel check.**
  - `maian_p2p` takes an optional `"relay"` URL on both sides. With one,
    the endpoint uses that relay alone and none of n0's services: no n0
    relays and no publishing to or lookup in n0's DNS. The phone then
    can't find the Mac by key, so it dials the Mac's id *at* that relay.
    Measured on the Mac with `iroh-relay --dev`: found through the local
    relay, then upgraded to a direct path (~1 ms).
  - Mac: Settings → Remote access shows the relay in use and takes a new
    address. The Mac first checks the relay's `/ping`, so a typo can't cut
    the phone off. A connected phone gets a `p2p {relay}` frame on the
    live link 1.5 s before the Mac restarts its endpoint on the new relay.
    An open pairing code is withdrawn, since it names the old relay.
  - Phone (`companion_p2p_relay`): learns the relay from the pairing code
    (`&r=`), every ping (`p2p.relay`; a Mac from before A6 means n0), the
    enroll reply, and the live frame. A change restarts the tunnel, except
    for a ping over a tunnel that already works.
  - The catch, said on the Mac page: a phone that's away and not
    connected when the relay changes can't be told. It reaches the Mac
    again after connecting at home or over the cable, or scanning a new
    code. The Mac asks before changing in that case.
  - Not done: auth on the relay (iroh-relay's access control); the phone
    shows no relay setting of its own, only what the Mac uses.

- **A7 built, awaiting the Pixel check.**
  - The phone closes its live link with a reason (WebSocket close 1000):
    `background`, `reachable-off:<timer|battery|saver|android|you>`,
    `idle`, `sync-off`, `unpaired`. It waits (≤1 s) for that close to go
    out before stopping the tunnel it may run through. No close frame
    means `lost`. No change to maian_p2p.
  - Mac (`PhoneAway`, settings `phone_away`, kept across restarts,
    cleared when the live link comes back): Overview says why and since
    when, the sidebar and Settings say it in short. While the paired
    phone is away, `P2pHost` checks the relay it would come through
    (`/ping` of the own relay or the home relay; no home relay after
    30 s means none reachable) once a minute while a page is open.
    "Waiting for the phone": tracks (and size), playlist edits, the app
    update. A tunnel client shows as "Remote · direct · 4 ms".
  - Phone (Companion & Sync, under the status line): why the tunnel
    doesn't reach the Mac (refused: pair again; the relay check failed;
    no answer), "Last connected …" (`companion_last_connected`), and
    problem reports waiting. Not set up yet: says to connect at home
    once.
  - Not done: the phone can't know what the Mac holds for it while
    apart (it learns at the next connection).

- **Android crash, USB cable, and away-state fixes (`6e69bc7`, `634a522`, `bc806d0`).**
  - Fixed a ~2 s post-launch crash on Android: `maian_p2p` now builds
    with `panic = "unwind"`, catches panics at every FFI boundary (logged
    to `maian-p2p`), and hands the JVM and `Application` context to iroh
    so it reads the phone's own DNS servers.
  - USB cable: fixed `UsbLink.kt` binding IPv6 `::1` instead of IPv4
    `127.0.0.1` on Android; plugging in the cable now takes over an active
    Wi-Fi or remote session and closes the unused remote tunnel. If the
    phone is locked when plugged in, the Mac retries the accessory switch
    every 15 s and says to unlock the phone.
  - Background/away state: stopped in-flight remote tunnel probes from
    leaking when the phone backgrounds mid-probe, and made the Mac Overview
    switch immediately to the away card when the phone closes instead of
    showing a stale connected banner for 45 s. Verified on Pixel 8.

## Progress (branch `parity/phase-b`)

- **B1 done.** Link protocol 2 (`call`, `result`, `event`, `cancel`) over the
  live WebSocket with backwards compatibility (`minPhoneLink` / `kMinMacLink`
  remain 1):
  - Phone (`mai_an_flutter/lib/sync/rpc.dart`): `RpcRegistry` with versioned
    methods advertised in `hello.can` and dynamic `can` updates, streaming
    `event {sub, data}` (call-scoped and long-lived subscriptions), `cancel`
    and disconnect cleanup, and a bounded JSONL `RemoteAuditLog`
    (`remote_audit.jsonl`, exposed via `audit.list`). Existing `NowShare` and
    `QueueShare` commands migrated to `player.*` and `queue.*` RPC methods
    while keeping legacy `cmd`/`ack` for 3.1.0 Macs.
  - Mac (`mai_an_mac/src/rpc.dart`, `live_link.dart`, `server.dart`,
    `ui_server.dart`): `LiveLink.call` / `cancel` / `events`, `RpcBlobStore`
    on `/api/v1/rpc/blob` (phone-authenticated) and `/api/rpc/blob` (UI
    loopback), `POST /api/rpc/call` and `POST /api/rpc/cancel`, SSE
    forwarding of `event: rpc` on `/api/events`, and transparent RPC/legacy
    dispatch in `nowCommand`.
- **B2 done.** Modular Mac Companion UI with native ES modules (no JS build
  toolchain):
  - Split `ui_script.dart` into `mai_an_mac/src/ui/` (`app.dart`, `state.dart`,
    `rpc.dart`, `core.dart`, `components.dart`, `player.dart`, and one module
    per page under `/js/pages/*.js`), compiled into the Mac binary and served
    by `UiServer` at `/js/*.js`.
  - Shared components in `/js/components.js` + `/js/rpc.js`: modal confirm
    dialog (`confirmPrompt` / `confirmAction`), slide-over sheet (`openSheet`),
    sortable/selectable `dataTable`, `renderManifestForm`, toast tones, and
    multiplexed `createEventStream` (state snapshots + `event: rpc`).
  - Phone exposes canonical confirmation copy via `ui.confirms` RPC
    (`mai_an_flutter/lib/sync/remote_confirms.dart`); Mac UI replaces all
    browser `window.confirm()` calls with modal confirms backed by phone copy.
- **B3 done.** Manifest-driven phone settings over RPC:
  - Phone (`mai_an_flutter/lib/sync/settings_rpc.dart`, wired in `main.dart`):
    `RemoteSettingsService` publishes `settings.manifest` (sections for
    Companion & Sync, Storage & Downloads, Appearance & Navigation, Haptics,
    Accounts & Sources, AI Assistant, Library & Metadata, and Android
    Permissions) and `settings.set {key, value, baseRev}` with monotonic `rev`
    optimistic concurrency (refuses stale `baseRev` with `conflict` + current
    `rev`), strict write-only secrets (never returned in manifest/results or
    audit log), and `phoneOnly` denial with Android reasons.
  - Mac (`mai_an_mac/src/ui/page_settings.dart`, `ui_page.dart`): Settings
    now has **This Mac | Phone** tabs; the Phone tab filters and renders the
    manifest with `renderManifestForm`, refreshes automatically on `conflict`,
    and supports write-only secret Set/Clear.
- **B4 done.** EQ / Dynamism / Punch over RPC:
  - Phone (`mai_an_flutter/lib/sync/dsp_rpc.dart`, wired in `main.dart`):
    `RemoteDspService` exposes `dsp.state`, `dsp.set` (supports debounced live
    `persist: false` drags and persisted commits), `dsp.preset` (apply/save/delete
    custom EQ presets and apply Punch presets), and `dsp.meter_sub` (long-lived
    live Punch meter + Dynamism boost event stream), reusing the exact ranges,
    reserved preset names, Dynamism feature-coverage check, and crossover gap
    rules of `audio_dsp.dart`, `punch_section.dart`, and `player/punch.dart`.
  - Mac (`mai_an_mac/src/ui/page_audio.dart`, `ui_page.dart`, `player.dart`):
    New **Audio & DSP** page (and mini-player EQ button) with interactive smooth
    SVG EQ curve, debounced 10-band sliders, system/custom preset management
    (with phone-sourced `dsp.delete_preset` confirm), Dynamism controls, and
    Punch live meter + grouped linear/log sliders.
- **B5 done.** Track tag editing & Metadata Workbench over RPC:
  - Phone (`mai_an_flutter/lib/sync/metadata_rpc.dart`, `data/scan_writes.dart`,
    `data/library_repository.dart`, wired in `main.dart`): `RemoteMetadataService`
    exposes `meta.track_tags`, `meta.apply` (writes FLAC/MP3/M4A tags via
    `tagFile`, supports cover art via B1's `/api/v1/rpc/blob` handle store,
    updates `library.db` in place, checks `baseRev` and per-track `expected`
    fields so conflicts are reported instead of overwritten), `meta.workbench`,
    `meta.artist_action` (single & batch genre/country edits, audit fixes,
    accept/looks-right/reject, merge/separate, MB candidate apply),
    `meta.lookup` (MusicBrainz, Qobuz, AI), and cancellable streamed
    `meta.sync` / `meta.research`.
  - Mac (`mai_an_mac/src/ui/page_metadata.dart`, `page_library.dart`,
    `ui_page.dart`): Library row menu & multi-select bar open a slide-over
    Track Tag Editor sheet (with cover art upload, phone confirm copy, and
    conflict display); new **Metadata** page exposes the full artist workbench,
    audit queue, batch genre/country sheet, online lookups, and streamed
    Sync/Research progress with cancel.
- **B6 done.** Search, online downloads, and Soulseek parity over RPC:
  - Phone (`mai_an_flutter/lib/sync/search_rpc.dart`, wired in `main.dart`):
    `RemoteSearchService` exposes streamed, cancellable `search.online`
    (Qobuz/Deezer), `search.album_tracks`, `search.artist_albums`,
    `downloads.state` / `downloads.enqueue` / `downloads.action` /
    `downloads.subscribe` (pushing live DownloadQueue + Soulseek updates), and
    `soulseek.state` / `soulseek.connect` / `soulseek.disconnect` /
    streamed cancellable `soulseek.search` / `soulseek.download` /
    `soulseek.transfer_action`. All Soulseek sessions go through
    `SoulseekSession.goOnline()` so the phone enforces the VPN gate and keeps
    its foreground notification.
  - Mac (`mai_an_mac/src/ui/page_search.dart`, `page_transfers.dart`,
    `ui_page.dart`): New **Search** page with Local (instant mirror), Qobuz,
    Deezer, and Soulseek tabs (with phone-sourced `soulseek.connect` confirm,
    live VPN/status banner, lossless/free-slot filters, and folder/file
    downloads); **Transfers** gains a live-subscribed **Phone downloads** card
    for Qobuz, Deezer, and Soulseek transfers.
- **B7 done.** Stations & explained random walks over RPC:
  - Phone (`mai_an_flutter/lib/stations/artist_graph.dart`, `station.dart`,
    `sync/stations_rpc.dart`, wired in `main.dart`): Added `takeExplained` and
    `walkExplained` (bit-for-bit identical track selection to `take`) returning
    the seed, each step's candidates, affinity/segue/total scores, why chosen,
    and a 2D PCA artist/genre neighborhood subgraph via `stations.status` and
    `stations.walk`.
  - Mac (`mai_an_mac/src/ui/page_stations.dart`, `page_library.dart`,
    `ui_page.dart`): New **Stations** page (and "Explore station walk…" in
    Library row menus) with interactive HiDPI `<canvas>` graph visualization,
    hover/click step inspection with candidate score breakdown, steer-away
    reject support, **Play this walk**, and **Save as playlist**.
- **B8 done.** Library upkeep over RPC:
  - Phone (`mai_an_flutter/lib/sync/upkeep_rpc.dart`, `remote_confirms.dart`,
    wired in `main.dart`): `RemoteUpkeepService` exposes `library.status`,
    streamed `library.rescan`, `library.missing` / `library.remove_missing`,
    `library.duplicates` (ranks lossless / higher-bitrate copy as recommended
    keep) / `library.delete_tracks`, streamed cancellable `library.analyse`
    (`missing` or `rebuild_all`), and `library.rebuild_graph`.
  - Mac (`mai_an_mac/src/ui/page_phone.dart`, `ui_page.dart`): **Phone health**
    adds a **Library upkeep** card with live acoustic index progress bar,
    rescan, missing-files review sheet, duplicates cleanup sheet, on-phone
    analysis / rebuild with cancel, and similarity graph rebuild, all using
    phone-sourced confirmation dialogs.
- **B9 done.** Jarvis assistant over RPC:
  - Phone (`mai_an_flutter/lib/sync/assistant_rpc.dart`, `assistant_controller.dart`,
    wired in `main.dart`): `RemoteAssistantService` exposes `assistant.state`,
    streamed `assistant.send` (live `LiveTurn` tool steps + token drafts, quiet
    TTS by default unless `speak: true`), long-lived `assistant.subscribe`,
    `assistant.clear`, and `assistant.set_tts` without exposing API keys.
  - Mac (`mai_an_mac/src/ui/page_assistant.dart`, `ui_page.dart`, `ui/app.dart`):
    new **Jarvis** page with live synced thread, streamed tool checklist &
    drafts, safe DOM markdown formatting, quick prompt chips, clickable option
    chips, clear history, and phone voice-reply toggle.

## Decisions (2026-12-02)

- **D1 Relays:** both are supported. The default is n0's public relays, and a
  self-hosted `iroh-relay` is an optional setting.
- **D2 Reachability:** the Quick Settings tile is the switch, with auto-off
  defaults of 1 h and 15% battery, changeable in settings. Check-in mode is
  deferred: not in phase A, to be revisited after A8.
- **D3 Order:** remote first (phase A), then parity, then offload.
- **D4 Pairing:** a QR code. iroh does the encryption; we write no crypto of
  our own. If the camera can't be used, the USB cable pairs instead
  (physical trust, as today).
- **D5 Topology:** one phone ↔ one Mac. Pairing a new Mac replaces the old
  one on both sides.
