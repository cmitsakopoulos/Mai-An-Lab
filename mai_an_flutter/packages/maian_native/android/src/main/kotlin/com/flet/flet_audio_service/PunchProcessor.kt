package com.flet.flet_audio_service

import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.BaseAudioProcessor
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * Punch (experimental): a band-split transient expander, after JamesDSP's
 * compander idea (re-written, no code taken). Each band's short-term level
 * is compared with its own running average; when it rises above it (a
 * kick, a bass note's attack, a drop) the band gets
 * `amount × (rise in dB)` of extra gain, capped at maxBoostDb, and while it
 * is below its average it eases down, so hits stand out without higher
 * peaks. Negative amounts do the opposite (tame attacks).
 *
 * The gains are worked out [PunchProcessor.LOOK_MS] ahead of the sound they
 * are applied to, so the lift is there when the hit is. The output is
 * lowered slowly, by up to headroomDb, when the peaks keep passing the
 * ceiling; a peak limiter catches the rest.
 *
 * Runs inside ExoPlayer's audio sink, before Android's effects: the
 * vendored just_audio (packages/just_audio, ExtraAudioProcessors.java)
 * creates it by class name. Settings live in [Punch.params], swapped
 * whole from Dart at any time and picked up on the next buffer.
 *
 * The Companion's punch_worklet.dart is the same maths: change both.
 */
object Punch {
    class Params(
        val enabled: Boolean = false,
        /** Band edges, Hz, rising. n edges make n + 1 bands. */
        val crossoversHz: FloatArray = floatArrayOf(120f, 500f, 3000f),
        /** dB of extra gain per dB a band rises above its average. */
        val amounts: FloatArray = floatArrayOf(0.6f, 0.3f, 0.1f, 0f),
        /** The short-term level's attack and release. */
        val attackMs: Float = 5f,
        val releaseMs: Float = 60f,
        /** The running average the short-term level is compared with. */
        val memoryMs: Float = 400f,
        val maxBoostDb: Float = 8f,
        /** Averages below this count as this: no boosting out of silence. */
        val floorDb: Float = -50f,
        /** How fast the applied gain follows the computed one. */
        val smoothMs: Float = 3f,
        val outputDb: Float = -1f,
        /** The limiter's ceiling, dBFS, and release. */
        val ceilingDb: Float = -0.3f,
        val limiterReleaseMs: Float = 80f,
        /** The most the output is lowered to make room for the boost. */
        val headroomDb: Float = 3f,
        /** How much a boosted band eases down below its average: 0–1. */
        val ease: Float = 1f,
    )

    /** At most this many bands (CPU stays bounded whatever is sent). */
    const val MAX_BANDS = 8

    /** The longest stretch one meter reading covers. */
    private const val MAX_WINDOW_MS = 500L

    @Volatile var params = Params()

    internal val meter = PunchMeter()

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "punchSet" -> {
                params = fromMap(call.arguments as? Map<*, *> ?: emptyMap<Any, Any>())
                result.success(null)
            }
            "punchMeter" -> {
                val ms = (call.argument<Any>("windowMs") as? Number)?.toLong() ?: 60L
                val r = if (params.enabled) meter.read(ms.coerceIn(5L, MAX_WINDOW_MS) * 1000) else null
                result.success(
                    mapOf(
                        "bands" to (r?.gains ?: emptyList()),
                        "levels" to (r?.levels ?: emptyList()),
                        "averages" to (r?.averages ?: emptyList()),
                        "limiter" to (r?.limiterDb ?: 0.0),
                        "headroom" to (r?.headroomDb ?: 0.0),
                        "active" to (r != null),
                    )
                )
            }
            else -> result.notImplemented()
        }
    }

    /** Settings from Dart, every value forced finite and into a range the
     *  processor is safe with (config.toml can be edited by hand). */
    internal fun fromMap(m: Map<*, *>): Params {
        val d = Params()
        fun f(key: String, def: Float, lo: Float, hi: Float): Float {
            val v = (m[key] as? Number)?.toFloat() ?: return def
            return if (v.isFinite()) v.coerceIn(lo, hi) else def
        }
        fun arr(key: String): FloatArray? {
            val l = m[key] as? List<*> ?: return null
            return FloatArray(l.size) { (l[it] as? Number)?.toFloat() ?: Float.NaN }
        }
        val cross = ArrayList<Float>()
        for (c in (arr("crossoversHz") ?: d.crossoversHz).filter { it.isFinite() }.sorted()) {
            // Edges closer than this to the last one would make an empty band.
            if (c < 20f || c > 20000f || (cross.isNotEmpty() && c < cross.last() * 1.05f)) continue
            if (cross.size < MAX_BANDS - 1) cross.add(c)
        }
        val am = arr("amounts") ?: d.amounts
        return Params(
            enabled = m["enabled"] == true,
            crossoversHz = cross.toFloatArray(),
            amounts = FloatArray(cross.size + 1) {
                val a = if (it < am.size) am[it] else 0f
                if (a.isFinite()) a.coerceIn(-4f, 4f) else 0f
            },
            attackMs = f("attackMs", d.attackMs, 0.05f, 1000f),
            releaseMs = f("releaseMs", d.releaseMs, 1f, 5000f),
            memoryMs = f("memoryMs", d.memoryMs, 10f, 60000f),
            maxBoostDb = f("maxBoostDb", d.maxBoostDb, 0f, 24f),
            floorDb = f("floorDb", d.floorDb, -120f, 0f),
            smoothMs = f("smoothMs", d.smoothMs, 0.1f, 1000f),
            outputDb = f("outputDb", d.outputDb, -24f, 12f),
            ceilingDb = f("ceilingDb", d.ceilingDb, -24f, 0f),
            limiterReleaseMs = f("limiterReleaseMs", d.limiterReleaseMs, 1f, 5000f),
            headroomDb = f("headroomDb", d.headroomDb, 0f, 12f),
            ease = f("ease", d.ease, 0f, 1f),
        )
    }
}

