# 5.3 fixes: change log

What changed for `docs/archive/PLAN_5.3_FIXES.md`, one row per change, so the iOS
line (Raul) can mirror it. Newest round on top.

**How to read "iOS":** the phone UI (`mai_an_flutter/lib`) and the friends
runtime (`mai_an_core`) are shared Dart, so iOS gets those changes when it
merges `ios/5.3`. Only native code (Swift, Kotlin, Podfile) or the Mac
Companion (`mai_an_mac`) needs anything more. A row says when it does.

## Devices & Sync UI polish, real internal mirrors, exceptions, and drive tools (D1–D5, 2027-01-01)

Asked for: stop Settings → Devices & Sync from redrawing the whole page on every
refresh, make section dividing titles ("Devices" + ⓘ, etc.) larger, use real
household device names instead of "This device" / "Phone", remove the "Small
copies" concept so the internal drive is a real Opus 192 mirror with non-mirrored
songs surfaced as exceptions in Diagnostics and drive tools, and fix drive tools
opening/closing, song selection, and actions.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| D1 | Eliminated full-page redraw thrashing on Settings → Devices & Sync: gated `pairCard` (QR/PIN), `svcRight`, `remoteRight`, `cuRight`, and `healthSetBody` by content signatures; skipped inactive settings tab renderers; split `#layBody` into independent `#layMine` and `#layPhone` containers; polled phone drive every 15 s (skipping when hidden) with 100 MB `free` rounding and 1 MB `stream_cache` rounding; patched device subtitles in place for timestamp ticks; added `.was-open` on `<details>` folds so refreshes never replay open animations. | `mai_an_mac/src/ui/page_settings.dart`, `page_household.dart`, `drives.dart`, `health_card.dart`, `components.dart`, `ui_style.dart`, `mai_an_flutter/lib/sync/drive_here.dart` | Companion, phone | Shared Dart (`drive_here.dart`) |
| D2 | Enlarged Settings section dividing titles (`.set-sect>.head h2` 16.5 px bold, `.info-btn` 26 px / 17 px icon) and replaced hardcoded `"This device"` / `"Phone"` / `"Remote / Server"` headers with each device's actual household name (e.g. `Optiplex`, `Pixel 8`). | `mai_an_mac/src/ui_style.dart`, `page_household.dart`, `drives.dart`, `mai_an_flutter/lib/settings/keep_sections.dart` | Companion, phone | Shared Dart (`keep_sections.dart`) |
| D3 | Removed the hidden "Small copies" UI (`hiddenRow`, storage bar segment, `facts()['hidden']`, `places['copies']`) and automatically migrate any legacy `quick/` files on startup into real music files on the internal drive as an Opus 192 mirror of the external drive. | `mai_an_mac/src/server.dart`, `quick_move.dart`, `places.dart`, `drive_control.dart`, `ui/drives.dart`, `mai_an_flutter/lib/settings/drive_card.dart` | Companion, phone | Shared Dart (`drive_card.dart`) |
| D4 | Added mirror exceptions (`DriveLooks.exceptionsOf` / `allExceptions`): songs on a mirror drive not present on its mirrored source (classified as movable vs. lossy-for-lossless-only vs. source-away). Surfaced in `Check this drive`, `Library health`, and a dedicated **Mirror exceptions** card in `Tools → Diagnostics`. | `mai_an_mac/src/drive_looks.dart`, `drive_copies.dart`, `drive_control.dart`, `ui_server.dart`, `ui_page.dart`, `ui/health_card.dart`, `ui/page_devices.dart`, `ui/drives.dart` | Companion, phone | Shared Dart (`drive_card.dart`, `drive_look_view.dart`) |
| D5 | Fixed drive tools (`Check this drive`, `Clean up`): persistent open/close toggle state (clicking a tool with results toggles it instead of restarting a full disk scan; explicit `Check again` / `Scan again` / `Close` buttons); enriched `DriveLook.song` with `id`, `uid`, `type`, `size`, `lossless`, `elsewhere`; added per-song checkboxes (`Select all` / clear), quick Library & Soulseek lossless search shortcuts, and selective `ids` actions (`Move to <source>`, `Copy to <source>`, `Repair`, `Get again`, `Delete selected`, `Clean up selected`). | `mai_an_core/lib/src/drive_look.dart`, `mai_an_mac/src/drive_looks.dart`, `drive_control.dart`, `ui/drives.dart`, `ui_style.dart`, `mai_an_flutter/lib/settings/drive_look_view.dart`, `drive_card.dart`, `mai_an_mac/test/drive_copies_test.dart`, `music_away_test.dart` | Companion, phone | Shared Dart |
| D6 | Rebuilt `Clean up` and `Check this drive` as real `<details class="fr dr-tool">` folds matching the typography, dividers, and smooth fold animation of other drive rows, with overflow guards on `.dr-look` and `.dr-chip`; condensed `Remote / Server` into **Streaming** (removing the vertical accent `.mf-under` bar) and folded both **Streaming** and **Stay reachable** (Phone-type devices only, as a nested card) inside each Phone device's expandable fold in **Devices**; eliminated remaining `Devices & Sync` redraw triggers (`draw()` skips `replaceChildren` when children match, `renderMacBlocks` gated per active page, `drawDevices` ignores volatile RTT and `seen`/`synced` timestamps, `drivesSig`/`takePhone` round `streamed` to 10 MB, `health_card` skips 1-minute redraws while collapsed). | `mai_an_mac/src/ui/drives.dart`, `ui_style.dart`, `page_settings.dart`, `page_household.dart`, `health_card.dart`, `components.dart` | Companion | – |
| D7 | Merged Companion `Settings → Devices & Sync` into **Hub**: removed the duplicate `Devices & Sync` Settings tab (redirecting `#settings/sync`, `#settings/add`, `#settings/libhealth`, and `#settings/companion.*` cleanly to Hub), embedded each device's controls directly into the active Hub device card (`#nodeInspector`: `Streaming`, `Stay reachable`, `Reached over`, `Icon`, `Forget` on Phones; unified `Companion`/`The server` role toggle, `Address`, `Icon`, and multi-drive summary replacing stale single-disk/`Stored as` tiles on Computers), preserved open `<details>` folds across live updates, and placed **Drives** (`#layBody`), **Not linked yet / Add a device** (`#hubAddCard`), and **Library health** (`#hubHealthCard`) directly below the Hub workspace. | `mai_an_mac/src/ui_page.dart`, `ui_style.dart`, `ui/page_settings.dart`, `ui/page_household.dart`, `ui/page_devices.dart`, `ui/page_together.dart`, `ui/health_card.dart`, `ui/page_library.dart` | Companion | – |
| D8 | The Companion's Hub home is split into **Map** and **Devices** (`#hubView`, remembered in `maian.hubview`). Top line: switch, sync status, count of things to look at, Add a device. Map: tiles, full-width graph, the selected device or link in short (`#hubMini`) with Manage. Devices: list (`#hubDevList`), then facts, drives and settings of the selected one; the page itself doesn't scroll, the right side does. Library health and Add a device wait in `#hubPark` and open as sheets (`#hub/libhealth`, `#hub/add` still work). Stay reachable shows its limits only while on; Forget is only in the menu; one drive open at a time. New `regions.dart`: a device's region from its internet address, looked up in DB-IP City Lite on this computer, downloaded only when turned on (`/api/network/regions`); nodes carry `place`. | `ui_page.dart`, `ui_style.dart`, `page_devices.dart`, `page_household.dart`, `health_card.dart`, `net_graph.dart`, `drives.dart`, `regions.dart`, `server.dart`, `ui_server.dart`, `peer_link.dart`, `regions_test.dart`, `ui_modules_test.dart` | macOS, Linux | n/a |
| D9 | Album counts of the phone (`libraryStatsJob`, sent to the Companion's Health & Charts, and `libraryCountsJob`, for Search) took every row of `albums`, which since the shared catalogue includes albums with no file on the phone. Both now ask for `track_count > 0`, as artists already did. Needs the new phone app. | `companion_library.dart`, `landing_queries.dart`, `library_compat_test.dart` | Android | same code |
| D10 | Removed the streamed song from the activity card of the phone's Hub, with its `streams` notifier. Its value was only renewed by a successful `/network` answer, so it kept the last song when an answer failed or the app was in the background. The link on the map still says what moves. | `together_screen.dart`, `hub_network.dart`, `hub_page_test.dart` | Android | same code |
| D11 | The capsule over the tabs kept the failures it had shown in memory only, and the household's jobs are read from the library at each start, so an old failure was new every time. Those shown are now kept on the phone (`download_failures_shown`, the last 200); within a run the mark still stays until tapped. A song tried again that fails again is told again. | `source_capsule.dart`, `app_shell.dart`, `download_queue_test.dart` | Android | same code |
| D12 | *Open its page* on the phone led to a refusal while the computer's page was closed, its default. Renamed **Manage in browser** and shown only while it is open: the phone asks `POST /api/v1/page/code?ask=1`, which makes no sign-in code (a Companion before this makes one, unused). Build 114. | `sync_hub.dart`, `companion_client.dart`, `server.dart`, tests | Android, macOS, Linux | same code |

## Post-quantum mTLS, public Wi-Fi stealth, and Hub network pill (S1–S4, 2027-01-01)

Asked for: plug the post-quantum key exchange gap on `maian_p2p`, stop revealing
Mai An or leaking tokens on public Wi-Fi while keeping fast local HTTP on
private Wi-Fi, and replace the single Hub sync pill with two equal-height pills
(network status on the left, compact Sync on the right) without adding vertical
space.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| S1 | `maian_p2p` switches `iroh` from `tls-ring` to `tls-aws-lc-rs` and installs a `CryptoProvider` that prefers hybrid post-quantum `X25519MLKEM768` (keeping `X25519`/P-256/P-384 fallbacks for n0 relays and older peers) on both `Tunnel` and `Friends`. Status reports `"pq": true`. Public self-hosted relay URLs must use `https://` (`http://` allowed only for loopback/LAN). | `maian_p2p/Cargo.toml`, `src/lib.rs`, `src/tunnel.rs`, `src/friends.rs`, `lib/sync/p2p_link.dart` | all | Rebuild `MaianP2P.xcframework` with `aws-lc-rs` (`cmake`) |
| S2 | Companion reads the default gateway's hardware MAC (`HostOs.gatewayMac`, `/proc/net/arp` on Linux, `arp -n` on macOS) and stores `trusted_gateways` (seeded automatically on local PIN pairing or headless server startup). On untrusted/public routers or captive portals, paired Companions go stealth: stop UDP/Bonjour beacons, bind `:8945` to `127.0.0.1`, refuse non-loopback LAN requests, omit LAN IPs from authenticated pings, and strip identifying metadata from unauthenticated pings. Adds `POST /api/v1/network/trust` (pushing live `net.trust` updates), gates LAN `/api/v1/p2p/enroll` against hijacking a different enrolled phone, and restricts `MaiAnHome` (`0700`) and `companion.db` (`0600`). | `mai_an_mac/src/os/os.dart`, `os_linux.dart`, `os_macos.dart`, `net.dart`, `home.dart`, `store.dart`, `server.dart`, `test/os_test.dart`, `test/network_trust_test.dart` | Companion | – |
| S3 | Enrolled phones verify via iroh PQ-mTLS first (or USB) instead of broadcasting UDP queries or probing plaintext LAN IPs with `Bearer` tokens, never spray other computers' tokens over plaintext Wi-Fi, and never downgrade to plaintext HTTP on public/untrusted or captive-portal Wi-Fi (`NET_CAPABILITY_CAPTIVE_PORTAL` in `LinkWatch.kt`). Promotes automatically to fast private Wi-Fi HTTP when the computer confirms `lan_trusted: true` and handles live `net.trust` switches. | `LinkWatch.kt`, `lib/sync/companion_client.dart`, `sync_paths.dart`, `sync_manager.dart` | phone | Shared Dart; Android adds `captive_portal` from `LinkWatch.kt` (iOS still gets iroh `captive_portal`) |
| S4 | Hub `SyncPill` is split into two matched-height pills in the same single-row footprint: a tappable network pill on the left (`Private Wi-Fi`, `Public Wi-Fi · Direct/Relay`, `Mobile · Direct/Relay`, `VPN · Direct/Relay`, `Wi-Fi sign-in`, `USB cable`, `Offline`) and a compact `Sync` pill with shortened states on the right. Tapping the network pill opens a frosted sheet showing encryption details, last sync time, and a one-tap `Mark as private Wi-Fi` / `Use encrypted link on this Wi-Fi` toggle when both devices share a LAN. | `lib/together/sync_pill.dart`, `together_screen.dart`, `test/sync_pill_test.dart`, `test/hub_page_test.dart` | phone | Shared Dart |

## Moving files between devices (T1–T32, 2026-12-31)

Asked for: as easy to understand as Spotify, and pretty. Songs a phone lacks
could only be ticked one tap at a time.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| T1 | Hold a song and keep moving: every row passed over is ticked, moving back lets go of it, from a ticked row it unticks, and near the top or bottom edge the list scrolls on. Held and let go it opens its menu, as before, but on letting go. The gesture is the list's (`SweepSelect`), so it lives on when the row it began on has scrolled away; rows say where they are (`SweepRow`). Songs, the views that open in place, and playlists that can be edited. | `lib/ui/sweep_select.dart`, `library/live_track_row.dart`, `library_screen.dart`, `playlist_page.dart` | all | Shared Dart |
| T2 | The selection bar has two rows: the count with what the missing songs weigh and Select all (the songs listed), then each action with its name. With nothing ticked but songs this phone lacks it is one Download button. Select in a song's menu no longer clears what is ticked. | `lib/ui/selection_bar.dart`, `library/selection.dart` | all | Shared Dart |
| T3 | Sizes of songs to download are those in the quality this phone keeps, not of the best file (`keptBytes`, which Settings' sizes use too). | `mai_an_core/lib/src/keep_look.dart`, `lib/library/grey_actions.dart`, `lib/data/grey_songs.dart` | all | Shared Dart |
| T4 | The songs on their way here have a state each (`ComingSongs`: waiting, now with how much, came, failed with why), written by the fill and shown on the song's own row: a cloud, a ring that fills, a tick, Try again. The button downloads and cancels with one tap. | `lib/sync/coming.dart`, `library/coming_ui.dart`, `live_track_row.dart` | all | Shared Dart |
| T5 | Cancel takes the marks away (`stopComing`), so the songs don't come back with the next fill; the one under way stops at its next part (`SongStreamer.stopFill`). Mirror has no marks: there it pauses until Go on. A song that failed can be tried again (`resumeComing`); it used to wait, unsaid, for the app to be restarted. | `lib/sync/sync_manager.dart`, `lib/stream/streamer.dart` | all | Shared Dart |
| T6 | One count and one card for a whole batch, not one per 50 songs, and the library is read again every minute while songs come. | `sync_manager.dart` (`fillKeep`) | all | Shared Dart |
| T7 | Songs: chips for All, On this phone and Not on this phone, in the place of the tick in Sort (4.5 D10). They scroll away with the list, which is why the bar went then. Not on this phone has a card to download all of it, or what the search found. It isn't remembered: the app opens with one of the other two. | `library_controller.dart` (`LibraryScope`), `library_screen.dart` | all | Shared Dart |
| T8 | Downloads page: *From your devices*, with the same card, failed songs first and a button for each. The pill over the player opens it. | `lib/downloads/downloads_page.dart`, `lib/ui/activity_pill.dart` | all | Shared Dart |
| T9 | One set of words: a song that isn't here is **downloaded**, one for the computer is **sent** to it. *Keep on this phone / computer* named both that and the mark Free up space respects; for songs already here it is now *Always keep*. Cancel takes the place of *Stop keeping* for a song on its way. The wire and the marks are the same. | phone `library/*`, `sync/send.dart`, `sync_manager.dart`, `settings/keep_sections.dart`; Companion `ui/page_library.dart`, `page_household.dart`, `page_transfers.dart` | all | Shared Dart |
| T10 | Companion: Cancel over the Library only emptied the queue, and the next round (each minute) filled it again. It takes the marks of what hasn't come (`cancelComing`), and a song unmarked on its way isn't kept when it lands. No button under Mirror, which has nothing to cancel. | `mai_an_mac/src/layout_here.dart`, `peer_fetch.dart`, `ui_server.dart` | Companion | - |
| T11 | A phone with nothing on it: the Library says the library is on its way from the computer, or offers to pair or to choose a folder (it only knew folders). Once the songs are listed the top of the list is one card, *Download your library*; the chips wait until a song is here. The card of what is coming shows under All too. | `library_screen.dart` (`_EmptyLibrary`, `_listHeader`) | all | Shared Dart |
| T12 | The first download asks for the quality, once, with what the songs weigh in each (`pickQuality`): unset meant Original, so a new phone fetched the FLACs whole, about nine times the size of Opus 192. A tap on the download card opens it again. Not asked for songs that weigh the same either way. | `grey_actions.dart`, `coming_ui.dart`, `keep_here.dart` (`qualityPicked`) | all | Shared Dart |
| T13 | An album has the button of its songs (`ComingAll`): cloud, ring, tick, and a tap cancels that album alone. A playlist has the download card, and its missing songs have their own buttons. | `coming_ui.dart`, `browse_view.dart`, `playlist_page.dart` | all | Shared Dart |
| T14 | First run: the devices step speaks of a computer, not a Mac, and can scan the QR code, which works from anywhere. | `onboarding/first_run.dart` | all | Shared Dart |
| T15 | A phone with no room left stops at the first song that doesn't fit and says so (*This phone is full*, Try again); each of the rest was fetched and failed in turn. The quality question says how much is free and marks what doesn't fit. | `sync/coming.dart` (`FillTrouble`), `sync_manager.dart`, `grey_actions.dart` | all | Shared Dart; the free space is asked on Android |
| T16 | A link that drops while songs come is not the songs' failure: they wait, and go on when it is back or half a minute later. | `sync_manager.dart` (`_fillRound`) | all | Shared Dart |
| T17 | Songs coming here count as a transfer, so the link stays with the screen off until the last one; it went after a while unless music played. | `sync_manager.dart` (`_transferring`) | all | Shared Dart |
| T18 | Two songs that are one were compared once, right after the scan; the lookup online gave both the same ISRC minutes later and nobody looked again. A song whose ISRC became known since is compared once more, also when the pair waits in To review: same ISRC, name and length (2 s) are joined, a pair told apart stays apart. | `catalogue.dart` (`matchAcrossDevices`), `match_checked.isrc` | computer | Decided on the computer, as before |
| T19 | A new computer asked again what had been answered on the old one: a file with the exact bytes (SHA-256) of one the household has known joins that file's song, also when the device that had it is forgotten. | `catalogue.dart` (`_joinKnownBytes`), `sync.dart` (`songsByHash`) | computer | As above |
| T20 | Forget in Settings → Household says how many songs are only on that device, as the Hub's did. | `ui_server.dart`, `page_household.dart` | Companion | – |
| T21 | A pair told apart only by a detail of the tags stayed two songs: another edition of the album, a longer list of artists, a file without an artist. Joined when title, album proper and length (0.5 s) agree, no two ISRCs differ and one song only answers; a remaster or live album is another recording. A copy a mirror brought from the phone no longer counts as "both on one device, apart on purpose". | `catalogue.dart` (`_joinSameNamed`, `_ownHolders`) | computer | Decided on the computer, as before |
| T22 | A song only a computer has is a row like any other: `FormatBadge(cloud:)` in the place of the format, its artist, album and length; dimmed only when nothing connected has it. A tap plays it with its list (`playSong`), the queue and playlists hold it as `song:<uid>` (`Track.playPath`), and lists leave out what can't stream now (`playableNow`). Shuffle's library has them too. The download button of a row is only in *Not on this phone*, and while it comes. | `lib/library/play_songs.dart`, `track_row.dart`, `live_track_row.dart`, `lib/ui/format_badge.dart`, `lib/main.dart` | all | Shared Dart |
| T23 | One menu for every song: four quick buttons, then one list without folds or entries that do nothing. `showGreySheet` is gone; an album, artist and genre count and play all their songs. | `track_menu.dart`, `library_screen.dart`, `browse_controller.dart` | all | Shared Dart |
| T24 | A playlist is one list in its own order, where songs that weren't here sat in a section below. They move, are added and removed like the others. | `lib/data/playlists.dart` (`songsInPlaylistJob`), `playlist_page.dart` | all | Shared Dart |
| T25 | The computer analyses the songs no phone has a file of and looks up their lyrics (`OwnSongs`), one at a time, after songs being streamed, on mains, while `auto_facts` is on. Files on its own disk are read before those on a drive. | `mai_an_mac/src/own_songs.dart`, `server.dart` | Companion | – |
| T26 | The matcher knows a Greek name in Latin letters (`sameInLatin`) and searches the shops for both; a translation in brackets and an album's track numbers in titles are left out of lookups and lyrics (`numberedTitles`: only where another song of the album has one too, so "93 'til Infinity" stays). `kMatchRules` 3: what was left open is asked once more. | `mai_an_core/lib/src/song_match/greek.dart`, `numbered.dart`, `names.dart`, `sources.dart` | all | Shared Dart |
| T27 | Devices & Sync laid out anew: devices with how each is reached (green; amber "!"; a red cross only for the server; grey for others away), the music kept here with one bar, and folds for the rest. The phone's Automatic keeps songs chosen in a suggested quality (`SyncChoice.automatic`). | `mai_an_flutter/lib/settings/device_card.dart`, `keep_sections.dart`, `sync_hub.dart`, `mai_an_mac/src/ui/page_household.dart`, `src/ui_page.dart`, `src/ui/page_settings.dart` | all | Shared Dart |
| T28 | Play the original when connected (`play_originals`, off): a song with a smaller file here streams the server's (`OriginalFirstSource`), not over a relay or a metered network, nor while a quality is picked. No answer in 4 s, or a drop, goes on with the phone's own file at the same second. | `mai_an_flutter/lib/stream/streamer.dart`, `song_audio_source.dart`, `lib/player/audio_handler.dart` | phone | Shared Dart |
| T29 | Library health: a quick check of the database, its backup, and each device's songs (`library_health.dart`, `/api/library/health`). A server refuses to convert its library in place, and risky choices ask first. | `mai_an_core/lib/src/library_health.dart`, `mai_an_mac/src/db_check.dart`, `src/ui/health_card.dart` | Companion | – |
| T30 | Report a problem is gone from the phone: it only reached the paired computer's Diagnostics. Caught errors still go there. | `mai_an_flutter/lib/sync/problem_reports.dart`, `lib/settings/sync_hub.dart` | phone | Shared Dart |
| T31 | A Companion reaches the server over the remote link when it isn't on this network (`PeerLink`): it dials with a key of its own (`link:` in its record's `can`, so every version passes it on), and `Peers` sends its requests to the tunnel's local port until the server answers here again. `Joining` asks over it too, so a computer that only met the phone is let in. The server lets in household computers holding a device key (`aside` in the gate), beside the phone: the status stays the phone's. A key forgotten there closes its connection. | `mai_an_mac/src/peer_link.dart`, `peers.dart`, `joining.dart`, `p2p_host.dart`, `maian_p2p/src/tunnel.rs` | Companion | – |
| T32 | Test only: the deadline for stopping `maian serve` is two minutes (macOS CI needs more than one). | `mai_an_mac/test/stops_test.dart` | – | – |

## FLAC in an M4A (M34, 2026-12-30)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| M34 | FLAC in an MP4 (`fLaC`, with STREAMINFO in `dfLa`) is read as FLAC, with its rate, depth and channels, and a bitrate from its size; `fileFactsOf` gives codec `FLAC`, as it gives `OPUS`. Before, it was `M4A` with no depth, so it counted as AAC. Rows listed that way (`Catalogue.maybeFlacWhere`: no bitrate, depth or rate) are read again by the next scan, on the phone and the computer. Tags are still written by the file's extension. A file in fragments, as these shops deliver them, has its length read from `mehd` (or FLAC's own header): `mvhd` says 0. | `mai_an_core/lib/src/tinytag.dart`, `scan_tags.dart`, `catalogue.dart`, `location_scan.dart`, `lib/data/scan_writes.dart`, `lib/stream/song_audio_source.dart` | all | Shared Dart. The iPhone's player is told `audio/mp4` for these by the first bytes, `audio/flac` for a FLAC file. Not tried on a device |

## What a device keeps, Opus 192, and music on a drive (M28–M33, 2026-12-30)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| M28 | Optimised is Opus at 192 kbit/s (`opus_192k`, 480 bytes a packet) where it was 256, from the computer and the Android phone. `OpusMp4` takes the bitrate. An iPhone still gets AAC 256. | `mai_an_core/lib/src/opus_mp4.dart`, `song_stream.dart` (`StreamQuality.optimised`), `maian_p2p/opus_copy`, `lib/stream/opus_copies.dart` | all | Shared Dart, nothing changes there |
| M29 | What a device keeps and in which quality are two choices. Mirror at lower res is Mirror with a quality; what was chosen carries over (`library_keep_format` is read when `library_quality` isn't set). Opus 256, 192 and 160 are qualities to keep, except on an iPhone (`FormatProfile.keepable`). Kept copies are made from lossless files only (`convertsToKeep`); streaming may still make a lossy file smaller. Only Convert copies converts one for good, and says what that costs (`smallerByHand`; `again` in the answer to `/api/v1/library/convert`). The Mac sets `companion.sync` and `companion.sync_quality`. | `mai_an_core/lib/src/formats.dart`, `fill.dart`, `lib/sync/keep_here.dart`, `settings_rpc.dart`, `server_setup_sheet.dart`, `lib/library/convert_copies.dart`, `mai_an_mac/src/layout_here.dart`, `ui/page_household.dart` | all | Shared Dart; the two choices show there too |
| M30 | `keepLook` says what a device holds, what is to come, which larger files can give way and which stay, and the size of each quality. The phone's page has it as a bar. | `mai_an_core/lib/src/keep_look.dart`, `lib/settings/keep_sections.dart` | all | Shared Dart |
| M31 | A copy to keep is asked for with `bg=1` and has its own cache key (`StreamPlan.toKeep`, `.keep`): it is made with tags and cover, which a copy made while it streams hasn't. A song that can't be converted answers 422, a computer that can't convert at all 409, so one bad file no longer switches conversion off. | `song_stream.dart`, `fill.dart`, `lib/sync/companion_client.dart`, `mai_an_mac/src/server.dart` | all | Shared Dart |
| M32 | Swap the songs already here. After the fill: the lossless file's last byte is read where it is, the copy is fetched whole, read back and compared in length, renamed into place, listed (`replaceConverted`, never the last lossless copy), and only then the old file goes. A copy with the old file's name goes over it, with the old bytes put aside until it is listed. A note (`stream_cache.swap`) lets the next round clear up when the app was stopped in between. Off by default. | `lib/sync/swap_copy.dart`, `sync_manager.dart` (`_swapRound`), `lib/stream/streamer.dart` (`swap`), `catalogue.dart` (`replaceAudioCopy`) | Android | Not offered |
| M33 | Music on another disk than the computer's own: quick copies in Opus 192 on its own disk, outside the cache's limit, on by themselves for a server. A file whose drive is away or takes over 1.5 s to answer gives 423 (`kFileAway`), and the one asking takes the smaller copy for a minute (`SmallerFor`). Songs that arrive without the drive wait on the computer's disk (`WaitingSongs`). | `mai_an_mac/src/quick_copies.dart`, `waiting_songs.dart`, `server.dart`, `playback.dart` | Companion, phone | Shared Dart |

## Before the home server (M25–M27, 2026-12-29)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| M25 | Five wrong PINs pause pairing for 1, 4, 16, 64… minutes, up to a day, for every address and for the right PIN too; a quiet day after a pause forgives. `POST /pair` answers 429 with `error` in words. A new PIN (`maian pin --new`, or New PIN on the page) ends the pause. | `mai_an_mac/src/pin_guard.dart`, `server.dart`, `peers.dart`, `cli/maian.dart`, `lib/sync/companion_client.dart`, `sync_manager.dart` | all | Shared Dart |
| M26 | Every write to the catalogue begins with `BEGIN IMMEDIATE` (`WriteTx`, a savepoint inside another). One that read first was refused with SQLITE_BUSY_SNAPSHOT (517) when another connection wrote in between, whatever the busy timeout: a folder's scan failed whole, and so could the matching. | `mai_an_core/lib/src/write_tx.dart` and what used `BEGIN` or `SAVEPOINT` | all | Shared Dart |
| M27 | Mirror doesn't fetch a song that looks like one held here (`Catalogue.twinOn`, by the rules of `matchAcrossDevices`) until they are joined or told apart. With both files on both devices the matching left them as two songs for good. A song marked by hand still comes. | `mai_an_core/lib/src/catalogue.dart`, `layout.dart` | all | Shared Dart |

## The computer's quality, from the phone (M22–M24, 2026-12-28)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| M22 | While the computer plays, the phone's quality button opens the computer's own choices: Original or Optimised for a song streamed from the phone, and the song's copies. `GET /api/v1/player` has `choices: {yours}` when the computer takes a pick; `GET /api/v1/player/choices` gives `path`, `copies` and `quality`. `POST /api/v1/player` takes `quality` (`original`, `opus_256k` or null: the app chooses), which is kept as if picked on the page, and `copy` (`loc`, `path`), checked against the copies the song has. "Use Optimised" on a weak connection works there too. With an older Companion the button only says what plays, as before. The remote's pages are no longer built again each second when nothing but the time changed. | `mai_an_mac/src/page_player.dart`, `server.dart` (`playChoices`), `ui_server.dart`, `playback.dart`, `ui/mac_player.dart` (`fromPhone`); `lib/player/computer_remote.dart`, `player_menus.dart`, `stream_says.dart`, `lib/ui/choice_menu.dart`, `companion_client.dart` | all | Shared Dart |
| M23 | The quality and Plays on menus have their choices side by side: `showTileMenu` on the phone, `tiles` in a menu on the page. With the copies the phone's sheet is about 300 px high, where it was 520; under 240 with the quality alone. "Let the app choose" is a tile of its own, Auto, always there. `QualityMenu` has `auto` (what the app would use now) and is written and read in one place (`QualityMenuJson`). A pick that equals the setting is now kept as a pick, so the tile that was tapped is the one ticked. `showChoiceMenu` is only a list again. | `mai_an_core/lib/src/song_stream.dart`; `lib/ui/tile_menu.dart` (new), `choice_menu.dart`, `lib/player/ui/player_menus.dart`, `lib/stream/streamer.dart`, `lib/sync/now_share.dart`; `mai_an_mac/src/ui/core.dart` (`tileRow`), `ui/player.dart`, `ui_style.dart`, `server.dart` | all | Shared Dart |
| M24 | Making a copy and sending it are two steps on the quality button. The making ended only when the song's first part was here, so on a slow link the button said "making" for a copy long made. The device's answer (its headers) now ends it: the name changes to "Opus 256", and a light fills the button by how much of the first part came. `StreamStatus` has `into` and `arrived` (`arrived` isn't taken from another device: it is old when it comes). For parts asked over HTTP: from a computer to the phone, and between computers. A phone that sends to the computer uploads a part when it is ready, so there the two are still one step, as they are for a song fetched through another computer. The phone's button names the copy, "Opus 256", not "Optimised"; "Play here" in Plays on; "metered network"; the Companion's Auto icon has the star the phone's has. | `mai_an_core/lib/src/stream_status.dart`, `song_stream.dart`; `lib/stream/streamer.dart` (`arrives`), `lib/sync/companion_client.dart` (`fileRange` `onBytes`), `sync_manager.dart`, `lib/player/ui/quality_morph.dart`, `stream_says.dart`, `player_menus.dart`; `mai_an_mac/src/playback.dart` (`arrives`), `peers.dart`, `server.dart`, `ui/player.dart`, `ui/core.dart`, `ui_style.dart` | all | Shared Dart |

## Opus from the phone, and Plays on (M17–M21, 2026-12-28)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| M17 | The Android phone makes Opus 256 itself, and sends a song while it is being converted: the first second is ready in milliseconds, where AAC took the whole song first. libopus and Symphonia in Rust (`maian_p2p/opus_copy`, feature `opus`, Android builds only; needs cmake), with our own resampler. FLAC, ALAC, WAV and AIFF, one or two channels, any rate. Anything else is refused and the original is sent. | `maian_p2p/opus_copy/` (new), `maian_p2p/src/opus.rs` (new), `lib/stream/opus_copies.dart` (new), `mai_an_core/lib/src/growing_copy.dart` (new, shared with the Companion's `lite_copies.dart`) | Android | The library is not in the iOS build. `OpusCopies` is shared Dart, off unless the library has the calls (`NativeOpus.there`) |
| M18 | `file.range` version 3: the phone makes Opus 256. 2 is AAC 256, 1 is originals only. The Companion asks for what the phone's version says, so it never asks a phone that can make Opus for AAC. | `lib/sync/file_range_rpc.dart`, `mai_an_mac/src/playback.dart` (`phoneMakes`), `server.dart` | all | An iPhone stays at 2 and AAC 256 |
| M19 | Another quality on the Companion: the song plays on until the new stream has the seconds that come next, then changes over at the same second (about 60 ms in Firefox). If the song already stands still, the old stream is called off first. What was opened ahead of the next songs is let go and asked for again. | `mai_an_mac/src/ui/mac_player.dart` (`turnTo`, `ready`, `macReplan`) | macOS, Linux | none |
| M20 | Plays on shows a phone or a computer. On the Companion it names the device, and while the music moves the one it goes to, with a light passing over; it goes back if the move fails, and the phone plays on. On the phone the icon breathes while the music moves (`PlayerController.movingTo`). | `ui/player.dart` (`paintPlace`), `ui_style.dart`, `now_playing.dart`, `player_controls.dart`, `player_controller.dart` | all | Shared Dart |
| M21 | The Plays on menu: each device with its own icon, one line under it (playing now, what a tap does, or why not), and the tick on the right. | `ui/player.dart` (`outputItems`), `player_menus.dart`, `computer_remote.dart` (`playPlacesFor`) | all | Shared Dart |

## Original or Optimised, and what the player shows (M10–M16, 2026-12-27)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| M10 | Streaming has two qualities. Optimised is Opus at a hard 256 kbit/s in MP4. Every packet has the same size, so the header, the file's length and every seek position are known before the first packet is made: a lossless song is sent while ffmpeg converts it, and can be sought in. A lossy file above 320 kbit/s is converted whole first; at or under 320 it is sent as it is. | `mai_an_core/lib/src/opus_mp4.dart` (new), `formats.dart`, `song_stream.dart`, `fill.dart`, `mai_an_mac/src/lite_copies.dart`, `ffmpeg.dart`, `server.dart` | all | Shared Dart |
| M11 | Where Opus can't be used, Optimised is AAC 256: copies the phone makes, an iPhone listening (`optimised(uid)`), and a computer that answers 400 to `opus_256k`, which is remembered until the next connection. If that fails too, the original plays. | `lib/stream/streamer.dart` (`_open`), `lib/sync/sync_manager.dart` | Android, iOS | An iPhone asks for AAC 256, as before |
| M12 | `companion.stream_quality_metered` and the list of formats are gone; `stream_quality` takes `original` or `opus_256k`. | `song_stream.dart` (`StreamQuality`), `lib/settings/sync_hub.dart`, `lib/sync/settings_rpc.dart`, `ui_server.dart`, `ui/page_household.dart` | all | Shared Dart |
| M13 | `StreamStatus`: what a streamed song does (`linking`, `waking`, `converting`, `starting`, `playing`), its words, trouble, and how far it is here. In the phone's `now` frame and the page's `now` as `stream`; `GET /api/play/status` for the page's player. Optional: older builds ignore it. | `mai_an_core/lib/src/stream_status.dart` (new), `streamer.dart`, `now_share.dart`, `playback.dart`, `server.dart`, `ui/mac_player.dart` | all | Shared Dart |
| M14 | The quality button shows the copy being made. How far it is isn't known, so the colour stays around the middle until it is ready; then the name changes in one sweep. Other waits are a light passing over it. No motion with reduced motion on. Words on the player only for trouble or after 5 s; the menus say it live. | `lib/player/ui/quality_morph.dart` (new), `stream_says.dart` (new), `player_menus.dart`, `player_controls.dart`, `mini_player.dart`, `ui/player.dart` (`paintMaking`, `paintSay`), `ui_style.dart` | all | Shared Dart |
| M16 | The Companion's quality button is type, not an icon: ORIGINAL, OPTIMISED or QUALITY over what the file is. For it `StreamStatus` has `file` (the original's type, also while a copy plays) and the phone's `now` frame has `format`. | `stream_status.dart`, `now_share.dart` (`fileType`), `streamer.dart` (`fileOf`), `server.dart`, `ui/player.dart` (`fileSays`), `ui_style.dart` | all | Shared Dart |
| M15 | The quality menu: what plays on top, the two qualities, "Let the app choose" once you have picked, and the copies only when there is more than one. The demo page's second and third songs stream, to look at all of this. | `lib/ui/choice_menu.dart`, `player_menus.dart`, `ui/core.dart` (`populateMenu`), `ui/player.dart`, `tool/demo.dart` | all | Shared Dart |

## Streaming from the phone on a weak link (M2–M6, 2026-12-27)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| M2 | The Android converter asked each codec with a 10 ms wait, several times per block, although the codecs run by themselves. Now it hands over all it can without waiting, and waits 2 ms only when nothing moved. A copy for the computer is checked by the length its container gives (`verify: "container"`); downloads are still decoded once more in full. A wake lock (10 minutes at most, not while paused for the battery) covers the job. The log line has `encodeTook` and `totalTook`. | `TranscodeBridge.kt`, `lib/convert/transcoder.dart` (`quickCheck`), `lib/main.dart` | Android | None: `verify` is ignored there. Raul: worth a look whether `TranscodeBridge.swift` checks stream copies twice as well |
| M3 | A conversion nobody waits for stops: at once when another song waits, else after 10 s, so an ask cut off by the link still finds its copy. | `lib/stream/stream_converter.dart`, `lib/sync/file_range_rpc.dart`, `test/stream_converter_cancel_test.dart` (new) | Android, iOS | Shared Dart |
| M4 | The Companion calls off songs that were skipped (`POST /api/play/drop`), down to the request to the phone. A song that can't come is passed over, three in a row at most; the phone's own "no" stops there. The next song is fetched again after the queue changes. | `mai_an_core/lib/src/song_stream.dart` (`StreamDropped`), `mai_an_mac/src/playback.dart`, `live_link.dart`, `server.dart`, `ui_server.dart`, `ui/mac_player.dart` | macOS, Linux | none |
| M5 | While a song is fetched its own title, time and state show; the last song no longer goes on beneath. Time stands still while it buffers. What the player calls the quality is what is streamed. | `mai_an_mac/src/ui/mac_player.dart`, `ui/player.dart`, `page_player.dart` | macOS, Linux | none |
| M6 | On the phone, while the computer plays: a report from before a seek or pause is ignored for up to 3 s; a song outside the phone's queue is looked up by its uid (cover, lyrics); the quality pill shows the computer's stream and opens no menu; "Next" is empty when the computer plays something of its own. | `lib/player/computer_remote.dart`, `lib/player/ui/player_transport.dart`, `player_menus.dart`, `test/computer_remote_test.dart` | Android, iOS | Shared Dart |
| M7 | A woken phone counts as back once its hello has come, not when its socket opens; until then `can` is empty and a song only on the phone was refused with "isn't reachable" (seen 2.8 s after a wake, Pixel 8 on mobile data). A phone whose hello stays out is taken as back after 5 s. | `mai_an_mac/src/live_link.dart` (`ready`, `greeted`), `server.dart` (`phoneBack`), `test/live_test.dart` | macOS, Linux | none |
| M8 | A Companion that is stopped while it looks up its addresses no longer writes its device record afterwards. This failed `sync_link_test.dart` once on the macOS runner. | `mai_an_mac/src/server.dart` (`sayRecord`) | macOS, Linux | none |
| M9 | Skipping a song (M4) did nothing in the installed Companion, though every test passed: `prepare` asked the phone for the skipped song again at once, and it held up the next one for over a minute. The cause is a fault in Dart's compiler (3.12.2, compiled builds only, not `dart test`): in a loop, `on SomeError { if (flag) rethrow; }` can read the flag as it was before. The loop is now `anew()`, which asks a function; its test compiles it and runs the result. All loops of this shape in the core, the Companion and the app were looked through; the one other place affected is the assistant's streamed answer. | `mai_an_mac/src/anew.dart` (new), `playback.dart`, `test/anew_test.dart` (new), `test/live_test.dart`, `mai_an_flutter/lib/assistant/llm_engine.dart` | macOS, Linux; assistant: Android, iOS | Shared Dart |

**When writing Dart:** don't check something that can change right after a typed
`catch` inside a loop. Put the loop's check in a function.

On build 88, before M2: CHOCO FRESH (221 s, FLAC 16/44.1) had no first part after
29 s, the phone woken and not on screen, on a direct link of 150–200 ms; then the
link dropped.

The conversion time on build 89 is not measured yet: it needs the phone. The device test
`containerCheckedCopyIsWholeAndMadeFasterThanItPlays` checks it; it has not run yet.

## The Companion's player, and slow conversion on the phone (M1, 2026-12-27)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| M1 | The page keeps "This computer" as the chosen output. After a reload nothing plays there, so the player hid, though the phone was playing. Now `playsHere()` says where the next song plays and `isMac()` what the player shows: the phone's song while this computer is silent. | `mai_an_mac/src/ui/player.dart`, `test/mac_remote_player_test.dart` | macOS, Linux | none |

Checked in Firefox with the demo, and by a test.

**Songs the phone converts for the computer take too long** (see M2 and M3; Pixel 8,
build 88, mobile data, from the link journal). The first part waits for the
whole song: 127 s for one of 5:11 (24/96), then 52 s and 48 s for one of 3:16.
They run one at a time, so a skipped song holds up the next. One request gave
up after 191 s, and the original then started in 5 s. While the phone was in
Doze a finished 128 KB part also sat for 24 s; it went in about 2 s once the
phone was woken.

## Soulseek: a crash while disconnecting (E1, E2, 2026-12-27)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| E1 | If a peer left while the engine closed its peers, Soulseek.NET 10.0.2 threw on a pool thread, which ends the process. Upstream's fix (their #983) isn't in a release, so it is a patch here. Android now builds the library from the same patched source as the Linux and Mac engines, instead of the NuGet package; that source also ties the listening socket to the VPN. Drop the patch once a release has the fix. | `soulseek_engine/deps/close-race.patch` (new), `deps/prepare.sh`, `SoulseekEngine.csproj`, `tools/CloseRaceTest` (new) | Android, macOS, Linux | **Raul:** iPhone has the same crash. `soulseek_ios/build.sh` can apply `close-race.patch` too |
| E2 | The engine is now a modified version under Soulseek.NET's terms, so the app and the docs say so, and each patched file says what changed (the listener patch didn't before). | `soulseek_legal.dart`, `THIRD_PARTY.md`, `soulseek_engine/README.md`, `HOST.md`, `deps/bind-listener.patch` | Android, iOS | Shared Dart |

Checked: `CloseRaceTest` fails on 10.0.2 and passes patched; the Linux
engine passes `tools/host-interop.sh`; the Android engine builds. Untested
on devices.

## Streamed songs: the index is never half written (Q2.8, P1, 2026-12-26)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| Q2.8 | A cached song's index is written beside the old one and renamed over it. It was rewritten in place: the Companion's player, reading it then, said "Pixel isn't reachable" about a song it had whole, and an app stopped then lost the song, since an index that can't be read is thrown away. Clearing waits for a save under way, and a late "played now" no longer brings a cleared song's index back. | `mai_an_core/lib/src/stream_cache.dart`, `test/stream_test.dart` | Android, iOS, macOS, Linux | Shared Dart |
| Q2.8 | The playback tests' clean-up allows for that background save. This and the row above were the two chance failures in `playback_test.dart` on GitHub (#12, #23). | `mai_an_mac/test/playback_test.dart` | macOS, Linux | No action |
| P1 | Android passes on why no picture came, as iPhone does since #8. | `packages/maian_native/lib/maian_native.dart`, `FletAudioServicePlugin.kt`, `test/edit_sheet_test.dart` | Android | No action |

Untested on devices.

## Library counts without reading every file (LA2, 2026-12-26)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| LA2 | Counts and search rows go from a song to its files, not from every file here to its song. SQLite had picked the second since credits per artist came in (build 85), so the work grew with the square of the library. The full recount uses the triggers' own album count instead of a copy. A test reads SQLite's plan for each trigger. | `mai_an_flutter/lib/data/library_compat.dart`, `test/library_compat_test.dart` | Android, iOS | Shared Dart |

On the next writable open the existing trigger check rebuilds the counts and
the search index once. Untested on devices.

## Phone AAC cache for Companion (Q2.7, 2026-12-26)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| Q2.7 | Keep the four most recently used AAC copies, including cache hits. Tied file times could cause the phone to delete the copy it was about to send. After restart, older copies are sorted by file time and then name. Open the converted file before a competing request can evict its path. | `mai_an_flutter/lib/stream/stream_converter.dart`, `lib/sync/file_range_rpc.dart`, `test/file_range_test.dart`, `test/stream_converter_trim_test.dart` | Android and iPhone | Shared Dart. Check a fifth song and repeat ranges on a phone with Companion. |

Synthetic host checks on macOS reproduced 17 failures in 25 runs of the
old two-copy test and 4 missing paths in 30 five-song trials at the default
limit. The fix passed all 25 and 30 repeats, including exact retention.

Independent review also found a race between a hit and a finishing encode.
Each range now opens its own handle while the converter still protects the
copy, including ranges waiting for the same encode. At the four-copy limit,
coordinated lookups with generated AAC failed 25 of 25 times before this
follow-up and 0 of 25 after it. Separate database worker replies failed
0 of 25 times both before and after. These are controlled host timings.
Physical phones and live Companion playback remain untested.

## Pick a photo on iPhone (2026-12-26)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| Edit | Songs, albums, artists and playlists use the same **Pick a photo** button as Android. Photos gives the app only the selected image. Edit previews a square copy and keeps it on Save, with the existing song or album choice. | `lib/library/edit_sheet.dart`, `packages/maian_native/lib/maian_native.dart`, `ios/Classes/{MaianPcmPlugin,ArtworkPicker,ArtworkPhoto}.swift` in the plugin | iPhone | Requires a native build. No library permission. |

The picker reads the provider’s temporary file, applies orientation, crops the
center and writes a fresh JPEG without the original metadata. Android’s size
and quality steps keep it within 500 px and 40,000 bytes. Cancel leaves the
current choice alone. Closing Edit cancels its own in-flight request, so a
slow download cannot block the next Edit. A two-minute timeout is the last
resort for a provider that never replies. The saved thumbnail participates
in normal library sync.

From `mai_an_flutter`, run `flutter test test/edit_sheet_test.dart test/library_pictures_test.dart`.
On a Mac, run `swiftc packages/maian_native/ios/Classes/ArtworkPhoto.swift packages/maian_native/ios/host_harness/artwork_main.swift -o "$TMPDIR/artwork-check" && "$TMPDIR/artwork-check"`
for the synthetic image checks. RunnerTests covers missing presentation,
cancellation, late callbacks, timeout and an unreadable provider.

Run `tool/artwork_picker/run.sh` from `mai_an_flutter` with Xcode, an iOS
simulator runtime, Flutter dependencies cached and CocoaPods installed. It
builds the committed source in a temporary directory, creates an iPhone 16
simulator and injects magenta and cyan images. The fixture uses the app’s
local artwork lookup and keeps its own playlist across launches. XCUITest
checks the cover pixels after picking, canceling, swiping away Photos,
saving and reopening Edit, then terminates and relaunches Runner and checks
the pixels again. The second image replaces the first on that same playlist.
The script removes the simulator on exit. Physical iPhone and live iCloud
tests remain open.

## Companion pairing instructions (CW1, 2026-12-26)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| CW1 | The welcome page says “your phone” so the pairing instructions include iPhones. The PIN and steps are unchanged. | `mai_an_mac/src/ui/page_welcome.dart`, `test/ui_modules_test.dart` | macOS, Linux | No action |
| CW2 | The pairing steps name what the phone shows: Add a computer → Find it nearby (PIN) or Scan its QR code. Said once, in `core.dart`; a test holds them to the phone's own labels. | `mai_an_mac/src/ui/core.dart`, `page_welcome.dart`, `page_home.dart`, `page_settings.dart`, `test/ui_modules_test.dart` | macOS, Linux | No action |

## iPhone small parity fixes on Build 84 (N3, N2, N5, N4, S14, T1, L1, U2, 2026-12-26, local)

**UNTESTED on an iPhone or a simulator, and the app was not built here.** iOS
line (Raul), on top of `rdurandealba/ios53-chris-first84` (`0de1b245`, ported
onto `ios/5.3` Build 84 at `126ea6f0`). All iPhone behaviour is guarded so
Android stays as on `ios/5.3`, and both `mai_an_core/` and `mai_an_mac/` are
untouched on this branch (the 1-line Companion welcome wording fix is isolated
on `rdurandealba/companion-welcome-wording84` off `126ea6f0`).

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| N3 | **Friend alerts play a sound on iPhone.** `MaianNotifications.swift` sets the default notification sound when `channel == "friend"` (as well as `urgent`), suppressing repeat chimes while the same friend's card is already delivered (matching Android's `setOnlyAlertOnce(true)`), and foreground `willPresent` asks for `.sound` only when the notification carries a sound. Existing friend switches (`notify.off`) and muted friends (`notify.muted`) continue to gate alerts before posting; confirmations, problems and finished-job cards stay silent. | `packages/maian_native/ios/Classes/MaianNotifications.swift`, `ios/RunnerTests/RunnerTests.swift`, `packages/maian_native/ios/host_harness/{test_notifications.sh,notifications_main.swift}`, `test/iphone_notifications_test.dart` | iOS | native: needs a build |
| N2 | **Finished-job notifications open the matching page.** `MaianNotifications.defaultTarget` matches Android Build 84's `ProgressNotifications.navigateTargetFor` 1-to-1: `backup` → `sync`, `offload` → `audio`, `household-*` / `receive` → `downloads`, `soulseek*` → `soulseek`, `send` → `sync`, `metadata` → `workbench`, `update` / `update-engine` → `update`, and other library jobs → `library`. Preserves Build 79's removal of the old `'workbench'` route from `AppShell` (no metadata progress job fires on Build 84) while updating the stale `'home'` comment. | `packages/maian_native/ios/Classes/MaianNotifications.swift`, `lib/app_shell.dart`, `ios/RunnerTests/RunnerTests.swift`, `packages/maian_native/ios/host_harness/notifications_main.swift` | iOS | native: needs a build |
| N5 | **App icon badge shows unread alertable friend messages and clears when read.** Added `MaianNative.setBadgeCount` (returning whether iOS accepted the update) and `MaianNotifications`'s `setBadgeCount` handler (`UNUserNotificationCenter.setBadgeCount`, clamped to ≥ 0). `PhoneFriends` exposes `alert_unread` (excluding muted friends and switched-off message/song alert categories, with zero `mai_an_core` changes) and `AppShell` mirrors it on iOS, retrying on foreground resume or permission changes if an earlier call failed, and clearing to `0` if friends becomes unavailable. | `packages/maian_native/ios/Classes/MaianNotifications.swift`, `packages/maian_native/lib/maian_native.dart`, `lib/sync/friends_phone.dart`, `lib/app_shell.dart`, `ios/RunnerTests/RunnerTests.swift`, `packages/maian_native/ios/host_harness/notifications_main.swift`, `test/iphone_friend_badge_test.dart` | iOS | native + Dart behind iOS check |
| N4 | **Old plain finished-job notifications clear when the app enters the foreground.** Plain finished-job summaries (no action button and not marked `keep`) are stamped with a 12 s expiry (`summaryExpiresKey`, matching Android's `SUMMARY_TIMEOUT_MS`) without arming a live background deletion timer, and are cleared in `SceneDelegate.sceneWillEnterForeground` with sequence guards so an async snapshot never clobbers a newly posted card sharing an ID. Failure/paused/interrupted job summaries (`keep: true`), summaries with an action button (e.g. Retry), friend messages and problem/actionable alerts are never cleared on open, and tapping a still-visible old summary still opens its route. (`workbench_controller.dart` no longer posts progress notifications in Build 84 and is untouched.) | `packages/maian_native/ios/Classes/MaianNotifications.swift`, `lib/core/progress_notify.dart`, `lib/sync/{backup_upload.dart,dsp_offload.dart}`, `lib/analysis/library_analysis.dart`, `lib/library/convert_copies.dart`, `lib/downloads/household_downloads.dart`, `ios/RunnerTests/RunnerTests.swift`, `packages/maian_native/ios/host_harness/notifications_main.swift`, `test/iphone_notifications_test.dart` | iOS | native + Dart (`keep` hint in `look`) |
| S14 | **Hide ineffective "Download on" choices on iPhone.** `AuthGroup` and Settings search hide `Download on` on iOS without modifying the household setting or Android, and Search result `Get` labels show `This phone` for iPhone Direct Soulseek instead of the household Android target (still naming the Mac when searching through an online Mac Companion). | `lib/settings/auth_settings.dart`, `lib/settings/settings_page.dart`, `lib/search/search_screen.dart`, `test/iphone_download_target_test.dart` | iOS | behind iOS check |
| T1 | **iPhone wording, Speech Recognition permission and Settings search.** File-delete permission errors no longer mention Android's *Manage All Files* on iOS; Settings → Permissions adds *Speech Recognition* (`PermissionStatus.swift` + `Speech` framework in `maian_native.podspec`); Settings search no longer hides `permissions.access` on iOS and scopes iOS/Android row keywords (`speech`/`camera`/`local network`/`ipa` vs `storage`/`apk`/`install`); greyed-out *Via Mac Companion* explains *Not available in this build.*; Punch help and fine-tuning subtitle omit headroom and bottom level bars on iOS. | `lib/library/library_controller.dart`, `lib/settings/{groups.dart,settings_page.dart,settings_search.dart,audio_dsp.dart}`, `lib/soulseek/soulseek_ui.dart`, `packages/maian_native/lib/maian_native.dart`, `packages/maian_native/ios/Classes/PermissionStatus.swift`, `packages/maian_native/ios/maian_native.podspec`, `ios/RunnerTests/RunnerTests.swift`, `test/iphone_texts_parity_test.dart` | iOS | native + Dart behind iOS check |
| L1 | **First start can choose a folder in Files and preserves saved folders.** On iOS, tapping *Change* on the first-run music folder step opens `IosFolders.pick(download: true)` (the same Files picker Settings uses), rejects unresolvable cloud bookmarks, shows folder errors inline on the Music card (since notification permission has not been asked yet), keeps `On My iPhone → Mai An → Music` default guidance, and preserves existing `ios-files:` references across 5.3 onboarding without crashing startup if a saved folder moved or is unavailable. | `lib/onboarding/{first_run.dart,onboarding.dart}`, `lib/main.dart`, `test/first_run_test.dart` | iOS | behind `IosFolders.enabled` / `documentsDir` |
| U2 | **iPhone notifies when a newer release is out and opens GitHub releases.** `IPhoneUpdateChecker` reuses Android's `GithubReleases.latest()` check, `update_check_at` pref, 20 s start delay, hourly poll, 23 h interval and `general.check_updates` toggle, matching `Mai-An-<version>-<build>-ios-arm64-unsigned.ipa` per `docs/RELEASING.md` (ignoring releases without an iPhone IPA, and detecting both newer SemVer and higher build numbers on the same version). Persists the discovered offer and prompted release ID across restarts so cold-start notification taps, the *Not now* Settings reminder card, and the Settings Hub subtitle survive restart without repeating the scrollable dialog, and *Check now* reports clear status text on up-to-date, newer private, or non-IPA releases. | `lib/sync/{iphone_update.dart,update_check.dart,app_sync_host.dart}`, `lib/settings/{updates_page.dart,settings_page.dart}`, `lib/{app_shell.dart,main.dart}`, `test/iphone_update_test.dart` | iOS | behind `Platform.isIOS` / `TargetPlatform.iOS` |

**Overlap with builds 79–84 (`9994d2b8..126ea6f0`):** `mai_an_flutter/lib/app_shell.dart`,
`mai_an_flutter/lib/library/library_controller.dart`, `mai_an_flutter/lib/main.dart`,
`mai_an_flutter/lib/search/search_screen.dart`, `mai_an_flutter/lib/settings/groups.dart`,
`mai_an_flutter/lib/settings/settings_page.dart`, `mai_an_flutter/lib/settings/settings_search.dart`,
and `CHANGELOG.md`. (All Builds 73–84 overlap also adds `mai_an_flutter/lib/sync/friends_phone.dart`
and `mai_an_flutter/packages/maian_native/lib/maian_native.dart`.)

**Checked offline on Build 84 on a Mac (invented data, muted, loopback `127.0.0.1` only):**
`dart format` clean across all 30 changed Dart files; `dart analyze` clean across
`mai_an_core`, `mai_an_mac`, and `mai_an_flutter` (only the 1 pre-existing
deprecation info on `playlist_page.dart:442`); `xcrun swiftc` against `iPhoneOS27.2.sdk`
(`arm64-apple-ios17.0`, unsigned, no device) clean for all `maian_native` Swift
files and `SceneDelegate.swift` (only the 1 pre-existing `#ImplicitStrongCapture`
warning in untouched `BonjourBrowser.swift`); `host_harness/test_notifications.sh`
(61/61); and 19 related `mai_an_flutter` test files including `app_shell_test` and
`metadata_page_test` (205 passed, 5 skipped needing the built `maian_p2p` dylib).

**Needs an iPhone:** audible friend alert sound, mute/switch behaviour and single-chime
burst behaviour on device; tapping finished backup, offload, household download and
Soulseek filing cards from Notification Center (warm and cold start); app icon badge
increment (excluding muted/disabled friends), retry after granting notification
permission, and clear on read; keeping unread job summaries while backgrounded and
clearing >12 s plain finished-job summaries on foreground return while preserving
failure/paused summaries, Retry cards and friend alerts; *Speech Recognition* prompt
and status refresh in Settings → Permissions; picking a normal, refused, or cloud
Files folder during first run (and existing saved Files folders across 5.3 onboarding);
cold-start update notification tap, persisted *Not now* reminder, scrollable update
dialog in landscape/large text, and opening GitHub releases in Safari.

## iPhone additions on Build 84, the audio engine left as it is (2026-12-25, local preview)

**UNTESTED on an iPhone or a simulator.** iOS line (Raul). Three pieces, ported
from `27757786` (Build 78; `74b58b8c` on Build 76) onto `ios/5.3` at `126ea6f0`
(Build 84). Where one met newer work on `ios/5.3`, that work stays as it is:
the queue and its edits (including `_order.behind` in `_spliceQueue`),
listening along, parties, how a chat opens, and Builds 78–84's song facts,
one-page Metadata screen, live lookup and "Needs a look", folded findings,
Edit details on songs, artist genres/countries, library covers and artist
pictures, battery-saver pause, quieter sync and device chooser are Build 84's,
line for line.

| Piece | Rows | Reviewed at | Changed to fit Build 84 |
|---|---|---|---|
| Touch, large text, on its side, Sync's words | IK1–IK15 | `e2309db7` | `p2pDialLine` keeps WL3's `weak` beside `iphone`. Tests only: the mini player no longer swipes to another song, and a chat keeps its draft. |
| Live bitrate, exact seeks | IB1, IB2, IB4 | `337735db` | IB3 and IB5 are left out: exact timing in a cached stream could freeze the app (see IB3). |
| Bare AAC streams | RA1–RA2 | `6fec264e` | WL3's words on a weak link go to the journal as they are; RA2's own sentence covered them. |

**Punch, the equalizer, the meter, the audio tap and the change between songs
are those of `ios/5.3`**, as the changelog says: the iPhone keeps its Punch as
it was for now. `MaianPunch`, `MaianEqualizer`, `JustAudioPlugin.m` and the
Settings for them are not touched, nor are the lines of `AudioPlayer.m` that
queue songs. What `AudioPlayer.m` gains is the bitrate's question and where the
last seek landed.

Shared Dart that Android runs too: a count of seeks nobody there listens to
(IB4), and the texts and layouts behind an iOS check. Android's and the
Companion's own code, `mai_an_core` and `maian_p2p` are the same as on `ios/5.3`.

**The same as on `ios/5.3`, measured on Build 76 beside it** through the
plugin's own player on a Mac (three songs, in one format and in two, a song put
in, a seek, a jump, Punch and the equalizer on and off): 0.41 to 0.47 s of
silence at each change of song, and 0.41 s in the song playing when another is
put in after it and the next one has already opened.

