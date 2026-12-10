# just_audio 0.10.6, vendored

Upstream `just_audio` 0.10.6 from pub.dev (example/ and test/ dropped), used
through `dependency_overrides` in `mai_an_flutter/pubspec.yaml`.

On Android, `AudioPlayer.ensurePlayerInitialized` builds its audio sink with
the app's own audio processors. `ExtraAudioProcessors.java` loads
`PunchProcessor` from `packages/maian_native` by class name. When upgrading,
keep the player’s Media3 version aligned with the native plugin’s
`compileOnly` dependency.

On iOS, `AudioPlayer.m` attaches a MediaToolbox processing tap when it queues
a local file. `MaianEqualizer` and `MaianPunch` process the decoded audio.
`JustAudioPlugin.m` handles the Flutter effects channel. Preserve the tap,
the channel, the DSP sources and the MediaToolbox linkage when upgrading.
Run `tool/apple_audio/test.sh` from the Flutter app to check the rendered audio.
