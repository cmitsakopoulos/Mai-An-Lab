package com.ryanheise.just_audio;

import android.content.Context;
import android.os.Handler;
import androidx.media3.decoder.DecoderInputBuffer;
import androidx.media3.exoplayer.ExoPlaybackException;
import androidx.media3.exoplayer.audio.AudioRendererEventListener;
import androidx.media3.exoplayer.audio.AudioSink;
import androidx.media3.exoplayer.audio.MediaCodecAudioRenderer;
import androidx.media3.exoplayer.mediacodec.MediaCodecAdapter;
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector;

/**
 * Mai An: the usual audio renderer, which also remembers how large the last
 * pieces of the song were before decoding. From those the player can say the
 * bitrate at the moment being heard, whatever the format. Noting a piece is
 * two array writes; nothing is worked out until somebody asks.
 */
final class BitrateRenderer extends MediaCodecAudioRenderer {
    private static final int KEPT = 1024; // at least 20 s: far more than is decoded ahead
    private static final long WINDOW_US = 2_000_000;
    private static final long LEAST_US = 500_000;

    private final long[] times = new long[KEPT];
    private final int[] sizes = new int[KEPT];
    private int count;
    private long heardUs;

    BitrateRenderer(
            Context context,
            MediaCodecAdapter.Factory codecs,
            MediaCodecSelector selector,
            boolean fallback,
            Handler handler,
            AudioRendererEventListener listener,
            AudioSink sink) {
        super(context, codecs, selector, fallback, handler, listener, sink);
    }

    @Override
    protected void onQueueInputBuffer(DecoderInputBuffer buffer) throws ExoPlaybackException {
        super.onQueueInputBuffer(buffer);
        if (buffer.data != null) add(buffer.timeUs, buffer.data.limit());
    }

    @Override
    public void render(long positionUs, long elapsedRealtimeUs) throws ExoPlaybackException {
        heard(positionUs);
        super.render(positionUs, elapsedRealtimeUs);
    }

    @Override
    protected void onPositionReset(long positionUs, boolean joining) throws ExoPlaybackException {
        super.onPositionReset(positionUs, joining);
        forget();
    }

    private synchronized void add(long timeUs, int size) {
        times[count % KEPT] = timeUs;
        sizes[count % KEPT] = size;
        count++;
    }

    private synchronized void heard(long positionUs) {
        heardUs = positionUs;
    }

    private synchronized void forget() {
        count = 0;
    }

    /** Bits per second over the last two seconds heard; 0 when not known yet. */
    synchronized int bitrate() {
        long bytes = 0, end = Long.MIN_VALUE, start = 0;
        for (int i = count - 1; i >= Math.max(0, count - KEPT); i--) {
            final long at = times[i % KEPT];
            if (at > heardUs) continue; // decoded ahead
            if (end == Long.MIN_VALUE) {
                end = at; // the piece being heard: it only says where the others end
                start = at;
                continue;
            }
            if (at > start || at < heardUs - WINDOW_US) break;
            bytes += sizes[i % KEPT];
            start = at;
        }
        return end - start < LEAST_US ? 0 : (int) (bytes * 8_000_000 / (end - start));
    }
}