**What still falls short on the iPhone:**

- **A streamed song shows no bitrate and seeks approximately, unless it is an
  M4A**, also when it is whole in the cache or is this phone's own file played
  through a stream (IB3). The lyrics can then be seconds off after a seek, as on
  `ios/5.3` before this. Songs in the phone's library are exact.
- With *Wi-Fi only* on and mobile data simulated, a song dropped from the cache
  after it had opened was fetched whole all the same. That limit is older and
  shared with Android.
- **From Builds 78–84 (left out of this port):** reading embedded covers from
  the iPhone's own files (`MaianNative.makesSmallCovers`) is still Android-only;
  `song_facts_view.dart` says "battery saver" where iOS calls it Low Power Mode
  (though `DeviceHealth.swift` already reports `power_save` from
  `isLowPowerModeEnabled`); and `metadata_page.dart` has fixed heights (`48` on
  the chosen-value row and `44` on the search bar) that still need checking at
  large iPhone text sizes.

**Checked on Build 84**, on a Mac, offline, muted, with invented songs and data
(loopback `127.0.0.1` only): `dart format` clean across all 50 changed Dart
files; `dart analyze` clean across `mai_an_core`, `mai_an_mac`, and
`mai_an_flutter` (1 pre-existing deprecation info on `playlist_page.dart`
`onReorder`); 86 `mai_an_flutter` test files (1,029 passed; 11 skipped: 10
needing the built P2P library and 1 needing Companion lab config; 3 golden
pixel diffs of 24–30 px / 0.01% in `library_look_test.dart` that match
unmodified `126ea6f0` identically; `file_range_test.dart`'s 20 ms mtime test
failed once under parallel load and passed 7/7 on rerun); full `mai_an_core`
suite (752 passed, 0 failed); 3 `mai_an_mac` loopback/in-process test files
(`covers_test.dart` 4/4, `cover_search_test.dart` 3/3, `facts_test.dart` 14/14
in-process tests, excluding the `CompanionServer.start()` test that binds
`anyIPv4`); `test.sh` (EQ, Punch and transient gain); `test_bitrate.sh` (all 11
AVFoundation file and loopback `127.0.0.1` stream cases plus the plugin's own
player through seeks, next song, pause and repeat); and an unsigned iOS `arm64`
release compile (`MAIAN_IOS_P2P=0 flutter build ios --release --no-codesign
--no-pub` with clean Ruby gem env for CocoaPods 1.17.0: built
`build/ios/iphoneos/Runner.app`, 33.7 MB, `Mach-O 64-bit executable arm64`).
Full unsigned packaging with Friends/Together/Party requires building
`maian_p2p/ios/MaianP2P.xcframework` first (`maian_p2p/build.sh --ios`).

