# Handoff: streaming between phone and Mac fails away from home (2026-12-21)

**Status (2026-12-22):** handled. The fixes are `docs/PLAN_5.3_REMOTE.md`
(R1–R10) and `docs/PLAN_5.3_HYBRID.md` (sync modes, Keep, clean up;
H0–H5), logged in `docs/LOG_5.3_FIXES.md`. The user saw streaming work
with both devices on public Wi-Fi. What follows is the
original handoff, kept as history.

## The problem, as the user reports it

Streaming a song between the Pixel 8 and the Mac Companion **never works**
unless both are on a private Wi-Fi network (LAN) or joined by the USB cable.
That holds in both directions:

- Mac playing a song that only the phone holds
- phone playing a song that only the Mac holds

The test setup: the Mac on a public Wi-Fi network, and the phone on that
same Wi-Fi or on mobile data. The goal (docs/PLAN_5.3_REMOTE.md): any
device can stream from any other device in the household, from anywhere.
**Free only:** no paid relay, VPS or Tailscale. iroh with n0's free relays
(~1 Mbit/s) plus hole punching is the transport.

## State of the code

- **Branch:** `ios/5.3`, at `e401fc7`.
- **Uncommitted:** a large set of changes (R1–R10 in
  docs/PLAN_5.3_REMOTE.md, plus the fix below). `git status` lists them.
  Don't commit unless the user asks.
- **Phone build:** 5.3.0+55, which contains the R work but **not** the fix
  below.
- **Companion:** reinstalled with the fix.

## What the logs prove

Two logs on the Mac:

- `~/Library/Logs/MaiAn/companion.log`
- `~/Library/Application Support/MaiAn/link_journal.jsonl`. The phone's own
  events are mirrored into it with an `rseq` field.

Connection timeline:

