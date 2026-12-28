# Friends: features between households, without sending music (plan)

Status: revised 2026-12-16 after review; all questions settled
2026-12-17 (the user accepted every recommendation, see section 11).
Building **5.3.0** on `friends/5.3`, cut from `master` at 5.2.2 (a
feature set, so a minor release; see [RELEASING.md](RELEASING.md)).
F0–F7 are in scope; F8 (Worker mailbox) is not built (Q2).

## Contents

1. Why
2. The rule: no audio leaves the household
3. Words
4. What exists that this builds on
5. How friends reach each other
6. Where friend data lives
7. Which roles do what
8. Features
9. Stages
10. Risks
11. Open questions
12. Testing with two households

## 1. Why

The household is mostly done: one catalogue, files per device, a server,
a graph of the household, a link that follows the network. Strengthening
it further has diminishing returns. The next interesting step is **other
people**: friends who run Mai An too.

The obvious version is to share a server or stream songs to friends. That
version is not legal (section 2). This plan keeps the parts that are fun
(shared playlists, listening along, sending a song, a party queue, comparing
taste) and drops the one thing that isn't allowed: moving audio between
households.

## 2. The rule: no audio leaves the household

**Friends share taste, timing and control. Never audio, never files,
never accounts.** Each person plays from their own sources: their own
library, their own streaming account, or a search they start themselves.

Why (general understanding, not legal advice):

- Buying a FLAC gives a licence to listen, not to redistribute. Sending it
  or streaming it to someone outside your own private circle is
  distribution, whatever the transport.
- Spotify and similar services are not covered by a "radio" licence. They
  hold negotiated contracts with labels (recordings) and with publishers
  and collecting societies (songs), and they pay per stream.
- Radio and webcasting use *statutory* licences (e.g. SoundExchange in the
  US) that apply only to **non-interactive** streams: no on-demand plays,
  caps per artist, no published playlists in advance. They vary by country.
  Even if registering were on the table, it wouldn't cover what friends
  would want.
- Within one household the private-copy exceptions that many countries have
  are the defensible boundary. A household is one person's own devices, never
  several people: a copy for somebody else, even at home, can count as
  redistribution.

What this means in practice:

| Allowed between friends | Never between friends |
|---|---|
| Song identities (title, artist, album, ISRC, MusicBrainz ids, match key, duration) | Audio files, whole or in part |
| Playlists as lists of identities | Streams, previews served from a library |
| Playback position and timing (listening along) | Streaming credentials (Qobuz, Deezer) |
| Commands to *your* player from guests in the room | Soulseek sessions, the VPN, the household API |
| Analysis results (acoustic vectors, Chromaprint fingerprints, used only to match) | Cover art images (each side fetches its own by id) |
| Your own work: EQ/Punch presets, smart-playlist rules, walk seeds, notes | Lyrics text (send line references; each side fetches from LRCLIB) |
| | File paths, device names, storage details, file formats per device |

Fingerprints are fine to exchange for matching: AcoustID does the same in
public.

## 3. Words

- **Device**: one install (phone, Companion, server).
- **Household**: the devices that share one catalogue (as today). One
  truth, shared credentials, files move freely.
- **Friend**: another household. Separate catalogue, separate truth.
  Everything a friend may see or do is a **grant** (an explicit
  permission).
- **Friend identity key**: one signing key per household (ed25519). It
  says "this is household X". It is *not* an iroh key and is never used
  to run an endpoint. Not to be confused with the 5.2 household key that
  seals logins.
- **Device friend key**: one iroh key per device, used only for the friend
  endpoint. Separate from the device's tunnel key, so friends never learn
  the keys used inside the household.
- **Roster**: the list of device friend keys that may speak for a
  household, signed with its friend identity key.
- **Shelf**: what a household shows its friends (see Q1).
- **Guest**: a person in the room for a party queue. Their access is
  temporary and doesn't need a friendship.