**Not run on Build 84:** any real iPhone or iOS Simulator run, code signing or
provisioning, `test_stream.sh` (needs a simulator), live
Companion/Soulseek/friends/mDNS tests, `anyIPv4` Companion server tests,
real-library or Keychain tests, and the page a party's guests open. The
sections below give what was measured on the older bases.

## iPhone keeps up with the new player, Hub and Devices & Sync (IK1–IK15, 2026-12-23, local)

iOS line (Raul). **UNTESTED on a phone.** Made and measured on `59326b59` and
`db0670ed` (builds up to 67). The changes are in shared Dart behind an iOS
check: Android looks and reads as before.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| IK1 | **An iPhone on its side keeps clear of the island.** The notch or island and the round corners take 62 pt on each side of an iPhone 17. The tab bar kept clear of them; the Hub, Library and Search pages and the rest of the dock ran under them, the mini player's cover and play/pause too. The full player was right already. Upright nothing moves. | `mai_an_flutter/lib/app_shell.dart` | iOS | this row is the iOS change |
| IK2 | **Getting past the relay on an iPhone.** The tip said to plug in the USB cable. A cable carries nothing there without Personal Hotspot, so the tip, *Find it nearby* and the answer when no computer is found name Personal Hotspot instead. So do a typed address that does not answer, the note on songs that wait (a computer on the hotspot is as free as home), the way to the first link away from home, and songs kept on the computer. | `lib/sync/p2p_link.dart` (`p2pRelayTip`), `sync_paths.dart`, `sync_manager.dart`, `sync_dialogs.dart`, `lib/settings/sync_hub.dart` | iOS | this row is the iOS change |
| IK3 | Tests: `iphone_shell_sides_test` (on its side, upright, Android unchanged) and seven in `ios_sync_words_test`; `iphone_touch_test`, `iphone_hub_voiceover_test`, `iphone_sync_dialogs_test`, `iphone_transfers_swipe_test` (real swipes, 12 songs), `iphone_library_text_test`, `iphone_empty_library_test`, `iphone_pushed_pages_test`, `iphone_more_pages_test`, `iphone_title_bars_test` (IK14), `iphone_pin_test` (IK12), `iphone_cable_words_test` (IK15). | `mai_an_flutter/test/` | tests | – |
| IK4 | **The capsule switches take a thumb.** List and Roadmap, the Hub's Devices, Music and Friends, and the Library and Search views took taps over 30 to 36 pt; Apple asks for 44. They now do, drawn as before; the Hub, Library and Search bars take 2 to 6 pt more room. | `lib/ui/sliding_segmented.dart` | iOS | this row is the iOS change |
| IK5 | **VoiceOver on the Hub.** The stage takes taps on its links, so VoiceOver stopped on all of it, a button with no name. Its stops are now the devices and friends. A finger still picks a link. | `lib/network/hub_stage.dart` | iOS | this row is the iOS change |
| IK6 | **Pairing with large text.** With the keyboard up, the PIN dialog was cut off from 1.35× text on a small iPhone and at 2× on a large one; the transfers offer too, and on its side at any size. They now scroll, with the buttons in reach. The transfers offer is one scroll, songs included, so a swipe that starts on the songs reaches the last one and gets back to the cost; before, the songs scrolled by themselves and kept the finger. | `lib/sync/sync_dialogs.dart` | iOS | this row is the iOS change |
| IK7 | **Library rows grow with large text.** A song row was 64 high whatever the text; an iPhone's goes to 3.1×, and from 1.8× the title and artist ran into the next row. Search rows grew already. | `lib/ui/media_row.dart` (`heightFor`), `lib/library/track_row.dart` (`heightOf`) and its four users | iOS | this row is the iOS change |
| IK8 | **ENTER PATHS on the empty Library.** The button was under the dock on an iPhone on its side, and upright too with the largest text. The page scrolls now, under the header and the dock like the lists; where it all fits it stays in the middle. | `lib/library/library_screen.dart` | iOS | this row is the iOS change |
| IK9 | **A playlist and a chat on their side.** They open over the shell, which insets only its own pages (IK1), so their back button, songs and bubbles ran under the island. | new `lib/ui/iphone_sides.dart`, `lib/library/playlist_page.dart`, `lib/together/chat_page.dart` | iOS | this row is the iOS change |
| IK10 | **Downloads, Sharing and the Soulseek pages on their side.** As IK9: their back button, rows and message field began 16 to 20 pt from the edge, under the island. Messages, a conversation, Rooms, a room, the wishlist and Files share one frame, so one change covers them. | `lib/downloads/downloads_page.dart`, `lib/soulseek/iphone_sharing_page.dart`, `lib/soulseek/soulseek_chat_ui.dart` (`_Page`) | iOS | this row is the iOS change |
| IK11 | **The QR scanner.** On its side its title and words went under the island; the strips beside it stay black. At the largest text the words took all the camera's room, and with the camera refused *Open settings* was off the screen. The words now scroll in at most 30% of the height, and the refusal scrolls. | `lib/sync/qr_scan_page.dart`, `lib/ui/iphone_sides.dart` (`color`) | iOS | this row is the iOS change |
| IK12 | **A wrong PIN is said where it can be seen.** With the keyboard up the message landed below the PIN, out of sight, on its side at any text size and upright on a small iPhone from 1.35×: Connect seemed to do nothing. The dialog scrolls to it, and typing again brings the PIN back. **Corrected:** this row said the digits show at 3.1× on its side. They did not: the review measured 55% of the field's height on an SE and 74% on an iPhone 17. And an error taller than the dialog was shown from its end, without "Incorrect PIN". Now the digits show whole while typing, a long error shows from its first line, and a finger scrolls the rest; no text is made smaller. Typing again after an error shows the digits as whole as the first time (after the second review: on a zoomed SE on its side at 3.12×, 93% of their height showed over an assumed keyboard of 162 pt). On its side there is less room around the buttons and the field. The limit is below. | `lib/sync/sync_dialogs.dart` (`PinDialog`) | iOS | this row is the iOS change |
| IK13 | **Three more messages in Sync that named the cable** (the other four: IK15). Songs that wait, *Sync this phone* ⓘ and the reason for the relay now name the computer on the iPhone's Personal Hotspot (IK2). The Companion shows the relay's reason too and keeps its words. | `lib/settings/sync_hub.dart`, `lib/sync/p2p_link.dart` (`p2pWhyRelayed`, `p2pDialLine`: `iphone`), `lib/sync/sync_manager.dart` | iOS | this row is the iOS change |
| IK14 | **The last two title bars on their side.** *Soulseek on this iPhone* and the Companion lab page set in their lists but not their title bars: with the island on the left the back button was at 5 to 53 pt and the title began at 53, inside its 62 pt. Both pages now have the frame of IK9; the lists are set in once, not twice, and `PageHeader` is as it was. | `lib/soulseek/iphone_direct_search.dart`, `lib/soulseek/companion_lab_page.dart` | iOS | this row is the iOS change |
| IK15 | **The four older texts that named the cable.** A computer that forgot this phone, a relay that does not answer, when a kept song comes, and what the Companion is told when it asks for songs while the phone is on mobile data. On an iPhone they name the computer on its Personal Hotspot, a free path like home once the link is direct (see below). The last one's words moved out of `main.dart` so that a test can read them. | `lib/sync/remote_link.dart`, `lib/library/grey_actions.dart`, `lib/sync/file_range_rpc.dart` (`fillWaitsForWifi`), `lib/main.dart` | iOS | this row is the iOS change |

Checked (synthetic data and fake links only): the Runner builds for the
Simulator, so the *Keep the screen on* lines in `AppDelegate.swift` compile,
and they answer when called (P2P and Direct off, unsigned). The shell and the
player were looked at on an iPhone 17 simulator, upright and on its side. The
queue, mini player lever, Roadmap, lyrics, Hub, Devices & Sync and Forget
tests also pass when run as an iPhone.

The player, queue, Roadmap, lyrics, Hub, Friends and Devices & Sync were also
measured as four iPhones (320×568 to 440×956, and on its side) at 1×, 1.35×,
2× and 3.1× text, with reduced motion: they fit, and everything
to tap has a name for VoiceOver.

Found, not changed (shared with Android, for Chris to decide): on Android the
song rows and the PIN and transfers dialogs are as they were, so 2× text can
still cut them off, and the empty Library overflows on its side; with reduced
motion the Hub's activity card trips a layout check in debug builds only
(`AnimatedSize` with no duration, `together_screen.dart`).

Measured for IK12, IK14 and IK15 (invented input, no network, before and
after): the two title bars with the island left, right and on both sides, each
corner of the back button and a tap at its edge; the PIN on an SE and an SE
with Display Zoom, upright and on their side, and on an iPhone 17 on its side,
at 1×, 2× and 3.12×, typing, with a wrong PIN and with a long error read from
start to end; the four texts on iPhone and Android. Before, 4 of 14, 27 of 45
and 4 of 12 of these failed; now none. Typing again at once after a wrong PIN,
added after the second review: before, 4 of its 19 failed; now none.

The limit of the PIN dialog on its side, at 3.12× text: the digits show whole,
the first time and after an error, over a keyboard of up to 234 pt on an SE
(667×375), 179 pt on an SE with Display Zoom (568×320) and 261 pt on an
iPhone 17 (874×402). A taller one cuts them. On the zoomed SE the buttons
start to be cut above 254 pt, and above 280 pt a tap at their centre no
longer works.

**These keyboards are simulated.** The tests cover the bottom of an invented
screen with 200, 162 and 209 pt, heights assumed and not measured on a phone;
a real number pad, or a password bar above it, may be taller. A swipe that
starts on the caret moves the caret, as in any iPhone text field; from
anywhere else in the dialog it scrolls. Known and left: on an upright SE with
Display Zoom at normal text the dialog opens scrolled to the digits, with its
title just out of sight; the words under it name the computer too, and a swipe
brings the title back.

**Not checked: moving to Personal Hotspot while connected.** IK15's texts on
when a kept song comes and on the Companion's copies show while the phone
reaches the computer through the tunnel on mobile data. They come true once
the link turns direct, after the computer joins the hotspot. The phone looks
for it from one address, the first that is not a VPN's (`resolveLocalIp`), and
on an iPhone that may be the mobile one. With fake links in the review it
turned direct within 5 minutes with the hotspot's address first; with the
mobile one first it could still be on the tunnel after 5 minutes, until the
app was closed and opened again. Which comes first on a real iPhone is not
known. That was so before IK15, which changes words only. This was measured
before FC1 and FC4 below. On mobile data the phone now asks from the hotspot's
own address, so it should turn direct sooner. That was read in the code, not
measured. With a VPN on, an iPhone may not say that it is on mobile data, and
then the phone asks as it did before.

The live bitrate, and lyrics after a seek: IB1, IB2 and IB4.

Needs a phone: whether the screen stays on with lyrics, the lyrics' timing by
ear, the lever and swipes by thumb, the vibration, a computer that goes to
sleep and wakes, Personal Hotspot past a relay, Forget with a spare
pairing, VoiceOver on the Hub, and on its side a transfers offer with many
songs, the empty Library, a playlist and a chat, Downloads, Sharing and the
Soulseek pages, the two title bars of IK14 with the island on either side; the
scanner's live picture on its side (the tests give it an invented camera); the
PIN on its side with the real keyboard, whose height decides whether the
digits show whole at the largest text, a wrong PIN and typing again, and a
long error there; and the ways IK15 names: connected over mobile data, the
computer then joins the iPhone's Personal Hotspot (does the link turn direct,
and do kept songs and the Companion's copies start, before and after opening
the app again), and pairing again over it.

## iPhone only: live bitrate, and exact seeks beyond MP3 (IB1–IB6, 2026-12-23, corrected 2026-12-24, local)

**UNTESTED on an iPhone or a simulator.** iOS line (Raul). Made and measured on
`59326b59`, on macOS's AVFoundation with synthetic songs. Android and the
Companion behave as before.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| IB1 | **The bitrate as it plays, on iPhone**: the stored size of the packets of the last two seconds heard, as Android counts it. Not the network's speed, nor an average. | `packages/just_audio/darwin/…/MaianBitrate.{h,m}` (new), `AudioPlayer.m` | iOS | native: needs a build |
| IB2 | **Seeks in local FLAC and bare `.aac` land where they say.** Only `.mp3` asked for precise timing. The others were off by seconds, and the lyrics with them. | `lib/player/audio_handler.dart` | iOS | behind `Platform.isIOS` |
| IB3 | **Tried and left out.** A streamed song that was whole on the phone (cached, or its own file) asked for exact timing too. On an iPhone that could freeze the app for about 9 s on a jump to a cached FLAC: see below. No stream asks for it, so each opens and seeks as on `ios/5.3`. | none | – | nothing to do |
| IB4 | **No number from another moment, on iPhone**: it goes at every seek, however short, when the song is to play from another copy or at another quality, playing or paused, and when the player doesn't know. An answer asked for before a seek is dropped, and nobody asks while paused or while a seek still waits for the player. A seek says so itself (`PlayerController.seeks`), from the app, the lock screen or a headset. So a player that corrects its time by under a second, as it does while a song loads since `41053b90`, doesn't take the number away. Android keeps the last number until the next one, as before. | `lib/player/ui/live_rate.dart`, `player_controller.dart` (`seeks`), `audio_handler.dart` (`sought`), `lib/main.dart` | iOS | behind `TargetPlatform.iOS`; on Android the count is kept and nobody listens |
| IB5 | **Left out with IB3**, which it was for: a cached song dropped from the cache before it opened gave its exact timing back. | none | – | nothing to do |
| IB6 | Test: the app's own wiring (`joinStreams`, out of `startApp` so that a test can run it), a real `SongStreamer` and a cache holding whole songs, down to what the phone's player is handed. Guests' songs streamed into a shuffled queue at a party still play next, in turn, as Build 76 has them. With IB3 put back it fails; IB3's own tests gave the player an answer of their own, and none looked at the app's. | `lib/main.dart` (`joinStreams`), `test/cached_stream_timing_test.dart` | tests | – |

