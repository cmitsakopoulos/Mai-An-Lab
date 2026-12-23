package com.ryanheise.just_audio;

import android.util.Log;
import androidx.media3.exoplayer.audio.AudioSink;
import androidx.media3.exoplayer.audio.ForwardingAudioSink;
import java.lang.reflect.Method;
import java.nio.ByteBuffer;

/**
 * Mai-An patch: the usual sink, which also tells the app's PunchClock (by
 * class name, as {@link ExtraAudioProcessors} does) which sound it takes and
 * which one is heard. The audio processors run well ahead of the speaker;
 * with this Punch's meter moves with the music.
 */
final class HeardAudioSink extends ForwardingAudioSink {
    private static final String CLOCK = "com.flet.flet_audio_service.PunchClock";

    private final Method queued;
    private final Method heard;

    private HeardAudioSink(AudioSink sink, Method queued, Method heard) {
        super(sink);
        this.queued = queued;
        this.heard = heard;
    }

    /** [sink] with the clock, or as it is when the app has none. */
    static AudioSink wrap(AudioSink sink) {
        try {
            final Class<?> clock = Class.forName(CLOCK);
            return new HeardAudioSink(sink,
                clock.getMethod("queued", long.class), clock.getMethod("heard", long.class));
        } catch (Throwable t) {
            Log.w("HeardAudioSink", CLOCK + " unavailable", t);
            return sink;
        }
    }

    @Override
    public boolean handleBuffer(ByteBuffer buffer, long presentationTimeUs, int accessUnitCount)
            throws InitializationException, WriteException {
        tell(queued, presentationTimeUs);
        return super.handleBuffer(buffer, presentationTimeUs, accessUnitCount);
    }

    @Override
    public long getCurrentPositionUs(boolean sourceEnded) {
        final long us = super.getCurrentPositionUs(sourceEnded);
        if (us != CURRENT_POSITION_NOT_SET) tell(heard, us);
        return us;
    }

    private static void tell(Method method, long us) {
        try {
            method.invoke(null, us);
        } catch (ReflectiveOperationException e) {
            // The meter only: the music goes on.
        }
    }
}
