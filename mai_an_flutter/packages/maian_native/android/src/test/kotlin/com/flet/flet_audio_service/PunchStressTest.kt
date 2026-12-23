package com.flet.flet_audio_service

import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.sin
import kotlin.random.Random
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Bad settings, odd formats and buffers, races, toggling mid-song. */
class PunchStressTest {
    @After fun off() { Punch.params = Punch.Params() }

    private fun proc(rate: Int, ch: Int, enc: Int = C.ENCODING_PCM_16BIT) = PunchProcessor().also {
        it.configure(AudioProcessor.AudioFormat(rate, ch, enc))
        it.flush()
    }

    /** Interleaved [x] (one value per sample, all channels) through [p] in
     *  buffers of [sizes] frames (cycled); returns what came out. With
     *  [end] the stream ends there, so the look-ahead comes out too. */
    private fun push(
        p: PunchProcessor, x: FloatArray, ch: Int, sizes: IntArray = intArrayOf(4096),
        float: Boolean = false, end: Boolean = true, between: (Int) -> Unit = {},
    ): FloatArray {
        val bps = if (float) 4 else 2
        val frames = x.size / ch
        // Without an end, frames an earlier push left inside come out as well.
        val out = FloatArray(x.size + 8192 * ch)
        var o = 0
        fun take(r: ByteBuffer) {
            while (r.remaining() >= bps) out[o++] = if (float) r.float else r.short / 32768f
        }
        var f = 0
        var k = 0
        while (f < frames) {
            between(f)
            val n = minOf(sizes[k++ % sizes.size], frames - f)
            val buf = ByteBuffer.allocateDirect(n * ch * bps).order(ByteOrder.nativeOrder())
            for (i in f * ch until (f + n) * ch) {
                if (float) buf.putFloat(x[i]) else buf.putShort((x[i] * 32767f).toInt().coerceIn(-32768, 32767).toShort())
            }
            buf.flip()
            p.queueInput(buf)
            take(p.output)
            f += n
        }
        if (end) {
            p.queueEndOfStream()
            while (!p.isEnded) take(p.output)
            assertEquals("every sample comes back", x.size, o)
        }
        return out.copyOf(o)
    }

    private fun music(rate: Int, ch: Int, seconds: Double, seed: Int = 1): FloatArray {
        val rnd = Random(seed)
        val n = (rate * seconds).toInt()
        return FloatArray(n * ch) {
            val t = (it / ch).toDouble() / rate
            // A kick every half second over a bass line and some noise.
            val beat = t % 0.5
            val kick = if (beat < 0.12) 0.6 * sin(2 * PI * 55 * beat) * (1 - beat / 0.12) else 0.0
            (kick + 0.15 * sin(2 * PI * 82 * t) + 0.05 * (rnd.nextDouble() * 2 - 1)).toFloat()
        }
    }

    private fun assertSane(y: FloatArray, ceiling: Float = 1f) {
        for (v in y) {
            assertTrue("non-finite output", v.isFinite())
            assertTrue("peak $v over $ceiling", abs(v) <= ceiling + 1e-3f)
        }
    }

    // ── Settings nobody should send, but a hand-edited config.toml can ──────

    @Test fun hostileSettingsNeitherCrashNorClip() {
        val bad = listOf(
            mapOf("enabled" to true, "maxBoostDb" to -6.0),
            mapOf("enabled" to true, "maxBoostDb" to Double.NaN, "amounts" to listOf(Double.NaN, 1.0)),
            mapOf("enabled" to true, "outputDb" to Double.POSITIVE_INFINITY),
            mapOf("enabled" to true, "outputDb" to 200.0, "ceilingDb" to 50.0),
            mapOf("enabled" to true, "ceilingDb" to Double.NEGATIVE_INFINITY),
            mapOf("enabled" to true, "attackMs" to 0.0, "releaseMs" to -5.0, "memoryMs" to 0.0, "smoothMs" to Double.NaN),
            mapOf("enabled" to true, "crossoversHz" to emptyList<Double>()),
            mapOf("enabled" to true, "crossoversHz" to listOf(-100.0, 0.0, 5.0, 30000.0, Double.NaN)),
            mapOf("enabled" to true, "crossoversHz" to List(40) { 100.0 + it }),
            mapOf("enabled" to true, "crossoversHz" to listOf(500.0, 500.0, 500.0)),
            mapOf("enabled" to true, "amounts" to listOf(1e9, -1e9, 1e9, -1e9), "maxBoostDb" to 1e9),
            mapOf("enabled" to true, "floorDb" to 300.0),
            mapOf("enabled" to true, "amounts" to "not a list", "crossoversHz" to listOf("a", null)),
            mapOf("enabled" to "yes"),
        )
        val x = music(44100, 2, 1.0)
        for (m in bad) {
            Punch.params = Punch.fromMap(m)
            val y = push(proc(44100, 2), x, 2)
            assertSane(y)
        }
    }