**What the iPhone can tell, by format:**

| Format | A local file | Any stream, cached or not |
|---|---|---|
| M4A with AAC or ALAC (also the converted tiers) | bitrate, exact seeks | bitrate, exact seeks |
| MP3 | bitrate if it varies, exact seeks | no bitrate, approximate seeks |
| FLAC | bitrate, exact seeks | no bitrate, approximate seeks |
| Bare AAC (`.aac`) | bitrate, exact seeks | no bitrate, approximate seeks (plays since RA1) |
| WAV and other PCM | no bitrate: it never changes | the same |
| Opus, Ogg and the rest | not measured | not measured |

A local file is one the phone plays from its own library. The same file played
through a stream counts as a stream.

**Measured again on 2026-12-24** with the timing the app asks for now, one 80 s
song in each format, after a seek to 0:45. On a Mac; the streams' bytes came from
the same process, on a thread of their own:

| | Off the clock | Bitrate shown, start and after the seek (true) |
|---|---|---|
| FLAC, stream | 6.8 s | none |
| MP3, stream | 0.05 s in this song; up to 16 s below | none |
| Bare AAC, stream | 4.9 s | none |
| M4A with AAC, stream | 0.00 s | 115 and 143 kbps (114, 143) |
| M4A with ALAC, stream | 0.00 s | 615 and 998 kbps (599, 998) |
| FLAC, local | 0.00 s | 455 and 805 kbps (439, 805) |
| MP3, local | 0.00 s | 84 and 122 kbps (83, 122) |
| Bare AAC, local | 0.03 s | 115 and 143 kbps (117, 145) |
| M4A with AAC, local | 0.00 s | 115 and 143 kbps (114, 143) |

A song shows no number until its bitrate has been seen to change, so one with a
constant bitrate normally shows none, on either platform. The exception: when a
song known to vary goes on from a constant copy (a FLAC, then a 320 kbps MP3),
iPhone and Android can both show that copy's bitrate. That number is right for
the copy playing. It is not the fault fixed in `c39b963b`, where the iPhone kept
the number of the copy before.

There is no number in the first half second after a start or a seek. WAV was
only checked for exact timing, not played through the harness.

**Why seeks matter for lyrics.** The test song says its own time by its pitch,
so the second really heard is known:

| | Off the clock after a seek |
|---|---|
| Variable MP3, default timing, 9 seeks, local or streamed | median 3.8 s, worst 5.8 s |
| MP3 with extreme changes, local or streamed | median 9.7 s, worst 16 s |
| FLAC, default timing, with or without a seek table | 1.5 to 8 s |
| Any of them with precise timing | under 0.03 s |
| M4A, either way | under 0.01 s |

Real songs change less than these and will be less far off.

**The trade-off.** Precise timing makes AVPlayer fetch all that comes before
the place sought. For an MP3 streamed for the first time at 150 kB/s:

| | Default (used) | Precise (not used) |
|---|---|---|
| Sound after the tap | 1.0 s | 2.6 s |
| Seek from 0:03 to 3:00 heard after | 0.6 s | 13.7 s |
| Fetched by then | 0.7 MB | 2.8 MB |

So a stream keeps its fast, approximate seeks and shows no number. An 82 MB
local FLAC with precise timing was ready in 0.24 s on the Mac. An iPhone may be
slower.

**Why a cached stream doesn't ask for it either (IB3).** A stream's bytes
come from just_audio's proxy, which is Dart, and on an iPhone Dart runs on the
main thread. On a jump the player asks the new song for its position on that
same thread, and with precise timing AVFoundation holds the question until it
has read the song. Each waits for the other. The independent review measured it
with this player code on a Mac, on Build 75, with a 31 MB FLAC, all of it at
hand, served 64 KB at a time from inside the process:

| Jump to the FLAC | Main thread held about 9 s |
|---|---|
| Precise timing, bytes from the main thread at 6 to 21 MB/s | 28 of 52 runs |
| The same, 32 MB/s or faster | 0 of 20 |
| Precise timing, bytes from another thread | 0 of 10 |
| Default timing, as now | 0 of 27 |

At 2 MB/s the ordinary change to the next song hung too, 3 of 3 times. Measured
again here with a 17 MB FLAC: 9.1 s in 3 of 3 runs at 2 MB/s, none in 13 at 6 to
16 MB/s, and none in 16 with default timing. On Build 76, the same: 3 of 3 at
2 MB/s, none in 3 at 6 MB/s, and none in 6 with default timing.
How fast Dart serves on an iPhone, and whether iOS waits in the same way, are not
known: this was never seen on a phone. IB5 had met the same wait, but only for
songs no longer in the cache, with bytes from another process.

To have exact timing in cached songs, the player would have to be given the
finished file itself and not the proxy's address. That is not done here.

**For Chris to decide (shared, not in these commits).** (1) IB4 on Android too:
one commit, on the local branch `rdurandealba/ios53-bitrate-clear-android-proposal`.
(2) Whether a first-time stream should trade slower seeks and more data for
exact lyrics, or hide the timed line after a seek until the time is known. The
same now goes for a cached stream, where giving the player the file would do.
Android has the same gap for streamed MP3s
(`mai_an_flutter/docs/PLAYER_REDESIGN.md`, D3). (3) Wi-Fi only for a song
dropped from the cache after it opened, above.

**Checked on `db0670ed`,** offline and one at a time: `live_rate_test`,
`stream_timing_test`, `precise_stream_test`, `streaming_test`,
`player_controller_test` and `player_cost_test` (78 pass). `live_rate_test` seeks
by -1 to -1001 ms and 1 to 2000 ms with an answer on its way, five times back by
900 ms while paused, and corrects the time by up to 999 ms. It changes the copy
paused, stopped, and playing while the new one loads. `stream_timing_test`
ran the handler itself through queue edits, dropped songs, jumps and seeks, with
IB3 and IB5 on; it and `precise_stream_test` left with them. That `main.dart` joins
the handler's `sought` to the controller, and that a jump and a seek from the lock
screen say so before they start, is run by IB6's test.
Only the sequence listener says the queue after an edit, and the next song's
timing is looked at again also when neither the queue nor the song changed. The
`Platform.isIOS` branches in `audio_handler.dart` can't run in a test on a Mac;
in a private copy with them forced on, that test and `player_cost_test` pass
and every song put in was given exact timing, as IB3 then did. `lib` analyses with nothing new.
`AudioPlayer.m`, `UriAudioSource.m` and `MaianBitrate.m` typecheck against the
iOS SDK; the app itself was not built.

**Checked before, on `59326b59`,** with the same native code: `tool/apple_audio/test_bitrate.sh` (new, a Mac without a simulator), 11
cases, and the plugin's own `AudioPlayer.m` through a start, a seek, the next
song, a jump, a pause and a repeat. Counting added no request to the stream. On
Build 76 the cases that play files were run again; see above.

**Needs an iPhone:** the number with FLAC, MP3, M4A and a stream, also while one
loads, after short seeks from the app and the lock screen, and after another
quality or copy is picked, playing and paused; lyrics after
several seeks in a FLAC; a large FLAC's start and seek time; the change between
songs by ear; battery with the player open; **a queue of cached FLACs with the
computer off: Next ten times, taps on rows, skips from the lock screen, and one
running into the next, with no freeze**; Wi-Fi only on mobile data with a song
dropped after it opened. `test_stream.sh` on a simulator.

## iPhone only: bare AAC files stream (RA1–RA2, 2026-12-23, local)

**UNTESTED on an iPhone or a simulator.** iOS line (Raul). Made and measured on
`59326b59`, on macOS's AVFoundation with synthetic songs. Android, the Companion and the bytes sent are unchanged.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| RA1 | **A bare `.aac` file (ADTS) plays when streamed.** It failed with "Cannot Open", also when it was whole in the cache or was the phone's own file played through a stream. A queue stopped there. The player is now told `audio/aac` when the first three bytes are an ADTS frame or an ID3 tag. | `lib/stream/song_audio_source.dart` | iOS | behind `TargetPlatform.iOS` |
| RA2 | **A failed read of those first bytes is in the link journal.** The song failed with no word there. It says *The start of the song couldn't be read*, not the error itself, which can name an address or a file. When the link is weak it says so in WL3's own words, which quote nothing. The next request reads them again, as before. | `lib/stream/song_audio_source.dart` | iOS | same |

**Cause.** The catalogue calls a bare AAC file and AAC in an M4A both `aac`,
and so are converted copies. All were announced as `audio/mp4`. AVFoundation
goes by that type for a stream. The same bytes open from a file, and as
`audio/aac`, so neither the codec nor the files were at fault (made with two
encoders, ffmpeg's and Apple's). Changing the type for every `aac` would not
do: ALAC in an M4A whose bit depth is unknown is `aac` too, and fails as
`audio/aac`.

**Through the phone's own client, cache and proxy, to AVPlayer.** Each case
plays, seeks to 0:45 and answers a range from the middle of the file:

| Streamed | Told before | Told now | Before | Now |
|---|---|---|---|---|
| Bare AAC: LC from two encoders, HE-AAC, with an ID3 tag | `audio/mp4` | `audio/aac` | Cannot Open | plays |
| Bare AAC, cached whole with no computer; the phone's own file | `audio/mp4` | `audio/aac` | Cannot Open | plays |
| M4A with AAC (two encoders) or ALAC, bit depth known or not | `audio/mp4` | same | plays | plays |
| Converted: AAC 320, 256, 192 | `audio/mp4` | same | plays | plays |
| Converted CD, FLAC, MP3, WAV, AIFF | their own | same | plays | plays |

A queue of M4A, bare AAC, a converted copy and FLAC moves on by itself in the
plugin's own `AudioPlayer.m`, and the equalizer's tap attaches to each (with
its iOS branch forced on in a Mac build).

**Known limits.**

- Seeks in a bare AAC stream are approximate, as in a local file: 0.3 to 5.7 s
  off in these songs, whose bitrate moves a lot. AVFoundation also guesses the
  length (86 to 126 s for 80 s). So it is for one whole in the cache too (IB3).
  A local `.aac` file is exact (IB2).
- An MP3 without a tag that is named `.aac` still fails, as before.
- Not tested: ADIF, LATM, Opus and Ogg.

**For review (shared code, read and not changed).**

- The journal's other stream failures are not redacted. `SongStreamer.readFailed`
  and the failures around opening a stream pass the error's own text, which can
  hold an address, a port or a file path, and the phone sends its journal to the
  computer. Android too.
- After a part in the middle of a song fails for good, that song's open stream
  has no source left, and the source keeps it: later requests for missing parts
  fail until the song is put in the queue again. Only a failure while opening is
  tried afresh.
- The phone's own file, played through a stream, still fails without a line in
  the journal.

Checked: `streaming_test` (4 new tests; the two for the iPhone fail without the
fix), `file_range`, `stream_fill` and `stream_converter` tests.

RA2 and the cached case: eight named cases of `streaming_test`, three of them
new, in a sandbox with no network and no home folder. The journal's fails
without the fix. Not run again: the rest of that file, or anything on Android.

**Needs an iPhone:** stream a bare `.aac` for the first time, then again with the
computer off; seek in it, also from the lock screen; let the queue run from an
M4A into it and on to a FLAC, with the equalizer and Punch on; a converted song
on mobile data, and an ALAC, as before.

## Companion tests: wait for the idle session to clear its scratch folder (ST1, proposed)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| ST1 | Wait for the fake engine’s temporary folder to disappear before test teardown removes its parent. No production code changes. | `mai_an_mac/test/host_soulseek_engine_test.dart` | macOS, Linux | No action |

## Soulseek: one rule for leaving the app (2026-12-24)

**UNTESTED on devices.** A search on Android checked the VPN, logged in and
ended with "You left Mai-An, so it disconnected" while the app was open. The
app reopened after Android had closed its screen but kept the process: Flutter
then goes from detached straight to resumed, without `onShow`, and Soulseek
only listened to that. The less eager rules (Continue over VPN, Keep Mac
session) were iPhone only, so Android had none.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| SL1 | **One answer to "is the app on the screen"** (`AppVisibility`), taken from the states themselves and used by Soulseek, the player, sync, friends and Jarvis alike. It replaces two lists of calls, one in `onShow` and a shorter one in `onResume`. | `mai_an_flutter/lib/core/app_visibility.dart`, `lib/main.dart` | phones | shared Dart, same behaviour |
| SL2 | **One place decides what leaving does** (`_leave`). What the user chose to keep running (Stay online, Keep Mac session, Continue over VPN) is one check. On Android the session ends after 30 s out of sight (`leaveGrace`), or once moving files finish; a login under way goes on. The VPN going ends it at once, as before. | `mai_an_core/lib/soulseek/session.dart`, `soulseek_ui.dart`, `mai_an_mac/src/ui/page_search.dart` | Android | same rule, no 30 s: iOS suspends the app before that |

## Finding each other faster, on less battery (2026-12-24)

**UNTESTED on devices.** The phone tried one route at a time and one computer
at a time, so each one that was off cost its whole wait. Measured on one
computer with the real tunnel, over the internet: with the first computer off,
the second was reached in 2.6 s (about 20 s before, going by the code's waits).
Battery use is not measured.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| FC1 | **Every route at once.** The cable, all home addresses and the tunnel are asked together; the best answer wins, and a better one gets 200 ms more to arrive. Private addresses are skipped on mobile data. | `mai_an_flutter/lib/sync/sync_manager.dart`, `sync_paths.dart` | phones | shared Dart |
| FC2 | **An answer is never dropped.** A computer heard while another look was running was ignored; it now waits its turn. | `sync_manager.dart` | phones | shared Dart |
| FC3 | **Up to four computers dialled together** through the tunnel (`also` in the start config, status `dials`). The preferred one gets 2 s more. The tunnel then stays with the computer that let the phone in, so a token never reaches another. One that refuses is skipped at once. A library without `dials` keeps the old turn-taking. | `maian_p2p/src/tunnel.rs`, `src/lib.rs`, `remote_link.dart`, `sync_manager.dart` | phones | new `MaianP2P.xcframework` |
| FC4 | **Quieter search on the Wi-Fi**: every 2 s for 30 s, then every 15 s, and often again when the network changes. On mobile data nothing is sent unless the hotspot is on; the phone still listens. | `discovery.dart`, `sync_paths.dart` | phones | shared Dart |
| FC5 | **The friends connection rests** when the app is out of sight and linked to a computer on the household's list (seen within a day) that answers friends. Not while listening along, or playing with a friend who may see it. It opens for something to send and rests again after 30 s. | `mai_an_core/lib/src/friends/runtime.dart`, `listen.dart`, `friends_phone.dart`, `lib/main.dart` | phones | shared Dart |
| FC6 | **No more constant check for a direct path.** The tunnel waits to be told that its paths changed. | `maian_p2p/src/tunnel.rs` | all | new `MaianP2P.xcframework` |

## Battery: music away from home (2026-12-29)

**UNTESTED on devices; the battery itself is not measured yet.** A Pixel 8 went
from 84 to 74% in 37 minutes on mobile data. The link journal: the songs were on
the phone, nothing streamed, the screen was on for 19 of 42 minutes, and the
tunnel to the computer was up nearly all the time because music played. An idle
tunnel over the internet, measured on a computer with the real relays: 23 bursts
and 84 KB sent a minute, never quiet for 5 s (iroh's keep-alive, which it does
not let an app lengthen). A mobile radio needs about 10 s of quiet to rest. The
player pages were counted too: 1 to 4 frames a second, so not the cause.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| BA1 | **Music alone holds the link only at home** (cable, Wi-Fi). Over the internet it goes a minute after its last use (`letGoAfter`), ten with a Companion page open (`watchedFor`). A streamed song (until BA6), a transfer, the computer's player, a wake and Stay reachable hold it as before. The computer wakes the phone when its page opens or someone acts there. | `mai_an_flutter/lib/sync/sync_manager.dart` (`_musicHolds`, `_letGoIfUnused`), `sync_paths.dart`, `lib/main.dart` | Android | unchanged: an iPhone can't be woken |
| BA2 | **A computer lost while music plays** is looked for for 5 minutes, not without end. | `sync_manager.dart` (`lookWhilePlaying`) | Android | unchanged, as BA1 |
| BA3 | **The friends connection stays at rest** when the phone lets the link go by itself. It used to come up in the link's place, with a relay connection of its own. Its upkeep runs once a minute then, not every 15 s. | `sync_manager.dart` (`friendsStandIn`), `friends_phone.dart` | phones | shared Dart |
| BA4 | The Companion says "The phone is saving its battery" when it left for that. | `mai_an_mac/src/phone_away.dart` | all | n/a |
| BA5 | **On mobile data and out of sight the friends connection always rests**, also with no computer to stand in for the phone (BA3 left it up when the computer was off) and while music plays that friends may see (`FriendListen.live` kept it up for the whole playback, computer or not). It opens for 30 s at each song that starts, when a friend sees what plays, for anything to send, and for a visit every 15 min (`visitEveryMs`). A listen-along, an open invitation and Stay reachable keep it up; on Wi-Fi nothing changes. A friend who is away isn't dialled again before the next song or 5 min. The price: a friend's message can wait up to 15 min, and joining works in the half minute after a song starts, which the refusal now says. | `mai_an_core/lib/src/friends/runtime.dart` (`sparing`), `listen.dart`, `friends_phone.dart`, `sync_paths.dart` (`friendsSpare`) | Android | unchanged: never `friendsSpare` |
| BA6 | **Streamed songs come in bursts** when the app is out of sight and the link runs over the internet. On mobile data nothing was fetched ahead and the song playing was read 90 s ahead, so data trickled in for the whole playback and held the link (BA1). Now the rest of the song playing (`SongStream.fetchRest`) and the whole next one are fetched at once, and the link goes 10 s later (`letGoAfterSong`); the next song change brings it back. The phone remembers which copy came (`_here`), so a converted one plays with nothing connected. While a song wanted is missing the link stays and it is tried again every 15 s, so a weak connection behaves as before. Songs over 60 MB (`burstMost`) stream as they play. "Wi-Fi only" is kept to. A song skipped was fetched for nothing. | `mai_an_core/lib/src/song_stream.dart`, `mai_an_flutter/lib/stream/streamer.dart` (`goOn`, `needsLink`), `player/audio_handler.dart` (`nextStreamed`), `sync_manager.dart` (`inBursts`, `songsHere`, `onOutOfSight`), `lib/main.dart` | Android | unchanged: never in bursts |

**Needs a phone:** the same walk with local music and the screen off, then
`adb shell dumpsys batterystats`; opening the Companion while the phone plays
away from home; a streamed album on mobile data with the screen off, also
through a stretch with no signal; a friend's message sent meanwhile, with the computer off; a
friend joining just after a song starts.

## Songs over a weak link (2026-12-24)

**UNTESTED on devices.** A phone on mobile data was linked directly, yet no
song played: the line lost 6 to 45% of its packets, 512 KB took longer than the
30 s allowed, and what the computer gave up on was still being sent. Measured
on a simulated link (256 kbit/s, 2% loss): 32 KB after three abandoned uploads
took 8 s, now 2 to 3 s (1.4 s with nothing abandoned).

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| WL1 | **A cancelled part stops.** `file.range` ignored the computer's `cancel`. It now drops the upload and closes its socket with a reset (`SO_LINGER` 0). The tunnel passes a reset on as a stream reset, so the bytes it had already taken are dropped too; before, it treated any close as a normal end and sent them all. | `mai_an_flutter/lib/sync/file_range_rpc.dart`, `companion_client.dart`, `lib/main.dart`, `maian_p2p/src/tunnel.rs` | all | new `MaianP2P.xcframework`; the reset uses Apple's own constants, check on an iPhone |
| WL2 | **Parts sized to the link** (`LinkPace`, per device): the first is 128 KB, doubling up to 512 KB while quick, cut to about 4 s' worth when slow, an eighth (at least 32 KB) after a timeout. Parts that arrived stay in the cache, so a retry carries on. Works with an older phone or Companion at the other end. | `mai_an_core/lib/src/link_pace.dart`, `song_stream.dart`, `fill.dart`, `mai_an_mac/src/playback.dart` | all | shared Dart |
| WL3 | **"Connected directly to …, but the connection is weak"** when parts time out, and "…, but the connection is weak" on the link's status line for two minutes after a part that was too slow (under 256 kbit/s) or never came. An iPhone that may just be asleep isn't called weak. | `song_stream.dart`, `p2p_link.dart`, `sync_manager.dart`, `mai_an_mac/src/server.dart`, `src/ui/mac_player.dart` | all | shared Dart |

## Hub on a narrow screen (HB1, 2026-12-26)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| HB1 | In Care, the Backup, Database and Caches buttons wrap below the description when they would crowd it. The order and confirmations stay the same. | `mai_an_mac/src/ui_style.dart` | macOS, Linux | No action |

## Hide from Hub (Raul, PR #4; 2026-12-23)

**UNTESTED on devices.** Synthetic graph, sync, restart and phone widget tests only.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| HUB2 | **Hide from Hub** in the phone sheet and the Companion's phone menu (PR #4, there "Forget device"). For a phone unreachable and unseen for at least a week. The computer checks the ID, last announcement, song count and links again, then hides that record on its own Hub and phones viewing it. A fresh announcement brings it back. No key, file or synced record changes. Remembered graphs are read-only for this. Changed on merging: a phone with songs can be hidden too (the confirmation says how many); Remove from the household stays beside it; a phone paired by QR code (no catalogue ID) is found by its name again, so it keeps Remove and its details; of phones with one name, the one seen last is the one in use; the device lists leave hidden phones out. | `mai_an_mac/src/server.dart`, `ui_server.dart`, `ui/page_devices.dart`, `mai_an_flutter/lib/network/`, `sync/companion_client.dart` | all | shared Dart, needs an updated Companion and a paired phone |

## Server mode, and the computer's own fixes (2026-12-22 to 24)

**UNTESTED on devices.** SRV1 to SRV4 replace *Low power*, which was in this
branch for two days and never released, and *Low-power analysis* before it.
A stored `low_power` setting or an old `--low-power` option is ignored.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| SRV1 | **Server mode is one switch** (Settings, `maian server on\|off`). It sets up the start-up service, hands the running copy over to it, and undoes only what it set up. Linux: systemd user service with lingering. Mac: a LaunchAgent that starts the app again within a minute if it died, but not after a Quit. A server never ends with its page. | `mai_an_mac/src/server_mode.dart`, `src/os/`, `cli/maian.dart` | macOS, Linux | none |
| SRV2 | **A server stays awake on mains power**: `caffeinate -s`, or `systemd-inhibit` for sleep and idle (idle only when nobody is logged in: polkit refuses the rest). Released on battery. | `src/os/`, `src/server.dart` (`keepStandby`) | macOS, Linux | none |
| SRV3 | **Songs first** (`SongsFirst`). Analysis, conversions of the library, file hashing and other computers' background fills (`bg=1`) wait while a song is being sent or converted for a listener, two minutes at most, and run at a lower CPU priority. | `src/songs_first.dart`, `src/ffmpeg.dart`, `src/server.dart`, `library_conversion.dart` | macOS, Linux | none |
| SRV4 | **Soulseek on servers and on Linux.** One gate: the VPN check (replaces 5.2 D13, D16, D18, D19). A server keeps the household's logins. The Linux bundle ships `maian-vpn` and the engine, signed with a key made for that build; CI checks both. The phone lists a server under "On:" when it can download. | `src/server.dart`, `cli/maian.dart`, `tool/make_linux.sh`, `tool/host_engine.sh`, `.github/workflows/linux-bundle.yml` | macOS, Linux | shared Dart (Low power's row is gone) |
| APP1 | **On a Linux desktop the Companion is an app, not a start-up service.** The installer adds an app icon (with *Quit* on right-click). It runs `maian open`, which opens the page or starts a Companion that stops 10 s after its last page closes (2 min if none opens). An update started there comes back the same way. Without a desktop the installer still sets up the service, and a computer that already has the service keeps it; `maian server on` makes a desktop an always-on server. `install.sh --from FILE` installs a local build. | `cli/maian.dart`, `src/server.dart` (`endWithPages`), `src/self_update.dart`, `install.sh`, `tool/make_linux.sh`, `tool/linux/mai-an-companion.desktop` | Linux | none |
| QR1 | **Pair with QR code works on Home.** The code was made but the card never redrew, so nothing showed; it did in Settings. | `mai_an_mac/src/ui/page_home.dart` | macOS, Linux | none |
| APP2 | **One Companion per data folder.** A second one (the icon clicked twice, `maian serve` beside the app) used to run on the same databases, and took `ui.port` with it when it stopped. Now it opens the running one's page and ends; as a service it fails, and systemd starts it again once the other has stopped. The lock (`running.lock`) goes with the process. `install.sh` says when systemd refuses the service, and asks nothing without a terminal. | `mai_an_mac/src/home.dart`, `mai_an_mac/cli/maian.dart`, `mai_an_mac/install.sh`, `mai_an_mac/test/one_companion_test.dart` | macOS, Linux | none |
| APP3 | The phone's tests against the real Companion, and over the remote link, run on Linux too. | `mai_an_flutter/test/` | tests | none |
| N1 | **The nearest relay is used.** iroh times relays over UDP and stops at two answers; a network that lets UDP through to the US relays only left a computer in France on a US one. The computer now times all four over TCP, and moves to one iroh never measured when it is at least twice as fast, keeping its public address for direct links. All four come back when the network changes or that relay stops answering. The phone follows by itself. | `maian_p2p/src/nearest.rs`, `tunnel.rs` | macOS, Linux | none |
| N2 | **"No relay answers" was wrong**: the check asked for iroh's relay by a name ending in a dot, which its certificate doesn't have. And the computer now says when the Wi-Fi keeps the two devices apart, instead of "no direct path yet". | `mai_an_flutter/lib/sync/p2p_link.dart`, `remote_link.dart`, `mai_an_mac/src/p2p_host.dart`, `maian_p2p/src/tunnel.rs` | all | new APK for the phone's own check |
| N3 | **A Linux desktop is a Companion, not the server** (changes 5.2 D17): it plays songs, and Settings can make it the server. Linux without a screen stays the server. Soulseek on Linux: see SRV4. The phone interop tests run with and without a screen; the port-mapping test waits for its task (it failed by timing). | `mai_an_mac/cli/maian.dart`, `src/server.dart`, `src/ui/` | Linux | none |
| HUB1 | **The Hub's graph keeps every device in view.** Long names ran past the edge and were cut, a link's words printed over the device above it, and a narrow window shrank everything. Names are shortened to fit (hover for the whole one), and the page asks core for a layout in its own size. The phone's graph had the overlap too. | `mai_an_core/lib/src/graph_layout.dart`, `mai_an_mac/src/ui/net_graph.dart`, `page_devices.dart`, `mai_an_flutter/lib/network/household_graph.dart` | all | new APK for the phone's graph |
| E1 | **No Companion left running.** A copy started by the older icon's command (`serve --no-open`) stayed after its page closed. On a Linux desktop it now ends with its page however it was started, except from a terminal, with `--headless` or as the service. A watchdog isolate ends a stop that hangs after 10 s (a second signal: at once); a stop during the start counts; a page that can't start ends the rest; an icon click just before the end waits for the browser. `maian quit` (also `maian stop`) says Stopped only once the process is gone, and ends one that is stuck or paused. The installer does the same for every copy it replaces. A page left open on a device that went away counts for 60 s. The process is named `maian`. | `mai_an_mac/src/stop_guard.dart`, `src/home.dart`, `src/server.dart`, `src/ui_server.dart`, `cli/maian.dart`, `install.sh`, `test/stops_test.dart` | Linux (watchdog and `quit`: Mac too) | – |
| UPD1 | **An app update from the computer uses the best path.** It ran on the address it started on: moving to Wi-Fi or the cable closed the tunnel under it, and in the background the tunnel closed too, as an update didn't count as a transfer. Now a relayed link gets 8 s to turn direct and the home addresses are tried at once; while relayed, they are tried again every 20 s; on a move or a drop the download carries on from its last byte (not to another computer, and a costlier path asks). Cancel works on a silent link. A cut-short piece is kept a day instead of being deleted at the next start; other builds' downloads go. The card says "through a relay". | `mai_an_flutter/lib/sync/app_update.dart`, `companion_client.dart`, `sync_paths.dart`, `lib/main.dart` | Android | – |
| BLD1 | **The phone app's build cleans up.** Cancel before flutter had started was ignored; one that ignored the stop left the build "running"; the last build's `gradlew --stop` could end the next build's Gradle; quitting left flutter and Gradle behind; a cancelled or failed build kept the raised number; a failed copy stayed in `updates/`. The browser asks before the last page closes on a build. The page and the build's log say when `key.properties` or its keystore is missing. | `mai_an_mac/src/builder.dart`, `updates.dart`, `server.dart`, `src/ui/app.dart`, `page_updates.dart` | all | – |

