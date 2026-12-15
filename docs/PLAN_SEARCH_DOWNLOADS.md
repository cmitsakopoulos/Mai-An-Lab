# Search: calmer page, one capsule for Soulseek and Downloads, bigger titles (plan)

Status: decided 2026-12-15 (D1–D5 below), nothing built. Ships as
**5.2.2**. Starting point: v5.2.1 (master `7bf29aa`). Covers the phone
(`mai_an_flutter`) and the Companion (`mai_an_mac`).

## 0. Decisions (2026-12-15)

| # | Decision |
|---|---|
| D1 | **Downloads is its own page on both apps.** Mac: a sidebar item. Phone: **no new tab**; the page opens from the dock capsule (D6) and from a small Downloads icon among the Soulseek sheet's Messages / Rooms / Wishlist |
| D2 | **History holds at most 50 records, household-wide** |
| D3 | **The Mac Search landing sentence goes too**: no caption under "Search" at all, on either app |
| D4 | **Version 5.2.2.** No 5.3.0 for this |
| D5 | **History is shared across the household.** That is what the household is for; no per-device option |
| D6 | **One capsule, no stacked download pill.** The Soulseek pill grows sideways to show that something is downloading; tapping the grown part opens Downloads. The separate download card above it goes. Animations and a modern look are part of the job |
| D7 | **Qobuz and Deezer keep the capsule up** even when nothing is downloading, so Downloads is always one tap away when searching them |
| D8 | **The Sort button goes.** Sorting stays inside Filters (already there on the phone) |
| D9 | **Breathing space and motion** of the Search page get their own stage (F) on both apps |

## 1. What was asked

1. Drop the result count at the top left of the Search page.
2. Downloads, and a history of them, reachable at any time, not only while
   something is downloading.
3. Result titles are too small to scan.
4. (Second round) No fourth tab: Downloads lives in the Soulseek pill's
   options and the pill grows sideways while downloading; Qobuz/Deezer
   keep it up. Remove the Sort button. Look at breathing space for cards,
   animations, and anything else that makes the page hard to use.

## 2. What is there today

### 2.1 Result count

| | Where | What it shows |
|---|---|---|
| Phone | `search/search_screen.dart:298-318`: `PageHeader(caption:)` under the "Search" title | "N results", or "N of M results" when filters hide some |
| Mac | `ui/page_search.dart:1639-1641`, `#searchCaption` | "N results" once a search runs; the landing sentence (`landingCaption`, :1570) otherwise |

Other places that already say how many results there are, and stay:

- Phone filter sheet, "Within these results … N results" (`search_toolbar.dart:406`).
- Both: "Your filters hide all N results" empty state.
- Phone filter button carries a badge with the number of active filters (`search_toolbar.dart:192`).

### 2.2 Downloads and history

**Phone**

- One surface, the Downloads sheet (`downloads/download_dock.dart:155`,
  `showDownloadSheet`). It is opened from only two places: the activity pill
  (`ui/activity_pill.dart:140`), which exists only while a job is active, and
  the download notification's action (`app_shell.dart:239`). **Once
  everything has finished there is no way to open it.**
- What the sheet lists: this session's phone queue (finished ones capped at
  30, `download_queue.dart:35`, gone on restart), this session's Soulseek
  transfers, and household jobs (durable, synced).
- `downloads/download_history.dart` writes `<data>/history.json` (100
  entries, a port of the old Python app), but **nothing reads it**. It is
  written only for Qobuz/Deezer downloads made on the phone
  (`app_download_host.dart:147`); Soulseek downloads and jobs run on the Mac
  never reach it. It has no track ids, so an entry can't open the song.

**Mac**

- Search's "Downloads" button (`page_search.dart:1603`, `drawActivity`) is
  hidden on the landing view unless a household job exists, i.e. hidden
  exactly when you'd come looking for what finished.
- The Downloads sheet (`downloadsBody`, :1285) mixes household jobs, the
  phone's queue (fetched over RPC `downloads.state`, so **empty when the phone
  is away**) and Soulseek transfers. "View Transfers" leads to Devices →
  Transfers, which shows the same phone queue again (`page_transfers.dart:70`).
- No history at all. Activity → Log has free text, not downloads.

**Shared**

