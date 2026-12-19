# Search 5.1.1 before the 5.2 changes

> Historical record. Qobuz and Deezer, shown below, were removed from every
> app in 5.3 (see the README's "Qobuz and Deezer: removed").

On 2026-12-14 the Search baseline ran on the Mac from `search/5.2` at `e0fdde71efb9e5f8b1616a47a5def8c8ae231cba`. Its only change from upstream `master` at `b600b68ef13e566061878f13125bd549ce32c8c7` was the 5.2 plan. The Flutter app at both refs is 5.1.1+23.

**The Pixel baseline is open; nothing here is hardware evidence.** The physical Pixel is with Chris and Raúl cannot provide it, so S0.1–S0.3 on the device stay outstanding until Chris runs them. The images under `fixture/` are Mac renders with synthetic data, labelled as such ([fixture/README.md](fixture/README.md)); device captures go under `pixel/`. ADB listed zero devices, USB discovery found no Pixel, and ADB mDNS found no wireless service. Orca had no paired runtime. After the Mac Companion 5.1.1 update, its local API reported zero live devices. There was no installed Android emulator or AVD in the discovered SDK. Flutter 3.44.8, Dart 3.12.2, Android platform-tools 37.0.3 and the Android SDK platforms were available.

## S0.1 — §5a on the Pixel

The Pixel outcome for **each of rows 1–18 is blocked by device access**. The middle column records the independent checks that actually ran. Streaming API replies, peer replies, platform VPN status and transfer requests in the widget runs were synthetic. The app rendered its own shell, Search widgets and sheets, with one owned track in a temporary SQLite library.

| §5a | Observed on the Mac | Still to observe on the Pixel |
|---|---|---|
| 1 | The toolbar showed one selected source chip. The other source names appeared on opening it. | Current source on the installed app |
| 2 | The menu showed Qobuz, Deezer and Soulseek, all Ready for the configured offline fixture. The current source had a checkmark. | The anchor, stagger, chevron and status transitions during real login |
| 3 | Switched to Deezer and back. Qobuz restored six cached tracks without another lookup. The existing Phase 6c test also checks the client call count. | Each configured source and its cached results |
| 4 | Outside tap and simulated Android Back closed the menu and retained Qobuz. | Outside tap and device Back |
| 5 | Qobuz and Deezer each showed six results, sort and filter controls. | A common-artist query for each configured service and its real count |
| 6 | Selected Title, Newest and Oldest through the menu. The toolbar showed the selection. Blue Frequency sorted first by title. Known years ran from 2010 to 2015 and the undated track stayed last for both year sorts. | Sorts on a live result set |
| 7 | Typing Sine into the filter produced “1 of 6”, one active filter group and “Show 1 result”. | Filter input, badge and action with the device keyboard |
| 8 | Hide owned reduced six results to five and removed the seeded library track. Turning it off restored the row. | An owned item in the Pixel library |
| 9 | A text filter with no matches exposed Clear filters. Tapping it restored six rows. | Recovery from an empty filtered live result |
| 10 | Saved Title and Hide owned to a temporary preferences file. A new controller reloaded both with empty text. Starting another search cleared newly entered filter text. | Android process death and restart with the original preferences restored afterwards |
| 11 | The Soulseek hint used “artist, album, file…”. Searching sine showed Folders and Tracks. | The same query on the existing VPN-backed connection |
| 12 | Two fixture replies yielded eight files. Stop dismissed progress and kept all eight. A third reply after Stop added zero. | Stop while real peer replies are arriving |
| 13 | All five sort choices were exercised through the menu. Quality ordered FLAC, 320k, 256k and 192k. Size put the largest file first. Speed, Queue and User put the expected fixture peer first. | Ordering with peers of different speeds, queues and formats |
| 14 | Lossless showed two FLACs, MP3 showed four tracks, and the 256k floor kept six tracks including FLAC and excluded the 192k pair. Adding Free upload slot kept the three matching tracks from the free peer and counted two groups. | Metadata and slot availability from actual peers |
| 15 | With Lossless only, a four-file mixed folder opened with its one FLAC child. Download folder sent exactly that FLAC to the simulated engine. | Bytes received, file type and completed transfer on the device |
| 16 | The current UI exposes the peer action in the track’s long-press sheet. It opened the peer sheet with Message and Browse files. | Peer info, browse and message affordances on the real session |
| 17 | Repeated the chip, result controls, filter and Soulseek hint at 340 logical px. The hint and long subtitles ellipsized. The controls remained reachable. | Capture at 340 logical px and restore the device’s prior display settings |
| 18 | Opened and dismissed menus and sheets at both widths. The app uses a single dark theme, including under a light OS request. | Touch responsiveness, animation feel and the installed app under light system appearance |

The documented Soulfind checkout and share were absent at their specified paths on this Mac. Other local Soulfind and TestPeer instances were running and were left in place. Two isolated folders of newly generated sine tones were prepared locally. FFprobe confirmed two FLACs, one 192 kbps MP3, one 320 kbps MP3 and one AAC/M4A. The bundled TestPeer advertises filename, size and extension, with a constant speed, zero queue and a free slot. A share containing both MP3 encodings alone cannot demonstrate bitrate, speed, queue or slot ordering. Rows 13–14 on the Pixel need responses that actually carry those attributes. [TestPeer response construction](../../../soulseek_engine/tools/TestPeer/Program.cs)

## S0.2 — Before screenshots

There are **21 fixture views at each width**. Both use the production app theme and an 850 logical px content height. The 340-wide run requested light OS appearance. The production theme sets `Brightness.dark`, so the saved light-OS frames show the actual dark UI. Captures contain generated song, library and peer data. The matching real Pixel shots are outstanding. [App theme](../../../mai_an_flutter/lib/ui/tokens.dart)

| View | 412 px, OS dark | 340 px, OS light |
|---|---|---|
| Source picker | [412 px](fixture/412-os-dark/sources.png) | [340 px](fixture/340-os-light/sources.png) |
| Qobuz, idle | [412 px](fixture/412-os-dark/qobuz-idle.png) | [340 px](fixture/340-os-light/qobuz-idle.png) |
| Qobuz, searching | [412 px](fixture/412-os-dark/qobuz-searching.png) | [340 px](fixture/340-os-light/qobuz-searching.png) |
| Qobuz, results | [412 px](fixture/412-os-dark/qobuz-results.png) | [340 px](fixture/340-os-light/qobuz-results.png) |
| Qobuz, filter | [412 px](fixture/412-os-dark/qobuz-filter.png) | [340 px](fixture/340-os-light/qobuz-filter.png) |
| Expanded local library matches | [412 px](fixture/412-os-dark/local-matches.png) | [340 px](fixture/340-os-light/local-matches.png) |
| Deezer, idle | [412 px](fixture/412-os-dark/deezer-idle.png) | [340 px](fixture/340-os-light/deezer-idle.png) |
| Deezer, searching | [412 px](fixture/412-os-dark/deezer-searching.png) | [340 px](fixture/340-os-light/deezer-searching.png) |
| Deezer, results | [412 px](fixture/412-os-dark/deezer-results.png) | [340 px](fixture/340-os-light/deezer-results.png) |
| Deezer, filter | [412 px](fixture/412-os-dark/deezer-filter.png) | [340 px](fixture/340-os-light/deezer-filter.png) |
| Soulseek, idle | [412 px](fixture/412-os-dark/soulseek-idle.png) | [340 px](fixture/340-os-light/soulseek-idle.png) |
| Soulseek, replies arriving | [412 px](fixture/412-os-dark/soulseek-searching.png) | [340 px](fixture/340-os-light/soulseek-searching.png) |
| Soulseek, folder results | [412 px](fixture/412-os-dark/soulseek-folders.png) | [340 px](fixture/340-os-light/soulseek-folders.png) |
| Soulseek, expanded folder | [412 px](fixture/412-os-dark/folder-open.png) | [340 px](fixture/340-os-light/folder-open.png) |
| Soulseek, tracks | [412 px](fixture/412-os-dark/soulseek-tracks.png) | [340 px](fixture/340-os-light/soulseek-tracks.png) |
| Soulseek, filter | [412 px](fixture/412-os-dark/soulseek-filter.png) | [340 px](fixture/340-os-light/soulseek-filter.png) |
| Track long press | [412 px](fixture/412-os-dark/long-press.png) | [340 px](fixture/340-os-light/long-press.png) |
| Peer sheet | [412 px](fixture/412-os-dark/peer-sheet.png) | [340 px](fixture/340-os-light/peer-sheet.png) |
| Soulseek sheet | [412 px](fixture/412-os-dark/soulseek-sheet.png) | [340 px](fixture/340-os-light/soulseek-sheet.png) |
| Download dock | [412 px](fixture/412-os-dark/download-dock.png) | [340 px](fixture/340-os-light/download-dock.png) |
| Downloads sheet | [412 px](fixture/412-os-dark/downloads-sheet.png) | [340 px](fixture/340-os-light/downloads-sheet.png) |

## S0.3 — Timed album hunt

No live hunt ran. Elapsed seconds, taps and dead ends are all **unmeasured**. For a repeatable comparison, record the target album and start with the Soulseek tab ready and the query empty. Start the clock at the first search interaction. Stop when Get enqueues the complete intended folder, or record the last attempted action and time if the hunt fails. Count screen taps, treating text entry as one continuous input and recording submission separately. Count each candidate folder or peer abandoned after inspection as a dead end. Record transfer completion separately from the time needed to find and queue the album.

## Verification and next step

| Check on the Mac | Result |
|---|---|
| Flutter Search Phase 6a, Phase 6c, refine, Search RPC, Soulseek session, native engine adapter, shares and chat | 122 passed across eight test files |
| S0 capture and preferences checks | Two viewport runs and one preference reload passed |
| Core `dart test` | 340 passed |
| Companion `dart test` | 289 passed, two skipped by the suite (internet P2P opt-in and real APK reader without a build) |
| `flutter analyze --no-pub` on the baseline | Two existing informational `onReorder` deprecations in `playlist_page.dart` and `queue_sheet.dart` |

The physical Pixel was unavailable for this handoff. All three Pixel S0 steps remain open. After completing S0, the next build step on `search/5.2` is R1, the typed `SearchResult` with map adapters and round-trip tests.

The opt-in fixture driver runs from `mai_an_flutter` with `flutter test --no-pub tool/search_s0_capture.dart`. It writes to `.dart_tool/search-s0/` by default. The archived PNGs were rendered with Roboto and Material Icons, with the headless engine’s Ahem test-font substitution disabled so the tab labels remain readable. [Capture driver](../../../mai_an_flutter/tool/search_s0_capture.dart)
