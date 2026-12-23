# Created by name from the vendored just_audio (ExtraAudioProcessors.java),
# so nothing references it for R8 to see.
-keep class com.flet.flet_audio_service.PunchProcessor { <init>(); }

# Told by name where the player is (HeardAudioSink.java).
-keep class com.flet.flet_audio_service.PunchClock {
    public static void queued(long);
    public static void heard(long);
}