- Household download jobs (`mai_an_core/lib/src/download_jobs.dart`) live in
  the synced catalogue log: durable and the same on every device, but only
  for jobs addressed to another device, and they are jobs, not a record of
  what arrived.

### 2.3 Result titles

| | Title | Subtitle | Row | Lines |
|---|---|---|---|---|
| Phone track (`ui/media_row.dart:88-106`) | 14 / w600 | 12 | 64 px | 1 + 1 |
| Phone album/artist (`ui/expandable_tile.dart:83-95`) | 14 | 12 | auto | 2 + 2 |
| Mac (`ui_style.dart:592`, `page_search.dart:1476`) | 14 (body) / bold | 12.5 | min 52 px | 1 + 1 |

What else squeezes the title:

- Phone track rows: format badge on the left (~42 px), and on the right up to
  five things: preview indicator, owned tick, a bare source number ("3"
  with no label, Soulseek), a presence dot, the download button.
- Mac rows: "N sources" text, dot, Get, More, plus the recovery button.
- `MediaRow` and `ExpandableTile` are shared with Library. Changing them
  changes Library too, and Library's goldens (`library_look_test`).
- Soulseek titles are already cleaned from filenames (`titleFromFilename`,
  `mai_an_core/lib/soulseek/results.dart:171`); folder rows show the folder
  name, often long ("Artist - Album (2004) [FLAC 24-96]").

### 2.4 Sort

- Phone: a Sort icon in the header (`SearchSortAction`,
  `search_toolbar.dart:163`) **and** "Sort by" chips inside the filter sheet
  (`search_toolbar.dart:289`): the same choice twice.
- Mac: a `<select id="searchSort">` in the page head (`ui_page.dart:241`),
  not in the Filters panel (`#searchRefine`). Removing it from the head
  without moving it would leave the Mac with no sort at all.
- Neither filter badge counts a non-default sort (`filterCount`,
  `mai_an_core/lib/src/search_refine.dart:96`), so a sort chosen last week
  is invisible once the Sort button is gone.

### 2.5 The phone's dock today

Bottom to top (`app_shell.dart:486-525`): tab bar (58), mini player, the
ActivityPill (a full-width card: download progress, or library analysis,
with a toggle between them), and the SoulseekDockPill (a small centred
capsule: dot, "Soulseek", status, unread). While Soulseek downloads, both
the capsule and the full-width card say so, one above the other. The
capsule is hidden whenever no Soulseek session is up; the card whenever
nothing is active. The capsule's own comment: no looping animation, it would
redraw the screen for the whole session (`soulseek_ui.dart:14-18`).

### 2.6 Breathing space and motion (review 2026-12-15)

Phone:

- **Header stack** before the first result: title row, source chip (36 +
  8), search bar (+ 8), Tracks/Albums/Artists bar (+ 8), then any banner
  (Soulseek progress, preview). Roughly 200 dp of glass. With the dock
  (tab bar, mini player, activity card, Soulseek capsule) a Pixel shows
  about seven result rows.
- **Banners push the list.** A progress or preview banner appearing or going
  changes the header height and the list jumps.
- **Double inset.** The list has the page padding and each `MediaRow` adds
  16 more on each side; with the 42 px format badge a title starts ~90 dp
  from the edge.
- **Expanded albums have no edge.** Children are the same rows indented 16;
  nothing shows where an album's tracks end and the next result starts. The
  "Get album" button is a separate full-width row under them.
- **Nothing moves.** Expanding inserts children instantly (the tree is
  flattened into one list), collapsing removes them instantly; results
  replace the skeleton in one frame; Soulseek rows that stream in appear with
  no cue. Only the chevron rotates.
- **Skeleton rows are 58 high, real rows 64** (`search_cards.dart:41`): the
  list shifts when results land.
- **Back-to-top button** sits bottom-right, over the download buttons of
  the rows behind it.

Mac:

- **Whole-list redraws.** `drawSearch` refills `#searchBody` on every state
  tick (`fill()`), with a scroll-anchor workaround (`page_search.dart:1688-
  1701`). Hover, focus and text selection flicker; the same class of bug as
  the Library cover flashing fixed in 5.2.1 (`24ec408`).
- **Expansion snaps open**; only the chevron animates (`ui_style.dart:609`).
- **"Show 50 more · N not shown yet"** (`capped`, :255) is both a page
  break and a count, against 5.2's "no pages" and this plan's "no counts".