UI word: **Friends** (Network page gets a Friends lens; Settings gets a
Friends section).

## 4. What exists that this builds on

| Piece | Where | Use here |
|---|---|---|
| iroh endpoint, dial by key, relays (n0 or self-hosted), path events | `maian_p2p/src/tunnel.rs`, `paths.rs` | Friend link transport. Only metadata is sent, so relayed paths are fine |
| A key per device, pairing by QR / PIN | 5.0 C.1–C.2, `mai_an_mac/src/device_keys.dart`, `peers.dart` | Model for device friend keys and adding a friend by QR |
| Device records synced to every member | `mai_an_core/lib/src/household.dart` | Friends list kept the same way (household-wide) |
| Sealed household cells (5.2 F11 logins) | catalogue, household key | How the friend identity key is synced: sealed, paired devices only, never in backups |
| Sync engine: hybrid clock, log, newest wins | 4.5, `mai_an_core/lib/src/sync.dart` | Shared playlists, reusing the engine on a scoped set of entities (with the checks in F3) |
| Song identity: `isrc`, `mb_recording`, `match_key`, Chromaprint | `catalogue.dart`, `schema.dart`, `fingerprint.dart` | Matching a friend's song to your own library |
| Song graph, acoustic geometry, seed walks | `song_graph.dart`, `acoustic_geometry.dart` | Taste overlap and friend-seeded walks |
| Wake gateway (Cloudflare Worker + FCM) | `wake_gateway/` | Could hold an encrypted mailbox (Q2). Never wakes a phone for a friend (Q5) |
| Network graph and lenses | `network_graph.dart`, Companion `ui/net_graph.dart`, phone `network/household_graph.dart` | Friends lens |
| Companion HTTP UI server | `mai_an_mac/src/ui_server.dart` | Party queue guest page (F5) |

## 5. How friends reach each other

### Identity: a signed roster, not a shared iroh key

A friend is a household, not a device. But an iroh key *is* an endpoint's
address, so one key can't run on several devices at once: n0's relays keep
one connection per key (the devices would knock each other off), and n0
DNS keeps one address record per key (friends would reach whichever
device published last). So:

- Each household has one **friend identity key** (ed25519, signing only).
  It is synced to the household's paired devices as a sealed cell, the
  way 5.2 logins are, and never goes into backups.
- Each device that takes part (phone, Companion, server) has its own
  **device friend key** and runs a friend endpoint with it.
- The household publishes a **roster**:
  `{identity public key, household name, version, issued_at, devices:
  [{device friend key, role, relay URL if self-hosted}]}`, signed with the
  identity key. Any device can re-sign it, since each holds the identity
  key.
- Friends keep the latest roster per friend and accept a new one only if it
  has a higher version and a valid signature from the same identity key.
- **Dialing a friend:** try the roster's devices, always-on roles first
  (server, then Companion, then phone). On connect, the dialed device's key
  must be on the roster.
- **Being dialed:** the caller's key must be on that friend's stored
  roster. An unknown key from a known friend may present a newer signed
  roster in its first message; anything else is refused.
- **Removing a household member** drops their device from the roster,
  bumps the version and pushes it to every friend. No re-adding needed.
  A removed member still knows the identity key, though, so removal also
  offers **rotate the identity key**: a new key, announced to friends in a
  statement signed by the old one.
- **Losing every device** loses the identity key (by design it isn't
  backed up). Friends then have to add the household again. Accepted.

Should the friend endpoint be a second iroh endpoint, or the existing one
with a second ALPN? Recommendation: **a second endpoint with the device
friend key**, so friends never see the tunnel key. Built that way in F0
(`maian_p2p/src/friends.rs`). The cost: one more UDP socket and one more
relay connection per running device, which is a small keep-alive while idle.
Friend connections open only when there is something to send and are
cached after. The endpoint starts only once the household has at least one
friend, or while the add window is open, so a household without friends
pays nothing. Battery and data on the Pixel are still to be measured in F1,
with the Friends page running for a day.