    // ── Formats ─────────────────────────────────────────────────────────────

    @Test fun anyRateAndChannelCount() {
        Punch.params = Punch.Params(enabled = true, amounts = floatArrayOf(1f, 1f, 1f, 1f), maxBoostDb = 12f)
        for ((rate, ch) in listOf(8000 to 1, 22050 to 1, 44100 to 2, 48000 to 6, 96000 to 2, 192000 to 8)) {
            val y = push(proc(rate, ch), music(rate, ch, 0.5), ch)
            assertSane(y)
        }
    }

    @Test fun floatInputWithGarbageRecovers() {
        Punch.params = Punch.Params(enabled = true)
        val x = music(48000, 2, 1.0)
        x[1000] = Float.NaN; x[1001] = Float.POSITIVE_INFINITY; x[2000] = 1e30f
        val y = push(proc(48000, 2, C.ENCODING_PCM_FLOAT), x, 2, float = true)
        // The rest of the second still plays.
        val tail = y.copyOfRange(y.size / 2, y.size)
        assertSane(tail)
        assertTrue("silent after garbage", tail.any { abs(it) > 0.05f })
    }

    @Test fun otherEncodingsAreLeftAlone() {
        val p = PunchProcessor()
        p.configure(AudioProcessor.AudioFormat(48000, 2, C.ENCODING_PCM_24BIT))
        assertFalse(p.isActive)
    }

    @Test fun formatChangeMidStream() {
        Punch.params = Punch.Params(enabled = true)
        val p = proc(44100, 2)
        // As the sink does: the old format's last frames come out first.
        push(p, music(44100, 2, 0.5), 2)
        p.configure(AudioProcessor.AudioFormat(22050, 1, C.ENCODING_PCM_16BIT))
        p.flush()
        assertSane(push(p, music(22050, 1, 0.5), 1))
        p.reset()
        p.configure(AudioProcessor.AudioFormat(96000, 6, C.ENCODING_PCM_16BIT))
        p.flush()
        assertSane(push(p, music(96000, 6, 0.3), 6))
    }

    // ── Buffers ─────────────────────────────────────────────────────────────

    @Test fun bufferSizeDoesNotChangeTheSound() {
        Punch.params = Punch.Params(enabled = true)
        val x = music(48000, 2, 1.0)
        val big = push(proc(48000, 2), x, 2, intArrayOf(8192))
        val tiny = push(proc(48000, 2), x, 2, intArrayOf(1, 7, 31, 33, 1000, 2))
        assertArrayEquals(big, tiny, 0f)
    }

    // ── Toggling and live edits while playing ───────────────────────────────

    /** The biggest step between neighbouring samples, a click's signature. */
    private fun maxStep(y: FloatArray, ch: Int, from: Int, to: Int): Float {
        var m = 0f
        for (i in (from + 1) * ch until to * ch) m = max(m, abs(y[i] - y[i - ch]))
        return m
    }

    @Test fun switchingOnAndOffDoesNotClick() {
        val rate = 48000
        // Steady loud bass: the natural step is small, a gain jump stands out.
        val x = FloatArray(rate * 2 * 2) { (0.5 * sin(2 * PI * 50 * (it / 2) / rate)).toFloat() }
        val natural = maxStep(x, 2, 0, rate * 2)
        val loud = Punch.Params(enabled = true, outputDb = -6f, amounts = floatArrayOf(1.5f, 1f, 1f, 1f), maxBoostDb = 12f)
        val y = push(proc(rate, 2), x, 2, intArrayOf(512)) { f ->
            Punch.params = if ((f / (rate / 4)) % 2 == 0) Punch.Params() else loud
        }
        val step = maxStep(y, 2, 0, rate * 2)
        assertTrue("step $step vs natural $natural", step < natural * 1.6f)
    }

    @Test fun turnedOffItEndsUpBitExact() {
        val rate = 48000
        val x = music(rate, 2, 1.0)
        val p = proc(rate, 2)
        Punch.params = Punch.Params(enabled = true)
        val on = push(p, x, 2, end = false)
        Punch.params = Punch.Params()
        val fade = push(p, x, 2, end = false)
        assertEquals("nothing lost, nothing added", 2 * x.size, on.size + fade.size)
        val y = push(p, x, 2)
        val q = FloatArray(x.size) { (x[it] * 32767f).toInt().toShort() / 32768f }
        assertArrayEquals(q, y, 0f)
    }

    @Test fun seekIntoSteadyMusicIsNotARise() {
        // A seek (flush) lands mid-song at the same level: no burst.
        Punch.params = Punch.Params(enabled = true, outputDb = 0f, amounts = floatArrayOf(1f, 1f, 1f, 1f))
        val rate = 48000
        val x = FloatArray(rate * 2) { (0.3 * sin(2 * PI * 60 * (it / 2) / rate)).toFloat() }
        val p = proc(rate, 2)
        push(p, x, 2, end = false)
        p.flush()
        val y = push(p, x, 2)
        var peak = 0f
        for (i in 0 until rate / 10 * 2) peak = max(peak, abs(y[i]))
        assertTrue("peak $peak after the seek (input 0.3)", peak < 0.3f * 1.12f)
    }

