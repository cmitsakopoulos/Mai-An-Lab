# Friends: features between households, without sending music (plan)

Status: draft, 2026-12-14. Nothing built. Not tied to a version yet (a
feature set, so a minor release when it ships; see [RELEASING.md](RELEASING.md)).

## Contents

1. Why
2. The rule: no audio leaves the household
3. Words
4. What exists that this builds on
5. How friends reach each other
6. Features
7. Stages
8. Risks
9. Open questions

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
- Within one household (your own devices, your family) the private-copy
  exceptions that many countries have are the defensible boundary. That
  boundary is the household as it exists today.

What this means in practice:

| Allowed between friends | Never between friends |
|---|---|
| Song identities (title, artist, album, ISRC, MusicBrainz ids, match key, duration) | Audio files, whole or in part |
| Playlists as lists of identities | Streams, previews served from a library |
| Playback position and timing (listening along) | Streaming credentials (Qobuz, Deezer) |
| Commands to *your* player from guests in the room | Soulseek sessions, the VPN, the household API |
| Analysis results (acoustic vectors, Chromaprint fingerprints, used only to match) | Cover art images (each side fetches its own by id) |
| Your own work: EQ/Punch presets, smart-playlist rules, walk seeds, notes | Lyrics text (send line references; each side fetches from LRCLIB) |

Fingerprints are fine to exchange for matching: AcoustID does the same in
public.

## 3. Words

- **Device**: one install (phone, Companion, server).
- **Household**: the devices that share one catalogue (as today). One
  truth, shared credentials, files move freely.
- **Friend**: another household. Separate catalogue, separate truth.
  Everything a friend may see or do is a **grant** (an explicit
  permission).
- **Shelf**: what a household shows its friends (see Q1).
- **Guest**: a person in the room for a party queue. Their access is
  temporary and doesn't need a friendship.

UI word: **Friends** (Network page gets a Friends lens; Settings gets a
Friends section).

## 4. What exists that this builds on

| Piece | Where | Use here |
|---|---|---|
| iroh endpoint, dial by key, relays (n0 or self-hosted), path events | `maian_p2p/src/tunnel.rs`, `paths.rs` | Friend link transport. Only metadata is sent, so relayed paths are fine |
| A key per device, pairing by QR / PIN | 5.0 C.1–C.2, `device_keys.dart`, `peers.dart` | Model for friend keys and adding a friend by QR |
| Device records synced to every member | `mai_an_core/lib/src/household.dart` | Friends list kept the same way (household-wide) |
| Sync engine: hybrid clock, log, newest wins | 4.5, `mai_an_core/lib/src/sync.dart` | Shared playlists, reusing the engine on a scoped set of entities |
| Song identity: `isrc`, `mb_recording`, `match_key`, Chromaprint | `catalogue.dart`, `schema.dart`, `fingerprint.dart` | Matching a friend's song to your own library |
| Song graph, acoustic geometry, seed walks | `song_graph.dart`, `acoustic_geometry.dart` | Taste overlap and friend-seeded walks |
| Wake gateway (Cloudflare Worker + FCM) | `wake_gateway/` | Could hold an encrypted mailbox (Q2). Never wakes a phone for a friend (Q5) |
| Network graph and lenses | `network_graph.dart`, Companion `net_graph.dart`, phone `household_graph.dart` | Friends lens |

## 5. How friends reach each other

**Identity.** A friend is a household, not a device. Each household gets
one **friend key** (an iroh secret key). It is synced to the household's
devices the way credentials are (encrypted, paired devices only, never in
backups). Any device in the household can speak for it. Friends dial the
key, so rotating IPs, VPNs and moving between networks don't matter. If a
household member is removed, the friend key is not rotated automatically
(friends would have to re-add); see risks.

**A separate protocol.** Friend traffic uses its own ALPN
(`maian/friends/1`) and its own small handler with an allowlist of
messages. It never reaches the household HTTP API or the tunnel
(`maian/tunnel/1`). A friend key presented on the tunnel ALPN is refused.
This is the main security line of the plan.

**Adding a friend.** Show a QR code or share a link (friend key + relay URL
if self-hosted + household name). Scanning it sends a request, and the other
side accepts. Either side can remove the other at any time, which deletes
everything held for them.

**Discovery.** By key through iroh (n0 DNS, or the relay URL from the QR
code). No directory, no search for people, no contact upload.

**When friends aren't online at the same time.** Messages are small (a
playlist change, a "sent you a song" card). Delivery order of preference:

1. Direct, when both are online.
2. Held and retried by any device in the sending household until delivered.
   A household with a server or an always-on Companion delivers within
   minutes of the friend coming online.
3. Optional mailbox (Q2): end-to-end encrypted blobs in the existing Worker,
   with a size limit, deleted after pickup or after N days.

## 6. Features

### Send a song

A card with a song's identity, an optional note, and optionally a start
time ("listen from 1:42"). The receiver sees it in an inbox:
- **matched** (it's in their library, or on one of their devices): play;
- **not matched**: grey, with **Find this**, which opens their own Search
  prefilled. One song at a time (Q3).

### Shared playlists

A playlist owned by one household and shared with chosen friends, read-only
or editable. It syncs as identities only, through the existing engine on a
scoped entity set (no `iroh-docs` needed; Q8). Each side resolves every
entry against its own library and shows the rest grey with **Find this**.
Smart playlists share their *rules*, which each side evaluates on its own
library.

### Now playing and listening along

- **Now playing**: friends with the grant see what you're playing (song
  identity only). Off by default, per friend.