/**
 * Where the player is: which sound the sink takes next and which one is
 * being heard. The sink works up to a second ahead, so without this the
 * meter would move before the music. Told by the vendored just_audio
 * (HeardAudioSink.java, by reflection); times are the renderer's, in µs.
 */
object PunchClock {
    @Volatile internal var queuedUs = Long.MIN_VALUE
        private set
    private var heardUs = Long.MIN_VALUE
    private var movedAt = 0L

    @JvmStatic fun queued(us: Long) { queuedUs = us }

    @JvmStatic @Synchronized fun heard(us: Long) {
        if (us == heardUs) return
        heardUs = us
        movedAt = System.nanoTime()
    }

    /** The moment being heard; null while paused, or when nobody tells. */
    @Synchronized internal fun now(): Long? {
        if (heardUs == Long.MIN_VALUE) return null
        val since = System.nanoTime() - movedAt
        return if (since < 300_000_000L) heardUs + min(since / 1000, 50_000L) else null
    }

    internal val told get() = queuedUs != Long.MIN_VALUE

    /** For tests. */
    @Synchronized internal fun forget() { queuedUs = Long.MIN_VALUE; heardUs = Long.MIN_VALUE }
}

/** The last two seconds or more of what Punch did, by the time it is heard. */
internal class PunchMeter {
    class Reading(
        /** Each band's largest gain (dB) in the window, up or down. */
        val gains: List<Double>,
        /** Each band's level at the end of it, and its running average (dB). */
        val levels: List<Double>,
        val averages: List<Double>,
        /** The most the limiter took (dB, ≤ 0), and the output's lowering. */
        val limiterDb: Double,
        val headroomDb: Double,
    )

    private companion object {
        const val KEPT = 512
        const val B = Punch.MAX_BANDS
        const val WIDTH = 3 * B + 2
    }

    private val times = LongArray(KEPT)
    private val counts = IntArray(KEPT)
    private val values = FloatArray(KEPT * WIDTH)
    private var count = 0
    private var writtenAt = 0L

    @Synchronized fun clear() { count = 0 }

