# 5.3 Companion stream recovery

A seek can cancel an HTTP range while the source is still sending it.
The Companion flushes each chunk and handles a failed read locally. Before
any bytes are sent the response can become a 503. A partial response stays
short. Preparing the song again reopens an exhausted stream with current
sources and keeps cached bytes.

For a handover the page sends the current fraction of the song. The first
kept stream starts filling near that playhead and then wraps to the start.
This is an estimate for variable bit rates. It uses the existing adaptive
part size and cancellation checks. Other callers of the shared Dart fill
method, including mobile callers, still start at zero.

The page reports loading while a stream is waiting and stops extrapolating
the position. After one automatic retry, a further error leaves that track
selected. Press Play to prepare it again at the saved position or Next to
skip. A seek updates the pending retry. Switching copies or handing back
to the phone uses the saved position even if the browser has reset its
clock. Local files retain their previous skip behavior.

If the connection drops while the player prepares the next song, the
current song keeps playing. The failed request is cleared so that Next
can try again. A failed copy or quality change leaves the current source
and saved position intact. If Play fails after a seek, the loading state
clears and the next attempt starts at the selected time.

The stream, playback, page player and mock audio tests cover these cases.
Real browser media events and audible handover still need separate checks.
