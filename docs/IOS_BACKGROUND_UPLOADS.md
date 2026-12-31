# iPhone background copies and a personal server

This proposal extends the Companion handoff in [D2.9](archive/PLAN_5.0.md)
and keeps the existing queue prefetch from [M13](PLAN_IOS_5.3.md).
The draft covers the receiver. Its Swift test fixture matches the iPhone
pilot. Using the feature requires a matching phone build. Older receivers
keep using the foreground transfer path.

The Mac player still runs in an open browser tab. A phone with the new
queue commands can hand over its current track and position when the user
chooses the Mac. In the other direction the Mac sends shared song IDs and
waits for the phone to accept the handoff before stopping local playback.
A refused switch leaves the Mac playing. Older phones use the existing
path commands for songs they can identify.

## Two ways to use it

* Choose the Mac in the player. The phone offers up to three local files
  from the selected queue to the Mac's temporary stream cache. Files already
  available there are skipped. The ordinary range reader can use incoming
  blocks even when its original request to the phone is stalled. Cache entries
  remain subject to eviction. This action never adds songs to the Mac library.
* In Hub → Devices & Sync, select a paired computer or server. Use the
  library's **Send to** action on chosen tracks to store them there. The
  phone prepares up to three sends before waiting for receipts. Further
  tracks need the app to run again. The receiver applies its existing
  conversion, duplicate detection and library import rules.

For a personal server, build the matching headless Linux Companion and
follow the [container guide](../mai_an_mac/docker/README.md). Persist both
`/data` and `/music`. Pair the iPhone using the server PIN. On the Mac,
open Settings → Devices & Sync → Add a device and enter the server address
and PIN. Once the song is in the server library and catalogues have synced,
the Mac can fetch it from that peer while the phone is asleep. Select the
Mac again for playback. The server stores files and serves audio ranges.
It has no audio output. Test this with one album before moving a library.

Keep this on a trusted private network. The existing pairing and reservation
requests use LAN HTTP and contain sensitive information. Do not expose the
API, discovery or administration ports to the public internet. Keep separate
households in separate instances, with separate volumes and access controls.
A friend's server requires a separate trust decision. Music is never sent
there automatically. An internet deployment needs authenticated encrypted
transport for every route, revocation and a separate remote access review.

## Transfer contract

A paired phone learns `background_upload: 1` at ping. A foreground POST to
`/api/v1/background/prepare` binds one single-use random ID to a phone,
absolute track path, byte count, metadata and explicit cache or library intent.
A cache copy requires the paired device UID and a matching catalogue row.
Reservations expire after one hour or a receiver restart. There are at most
128 outstanding reservations and a file limit of 256 MiB per native upload.
Larger explicit sends retain the foreground route.

The phone creates a sealed temporary file, then schedules an
[upload from a file](https://developer.apple.com/documentation/foundation/urlsessionuploadtask)
in a background URLSession. The OS upload POST to `/api/v1/background/upload`
contains no bearer token, path or tags. Each 256 KiB record (short last
record allowed) uses ChaCha20-Poly1305 with its 16-byte tag. A per-ticket
key and a separate confirmation value come from HMAC-SHA256 under the
pairing token with distinct labels. The 96-bit nonce encodes the zero-based
record number in big-endian order. The receiver checks pairing again and
returns a receipt only after success. A failed transfer needs a fresh ticket.
A lost receipt may mean a saved copy already exists. Re-sending an unchanged
file uses the ordinary duplicate check.

Only direct private IPv4 endpoints are eligible. Cellular, expensive and
constrained network paths are disabled for the native task. No tunnel,
background socket entitlement, silent playback or AirPlay is needed.
[iOS schedules background work](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/isdiscretionary).
Locking during preparation may delay submission. A force quit, host restart,
network change or insufficient space may interrupt a transfer. Background
delivery does not keep Flutter running, guarantee continuous controls or
guarantee that the rest of an album will arrive before playback catches up.

## Acceptance checks

1. Use three uncached test tracks, with a slow enough link to lock the
   iPhone before the second copy finishes. Record lock and unlock times.
2. Poll authenticated GET `/api/v1/player` on the receiver. Compare
   `keep.background.bytesReceived`, `completed` and `lastReceivedUtc` while
   locked. These process counters cover authenticated cache uploads only.
   Repeated bytes count as traffic. A partial upload never counts as complete.
   Verify progress before unlock and playback into the uncached second track.
3. Check pause, play and a single Next separately. Test the reverse output
   direction too. A moving song clock alone cannot prove file delivery.
4. Send a library copy to the server, verify it there, then play from the
   Mac with the phone unavailable. Check refusal after revocation, duplicate
   sends, cancellation and interrupted transfers. Confirm temporary playback
   never adds an item to the permanent library.