    @Synchronized fun add(
        timeUs: Long, bands: Int, gains: FloatArray, levels: FloatArray, averages: FloatArray,
        limiterDb: Float, headroomDb: Float,
    ) {
        val i = count++ % KEPT
        if (count == 2 * KEPT) count = KEPT // never overflows
        times[i] = timeUs
        counts[i] = bands
        val o = i * WIDTH
        for (b in 0 until bands) {
            values[o + b] = gains[b]
            values[o + B + b] = levels[b]
            values[o + 2 * B + b] = averages[b]
        }
        values[o + 3 * B] = limiterDb
        values[o + 3 * B + 1] = headroomDb
        writtenAt = System.nanoTime()
    }

    /** The [windowUs] up to the moment being heard; null when Punch did
     *  nothing then (paused, off). */
    @Synchronized fun read(windowUs: Long): Reading? {
        if (count == 0) return null
        val now = if (PunchClock.told) PunchClock.now() ?: return null
        else if (System.nanoTime() - writtenAt < 300_000_000L) times[(count - 1) % KEPT]
        else return null
        var last = -1
        var gains = FloatArray(0)
        var limiter = 0f
        for (n in count - 1 downTo max(0, count - KEPT)) {
            val i = n % KEPT
            if (times[i] > now) continue
            if (times[i] <= now - windowUs || (last >= 0 && counts[i] != counts[last])) break
            if (last < 0) {
                last = i
                gains = FloatArray(counts[i])
            }
            for (b in gains.indices) {
                val v = values[i * WIDTH + b]
                if (abs(v) > abs(gains[b])) gains[b] = v
            }
            limiter = min(limiter, values[i * WIDTH + 3 * B])
        }
        if (last < 0) return null
        val o = last * WIDTH
        return Reading(
            gains.map { it.toDouble() },
            gains.indices.map { values[o + B + it].toDouble() },
            gains.indices.map { values[o + 2 * B + it].toDouble() },
            limiter.toDouble(),
            values[o + 3 * B + 1].toDouble(),
        )
    }
}

class PunchProcessor : BaseAudioProcessor() {
    internal companion object {
        /** Frames per gain update (the level maths runs at this rate). */
        const val BLOCK = 32

        /** How far ahead of the sound the levels are read. The first this
         *  long is held back and given out at the end, so what comes out is
         *  as long as what went in and nothing plays late. */
        const val LOOK_MS = 20f

        /** Ramp for the output trim and for switching on and off. */
        const val FADE_MS = 15f

        /** The levels start from this long's mean power after a seek or a
         *  switch-on (longer than a low bass note's cycle); no punch meanwhile. */
        const val PRIME_MS = 50f

        /** The output goes down for headroom this fast, and comes back this
         *  slowly: a level that moved with the music would be heard. */
        const val HEAD_FALL_MS = 300f
        const val HEAD_KEEP_MS = 20000f

        /** Easing starts this far below a band's average (a steady note's
         *  own ripple stays under it) and fades in over this much above the
         *  floor, so quiet music is left as it is. */
        const val EASE_FROM_DB = 1f
        const val EASE_RAMP_DB = 10f

        const val METER_MS = 5f

        /** Levels this small are flushed to 0 (subnormal floats are slow
         *  on some CPUs and a silent stretch decays straight into them). */
        const val TINY = 1e-25

        fun toDb(x: Float) = 20f * log10(max(x, 1e-6f))
        fun toLin(db: Float) = 10f.pow(db / 20f)
    }

    private var rate = 0
    private var channels = 0
    private var float = false

    /** The params the state below was built for; null = bypassing (the
     *  next enabled buffer starts from fresh levels). */
    private var built: Punch.Params? = null
    private var bands = 0

    // Per split: lowpass biquad coefficients (b0, b1, b2, a1, a2). Per
    // channel: for each split k, two cascaded lowpasses' state (4) and k + 1
    // allpasses' (2 each), in the order [splitFrame] uses them.
    private var coef = DoubleArray(0)
    private var state = DoubleArray(0)
    private var perChannel = 0
    /** The splits (Hz) as set, and where they are on their way there. */
    private var cuts = FloatArray(0)
    private var cutNow = FloatArray(0)

