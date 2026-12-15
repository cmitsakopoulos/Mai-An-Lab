# 4.2.0 plan: one search, fewer pages, no accidental IP reveal

Branch: `mac/devices-tabs`. Everything below ships together as 4.2.0. The
version is bumped only when the user says the batch is ready.

Already on the branch: Devices in tabs, refresh on the device cards, and
Most played removed from the Library.

## Decisions (user, 2026-12-03)

- **External search is opt-in, every time.** The search bar searches this
  Mac's library mirror. The magnifying glass on its left opens a menu: Library
  (default), Qobuz, Deezer, Soulseek. Picking an external source changes the
  icon, so it is obvious where a query will go. The choice is never
  restored on its own: a reload, or leaving Search, goes back to Library.
- **A VPN is required for external search**, to avoid revealing the user's IP
  by accident. This covers Qobuz and Deezer search, album and artist lookups,
  previews and downloads requested from the Mac. Soulseek already has its own
  fail-closed VPN gate.
- **New releases are exempt.** They use Deezer's free public API within its
  terms, so they need no VPN.
- **The Mac page is locked down.** It never contacts an outside server
  itself. Covers and previews are fetched by the phone and handed to the Mac.
- **Pages fold:** Metadata into Library, Listening into Home, Transfers into
  Devices (as a tab).
- **Artwork editing** (added later the same day): the tag editor can
  replace or remove a cover, for one track or a whole album. "Find online"
  uses MusicBrainz and Cover Art Archive without a VPN (open projects), and
  Qobuz and Deezer only while the phone's VPN is on.
- **Artist pictures** (later again): opt-in, a Companion setting that is
  off by default (no phone setting or screen changes). When on, the phone
  finds them on Deezer's free API without a VPN, the same exemption as new
  releases.
- **Companion only.** The phone's own Search screens do not change. The phone
  changes only to enforce the VPN gate on requests from the Mac and to fetch
  covers and previews for it.

## Steps

Status (2026-12-03): steps 1 to 6 built and checked in the demo; Mac and
phone tests pass. Not yet tried on the Pixel.

1. **Safety.**
   - Phone: `search.online`, `search.album_tracks`, `search.artist_albums`,
     the new preview fetch, and Qobuz/Deezer downloads refuse when the phone's
     VPN is not up (fail-closed: an unknown network counts as no VPN).
   - Phone: a new `search.vpn` method reports the VPN state. Its presence
     tells the Mac that the phone enforces the gate. A phone without it gets
     no external search from the Mac, only "Update the phone".
   - Phone: `search.image` fetches a new-release cover from an allowed host
     (Deezer's CDN, Cover Art Archive) and returns its bytes.
     `search.preview_audio` fetches at most about 37 s of a preview behind
     the VPN gate and returns the bytes.
   - Mac: a Content-Security-Policy keeps the page to its own origin (plus
     `data:` and `blob:`). Covers go through `/api/ext/cover`, which asks the
     phone and caches the bytes. Previews play from a `blob:` URL.
2. **Search bar.** The source menu sits on the magnifying glass; the icon
   takes the source's look. Library mode searches tracks and links to the
   Library with the filter applied. The Local/Qobuz/Deezer/Soulseek tabs go.
3. **Omni bar.** A search field on Home, and ⌘K from any page, finds
   library tracks, artists, albums, playlists, pages, settings and a few
   actions. It never searches outside; its last row opens Search, where
   the user picks a source.
4. **Fold pages.**
   - Metadata becomes a Library tab.
   - Listening's sections move to Home.
   - Transfers becomes a Devices tab.
   - Old links (`#metadata`, `#listening`, `#transfers`) and number keys
     still lead to the new places.
5. **Artwork.**
   - Phone: `tagFile` can remove covers (FLAC, MP3, M4A). `meta.apply`
     takes `coverRemove`, reports the paths whose cover changed, and makes
     the phone forget its cached covers. `meta.track_tags` reports whether a
     folder has its own cover file. `meta.cover_options` lists MusicBrainz
     release groups with Cover Art Archive images. `search.image` also
     fetches Qobuz covers behind the VPN gate, and refuses images over
     2.5 MB rather than sending them cut off. The cover key now depends on
     the file's size and time, so an edited cover gets a new key.
   - Mac: a cover section in the tag editor (choose, drop, paste, find,
     remove, keep), resized on the Mac with a canvas. There is an artwork-only
     mode for whole albums. `POST /api/covers/forget` and `forgetCovers()`
     refresh the tiles.
6. **Artist pictures.**
   - Phone: `ReleaseFetcher.deezerArtistPicture` (exact name match, Deezer's
     blank picture counts as none). `ArtistPictures` keeps files and an
     index in `artist_art/`; "none" is remembered for 30 days, offline is
     not. `art.artists {names}` uploads into the art store and leaves out
     names it had no time for (20 s budget).
   - Mac: a second `CoverIndex` (`artists.json`, batch 20) behind
     `POST /api/artists`; `artistArt()` in covers.js draws round tiles in
     Home and Search's top artists, ⌘K and online artist results.
   - Opt-in: Mac setting `artist_pictures` (off), `POST /api/artist-pictures`,
     a switch under Discovery & Metadata. While off, `/api/artists` answers
     `{covers:{}, off:true}` without asking the phone.

## Known limits

- A download queued while the VPN was up keeps running if the VPN later
  drops. The phone's download queue has no VPN check of its own, and the
  phone's own screens are out of scope.
- Jarvis's online search runs on the phone, under the phone's own rules.
