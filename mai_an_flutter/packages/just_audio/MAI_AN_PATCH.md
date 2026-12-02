# just_audio 0.10.6, vendored

Upstream `just_audio` 0.10.6 from pub.dev (example/ and test/ dropped), used
through `dependency_overrides` in `mai_an_flutter/pubspec.yaml`.

One change: `AudioPlayer.ensurePlayerInitialized` builds its audio sink with
the app's own `AudioProcessor`s (`ExtraAudioProcessors.java`, looked up by
class name: `PunchProcessor` in `packages/maian_native`). To upgrade, copy the
new version over this folder and re-apply those two edits; keep the media3
version (`exoplayerVersion` in android/build.gradle.kts) equal to the
`compileOnly` one in `packages/maian_native/android/build.gradle.kts`.