- **Tight rows**: 52 px, 7 px padding, a rule under every row.
- **The floating activity bar** (`#searchActivity`, sticky bottom-right)
  covers the Get and More buttons of the rows under it.

## 3. Critical look: what would go wrong if done naively

1. **Count removal hides filter effects.** "12 of 340 results" is today the
   only on-page sign that filters are hiding things. Without it a user who
   set "FLAC only" last week sees a thin list and doesn't know why. The
   phone badge helps; the Mac has no equivalent beyond the refine bar.
   → Keep a small "Filters hide 328" link only when filters hide anything
   (tap = open filters / clear). No plain count.
2. **Soulseek results arrive over ~10 s.** The count was also the "still
   coming in" signal. The search bar spinner (`loading: ctrl.remotePending`)
   and the Mac progress bar already cover that; check they stay visible for
   the whole collection window, not only until the first rows.
3. **The Mac landing caption is a sentence, not a count.** It goes too (D3).
4. **"Always reachable" needs a place, not just a button.** A sheet that
   opens on an empty "Nothing downloading" is no better. History must be in
   the same place, so there's always something there.
4a. **The capsule is Soulseek's, but downloads aren't only Soulseek.**
   D7 keeps it up for Qobuz/Deezer; it then has to say which source it
   speaks for, or "Soulseek" sitting there while you search Qobuz is wrong.
   → The capsule's left part names the **selected source** (dot in its
   colour); the Soulseek session controls only open from it when that
   source is Soulseek or a Soulseek session is up.
4b. **A capsule whose width changes every percent jitters.** Text "41%" →
   "42%" changes width in a proportional font. → Tabular figures and a fixed
   minimum width for the number; the width only animates when a part
   appears or goes, never on a tick.
4c. **The capsule's old rule, no looping animation**, still holds: a
   spinner running for a 20-minute album redraws the dock (and the backdrop
   blur behind it) at 60 fps. → Progress is a ring that moves when bytes
   move; queued/waiting is a static glyph.
4d. **The download card also shows library analysis.** Removing downloads
   from it leaves analysis on its own; the toggle between the two goes.
4e. **Where is the capsule when idle?** Up on every tab forever is clutter
   over Library. → Idle and not Soulseek-online: only on the Search tab, and
   only for Qobuz/Deezer/Soulseek (D7). Active downloads or a Soulseek
   session: every tab, as today.
5. **Where does history live?** Three options:
   - (a) each device keeps its own (fix `history.json`): simple, but the
     Mac never sees what the phone fetched, and offloaded jobs are recorded
     on one side only. Goes against "apps are peers, one truth".
   - (b) household history, synced in the catalogue log like download
     jobs: the same list on phone and Mac, offline too, includes which
     device downloaded it. Costs: log growth (needs a cap), a protocol
     addition (older peers ignore an unknown entity, as with
     `download_default`), a server that relays it like any other cell.
   - (c) derive it from the catalogue (recently added tracks with an origin):
     no new data, but loses failures, source and quality, and mixes in
     tracks added by scanning folders.
   → (b), decided (D5).
6. **One record per album or per track?** A 14-track album as 14 lines
   buries everything else. → One record per thing you pressed Get on
   (album, track, Soulseek folder), with its track count, expandable.
7. **Failures belong in history,** with the reason and Retry, or "always
   reachable" doesn't help the case that matters most. Cancelled ones don't.
8. **Old `history.json`.** Up to 100 Qobuz/Deezer entries without track
   ids. Import once as plain entries (no Play), then stop writing the
   file. `data/state_export.dart:33` lists it for backups: drop it there
   after the import.
9. **Bigger titles cost rows per screen.** 64 → 72 px is ~11 % fewer rows.
   Worth it for scanning; offset by moving the bare source number off the
   trailing side.
10. **Library must not change by accident.** Add a Search look to the shared
    rows (a parameter, not a fork), so Library keeps its goldens.
11. **Mac narrow windows.** `ui_style.dart:627` already tightens rows under a
    breakpoint; a 2-line title there must not push the Get button out of
    view. Test at the minimum window width.
12. **Text scale.** Phone sizes scale with the system font; at 1.3× a 2-line
    16 px title in a fixed 72 px row overflows. Track rows need a height
    that grows with text scale (or `MediaRow.height` × scale).
