# Removing Qobuz and Deezer

Status: built on `ios/5.3` 2026-12-19 (X1–X4, X6–X10; X5 deferred), all
suites pass; not yet checked on the Pixel or the Mac. Log:
`docs/LOG_5.3_FIXES.md` round 8.

## 1. Why

Mai An should not ship code that breaks a service's terms or gets around
copy protection.

- **Deezer:** `deezer_crypto.dart` decrypts Deezer's protected (Blowfish)
  streams, and `deezer_client.dart` talks to Deezer's private web
  gateway (`www.deezer.com/ajax/gw-light.php`, `media.deezer.com/v1/get_url`).
  Decrypting protected streams gets around a copy-protection measure. That
  is a legal problem of its own (US DMCA §1201, EU InfoSoc art. 6), not
  just a terms one.
- **Qobuz:** `qobuz_client.dart` logs in to Qobuz's private API
  (`www.qobuz.com/api.json/0.2`) with an app ID and secret taken from
  Qobuz's own web player, and downloads full tracks. Qobuz's terms forbid
  both, even with the user's own subscription.
- Both come from the Streamrip port (`streamrip_api.dart`,
  `streamrip_search.dart`).

**What stays:** the local library, Soulseek (an open protocol; what people
share is their own responsibility, as the existing legal notice says),
Friends, Party, the Companion, the server, Jarvis and the DSP features.

## 2. Footprint (counted 2026-12-19)

Files that mention Qobuz, Deezer or Streamrip, tests left out:

| Where | Files | The big ones |
|---|---|---|
| `mai_an_core/lib` | 25 | `sources/deezer_client.dart`, `qobuz_client.dart`, `deezer_crypto.dart`, `streamrip_api.dart`, `streamrip_search.dart` (about 2,700 lines together), `source_config.dart`, `source_metadata.dart`, `downloadable.dart`, `provider_credentials.dart`, `household_logins.dart`, `src/formats.dart` |
| `mai_an_flutter/lib` | 50 | `settings/auth_settings.dart`, `search/new_releases.dart`, `sync/search_rpc.dart`, `sync/settings_rpc.dart`, `metadata/metadata_qobuz.dart`, `metadata/metadata_enrich.dart`, `search/search_sources.dart`, `onboarding/*`, `sync/household_login_bridge.dart`, `downloads/quality_selector.dart`, `search/preview_player.dart`, `assistant/online_search.dart`; `lib/sources/*` re-export core |
| `mai_an_mac` | 22 | `src/mac_online_search_rpc.dart`, `src/ui/page_search.dart`, `src/ui/page_metadata.dart`, `src/server.dart`, `src/download_credentials.dart`, `src/provider_download_runner.dart`, `tool/demo_rpc.dart` |

Features that go with them:

- Qobuz and Deezer in Search: the source switch, results, filters and ⌘K
  on the Mac.
- Downloads from them: quality picker (High / CD / Hi-Res), the "Qobuz /
  Deezer downloads" device targets in Storage, offloading them to the
  Companion, and the download queue's provider jobs.
- 30-second previews of their results (5.2 R2).
- Logins: Account › Qobuz and Deezer sections, Qobuz developer keys, the
  shared household logins (F11), the onboarding steps, and the credential
  vault entries.
- Qobuz metadata lookups in the Metadata workbench and enrichment.
- Jarvis's online search, where it uses them.

## 3. Decisions (2026-12-19)

- **Q1: keep the public Deezer API for now.** No login, no audio, no
  decryption, so the risk is low. Try MusicBrainz for these later. X5 is
  deferred.
- **Q2: remove previews.** Old code can be found in git history if it's ever needed.
- **Q3: on `ios/5.3`, before 5.3.0.**
- **Q4: keep past releases as they are.** Show that we comply instead: the
  README, the CHANGELOG and the 5.3.0 notes say Qobuz and Deezer were
  removed and why.
- **Q5: drop the Streamrip credit.**

## 3b. The questions as asked

