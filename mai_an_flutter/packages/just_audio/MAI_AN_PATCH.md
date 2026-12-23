# just_audio 0.10.6, vendored

Upstream `just_audio` 0.10.6 from pub.dev (example/ and test/ dropped), used
through `dependency_overrides` in `mai_an_flutter/pubspec.yaml`.

On Android, `AudioPlayer.ensurePlayerInitialized` builds its audio sink with
the app's own audio processors. `ExtraAudioProcessors.java` loads
`PunchProcessor` from `packages/maian_native` by class name. When upgrading,
keep the player’s Media3 version aligned with the native plugin’s
`compileOnly` dependency.
`HeardAudioSink.java` wraps that sink and tells `PunchClock` (same package, by
class name) which sound is queued and which one is heard, so Punch's meter
moves with the music and not up to a second before it.

Also on Android, for lyrics that stay on time:

- `AudioPlayer.correctPosition`, called from `bufferWatcher` (which already runs
  twice a second while playing), sends a new position when the one Dart counts
  on from is more than 40 ms off. Upstream takes it once, as the sound begins.
- `ExactMp3Seeking.java` wraps the extractors factory. For a local MP3 whose first
  frame is "Xing" or "VBRI" it sets `FLAG_ENABLE_INDEX_SEEKING`, because the
  file's own seek table is too coarse. Other files keep the default.

`BitrateRenderer.java` takes the place of Media3's audio renderer and notes the size
of each piece before decoding. `AudioPlayer.currentBitrate()` in Dart asks for the
last two seconds heard. iOS answers null.

On iOS, `AudioPlayer.m` attaches a MediaToolbox processing tap when it queues
a local file. A Companion `song:` entry uses `SongAudioSource` and just_audio's
`http://127.0.0.1:<port>/id/<source-id>` progressive range proxy. For these
items, the ready notification supplies the prepared audio track for the same
tap. Preserve this proxy route and ready callback when updating the plugin.
`MaianEqualizer` and `MaianPunch` process decoded audio on the queue player.
`JustAudioPlugin.m` handles the Flutter effects channel.

Run `tool/apple_audio/test.sh` from the Flutter app for local rendering.
With `FLUTTER_ROOT` set, run `tool/apple_audio/test_stream.sh <booted-simulator-uuid>`
for live playback. The fixture withholds the middle third of the song while
the test measures processed PCM and seeks into the final third.