    /** The last [look] frames, as they came and split, not yet given out:
     *  [held] of them, the next slot to write at [at]. */
    private var look = 0
    private var held = 0
    private var at = 0
    private var dry = FloatArray(0)
    private var wet = FloatArray(0)

    private var fastPow = FloatArray(0)
    private var slowDb = FloatArray(0)
    private var fastDb = FloatArray(0)
    private var gain = FloatArray(0)
    private var target = FloatArray(0)
    private var meter = FloatArray(0)
    /** Each band's short-term level (dB) summed over the second half of
     *  the first [PRIME_MS]: the average starts there rather than from
     *  silence, so a seek or a switch-on is not a "rise". */
    private var primeSum = FloatArray(0)
    private var primed = false
    private var primeBlocks = 0
    private var limGain = 1f
    private var limMin = 1f
    private var blockPos = 0
    private var meterFrames = 0

    private var aAttack = 0f
    private var aRelease = 0f
    private var aMemory = 0f
    private var aSmooth = 0f
    private var aFade = 0f
    private var aFadeBlock = 0f
    private var aLimRelease = 0f
    private var aHead = 0f
    private var aKeep = 0f
    /** The output trim aimed for (1 while fading out) and applied now. */
    private var outLin = 1f
    private var outCur = 1f
    /** How much of the split sound is in the output: the bands add up to the
     *  song with its phase turned, so switching on and off fades across. */
    private var mix = 0f
    private var ceiling = 1f
    /** The largest peak of this block before the headroom, how far (dB) the
     *  peaks pass the ceiling, and the output's lowering for it. Kept over a
     *  seek, so the level doesn't start over at each one. */
    private var over = 0f
    private var need = 0f
    private var headDb = 0f
    private var head = 1f

    private var frame = FloatArray(0)
    private var split = DoubleArray(0)