### A separate protocol

Friend traffic uses its own ALPN (`maian/friends/1`) and its own small
handler with an allowlist of messages. It never reaches the household HTTP
API or the tunnel (`maian/tunnel/1`). This is the main security line of
the plan.

- The friend endpoint advertises only `maian/friends/1`. The tunnel
  endpoint never advertises it.
- A friend key presented on the tunnel is refused, **including while
  pairing is open**: today the tunnel lets unpaired keys in for a while
  during pairing (`tunnel.rs`, `serve`). Adding a friend must never open
  that gate. It uses its own accept flow on the friend endpoint. Built in
  F0: the tunnel gate takes a `deny` list, which beats both `allow` and
  pairing; F1 fills it with every friend device key the household holds.
- **Version handshake.** The first message from each side carries its
  friend protocol version and a list of capabilities (`song_card`,
  `shared_playlist`, `now_playing`, …). A side only sends what the other
  listed. Unknown message types are ignored and logged, never fatal. The
  friend protocol is versioned separately from the household link
  protocol.
- **Limits per friend:** message size cap, rate limit, and a cap on
  messages held for delivery. Over the limit: drop and log, and show it in
  that friend's details.

### Privacy of addresses

A direct iroh path shows each side the other's public IP, so a friend
could learn your home IP. **Relay only** keeps friend connections on the
relay (Q10). It is one setting for the whole household, on by default,
not one per friend: iroh 1.5 can only drop direct paths for a whole
endpoint (`clear_ip_transports`), not for one connection. Switching it
restarts the friend endpoint. Only metadata crosses
the friend link, so the speed cost doesn't matter, apart from slightly
looser timing for listening along.

### Adding a friend

Create a household-synced, revocable invitation (`friend_invite` cell) and
share it as a QR code or 4-field `maian://friend?v=1&t=<32 hex>&d=<key>&r=<roster>`
link (kept backward-compatible with older 5.3 / iPhone b44 clients):

- **Lifetime & scope:** 7 days by default (user-selectable 1 day, 7 days, or
  until turned off), one accepted person per link with a hard cap of 3
  distinct requesting households (idempotent retries by the same household
  do not consume extra cap), optional label, and instant household-wide
  revocation or regeneration from any device.
- **Verification without secrets at rest:** `friend_invite` stores
  `SHA-256(token)` so any device in the household (including a server without
  the household key) verifies incoming `add_request`s, while the raw token is
  sealed under the household key (AES-GCM) only so phones and Companions can
  re-display the QR/link. Uses are recorded in grow-only `friend_invite_use`
  cells so concurrent arrivals merge without lost counts.
- **Whole-roster dialing & stranger budget:** `d` names the preferred device
  (preferring an always-on capable server or Companion, then the inviting
  device); the requester dials `d` first and staggered-races the rest of the
  signed roster so an always-on Companion answers while phones sleep. In Rust
  (`maian_p2p`), the open gate enforces a stranger budget (at most 8
  concurrent non-admitted connections, 30 s stranger TTL, 20 stranger
  requests/minute globally) so existing friends are never starved.
- **Approval & safety code:** both sides display an optional, always-visible
  six-word safety code derived symmetrically from `SHA-256(min(idA,idB),
  max(idA,idB))`, and approval shows which invite label was used (warning if
  more than one household used the link). Either side can remove the other at
  any time, deleting everything held for them without telling the removed
  household. Legacy 24-hex in-memory add windows remain accepted for one
  release for mixed-version households.

#### Async pending handshakes & mutual rendezvous (P2)