## Raul's shared branch merged, and Soulseek's search-text help on Android (2026-12-22)

**UNTESTED on devices.** Merged `proposal/ios53-iphone` (`b648c68`) and
`proposal/ios53-shared-review` (`18f5c62`), and picked `d7adb20` from
`proposal/ios53-cache-trim`. The rows marked *Held* in the iPhone section
below are in now, reviewed for Android, macOS and Linux; the iPhone-only
parts were left to Raul.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| M1 | The phone half of PR #3: queue handoffs confirmed in both directions (`queue.take_over`, `queue.hand_over`), playback copies over the LAN on iPhone, clearer Soulseek sizes and pause lines. The 6 known `companion_transport_test` failures are fixed. | see `51d212b`, `3a2e73f`, `a2540a0`, `0df60c2`, `fa9786d` below | all | from Raul |
| M2 | The phone's cache of converted songs no longer counts or deletes a conversion still being written. | `lib/stream/stream_converter.dart` | Android, iOS | shared Dart |
| M3 | **"This phone" works when the computer is gone.** With the link down or the computer's page closed, M1's return did nothing and said nothing. The phone now takes over from the last song and second it heard of, sends a stop if it still can, and says when the computer may still be playing. | `lib/player/computer_remote.dart` (`_leaveUnreachable`) | Android, iOS | shared Dart: check on an iPhone |
| M4 | **The search-text help on Android**, while Soulseek is on: tidied text, *Searched for …*, *Search as typed*, *Did you mean*, no autocorrect in the box. Text Soulseek can't search ("M") says why, and on Android still searches the library. With Soulseek off nothing changes. The iPhone's locked and incomplete reply counts need the Android engine to report them; not done. | `lib/search/search_controller.dart` (`tidiesQuery`), `search_screen.dart` | Android | *Try again* and *Go online* now repeat the search as it was typed |

## iPhone release builds: no personal build paths (IP1–IP4, 2026-12-22, local)

iOS line (Raul), local commits on the candidate, not pushed. Release tooling
only: `scripts/build_ios_unsigned_ipa.sh` exists only on the iOS line, and
no app code, Android, Mac Companion, pubspec or dependency changes. The app
version and every row below keep their status (**UNTESTED on devices**).
Why: an independent staging check of candidate `28cebb8` found that a
normal run from a home checkout puts the builder's home folder in the
`.ipa` (debug stabs in `Runner` and `maian_native`, and the plugin
registrant's `file://` URL in `App.framework`). Public build 47 was clean
only because it was built from a neutral `/private/tmp` layout.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| IP1 (3cda2f2) | **The unsigned `.ipa` script fails closed on personal build paths.** New step 4f runs a read-only check on the staged `Payload/Runner.app`: `/Users/`, the account's real home and any `MAIAN_PRIVACY_TERMS`, as text, `%2F`/`\/` paths, UTF-16 and inside gzip/zlib files (`NOTICES.Z`), plus file names and symlink targets. Findings (exit 1) or anything it cannot inspect (exit 2) stop the run without printing the matching text. The `.ipa` and `.sha256` are made in the staging folder and only then copied next to the destination and renamed, so a run that fails before that step leaves an earlier pair as it was. The two renames happen one after the other, not as a pair: after an interruption, check both with `shasum -a 256 -c` before distributing. Nothing is stripped; flags unchanged. | `scripts/build_ios_unsigned_ipa.sh`, `scripts/ios_ipa_privacy_check.py`, `scripts/tests/` | iOS (release tooling) | this row is the iOS change |
| IP2 (aed479d) | Docs: the neutral source, SDK and DerivedData layout (`git archive` into `/private/tmp`, APFS clone of the SDK, HOME, `CFFIXED_USER_HOME`, TMPDIR, `PUB_CACHE`, `CP_HOME_DIR` inside it) and the new check. | `docs/IOS_SIDELOADING.md`, `docs/RELEASING.md`, `CHANGELOG.md` | — | — |
| IP3 (932f856, docs 2c85502) | **A FIFO in the built app no longer hangs the script.** `ditto` blocked on it while staging, before the check could run. A read-only `find` preflight (no symlink following, opens only folders) now stops the run if the built `Runner.app` holds a FIFO, socket or device, or cannot be fully traversed, before anything copies or reads it. Names and paths are not printed. Bundle symlinks are kept, and the staged scan (IP1) is unchanged. | `scripts/build_ios_unsigned_ipa.sh` (step 2b), `scripts/tests/test_ios_unsigned_ipa_privacy.py` | iOS (release tooling) | this row is the iOS change |
| IP4 (docs only, after 2c85502) | Docs: the neutral recipe now sets up Rust as the verified build did (rustup proxies in the sandbox `HOME/.cargo/bin` on `PATH`, `RUSTUP_HOME`/`CARGO_HOME` in the sandbox, `RUSTUP_TOOLCHAIN=1.100.1`, a one-time `rustup toolchain install` with the three iOS targets and `--no-self-update`, cloned crate and NuGet caches, `CARGO_NET_OFFLINE`); the copied recipe had no `cargo` on `PATH`. Step 5 says the `.ipa` and `.sha256` are replaced one after the other. Evidence below separated by who checked it. No script or app change. | `docs/IOS_SIDELOADING.md`, `docs/LOG_5.3_FIXES.md`, `CHANGELOG.md` | — | — |

Checked (2026-12-22, synthetic only): `scripts/tests/run_ios_unsigned_ipa_privacy_tests.sh`,
27 tests pass in a throwaway sandbox (HOME, `CFFIXED_USER_HOME` and TMPDIR
checked inside the test), with stub `flutter`/`pod` and small arm64 iOS
Mach-O fixtures. A clean app packages, with `Runner` and `App.framework`
byte-identical, their exports present and a bundle-relative symlink kept as
a link. Contaminated apps all stop with
earlier outputs unchanged and no planted text echoed: a home-SDK path in a
nested framework's debug stabs, the `App.framework` `file://` URL, a
`%2F` URL, UTF-16 and `NOTICES.Z`. So do inspection errors: an unreadable
file or folder, a corrupt `.Z`, a FIFO, a missing or empty app, and a
missing checker. For IP3, a FIFO and an unlistable folder planted in the
built app the script stages, after a successful build: each run exits
nonzero within the 60 s bound (in practice about a second), prints no
planted name, leaves no staging folder or partial file, and the earlier
`.ipa` and `.sha256` stay byte-identical. Seen by the author only,
not independently re-run: the IP1 tests fail against the script before IP1
(9 of 10 end to end), and the FIFO test hangs the script before IP3 until
its 60 s bound kills it. **Scope:** the check looks only
for the path forms listed in IP1 (home paths as text, `%2F`/`\/`, UTF-16,
gzip/zlib, first gzip member only; `/Users/` is matched case-sensitively);
it does not decode other encodings or unpack other compressed data or
archives inside the app, so the neutral build layout stays the main
safeguard.

Independently verified (2026-12-22, a separate reviewer, candidate
`2c85502`, which holds IP1–IP3; the IP4 commit after it changes docs
only): the 27 focused tests pass from a `git archive` of that SHA. The
unmodified script built a local unsigned arm64 `.ipa`, 5.3.0 (60), from
the neutral layout, with the Rust setup IP4 documents. It built MaianP2P
and MaianDirect fresh, and its privacy check said clean. The reviewer's own
scans of the unzipped app found no personal paths, credentials or private
settings, and all 30 required P2P/Direct exports. The only build paths left
point at the deleted `/private/tmp` sandbox. No `_CodeSignature`,
provisioning profile or entitlements, though Flutter's own `App`, `Flutter`,
`objective_c` and `sqlite3` keep their embedded ad-hoc signatures
(sideloaders re-sign). That `.ipa` is local evidence, not a release: it was
not run, installed or signed anywhere, and a rebuild in another sandbox will
not match its hash byte for byte. **Not done:** any device, simulator,
signing or distribution; every app row keeps **UNTESTED on devices**.

## iPhone converts for the Mac too (Q2.7 on iOS, 2026-12-22, local)

**UNTESTED on devices.** Local commits on `ios/5.3` at `85956ba`, not pushed.
Q2.7's iOS note said iOS had no `toAac` bridge. It has one:
`TranscodeBridge.swift` (AudioToolbox, 5.2 `b0dd8c5`) is installed in
`AppDelegate` and answers the same `mai_an/transcode` maps as
`TranscodeBridge.kt`. Only the Dart gate kept the iPhone on `file.range`
v1. Q2.7's row and status above are unchanged; read its iOS column with
this section.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| cc38958 (from e67b533) | The iPhone builds the same `StreamConverter` as Android and offers `file.range` v2, so the Mac asks it for `aac_320k`/`aac_256k`/`aac_192k` on a metered or relayed path, as it asks a Pixel. Android's construction is unchanged; macOS and other targets stay on v1. No protocol change. | `lib/main.dart` (`convert:` seam), `test/stream_converter_ios_test.dart` | iOS | Mac plays an iPhone FLAC while the iPhone is on mobile data or relay-only: should come as AAC (the player names the tier). Low battery or Low Power Mode off the charger: the file as it is. |
| 0e56ef0 (from 2d2cac8) | Tests for the Swift bridge on the converter's own path (`<hash>-<kbps>.m4a.part`, then renamed): RunnerTests `testStreamConverterPartPathAcrossSourceRatesAndTiers`, and a host harness that builds the shipping `TranscodeBridge.swift` for the Mac against small Flutter/UIKit stand-ins. | `ios/RunnerTests/RunnerTests.swift`, `packages/maian_native/ios/host_harness/` | iOS | none (tests) |

**Evidence levels.** Each kind of check is listed separately; none counts
as acceptance on a phone.
- *Before integration, host* (`e67b533`/`2d2cac8` on the AAC branch,
  logged in `b44855d`): the paragraph below. The host harness ran on the
  Mac's own AudioToolbox, not on a simulator or a phone.
- *Before integration, iOS Simulator* (`b44855d`, iPhone 17 simulator on
  iOS 27.2, a task-owned device that was deleted afterwards; P2P and Direct
  were off):
  - The full Runner built. CocoaPods worked once the shell's chruby Ruby
    variables were cleared for that process; nothing on the Mac changed.
  - RunnerTests `TranscodeBridgeTests` ran. The first run, in a fresh
    parallel clone under build load, passed 4: five older 5.2 bridge tests
    timed out at their 30 s waits, while the new part-path test passed.
    Three later runs passed 9/9, one of them on a freshly erased device.
- *Integrated, host* (`cc38958`/`0e56ef0`, the same patches, in the local
  candidate): the focused sandboxed Flutter tests in the reconciliation
  note under the integration section below.
- *Integrated, iOS Simulator* (candidate `7160c08d`, iPhone 17 simulator
  on iOS 27.2, a task-owned device that was deleted afterwards; P2P and
  Direct were off):
  - The full Runner built. RunnerTests `TranscodeBridgeTests` passed 9/9,
    including the converter's part path.
  - An ephemeral integration test ran inside the app. It built
    `StreamConverter` as `main.dart` does and exercised `file.range` v2
    through the real channel and `TranscodeBridge.swift`. It passed 9/9
    cases: each AAC tier, the output decoding, sequential and offset
    ranges, concurrent asks deduplicated, refusals before conversion, a
    real cancellation, and no original bytes on the conversion path.
  - Not real in that test: the receiver was an in-process stand-in for
    the Mac's upload over the link, the song lookup and the metered
    refusal were stubs, and the handler was called directly.
  - The host harness (298/298) passed again.
- *Still pending:* a device build (the simulator builds had P2P off and
  no signing; D1 needs a rebuilt `MaianP2P`), the live Mac and its
  fallback, a real link or relay,
  the production metered check, low battery or Low Power Mode on a phone,
  background suspension, and every device check at the end of this
  section. Q2.7's status above is unchanged.

Checked before integration (2026-12-22, synthetic only, isolated HOME and TMPDIR):
`stream_converter_ios_test` (4) with `file_range_test`, `streaming_test`,
`settings_rpc_test`: 32 passed. `flutter analyze lib test`: the two known
`onReorder` infos. Host harness (`run.sh`, macOS AudioToolbox, not a phone):
298/298 checks. FLAC 16/44.1, 16/48, 24/88.2, 24/96, 24/176.4, 24/192 and
mono; WAV 16/48; AIFF 24/44.1; ALAC; and AAC 320 down to 256/192, each at
every tier. All decode as AAC-LC at 44.1 or 48 kHz with the input's
duration (within 500 ms). Audio bitrate is within 75–110% of the tier,
moov comes before mdat, and AVAudioPlayer opens the file. Three jobs at
once finish in order. Cancelling mid-flight or before the start leaves no
output and no staging file, and the original is unchanged. Missing
input, the same path, 128 kbps, junk and Ogg each answer their code. A low
battery hits the pause timeout; on the charger it converts. The main
thread's longest gap was 14 ms. 60 s of 24/96 converted in about 1.7 s
on the Mac.
RunnerTests: the new test and the bridge tests typecheck against the iOS
Simulator SDK with Flutter's `Flutter.xcframework` (a negative control
fails as it should). They later ran on an iOS Simulator; see the evidence
levels above. (An earlier note here said they couldn't run because
CocoaPods was broken. That is superseded: clearing chruby's variables for
the command was enough.)
The full `flutter test` run had 25 failures, the same 25 with upstream
`main.dart` (`companion_transport` 6, the live and interop suites, and the
look goldens). `file_range_test` *keeps the newest few* is flaky: Dart
reads mtimes to the second here, so its 20 ms gaps tie.

Device checks (physical only, not done): conversion time for a long
hi-res song on an iPhone, against the Mac's 120 s wait for the first part;
conversion with the screen locked or the app in the background; Low Power
Mode refusal; the Mac's player starting and seeking in the converted AAC;
the metered/relay matrix in section 3 of the handoff with an iPhone.

## iPhone: connection and streaming quality wording (IQ1–IQ3, 2026-12-22)