13. **Sort in Filters only** needs the Mac to grow a sort field in its
    Filters panel, and both badges to count a non-default sort, or a sort
    chosen once is invisible forever (§2.4).
14. **Motion must be cheap and optional.** Animating rows in a list of
    thousands (Soulseek) must not animate rows scrolled into view, only rows
    that are new; Android's "Remove animations" and macOS "Reduce motion"
    turn it all off.
15. **Mac parity rule.** Whatever the phone gets (always-open Downloads,
    history, Retry/Play from history), the Mac gets too, with the same
    confirmations.

## 4. Plan

### Stage A: no result count

- A1 Phone: `search_screen.dart` stops passing a count `caption` while a
  query is active. When filters hide rows, show one line under the mode bar:
  "Filters hide N · Clear" (tap Clear = reset filters). Nothing otherwise.
- A2 Mac: `#searchCaption` and `landingCaption` removed (D3); the same
  "Filters hide N · Clear" line in the refine bar.
- A3 Check that "still searching" stays visible until Soulseek collection
  ends on both apps (§3.2).
- Tests: phone widget test that the header has no count; Mac test on the
  caption text.

### Stage B: household download history (core)

- B1 `mai_an_core`: `DownloadHistory` next to `DownloadJobs`, entity
  `download_record` in the sync log. Fields: id, what was asked for
  (title, artist, kind album/track/folder, cover url), source, quality
  tier and format that arrived, device that downloaded, started/finished
  times, outcome (done / failed + reason), track uids added to the
  catalogue, track count.
- B2 Cap: newest 50 records household-wide (D2), older ones deleted from
  the log on write by whichever device writes. "Clear history" and
  "Remove" delete for the household (confirm says so).
- B3 Writers: the phone queue (`app_download_host.dart`), phone Soulseek
  completion, the Mac's `provider_download_runner.dart` and
  `soulseek_download_runner.dart`. One record per Get, updated as it
  finishes (not one per track).
- B4 One-time import of the newest entries of `history.json` (up to the
  cap), then stop writing it; drop it from `state_export.dart`.
- B5 Link protocol: new entity only, ignored by older peers; note it in
  `docs/RELEASING.md` link section. Server relays it, never writes it.
- Tests: core unit tests for record/cap/clear/sync between two catalogues.

### Stage C: Downloads page and the capsule (D1, D6, D7)

**The Downloads page** (both apps): two sections, **Now** (queued,
downloading, waiting, household jobs) and **History** (stage B records,
newest first, grouped by day). "Nothing downloading" sits above history,
never instead of it. Row actions: tap = open in Library (album/track;
greyed if the file isn't on this device, per 4.5), Retry (failed), Search
again, Remove. Header action: Clear history (confirm: "from every device in
the household").

**The capsule** (phone dock; Mac Search floating bar):

```
idle, Qobuz selected          ( ● Qobuz · Ready   ↓ )
Soulseek online, idle         ( ● Soulseek · Online · 2 new )
downloading                   ( ● Soulseek · Online │ ◔ 3 · 42% )
just finished                 ( ● Soulseek · Online │ ✓ Done )      → collapses after ~3 s
failed, not yet seen          ( ● Qobuz · Ready     │ ! 1 failed )   → stays until tapped
```

- Left part: the selected source's dot and name, its state (Ready / VPN off
  / Not logged in / Online / Connecting…), unread count for Soulseek. Tap:
  Soulseek → the Soulseek sheet; Qobuz/Deezer → Downloads page (they have
  no sheet; the small ↓ says where the tap goes).
- Right part, only while there is something to say: progress ring with ↓
  inside, number of jobs and overall percent. Tap: Downloads page.
- Phone: C1–C5. Mac: C6–C8.

- C1 Phone page: a pushed page (`downloads/downloads_page.dart`) with
  `PageHeader(title: 'Downloads')`, built from today's sheet rows
  (`_JobRow`, `SoulseekDownloadRow`, `_RemoteJob`) plus history rows.
  `showDownloadSheet` goes; the notification's action and every former
  caller open the page.
- C2 Phone capsule: `SoulseekDockPill` becomes `SourceCapsule`
  (`soulseek/soulseek_ui.dart:19` → `ui/source_capsule.dart`), reading the
  search controller (selected source, status), the Soulseek session and the
  `DownloadQueue`. Visibility per §3.4e. The ActivityPill drops its
  download card and toggle and shows library analysis only (§3.4d).
- C3 Soulseek sheet: the Community rows (`soulseek_chat_ui.dart:49-79`)
  become a row of icon buttons, Messages · Rooms · Wishlist · **Downloads**,
  each with its badge, so Downloads sits with the others.
- C4 Motion (phone):
  - The right part grows out of the left with `AnimatedSize` (≈280 ms,
    `Curves.easeOutCubic`) while its content fades and slides 6 dp in from
    the left; collapsing is the reverse, slightly faster (≈200 ms).
  - A 1 dp hairline divides the parts; each part has its own ink splash
    clipped to its half of the stadium, and shrinks to 0.97 while pressed.
  - Ring → ✓ on completion: `AnimatedSwitcher` scale + fade (≈180 ms), one
    light haptic tick; hold ~3 s, collapse.
  - Failure: the right part tints to the warning colour (colour tween, no
    shake), stays until tapped.
  - Source change: dot colour and name cross-fade (as the source chip does
    today, `search_toolbar.dart:77`).
  - Numbers in tabular figures, fixed minimum width (§3.4b); no looping
    animation (§3.4c); with "Remove animations" on, parts appear and go
    without size animation.
- C5 Retry from history uses today's paths (quality sheet, "On:" device
  choice, VPN gate, Soulseek take-over prompt).