| Time | Phone network | iroh path |
|---|---|---|
| 21:34–22:06 | same public Wi-Fi as the Mac (Mac LAN 10.188.29.93) | **relay only** (use1-1.relay.n0.iroh.link, ~180 ms). No direct path is ever opened. |
| 22:06:17 → 22:17+ | mobile data (metered) | **direct** at once: phone → 46.193.1.23:48945 (the Mac's public address and the fixed UDP port from R3), ~40 ms. Mac → phone 92.184.136.74:43836. |

So hole punching does work from mobile data. On the shared public Wi-Fi it
never succeeds: probably client isolation, with no hairpin NAT.

Stream attempts in companion.log: only two lines, both while relayed.

```
[22:05:11] Couldn't stream "Cherish the Day": No device could send it (The phone asks first)
[22:05:27] Playing here from the phone
[22:05:27] Couldn't stream "Cherish the Day": No device could send it (The phone asks first)
```

During the direct period (22:06–22:17) there is **no** stream line at all.
Requests the phone makes to the Mac (`/api/...file range`) aren't logged on
the Mac. That gap in visibility is part of the problem; adding logging is
worth doing first.

## Found so far

1. **Fixed, uncommitted:** the Mac swallowed the phone's "Stream from the
   phone?" question.
   - **How it works:** over a costly link (relay or mobile data), the
     phone's `file.range` returns `{needsConfirm: ...}` for the first part.
     The code is in `mai_an_flutter/lib/sync/file_range_rpc.dart`.
   - **The bug:** the queue's fetch-ahead (`keepAhead` / `_keepLoop`) or a
     handover opened the same stream first, via the shared `_opening[key]`.
     The question then went to that caller's closure, and the page got
     `{error}` instead of the prompt.
   - **The fix:** `StreamFailed` now has a `cause` field, kept as
     `SongStream.lastCause` (in `mai_an_core/lib/src/song_stream.dart`).
     The helper `asksFirst()` in `mai_an_mac/src/playback.dart` reads it
     back out.
   - **Test:** "the phone's question reaches the page when the queue opened
     the song first" in `mai_an_mac/test/playback_test.dart`. It fails
     without the fix and passes with it.
   - **Not tested on devices yet.**
2. **Likely cause for phone ← Mac:** the default preset, **Hybrid**,
   streams only on Wi-Fi (`mai_an_flutter/lib/sync/library_preset.dart`;
   `Streamer.whyNot()` in `mai_an_flutter/lib/stream/streamer.dart`).
   - On mobile data, which is exactly when the path is direct, the phone
     refuses with "Streaming is set to Wi-Fi only…".
   - On the public Wi-Fi the path is relayed instead.
   - So no setup is both allowed and fast. This explains "only on private
     Wi-Fi or USB". Not confirmed on the device yet.
3. **Relay speed:** ~1 Mbit/s. FLAC (0.9–1.4 Mbit/s at CD quality) can't
   keep up.
   - Phone ← Mac over a costly link: R7 makes the Mac send AAC 256
     (`fetchConverted`; the first part waits up to 120 s for ffmpeg).
   - Mac ← phone: there is no smaller copy, because the phone can't
     convert.
   - Whether the converted path actually works over the relay is
     **unverified**.

## Done since (2026-12-21, second session)

- **Step 1 below is built (uncommitted).** `StreamWatch`
  (`mai_an_core/lib/src/stream_watch.dart`) reports every stream:
  `stream.start` (song, from, to, route, quality), `stream.first` (ms to
  the first part), `stream.slow` (a part ≥ 4 s, at most once per 30 s),
  `stream.stuck` (nothing in 20 s), `stream.fail` (why), `stream.ask` (the
  phone's costly-link question), `stream.done` (parts, bytes, kbit/s,
  slowest part).
  - Phone: the streamer (refusals in `prepare()`, so a tapped grey song
    counts too; first part; fetch-ahead; mid-song read errors) and
    `FileRangeService` (what the Mac pulls). Into the phone's link
    journal, so mirrored to the Mac.
  - Mac: the player (`MacPlayback._open`, `serveStream`) and
    `/api/v1/file` (phone pulling, incl. `for=` and the AAC conversion
    time). Into `link_journal.jsonl` and `companion.log`.
  - The phone's `stream.*` events are also written to `companion.log` as
    `[Pixel 8] Stream "…" …`, so **one file shows both sides**.
  - Route words: phone `sync.routeWords`, Mac `phoneRouteWords()`
    ("remote, relayed · 180 ms, mobile data", "home Wi-Fi", "cable").
  - Tests: `mai_an_core/test/stream_watch_test.dart`, plus cases in
    `file_range_test.dart`, `streaming_test.dart`, `server_test.dart`.
- **Phone build bumped to 5.3.0+56** (logging + the asks-first fix). The
  Companion is reinstalled with both.
- **Step 3 decided by the user (2026-12-21):** the *Stream songs* setting
  alone decides whether the phone streams on mobile data, whatever the
  preset. Always streams there; Wi-Fi only refuses. Presets keep their
  meaning (a preset tap still sets the setting; Hybrid sets Wi-Fi only).
  - Removed the second gate: a grey song tapped on a costly path no longer
    asks the "Heavy jobs away from home" question (`allowGreyStream`,
    `playCopy` in `grey_actions.dart`). If the setting allows it, it plays.
  - The Wi-Fi-only refusal now says "set Stream songs to Always"; the Off
    one names Settings → Sync & Remote → Stream songs. The Streaming info
    text says the same.
  - Unchanged: the phone *serving* the Mac (`file.range`, `play.send`)
    still asks under "Heavy jobs away from home" unless that says Always.
  - Test: `sync_manager_test.dart`, "a stream follows Stream songs alone".
  - Full phone suite: 1753 pass; only the 6 known transport tests fail.

## What to do next

1. **Make the failure visible.** (Built, see above.)
   - Log every remote stream attempt on both sides: which copy, which
     device, which route, the first-part time, and why it failed. The
     phone side can go into the link journal (it is mirrored to the Mac).
   - Log each phone-initiated range request on the Mac.
2. **Reproduce in the user's setup.**
   - Mac on public Wi-Fi.
   - Phone on the same Wi-Fi (relayed), then on mobile data (direct).
   - Test both directions, with FLAC and with lossy songs.
   - Note what each side shows (prompt, toast, silence).
3. **Decide with the user how the presets should behave when the path is
   direct but metered.** (Decided and built, see above: the Stream songs
   setting decides.)
4. **Check the relayed path end to end.**
   - Phone: `planStream` → `fetchConverted` → Mac's `file.range` with `as`
     → `SongStream`.
   - Check timeouts (20 s per part, 120 s for the first converted part)
     against the relay speed: does a 512 KiB part arrive within 20 s at
     ~1 Mbit/s? It should take ~4–5 s, but check it on the real link.
5. **Check Mac ← phone over the relay** once the prompt shows. It may stall
   on FLAC. Consider whether the Mac should prefer a lossy copy held
   elsewhere, or warn that the song will pause.

## Rules for this work

- **Free only:** no paid relay, VPS or Tailscale.
- **Stay on `ios/5.3`.**
- **Never curl the Companion's port 8945 from localhost:** it creates a
  ghost phone. Use 8946.
- **Builds:**
  - Rebuild `maian_p2p` (`maian_p2p/build.sh --mac`, with rustup on PATH:
    `/opt/homebrew/opt/rustup/bin`) if the Rust code changes.
  - Install the Companion with `mai_an_mac/tool/make_app.sh --install`.
  - The user builds the phone APK through the Companion's builder.
- **Mac parity:** the Mac may do whatever the phone UI can, with the same
  confirmations.
- **Known test failures that aren't regressions:**
  - `mai_an_mac/test/background_upload_interop_test.dart`: this Mac's Swift
    toolchain doesn't match its SDK.
  - 6 tests in `mai_an_flutter/test/companion_transport_test.dart`: they
    already failed before this work.
