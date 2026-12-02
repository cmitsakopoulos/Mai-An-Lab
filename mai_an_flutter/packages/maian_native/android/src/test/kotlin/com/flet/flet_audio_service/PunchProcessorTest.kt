package com.flet.flet_audio_service

import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.sin
import kotlin.math.sqrt
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class PunchProcessorTest {
    private val rate = 48000

    @After fun off() { Punch.params = Punch.Params() }

    /** [x] (stereo, same both sides) through a fresh processor, in 4096-frame
     *  buffers like the sink's. */
    private fun run(x: FloatArray): FloatArray {
        val p = PunchProcessor()
        p.configure(AudioProcessor.AudioFormat(rate, 2, C.ENCODING_PCM_16BIT))
        p.flush()
        val out = FloatArray(x.size)
        var o = 0
        var i = 0
        while (i < x.size) {
            val n = minOf(4096, x.size - i)
            val buf = ByteBuffer.allocateDirect(n * 4).order(ByteOrder.nativeOrder())
            for (k in 0 until n) {
                val s = (x[i + k] * 32767f).toInt().toShort()
                buf.putShort(s); buf.putShort(s)
            }
            buf.flip()
            p.queueInput(buf)
            val res = p.output
            while (res.remaining() >= 4) {
                out[o++] = res.short / 32768f
                res.short
            }
            i += n
        }
        return out
    }

    private fun rms(x: FloatArray, from: Int, to: Int): Double {
        var s = 0.0
        for (i in from until to) s += x[i].toDouble() * x[i]
        return sqrt(s / (to - from))
    }

    @Test fun offPassesThroughUntouched() {
        val x = FloatArray(rate) { (0.5 * sin(2 * PI * 80 * it / rate)).toFloat() }
        val y = run(x)
        for (i in x.indices) assertEquals(x[i], y[i], 1.0f / 16000)
    }

    @Test fun zeroAmountsRebuildTheSignal() {
        // The band split sums back exactly: only the output trim changes it.
        Punch.params = Punch.Params(enabled = true, amounts = floatArrayOf(0f, 0f, 0f, 0f), outputDb = 0f)
        val x = FloatArray(rate) {
            (0.3 * sin(2 * PI * 60 * it / rate) + 0.2 * sin(2 * PI * 1500 * it / rate)).toFloat()
        }
        val y = run(x)
        for (i in x.indices) assertEquals(x[i], y[i], 1.0f / 8000)
    }

    @Test fun bassAfterAQuietStretchIsLifted() {
        Punch.params = Punch.Params(enabled = true, outputDb = 0f)
        // 1 s of quiet bass, then 1 s at +12 dB.
        val x = FloatArray(2 * rate) {
            val a = if (it < rate) 0.05 else 0.2
            (a * sin(2 * PI * 60 * it / rate)).toFloat()
        }
        val y = run(x)
        val inRatio = rms(x, rate, rate + 4800) / rms(x, rate - 9600, rate)
        val outRatio = rms(y, rate, rate + 4800) / rms(y, rate - 9600, rate)
        // The step comes out bigger than it went in.
        assertTrue("in $inRatio out $outRatio", outRatio > inRatio * 1.3)
        // Once the memory catches up the lift fades back toward unity.
        val late = rms(y, 2 * rate - 4800, 2 * rate) / rms(x, 2 * rate - 4800, 2 * rate)
        assertTrue("late gain $late", late < 1.15)
    }

    @Test fun neverClips() {
        Punch.params = Punch.Params(enabled = true, amounts = floatArrayOf(1.5f, 1.5f, 1.5f, 1.5f), maxBoostDb = 15f, outputDb = 3f)
        val x = FloatArray(rate) {
            val a = if (it < rate / 2) 0.02 else 0.95
            (a * sin(2 * PI * 70 * it / rate)).toFloat()
        }
        val y = run(x)
        var peak = 0f
        for (v in y) peak = max(peak, abs(v))
        assertTrue("peak $peak", peak <= 0.97f)
    }
}