- C6 Mac page: sidebar item "Downloads" between Search and Playlists
  (`data-page="downloads"`, `ui/page_downloads.dart`), shortcut `g d` (the
  digit shortcuts shift: check `ui_page.dart:28-39` and the help list),
  count in the sidebar while busy (`#cDownloads`). History works with the
  phone away; the phone's live queue says "Phone not connected: its live
  queue isn't shown". Devices → Transfers drops its phone-downloads card
  (`page_transfers.dart:70`) and keeps device copies only.
- C7 Mac capsule: `#searchActivity`'s two buttons ("Soulseek · Online",
  "Downloads", `page_search.dart:1603`) become the same two-part capsule,
  with the same states and D7 rule; the right part links to the Downloads
  page; the Downloads sheet (`openDownloads`, :1308) goes; a result row's
  progress ring opens the page. Motion: `grid-template-columns` / `width`
  transition 280 ms ease-out, `prefers-reduced-motion` off.
- C8 Mac Soulseek sheet (`sessionControls`) gets the same icon row with
  Downloads.
- Tests: phone widget tests for the capsule's states (idle Qobuz, Soulseek
  online, downloading, done → collapsed, failed stays), that the page opens
  with nothing active and shows history, and that the ActivityPill no longer
  shows downloads; Mac tests that the sidebar page renders with the phone
  away and the capsule's right part appears only while busy.

### Stage D: titles you can scan

- T1 Shared rows get a Search look: `MediaRow(look: RowLook.search)` and the
  same on `ExpandableTile`. Library unchanged.
- T2 Phone, Search look: title 16 / w600, subtitle 13; tracks keep 1 title
  line, albums/folders/artists 2; row height 72 × text scale.
- T3 Phone trailing: move the bare Soulseek source number into the
  subtitle ("3 sources · FLAC · 24 MB"), keep the dot, owned tick and
  download button. Frees ~24 px for the title.
- T4 Mac: `.search-result` title 15.5 px / 600, subtitle 13 px, min height
  60 px; folders/albums may wrap to 2 lines; "N sources" moves into the
  subtitle like the phone. Narrow-window check (§3.11).
- T5 Same for the Mac's Library-search rows on the Search page (they use
  `item()` at 13 px): match T4 so both lists read the same.
- Tests: new Search goldens on the phone at 1.0× and 1.3×; Library goldens
  must not change.

### Stage E: no Sort button (D8)

- E1 Phone: `SearchSortAction` removed from the header
  (`search_screen.dart:318`); "Sort by" stays in the filter sheet.
- E2 Mac: `#searchSort` removed from the page head; a "Sort" select added
  to `#searchRefine` (Filters), same options as today (`SORTS`,
  `page_search.dart:1535`).
- E3 Both badges count a non-default sort (`SearchRefine.filterCount` in
  core, so phone and Mac agree), and "Clear" resets it to Best match.
