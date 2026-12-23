package com.flet.flet_audio_service

import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.log10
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
        fun take(res: ByteBuffer) {
            while (res.remaining() >= 4) {
                out[o++] = res.short / 32768f
                res.short
            }
        }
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
            take(p.output)
            i += n
        }
        p.queueEndOfStream()
        while (!p.isEnded) take(p.output)
        assertEquals("as long as it went in", x.size, o)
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

    /** Gain (dB) at [hz] once settled, from 1 s on. */
    private fun gainAt(hz: Double, x: FloatArray = tone(hz)): Double {
        val y = run(x)
        return 20 * log10(rms(y, rate, x.size - rate / 4) / rms(x, rate, x.size - rate / 4))
    }

    private fun tone(hz: Double, a: Double = 0.1) =
        FloatArray(2 * rate) { (a * sin(2 * PI * hz * it / rate)).toFloat() }

    @Test fun zeroAmountsKeepEveryFrequency() {
        // The bands add up to the song (its phase turned): only the output
        // trim changes the level.
        Punch.params = Punch.Params(enabled = true, amounts = floatArrayOf(0f, 0f, 0f, 0f), outputDb = 0f)
        for (hz in listOf(40.0, 120.0, 250.0, 500.0, 1500.0, 3000.0, 9000.0)) {
            assertEquals("$hz Hz", 0.0, gainAt(hz), 0.05)
        }
    }

    @Test fun aBoostNeverCutsItsNeighbour() {
        // Only the lowest band lifts. The old split, band = rest − low, took
        // 6 dB off the crossover itself when it gave 6 dB below it.
        Punch.params = Punch.Params(
            enabled = true, amounts = floatArrayOf(1f, 0f, 0f, 0f), outputDb = 0f, memoryMs = 60000f, maxBoostDb = 6f,
        )
        for (hz in listOf(60.0, 90.0, 120.0, 170.0, 250.0)) {
            // Quiet, then 20 dB louder: the average stays behind, so the
            // band sits at its cap.
            val x = FloatArray(3 * rate) {
                ((if (it < rate / 2) 0.01 else 0.1) * sin(2 * PI * hz * it / rate)).toFloat()
            }
            val db = gainAt(hz, x)
            assertTrue("$hz Hz: $db dB", db > -0.1 && db < 6.1)
            if (hz == 120.0) assertEquals("at the split", 3.5, db, 0.4)
        }
    }

    @Test fun theLiftIsThereWhenTheHitIs() {
        Punch.params = Punch.Params(enabled = true, outputDb = 0f)
        val x = FloatArray(2 * rate) {
            ((if (it < rate) 0.02 else 0.3) * sin(2 * PI * 60 * it / rate)).toFloat()
        }
        val y = run(x)
        // The first two cycles of it.
        val db = 20 * log10(rms(y, rate, rate + 1600) / rms(x, rate, rate + 1600))
        assertTrue("first 33 ms got $db dB", db > 5)
    }

    @Test fun aLoudSongIsLoweredNotSquashed() {
        // A kick over a full-scale bed: with headroom the limiter works less.
        val x = FloatArray(6 * rate) {
            val t = (it % (rate / 2)).toDouble() / rate
            val k = 0.75 * exp(-t / 0.12) * sin(2 * PI * 55 * t)
            (k + 0.2 * sin(2 * PI * 440.0 * it / rate)).coerceIn(-0.96, 0.96).toFloat()
        }
        fun contrast(headroom: Float): Double {
            Punch.params = Punch.Params(enabled = true, headroomDb = headroom)
            val y = run(x)
            var hit = 0.0
            var rest = 0.0
            for (beat in 6 until 11) {
                val o = beat * rate / 2
                hit += rms(y, o, o + rate / 12)
                rest += rms(y, o + rate / 3, o + rate / 2 - rate / 40)
            }
            return 20 * log10(hit / rest)
        }
        val without = contrast(0f)
        val with = contrast(3f)
        assertTrue("with $with, without $without", with > without + 0.8)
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