- **Listen along**: one side leads. The followers get the track, its
  position and a clock reference, and play their own copy in step (the
  4.5 clock gives the offset). A track the follower doesn't have follows
  Q7's rule. Seek, pause and skip follow the leader. Nothing but timing
  crosses the link.

### Party queue

Guests in the same room scan a QR code from the host's phone or Companion
and get a temporary guest key (LAN or remote, expires after the party or
after N hours). Guests can browse the host's library *as a list*, add to
the queue, and vote to skip, if the host allows it. Everything plays on the
host's player in the room; no file or stream goes to a guest. This doesn't
need a friendship, so it can be built early (stage F5 depends only on F0).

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

## 7. Stages

| Stage | What | Depends on |
|---|---|---|
| **F0** | Groundwork: household friend key (synced like credentials); `maian/friends/1` ALPN with an allowlist handler, refused on the tunnel; core `matchForeign(identity)` → own song / device copy / none (ISRC → MusicBrainz → match key + duration → fingerprint); tests that no file or credential can be requested over the friend protocol | — |
| **F1** | Friends: add by QR / link, accept, rename, remove (deletes everything held); grants per friend; Friends section in Settings (page + phone); Friends lens on the Network graph | F0 |
| **F2** | Send a song: card, note, start time; inbox on phone and page; matched / grey + Find this; delivery by direct link or held and retried by the household | F1 |
| **F3** | Shared playlists: share with chosen friends, read-only or editable; scoped sync over the friend link; local resolution and grey entries; smart playlists as rules | F1 |
| **F4** | Now playing (per-friend grant, off by default) and listening along (leader, clock offset, Q7 for missing tracks) | F1 |
| **F5** | Party queue: guest QR, temporary keys, list browse, queue, skip votes, host controls | F0 |
| **F6** | Taste: overlap, friend-seeded walks, circle stats | F3 |
| **F7** | Sharing presets and rules | F1 |
| **F8** | Mailbox (only if Q2 says so): encrypted blobs in the Worker, size and time limits | F2 |

Suggested order: F0 → F1 → F2 → F3 → F4, with F5 slotted in whenever a quick
visible win is wanted (it needs only F0).

Each stage gets the usual: tests in core and on the Companion, a Pixel
check, and a CHANGELOG entry. The friend protocol is versioned separately
from the household link protocol.

**Shared code.** New code goes in new files (`mai_an_core/lib/src/friends/`,
`mai_an_flutter/lib/friends/`, `mai_an_mac/src/friends/`), with small hooks
in shared files. Adding an ALPN to `maian_p2p` touches the Rust crate:
tell the iOS developer before changing `Cargo.toml` or `build.sh`.

## 8. Risks

- **The friend protocol leaking household access.** This is the biggest
  risk. Mitigation: separate ALPN, an allowlist, no route to the HTTP API,
  and tests that try file, stream, credential and Soulseek requests and
  expect refusals.
- **"Find this" turning into bulk copying.** A friend's shelf plus a "get
  every missing song" button would amount to redistribution with extra
  steps. Mitigation: one song at a time, always through the user's own
  Search (Q3).
- **Privacy.** A shelf reveals taste, and now playing reveals presence.
  Mitigation: everything off by default, set per friend, with a visible
  "what X can see" summary.
- **Removing a household member who knows the friend key.** That person
  could still speak as the household to friends. Mitigation: removing a
  member offers "rotate the friend key", which tells friends the new key
  over the old link.
- **Listening along drift** on relayed paths. Mitigation: the clock offset
  plus periodic corrections. Delay only affects the start, not the
  stream, because each side plays locally.
- **Mailbox cost and abuse** (F8). Mitigation: only friends' keys can write,
  with size limits and expiry; or no mailbox (Q2).

## 9. Open questions

| # | Question | Recommendation |
|---|---|---|
| Q1 | What does a friend see of my library by default? Nothing / playlists I pick / the whole list of songs | **Playlists I pick**, with the whole list as an opt-in per friend |
| Q2 | Mailbox for when friends are never online together: none / own always-on devices only / encrypted blobs in the Worker | **Own devices first** (no new service); add the Worker mailbox only if delivery proves slow in practice |
| Q3 | Does "Find this" include Soulseek, and may it act on several songs at once? | **Same sources as normal Search, one song at a time**; no bulk "get all missing" from a friend |
| Q4 | Version and branch | A minor release (e.g. 5.3) on a `friends/` branch, after 5.2 ships |
| Q5 | May a friend's action ever wake my phone (FCM)? | **No.** Friend traffic waits for the phone to be online, or goes to a household computer |
| Q6 | Friendship per household (one friend key) or per device? | **Per household**: one key, synced like credentials |
| Q7 | Listening along when the follower lacks the track: skip / pause until the next one they have / show "find this" and stay silent | **Skip to the next one they have**, and show the missed song as a card afterwards |
| Q8 | Shared playlists: reuse our sync engine or add `iroh-docs` | **Reuse our engine** (no new Rust dependency, one way of syncing) |
| Q9 | Is the party queue its own feature (it works without friends)? | **Yes**, it can ship before the rest |