- **Q1. Deezer's public API** (`api.deezer.com`, no login, no audio) is
  used for "New From Your Artists" (`new_releases.dart`, together with
  MusicBrainz), artist pictures, artwork and one Mac track lookup.
  Deezer's API terms allow some non-commercial use with credit, but the
  terms change and the line is blurry. **Recommendation:** replace it with
  MusicBrainz (releases), the Cover Art Archive (covers) and Wikidata /
  Wikimedia Commons (artist pictures). That leaves no Deezer at all.
- **Q2. Previews:** with Qobuz and Deezer gone, Search has nothing to
  preview (Soulseek has no previews). **Recommendation:** remove the
  preview player.
- **Q3. Which release:** 5.3.0 hasn't shipped. **Recommendation:** do it on
  `ios/5.3` before 5.3.0, so the next release is the first without them.
  Otherwise it's a branch of its own and a 5.4.0.
- **Q4. Old GitHub releases** (up to 5.2.2) still carry the code in their
  binaries. Options: leave them, or remove the binaries and keep the notes.
  **Recommendation:** remove the APK and Companion binaries from past
  releases once 5.3.0 is out. Git history keeps the code either way;
  rewriting history isn't worth it.
- **Q5. Credits:** About credits "Streamrip — nathom and community". Keep
  it as where the project started, or drop it with the code.

## 4. Stages

Each stage leaves analyze clean and the full test suite passing; tests that
only covered Qobuz and Deezer are deleted with the code.

- **X1. Core.** Delete the five source files and their re-exports in
  `mai_an_flutter/lib/sources/`. Shrink `source_config`, `source_metadata`,
  `downloadable`, `formats` (no quality tiers), `provider_credentials`,
  `household_logins`, `search_palette`, `soulseek/ranked.dart` to Soulseek
  and the library.
- **X2. Phone Search and downloads.** `search_sources`, `search_controller`,
  `search_cards`, `search_rpc`, `preview_player` (Q2), `quality_selector`,
  `download_queue`, `completion_pipeline`, `household_downloads`,
  `download_destinations`, Storage's quality and per-source target rows.
- **X3. Phone settings and onboarding.** Account becomes the Soulseek page
  (drop the Qobuz, Qobuz developer keys and Deezer sections); onboarding
  loses its login steps; `settings_rpc`, `settings_meta`, `settings_search`,
  `app_config`, `config_file` lose the keys. This replaces the held M7.
- **X4. Metadata.** Delete `metadata_qobuz.dart`; `metadata_enrich`,
  `metadata_service` and the workbench use MusicBrainz and the Cover Art
  Archive only.
- **X5. Public Deezer API (Q1), deferred.** New releases from MusicBrainz, covers
  from the Cover Art Archive, artist pictures from Wikidata / Commons;
  `artwork.dart` drops the Qobuz and Deezer hosts.
- **X6. Jarvis.** `online_search`, `agent_tools`, `intent`, `runner`: no
  Qobuz or Deezer tools.
- **X7. Companion.** `mac_online_search_rpc`, Search and Metadata pages,
  Settings, `download_credentials`, `provider_download_runner`, `server`,
  `demo_rpc`, styles.
- **X8. Stored data.** On first start after the update, delete Qobuz and
  Deezer credentials from the vault and `config.toml`, and drop the shared
  household logins for them. Past download history keeps its rows, shown
  as "Downloaded".
- **X9. Docs.** README, About (Q5), CHANGELOG "Removed", and the iOS log
  (`docs/LOG_5.3_FIXES.md` or a log of its own) so Raul can mirror it. The
  iOS line gets it all through shared Dart, but its native Search code
  needs checking.
- **X10. Compliance notice (Q4):** README section and the 5.3.0 release
  notes; past releases stay.

## 5. Checks

- Full `flutter test` in `mai_an_flutter`, the core and the Companion.
- `grep -riE 'qobuz|deezer|streamrip|dzcdn|blowfish'` over the three
  `lib`/`src` folders finds nothing (Q5 aside).
- On the Pixel and the Mac: Search with Soulseek and the library, a
  Soulseek download, the Metadata workbench, New From Your Artists, an
  update from an older build with Qobuz and Deezer logins saved (X8).