- **Async pending outbox:** Sending an invite link writes a `pendingOut`
  friend record (with `FriendAskState` delivery metadata) and a durable
  `add_request` cell in the household outbox before dialing. If the inviter
  is offline or returns a retryable refusal (`unknown_token`, `busy`,
  `rate_limited`), the request stays queued and any device in the requesting
  household (phone on foreground backoff `15s → 30s → 1m → 2m → 5m`,
  network change, or always-on Companion after household sync) retries
  automatically until delivered or expired (invite expiry or 30-day default).
  Final refusals (`revoked`, `expired`, `used`, `not_open` from `d`, `self`,
  `bad_roster`) stop retries and surface an actionable failure state.
- **Withdrawal (`add_cancel`):** Cancelling an outgoing pending request drops
  the queued `add_request`, sends best-effort `add_cancel` so the inviter
  clears their `pendingIn` tile when reachable, and deletes the local record.
- **Mutual-link rendezvous:** If household B opens A's invite while A's
  request is already `pendingIn` (or both households open each other's links
  while offline and their `add_request`s cross on the wire), both sides
  promote straight to `friend`, clear pending `ask` state and waiting
  `add_request`s, and exchange `add_accept` without duplicate entries.
- **Invitation-only devices (`invitationsOnly`):** Devices such as iPhone
  builds scoped to invitations deliver handshake types only
  (`FriendType.handshake`: `add_request`, `add_accept`, `add_cancel`) so
  async pending adds and accepts finish reliably while feature traffic stays
  held for full household devices.

### Discovery

By key through iroh (n0 DNS, or the relay URL from the roster). No
directory, no search for people, no contact upload.

### When friends aren't online at the same time

Messages are small (a playlist change, a "sent you a song" card). Delivery
order of preference:

1. Direct, when both are online.
2. Held and retried by any device in the sending household until delivered.
   A household with a server or an always-on Companion delivers within
   minutes of the friend coming online. Their roster lists those devices
   first, so friends reach them first too.
3. Optional mailbox (Q2): end-to-end encrypted blobs in the existing
   Worker, with a size limit, deleted after pickup or after N days.

## 6. Where friend data lives

- **Own tables**, not catalogue entities: `friend` (identity key, name,
  roster, grants), `friend_settings` (relay only), `friend_message` (inbox and outbox),
  `friend_share` (which playlist is shared with whom, read-only or
  editable), `friend_invite` (token hash, sealed token, expiry, cap, label,
  state) and `friend_invite_use` (grow-only per-requester use set).
- These sync **inside the household** as household-only entity types, so
  every device knows the same friends. They are never sent over the friend
  link.
- The friend link has its own exchange. For shared playlists it reads and
  writes only the shared playlist's entities, after the grant checks in F3.
  Nothing from the catalogue can reach a friend by accident.
- Removing a friend deletes their rows on every household device (the
  removal syncs like any delete).

## 7. Which roles do what

The server never plays (5.0 D2), and the Companion role is the one that
plays and downloads on a computer.

