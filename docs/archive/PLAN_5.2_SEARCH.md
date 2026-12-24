# 5.2: Search that is easy to use (plan)

Status: Search 5.2 review candidate on `search/5.2`. The code map and UI
review describe the 5.1.1 starting point. **2026-12-14: the server no
longer downloads (D13–D16); stage F (after the Order) lists what is left before 5.2.0.
Later the same day: both apps search and download Soulseek on their own,
online only while working, with a check between them and a kick backstop
(D20–D25, stages F8–F10).** [Verification and open acceptance checks](SEARCH_5.2_VERIFICATION.md).

## Contents

1. Why
2. Decisions
3. Code map (what exists, where, how big)
4. UI review: where Search departs from the rest of the app
5. Rules
6. Stages: S0 baseline · R groundwork · P no pages · M messages · E effort ·
   G look · C quality and conversion · O download anywhere
7. Order, checks, risks, open questions

## 1. Why

Search grew in layers: the Qobuz/Deezer port from the Flet app, Soulseek
bolted on (M0–M4), two redesign passes (`8750edb`, `ddd1999`), the 4.2 fold.
It works but is hard to use: pages of 35 results, Soulseek messages that
say too little, album hunts done by hand across dozens of near-identical
folders, every download landing on the phone, and FLAC as the only choice
when that's all Soulseek has.

## 2. Decisions (2026-12-13)

| # | Question | Decision |
|---|---|---|
| D1 | Conversion format | **Reuse the existing download quality tiers** (High / CD Quality / Hi-Res, `kQualityTiers`, default `general.default_quality`). The tier is what you end up with, whatever the source; conversion fills the gap (stage C) |
| D2 | Keep the FLAC after converting a download? | **No.** The converted file is the download |
| D3 | Per-device format | **Yes**: a setting in "Where your music lives", **synced across devices**, part of the network design (C7) |
| D4 | Soulseek on the server | **Reopened.** Offloading is the user's choice **in every download mode**: Qobuz, Deezer and Soulseek can each be downloaded by the phone, a Companion or the server. Supersedes PLAN_5.0 stage G being closed and SOULSEEK_INVESTIGATION D1 ("phone only") |
| D5 | Automatic fallback to another source | **No** (confirmed, see D9) |
| D6 | Convert on the phone only while charging | **No** |
| D7 | Qobuz/Deezer downloaded by the computer/server (PLAN_5.0 stage E) | **In 5.2** |
| D8 | Mac Companion as a Soulseek host | **In 5.2**, with the Linux server |
| D9 | Failures | **No automatic fallback; fail loudly**: notification + the row's state + the downloads list, with a manual "Try someone else" |
| D10 | How Soulseek is offloaded | **Amended by D20–D23**: either app searches; searching through the other app is allowed when it is already online (D23). Was: **Delegated for the job, not held.** Search stays where it is (the phone, or the phone for the Companion page). "Get" with *On: Server* hands the files to the host, which logs in, downloads, and logs out. No household session holder, no searching through a host |
| D11 | VPN on a host | **Use the VPN the host already runs** (ProtonVPN app, WireGuard, OpenVPN…), checked like the phone checks its own; no config handed to Mai-An |
| D12 | Scope of the look | **Only the searching experience** (header while searching, progress, results, rows, opening, long press, selection, downloads). The landing page and where the source picker sits are out of scope |

**Revised 2026-12-14.** D4, D7 and D8 are narrowed: the server is taken out
of downloading. Keeping a headless box that nobody watches on Soulseek
without ever exposing its address, and without throttling it, isn't
realistic. Spreading the work between the phone and a Companion, as the
user chooses, is what 5.2 keeps.

| # | Question | Decision |
|---|---|---|
| D13 | What the server does | **Superseded 2026-12-24 (5.3): servers and Linux run Soulseek too, behind the VPN check alone.** Was: **Stores, relays and streams. Never searches or downloads from Qobuz, Deezer or Soulseek, never logs in to them, never holds their credentials.** Follows the role (Settings → How your library works), not the operating system: a Mac set to the server role doesn't download either |
| D14 | Who downloads | **The phone or a Companion**, chosen per download ("On:") with a default per source in Settings. Supersedes D4/D7/D8 for the server; D8 stands for the Mac Companion |
| D15 | Who searches | ~~**Only the phone.**~~ **Superseded by D20.** Was: **only the phone.** A Companion never runs Qobuz, Deezer or Soulseek searches itself; its Search page keeps asking the phone (D10 unchanged) |
| D16 | Linux | **Superseded 2026-12-24 (5.3): servers and Linux run Soulseek too, behind the VPN check alone.** Was: The Linux build ships **no Soulseek engine and no VPN helper**; the host engine is built for `osx-arm64` only |
| D17 | How many products | **Two: the Android app and the Companion.** They mirror each other's features; the Mac does more of the heavy work (ffmpeg, conversion, bulk transfers). **The server is a Companion with features switched off** by the role, not a third product. Linux is the same Companion code compiled for Linux, **locked to the server role** at start-up (the switch can't change it there). Playback and provider code stay compiled in on Linux, unused and untested there |
| D18 | Hard edge for providers | **Superseded 2026-12-24 (5.3): servers and Linux run Soulseek too, behind the VPN check alone.** Was: A plain setting isn't enough for Qobuz, Deezer and Soulseek, because only macOS has a VPN check (`maian-vpn`). **One gate**: a provider download or login starts only if the role is Companion **and** the platform has a VPN check (macOS today); otherwise it fails loudly. Linux also ships without the engine and the helper (D16), so its Soulseek code has nothing to start |
| D19 | A Mac as the server | **Superseded 2026-12-24 (5.3): servers and Linux run Soulseek too, behind the VPN check alone.** Was: Allowed, with the same role switch, both ways. As the server it stores, relays, streams and runs library jobs (C5 conversion); it **stops playing and downloading**, hides Search and playback, and **deletes the provider logins it holds**. Switching back is one tap; logins come back with the next job the phone hands over. On switching it says: "As the server, this Mac won't play or download. Downloads will run on your phone or another Companion." No exceptions: a Mac that should store *and* download stays a Companion (a Companion already stores, relays and streams) |

**Revised again 2026-12-14: Soulseek on both apps.** Settles Q4 and Q5
(D15 vs D17). A household-wide seat or lease was considered and
**rejected**: if the Mac at home held it and the phone left without
switching, the phone couldn't search until the lease ran out. Instead,
Soulseek is online only while an app is actually working, so an app that
can't be reached is almost certainly offline from Soulseek too; when the
two can reach each other they check first; the server's own kick is the
backstop. The ban risk is two clients re-logging in a loop, and nothing
here can loop.

