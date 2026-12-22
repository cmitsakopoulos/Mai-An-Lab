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

## 8. Round 2: a graph for many devices (H8–H11)

User, 2026-12-17: condense the Android text; plan for many devices in one
household; centre the drawing so it has equal space to every edge; bring the
Mac's sync animation to the phone; Sync and Activity overlap, so keep
Connections and Music and merge the other two into one, animated better.

### What is wrong now

- **Too much text on Android.** The tile above the graph ("Chris's MacBook
  Air · Companion · Connected · Keeps Original · 12k songs") repeats the
  graph's centre device. Each device has a name, a second line and an edge
  label. The four lens buttons are squeezed at 12 px. The ⓘ text is five
  sentences long.
- **Not centred, and does not grow.** The middle device sits at
  `h/2 − 14` on a fixed ellipse, with the labels hanging below, so the
  drawing is bottom-heavy and never has equal margins. From about five
  devices upwards, labels overlap and devices crowd. The Mac uses its own
  copy of the same layout.
- **Sync shows only on the Mac.** On the Mac the ring fills smoothly (a
  0.6 s transition) and the aura breathes while a computer syncs. On
  Android the ring jumps to its new value, and the phone's own sync round
  (`LibrarySync.running`) does not show anywhere.
- **Sync and Activity overlap.** Both answer "what is happening between my
  devices".

### Decisions (proposed)

- **D1 Lenses:** three lenses, *Connections · Activity · Music*.
  - *Activity* = the old Sync + old Activity: the catch-up rings, sync in
    progress, streams and transfers.
  - A saved lens of `sync` opens as `activity`.
  - Same on the Mac.
- **D2 One layout, in core:** `layoutGraph(nodes, {w, h})` in
  `graph_motion.dart`, used by both renderers. The Mac renders it
  in JS, so the server puts the positions (`x`, `y`, 0–1) and the node
  size (`r`) into the graph JSON. Older graphs fall back to the JS layout.
  - **Fit, then centre:** measure the box around every device *and its
    label*, then shift and scale it so the margins are equal on all four
    sides.
  - **Shape by count:**
    - 1 other device: side by side.
    - 2: in a line.
    - 3–6: an ellipse around the middle device.
    - 7 or more: two rings, computers on the inner ring and phones on the
      outer.
  - Devices get smaller as the count grows (radius 15 → 10 on the phone).
- **D3 Condensed Android text:**
  - The tile above the graph goes. The refresh button moves into the
    section header, and "As of 14:02" becomes a small chip in the graph's
    corner.
  - A device shows its name only, cut to 14 characters. It gets a second
    line only where the lens has something to say: Activity "Syncing" /
    "3 behind"; Music "12k".
  - On Connections the edge itself says how the link goes. The edge label
    is just the delay, and with 5 or more devices it shows only on the
    selected edge. A tap still opens the full sheet.
  - The ⓘ text shrinks to two sentences.
  - The lens buttons get icons and short words.
- **D4 Sync animation on both:**
  - **Core:** a new flow `what: 'sync'`, added by the Companion while a
    household sync round runs. The phone adds its own while
    `LibrarySync.running`.
  - **Drawn as:** green beads moving both ways at once (changes go both
    directions), unlike a stream (accent colour, one way) or a transfer
    (teal).
  - **Android ring:** it tweens to its new value over 600 ms, like the
    Mac's CSS. The aura breathes while syncing. The *synced* cue (ring flash
    + ripple) is already on both.
- **D5 Optimise:**
  - Android: cache text layouts by (text, size, colour). They are built
    every frame today.
  - Repaint labels only when the model or lens changes, by putting the
    static layer in its own `RepaintBoundary`/picture. The ticker drives
    only the moving layer.

### Revised (user, 2026-12-17: "Proceed")

These replace D1 and the ring part of D4:

- **R1 Two lenses: Connections · Music.** There is no Activity lens.
  Syncing, streams and transfers always move on their edges, whatever the
  lens. A saved `sync` or `activity` lens opens as Connections.
- **R2 No rings.**
  - In sync: nothing.
  - Behind: a small amber count badge ("312").
  - Syncing: green beads both ways along the edge.
  - Round done: one soft ripple, and the badge fades.
  - A device is a clean round icon with a soft glow when it is online.
- **R3 Edges for many devices:**
  - Spokes bow a little, alternately, once there are five or more (the
    `bend` from core).
  - Lines and looks thin with `scale`.
  - Labels show only on the picked edge once `crowded`.
  - Edges grow out from the middle the first time they are drawn, and a
    device that joins slides in.
  - Bead speed follows the rate, and a link that goes quiet fades slowly.
- **R4 Device sheet in the app's style (Android):**
  - `showFrostedSheet`.
  - Header: the device's tinted icon tile, its name and a status chip.
  - Facts as icon rows, short.
  - Actions where they apply: Use this computer, Wake, Sync now.
  - A tap on an edge opens the same sheet, about the link.
- The Mac drops Sync/Activity and the rings the same way.

### Stages

| Stage | What | Where |
|---|---|---|
| H8 | Core: `layoutGraph` (fit + centre, shapes by count), `sync` flow, lens names; server adds `x/y/r` + sync flows; tests with 1–12 devices | mai_an_core, mai_an_mac server |
| H9 | Companion: three lenses, positions from the JSON, sync beads, viewBox fitted | mai_an_mac UI |
| H10 | Android: condensed text, core layout, three lenses, ring tween + aura + sync beads (own `LibrarySync` too), text cache + static layer | phone |
| H11 | Screenshots with 2, 5, 9 and 12 devices (test fixture) on both; APK +N; Pixel check | both |
