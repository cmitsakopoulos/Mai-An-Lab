# 5.3 — Connection settings and fluidity (2026-12-22, overnight)

The request: simplify the Settings options and the code behind them for the
link to the computer (direct, relay, USB, Wi-Fi). Find edge cases. Make
connecting, keeping a stream alive and keeping the link alive smoother. Remove
settings that don't work, that repeat another one, or that complicate the
model of one synced catalogue with files spread or mirrored across devices.

Built unsupervised, so there are no APK or Companion builds. Tests, analyzers
and `cargo check` only.

## Audit: what each setting in Sync & Remote does

| Setting | What it really does | Verdict |
|---|---|---|
| Companion sync | Turns the link on and off | Keep |
| Find computer / Test Connection | Runs a search now (USB, last address, broadcast, sweep) | Keep |
| More → QR, manual IP, computer's page, unpair | The rarer ways in | Keep |
| **Ask before receiving from the computer** | Off by default. When on, tracks the computer sends wait for a yes in a dialog. Sending them on the computer was already the decision. | **Remove**: they always download on their own (C4) |
| **Heavy jobs away from home** (Ask each time / Always / Only on home network or USB) | One policy for automatic and hand-started big jobs over a relay or mobile data. It overlaps with *Stream songs* (the mobile data rule for playing) and with the fill loop's own rule (copies only on Wi-Fi or the cable). | **Remove**: one fixed rule (C5) |
| Stay reachable, with Turn off after and the battery floor | Works; each control is a real limit | Keep |
| Sync this phone (Mirror / Mirror at lower res / Independent), Quality | The model itself | Keep |
| Stream songs (Off / Wi-Fi / Always) | The one mobile data rule for playing | Keep |
| **Stream from first** (The server / Best copy / a computer) | Picks which device a stream asks first. Pinning a computer under Computers covers the same need, and "the server when it has the song, else the best copy" is right for everyone. | **Remove**: that order becomes fixed (C6) |
| On slow connections | Smaller copy or original over a thin link | Keep (a real quality choice) |
| Keep at most, Clear streamed songs | The stream cache | Keep |
| The 15-minute idle pause | Stops discovery and drops the link after 15 minutes without use. **Bug:** opening the app again didn't wake it. Connection showed "Paused after 15 min idle · tap Find computer to resume" until you tapped. | Fix (C1) |

## Edge cases found in the code

1. **Back from idle stays disconnected.** `handleAppResume` woke a paused
   link only after Disconnect, or while you were controlling the computer.
   After an idle pause you had to tap Find computer. The pause could also
   come with the app open on screen (for example docked, with music paused).
   That dropped the computer's control of the phone.
2. **A stream is tied to the path it started on.** `streamDevices()` bound
   each part's fetch to the `CompanionClient` in use when the stream opened.
   Each client has a fixed host and port. SongStream retries a dropped part
   after 1 s, then after 3 s, but on that same client. So unplugging USB, or
   Wi-Fi giving way to the relay, mid-song failed the stream after about
   4 s, even though the link came back on the new path a few seconds later.
   The 5.1 N2 comment ("asked again, on whatever path it uses now") wasn't
   true for streams.
3. **Tapping a grey song as the app opens says "Not connected".** For the
   first second or two after opening, while the link comes back, `whyNot()`
   refused at once. `whenConnected` existed, but nothing called it. It also
   didn't wake a paused link.

## Changes

- **C1: opening Mai An always reconnects.**
  - The idle pause applies only while the app is in the background. On
    screen, the link stays.
  - Coming back to the app wakes a paused link, and so does
    `whenConnected`.
  - The Connection text says so.
- **C2: streams follow the link.**
  - Each part asks the connected computer's current client. If the link is
    down, it waits up to 20 s for it to come back on any path (USB, Wi-Fi,
    direct, relay) before giving up on that device.
  - If the phone moved to a different computer, that source fails over as
    before.
- **C3: a grey song waits for the link.**
  - When no device is connected yet, opening a stream waits up to 8 s for
    the link before saying why it can't play.
  - Off, or Wi-Fi only on mobile data, still refuses at once.
- **C4: tracks the computer sends always download on their own**, on a
  free path. The dialog remains for a track that keeps failing, and for
  Download on a costly path.
- **C5: one rule for big jobs** (downloads, sends, analysis, copies),
  replacing *Heavy jobs away from home*:
  - jobs that run by themselves wait for a free path (home network, USB,
    or a direct path on Wi-Fi);
  - a job you start yourself over a relay or mobile data says how much it
    moves and asks;
  - playing is *Stream songs* alone, as before.

  This is the old "Only on home network or USB" choice, which matches the
  Q3 decision in PLAN_5.3_HYBRID.md. Old saved values are ignored.
- **C6: Stream from first is gone.** A stream asks the household's server
  first when it has the song, else the best copy. A slow link gives way to
  a fast one. Pin a computer under Computers to prefer it.

On the Mac: the phone's settings page there is drawn from `settings_rpc`.
Removing a row on the phone removes it on the Mac too. The Mac adds no
connection settings of its own here.

## Status

Built 2026-12-22, all of C1–C6, logged in `docs/LOG_5.3_FIXES.md` and
`CHANGELOG.md`. Two more gaps turned up while testing, and both are fixed:

- In the background with nothing keeping the link, probing is off. So a
  song asked for from the notification or a headset button would never
  connect. Someone waiting on `whenConnected` now counts as attending
  until their wait ends.
- A cable plugged in while Mai An was in the background was ignored even
  with no link at all. Now it connects. A working link still stays until
  the app opens.

Waiting on the Pixel: a grey song tapped as the app opens, the cable pulled
mid-song, a Wi-Fi to relay switch mid-song, and a resume after 15 minutes in
the background.