| # | Question | Decision |
|---|---|---|
| D20 | Who searches | **Both apps**, phone and Companion, each on its own: Qobuz, Deezer and Soulseek, behind D18's gate (Companion role + a VPN check). One place to do everything, on either device. Supersedes D15; the Mac's Search page no longer needs the phone |
| D21 | When Soulseek is online | **Only while that app is working**: a search on screen, a download or a delegated job running. Kill switches, each logging out at once: search idle (no search typed or open for a few minutes, the same wind-down as the phone's), job finished/failed/stopped, app hidden or quit (phone, as today), Companion window closed with no job running, Mac sleep, screen lock or user switch, VPN dropped or changed, role switched to server. The phone's existing *Stay online* (2 h max, reminder every 15 min) stays the only deliberate exception, shown like any login |
| D22 | Check before logging in | **When the other app is reachable, ask it first.** Each app announces its Soulseek state ("online, searching / downloading 4 of 12 / offline") on the link they already share, so both screens show it without asking. Before logging in, an app asks the other "are you on Soulseek?" (≈2 s timeout). **Yes** → the user chooses: *use it* (D23) or *take over* (it finishes or pauses its transfers, logs out, and this app logs in after the 30 s reconnect floor). **No, or no answer** → log in |
| D23 | Using the app that's online | Searching and downloading **through the other app** when it is already online: the Mac's page through the phone (as today, `search_rpc.dart`) and now the phone through the Mac. Downloads it fetches land on its own device and reach the other through the one library (grey there, download as usual) |
| D24 | Backstop: the kick | If Soulseek signs an app out because the account logged in elsewhere (the engine's `kicked` end, `KickedFromServer` in `Session.cs`), that app **never reconnects and never retries on its own**: it goes offline, pauses its job loudly ("Soulseek signed in on *Phone*: this job is paused · Resume"), and Resume goes through D22. A kick is reported as a kick, not as "the engine stopped" |
| D25 | One Soulseek in the code | **Reuse, don't port.** The C# protocol half (`src/Core`) is already shared; the macOS host build already speaks the same API v2 (search, downloads, shares, chat). The phone's Flutter-free Soulseek logic (session gates and kill switches, engine interface, models, result grouping, store, chat state) moves to `mai_an_core`; Android keeps a binder transport, the Companion gets a socket transport (today's `host_soulseek.dart`). Only the screens are written twice (Flutter on the phone, the Companion's JS page), reading the same shared refine, palette and messages |
| D26 | Where logins live | **One login per source for the household**, kept as a synced catalogue cell (`household_login`, key = source), AES-GCM sealed under a household key. Phones and Companions hold the key (traded over the pairing, `POST /api/v1/household-key`, wrapped under the bearer token; the older key wins and the cells are resealed); the server only relays ciphertext (D13). A change or removal on any device applies everywhere; existing phone and Companion logins migrate on first run. Supersedes the phone → Companion hand-over (`PUT /api/v1/download-credentials`), gaps 4 and 9, and F4's cable-or-encrypted-link rule |

## 3. Code map

### Phone: `mai_an_flutter/lib/`

| File | Lines | What it does | Notes for this plan |
|---|---|---|---|
| `search/search_controller.dart` | 1,384 | `SearchTabController`: source switching, per-source result cache, local matches, progress text, **pages** (`kSearchItemsPerPage = 35`, `currentPage`, `currentPageRows`), tree expansion and "load more" for artists, multi-select, 30 s previews, Soulseek search and download | Does six jobs; split in R2 |
| `search/search_screen.dart` | 1,498 | The page: `PageHeader` with a toolbar row, search bar, mode bar; results built as one eager `ListView(children:)`; floating `SearchOverlayCard`s with a hard-coded 68 px spacer; landing cards (new releases, most listened, library at a glance) | |
| `search/search_cards.dart` | 1,012 | `ConnectionSignal` (4 bars), `SearchOverlayCard`, skeleton rows, credentials/error banners, `NotificationsOffBanner`, `SearchSelectionBar`, `SearchResultRow`, `SearchPaginationBar` | Row redraws what `TrackRow` draws |
| `search/search_toolbar.dart` | 983 | `SearchToolbar` (source chip, signal, count, sort chip, filter button), `SourcePickerChip` + `showAnchoredMenu`, refine sheet, `FilteredEmptyState` | |
| `search/search_refine.dart` | 319 | `SearchRefine`, `SearchSort`, `SoulseekFormat`, quality keys; persisted per source | Duplicated in JS on the Companion |
| `search/search_result_menu.dart` | 287 | Long-press sheet: details card, Preview / Download / Select / user | Rebuilds its own rows instead of `MenuRow` |
| `search/local_search.dart` | 506 | `SearchViewMode` (tracks/albums/artists), library matches section | |
| `search/new_releases.dart`, `landing_controller.dart`, `search_history.dart` | 862 / 184 / 55 | Landing data and recent searches | |
| `soulseek/soulseek_results.dart` | 237 | Streams answers into tracks and **per-user** folders; maps files to result maps (`ui_title`, `ui_detail`, `slsk_file`…) | Grouping across users goes here (E1) |
| `soulseek/soulseek_session.dart` | 935 | Session, VPN gate, transfers, no-linger; `onCompleted` → `main.dart` runs a quiet library scan 3 s later | |
| `soulseek/soulseek_ui.dart` | 559 | `SoulseekDockPill`, Soulseek sheet (state, VPN line, **its own download list**, uploads) | |
| `soulseek/soulseek_models.dart` | 236 | `TransferState`: requested, queuedRemotely, transferring, completed, failed… | M1 maps these |
| `downloads/download_queue.dart` | 642 | Qobuz/Deezer/companion jobs, worker loop, workflow, history | Flutter-tied; needs a Flutter-free half (O6) |
| `downloads/quality_selector.dart` | 191 | The tier sheet (High / CD / Hi-Res), honours the default | Reused for every source (C1) |
| `downloads/download_dock.dart`, `ui/activity_pill.dart` | 430 / 479 | Download dock and the floating activity pill | Soulseek downloads are not shown here |
| `downloads/file_names.dart` | 45 | Naming of downloaded files | Not applied to Soulseek |
| `sources/*` | — | Qobuz/Deezer clients, `streamrip_search.dart` (search pages, "Load More" rows) | Move to core (O6) |
| `sync/search_rpc.dart` | — | Companion → phone search and downloads (Qobuz/Deezer/Soulseek) | Kept for D23 (use the app that's online); gains the reverse direction (phone → Mac) |

**App kit the page should use** (`lib/ui/`, `lib/library/`, `lib/settings/`):
`Tokens` (colours, radii, motion, spacing), `CategoryPalette` (accent-aware
colour roles), `PageHeader` + `HeaderAction` + `HeaderInsets`,
`GlassSearchBar`, `SlidingSegmented`/`ViewBar`, `GlassSurface` /
`showFrostedSheet`, `MenuRow` + `showChoiceMenu`, `FormatBadge`,
`TrackRow` (fixed `height = 64`), `TrackMenuCard`, `SelectionController`,
Library's `BrowseList` expandable tiles and `_Chevron`, Library's
`_ScanBanner`, `SettingsSection`/`SettingsTile`, `ActivityPill`.

### Soulseek engine: `soulseek_engine/src/`

Protocol half: `Session.cs`, `SessionCalls.cs`, `SessionChat.cs`,
`SessionShares.cs`, `Calls.cs`, `Chat.cs`, `ShareIndex.cs`, `UploadSlots.cs`,
`ServerConfig.cs`, `SafePath.cs`, `Json.cs`. Android half: `EngineService.cs`,
`CallbackProxy.cs` (binder), `VpnGate.cs`, `VpnRoutes.cs`, `MusicSink.cs`
(MediaStore, writes `Music/Soulseek/<peer folder>/<file>`),
`PermissionActivity.cs`. `RouteCoverage.cs` is pure and portable. The split
in O9 follows this line.

### Companion: `mai_an_mac/src/`

| File | Lines | Notes |
|---|---|---|
| `ui/page_search.dart` (JS) | 1,361 | Library / Qobuz / Deezer / Soulseek through the phone; **its own copy** of sort, filters and quality keys (`qualityKey`, `slskKey`, `SORTS`, `FORMATS`); silent caps (`slice(0, 120)`, `150`, `200`; online `limit: 50`); its own source colours |
| `ffmpeg.dart` | — | `Quality` profiles `original`, `aac_vbr_max`, `aac_320k`, `aac_256k`, `aac_192k` |
| `transfers.dart` | — | Transfers keyed by path + quality |

### Core: `mai_an_core/lib/src/`

`tagger.dart` (FLAC, MP3, M4A), `household.dart` (device records with `can`),
`sync.dart`, `copies.dart` (copies per device, last-copy rule).

### Tests today

`test/search_phase6a_test.dart`, `search_phase6c_test.dart`,
`search_refine_test.dart`, `search_rpc_test.dart`, `soulseek_test.dart`,
`soulseek_native_engine_test.dart`, `soulseek_shares_test.dart`,
`soulseek_chat_test.dart`; Companion tests; engine tools (`CallsTest`,
`ShareIndexTest`, `ChatTest`, `RouteCoverageTest`, `UploadSlotsTest`).
Known failing, not ours: `download_dock_test`, `scan_real_test`,
`settings_search_test`.

## 4. UI review: where Search departs from the rest of the app

The yardstick is the Library tab: the most used, most polished screen, and
the one Search results already imitate.

| # | Finding | Where | Fix (stage) |
|---|---|---|---|
| U1 | **Header while searching is built differently from Library.** Library: title + caption (count) + header actions (sort menu, refresh, settings) + search bar + view bar. Search with results: the toolbar row (source chip, signal, count, sort chip, filter button), the bar, the mode bar | `search_screen.dart` build, `search_toolbar.dart` | While results show: count → header caption, sort → a `HeaderAction` menu like Library's `_sortMenu`, filter → `HeaderAction` with a badge, Tracks/Folders → `ViewBar`. The source chip stays where it is (D12) (G1) |
| U2 | *(out of scope, D12)* Where the source picker sits stays as it is | | |
| U3 | **4-bar `ConnectionSignal`** is a Flet leftover; nothing else in the app uses signal bars | `search_cards.dart` | Gone; status lives in the source menu rows and M's cards |
| U4 | **Floating progress cards** sit over the results with a hard-coded 68 px spacer; Library shows long work as a banner in the header (`_ScanBanner`: tinted edge, `LinearProgressIndicator`, one status line) | `SearchOverlayCard`, `search_screen.dart` | Search progress and preview progress become a header banner in `_ScanBanner`'s style (shared widget `ProgressBanner`), with Stop (M2) |
| U5 | **Results built eagerly**: one `ListView(children:)`, variable-height rows. Library uses `ListView.builder` with `itemExtent: TrackRow.height` | `_buildSearchResults` | `CustomScrollView` + `SliverList.builder` / fixed extent for flat rows (P1) |
| U6 | **`SearchResultRow` re-draws `TrackRow`** by hand, so they drift (paddings, badge, playing tint) | `search_cards.dart` | One row: `TrackRow` gets a trailing slot and a subtitle builder; Search passes its download button, source count and availability dot (G2) |
| U7 | **Two expandable-row designs.** Library's albums/artists open inline with `BrowseList` tiles and a turning `_Chevron`; Search has its own tree with `depth * 16` indents and "Load more" rows | `SearchResultRow`, `browse_view.dart` | Search folders/albums/artists open inline with Library's tiles and chevron (G3). Multi-source details stay in the long press |
| U8 | **Two selection systems.** Library: `SelectionController`; Search: its own selection set and `SearchSelectionBar` | `search_controller.dart` §Multi-select | Search uses `SelectionController`'s pattern and the Library's selection bar look (R2, G4) |
| U9 | **Long-press sheet rebuilds rows** instead of `MenuRow` / `TrackMenuCard` | `search_result_menu.dart` | Built from `MenuRow` and a `TrackMenuCard`-style card (G5) |
| U10 | **Source colours clash and disagree.** Phone: Soulseek `0xFFFFD60A` = the default accent yellow (hard-coded in `soulseek_ui.dart` and `download_dock.dart`), Qobuz amber, Deezer purple, all fixed (ignore `CategoryPalette`'s harmonised style). Companion: Qobuz blue `#4C8DFF`, Deezer `#B26BFF`, Soulseek green `#3DBE7A` | `tokens.dart`, `soulseek_ui.dart`, `download_dock.dart`, `page_search.dart` `SOURCES` | Source colours become palette roles (`context.source('soulseek')`), harmonised with the accent like the library categories; the Companion uses the same values (G6) |
| U11 | **Two download lists.** Qobuz/Deezer go to the download dock and activity pill; Soulseek transfers only appear in the Soulseek sheet | `download_dock.dart`, `soulseek_ui.dart` | One downloads list with a source badge, jobs on other devices included; the Soulseek sheet keeps session, VPN and uploads (G7, M4) |
| U12 | **Soulseek downloads land raw**: `Music/Soulseek/<the peer's folder>/<file>`, untagged, not named like other downloads, picked up by a quiet scan | `MusicSink.cs`, `main.dart` `onCompleted` | One after-download pipeline for every source: check → convert (tier) → tags/cover → name and file → catalogue (C2) |
| U13 | **A header action that comes and goes**: the wishlist bookmark appears only for Soulseek with a query, shifting the other actions | `search_screen.dart` | Wishlist in the empty state and the long press (E7) |
| U14 | **Empty and error states** are a 12 px dim line, a banner or a full-page error depending on path | `_appendTypedResults`, `SearchErrorState`, `SearchErrorBanner` | One empty-state component with icon, sentence and one action, used by all causes (M3) |
| U15 | *(out of scope, D12)* The landing page is unchanged | | |
| U16 | **Companion caps lists silently** (120/150/200 rows; 50 online results) | `page_search.dart` | No caps; a virtual list or "Show more" with counts (P5) |
| U17 | **Ranking and filters exist twice** (Dart and JS) and can disagree | `search_refine.dart`, `page_search.dart` | The phone (or a host) sends results already grouped, scored and filtered; the page only draws (R3) |
| U18 | **Results are untyped maps** (`Map<String, Object?>` with `ui_title`, `ui_detail`, `slsk_file`…) | everywhere in `search/` | A typed `SearchResult` (source, kind, title, subtitle, quality, size, sources, owned…) with a map adapter while migrating (R1); also what jobs serialise (O2) |

**Still open on the Pixel (S0, 2026-12-14).** All 18 §5a device checks, the before captures and the timed album hunt await USB device access. The Mac fixture reproduced the source views and showed that a light OS request still renders the app’s dark theme. [Per-check outcomes and screenshots](images/search-5.1/README.md)

## 5. Rules

1. **Every download runs behind a VPN, fail-closed, on whichever device runs
   it** (D11). Each device checks the VPN it already has, as the phone does
   today: all public IPv4 routed through it, sockets bound to it, re-checked
   on every network change; if it drops, the download stops at once (O3).
2. **Soulseek is online only while an app is working** (D21). Either app
   may search and download (D20). The network allows one login per
   account: when the two apps can reach each other they check before
   logging in (D22); when they can't, the kick is the backstop and never
   loops (D24). No household-wide seat or lease.
3. **Loud visibility, no linger, wherever Soulseek runs.** While either app
   is logged in, both show it (notification + pill on the phone, the
   Companion page on the Mac: "Soulseek: online on *Mac* · downloading 4 of
   12"), each with Stop and Take over. Every kill switch logs out at once.
4. **Fail loudly** (D9): a failed download is never retried on its own; it
   says why (notification, row, downloads list) and offers Try someone
   else.
5. **The tier decides the result** (D1). Converting never makes a file
   better than its source; a converted download replaces its original (D2).
   Converting **existing** songs asks first if it would remove the
   household's only lossless copy.
6. **Search uses the app's kit**, never its own copy of a component the
   Library or Settings already has (section 4).
7. Mac parity, same confirmations; plain words.

## 6. Stages

Branch `search/5.2`, one commit per step, tests with each.

### S0: baseline on the Pixel

| # | What | Done when |
|---|---|---|
| S0.1 | The never-run checks in `SOULSEEK_M3_M4_PLAN.md` §5a, on the real network | Each row ✅ or added to section 4 |
| S0.2 | "Before" screenshots: each source, searching, results, folder open, long press, download dock, Soulseek sheet, 340 px, light theme | `docs/images/search-5.1/` |
| S0.3 | Time an album hunt on Soulseek, counting taps and dead ends | A number to beat |

### R: groundwork (no visible change)

| # | What | Notes |
|---|---|---|
| R1 | **Typed `SearchResult`** with `fromMap`/`toMap`, used by new code; old map readers migrated file by file (U18) | Serialisable for jobs (O2) and RPC |
| R2 | **Split `SearchTabController`**: `SearchSources` (which, credentials, where it runs), `ResultList` (refine, grouping, stable order, visible rows), `PreviewPlayer`, selection via a `SelectionController`-style class; the controller composes them | Each piece gets its own test file |
| R3 | **Ranking and grouping in one place**: `search_refine.dart` + E1/E2 logic move to `mai_an_core` (pure Dart); the RPC sends grouped, scored rows; the Companion JS stops sorting and filtering on its own | Removes U17 |
| R4 | **Shared widgets** pulled out of Library: `ProgressBanner` (from `_ScanBanner`), Library's expandable tile and chevron made public, `TrackRow` trailing slot | No visual change in Library (golden or widget test) |

### P: no more pages

| # | What | Notes |
|---|---|---|
| P1 | **One lazy list**: drop `kSearchItemsPerPage`, `currentPage`, `totalPages`, `setPage`, `SearchPaginationBar`; `CustomScrollView` with slivers (local matches, results), fixed extent for flat rows (U5) | |
| P2 | **Qobuz/Deezer load more** near the end of the list; artists' "Load more" rows too | `streamrip_search.dart` pages per request |
| P3 | **Soulseek results stop jumping**: on-screen rows keep their place; better matches gather behind "N better matches — show"; one re-sort at the end if the user hasn't scrolled | Fixes §5's open "reshuffle" |
| P4 | Position kept per source and view; scroll-to-top; view bar pinned | |
| P5 | Companion page: no caps, same behaviour (U16) | Parity |

Done when: no page bar anywhere; 2,000 rows scroll smoothly on the Pixel;
streaming never moves the row under the finger.

### M: messages that say what is happening and what to do

One vocabulary, `lib/search/search_messages.dart` (strings mirrored on the
Companion page through the RPC, not copied).

| Situation | Message and action |
|---|---|
| Soulseek search running | Header banner (U4): "Asking Soulseek… 34 people, 812 files" + Stop; ends "Done — 34 people answered" |
| No answers | "Nobody shared anything matching *x*." + tips (fewer words, no year or format) + Save to wishlist |
| VPN off / offline | Names what's missing on the device that would run it ("The server's VPN is down") + one button that fixes or explains |
| Waiting on the peer | "In *user*'s queue, position 14" + Try someone else |
| Peer offline / refused / too many files | **Fails loudly** (D9): OS notification "Couldn't get 3 files from *user*: they went offline", the row turns red with the reason, the downloads list keeps it until dismissed; Try someone else. Nothing retries on its own |
| Stalled | 60 s without bytes: "Stalled" + Try someone else (still no automatic switch) |
| Running elsewhere | "Downloading on *Server* — 4 of 12" |
| Host can't run it | Loud, same as a failure: "*Server* can't download now: its VPN is off" + Download on this phone instead |
| Done | Where and in what format: "Saved on Server · AAC 320" |

| # | What |
|---|---|
| M1 | Every `TransferState` and engine end/fail reason → one line + one action; table-driven tests |
| M2 | Header progress banner for search and preview (replaces `SearchOverlayCard`) |
| M3 | One empty-state component for every cause (U14) |
| M4 | Download list, OS notification, Companion page: same strings, including jobs on other devices |
| M5 | ⓘ sheets (Settings' info-button pattern) for queue, free slot, lossless, bitrate, tier, "runs on" |

### E: less effort to get an album

| # | What | Notes |
|---|---|---|
| E1 | **Same release across people → one result**: matching file lists (cleaned names, count, sizes within a few %, format) fold into "Album · FLAC · 7 sources"; tracks likewise | `mai_an_core` (R3); strict rule, tests with near-misses |
| E2 | **Best source picked**: matches the tier (C1) ≫ free slot ≫ short queue > speed; "Choose source…" in the long press | Pure function |
| E3 | **Try someone else** (manual only, D9): next source in the group for that file; offered on every failure | |
| E4 | Non-audio hidden; folders with numbering gaps marked "incomplete", ranked lower | |
| E5 | Ownership on Soulseek results, so "Hide what I already have" works there | |
| E6 | Go online from the search box: offline → M3's card with Go online in place | Gates unchanged |
| E7 | Wishlist: "Save to wishlist" in the empty state and the long press instead of a header icon that comes and goes | Recents unchanged (D12) |

### G: the look, in the app's style

Scope: what you see while searching (D12). Mock-ups from the S0.2
screenshots first (one artifact page, phone and Companion side by side),
agreed with the user, then code.

| # | What | Fixes |
|---|---|---|
| G1 | **Header while searching, like Library's**: title "Search" + caption ("812 results"); actions: sort menu, filter (badge), settings; the source chip where it is today (without the signal bars); the search bar; `ViewBar` for Tracks / Albums / Artists or Folders / Tracks; the progress banner under it. The "On:" choice (O1) lives in the tier sheet and the Get button, not in the header | U1, U3, U4 |
| G2 | **Rows are `TrackRow`s**: format badge in three tones (hi-res / lossless / lossy, from `FormatBadge`), title, "artist · album" or "artist · N files", trailing: source count, availability dot (free slot / queue / offline), owned tick, download button with a progress ring | U6 |
| G3 | **Albums, folders, artists open inline** with Library's tile and chevron; the tracklist under it; "Get album" at the end of the open folder showing tier and device ("Get · High · on Server") | U7 |
| G4 | **Selection** looks and behaves like Library's (same bar, same tick, same long-press entry) | U8 |
| G5 | **Long press** from `MenuRow` + card: quality, size, length, sources (for a group), the user, Preview, Get, Choose source, Try someone else, Save to wishlist, Select | U9 |
| G6 | **Source colours** as `CategoryPalette` roles (harmonised with the accent when that style is on; Soulseek no longer the accent's own yellow); the Companion reads the same values | U10 |
| G7 | **One downloads list** (dock + activity pill) for every source and device; the Soulseek sheet: session, VPN, "online on…", uploads, community | U11 |
| G9 | 340 px screens, light theme, glass opacity extremes (0.15 and solid), motion timings from `Tokens.motion*` | |
| G10 | Companion page gets the same results anatomy (caption, sort/filter, rows, inline open, banner) | Parity |

### C: one quality choice for every source, conversion to fill the gap

**Tiers (D1)**: the existing tier sheet and default apply to Soulseek too.

| Tier | Qobuz / Deezer (unchanged) | Soulseek |
|---|---|---|
| **High** | MP3 320 from the service | Prefer lossy ≥ 320 kbps; if only lossless, download it and **convert to AAC 320** |
| **CD Quality** | 16-bit FLAC | Prefer 16-bit lossless; if only 24-bit: convert to 16-bit/44.1 FLAC where ffmpeg runs; on the phone keep the 24-bit file and say so (no resampler on Android) |
| **Hi-Res** | 24-bit FLAC (Deezer: 16-bit) | The best copy found, as it is |

Converting never makes a file better: a 256 kbps MP3 stays as it is under
High. For Soulseek the sheet's High line reads "MP3 / AAC 320 kbps
(converted if needed)".

**Where conversion runs:** phone: `MediaCodec` + `MediaMuxer` (AAC-LC in
M4A), no ffmpeg in the APK, one file at a time, pauses on low battery, not
limited to charging (D6). Companion/server: ffmpeg through the existing
`Quality` profiles (`aac_320k` = High) plus a 16-bit FLAC profile.

| # | What | Notes |
|---|---|---|
| C1 | **Tiers for Soulseek**: the tier sheet (`showQualitySelectorBatch`) or the default; E2 scores by it; the long press says "will be converted to AAC 320" when it applies | |
| C2 | **One after-download pipeline for every source** (U12): verify → convert to tier → tags and cover (tagger; tags read from the source file, folder names as fallback) → name with `file_names.dart` into the library folder → catalogue. Soulseek's raw `Music/Soulseek` files go through it; the 3 s quiet scan goes | The engine keeps writing to its own folder; Mai-An moves the result |
| C3 | **Phone encoder** (`TranscodeBridge.kt`, `lib/convert/`): file in, file out, progress, cancel; output checked (decodes, duration within 0.5 s) before the original is removed (D2) | In the download foreground service |
| C4 | **Host conversion** with ffmpeg profiles; 16-bit FLAC profile added | Mac/core tests (ffmpeg in CI) |
| C5 | **"Convert…" for library songs** (long press on song/album/artist/selection): tier or profile; on the phone or as a job on a host; replaces that device's copy; asks first if it would remove the only lossless copy | Companion parity |
| C6 | **One format table** in `mai_an_core`: Original, Hi-Res, CD (16-bit FLAC), High (AAC 320), AAC 256, AAC 192, AAC VBR; used by tiers, transfer profiles and labels | Replaces `_qualityLabels` in `sync_manager.dart` and the tier subtitles |
| C7 | **Per-device format (D3)**: Settings → "Where your music lives" → each device "Keep files here as: Original / CD / High / AAC 256 / AAC 192", synced with the household (device records / layout settings), shown on the Network page. Copies sent to a device are converted by the sender when it has ffmpeg, else by the receiving phone; downloads made on a device follow its rule. **A lossy copy never counts as a copy of a lossless file for the last-copy rule** | Network design |

### O: download anywhere (offload)

> **2026-12-14 (D13–D16):** "the server" below now means **a Companion**.
> O9's Linux builds and O3's Linux checks (`SO_BINDTODEVICE`, namespaces)
> leave the release; the server rejects jobs and credentials (F1).

Every download mode can run on the phone, a Companion or the server (D4,
D7, D8). Offloading **delegates a download**; it doesn't move search or
change how Soulseek works (D10). Search stays where it is today.

**Shared**

| # | What | Notes |
|---|---|---|
| O1 | **"On:" choice** in the tier sheet and on the Get button ("Get · High · on Server"): This phone / each reachable computer whose record can download that source. Default in Settings → Search, per source, synced | Records' `can.download` becomes a list of sources |
| O2 | **A delegated download is a job** (PLAN_5.0): a synced entry addressed to a device: source, typed item(s) from R1 (for Soulseek: user + exact file paths + sizes, as found by the phone's search), tier. The phone may leave; the result arrives as a song (grey on the phone unless its rule keeps it). Live progress when connected, else at sync; Stop from any device | Jobs table in `mai_an_core` |
| O3 | **Host VPN check (D11)**: the host uses the VPN it already runs. Before each job and on every network change it checks, like the phone's `VpnRoutes`/`RouteCoverage`: a VPN interface is up, all public IPv4 routes through it, DNS is covered; the download's sockets are bound to that interface (macOS `IP_BOUND_IF`, Linux `SO_BINDTODEVICE`). If any check fails, the job stops at once and fails loudly (M) | `RouteCoverage.cs` is pure and portable; Dart port for Qobuz/Deezer |
| O4 | **Credentials** sync encrypted to paired devices only, never in backups or exports | Test PLAN_5.0 Q4: one Qobuz/Deezer account from two places |
| O5 | **Download on this phone instead**: offered when the chosen device can't (offline, VPN off) | One tap, loud message first |

**Qobuz and Deezer on a host (PLAN_5.0 stage E)**

| # | What |
|---|---|
| O6 | Clients to `mai_an_core`; the download queue's workflow gets a Flutter-free half (no visible change) |
| O7 | The host runs Qobuz/Deezer jobs behind O3 into its library, through C2's pipeline and C7's rule. Search still runs on the phone, as today |

**Soulseek delegated to a host (D10)**

| # | What | Notes |
|---|---|---|
| O9 | **Engine split**: the protocol half (section 3) into a shared project; the Android half stays; a host build (`linux-x64`, `linux-arm64`, `osx-arm64`) that the Companion starts for a job, over a local socket with the same API v2 calls/events; a file sink instead of MediaStore | Engine updates shipped like the APK (signed, version-checked) |
| O10 | **Replaced by D22 + D24** (check before login, kick backstop). Was: **Hand-over for one login per account**: when a Soulseek job is sent, the phone finishes (or the user stops) its own transfers, logs out, and the job goes; the host logs in, downloads exactly the listed files from the listed users, and logs out. If the phone goes online again meanwhile, the host's job pauses loudly ("Soulseek is in use on your phone") rather than kick the phone | No household-wide state beyond the job itself |
| O11 | **Folded into D21–D22** (kill switches, announced state on both apps). Was: **Visibility and no linger** (rule 3): the phone's notification and pill while a host is logged in for a job, with Stop; the host logs out the moment its job ends or fails | |
| O12 | **Sharing while a host is logged in**: the official server refuses an account with nothing shared (step 8.4), so the host shares its own `Soulseek Share` folder during the job; upload slots as on the phone; uploads don't extend the login (Q4 of the M3/M4 plan) | `ShareRequirement` |
| O13 | **Mac Companion as host (D8)**: same engine build, same O3 check against the Mac's VPN app | In 5.2 |
| O14 | Companion page: the On: choice, jobs, "Server is downloading…" | Parity |

## 7. Order

1. **S0**, **R1–R4**.
2. **P** + **M** (same files).
3. **G1–G6** with **E1–E2** (rows, grouping and inline open are one
   design), after the mock-ups are agreed; then **E3–E7**, **G7**, **G9**,
   **G10**.
4. **C1–C3, C6** (tiers for Soulseek, one pipeline, phone conversion).
5. **O1–O4, O6–O7, C4** (jobs, host VPN check, Qobuz/Deezer on a host, host
   conversion).
6. **O9–O12** on the Linux server and **O13** on the Mac.
7. **C5, C7, O5, O14**.

All of it is 5.2.0, batched, no version bump until the user says. Steps 1–4
are a natural cut if the user wants an earlier release.

### F: finishing 5.2 (review 2026-12-14)

All stages were built on `search/5.2` up to `f009fb0`. The review found
the server still downloading by design (now reversed), Soulseek on the Mac
missing in practice, and no device checks.

| # | What | Done when |
|---|---|---|
| F1 | **The role decides, Linux is locked** (D13, D17–D19): `role` returns server on Linux whatever the setting says (today headless only *defaults* to server, `server.dart` `get role`); D18's gate in one place in front of the download runners and the credential vault; with the server role `_downloadCapabilities` is empty, provider/Soulseek jobs addressed to it fail loudly ("Servers don't download: choose the phone or a Companion"), credentials sent to it are refused, stored ones deleted on the switch; a job **running** when the role flips stops loudly and the Soulseek login is released; the Mac's page hides Search and playback in the server role and shows D19's line on switching; the Linux bundle and Docker image drop `soulseek/` and `maian-vpn`; CI drops the Linux engine builds and the Linux namespace VPN tests (code stays). Library conversion jobs (C5) stay allowed | One unit test per rule, on any OS; `make_linux.sh` output has neither file |
| F2 | **Soulseek on the Mac for real**: an Ed25519 key for the host engine, kept beside the APK release key (never in the repo); `make_app.sh` builds and signs the `osx-arm64` engine on every build; `--release` fails if the engine is missing instead of skipping it; `build-host.sh` defaults to `osx-arm64`. The Companion says why Soulseek isn't offered ("engine missing", "VPN off") rather than dropping it from the list | The installed app has `Resources/soulseek`; the Mac's record lists `download:soulseek` |
| F3 | **The choice is visible**: the Get button and the end of an open album read "Get · High · on *Mac*"; "On:" lists only the phone and Companions; the Settings default likewise; the M strings say the device's name, never "Server" | Widget tests; the Companion page matches |
| F4 | ~~Superseded by D26/F11.~~ **Credentials reach the Companion on any link**: today they go only over the remote (iroh) tunnel, so a Mac reached on Wi-Fi or USB without it fails. Either start the tunnel for the hand-over or allow the paired, authenticated LAN/USB link; the failure names what's missing | A Qobuz job from the Pixel on Wi-Fi with Stay reachable off |
| F5 | **Mock-ups agreed** (G): the user hasn't seen them. Show the 5.2 screens beside the 5.1 ones; changes go here as F5.x | The user's go-ahead |
| F6 | **CHANGELOG**: `[Unreleased]` is empty; write the 5.2 entries | |
| F7 | **On the Pixel and the Mac, with the user**: a Qobuz album and a Deezer album on the Mac; Soulseek searched **and** downloaded on the Mac by itself (phone off); the phone asking while the Mac is online (use it / take over); the phone out of reach logging in while the Mac downloads (the Mac is kicked once, pauses loudly, doesn't reconnect); each D21 kill switch on the Mac (idle, window closed, sleep, lock, VPN off); Mac VPN off before and during a job (loud failure, no bytes outside); a peer dropping mid-album (Try someone else); a FLAC album as High on the phone; the 18 S0 checks and the timed album hunt | Each row ✅ in SEARCH_5.2_VERIFICATION.md |

| F8 | **One Soulseek in the code** (D25): move the Flutter-free parts of `mai_an_flutter/lib/soulseek/` (`soulseek_engine.dart`, `soulseek_models.dart`, `soulseek_platform.dart`, `soulseek_results.dart`, `soulseek_store.dart`, the logic of `soulseek_session.dart` and `soulseek_chat.dart`; `ChangeNotifier` replaced by a plain listener) into `mai_an_core`; the phone keeps its binder transport and its widgets; `host_soulseek.dart` becomes the socket transport behind the same engine interface; the per-job runner (`soulseek_download_runner.dart`) uses the shared session | Phone Soulseek tests pass unchanged against the moved code; Companion tests drive the shared session over the fixture server |
| F9 | **Soulseek in the Mac app** (D20, D23): the Companion's Search page searches Soulseek with its own engine (results, grouping, folders, wishlist as on the phone), downloads into its library through C2; a Soulseek panel on the Mac (state, VPN line, uploads, Stop / Take over); "through *Phone*" or "through *Mac*" when the other app is online (D23), with `search_rpc.dart` gaining phone → Mac | The Mac finds and gets a Soulseek album with the phone off |
| F10 | **Online only while working, check, kick** (D21, D22, D24): the Mac's kill switches (idle, window closed with no job, sleep, lock, user switch, VPN, role); the announced state and the "are you on Soulseek?" check on the link, both ways, ≈2 s timeout; `kicked` becomes its own offline reason on the phone (today folded into `engine` in `soulseek_session.dart` `_onEngineEnded`) and on the Mac, never reconnected, job paused loudly; Resume goes through the check | Unit tests per kill switch; fixture-server test: two clients on one account, the kicked one stays offline and no third login happens |
| F11 | **One household login; the Companion searches on its own** (D20, D26): `mai_an_core/lib/household_logins.dart` (key, sealed cell, publish/apply/remove step); the Mac's Settings → Logins for Qobuz, Deezer and Soulseek; `mac_online_search_rpc.dart` so the Mac's Search page searches, previews and downloads Qobuz/Deezer itself, the phone only when the Mac can't; the phone's `household_login_bridge.dart` mirrors its settings into the cells and back; the hand-over and its texts removed | Core, Mac and phone tests; a Qobuz album found and got on the Mac with the phone off |

Order: F1, F2, F3, F4, F6, F8, F9 and F10 without the user; then F5 and
F7 with the user and the Pixel. 5.2.0 when F7 passes. If F7 drags, the
cut in gap 12 still applies (Soulseek on the Mac, F8–F10, as 5.2.1).

## Checks

- Every step: `flutter analyze`; the Search/Soulseek tests plus new ones;
  core and Companion tests (ffmpeg in CI); the demo for page changes.
- R4: Library looks the same (widget tests on `TrackRow`, the banner, the
  expandable tile).
- Engine host build: `CallsTest`, `ShareIndexTest`, `ChatTest`,
  `RouteCoverageTest` on Linux and macOS; a Soulfind job run on the Mac and
  in a Linux VM.
- O3: with the VPN off, half-up (split tunnel), and dropped mid-job, a job
  never sends a byte outside the VPN (checked from the host's socket table,
  as on the phone in step 8.5).
- On the Pixel, real network, the user present: S0 again and S0.3 timed
  again; the search screens against the mock-ups at 340 px and in light
  theme; a FLAC album as High on the phone (time, battery, tags, cover,
  analysis, where it's filed); the same album delegated to the Mac and found
  on the Mac by itself; the phone logging in while the Mac downloads, in reach
  (check: use it / take over) and out of reach (Mac kicked once, pauses
  loudly, stays offline);
  a peer going offline mid-album (loud failure, Try someone else works).

## Risks

- **VPN leaks on a host**: the host doesn't own its VPN (D11), so the check
  must be as strict as the phone's and run on every network change; tests
  for split tunnels and a VPN that drops mid-job.
- **One login per account** (D21–D24): when the apps can't reach each other
  one may kick the other once; the kicked side never reconnects by itself,
  so it can't become a re-login loop. Tested with the fixture server (F10).
- **Grouping mistakes** (E1): strict rule, sources visible, Choose source.
- **Refactor breaking Library** (R4): Library widget tests before and after.
- **Phone AAC quality**: fine at 320/256; nothing below 192.
- **Size of the release**: see Order.

## Open questions

From the 2026-12-14 review (recommendation first):

- ~~Q1. A Mac set to the server role~~ → D19.
- Q2. A Companion's download lands in **its own library**, then is copied to the server like any other song under the household's layout. *Recommended: yes, no special path.*
- ~~Q3. The Linux host-engine and VPN code~~ → D17: compiled in, unused; only the Linux engine builds and Linux-only VPN tests leave CI.

## Review of this plan (2026-12-14)

A critical read of D13–D19 and stage F, for the next session. Each item
says what's missing and what to do; Q-items need the user.

**Contradictions to settle first**

- ~~**Q4. "Mirror each other" vs "only the phone searches" (D15 vs D17).**~~
  **Settled → D20 (both search), D23.**
  The Mac parity rule says the Mac may do anything the phone can; D17 says
  the two mirror each other's features. D15 says a Companion never
  searches Qobuz, Deezer or Soulseek, so the Mac's Search page is dead
  without the phone. A Mac in the Companion role has the VPN check (D18),
  so searching there is technically as safe as downloading. Options:
  (a) keep D15: simpler, one Soulseek login to manage, the Mac's Search
  needs the phone; (b) let the Companion search too, behind D18's gate:
  true parity, but two places that may log in to Soulseek (Q5).
  *Recommended: (a) for 5.2, (b) as a later minor if wanted.*
- ~~**Q5. Soulseek's one login per account.**~~ **Settled → D21, D22, D24**: the phone uses the Mac while it is online, or takes over. While the Mac runs a
  Soulseek job the phone must stay logged out (O10), so **the phone can't
  search Soulseek during a Mac download**. Fine for "send an album to the
  Mac and walk away", annoying for "keep browsing while the Mac
  downloads". Accept for 5.2 and say it plainly in the UI ("Soulseek is in
  use on *Mac* until its job ends · Stop")? *Recommended: accept, say it.*

**Gaps in stage F**

1. **Jobs waiting on an offline Companion.** A job addressed to a Mac
   that is asleep or off sits in the catalogue. D9 says fail loudly, but
   nothing says when a *waiting* job becomes a failure. Add: "Waiting for
   *Mac*" on the row and in the pill from the start, with Stop and
   "Download on this phone instead"; no silent expiry. Check what the code
   does today (`addressed_download_runner.dart`, `household_downloads.dart`).
2. **The Mac sleeping mid-job.** Lid closed or idle sleep stops a
   download. Check whether the Companion holds a power assertion
   (`caffeinate`-style) while a job runs; if not, add one, released when
   the job ends.
3. **Unpairing and lost devices.** F1 deletes logins when the role
   changes, but not when a Companion is **unpaired or removed from the
   household**. Add: unpair = delete that Companion's provider logins, and
   the phone stops sending them.
4. **Logins kept on the Mac at all.** They are stored (Keychain on macOS,
   owner-only files elsewhere, `download_credentials.dart`) although the
   phone sends them with every job. Decide: keep them for the job only and
   delete at the end (safer, nothing to wipe later), or keep them (needed
   only if a job resumes after the phone is gone). *Recommended: keep only
   while that Companion has unfinished jobs.*
5. **One Qobuz/Deezer account from two places** (PLAN_5.0 Q4) was never
   tested. If Qobuz ends the phone's session while the Mac downloads, the
   phone's playback or search breaks. Add to F7, and the message to show if
   it happens.
6. **The Mac's VPN check against real VPN apps.** Verified only with
   fixtures and a simulated revocation. F7 must cover ProtonVPN's app (its
   split tunnelling and kill switch both on and off), a WireGuard app, and
   IPv6: sockets are IPv4-only, but check that DNS can't go out over IPv6.
7. **The server itself has never run for real.** Linux and Docker have
   only been smoke-tested in CI (PLAN_5.0 memory: "never run"). D17 makes
   the server the place the library lives, so before 5.2.0: one real Linux
   box (or VM) as the household's server, the Pixel and the Mac syncing,
   streaming and relaying through it. Not provider features, by design.
8. **Signing key for the Mac's engine** (F2). Losing it means no engine
   updates; the other developer needs to build without it. Add: a dev key
   for local builds (auto-generated, accepted only by dev builds), the
   release key beside the APK key, and both written into
   `docs/RELEASING.md`.
9. **"No logins re-entered" depends on the phone.** If the phone is lost
   or reset, Companions have nothing to download with until the logins are
   entered on the new phone. That's acceptable, but Settings on the Mac
   should say where logins live ("Entered on your phone; sent to this Mac
   for each download").
10. **The verification doc still lists server jobs** as acceptance checks
    (`SEARCH_5.2_VERIFICATION.md`, "server and Mac jobs"). Rewrite it to
    F7's list when F starts.
11. **Older plans still say the server downloads**: PLAN_5.0 stage E,
    SOULSEEK_INVESTIGATION D1, HOST.md, the O section above. Add a
    one-line "superseded by PLAN_5.2 D13" at the top of each, so the other
    developer doesn't build from them.
12. **Size of the release.** 5.2 already carries a new look, conversion,
    grouping and offload. If F7 drags, a natural cut is: ship 5.2.0 with
    Qobuz/Deezer on the Mac, Soulseek on the Mac as 5.2.1 once F2 and its
    Pixel checks pass. Decide when F7 starts, not now.

**Suggested order for the next session:** Q4 and Q5 are settled (D20–D25);
F1 (with gaps 3, 4), F2 (with 8), F8, F9, F10, F3, F4, gaps 1–2 and 11, F6;
then F5, F7 (with 5, 6, 7) with the user.

**Done (2026-12-14):** F1, F2, F8, F9, F10. Choices made in F10: Stay online
keeps Soulseek through a screen lock or user switch, never through sleep; a
kicked, taken-over or asleep job ends as a failed job with Resume, which queues
its unfinished files as a new job `<uid>-r` after the D22 check; "Use it there"
only closes the dialog, since searches already go through the online app (F9).
Next: F3.

**Done (2026-12-14, later):** F3 (96c0bed), F4 (3d65f20: logins only over
the cable, which reaches the Mac on loopback, or the encrypted link; the
phone enrolls for the link when the Mac offers it), gaps 1–2 (e79e12e:
waiting jobs say so and move to the phone after a stop; download jobs hold
the sleep lock), gap 11 (superseded notes in PLAN_5.0, SOULSEEK_INVESTIGATION
and HOST.md), F6 (CHANGELOG `[Unreleased]`). Left: F5 and F7, with the user.

**Done (2026-12-14, evening):** F11 (D26): one household login sealed in
the catalogue, the Companion's own Qobuz/Deezer search and Settings → Logins;
F4's hand-over removed. Left: F5 and F7, with the user.