iOS line (Raul), on top of `85956ba`. Wording only, behind the existing
`Platform.isIOS` seam in `sync_hub.dart`: Android's and the Companion's
texts and behaviour are unchanged. The rows above it (D1.1–D1.4,
Q2.1–Q2.9) keep their status: **UNTESTED on devices**.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| IQ1 | **Connection ⓘ on iPhone says what is there.** It named a row that no longer exists ("Manual IP Connection"; since S5 it is More › Manual IP connection) and said nothing of the link away from home. Now: the computer is found on the same Wi-Fi, and from anywhere once paired by QR code, directly when the two networks allow it, else through the relay; over the cable, Personal Hotspot and More › Manual IP connection; in the background the link stays while music plays. | `mai_an_flutter/lib/settings/sync_hub.dart` (`iosConnectionInfo`) | iOS | this row is the iOS change |
| IQ2 | **"Metered" in iOS's words.** The Streaming ⓘ on iPhone says a metered network is mobile data, a Personal Hotspot, or a Wi-Fi in Low Data Mode: what `NWPath` reports as expensive or constrained (`activeNetworkMetered` in `MaianPcmPlugin.swift`). Android keeps "a Wi-Fi the phone marks as metered (a hotspot, a capped plan)". | `sync_hub.dart` (`iosMeteredWords`, `_meteredWords`) | iOS | this row is the iOS change |
| IQ3 | Test: `ios_sync_words_test` (the iPhone texts name the More › Manual IP connection row, which the menu still has; Android's Connection and Streaming ⓘ unchanged on a non-iOS host). | `mai_an_flutter/test/ios_sync_words_test.dart` | — | — |

Checked (2026-12-22, synthetic only: temp prefs folders, a fake computer,
no network, account or device): `flutter analyze` (the two known
`onReorder` infos); `sync_hub_test`, `streaming_test`,
`now_playing_controls_test`, `now_playing_layout_test`,
`p2p_why_relayed_test`, `settings_test`, `ios_sync_words_test` pass (91);
full `flutter test` result in the review report. Rendered the iPhone ⓘ
sheets before/after, light and dark, 1× and 2× text (Roboto stands in for
SF). **Not checked on an iPhone:** the sheets on a device, and whether iOS
reports Personal Hotspot and Low Data Mode as metered on real networks.

Found, not changed (shared with Android, for Chris to decide): see the
review report on the `rdurandealba/ios53-quality-ux-review` branch
(`docs/REVIEW_5.3_IOS_QUALITY_UX.md`).

## iPhone on top of Direct first and stream quality (2026-12-22, local candidate)

**Local only, not on devices.** Base: `ios/5.3` at `85956ba`. This compares
the local iPhone build 56 (`104173f`, on `e401fc7`) with that base. Only
changes that stay on iOS go in. Changes to shared Dart that Android or the
Mac would run wait on a separate local branch,
`rdurandealba/ios53-direct-integration-held`, for Chris to review. Rows
above this section keep their IDs and statuses.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| X2, 2d5e549 | Stop offering retries for retired catalogue jobs at startup and resume. Old receipts and local download history stay on disk. Android has no catalogue journal, so its restore did nothing before and does nothing now. | `lib/main.dart` | iOS | In. Check an in-place upgrade on a phone. |
| 51d212b, I-handoff | Paired queue handoff (`queue.take_over`, `queue.hand_over`), playback copies over the LAN, iOS audio activation, background-upload journal. The Send batching is dropped: H5.1 removed Send. Now playing keeps H1's *Playing on* line. | `lib/sync/queue_share.dart`, `lib/player/*`, `sync_manager.dart`, `file_range_rpc.dart`, `mac_copy_hold.dart`, `maian_native/ios` | shared, iOS | Held: Android gets new RPCs and player paths. |
| 3a2e73f, I7, I12, I13, d319dda | Direct search, album recovery, iPhone sharing with consent, transport close reasons, Friends invites only, Updates page, wired LAN look. The build 54 version bump is left out. | core `lib/soulseek/*`, `lib/search/*`, `lib/soulseek/*`, `lib/settings/*`, `household_graph.dart`, `soulseek_ios` | shared, iOS | Held: shared core session and search change. It fixes the 6 known `companion_transport_test` failures. |
| a2540a0, 0df60c2, fa9786d | Picker requests that went stale, guards against overlapping handoffs, undoing a load that failed, seeks before the queue loads. | `lib/player/computer_remote.dart`, `player_controller.dart`, `queue_share.dart` | shared | Held: shared player. |
| 6bf62f3 | One Settings search anchor for both sharing layouts. | `lib/settings/auth_settings.dart` | shared | Held: needs 3a2e73f. |
| L6, da786b3 | Send recovery with scoped retries. | `sync_manager.dart`, `background_uploads.dart`, `BackgroundUploads.swift` | shared, iOS | Dropped: H5.1 removed Send, and Keep replaces it. |
| e1c79b6, 6c5408f | Build 55 and 56 version bumps. | `app_version.dart`, `pubspec.yaml` | all | Dropped: no version bumps. |

Checked (2026-12-22, synthetic, separate HOME): `flutter analyze` (the two
known `onReorder` infos). Full `flutter test`: base 1663 passed and 24
failed. The candidate failed the same 24 tests. In one full run it also
failed two flaky tests that pass when run alone. One of them, `file_range_test`
*keeps the newest few*, also fails 3 times in 5 on the base by itself. The
24 failures beyond the 6 known `companion_transport` ones come from the test
setup. Golden tests are off by 0.01%. Tests that use the real Mac program
fail on a `play_counts` migration and a keychain the separate HOME doesn't
have. The held branch passed 1847 and failed 18: the base's failures without
the 6 transport ones. Core: analysis clean, 614 passed (base and held). Mac:
analysis clean. 416 passed and 6 failed, all on Keychain `-25307` from the
separate HOME. The Mac code is the same as the base. Rust is unchanged; we
didn't run `cargo` here. These checks used no simulator, iOS build, phone
or Mac; the later simulator runs are in the Q2.7-on-iOS section above.

**Reconciled (2026-12-22, later):** the candidate now holds X2, IQ1–IQ3
(`c3bafb2`, `8188a6c`) and Q2.7 on iOS (`cc38958`, `0e56ef0`, `4e33735`), in
that order, all behind the existing `Platform.isIOS` seams. Android's
strings and its `StreamConverter` construction are unchanged, and nothing
under `mai_an_mac` changed. Left out: the held shared commits, the
review-only `9e1b724` and the shared trim draft `d7adb20`. No row ID or
status above changed. Checked in a fail-closed sandbox, where an
in-process probe confirmed HOME and TMPDIR were empty temp folders before
any test ran. `flutter analyze` showed the two known infos. Focused tests
(`ios_sync_words`, `stream_converter_ios`, `file_range`, `streaming`,
`settings_rpc`, `sync_hub`, `p2p_why_relayed`, `app_version`,
`download_queue`, `settings`, `now_playing_layout`) passed 138. The same
shared files on `85956ba` passed 131 and failed 1: the flaky *keeps the
newest few*. Device checks for X2, IQ and Q2.7 on iOS are still open.

## Direct first, and stream quality you choose (2026-12-22)

**UNTESTED on devices.** Committed for review. Unit tests pass, but no row
here has been checked on a phone or a Mac across real networks yet. Treat
each row as unverified until the user's device test says otherwise.

Plan: `docs/HANDOFF_5.3_DIRECT_AND_QUALITY.md`. Phone parts are shared Dart;
the Rust parts need `maian_p2p/build.sh` before an app build; the Mac parts
need the Companion. Nothing here publishes an address: addresses travel only
between a household's own devices, inside the encrypted link, and the
journal never holds the router's public address.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| D1.1 | The phone remembers the computer's direct addresses (from its ping and the live `p2p.addrs` frame), keeps the fresh ones, and gives them to iroh before it dials, so a connection can go direct without waiting for discovery. It dials again with them when the path stays relayed. | `maian_p2p/src/tunnel.rs` (`set_known`, redial), `src/lib.rs` (`maian_p2p_set_known`), `lib/sync/p2p_link.dart` (`setKnown`), `lib/sync/remote_link.dart` (`p2p_addrs`, `addrsFromPing`, `knownAddrs`), `lib/sync/sync_manager.dart` | all | shared Dart; iOS needs the rebuilt `maian_p2p` |
| D1.2 | The Mac (and Linux server) asks the router to open its port (UPnP, PCP or NAT-PMP) and adds the mapped address to what it shares with its own devices. It is never published. Settings shows a *Router* row; the forward-a-port hint hides when the router opened it. | `maian_p2p/src/portmap.rs` (new), `Cargo.toml` (portmapper, desktop only), `tunnel.rs`; Mac `src/p2p_host.dart` (`shareAddrs`), `src/server.dart` (ping `addrs`), `src/ui/page_settings.dart` | Mac, Linux | none (desktop only) |
| D1.3 | A direct path found after the first wait still counts: the link keeps watching and logs it as late. The journal notes the router's answer (mapped, protocol, UPnP/PCP/NAT-PMP seen), not the address. | `tunnel.rs` (`measure_direct`), Mac `src/link_watch.dart` | all | needs the rebuilt `maian_p2p` |
| Q2.1 | **Stream quality.** *On slow connections* is replaced by a switch, **Stream originals on metered networks** (off), and **Quality on metered networks**: CD (FLAC 16/44.1), AAC 320 (default), AAC 256 or AAC 192. On an unmetered network songs stream as originals; when only the relay connects they stream at *Optimised* (AAC 256), or lower if that's what you chose. A copy at or below the quality plays as it is; never converted up. Carried over: `stream_slow=original` turns the switch on, `small` leaves it off at AAC 320. | core `src/song_stream.dart` (`StreamQuality`, `StreamDevice.cap`, `planStream`); phone `lib/stream/streamer.dart`, `lib/sync/sync_manager.dart` (`streamDevices`), `lib/settings/sync_hub.dart`, `lib/sync/settings_rpc.dart`, `settings_meta.dart`; Mac `src/server.dart`, `src/playback.dart` (`phoneCap`), `src/ui_server.dart` (`/api/stream-prefs`), `src/ui/page_household.dart` | all | shared Dart |
| Q2.2 | The Mac converts to every tier on request (`as=flac_16`, `aac_320k`, `aac_256k`, `aac_192k`) and refuses any other with 400. | Mac `src/server.dart` (`_fileRange`) | Mac | needs the Companion |
| Q2.3 | **The player's pick sticks.** Now playing's quality button lists *Stream at* (Original and each tier) above the copies when the song streams. A pick plays the song again at it from the same second and holds for the songs after (*AAC 320 · YOUR CHOICE* over the button), until you pick again, change the setting, or move between Wi-Fi and mobile data: then an OS notification says it's back to your setting. *Back to the setting* ends it too. The Companion's page offers the same for the phone's player (`player.copies` now carries `quality`; new RPC `player.quality`) and for its own (`/api/play/copies?from=phone`, `POST /api/play/quality`). | core `StreamQuality.menu`, `QualityMenu`; phone `streamer.dart` (`qualityMenu`, `pickQuality`, `networkIs`), `lib/player/player_controller.dart`, `lib/player/ui/now_playing.dart`, `lib/ui/choice_menu.dart` (`lead` rows), `lib/sync/now_share.dart`, `lib/main.dart`; Mac `src/server.dart` (`streamQualityMenu`, `setStreamPick`), `src/ui_server.dart`, `src/ui/player.dart`, `src/ui/mac_player.dart` (`macReplan`) | all | shared Dart; the Mac page needs the Companion |
| Q2.4 | Tests: core `stream_quality_test` (14: every tier, never up, cap rules, relay, pick, migration, menu); phone `streaming_test` (the pick holds and ends with a notice), `sync_manager_test` (the quality reaches the computer as `as`), `now_share_test` (`player.quality`), `settings_rpc_test`; Mac `server_test` (converted copies per tier, 400), `device_format_sync_test` (prefs, pick). | tests | all | none |
| Q2.5 | **Metered, from both ends.** The Mac learns its own network is metered (Personal Hotspot or Low Data Mode) from a new helper, MaiAnNet (NWPathMonitor; built into the bundle by `make_app.sh`). The phone says whether its network is metered in its live `hello` and in a new `net` frame when it changes. A stream counts as metered when either end is. The pick on the Companion's own player ends on a metered↔unmetered change too, with a notification, as on the phone. | Mac `tool/net/MaiAnNet.m` (new), `tool/make_app.sh`, `src/os/net_watch.dart` (new), `src/live_link.dart` (`LivePeer.metered`, `onNet`), `src/server.dart` (`phoneNet`, `meteredChanged`); phone `lib/sync/live_link.dart` (`metered`, `sendNet`), `lib/sync/sync_manager.dart` (`meteredNow`; the metered probe runs on every path, not only remote), `lib/sync/sync_paths.dart` | all | shared Dart; the Mac part needs the Companion |
| Q2.6 | **Only the relay: said once.** When a song streams at Optimised because only the relay connects, an OS notification says so, once per relayed stretch (none when the setting or a pick is already at or below AAC 256). Both apps. | phone `lib/stream/streamer.dart` (`relayIs`, `onRelayOnly`), `lib/main.dart`, `sync_manager.dart` (`refreshLinkCost`); Mac `src/server.dart` (`sayRelayOnly`, `phoneCap`) | all | shared Dart |
| Q2.7 | **The phone converts for the Mac.** `file.range` v2 takes `as` (`aac_320k`, `aac_256k`, `aac_192k`): the phone converts the song once with its own encoder (a small cache of the last 4 in temp), refuses on a low battery off the charger, and journals it as the converted quality. The Mac asks for it only on a metered or relayed path, only from a v2 phone, never for background fills; if the phone says no, it plays the original. The Mac's player names the converted copy (*AAC 192*, not the file's *FLAC*). The phone's transcoder is now one shared instance (separate ones fought over the platform channel). | phone `lib/stream/stream_converter.dart` (new), `lib/sync/file_range_rpc.dart`, `lib/convert/transcoder.dart` (`Transcoder.shared`), `lib/downloads/format_completion_adapter.dart`, `completion_pipeline.dart`, `lib/main.dart`; Mac `src/playback.dart` (`phoneConverts`, `phoneRange as`, fallback to the original, converted label), `src/server.dart` | Android, Mac | Android only: iOS has no `toAac` bridge, so it offers `file.range` v1 and the Mac streams the file as it is. Adding the bridge (Swift, AVAssetExportSession) turns it on |
| Q2.8 | **No second way to the original.** A converted copy in *Play from* is ticked and says *Playing as AAC 256*; *Stream at → Original* is the one way to the original (the old "tap for the original" row is gone). The Companion's player says *AAC 320 · YOUR CHOICE* while its pick holds, as the phone's does. | phone `streamer.dart` (`choices`); Mac `src/server.dart` (`pick_label`), `src/ui/player.dart` | all | shared Dart |
| D1.4 | **Said plainly.** One line on how the link got there replaces "remote, relayed · 80 ms: …": *Reached Studio Mac directly at its home address* (or *on the same network*, *over IPv6*), or *Through the relay:* why (this end's network, the other's router, both behind strict NAT) with each end's NAT and IPv4/IPv6. Each end tells the other its network facts (`reach`: UDP v4/v6, strict NAT, router opened the port), never an address: the Mac in its ping and `p2p.addrs` frames, the phone in `hello`/`net`. Shown in the phone's Sync status, the Companion's Settings (*Phone* row; *This network* no longer repeats the reason) and both Network pages' link details (`how` on the edge). | phone `lib/sync/p2p_link.dart` (`p2pReach`, `p2pReachWords`, `p2pDialLine`), `lib/sync/remote_link.dart` (`macReach`; `whyRelayed` gone), `lib/sync/sync_manager.dart` (`dialLine`), `lib/settings/sync_hub.dart`, `lib/network/household_graph.dart`; core `src/network_graph.dart` (`how`); Mac `src/server.dart` (`remoteDialLine`, `_sayReach`), `src/live_link.dart` (`LivePeer.reach`), `src/shared.dart`, `src/ui/page_settings.dart`, `src/ui/page_devices.dart` | all | shared Dart |
| Q2.9 | Tests: Mac `notices_test` (the pick ends between metered and unmetered; MaiAnNet's lines; the relay notice once per stretch), `live_test` (`metered` and `reach` in hello/net, carried to a new socket), `playback_test` (the phone converts on a metered path; a refusal plays the original; the converted label); phone `companion_v3_live_test` (hello/net carry metered and reach), `streaming_test` (relay notice; converted copy ticked), `file_range_test` (converted once, refusals, cache trim), `p2p_why_relayed_test` (facts without addresses; the dial line, direct and relayed), `remote_link_key_test` (the computer's reach from its ping). | tests | all | none |

Checked (2026-12-22, after Q2.9): core `dart test` (614) and analyze
clean; `flutter analyze` (two known `onReorder` infos); full `flutter test`
(1771, 6 known failures in `companion_transport_test`); Mac analyze clean,
full `dart test` (422, one known failure, `background_upload_interop_test`);
`cargo test` (21, 1 ignored) and `cargo ndk check` for Android arm64 (Rust
unchanged since). MaiAnNet built with clang and run once. Not checked on
devices yet: needs an APK and a Companion build with the user.

## Clean up after Keep (H5, 2026-12-22)

Plan: `docs/archive/PLAN_5.3_HYBRID.md` H5. Removals only, nothing new to see.
Phone parts are shared Dart; the Mac parts need the Companion.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| H5.1 | The phone's upload of songs to the computer is gone: the `sendTracks` worker (its *Sending to …* card and Retry), RPC `library.send_to_mac`, and `SyncHost.storedFeatures`, which only it used. Keep on (computer) replaced it in H4. The `'send'` job id leaves the wake card, Disconnect and activity pill lists. `CompanionClient.pushTrack` stays for the tests. | `lib/sync/sync_manager.dart`, `upkeep_rpc.dart`, `sync_paths.dart`, `app_sync_host.dart`, `lib/main.dart`, `lib/core/progress_notify.dart`, `lib/network/wake_session.dart`, `lib/ui/activity_pill.dart` | all | shared Dart; iOS loses the same RPC |
| H5.2 | Mac: `POST /api/v1/songs/request` is gone (`_songsRequest`, `sendSongs`): the phone keeps songs through its own fill since H4. A phone older than H4 that asks gets 404. The Library page's `/api/library/get_here` is gone; its Stop button now posts `/api/library/fetch/cancel` (stops the fill's fetches, as before). | Mac `src/server.dart`, `src/ui_server.dart`, `src/ui/page_library.dart` | Mac | needs the Companion; the apps ship together |
| H5.3 | Mac: no more `needsConfirm` for `file.range`. Since H0 a phone answers a range or refuses it (`StreamRefused`), so the `confirmed` flag, `NeedsConfirm`, `asksFirst`, the *needs_confirm* keep status and the Mac player's confirm prompt went from `phoneRange`, `prepare` and `keepAhead`. Offload's cost question (`phone.offload_start`) is separate and stays. | Mac `src/playback.dart`, `src/ui_server.dart`, `src/ui/mac_player.dart` | Mac | none (the phone side went in H0) |
| H5.4 | Tests: removed the ones for the deleted paths (`sync_manager_test` *Send to computer*, `upkeep_rpc_test` `library.send_to_mac`, Mac `server_test` songs-request, `playback_test` question test); the wake-card fold test uses an offload job; Mac `wake_test` names `library.rescan`. | `mai_an_flutter/test/…`, `mai_an_mac/test/…` | all | none |

No settings keys were left over (C1–C6 removed theirs). iOS code is
left in place.

Checked: `flutter analyze` (two known `onReorder` infos), `dart analyze`
on the Mac clean, full Mac `dart test` (one known failure,
`background_upload_interop_test`). Not checked on devices yet.

## One way in: Keep (H4, 2026-12-22)

Plan: `docs/archive/PLAN_5.3_HYBRID.md` H4. Phone parts are shared Dart, so iOS
gets them on merge; the Mac parts need the Companion (`mai_an_mac`).

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| H4.1 | **Download** on a grey song is now **Keep on this phone**: it marks the song (`keepHere.mark`) and the fill brings it on the stream path, now on Wi-Fi or the cable (or when Stream songs says always), else when a free path comes; it streams meanwhile. The sheet says when it comes (`keepWhenLabel`). Kept but not here yet: *Stop keeping on this phone*. Albums, artists, playlists and the selection bar say *Keep N songs on this phone*. `requestSongs` and `SongRequestResult` are gone. | `lib/sync/sync_manager.dart` (`keepSongs`, `keepWhen`, `KeepWhen`), `lib/library/grey_actions.dart` (`keepGrey`, `showGreySheet`), `library_screen.dart`, `playlist_page.dart`, `companion_client.dart` | all | shared Dart |
| H4.2 | **Send to (computer)** is now **Keep on (computer)**: it marks the songs on the computer (`POST /api/v1/library/keep`, by uid), and that computer gets them itself from whichever device has them. A computer set to Mirror or Mirror at lower res (its ping's new `keeps`) shows no button. The phone's upload of the files is no longer used from the menus. | `lib/sync/send.dart` (`keepOnComputer`), `sync_manager.dart` (`keepOnComputer`, `computerKeepsAll`), `library_screen.dart`; Mac `src/server.dart` (`_keepRequest`, ping `keeps`) | all | shared Dart; needs a Companion with H4 (an older one answers 404: "Update Mai An Companion first") |
| H4.3 | The phone's fill shows a progress card (*Keeping songs on this phone*, `n of N`, Cancel) while it streams songs in; it goes away when nothing came. | `sync_manager.dart` (`_fillRound`) | all | shared Dart |
| H4.4 | `play.send` is gone: the Mac streams a phone song by ranges, as it already could. | `lib/sync/play_rpc.dart` and `test/play_rpc_test.dart` deleted, `lib/main.dart`, `companion_client.dart` (`uploadForPlay`) | all | shared Dart; iOS loses the same RPC |
| H4.5 | Mac Library: *Download to this computer*, *Download album here* and *Get it here* fold into **Keep on this computer** (and *Keep album “…” on this computer*); the selection bar's button is *Keep on this computer*. Marked songs come from the phone or another computer on the fill. The progress line reads *Getting N here*. | Mac `src/ui/page_library.dart`, `src/ui_page.dart` | Mac | none |

Still on the transfer queue, on purpose: the Mac's *Send to phone* and
*Choose files to send* (any file, not only catalogue songs) and Soulseek
deliveries from the host. The phone's upload worker (`sendTracks`, RPC
`library.send_to_mac`) and the Mac's `/api/v1/songs/request` went in H5.

Checked: `flutter analyze` (two known `onReorder` infos), `dart analyze`
on the Mac clean; tests updated (`grey_library_test`, `sync_hub_test`,
`song_request_live_test` now keeps through the real Mac program); new
Mac test for `/api/v1/library/keep`. Not checked on devices yet.

## Connection settings and fluidity (C1–C6, 2026-12-22)