    @Test fun settingsHammeredFromAnotherThread() {
        val stop = AtomicBoolean(false)
        val err = AtomicReference<Throwable?>(null)
        val rnd = Random(7)
        val writer = Thread {
            while (!stop.get()) {
                Punch.params = Punch.fromMap(
                    mapOf(
                        "enabled" to rnd.nextBoolean(),
                        "crossoversHz" to List(rnd.nextInt(0, 6)) { rnd.nextDouble(20.0, 20000.0) },
                        "amounts" to List(rnd.nextInt(0, 7)) { rnd.nextDouble(-1.0, 1.5) },
                        "attackMs" to rnd.nextDouble(0.5, 50.0),
                        "memoryMs" to rnd.nextDouble(50.0, 5000.0),
                        "maxBoostDb" to rnd.nextDouble(0.0, 15.0),
                        "outputDb" to rnd.nextDouble(-12.0, 3.0),
                    )
                )
                Punch.meter.read(60_000) // the meter reader
            }
        }
        writer.setUncaughtExceptionHandler { _, e -> err.set(e) }
        writer.start()
        try {
            val p = proc(48000, 2)
            repeat(5) { assertSane(push(p, music(48000, 2, 1.0, seed = it), 2, intArrayOf(256, 4096, 17), end = false)) }
        } finally {
            stop.set(true)
            writer.join()
        }
        err.get()?.let { throw it }
    }

    // ── Long stretches ──────────────────────────────────────────────────────

    @Test fun loudThenLongSilenceThenLoud() {
        Punch.params = Punch.Params(enabled = true)
        val rate = 48000
        val x = music(rate, 2, 30.0)
        // 1 s of music, 28 s of digital silence, 1 s of music.
        for (i in rate * 2 until rate * 2 * 29) x[i] = 0f
        val y = push(proc(rate, 2), x, 2)
        assertSane(y)
        for (i in rate * 2 * 2 until rate * 2 * 28) assertEquals(0f, y[i], 0f)
        assertTrue(y.copyOfRange(rate * 2 * 29, y.size).any { abs(it) > 0.1f })
    }

    @Test fun meterGoesQuietWhenAudioStops() {
        Punch.params = Punch.Params(enabled = true)
        push(proc(48000, 2), music(48000, 2, 0.2), 2)
        assertNotNull(Punch.meter.read(60_000))
        Thread.sleep(600)
        assertNull("meter still claims audio after a pause", Punch.meter.read(60_000))
    }

    @Test fun meterFollowsWhatIsHeard() {
        // A quiet second and then a loud one, queued well before it is heard.
        val rate = 48000
        val x = FloatArray(rate * 2 * 2) {
            val a = if (it / 2 < rate) 0.03 else 0.3
            (a * sin(2 * PI * 60 * (it / 2) / rate)).toFloat()
        }
        Punch.params = Punch.Params(enabled = true)
        try {
            val p = proc(rate, 2)
            push(p, x, 2, intArrayOf(4096)) { f -> PunchClock.queued(5_000_000L + f * 1_000_000L / rate) }
            fun subAt(us: Long): Double {
                PunchClock.heard(us)
                return Punch.meter.read(60_000)!!.gains[0]
            }
            assertTrue("boost before the hit is heard", abs(subAt(5_900_000L)) < 0.5)
            assertTrue("no boost as it is heard", subAt(6_060_000L) > 4)
            Thread.sleep(350)
            assertNull("paused: nothing is heard", Punch.meter.read(60_000))
        } finally {
            PunchClock.forget()
        }
    }

    // ── Speed ───────────────────────────────────────────────────────────────

    @Test fun benchmark() {
        Punch.params = Punch.Params(enabled = true)
        val rate = 48000
        val x = music(rate, 2, 10.0)
        val bufs = (0 until x.size / 2 / 4096).map { b ->
            ByteBuffer.allocateDirect(4096 * 4).order(ByteOrder.nativeOrder()).also { buf ->
                for (i in b * 4096 * 2 until (b + 1) * 4096 * 2) buf.putShort((x[i] * 32767f).toInt().toShort())
                buf.flip()
            }
        }
        val p = proc(rate, 2)
        fun once() { for (b in bufs) { b.rewind(); p.queueInput(b); p.output } }
        repeat(3) { once() } // JIT warm-up
        val t0 = System.nanoTime()
        repeat(5) { once() }
        val sec = (System.nanoTime() - t0) / 1e9 / 5
        val audio = bufs.size * 4096.0 / rate
        println("PUNCH_BENCH: ${"%.1f".format(audio / sec)}x realtime (${"%.2f".format(sec * 1000 / audio)} ms per s of 48k stereo)")
    }
}