- Tests: core test for `filterCount` with a sort; phone test that the
  header has no sort action.

### Stage F: breathing space and motion

Phone:

- F1 Shorter header: the source chip moves into the leading edge of the
  search bar, as the Mac already does (`sbox-src`); saves one row (~44 dp).
  The Tracks/Albums/Artists bar stays.
- F2 Banners overlay the top of the list instead of resizing the header
  (or the header animates its height, never snaps): no jump when a search
  or preview starts and stops.
- F3 One inset: the Search look (T1) drops `MediaRow`'s own 16 dp side
  padding inside the already padded list.
- F4 Expanded album/folder/artist = one group: a softly tinted rounded
  surface (the grouped glass Library uses) holding the parent row, its
  children and the Get button as its last line; 12 dp between groups and
  results. Children indent 12, not 16.
- F5 Motion, new rows only: children expand with a size + fade (≈220 ms,
  ease-out) and collapse in reverse; results replacing the skeleton
  cross-fade (≈150 ms); streamed Soulseek rows fade in where they land.
  Rows scrolled into view never animate. "Remove animations" = none.
- F6 Skeleton rows the same height as real rows (72 × text scale after T2).
- F7 Back-to-top moves to the bottom centre above the dock, clear of the
  rows' download buttons.

Mac:

- F8 Keyed redraw: rows keep their DOM node while their data is the same;
  only changed rows are replaced (the 5.2.1 Library fix, applied to Search).
  The scroll-anchor workaround goes.
- F9 Expansion animates (`grid-template-rows: 0fr → 1fr`, 220 ms), groups as
  on the phone (F4).
- F10 "Show 50 more · N not shown yet" becomes reveal-on-scroll
  (IntersectionObserver), no button, no count.
- F11 Rows 60 px with 10 px vertical padding (with T4); rules only between
  groups, not under every row.
- F12 The list keeps bottom padding the height of the capsule, so the last
  rows' buttons are never under it.

- Tests: phone goldens for a grouped expanded album; Mac test that a
  progress tick doesn't replace unchanged rows.

## 5. Order

A + E (small) → D + F (look) → B (history) → C (page and capsule), all in 5.2.2
(D4), on a `fix/5.2.2` branch off master, CHANGELOG under [Unreleased] for
5.2.2. No bump or publish until you say.

## 6. Checks on devices

- Pixel: search Qobuz, Soulseek; no count; filters line appears and clears;
  titles readable at default and largest font; Library looks unchanged.
- Pixel: download an album, wait for it to finish, kill the app, reopen,
  pick Qobuz on Search, tap the capsule: Downloads opens, the album is in
  History; tap opens it.
- Pixel: Soulseek album download: one capsule grows sideways (no card above
  it), ring moves, ✓, collapses; Library tab shows the capsule only while
  busy; analysis still shows in its own card; no sort icon; a sort chosen in
  Filters shows on the badge.
- Pixel: expand an album: it opens as one group, animated; "Remove
  animations" on: no animation; header doesn't jump when a search starts.
- Mac: same, plus history visible with the phone off; a job run on the Mac
  appears in the phone's history and vice versa; narrow window.
- Failed download shows in History with reason and Retry on both.

## 7. Shortfalls of the decisions, to watch

- **No Downloads entry when idle outside Search.** On Library with
  nothing running, and with the Library source on Search, the capsule is
  hidden (§3.4e). Downloads is then two taps away (Search → pick a source).
  Watch whether that's enough.
- **Capsule width on small phones.** "Soulseek · Connecting… │ ◔ 12 ·
  100%" at the largest font may not fit; the left part's status is the
  first thing to ellipsize, never the right part.
- **Chip in the search bar (F1)** narrows the typing field on small phones;
  the chip shows only the dot + short name there.
- **50 records is short for a household.** One Soulseek album session can
  fill it in an evening; records are per Get, not per track, which helps.
  Failures count toward the 50.
- **No landing sentence on the Mac.** The VPN and "Library is the default"
  hints lived in it; check the source picker and VPN gate still say what
  they need to on their own.
- **Shared Remove/Clear.** Removing on one device removes for everyone; the
  confirm must say "from every device in the household".
- **Older peers.** A 5.2.1 device ignores `download_record`, so it neither
  shows nor writes history; mixed households see gaps until both update.