| Feature | Phone | Companion | Server |
|---|---|---|---|
| Friend endpoint, roster, held messages | yes | yes | yes (best place for held messages) |
| Add / remove friends, grants | yes | yes (Mac parity) | via the Companion's page |
| Send a song / inbox | yes | yes | holds and relays only |
| Shared playlists | yes | yes | stores and relays |
| Now playing / listening along | yes | yes | no (doesn't play) |
| Party host | yes | yes | no (doesn't play) |
| "Find this" | yes | yes | no (never searches) |

## 8. Features

### Send a song

A card with a song's identity, an optional note, and optionally a start
time ("listen from 1:42"). The receiver sees it in an inbox:
- **matched**: it's in their library, or on one of their devices. Play.
- **probably matched**: a weaker match (section 9, F0). Play, with a small
  "probably" mark and a way to say "not this one".
- **not matched**: grey, with **Find this**, which opens their own Search
  prefilled. One song at a time (Q3).

Cover art on the card comes from the receiver's own copy, or from Cover Art
Archive by MusicBrainz release id. No id and no copy means no art.

### Shared playlists

A playlist owned by one household and shared with chosen friends, read-only
or editable. It syncs as identities only, through the existing engine on a
scoped entity set (no `iroh-docs` needed; Q8). Each side resolves every
entry against its own library and shows the rest grey with **Find this**.
Smart playlists share their *rules*, which each side evaluates on its own
library.

Between households "newest wins" needs guards (F3):
- a friend's timestamp more than 5 minutes ahead of the receiver's clock is
  clamped to the receiver's now, so a fast clock can't always win;
- every incoming change is checked against the editable grant and the set
  of playlists shared with that friend; anything else is dropped and
  logged;
- a friend may change only entries, order and title, never the owner or
  the share list.

When the owner stops sharing, or removes the friend, the friend keeps a
copy marked **No longer shared**. They can keep it as their own playlist
or delete it (Q12).

### Now playing and listening along

- **Now playing**: friends with the grant see what you're playing (song
  identity only; no device name). Off by default, per friend.
- **Listen along**: one side leads, chosen by a grant. The followers get
  the track, its position and the leader's play clock, and play their own
  copy in step. Seek, pause and skip follow the leader. Nothing but timing
  crosses the link. Several followers are fine; the leader can hand over.
- **Clock offset.** The 4.5 hybrid clock orders edits; it doesn't measure
  the offset between two devices' clocks. Listening along measures it: an
  NTP-style ping exchange over the friend link (several samples, keep the
  ones with the lowest round trip, offset = their median), repeated every
  30 s. If a follower drifts by more than about 150 ms, it corrects with a
  small seek.
- **Different masters.** A FLAC and a Qobuz stream of the same song can
  start hundreds of ms apart (leading silence, a different edition). F4
  starts both at the same position and accepts that. Aligning by
  fingerprint offset is a later improvement (F4b), not part of F4.
- A track the follower doesn't have follows Q7.

### Party queue

Guests in the same room scan a QR code from the host's phone or Companion.
Most guests won't have Mai An, so the guest side is a **web page served by
the host on the LAN**, with a token in the QR code that expires after the
party or after N hours. The Companion already has an HTTP UI server; the
phone needs a small LAN server for this page (check what exists first).

Guests can browse the host's library *as a list*, add to the queue, and
vote to skip, if the host allows it. Everything plays on the host's player
in the room; no file or stream goes to a guest. The page shows no cover
art served from the library (it uses Cover Art Archive by id, or none).
Remote guests are not part of F5 (Q11). This doesn't need a friendship, so
it can be built early (F5 depends only on F0's allowlist approach, not on
friends).

### Taste

- **Overlap**: how much of your libraries and listening match, by artist,
  album and song, from identities on the shelf.
- **Walk a friend's taste**: Auto-Play seeds a walk from a friend's
  playlist or shelf, using their acoustic vectors, and plays only what
  *you* have (missing songs shown as suggestions, never fetched
  automatically).
- **Circle stats**: shared top artists or a yearly round-up, from counts
  only.

### Sharing your own work

EQ and Punch presets, smart-playlist rules, walk seeds and listening notes.
These are your own creations, so they can be sent freely.

## 9. Stages

| Stage | What | Depends on | Needs answers to |
|---|---|---|---|
| **F0** | Groundwork. Friend identity key (sealed cell, synced like logins); device friend keys; signed roster (make, verify, version, rotate); friend endpoint with `maian/friends/1` only, allowlist handler, version + capability handshake, per-friend limits; tunnel refuses friend keys, also while pairing is open; core `matchForeign(identity)` → own song / device copy / none, with **exact / probable** confidence (ISRC → MusicBrainz → match key + duration → fingerprint, fingerprints only on request); tables from section 6; tests that no file, stream, credential or Soulseek request can be made over the friend protocol; measure the cost of a second endpoint and note it in section 5 | — | Q6 |
| **F1** | Friends: add by QR / link, accept, rename, remove (deletes everything held, syncs to the household); roster push on member removal, offer of identity rotation; grants per friend with a "what X can see" summary; Relay only for the household; Friends section in Settings (Companion page + phone); Friends lens on the Network graph | F0 | Q1, Q10 |
| **F2** | Send a song: card, note, start time; inbox on phone and Companion; matched / probably / grey + Find this; delivery direct or held and retried by the household (always-on devices first) | F1 | Q3, Q5 |
| **F3** | Shared playlists: share with chosen friends, read-only or editable; scoped sync over the friend link with clock clamp, grant and scope checks; local resolution and grey entries; smart playlists as rules; No longer shared copies | F1 | Q8, Q12 |
| **F4** | Now playing (per-friend grant, off by default) and listening along (leader grant, ping-based clock offset, drift correction, hand-over, Q7 for missing tracks) | F1 | Q7 |
| **F4b** | Listening along: align different masters by fingerprint offset | F4 | — |
| **F5** | Party queue: LAN guest page, QR token with expiry, list browse, queue, skip votes, host controls; phone LAN server if none exists | F0 | Q9, Q11 |
| **F6** | Taste: overlap, friend-seeded walks, circle stats | F3 | — |
| **F7** | Sharing presets and rules | F1 | — |
| **F8** | Mailbox (only if Q2 says so): encrypted blobs in the Worker, only friends' keys write, size and time limits | F2 | Q2 |

Suggested order: F0 → F1 → F2 → F3 → F4, with F5 slotted in whenever a
quick visible win is wanted.

Each stage gets the usual: tests in core and on the Companion, a two-
household test (section 12), a Pixel check, and a CHANGELOG entry under
`[Unreleased]`. Follow [RELEASING.md](RELEASING.md): no version bump or
release until the user says 5.3 is ready, but the phone's `+N` build
number goes up for every APK put on the Pixel.

**Shared code.** New code goes in new files (`mai_an_core/lib/src/friends/`,
`mai_an_flutter/lib/friends/`, `mai_an_mac/src/friends/`), with small hooks
in shared files. Adding an endpoint or ALPN to `maian_p2p` touches the Rust
crate: tell the iOS developer before changing `Cargo.toml` or `build.sh`.
The app ships for Android and Mac only, but don't delete iOS code.

## 10. Risks

- **The friend protocol leaking household access.** This is the biggest
  risk. Mitigation: separate endpoint and ALPN, an allowlist, no route to
  the HTTP API, the tunnel refusing friend keys even while pairing, and
  tests that try file, stream, credential and Soulseek requests and expect
  refusals.
- **A shared iroh key across devices.** Doesn't work (section 5). The
  roster design replaces it; don't reintroduce a shared endpoint key to
  save work.
- **"Find this" turning into bulk copying.** A friend's shelf plus a "get
  every missing song" button would amount to redistribution with extra
  steps. Mitigation: one song at a time, always through the user's own
  Search (Q3).
- **Privacy.** A shelf reveals taste, now playing reveals presence, and a
  direct path reveals the home IP. Mitigation: everything off by default,
  set per friend, a visible "what X can see" summary, and Relay only
  (on by default, for the whole household).
- **A removed household member.** They know the identity key. Mitigation:
  the roster drops their devices at once; rotating the identity key is
  offered on removal.
- **A friend's clock or edits winning shared playlists.** Mitigation: the
  clamp, grant and scope checks in F3.
- **Long-lived open invite gate and leaked links (P1).** Mitigation: Rust
  stranger budget (8 concurrent non-admitted connections, 30 s TTL, 20/min
  global cap — admitted friends are never starved), SHA-256 token verification
  before writes, one accepted person per link with a 3-request cap, optional
  label + multi-use warning, always-visible safety code, and household-wide
  revoke/regenerate.
- **Floods and malformed messages.** Mitigation: per-friend limits and
  fuzz tests of the friend message decoder in F0.
- **Listening along drift** on relayed paths. Mitigation: the ping-based
  offset plus periodic correction. Delay only affects the start, not the
  stream, because each side plays locally.
- **Mailbox cost and abuse** (F8). Mitigation: only friends' keys can write,
  with size limits and expiry; or no mailbox (Q2).

## 11. Questions (settled 2026-12-17)

All twelve were settled by accepting the recommendation; the column below
is now the decision (D1–D12 = Q1–Q12). Consequences worth writing down:

- **D2**: no Worker mailbox, so F8 is not built. Held messages live in the
  household's own `friend_message` cells and any device retries them.
- **The server and the identity key.** The identity key is a sealed cell,
  and the server can't open sealed cells (5.2 D13). So the server can't
  sign rosters; a phone or Companion re-signs when the roster changes.
  Messages aren't signed one by one: iroh authenticates the sending
  device's key, and that key must be on the household's signed roster.
  So the server can still run a friend endpoint and send, hold and
  receive messages for the household. That matches section 7.

| # | Question | Decision |
|---|---|---|
| Q1 | What does a friend see of my library by default? Nothing / playlists I pick / the whole list of songs | **Playlists I pick**, with the whole list as an opt-in per friend |
| Q2 | Mailbox for when friends are never online together: none / own always-on devices only / encrypted blobs in the Worker | **Own devices first** (no new service). A household with a server or an always-on Companion already covers it; add the Worker mailbox only if delivery proves slow in practice |
| Q3 | Does "Find this" include Soulseek, and may it act on several songs at once? | **Same sources as normal Search, one song at a time**; no bulk "get all missing" from a friend |
| Q4 | Version and branch | **5.3.0** on `friends/5.3`, cut from `master` after 5.2.2 |
| Q5 | May a friend's action ever wake my phone (FCM)? | **No.** Friend traffic waits for the phone to be online, or goes to a household computer |
| Q6 | Friendship per household or per device? | **Per household**: one friend identity key and a signed roster of device keys (section 5) |
| Q7 | Listening along when the follower lacks the track: skip / pause until the next one they have / show "find this" and stay silent | **Skip to the next one they have**, and show the missed song as a card afterwards |
| Q8 | Shared playlists: reuse our sync engine or add `iroh-docs` | **Reuse our engine** (no new Rust dependency, one way of syncing), with the F3 guards |
| Q9 | Is the party queue its own feature (it works without friends)? | **Yes**, it can ship before the rest |
| Q10 | Relay only for friends: off by default, or on by default? | **On by default**, for the whole household (iroh can't do it per connection); switching it off allows direct paths for tighter listening along |
| Q11 | Party guests from outside the room (remote)? | **No**, LAN only. Remote control by people who aren't present invites abuse and isn't a party |
| Q12 | When a playlist stops being shared, does the friend keep a copy? | **Yes**, marked No longer shared, to keep or delete |
| P1-D1 | Default persistent invite lifetime | **7 days**, with options **1 day / 7 days / until turned off** |
| P1-D2 | Invite scope and request cap | **One accepted person per link**, hard cap of **3** distinct requesting households (idempotent retries don't consume cap) |
| P1-D3 | Safety code at preview & approval | **Optional, always visible** (six-word symmetric code from both household identities) |

## 12. Testing with two households

Every stage after F0 needs two households. Three levels:

1. **Core tests**: two in-memory households (own catalogues, identity
   keys, rosters) joined by a loopback friend link. Most behaviour is
   tested here: handshake, refusals, roster updates, playlist guards,
   delivery retries.
2. **Two Companions on one Mac**: a second Companion with its own data
   folder and its own household, for real iroh connections and the
   Companion's UI. Add a script for it under `mai_an_mac/tool/` in F1.
3. **Devices**: the Pixel against the second household, and before
   release a real second household (a second phone and person) for
   listening along and the party queue. Ask the user when this is
   needed; it's the slowest part of each stage.
