# Should a stalled Companion stream resume on its own?

This earlier experiment goes further than [manual retry in #10](https://github.com/cmitsakopoulos/Mai-An-Lab/pull/10). The phone can return while the browser is still waiting on a range, or after the browser has given up. Only the second case would ask the page to start playback again. The change would affect what a listener hears. It needs a decision before any code is enabled.

## While a read is waiting

Keep the HTTP response open only within the existing retry budget. Give each uninterrupted offer of file ranges its own identity. Retire it when the peer withdraws that capability, even if the socket stays open. Check for a replacement before entering a wait, because the new offer may arrive before the old call fails. Stop and unpair must cancel pending reads.

The earlier Dart prototype gated a retry on a fresh offer.

```dart
void rangeReady() {
  final c = _waiting;
  if (_keeping || c == null || keepStatus['state'] != 'waiting') return;
  final phone = _phone(c);
  if (phone == null || phone.session == _attempt) return;
  final run = _keepRun;
  unawaited(_keepLoop(run, _keepRefs, _keepCan, false, resume: streamKey(c)));
}
```

## After a transport error

Remember the playhead only for the active streamed item. Keep the page identity, selection and sequence of the request that failed. The server advertises a new revision when a replacement range is available. A page accepts each revision at most once. This excerpt shows the older page checks before attempting playback.

```js
const r = state.play_recovery, held = recovery;
if (!r || r.page !== app.playerPage || r.revision <= lastWake) return;
lastWake = r.revision;
if (!held || r.seq !== held.seq ||
    held.item !== MP.q[MP.i] || held.selection !== selection ||
    r.ref !== held.item.ref || (held.key && r.key !== held.key) ||
    MP.loading || !audio || !audio.paused || held.item.retryAt == null) return;
```

These excerpts depend on an older server and page protocol. They do not apply directly to the current player.

## Cases to settle before a port

- Offer a new range session before the old request fails, then reverse that order. Both should continue at the missing bytes. Repeating the same offer must not create a retry loop.
- Drop and restore range capability on one socket. A second page, a repeated revision and an older request must all be ignored.
- Pause, stop, seek, skip, unpair or change ownership during the outage. A delayed offer must never undo that action. Check a same-song reselection separately.
- Interrupt a partial cache fill near the end of the track. A valid prefix alone cannot guarantee a playable tail.
- Deny browser autoplay and fail a second time after recovery. The listener should still be able to press Play at the saved point.

The open question is whether automatic restart after a transport failure is worth keeping page and server state in sync. An alternative is to retry only while a read is pending and leave restart to the listener.