    override fun onConfigure(inputAudioFormat: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat {
        val enc = inputAudioFormat.encoding
        if (enc != C.ENCODING_PCM_16BIT && enc != C.ENCODING_PCM_FLOAT) {
            return AudioProcessor.AudioFormat.NOT_SET
        }
        // Taken over in onFlush: the old format's last frames may still be here.
        return inputAudioFormat
    }

    override fun onFlush() {
        // A seek or a new track: levels start over from the next audio.
        rate = inputAudioFormat.sampleRate
        channels = inputAudioFormat.channelCount
        float = inputAudioFormat.encoding == C.ENCODING_PCM_FLOAT
        drop()
        Punch.meter.clear()
    }

    override fun onReset() {
        drop()
        rate = 0
        channels = 0
        need = 0f
        headDb = 0f
        head = 1f
        dry = FloatArray(0)
        wet = FloatArray(0)
    }

    private fun drop() {
        built = null
        held = 0
        at = 0
    }

    override fun queueInput(inputBuffer: ByteBuffer) {
        val size = inputBuffer.remaining()
        if (size == 0) return
        val p = Punch.params
        // Off and faded out (or never on): the audio as it came.
        if (channels <= 0 || rate <= 0 || (!p.enabled && built == null)) {
            val out = replaceOutputBuffer(size)
            out.put(inputBuffer)
            out.flip()
            return
        }
        if (p !== built) build(p)
        // Switched off while running: gains glide back to unity first.
        val fadingOut = !p.enabled

        val bytesPerFrame = (if (float) 4 else 2) * channels
        val frames = size / bytesPerFrame
        val out = replaceOutputBuffer(size + held * bytesPerFrame)
        val nb = bands
        val nc = channels
        val startUs = PunchClock.queuedUs
        for (f in 0 until frames) {
            // The oldest frame leaves its slot to the one coming in.
            val full = held == look
            if (full) load(at)
            for (ch in 0 until nc) {
                var x = if (float) inputBuffer.getFloat() else inputBuffer.getShort() / 32768f
                // NaN, infinities and absurd values from a broken decoder
                // would poison the filters for good.
                if (!(x >= -8f && x <= 8f)) x = 0f
                dry[at * nc + ch] = x
                splitFrame(ch, x.toDouble())
            }
            // Short-term power per band (channels linked).
            for (b in 0 until nb) {
                var pw = 0f
                for (ch in 0 until nc) {
                    val s = split[b * nc + ch].toFloat()
                    wet[(at * nb + b) * nc + ch] = s
                    pw += s * s
                }
                pw /= nc
                val a = if (pw > fastPow[b]) aAttack else aRelease
                fastPow[b] += a * (pw - fastPow[b])
            }
            if (++at == look) at = 0
            if (!full) held++
            if (++blockPos >= BLOCK) {
                blockPos = 0
                updateTargets(p, fadingOut)
                meterFrames += BLOCK
                if (primed && meterFrames >= METER_MS / 1000f * rate) {
                    meterFrames = 0
                    val us = if (startUs == Long.MIN_VALUE) 0L else startUs + (f - held) * 1_000_000L / rate
                    Punch.meter.add(us, nb, meter, fastDb, slowDb, toDb(limMin), headDb)
                    meter.fill(0f)
                    limMin = 1f
                }
            }
            for (b in 0 until nb) gain[b] += aSmooth * (target[b] - gain[b])
            if (full) give(out, fadingOut)
        }
        // Any trailing partial frame passes through untouched.
        while (inputBuffer.hasRemaining()) out.put(inputBuffer.get())

        if (fadingOut && settled()) {
            // Back at unity: from the next buffer on, bit-exact bypass.
            giveHeld(out, fadingOut)
            drop()
            Punch.meter.clear()
        }
        out.flip()
    }

    // The end of the stream: what was held back comes out last. In getOutput,
    // where the output before it is known to be taken.
    override fun getOutput(): ByteBuffer {
        if (super.isEnded() && held > 0) {
            val out = replaceOutputBuffer(held * (if (float) 4 else 2) * channels)
            giveHeld(out, false)
            out.flip()
        }
        return super.getOutput()
    }

    override fun isEnded() = super.isEnded() && held == 0

    private var bandsNow = FloatArray(0)
    private var dryNow = FloatArray(0)

    /** Takes the frame in slot [i] of the look-ahead out, to be given. */
    private fun load(i: Int) {
        val nc = channels
        System.arraycopy(dry, i * nc, dryNow, 0, nc)
        System.arraycopy(wet, i * nc * bands, bandsNow, 0, nc * bands)
    }

    private fun giveHeld(out: ByteBuffer, fadingOut: Boolean) {
        while (held > 0) {
            load((at - held + look) % look)
            held--
            give(out, fadingOut)
        }
    }

    /** The loaded frame with the gains as they are now, into [out]. */
    private fun give(out: ByteBuffer, fadingOut: Boolean) {
        val nc = channels
        outCur += aFade * (outLin - outCur)
        mix += aFade * ((if (fadingOut) 0f else 1f) - mix)
        if (!fadingOut && mix > 0.9999f) mix = 1f
        var peak = 0f
        for (ch in 0 until nc) {
            var y = 0f
            for (b in 0 until bands) y += gain[b] * bandsNow[b * nc + ch]
            y = (mix * y + (1f - mix) * dryNow[ch]) * outCur
            frame[ch] = y
            peak = max(peak, abs(y))
        }
        over = max(over, peak)
        peak *= head
        // Peak limiter: instant attack, smooth release.
        if (peak * limGain <= ceiling) {
            limGain += aLimRelease * (1f - limGain)
            // Float steps this small stall short of 1: land there.
            if (limGain > 0.99995f) limGain = 1f
        }
        if (peak * limGain > ceiling) limGain = ceiling / peak
        limMin = min(limMin, limGain)
        val g = limGain * head
        for (ch in 0 until nc) {
            val y = frame[ch] * g
            if (float) {
                out.putFloat(y)
            } else {
                out.putShort((y * 32768f).toInt().coerceIn(-32768, 32767).toShort())
            }
        }
    }

    /** Within 0.01 dB of the song as it is: the step into bypass is inaudible. */
    private fun settled() = mix < 1e-3f && abs(outCur - 1f) < 1e-3f && limGain > 0.999f && head > 0.999f

    private fun updateTargets(p: Punch.Params, fadingOut: Boolean) {
        // How far the peaks pass the ceiling, held for a long while: the
        // output is lowered by that much (up to headroomDb) so the limiter
        // doesn't have to take the boost back at every hit.
        val past = toDb(over / ceiling)
        over = 0f
        need = if (fadingOut) 0f else min(p.headroomDb, max(past, need * (1f - aKeep)))
        headDb += (if (fadingOut) aFadeBlock else aHead) * (-need - headDb)
        head = toLin(headDb)
        glideCuts()
        for (b in 0 until bands) {
            if (!fastPow[b].isFinite()) {
                // Can't happen with clean input; if it does, start over
                // rather than stay broken.
                fresh()
                return
            }
            if (fastPow[b] < TINY) fastPow[b] = 0f
            fastDb[b] = 10f * log10(fastPow[b] + 1e-12f)
        }
        if (!primed) {
            // Gains stay at unity while the detector settles; the average
            // starts at what it then reads.
            val need = max(2, (PRIME_MS / 1000f * rate / BLOCK).toInt())
            primeBlocks++
            if (primeBlocks > need / 2) for (b in 0 until bands) primeSum[b] += fastDb[b]
            if (primeBlocks < need) return
            for (b in 0 until bands) slowDb[b] = primeSum[b] / (need - need / 2)
            primed = true
        }
        val cap = max(0f, p.maxBoostDb)
        for (b in 0 until bands) {
            slowDb[b] += aMemory * (fastDb[b] - slowDb[b])
            val amount = if (b < p.amounts.size) p.amounts[b] else 0f
            var db = amount * max(0f, fastDb[b] - max(slowDb[b], p.floorDb))
            val under = fastDb[b] - slowDb[b] + EASE_FROM_DB
            if (amount > 0f && under < 0f) {
                val heard = ((slowDb[b] - p.floorDb) / EASE_RAMP_DB).coerceIn(0f, 1f)
                db = max(-cap / 2f, amount * p.ease * heard * under)
            }
            db = if (fadingOut) 0f else db.coerceIn(-cap, cap)
            target[b] = toLin(db)
            if (abs(db) > abs(meter[b])) meter[b] = db
        }
        for (i in state.indices) if (abs(state[i]) < TINY) state[i] = 0.0
    }

    /**
     * One sample of channel [ch] into its bands ([split]). At each split:
     * a Linkwitz-Riley lowpass (two Butterworth biquads, transposed direct
     * form II), and above it what is left of the allpass its two halves add
     * up to. The bands below go through that allpass too, so all bands stay
     * in step: boosting one never cancels its neighbour.
     */
    private fun splitFrame(ch: Int, x: Double) {
        val nc = channels
        val n = bands - 1
        var s = ch * perChannel
        var rest = x
        for (k in 0 until n) {
            val c = k * 5
            val b0 = coef[c]; val b1 = coef[c + 1]; val b2 = coef[c + 2]
            val a1 = coef[c + 3]; val a2 = coef[c + 4]
            val y1 = b0 * rest + state[s]
            state[s] = b1 * rest - a1 * y1 + state[s + 1]
            state[s + 1] = b2 * rest - a2 * y1
            val low = b0 * y1 + state[s + 2]
            state[s + 2] = b1 * y1 - a1 * low + state[s + 3]
            state[s + 3] = b2 * y1 - a2 * low
            s += 4
            for (b in 0..k) {
                val u = if (b == k) rest else split[b * nc + ch]
                val y = a2 * u + state[s]
                state[s] = a1 * u - a1 * y + state[s + 1]
                state[s + 1] = u - a2 * y
                s += 2
                if (b == k) rest = y - low else split[b * nc + ch] = y
            }
            split[k * nc + ch] = low
        }
        split[n * nc + ch] = rest
    }

    /** The splits move to where they were dragged over a few blocks, so the
     *  filters never jump. */
    private fun glideCuts() {
        for (k in cuts.indices) {
            if (cutNow[k] == cuts[k]) continue
            val r = cuts[k] / cutNow[k]
            cutNow[k] = if (abs(r - 1f) < 1e-3f) cuts[k] else cutNow[k] * r.pow(0.05f)
            setCut(k)
        }
    }

    private fun setCut(k: Int) {
        val w0 = 2.0 * PI * cutNow[k] / rate
        val alpha = sin(w0) / (2.0 * 0.7071067811865476)
        val cw = cos(w0)
        val a0 = 1.0 + alpha
        coef[k * 5] = (1.0 - cw) / 2.0 / a0
        coef[k * 5 + 1] = (1.0 - cw) / a0
        coef[k * 5 + 2] = (1.0 - cw) / 2.0 / a0
        coef[k * 5 + 3] = -2.0 * cw / a0
        coef[k * 5 + 4] = (1.0 - alpha) / a0
    }

    /** Levels, filters and gains from scratch, at unity. */
    private fun fresh() {
        val nb = bands
        state = DoubleArray(perChannel * channels)
        fastPow = FloatArray(nb)
        slowDb = FloatArray(nb)
        fastDb = FloatArray(nb)
        primeSum = FloatArray(nb)
        gain = FloatArray(nb) { 1f }
        target = FloatArray(nb) { 1f }
        meter = FloatArray(nb)
        primed = false
        primeBlocks = 0
        limGain = 1f
        limMin = 1f
        outCur = 1f
        mix = 0f
        over = 0f
        blockPos = 0
        meterFrames = 0
        cutNow = cuts.copyOf()
        for (k in cuts.indices) setCut(k)
    }

    private fun build(p: Punch.Params) {
        val nyq = rate / 2f
        cuts = p.crossoversHz.filter { it.isFinite() && it > 10f && it < nyq * 0.9f }
            .take(Punch.MAX_BANDS - 1).toFloatArray()
        val nb = cuts.size + 1
        // Changed settings keep the running levels; a new layout, a format
        // change, a flush or switching on start them over.
        if (nb != bands || built == null) {
            bands = nb
            perChannel = cuts.size * 4 + cuts.size * (cuts.size + 1)
            coef = DoubleArray(cuts.size * 5)
            split = DoubleArray(nb * channels)
            look = max(1, (LOOK_MS / 1000f * rate).roundToInt())
            frame = FloatArray(channels)
            dryNow = FloatArray(channels)
            bandsNow = FloatArray(channels * nb)
            if (dry.size != look * channels) dry = FloatArray(look * channels)
            // A new layout mid-song: the frames held back stay, whole, in
            // the lowest band.
            val was = held
            wet = FloatArray(look * channels * nb)
            for (n in 1..was) {
                val i = (at - n + look) % look
                System.arraycopy(dry, i * channels, wet, i * channels * nb, channels)
            }
            fresh()
        }

        fun coeff(ms: Float, per: Int, minMs: Float): Float {
            val t = if (ms.isFinite()) max(ms, minMs) else minMs
            return (1.0 - exp(-per / (t / 1000.0 * rate))).toFloat()
        }
        aAttack = coeff(p.attackMs, 1, 0.05f)
        aRelease = coeff(p.releaseMs, 1, 0.05f)
        aMemory = coeff(p.memoryMs, BLOCK, 1f)
        aSmooth = coeff(p.smoothMs, 1, 0.05f)
        aFade = coeff(FADE_MS, 1, 1f)
        aFadeBlock = coeff(FADE_MS, BLOCK, 1f)
        aLimRelease = coeff(p.limiterReleaseMs, 1, 0.05f)
        aHead = coeff(HEAD_FALL_MS, BLOCK, 1f)
        aKeep = coeff(HEAD_KEEP_MS, BLOCK, 1f)
        val o = toLin(p.outputDb)
        outLin = if (!p.enabled) 1f else if (o.isFinite()) o.coerceIn(0f, 16f) else 1f
        // Off, full scale is the ceiling: a loud song settles into bypass too.
        val c = toLin(p.ceilingDb)
        ceiling = if (p.enabled && c.isFinite() && c > 0.01f) min(1f, c) else 1f
        built = p
    }
}
