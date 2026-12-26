// Minimal stand-ins for the media3 and Flutter types PunchProcessor.kt uses,
// so the unmodified file compiles and runs on a plain JVM. BaseAudioProcessor
// follows media3's own (configure/flush/queueEndOfStream/getOutput).
package androidx.media3.common

object C {
    const val ENCODING_PCM_16BIT = 2
    const val ENCODING_PCM_FLOAT = 4
}