Plan and audit: `docs/archive/PLAN_5.3_CONNECT.md`. All shared Dart (phone UI and
sync manager), so iOS gets it on merge; nothing native. The Companion
draws these settings from the phone's manifest, so removed rows vanish
there too with no Mac change.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| C1 | Opening the app always brings a paused link back (`handleAppResume` → `start()` when asleep; it used to wait for the next probe and could stay off). The idle pause applies only in the background, and its 15 minutes count from leaving the app (`handleAppBackground` → `touch()`). The cable plugged in connects even in the background when nothing is connected (a working link stays; the cable takes over on return, as before). | `lib/sync/sync_manager.dart` (`_idleExpired`, `handleAppResume`, `handleAppBackground`, `_cableChanged`), `sync_hub.dart` (status + ⓘ text) | all | shared Dart. iOS suspends the app in the background anyway, so the idle pause rarely matters there; resume behaves the same |
| C2 | A streamed song rides a change of path: each part asks the client in use *now* instead of the one the stream began on. A part lost on the link pings at once (`linkBackAfterLoss`) and waits up to 20 s (`streamLinkWait`) for the link on any path; moving to another computer leaves that source (`StreamNotNow`). Away holder sources (R6) ride it too. | `lib/sync/sync_manager.dart` (`streamDevices`, `_computerUidNow`) | all | shared Dart |
| C3 | A song asked for while the link is coming back waits up to 8 s (`SongStreamer.waitLink`, `linkWait`) and says "Waiting for the computer…" (`onLinkWait`), instead of failing at once. Not when streaming is off or Wi-Fi only on mobile data. `whenConnected` wakes a paused link and counts as attending, so it also looks in the background (headset button, notification) until its wait ends. | `lib/stream/streamer.dart` (`_prepare`), `lib/sync/sync_paths.dart` (`whenConnected`), `sync_manager.dart` (`_waiting`), `lib/main.dart` | all | shared Dart; iOS: the background part only while iOS keeps the app running (playing) |
| C4 | **Ask before receiving** removed: tracks the computer sends download on their own on a free path; on a costly one they're held and the Sync screen's Download offers them with the cost (`promptTransfers`). The background card for new transfers is gone (they queue). | `sync_manager.dart` (`_autoAccept`), `sync_hub.dart`, `settings_rpc.dart`, `settings_meta.dart`, `settings_search.dart` | all | shared Dart; the toggle disappears on iOS too |
| C5 | **Heavy jobs away from home** removed; one rule (`heavyVerdict(cost, automatic:)`): a free path goes; on a relay or mobile data an automatic job waits, one the user started asks. `HeavyAway` enum gone. | `lib/sync/link_cost.dart`, `sync_manager.dart`, `sync_paths.dart` (`pathGuard`), `sync_dialogs.dart`, `play_rpc.dart`, `network/ride_through.dart` (comments) | all | shared Dart |
| C6 | **Stream from first** removed: the server first (`SongStreamer.preferred` = the server's uid), else the best copy; the remote link tries the pinned computer first (`_pickRemote`). | `lib/stream/streamer.dart`, `sync_manager.dart`, `sync_hub.dart` | all | shared Dart; the picker disappears on iOS too |

Checked: `flutter analyze` (only the two known `onReorder` infos); full
`flutter test` 1647 pass, only the 6 known `companion_transport_test`
failures; new tests: idle/resume, a waiter in the background, the cable
pulled mid-song, the link not back in time, the streamer's wait, one
rule. Not checked on devices (no APK built tonight).

## Away from home + sync modes (R1–R10, H0–H3, 2026-12-21/22)

Plans: `docs/archive/PLAN_5.3_REMOTE.md` (R), `docs/archive/PLAN_5.3_HYBRID.md` (H). The
Dart reaches iOS on merge; the Rust (`maian_p2p`) needs a rebuild of the
iOS framework too.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| R1–R4 | Relay chosen again after wake and network change; path and why in words (iroh network report, `unstable-net-report`), per-network history; fixed UDP port 48945 + port-forward hint on the Mac; fetch-ahead waits for the song playing over a slow link. | `maian_p2p/src/tunnel.rs`, `lib/sync/p2p_link.dart`, `remote_link.dart`, `lib/stream/streamer.dart`; Mac `src/p2p_host.dart` | all | rebuild `maian_p2p` for iOS |
| R6–R8 | Away, the phone links to the server first; the linked computer fetches other computers' songs for it; smaller (converted) copies on slow paths (`as=`); source chosen by path as well as file. | `lib/sync/sync_manager.dart` (`streamDevices`), core `copies.dart`, Mac `server.dart` | all | shared Dart |
| R9–R10 | Mac player says why it gave up (`companion.log`); stream logging (`StreamWatch`, core `stream_watch.dart`). R10's Local/Hybrid/Streamed presets were replaced by H2. | core `stream_watch.dart`, Mac `src/playback.dart`, `src/ui/mac_player.dart` | Mac, all | shared Dart |
| H0 | Stream songs no longer resets itself (one `Prefs` per file; presets only set what is kept). The phone serving the Mac follows Stream songs alone; a relay alone never asks. | `lib/sync/settings_meta.dart`, `queue_store.dart`, `file_range_rpc.dart` | all | shared Dart |
| H1 | Now playing: the duplicate computer controls (`ComputerCard`) are gone; one "Playing on Studio Mac" line opens Plays on. | `lib/player/ui/now_playing.dart` | all | shared Dart |
| H2 | **Sync this device**: Mirror / Mirror at lower res / Independent on phone, Companion and server (role switch asks; `maian serve --sync`). The Mac can set the phone's choice. | `lib/sync/keep_here.dart`, `lib/settings/sync_hub.dart`, `settings_rpc.dart`; Mac `src/layout_here.dart`, `page_settings.dart`, `page_welcome.dart`, `cli/maian.dart` | all | shared Dart; iOS shows the same section |
| H3 | One fill loop on the stream path, phone and Mac: missing songs, then quality upgrades of kept copies (never automatic downgrades); background pulls marked `bg`, refused by the phone on mobile data; converted on the holder when it can; replaced kept copies deleted under `mayDropReplaced`. Metadata is not embedded on transfer (originals stay byte-identical; the catalogue is the truth). | core `src/fill.dart` (new), `song_stream.dart`; `lib/stream/streamer.dart` (`fill`), `lib/sync/sync_manager.dart` (`fillKeep`), `lib/data/library_sync_jobs.dart`; Mac `playback.dart`, `peer_fetch.dart`, `layout_here.dart`, `locations.dart`, `server.dart` | all | iOS: no quality replacements (folder grants); its background copies from paired phones (PR #3) stay |

## Streaming phone songs on the Mac over the relay (2026-12-20)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| P1 | Playing a phone-only song on the Mac over a costly link: the phone's cost question was treated as a failed fetch and retried for ~4 s before the page saw it. It now comes back at once (asked once). | Mac `src/playback.dart` | Mac | none |
| P2 | After the cost answer, "keep ahead" copied the whole queue (up to 40 songs) through the relay at the same time as playback, starving the player at ~150 KB/s; WebKit gave up, the page said it couldn't play and skipped. Over the remote link (`phoneRemote`) keep ahead now takes only the song playing and the next, and its copying pauses while the player is waiting on a piece (`SongStream.demandAt`, gives way for 2 s after). | Mac `src/playback.dart`, `src/server.dart`; core `lib/src/song_stream.dart` | Mac | shared core change (`demandAt` field) only; nothing to do |
| P3 | The page retries a streamed song once, from where it was, after a stall error before calling it unplayable. | Mac `src/ui/mac_player.dart` | Mac | none |

## Update progress over the relay (2026-12-20)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| R1 | The Mac counted an update as sent when it left for the link; over the relay up to ~10 MB sits in the QUIC send window, so its bar ran ahead and showed done early. The phone now reports what has arrived (`POST /api/v1/app/status` with `state: downloading, got, total`, about once a second, last count always sent). The Mac shows `served.got` when present and marks the download done only on the phone's `downloaded` (older phones: when the last byte is sent). Progress reports never change the phone's state; a resumed request keeps the last count. | `lib/sync/app_update.dart`, `lib/sync/companion_client.dart`; Mac `src/server.dart`, `src/ui/page_updates.dart`, `src/ui/core.dart` | Android, Mac | iOS doesn't take app updates from the Mac; shared code, no change needed |
| R2 | Phone's time left after a resumed download counted the kept piece as just downloaded (too short); the rate now counts this run only. | `lib/sync/app_update.dart` | Android | none |

## Library scan: progress that moves (S1–S5, 2026-12-20)

Plan: `docs/archive/PLAN_SCAN_UI.md`. All shared Dart, so it reaches iOS on merge.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| S1 | Scan progress lives in `LibraryController.scanState` (a `ValueNotifier<ScanReport?>`); only the banner listens. The controller notifies at start and end, not per tick, so the song list and header no longer rebuild during a scan. `scanning`, `scanProgress`, `scanStatus` are now getters. | `lib/scan/scan_report.dart` (new), `lib/library/library_controller.dart`, `lib/library/library_screen.dart`, `lib/sync/upkeep_rpc.dart` | all | `FiniteJob.progress` gets the new one-line text |
| S2 | Stages in words with counts: "Looking through your music folder… · Found 800 files", "Comparing with your library… · 1,240 files · 36 new · 2 changed · 1 gone", "Reading tags · 12 of 36 · song.flac" with % and time left, "Saving to your library…", "Tidying up…", tag passes, then the done line "Added 36 songs · 1 removed" / "1,240 songs on this phone" for 3 s. The old "Scan complete. Indexed N items." snackbar is gone (N was files read this scan, not the library: the "365 songs" report). Errors and pauses still snack. `LibraryScanner.onProgress(percent, msg)` → `onReport(ScanReport)`; `outcome` (added/updated/removed/retagged) and `timings`. | `lib/scan/library_scanner.dart`, `library_controller.dart` | all | iOS scans through `IosFolders` report the same stages |
| S3 | `ScanBanner`: slides in and folds away, the bar glides, the stage line cross-fades, a slow shimmer for stages that can't count; Reduce Motion keeps the words only. | `lib/library/scan_banner.dart` (new) | all | none |
| S4 | Faster: one tag-reading isolate per scan (was one per 50 files), the next batch is read while the last is written, no full reload when nothing changed, time per stage in the debug log ("Library scan: walk … ms, read … ms"). | `library_scanner.dart`, `library_controller.dart` | all | iOS folder grants still read per chunk through `IosFolders.read` |
| S5 | Tests: stage order and counts, controller not notified per tick, done lines, banner (counts, shimmer vs Reduce Motion, fold), golden `library_scanning.png` regenerated. | `test/scan_controller_test.dart`, `test/scan_banner_test.dart` (new), `test/library_look_test.dart` | — | — |

## Live notifications (L0–L9, H1–H8, 2026-12-20)

Plan: `docs/archive/PLAN_LIVE_NOTIFICATIONS.md`. Android's status bar cards and the
connection card; iOS has no ongoing cards (Live Activities would be the
counterpart, Raul's call). The Dart changes reach iOS on merge; where a row
changes a signature an iOS implementation uses, it says so.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| L0 | One job model. `ProgressNotifier` takes a `ProgressLook` (kind, from/to `ProgressEnd`, peer, phases, live) and `update`/`stage` take `phase` and `eta`; `pause()` shows "Paused · …" and the next update "Resumed · …". Job keys split: `send`, `offload`, `backup` (all were `sync`), `household-<uid>` (was `downloads:<uid>`), `soulseek-filing`. `ProgressNotifier.running` lists every running job's newest state; `cancelJob(job)`. | `lib/core/progress_notify.dart`, `lib/sync/sync_manager.dart`, `dsp_offload.dart`, `backup_upload.dart`, `lib/downloads/*` | all | `NotificationBridge.showProgress` gained `look` (a map); an iOS bridge ignores it |
| L1 | Update downloads show a card and carry on with the app in the background: "Downloading Mai An 5.3.1", "12 of 48 MB · from GitHub", then "Checking the download…". Finished in the background: "Mai An 5.3.1 is ready" with **Install** (no install prompt behind your back); failed: **Try again**. Both open Settings → Updates (`update:install`). The Updates button says Install once the file is there. | `lib/sync/app_update.dart`, `app_update_view.dart`, `lib/app_shell.dart`, `lib/main.dart` | Android | iOS doesn't download APKs |
| L2 | Android 16 `ProgressStyle`: start and end icons (phone, computer, server, cloud, Soulseek), a tracker per kind (note, wave, package, shield), one segment per phase, "2 min left" as sub-text. Android 8–15: the kind's small icon and colour, a normal bar. New drawables `ic_end_*`, `ic_track_*`, `ic_stat_upload`, `ic_stat_update`, `ic_action_disconnect`. | `maian_native/android/.../ProgressNotifications.kt`, `LibraryTaskService.kt`, `FletAudioServicePlugin.kt`, `res/drawable` | Android | n/a |
| L3 | Live Update chip: long jobs (an update, 10+ songs or 30 s+, offload, a household batch) ask for promotion (`android.requestPromotedOngoing`, `POST_PROMOTED_NOTIFICATIONS`) with short text ("64%"). Settings → Permissions → Messages → "Show progress in the status bar" (Android only, on by default, pref `live_progress`). | `ProgressNotifications.kt`, manifest, `lib/core/notification_health.dart`, `lib/settings/groups.dart`, `settings_search.dart` | Android | n/a |
| L4 | The connection card (`Wake.kt`): Reaching → Connected (link facts as lines) → Busy (a send, offload, backup or download from that computer folds into it instead of its own card; `ProgressNotifier.fold`) → "Studio Mac was connected for 4 min" for 12 s. **Disconnect** on it stops what goes to the computer and sleeps the link until the app opens or the computer pings (`SyncWake.disconnectForNow`). The channel is now "Connection". | `android/app/.../Wake.kt`, `lib/network/wake_session.dart`, `wake_channel.dart`, `lib/sync/sync_paths.dart`, `sync_manager.dart` | Android | `WakePlatform.status` takes a map, `done({summary})`, new `onDisconnect`: an iOS `WakePlatform` must follow the new signatures (it can ignore the map's extra keys) |
| L5 | Finished cards: downloads say how long a long batch took and get **Open** (Downloads), filed Soulseek songs **Open** (Library). Channel names and descriptions in plain words; a new Updates channel. Old texts gone ("Initiating offload…", "DSP Offload to computer", "State Backup Upload"); offload and backup now say "3 songs analysed on Studio Mac.", "Backup saved on Studio Mac: …". | `download_queue.dart`, `main.dart`, `ProgressNotifications.kt`, `dsp_offload.dart`, `backup_upload.dart` | all | wording is shared Dart |
| L6 | A link drop pauses the same card ("Paused · Studio Mac out of reach") and it resumes. A drop under 10 s with nothing running leaves the connection card as it was. A send that gives up on a lost link gets **Retry** on its card, which sends what was left (`Notices.button`). | `wake_session.dart`, `sync_manager.dart`, `lib/core/notify.dart` | all | none |
| L7 | Phone: the dock's activity pill also shows a transfer with a computer (send, offload, backup, receive) with an arrow drifting the way data goes (still with Reduce Motion), %, Stop, tap → Devices & Sync. The network graph already animated flows, path changes and reconnects (5.1). Companion: the header's device chip says what moves ("Receiving Song.flac", "Analysing 12 of 48 for Pixel"). | `lib/ui/activity_pill.dart`, `app_shell.dart`, `mai_an_mac/src/ui/app.dart` | all | the pill is shared Dart |
| L8 | Companion wording: "Received 12 songs", "songs" in the moving list. Dock progress skipped: the Companion is `LSUIElement` (no Dock icon), so there is no Dock tile to draw on. | `mai_an_mac/src/server.dart`, `src/ui/core.dart` | macOS | n/a |
| H1 | Soulseek filing: one card per batch ("Filing 3 Soulseek downloads"), not one per file. | `main.dart` (`_FilingCard`) | all | none |
| H4 | Battery set to Restricted: the first long job posts one card, once ever, with **Fix** opening the app's page in Settings (`LinkWatch` `restricted`, `openBattery`). | `lib/core/battery_check.dart`, `LinkWatch.kt`, `main.dart` | Android | n/a |
| H5 | Android's 6 h daily limit for background work: "Paused: Android's daily limit for background work. Carries on when you open Mai An." | `main.dart` | Android | n/a |
| H6 | Friends' notifications are private on a locked screen; the public version says "New from a friend". | `ProgressNotifications.kt` | Android | iOS: the equivalent is the notification's preview setting, no change |
| S1 | Sweep: a notification button pressed after Android closed the app (or after it expired) now says "That button has expired. Do it again from the app." instead of opening the app to nothing; a second press of a used button stays silent. | `lib/core/notify.dart` | all | none |
| S2 | Sweep: Disconnect also stops offload and downloads from the computer (`ProgressNotifier.computerJobs`, shared with the dock pill), so none of them reports "lost the connection" for a link the user ended. | `lib/sync/sync_paths.dart`, `lib/core/progress_notify.dart`, `lib/ui/activity_pill.dart` | all | none |
| H7, H8 | Checked, no change: every card opens its page; the notifications-off card on Home and the Settings row cover jobs with notifications off. | — | — | — |
| L9 | Tests: update card (ready/Install, Try again, foreground), wake card states and Disconnect, fold, battery card, reworded offload/backup/send expectations. | `test/app_update_test.dart`, `battery_check_test.dart`, `sync_manager_test.dart`, `sync_hub_test.dart`, `dsp_offload_test.dart`, `wake_channel_test.dart` | — | — |

## Onboarding: first run + one-download Soulseek (O0–O9, C1–C3, 2026-12-20)

Plan: `docs/archive/PLAN_ONBOARDING.md` (D1–D5). Not yet tried on a device.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| O0 | Android no longer opens the all-files page on every cold start. Before the first run nothing is asked; after it, only the runtime dialogs. When all-files access is missing, a dialog says why before opening the setting. | `lib/main.dart` (`_startPlayer`, `_requestPermissions`), `lib/app_shell.dart`, new `lib/onboarding/first_run_permissions.dart` | Android | none (Android only) |
| O1–O2 | New full-page first run replaces the old wizard dialog: Welcome (project page + GitHub links) → Your music → Your devices (Find my computer) → Soulseek (optional) → Notifications → Make it yours (accent, start page Library/Search/Hub). "Skip set-up" on every step, Back can't dismiss it, steps stack at large text. Marker `.onboarded` now holds `5.3`: users from before see it once, with their folder, accent and start page pre-filled. Finishing only writes accent, start page and folder. | new `lib/onboarding/first_run.dart`, `lib/onboarding/onboarding.dart`, `lib/sync/state_bundles.dart`; removed `lib/onboarding/onboarding_wizard.dart` | Android, iOS | **check:** the iPhone gets the same flow (no music-access step, Soulseek step = `IPhoneSoulseekChoices`, no Find my computer unless sync is set). Pairing step on iPhone uses `findMac` like Android. |
| O3 | One "install the Soulseek engine" card (progress, Android's install permission, failure + Try again) shared by the first run, Settings and Search. | new `lib/soulseek/engine_setup.dart` | Android | n/a |
| O4 | Engine install falls back to the paired Mac's copy when GitHub fails or has none. | `lib/sync/update_check.dart` (`installEngine`) | Android | n/a |
| O5 | Installing the engine during the first run turns Soulseek on. | `lib/onboarding/first_run.dart` | Android | n/a |
| O6 | Later: the card in Settings → Account → Soulseek; Search's "engine isn't installed" state offers Install Soulseek engine. The session's message now points there. | `lib/settings/auth_settings.dart`, `lib/search/search_screen.dart`, `mai_an_core/lib/soulseek/session.dart` | Android | none |
| O7 | iPhone Soulseek slide: now shown inside the new frame as is. | `lib/onboarding/first_run.dart` | iOS | **Raul:** restyle `IPhoneSoulseekChoices` for the new page if it looks out of place; keep "Later" not starting anything (tested in `test/first_run_test.dart`). |
| O8 | README: one APK is all you download; the engine installs from the app. Companion pairing section points at its first run. | `README.md` | docs | none |
| O9 | Tests: `test/first_run_test.dart` (marker, saves, walk-through, Skip set-up, custom colour, 2× text, iPhone Soulseek choices) replaces `test/phase7c_test.dart`; `state_bundles_test` expects the new marker. | tests | all | none |
| C1 | Companion first-run state on the server (`first_run` in state, `POST /api/firstrun/done`, saved in its settings as `5.3`); never on a server. | `mai_an_mac/src/server.dart`, `src/ui_server.dart` | macOS | n/a (Mac only) |
| C2 | Companion first run in the control page: Welcome + links → Your music → Your phone (PIN + QR, moves on by itself once a phone pairs) → Notifications (only if off) → Done. Home's cards stay for later. | new `mai_an_mac/src/ui/page_welcome.dart`, `src/ui/app.dart`, `src/ui_script.dart`, `src/ui_style.dart` | macOS | n/a |
| C3 | Tests for C1–C2. | `mai_an_mac/test/first_run_test.dart` | macOS | n/a |
| O10 | Engine needs Android 10 (API 29, the engine's `SupportedOSPlatformVersion`). Older phones: no Soulseek step in the first run, no Install button; Settings and Search say "Soulseek needs Android 10 or newer…". API level read once at start from `MaianNative.deviceHealth()['sdk']`. | `lib/sync/update_check.dart` (`engineMinSdk`, `androidSdk`, `engineUnsupported`), `lib/main.dart`, `lib/soulseek/engine_setup.dart`, `lib/settings/updates_page.dart`, `lib/onboarding/first_run.dart`, `lib/search/search_screen.dart`, `mai_an_core/lib/soulseek/session.dart` (`engineUnavailable`) | Android | n/a |
| O11 | Tests for the Mac fallback (GitHub's engine refused → Mac's copy installed; neither → failure shown) and the Android 10 check. | `test/github_update_test.dart` | Android | n/a |
| C4 | Companion first run remembers its step across a page reload (`localStorage` `maian.welcome.step`, cleared when finished). | `mai_an_mac/src/ui/page_welcome.dart`, `test/first_run_test.dart` | macOS | n/a |

## Round 12: Outline format badges (B1, 2026-12-20)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| B1 | **Format badges are outlines.** `FormatBadge` (FLAC, MP3…) no longer has a tinted fill: the inside is transparent, the border is the full format colour (1.25 px; 1 px for `compact`), and the letters stay solid in the same colour, so badge and letters read as one shape. The playing row's badge (`highlighted`) gets a faint fill (16 % dark, 10 % light) to stand out. Size, radius, label style, colours and tones are unchanged, so rows don't move. It shows in Library rows, Search rows, the track menu and the Search result menu. | `mai_an_flutter/lib/ui/format_badge.dart` | Android, iOS | none (shared Dart) |

Checks run: analyze clean; 5 goldens updated (`library_look_test`,
`search_look_test`); `shared_widgets_test`, `library_screen_test`,
`grey_library_test` pass.

## Round 11: Network graph fixes (G1–G2, 2026-12-20)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| G1 | A request that names no device (no `X-Device-Name`, no named key, no device id) no longer registers as a client. A local `curl` on the trusted loopback showed up as a ghost "Phone" in the network. | `mai_an_mac/src/server.dart` (`_seen`) | macOS | n/a (Mac only) |
| G2 | The link label in the network graph ("cable · 3 ms") fits in the gap between the two devices, cut short with … if needed, and is left out when the gap is under 32 px. It used to run over the devices and their names when three devices shared a row. | `mai_an_flutter/lib/network/household_graph.dart` (painter) | Android, iOS | none (shared Dart) |

## Merged: Raul's iOS 5.3 batch (13 commits, 83eaedc–bd45608, merged 2026-12-20)

Pushed to `ios/5.3` without CHANGELOG or log entries; recorded here. Most of
it is shared Dart, so Android and the Companion get it too.

| Commit | Change | Platforms |
|---|---|---|
| 83eaedc | Download records imported from old builds (`legacy_*`, `local-history/*`) stay on their device: never synced, relayed or put in snapshots. | all |
| 1673851, ef63579, e561161, 86145fe | iPhone Direct search guards, Direct "Clear finished", friend editor, no Jarvis Settings shortcut on iOS. | iOS |
| 7793504, ced07f1 | Colours follow a live light/dark theme (`context.tones` instead of fixed `Tokens` colours). Theme picker (`appearance.theme_mode`) shows on iOS only; Android stays dark, Search keeps its Material look. | all (visible on iOS) |
| 5ae5273, ccfd554 | Now Playing, queue and lyrics reflow for landscape and large text; Minimize and Queue stay pinned. Lyrics follow at once with Reduce Motion. | Android, iOS |
| 8bceee0 | Phone lists use Material scrolling on both platforms; stretch off with Reduce Motion. | Android, iOS |
| a2ac34a, 2fb7b05 | Soulseek sessions report why they ended (kicked, network, disconnected) across Direct, Android, the engine and the Companion; a download is confirmed only once filed. | all |
| bd45608 | The Companion rejects incomplete receipts before calling a transfer saved. | macOS |

Merge notes: `settings_search.dart` conflicted (his Theme row + our round 10
rows; both kept). `SettingsDisclosure` moved to `context.tones` (his rework
removed `SettingsStyle.divider`). His `phone_motion_test` now pins the U2 tab
fade; `iphone_theme_test` uses "Glass opacity" / "Follow device".

**For Raul:** `test/companion_transport_test.dart` fails 6 cases on
`origin/ios/5.3` as pushed. a2ac34a changed `companion_lab_engine.dart`
(invalid responses and failed checks → `died`; Mac closes → `disconnected`
with a fixed message, dropping the Mac's detail; an `ended` with reason
`login` → `died`), but the test still expects `kicked`. Left for you to say
which side is right; login → `died` and the lost close detail look
unintended.

## Round 10: Settings mop-up 2 (W1–W10, 2026-12-20)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| W1 | Soulseek page: toggle "Use Soulseek"; field "Username"; new Downloads section before Sharing with "Download on" (anchor `account.download_device`, shown when a device with the soulseek source has a uid; sets `household.setDefault('soulseek', uid)`) and "Default quality" (anchor `account.quality`, writes `general.default_quality`). Search's "flac"/"quality" lands there. The Mac manifest moves `general.default_quality` into the `accounts` section (title "Soulseek", id unchanged). | `mai_an_flutter/lib/settings/auth_settings.dart`, `settings_search.dart`, `sync/settings_rpc.dart` | all | none (shared Dart) |
| W2 | Storage keeps only "Download folder" and "Library folder"; hub subtitle "Library and download folders". | `settings/groups.dart` (`StorageGroup`), `settings_search.dart`, `settings_rpc.dart` | all | none |
| W3 | New `SettingsDisclosure` ("More options", rotating chevron, AnimatedSize). Opens itself when the search target is in its `anchorIds`. Used for the Soulseek client version and Edit config.toml. | `settings/settings_kit.dart`, `auth_settings.dart`, `groups.dart` | all | none |
| W4 | Advanced › Backup: one "Backup & restore" row (anchor `advanced.backup`) opening a menu: Save a backup, Restore from a backup, Send a backup to the computer (dimmed with "Connect to the computer first" until linked; `BackupUpload.run`, refusal → problem notice). Anchors `advanced.export`, `advanced.import`, `companion.backup` removed; the Sync hub's backup card is gone. | `groups.dart` (`AdvancedGroup`), `sync_hub.dart`, `settings_search.dart` | all | none |
| W5 | Advanced: "Maintenance" = Clear cache + More options › Edit config.toml ("Raw configuration, saved exactly as typed"); editor button "Save configuration". | `groups.dart` | all | none |
| W6 | Appearance: "Glass & color" (Glass opacity, Accent color, Color style); Navigation + Views merged into "Pages" (Startup page, Library sort, …). Manifest section "Appearance & pages". | `groups.dart`, `settings_rpc.dart` | all | none |
| W7 | Settings hub group "Accounts" → "Services" (Soulseek, Jarvis). | `settings_page.dart`, `settings_search.dart` | all | none |
| W8 | Sentence case and plain names: Jarvis, AI provider, Gemini API key, Web research (Smart hybrid, Training weights only, Web search snippets, Google Search grounding), Instructions, Dynamism, Punch, 10-band equalizer, Save preset, Haptic feedback, Strength, Feel per action, Clear cache, Unpair device, Hide manual IP, Report a problem, Companion sync. Web research's error text and its golden follow. | `assistant_settings.dart`, `audio_dsp.dart`, `punch_section.dart`, `sync_hub.dart`, `assistant/web_research.dart`, `settings_rpc.dart` | all | none |
| W9 | `companion.ask`: "Ask before receiving from the computer", subtitle "Off: tracks it sends download on their own". | `sync_hub.dart`, `settings_rpc.dart` | all | none |
| W10 | Companion Settings rail: `downloads` + `discovery` → one "Online" group (`GROUP_ALIAS` keeps phone links working; `storage`/`accounts`/`metadata` sections map there; logins and artist-picture cards use `data-group="online"`). Logins badge "Set"/"Not set" (left over from the Qobuz removal). | `mai_an_mac/src/ui/page_settings.dart`, `src/ui_page.dart` | macOS | n/a |

Checks: `mai_an_flutter` analyze (2 old infos), `flutter test` 1637 pass;
`mai_an_mac` analyze clean, `dart test` +383 ~3, `node --check` on the page JS.

## Round 9: Search polish (2026-12-19)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| U1 | The Search source menu ends with an "Upcoming" row marked "In development" (muted dot, dimmed). Picking it does nothing yet; it marks where upcoming releases from your artists will go. | `mai_an_flutter/lib/search/search_toolbar.dart` (`kUpcomingPlaceholder`), `mai_an_mac/src/ui/page_search.dart` (`openSrcMenu`), `src/ui_style.dart` (`.mi.soon`) | all | none (shared Dart) |
| U2 | Phone tab switches no longer cross-fade two pages at once (the large titles overlapped and the old one blinked out). The old tab fades out in 90 ms; the new one waits for it, then fades in and lifts 8 px into place (300 ms in all, ease-out). Reduced motion switches at once. | `mai_an_flutter/lib/app_shell.dart` (`_FadeTab`) | Android, iOS | none (shared Dart) |

## Round 8: Qobuz and Deezer removed (X1–X10, 2026-12-19)

Plan: `docs/archive/PLAN_REMOVE_STREAMING.md`. Why: those integrations used private
APIs against the services' terms, and Deezer's streams were decrypted. Search
is the library plus Soulseek on every platform. Nothing is hidden behind a
flag; the code is deleted (old code is in git history before this commit).

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| X1 | Core: Qobuz/Deezer clients, Deezer decryption, Streamrip search/API, downloadable streams, source exceptions/metadata and their tests deleted. `providerCredentialKeys` is Soulseek only; download jobs accept `soulseek` or `library`; formats lose the provider quality tiers. `RankedSearches` keeps Soulseek searches only (`putOnline`/`appendOnline` gone). | `mai_an_core/lib/sources/*`, `sources.dart`, `provider_credentials.dart`, `src/download_jobs.dart`, `src/formats.dart`, `soulseek/ranked.dart` | all | none (shared Dart) |
| X2 | Phone Search and downloads: sources are `['soulseek']` (the source chip stays); previews, quality tiers for providers, provider downloads and receipts removed. `FormatCompletionAdapter.completeProviderTrack` removed. | `mai_an_flutter/lib/search/*`, `downloads/*`, `sync/search_rpc.dart` | Android, iOS | **Check:** `main.dart` still builds a `CatalogueJournal` on iOS; it now gets no new receipts (they were for Qobuz/Deezer only) and only restores old ones. Remove it on the iOS line when convenient. |
| X3 | Settings and onboarding: Account is the Soulseek login only; onboarding has no Qobuz/Deezer steps and the "Streamrip Downloader" card is now "Soulseek Downloader". | `settings/*`, `onboarding/*`, `core/app_config.dart` | Android, iOS | none |
| X4 | Metadata: Qobuz lookups and cover search gone; MusicBrainz (+ AI) only, on phone and Companion. | `metadata/*`, `sync/metadata_rpc.dart`, `mai_an_mac/src/ui/page_metadata.dart` | all | none |
| X5 | Deferred: new releases and artist pictures still use Deezer's free public API (no login, no audio). `Artwork.needsProviderRoute` (iOS artwork guard for those hosts) is kept. | `search/new_releases.dart`, `player/ui/artwork.dart` | all | keep the guard |
| X6 | Jarvis: `online_search.dart` and its tools removed. | `assistant/*` | Android, iOS | none |
| X7 | Companion: its own Qobuz/Deezer search (`mac_online_search_rpc`), provider downloads (`provider_download_runner`; `HostDownloadCompletion` moved to `host_download_completion.dart`), previews, the Qobuz/Deezer login forms and Search options removed. New-release covers come from `release_covers.dart` (Deezer CDN / Cover Art Archive), then the phone. Search, Downloads, Library, Friends and Hub "search again" all go to Soulseek. | `mai_an_mac/src/*`, `src/ui/*`, `tool/demo_rpc.dart` | macOS | n/a |
| X8 | Stored data: on first start the phone's vault and `config.toml` drop the `[qobuz]`/`[deezer]` logins (`removedProviderSections`); the Companion deletes its `qobuz`/`deezer` vault entries. `HouseholdLogins.dropRemoved()` writes a tombstone for those shared logins so every device in the household loses them; the phone runs it in `householdLoginCellsJob`, the Companion in `DownloadCredentials._migrate`. Old download history keeps its rows (old `qobuz`/`deezer` labels and colours stay for them). | `mai_an_core/lib/household_logins.dart`, `mai_an_flutter/lib/core/provider_config_vault.dart`, `config_file.dart`, `data/library_sync_jobs.dart`, `mai_an_mac/src/download_credentials.dart` | all | iOS gets it via shared Dart; make sure the iOS start-up path also runs `householdLoginCellsJob` (it does if it shares `library_sync_jobs.dart`) |
| X9 | Android native: `DownloadVpn.kt` (the VPN service for provider downloads) deleted; `AppChannels.kt` loses its channel. | `android/app/src/main/kotlin/.../DownloadVpn.kt`, `AppChannels.kt` | Android | Check for any Swift counterpart of the download-VPN channel and remove it |
| X10 | Docs: README "Qobuz and Deezer: removed" notice (deprecated, removed, older releases unsupported); CHANGELOG "Removed"; READMEs updated. The 5.3.0 release notes must repeat the notice. | `README.md`, `CHANGELOG.md`, `mai_an_flutter/README.md`, `docs/images/search-5.1/README.md` | — | — |

Checks run: `mai_an_core` analyze clean, `dart test` 586 pass;
`mai_an_flutter` analyze clean (2 old infos), `flutter test` 1637 pass (9
skipped); `mai_an_mac` analyze clean, `dart test` 383 pass (3 skipped,
including the Chrome-gated search page test, updated but not run). Not yet
seen on a Pixel or the Companion.

## Round 7: Settings mop-up (M1–M8, 2026-12-19)

Fewer pages and rows in the main Settings list. All shared Dart; iOS gets it
by merging `ios/5.3`. M7 is not built: it waits on whether Qobuz and Deezer
stay in the app.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| M1 | **Acoustic analysis lives in Audio only.** Database › Compute Pipeline (Commence/Continue, Recompute All, Recompute PCA) is gone; Audio & DSP › Acoustic Index keeps Analyse N tracks, and a "More" dropdown holds "Recompute the map" (was Recompute PCA) and "Rebuild all". The "analysis was interrupted" message points to Audio. | `mai_an_flutter/lib/settings/audio_dsp.dart` (`_more`, `_recomputeMap`), `lib/core/finite_job.dart` | Android, iOS | none (shared Dart) |
| M2 | **Database page removed.** Its three wipes are one red "Reset…" row in Advanced › Reset, with a dropdown: Library index / Acoustic features / Everything; each still shows the same confirm dialog (`kRemoteConfirms`). `SettingsPage.database` and `DatabaseGroup` are deleted; search finds the resets under Advanced. Main list: 11 entries. | `lib/settings/groups.dart` (`_AdvancedGroupState._reset`), `settings_page.dart`, `settings_search.dart` | Android, iOS | none |
| M3 | **Advanced › Cache** is one "Clear cache" dropdown (Album artwork / Previews / Both). **Raw Configuration** is an "Edit config.toml" row that opens the editor on its own page. | `groups.dart` (`_clearCache`, `_openEditor`, `_editorSection`) | Android, iOS | none |
| M4 | **Appearance › Views:** Library views (5 switches) and Search before you type (5 switches) are one row each, showing "All" / "4 of 5" / "None", with a ticked dropdown that stays open. | `groups.dart` (`tickRow` in `AppearanceGroup`) | Android, iOS | none |
| M5 | **"Show Jarvis in the Hub" moved to AI Assistant**, under turning Jarvis on. Appearance no longer writes `appearance.show_jarvis`. | `lib/settings/assistant_settings.dart`, `groups.dart` | Android, iOS | none |
| M6 | **Boost read-out folded in.** The "Active Track Boost" row is gone; the Dynamism switch's subtitle says "+2.1 dB on this track" while it boosts. | `audio_dsp.dart` | Android, iOS | none |
| M7 | *Not built:* Qobuz Developer API Keys behind a row. Waits on the Qobuz/Deezer decision. | — | — | — |
| M8 | **About › Core Features removed** (a feature list the README covers). | `groups.dart` (`AboutGroup`) | Android, iOS | none |

Tests updated: `settings_test.dart` (hub list, Reset, editor page, Library
views dropdown, Rebuild all under More), `assistant_ui_test.dart` (Jarvis
switch on the Assistant page), `goldens/settings_search.json` (Database
Management results now Advanced or Audio; "index"/"sqlite" find Advanced).

Checks run: analyze clean (2 old infos); full `flutter test` passes (1,675).
Not yet seen on a Pixel.

## Round 6: Hub destinations, fewer rows (S1–S6, 2026-12-19)

Rows that were really one choice become one row with a dropdown (the
frosted `showAnchoredMenu` that grows from the row). All shared Dart; iOS
gets it by merging `ios/5.3`.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| S1 | **Add a friend is one row.** The "Add a friend" section (Invite someone, Scan their invite, Paste a link) is gone; an "Add a friend" row ends the Friends section and opens a dropdown with the three. The Hub's + button opens the same dropdown, then goes to Friends and runs the choice (`FriendsGroup.pendingAdd`). Scan is dimmed when this device can't scan. | `mai_an_flutter/lib/settings/friends_page.dart` (`friendAddItems`, `_addBy`, `FriendsGroup.pendingAdd`), `lib/together/together_screen.dart` (`_addFriend`) | Android, iOS | none (shared Dart) |
| S2 | **Notifications is one row.** Five toggles become "Notify me about" (Nothing / Everything / "3 of 5"); its dropdown has a tick per kind and stays open while you tick. | `friends_page.dart` (`_noticeKinds`) | Android, iOS | none |
| S3 | **Invite length is a dropdown.** The 1 day / 7 days / Until turned off chips in the invite dialog become a small pill (`DropdownPill`). | `friends_page.dart`, `lib/ui/anchored_menu.dart` (`DropdownPill`) | Android, iOS | none |
| S4 | **Party "Ends after"** uses the themed picker row instead of the plain Material dropdown. | `lib/settings/party_page.dart` | Android, iOS | none |
| S5 | **Linked › Connection: one "More" row.** Scan QR code, Open the computer's page, Manual IP and Unpair Device fold into a "More" dropdown (Unpair last, red, after a divider; only the ones that apply show). Choosing Manual IP shows the field with a "Hide Manual IP" row. | `lib/settings/sync_hub.dart` (`_more`) | Android, iOS | none |
| S6 | **Picker rows open a dropdown, not a bottom sheet,** app-wide (`SettingsPickerTile`): anchored to the row's right, opens upward near the bottom of the screen, scrolls when long. `showAnchoredMenu` gained `onToggle` (multi-select, stays open), `alignRight` and `width`. `sheetTitle` removed. | `lib/settings/settings_kit.dart`, `lib/ui/anchored_menu.dart`, callers in `audio_dsp.dart`, `sync_hub.dart`, `groups.dart`, `assistant_settings.dart` | Android, iOS | none |

Tests updated: `friends_page_p1_test.dart` (Add a friend row, TTL pill),
`sync_hub_test.dart` (Unpair inside More).

Checks run: analyze clean (2 old infos); full `flutter test` passes (1,675).
Not yet seen on a Pixel.

## Round 5: Phone Hub (R1–R6, 2026-12-19)

The phone Hub becomes three blocks: friend activity on top, the network
graph, and four tiles. All shared Dart; iOS gets it by merging `ios/5.3`.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| R1 | **Activity card.** One full-width card (64 px tall, 40 px avatar) on top of the Hub shows one line at a time and rolls to the next every 5 s, sliding up; a swipe moves either way, tapping opens Friends. Dots on the right show where you are (up to 5). It keeps its place when the list changes, and is hidden when there's nothing to show. Lines: friend requests (Decline / Accept), listening along with a friend (Leave), friends listening along with you (Stop), hand over (Hand over), and each friend playing or paused (Listen along). It replaces the "Playing now" and "Asking to be friends" sections. Reduced motion: no slide. | `mai_an_flutter/lib/together/hub_activity.dart` (`HubActivityCard`, `HubActivity`, `HubActivityButton`), `lib/together/together_screen.dart` (`_asks`, `_listening`, `_nowItem`) | Android, iOS | none (shared Dart) |
| R2 | **Floppy instead of "You have this".** Before the song on a friend's line: a filled green floppy with a check (in your library) or a red outline floppy with a slash (not in your library). Shape differs as well as colour, for colour-blind users. Tooltip and screen-reader label "In your library" / "Not in your library". Drawn with a `CustomPainter`, no asset. | `hub_activity.dart` (`LibraryDisk`) | Android, iOS | none |
| R3 | **Four tiles, two by two.** Messages (unread badge, last line), Friends ("4 friends · 1 request", requests as a badge), Linked / Not linked (green or grey dot, "To <server>"), Party (green dot when on). Icon beside the text, about 78 px tall. They come in one after another (50 ms apart), the badge pops, and they press in slightly. They replace the "Your hub" rows. | `hub_activity.dart` (`HubTile`, `HubTileGrid`), `together_screen.dart` (`_household`) | Android, iOS | none |
| R4 | **"With friends" moves to the Friends page.** Shared playlists, Songs you both have and Presets (with their new counts) are a "With friends" section under Friends, shown when you have at least one friend. Gone from the Hub. | `lib/settings/friends_page.dart` | Android, iOS | none |
| R6 | **Tiles show only an icon and a title.** The second line squashed in a half-width tile, so it's gone from the screen; the tile is a 44 px gradient icon tile, a 16 px title, and the badge or dot. The line ("Ana: hi", "4 friends · 1 request", "To Studio Mac", "Off") is still read to screen readers as the tile's hint. The Party tile says "Party" (the dot shows it's on). | `hub_activity.dart` (`HubTile.detail`), `together_screen.dart` | Android, iOS | none |
| R5 | Tests: the card hides when empty, rolls, swipes and keeps its place; floppy labels; tiles two to a row with a badge, titles only (R6). | `mai_an_flutter/test/hub_activity_test.dart` | — | — |

Hub order now: notes and prompts, activity card, network graph, tiles.

Checks run: `mai_an_flutter` analyze clean (2 old infos); full `flutter
test` passes except `browse_controller_test` once under load (passes 3/3
alone, unrelated). Not yet seen on a Pixel.

## Round 4: Phone page titles (2026-12-19)

The phone's top bar (`PageHeader`) gets a large title that collapses on
scroll, like iOS large titles and Material's large top app bar. All of it is
in shared Dart, so iOS gets it by merging `ios/5.3`, with no native work.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| P1 | **Large title that collapses on scroll.** On a screen at least 600 px tall, the title sits on its own row under the back/actions row: 34 px, w800, aligned with the content gutter. Row height is 46 px, or 64 px with a caption, times the capped text scale. As the page scrolls, that row shrinks by exactly the distance scrolled, so chrome and content move together, and it fades out. Over the last 40 % of the collapse the small title (20 px, w700) fades in, in the top row. `HeaderInsets.topOf` is the header's height with the title expanded and stays the same while scrolling, so lists don't re-pad. The new `HeaderInsets.collapseOf` (a `ValueListenable<double>`) lets pinned overlays follow the header up; Search's progress banners use it. Only vertical, top-down scrollables drive it: reversed chat lists and horizontal rails are ignored. `ScrollMetricsNotification` keeps it right when a list is swapped. | `mai_an_flutter/lib/ui/page_header.dart`, `lib/search/search_screen.dart` (overlay banners) | Android, iOS | none (shared Dart). On iOS this matches `prefersLargeTitles`; nothing native is used |
| P2 | **Long titles shrink to fit** (`FittedBox` scale-down) in both the large and the compact title instead of ending in "…". Text scale in the header is capped at 1.3× (`MediaQuery.withClampedTextScaling`), so the bar keeps its shape at large font settings. | `page_header.dart` | Android, iOS | none |
| P3 | **Caption under the large title.** The count (e.g. "1,234 tracks" in Library) shows under the large title, 13 px dim, and inline in the compact title once collapsed. | `page_header.dart` (`_LargeTitle`, `_Title`) | Android, iOS | none |
| P4 | **Tap the title to scroll to the top.** Either title, with the `select` haptic. A list more than 3 screens down jumps most of the way first, then animates (320 ms, easeOutCubic). Instant with reduced motion. Pages can override it with `onTitleTap`. | `page_header.dart` (`_titleTap`) | Android, iOS | none. iOS still has its own status-bar tap; both work |
| P5 | **Title motion.** When a page comes back on screen (a tab switch, or returning from a pushed page), detected by `TickerMode` turning on, the title fades in and slides 12 px from the right (320 ms). When a title's text changes ("Playlist" → "3 selected", a Settings sub-page), it cross-fades. Both are off with reduced motion. | `page_header.dart` (`_entrance`, `_SwapText`) | Android, iOS | none |
| P6 | **Screen readers.** The visible title is a heading (`Semantics(header: true)`) with a "Scroll to top" tap hint. The hidden copy (small or large) is excluded, so a title is never read twice. | `page_header.dart` (`_Tappable`) | Android, iOS | none (VoiceOver reads it as a heading) |
| P7 | **One top bar everywhere.** The pages still on Material `AppBar` now use `PageHeader`: a friend's chat (avatar via the new `titleLeading`, last seen as caption, no large title), a playlist (large title, ✕ and "n selected" while selecting), Pair with QR code (compact, on black), Soulseek via Companion and Soulseek on this iPhone (large). Soulseek pages with a composer (rooms, private chats) use `largeTitle: false`. No `AppBar(` is left in `lib/`. | `lib/together/chat_page.dart`, `lib/library/playlist_page.dart` (`_body` takes the header's context for its top padding), `lib/sync/qr_scan_page.dart`, `lib/soulseek/companion_lab_page.dart`, `lib/soulseek/iphone_direct_search.dart`, `lib/soulseek/soulseek_chat_ui.dart` | Android, iOS | none. `iphone_direct_search.dart` is iOS-only: check it on a device |
| P8 | **Compact on short screens.** Below 600 px of height (a phone in landscape, split screen) there is no large title, and the bar looks as before (24 px w800 title in the 52 px row). | `page_header.dart` (`largeTitleMinScreen`) | Android, iOS | none |
| P10 | **The large title sits in the row of the icons.** Unscrolled, the big title is centred vertically on the back button and actions in one taller top row (58 px, or 72 px with a caption, times the text scale), instead of a row of its own underneath, so no space is lost. Scrolling 48 px shrinks the row to 52 px and scales the title down in place (34 → 20 px) while the compact title fades in. `HeaderInsets.topOf` stays constant and `collapseOf` reports the shrink, as before. | `page_header.dart` (`_extra`, `_travel`, `build`) | Android, iOS | none |
| P9 | Tests: collapse follows the scroll and the inset stays constant, tap-to-top, heading semantics, compact on a short screen, long titles fit; P10: the title is centred on the icons and shrinks in place. Goldens updated again for P10 (`library_look_test`, `search_look_test`, 6 images). | `mai_an_flutter/test/page_header_test.dart` | — | — |

API for whoever touches headers next: `PageHeader(largeTitle:, titleLeading:,
onTitleTap:)` are new; `HeaderInsets.collapseOf(context)` is new;
`PageHeader.titleRowHeight` is unchanged (52).

Checks run: `mai_an_flutter` analyze clean on changed files (2 pre-existing
`onReorder` deprecation infos repo-wide); `page_header_test.dart` passes (5);
previously failing affected tests (`assistant_ui_test`, `settings_test`,
`library_screen_test`, `download_dock_test`, `grey_library_test`,
`sync_hub_test`, `soulseek_test`) pass after unmounting the hidden title at
opacity 0 and updating `soulseek_test` to scroll the target to mid-viewport;
6 golden images updated in `test/goldens/` (`library_look_test`,
`search_look_test`). The single baseline failure in `free_up_test.dart` is
unrelated and pre-existing.

## Round 1b: delivery speed and Hub layout (2026-12-19)

Found in use: every message took 15–20 s to show ✓✓. The Companion's
friends log had each delivery at exactly the 15 s dial timeout (plus 5 s
waiting for the relay). The friend's roster dials their always-on
Companion first; it was asleep, so each message waited it out before
reaching their phone. This was a bug, not by design.

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| C11 | The friend device that answered last is dialed first next time (kept in memory; forgotten when it fails). Only the first message after a start pays the timeout. | `mai_an_core/lib/src/friends/service.dart` (`_answered`, `send`), test in `friends_runtime_test.dart` | all | none (shared Dart) |
| C12 | Phone: after `chat/send` or `chat/retry`, one more upkeep round runs behind the delivery, so ✓/✓✓ shows at once instead of at the next 15 s round. | `mai_an_flutter/lib/sync/friends_phone.dart` (`act`) | Android, iOS | none (shared Dart) |
| H1 | Companion Hub: the explanatory line under the title is gone. The bar (‹ Hub) shows only inside Friends, Messages and Party. Add friend moved to Friends only. | `mai_an_mac/src/ui_page.dart`, `src/ui/page_together.dart` | macOS | n/a. Phone Hub unchanged |
| H2 | Companion Messages fits the window: the page doesn't scroll, only the chat list and the thread do, so ‹ Hub stays in view while writing. | `mai_an_mac/src/ui_style.dart`, `page_together.dart` (`body.hub-chats`) | macOS | n/a |
| H3 | Companion Messages: an animated ‹ Hub pill sits left of "Chats" (slides in, chevron nudges on hover), and the page bar is hidden there. The chats column and the thread now reach from just under the top bar to just above the mini player, or to the window's bottom when nothing plays (measured, kept in step on resize and when the mini player shows or hides). | `mai_an_mac/src/ui_page.dart`, `page_together.dart` (`fit`), `ui_style.dart` (`.tg-back`, `.tg-col`) | macOS | n/a |
| H4 | Jarvis moved from Tools to the Companion's Messages. It is the first chat; opening it (`#hub/jarvis`) puts its pane where the thread goes, with a chat-like header (bot avatar, provider badge, Phone voice, Clear, AI settings). Its phone subscription stops when another chat or page opens. The Tools tab is gone; `#tools/jarvis`, `#jarvis`, ⌘5, `g j` and ⌘K lead to `#hub/jarvis`. A new `bot` icon replaces the "J" avatar and the empty-state ✦. Phone: the Jarvis row's avatar is a bot (`smart_toy`) and the pin is gone. Also, `#hub/chats` no longer says "That friend isn't here anymore". | `mai_an_mac/src/ui_page.dart` (`#tgJarvis`), `src/ui/page_together.dart` (`showJarvis`), `src/ui/app.dart`, `src/ui/omni.dart`, `src/ui/core.dart` (`bot`), `src/ui/page_assistant.dart`, `src/ui_style.dart` (`.tg-jarvis`); `mai_an_flutter/lib/together/together_screen.dart` (`_jarvisTile`) | macOS, Android, iOS | Phone change is shared Dart; on iOS SF Symbols could use `brain`/`face.smiling` if Material's `smart_toy` looks off |

## Round 3: Companion Tools (2026-12-19)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| T4 | Tools consolidation. Tab row: Metadata, Transfers, Updates, Diagnostics; `#toolsSub` removed; `#toReview` ("To review · n", only on Metadata when `app.reviewN` > 0) opens review, `#reviewBack` (‹) returns; the review count sits on the Metadata tab. Transfers: `.tx-bar` = drop zone + quality pill + Analyse + receive pill (menu: path and how to send from the phone, Open folder, Change…); `#movingCard` hidden when idle; history pill "Sent · n / Received · n". Updates: two columns (`.upd-cols`); installed app/engine collapse to an "Up to date · v (code)" line (also when the phone's live version equals the offer); history shows 5 with Show all; Copy SHA-256 in ⋯. Diagnostics: `.diag-cols`; empty reports = one line; connections hide closed sessions under 10 s ("N brief reconnects not shown"). `pillMenu`/`setPill`/`pick` moved to core. `fitTools` sizes every Tools panel after it shows and resets a stale page scroll. | `src/ui/app.dart`, `core.dart`, `page_metadata.dart`, `page_transfers.dart`, `page_updates.dart`, `page_devices.dart`, `page_phone.dart`, `src/ui_page.dart`, `src/ui_style.dart` | macOS | n/a |
| T3 | Dev builds stop asking for the Mac password. `make_app.sh` (not `--release`) signs with a stable local certificate (`tool/sign_identity.sh`, own keychain) and leaves a `dev-build` marker; with it, `DownloadCredentials.forHome` uses `KeychainToFiles`: logins and the household key live in `OwnerCredentialFiles` (as on Linux), each copied from the Keychain once (`<name>.from-keychain` marks it). Releases keep the Keychain. `maian serve` no longer exits on a socket error from a client that hung up before being accepted (`runZonedGuarded`). | `mai_an_mac/src/download_credentials.dart`, `tool/make_app.sh`, `tool/sign_identity.sh`, `cli/maian.dart` | macOS | n/a (dev tooling; iOS uses its own Keychain) |
| T2 | Metadata header collapsed into themed dropdowns. `#metaViews` moved into the Tools page bar (hidden off Metadata; `#toolsSub` hidden on it). New `pillMenu`/`setPill`/`pick` helpers (Library's `button.pill` + `.chev` + `openMenu`). Tracks: one show-and-sort pill replaces the Albums/Tracks segment and the sort select; "Show: …" pill with counts replaces the All/No genre/No year/Stale files segment and the three count chips. Lyrics: "Sort: …" pill, "Show: …" pill (Missing/Plain/Synced/Instrumental with counts), one "synced · missing" chip (still live during a batch). Artists: "From …" provider pill, "Show: …" pill (All/Review/Gaps/Suggestions with counts). Refresh is an icon button. Menus gained `on` (selected) and `count` items. | `src/ui/page_metadata.dart`, `src/ui/core.dart` (`populateMenu`), `src/ui_page.dart`, `src/ui/app.dart`, `src/ui_style.dart` | macOS | n/a |
| T1 | Tools › Metadata doesn't scroll as a page on a window at least 1041×620 (`body.tools-fit`, `fitTools`). `#libMeta` reaches from the top bar to the mini player. The list card scrolls with sticky column heads; the inspector scrolls in its own column; the Lyrics batch and Artists run cards keep their height (up to 32%) and scroll inside. Smaller windows scroll as before. | `mai_an_mac/src/ui/app.dart` (`wireFitTools`, `fitTools`), `src/ui_style.dart` | macOS | n/a |

## Round 2: Companion Hub home (2026-12-19)

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| H5 | The Hub home doesn't scroll as a page on a window at least 1021×620. It reaches from the top bar to the mini player (`fit`, `body.hub-fit`). The graph fills the left card; the device inspector scrolls inside its card on the right. "Worth a look" moved into the right column above the inspector (`.net-side`). On a smaller window the page scrolls as before. | `mai_an_mac/src/ui_page.dart`, `src/ui/page_together.dart` (`fit`), `src/ui_style.dart` | macOS | n/a |
| H6 | The Friends tile rolls through friend activity, one short line every 4.2 s with a slide-up: requests, listening along (either way), who is playing or paused on what, new songs, shared playlists and presets. With nothing going on it keeps its usual line. It pauses when the page is hidden, and respects reduced motion. | `page_together.dart` (`activity`, `ticker`, `tickShow`), `ui_style.dart` (`.hub-tick`) | macOS | Phone Hub unchanged; the same `activity()` list could feed a phone tile later |
| H7 | "Playing now" (listen along) and "With friends" (now "Shared with you": songs, shared playlists, taste, presets) left the Hub home for a "With friends" card on Party. It is hidden when there is nothing in it. Party loads friends for it. | `ui_page.dart` (`#partyWithCard`), `page_together.dart` (`withCard`) | macOS | n/a |

## Round 1: Messages (2026-12-19)

Branch `ios/5.3`, commit "Friends messages: delivery states, WhatsApp-like threads (5.3 fixes round 1)".

| ID | Change | Files | Platforms | iOS |
|---|---|---|---|---|
| C1 | Each outgoing item has a state: `sending`, `waiting`, `needs_update`, `refused` (with the reason in words), `delivered`. The friend's `messages` flag is true, false or null (null = not known yet: you can still write). Before this, the Companion's composer stayed disabled until the first hello. `bad_message` now counts as final. | `mai_an_core/lib/src/friends/chats.dart` (`chatState`, `chatRefusalText`, `item`), `runtime.dart` (toJson), `service.dart` | all | none (shared Dart) |
| C2 | A full inbox no longer drops messages silently. The cap is 5,000 per friend. At the cap the oldest read items go first; if none are read, the sender gets `too_many`, shown as "Their inbox is full." New items are ordered after the newest one even if they arrive in the same millisecond. | `store.dart` (`FriendInboxFull`, `inboxCap`, `_after`), `runtime.dart` (`_keep`), `listen.dart` | all | none |
| C3 | Messages carry `sent_at`, so the receiver shows the time the writer sent it, not when it arrived. If the writer's clock runs ahead, the time is capped at arrival. Older builds ignore the field. | `chats.dart` (`FriendText.sentAt`) | all | none |
| C4 | `chat/send` with `wait: false` returns at once and delivers in the background. New action `chat/retry` tries one friend again right away. | `actions.dart`, `runtime.dart` (`sendText`) | all | none |
| C5 | Paging: `chat` takes `limit` (20–5000, default 300) and answers `more`, so the pages can offer "Earlier messages". | `chats.dart` (`page`), `actions.dart` | all | none |
| C6 | Phone thread redone in a WhatsApp-like style. Day chips (Today, Yesterday, weekday, date). Bubbles grouped by sender with a small tail. Time and ticks inside the bubble: 🕓 sending, ✓ waiting, ✓✓ delivered, ⚠ amber for a problem. An "N unread" divider. A jump-to-latest button with a count. New bubbles slide in. Your message shows the moment you press send. Tapping a waiting or ⚠ bubble, or long-pressing any bubble, opens a sheet with what happened, Copy, Try again now and Delete. | `mai_an_flutter/lib/together/chat_page.dart` | Android, iOS | none: shared Dart. Uses the existing haptics `select` and `long_press`, which the I1 Core Haptics player already has |
| C7 | Phone composer: one rounded field with the song button inside it. The send button grows in when there is text. If sending fails, your text goes back in the box. The older-build banner shows only for a build known to be older. | `chat_page.dart` | Android, iOS | none |
| C8 | Companion thread rebuilt. Song cards showed up as presets because the page checked for `songCard` while the wire value is `song_card`; that's fixed. The pane is built once per chat and updated in place, so the scroll and the cursor no longer jump when a new state arrives. Same bubbles, day chips, ticks, unread divider and slide-in as the phone. Jump-to-latest with a count. "Earlier messages". A grow-in send button and the song button inside the field. Clicking a waiting or ⚠ bubble, or right-clicking any bubble, opens a sheet with the reason, Copy, Try again now and Delete. Sending shows your bubble at once (`wait: false`), and the "goes when they're online" toast is gone. | `mai_an_mac/src/ui/page_together.dart`, `mai_an_mac/src/ui_style.dart` (`.tg-*`) | macOS | n/a (Mac only) |
| C9 | Chat lists show a tick or ⚠ before the last line when the last message was yours (`last_state`). | `chats.dart` (`list`), `mai_an_flutter/lib/together/together_screen.dart`, `page_together.dart` | all | none |
| C10 | Tests: states, writer's time, paging, sending without waiting, refusals, a full inbox. Phone: `chatDay`/`hourMinute`. | `mai_an_core/test/friends_runtime_test.dart`, `mai_an_flutter/test/together_test.dart` | — | — |

Checks run: `mai_an_core` analyze clean, `dart test` 603 pass;
`mai_an_flutter` analyze clean (2 old infos), `together_test` passes;
`mai_an_mac` analyze clean, `dart test` 386 pass. Not yet seen on a Pixel
or on the Companion with a real friend.

Wire compatibility: everything added is optional (`sent_at`, `state`,
`more`, `wait`). Older builds ignore it, and older pages keep working.
