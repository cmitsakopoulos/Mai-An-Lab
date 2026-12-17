# 5.3 Hub polish: tiles, a graph that stays, edges that say what they are

Status: decided 2026-12-17, building on `friends/5.3`. Ships inside
**5.3.0** as fixes and UI improvements (no version of its own). Sits next to
[PLAN_5.3_TOGETHER.md](PLAN_5.3_TOGETHER.md); T7 (the two-household test)
runs after these stages.

## 1. What is wrong now

- **Companion Hub:** "Your hub" is three plain ghost buttons (Friends,
  Messages (3 unread), Party). Add friend only shows as "Add one" when there
  are no friends. The friends row (Songs, Shared playlists, Taste, Presets)
  competes with it. The phone's Hub already has tiles with an icon, a title,
  a status line and a dot; the Companion does not match it.
- **Android graph is not persistent:** `HubNetwork` drops the graph when the
  link goes (falls back to a list), shows nothing until the first fetch each
  time the Hub opens (it pops in), and the lens resets to Connections.
- **Edges look alike:** a style per path (colour, dash), drawn twice (SVG on
  the Mac, a CustomPainter on the phone), with the rules copied by hand.
  A cable looks like a thick line; Wi-Fi and Ethernet look the same; a link
  that drops just changes colour.

## 2. The rule for sharing

**Core decides what and when; each platform only draws.** The Companion's
page is HTML/JS and the phone is Flutter, so a renderer can't be shared
without a Flutter-web bundle in the Companion (rejected: size, second
toolchain, slow first paint). Everything above the pixels moves to
`mai_an_core`:

| In core | Used by |
|---|---|
| `EdgeLook` (what an edge *is*: cable, wifi, ethernet, internet, relay, asleep, cut, lost, none) from path + role + last path | both, via `look` on each edge |
| `GraphCue` (what just *happened*: plugged, unplugged, connected, dropped, upgraded, downgraded, woke, joined, left, synced) from two graphs | both, via `cues` in the graph JSON; the phone also locally |
| `GraphTimeline`: remembers the last graph, last up path per device, recent cues (30 s), stamps them | Companion server; phone for its own drop |
| `GraphMotion`: durations of each cue, particle pace from a rate | both (`motion` in the JSON for the Mac) |
| `staleGraph`: the last graph seen, as it stands when the link is gone | phone |
| Hub lines: Friends / Messages / Party status words | both |

The graph JSON gains (version 3, older readers ignore the extra keys):
`edges[].look`, `edges[].was`, `cues: [{id, uid, cue, at}]`, `motion`.

## 3. Edges that say what they are

| Look | When | Drawn as | Live |
|---|---|---|---|
| **cable** | USB up | a thick cord with a plug at each end | current: bright sparks run along it (faster with the rate); idle: a faint shimmer now and then |
| **wifi** | LAN, the far end a phone | thin line | radio arcs travel out from the sender |
| **ethernet** | LAN, a computer | solid line | a slow light pulse |
| **internet** | iroh direct | blue dashes | packets hop along |
| **relay** | iroh via relay | bows through a relay node | packets go to the relay, pause, go on |
| **asleep** | wakeable, not up | teal dots, bell | slow breathing |
| **cut** | down, last up path was the cable | the cord split in the middle, two plugs hanging | none |
| **lost** | down, was up some other way | line with a gap in the middle, faint | none |
| **none** | never up | faint dots | none |

One-shot cues (played once when the graph says it happened):

| Cue | Animation | ms |
|---|---|---|
| plugged | cord draws in from here, the plug snaps, one surge runs its length | 900 |
| unplugged | sparks at the middle, the cord splits, the ends droop, current dies | 1200 |
| connected | line draws in from here (wifi: a burst of arcs) | 700 |
| dropped | the line breaks at the middle and the halves fade | 900 |
| upgraded | a light sweep along the new path | 900 |
| downgraded | one amber flicker | 600 |
| woke | a ripple from the node, then *connected* | 1400 |
| joined / left | node scales in / fades out | 500 |
| synced | the sync ring closes with a green flash | 800 |

Reduced motion (macOS `prefers-reduced-motion`, Android
`MediaQuery.disableAnimations`): looks stay, cues and particles don't play.
Continuous motion runs only while something moves or a cue plays (the
phone's ticker stops otherwise, as today).

A client plays a cue once: it remembers the newest `at` it played; on its
first graph it plays none (only the entrance).

## 4. Companion Hub tiles

The "Your hub" buttons become a strip of three tiles, same order and words
as the phone (from core's hub lines):

| Tile | Status line | Badge / dot | Click |
|---|---|---|---|
| **Friends** | "3 friends · invites and what they see" / "1 request" | requests count | Friends page |
| **Messages** | last message ("Ana: see you…") or "Chats with friends and Jarvis" | unread count | Messages |
| **Party** | on: "Guests add songs from their phones" · off: "Let guests add songs…" | green live dot when on | Party page |

- **Add friend** becomes a `+ Add friend` button in the Hub header (always
  there once the household is named), opening the invite sheet in place.
- The friends row (Songs, Shared playlists, Taste, Presets) moves under the
  tiles as quiet links, only when there is a friend.

## 5. Android graph that stays

- `GraphMemory`: the last graph JSON and when it came, in memory (survives
  leaving the Hub) and in the app's prefs (survives a restart).
- The Hub draws it at once from memory, then the fetch updates it (nodes
  keep their places; changes play as cues).
- Link gone: the last graph stays, dimmed, with "As of 14:02"; this phone's
  own edge plays *unplugged* or *dropped* and shows *cut* / *lost*. The
  device list only shows when no graph was ever seen.
- The lens is remembered (the Mac already keeps it in localStorage).

## 6. Stages

| Stage | What | Where |
|---|---|---|
| H0 | This plan; Library overview zero-counts fix | docs, mai_an_mac |
| H1 | Core: `EdgeLook`, `GraphCue`, `GraphTimeline`, `GraphMotion`, `staleGraph`, hub lines; tests | mai_an_core |
| H2 | Companion server: timeline on `networkGraph()` (both `/api/network/graph` and the phone's `/api/v1/network`) | mai_an_mac |
| H3 | Companion Hub tiles + Add friend button | mai_an_mac |
| H4 | Companion graph: looks + cues in SVG/CSS | mai_an_mac |
| H5 | Android: `GraphMemory`, stale view, remembered lens, hub lines | phone |
| H6 | Android painter: looks + cues | phone |
| H7 | Build (+N), Pixel + Mac check: plug/unplug the cable, Wi-Fi off/on, relay | both |

Each stage: analyze + tests, a commit.

## 7. Decided

- Fold into 5.3.0 as fixes and UI improvements (user, 2026-12-17).
- Shared logic in core, two thin renderers; no Flutter-web in the Companion,
  no Lottie/Rive for now (2026-12-17).
- Context-dependent edges: a cable is a cable, with current flowing when
  connected and cut when unplugged (user, 2026-12-17).
