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
import kotlin.math.sin

/**
 * Punch (experimental): a band-split transient expander, after JamesDSP's
 * compander idea (re-written, no code taken). Each band's short-term level
 * is compared with its own running average; when it rises above it (a
 * kick, a bass note's attack, a drop) the band gets
 * `amount × (rise in dB)` of extra gain, capped at maxBoostDb. Negative
 * amounts do the opposite (tame attacks). A peak limiter at the end keeps
 * the 16-bit output from clipping.
 *
 * Runs inside ExoPlayer's audio sink, before Android's effects: the
 * vendored just_audio (packages/just_audio, ExtraAudioProcessors.java)
 * creates it by class name. Settings live in [Punch.params], swapped
 * whole from Dart at any time and picked up on the next buffer.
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
        val memoryMs: Float = 300f,
        val maxBoostDb: Float = 8f,
        /** Averages below this count as this: no boosting out of silence. */
        val floorDb: Float = -50f,
        /** How fast the applied gain follows the computed one. */
        val smoothMs: Float = 3f,
        val outputDb: Float = -1f,
        /** The limiter's ceiling, dBFS, and release. */
        val ceilingDb: Float = -0.3f,
        val limiterReleaseMs: Float = 80f,
    )

    /** At most this many bands (CPU stays bounded whatever is sent). */
    const val MAX_BANDS = 8

    @Volatile var params = Params()

    /** Each band's current gain (dB) and the limiter's reduction (dB, ≤ 0),
     *  for the Settings meter, and when they were last written (nanoTime).
     *  Written by the audio thread once per buffer. */
    @Volatile var meterDb = FloatArray(0)
    @Volatile var limiterDb = 0f
    @Volatile var meterAt = 0L

    internal val EMPTY = FloatArray(0)

    /** Audio went through Punch in the last 300 ms (not paused, not off). */
    internal fun meterLive() = params.enabled && meterDb.isNotEmpty() &&
        System.nanoTime() - meterAt < 300_000_000L

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "punchSet" -> {
                params = fromMap(call.arguments as? Map<*, *> ?: emptyMap<Any, Any>())
                result.success(null)
            }
            "punchMeter" -> {
                val live = meterLive()
                result.success(
                    mapOf(
                        "bands" to if (live) meterDb.map { it.toDouble() } else emptyList(),
                        "limiter" to if (live) limiterDb.toDouble() else 0.0,
                        "active" to live,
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
        )
    }
}

class PunchProcessor : BaseAudioProcessor() {
    private companion object {
        /** Frames per gain update (the level maths runs at this rate). */
        const val BLOCK = 32

        /** Ramp for the output trim and for switching on and off. */
        const val FADE_MS = 15f

        /** The levels start from this long's mean power after a seek or a
         *  switch-on (longer than a low bass note's cycle); no punch meanwhile. */
        const val PRIME_MS = 50f

        /** Levels this small are flushed to 0 (subnormal floats are slow
         *  on some CPUs and a silent stretch decays straight into them). */
        const val TINY = 1e-25f
    }

    private var rate = 0
    private var channels = 0
    private var float = false

    /** The params the state below was built for; null = bypassing (the
     *  next enabled buffer starts from fresh levels). */
    private var built: Punch.Params? = null
    private var bands = 0

    // Per split: lowpass biquad coefficients (b0, b1, b2, a1, a2), and per
    // split × channel, two cascaded biquads' state (Linkwitz-Riley 4).
    private var coef = FloatArray(0)
    private var state = FloatArray(0)

    private var fastPow = FloatArray(0)
    private var slowDb = FloatArray(0)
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
    private var blockPos = 0

    private var aAttack = 0f
    private var aRelease = 0f
    private var aMemory = 0f
    private var aSmooth = 0f
    private var aFade = 0f
    private var aLimRelease = 0f
    /** The output trim aimed for (1 while fading out) and applied now. */
    private var outLin = 1f
    private var outCur = 1f
    private var ceiling = 1f

    private var frame = FloatArray(0)
    private var split = FloatArray(0)

    override fun onConfigure(inputAudioFormat: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat {
        val enc = inputAudioFormat.encoding
        if (enc != C.ENCODING_PCM_16BIT && enc != C.ENCODING_PCM_FLOAT) {
            return AudioProcessor.AudioFormat.NOT_SET
        }
        rate = inputAudioFormat.sampleRate
        channels = inputAudioFormat.channelCount
        float = enc == C.ENCODING_PCM_FLOAT
        built = null
        return inputAudioFormat
    }

    override fun onFlush() {
        // A seek or a new track: levels start over from the next audio.
        built = null
    }

    override fun onReset() {
        built = null
        rate = 0
        channels = 0
    }

    override fun queueInput(inputBuffer: ByteBuffer) {
        val size = inputBuffer.remaining()
        if (size == 0) return
        val out = replaceOutputBuffer(size)
        val p = Punch.params
        // Off and faded out (or never on): the audio as it came.
        if (channels <= 0 || rate <= 0 || (!p.enabled && built == null)) {
            out.put(inputBuffer)
            out.flip()
            if (!p.enabled) Punch.meterDb = Punch.EMPTY
            return
        }
        if (p !== built) build(p)
        // Switched off while running: gains glide back to unity first.
        val fadingOut = !p.enabled

        val bytesPerSample = if (float) 4 else 2
        val frames = size / (bytesPerSample * channels)
        val nb = bands
        val nc = channels
        for (f in 0 until frames) {
            // Read and split each channel; bands land in split[b * nc + ch].
            for (ch in 0 until nc) {
                var x = if (float) inputBuffer.getFloat() else inputBuffer.getShort() / 32768f
                // NaN, infinities and absurd values from a broken decoder
                // would poison the filters for good.
                if (!(x >= -8f && x <= 8f)) x = 0f
                var rest = x
                for (k in 0 until nb - 1) {
                    val low = lr4(k, ch, rest)
                    split[k * nc + ch] = low
                    rest -= low
                }
                split[(nb - 1) * nc + ch] = rest
            }
            // Short-term power per band (channels linked).
            for (b in 0 until nb) {
                var pw = 0f
                for (ch in 0 until nc) {
                    val s = split[b * nc + ch]
                    pw += s * s
                }
                pw /= nc
                val a = if (pw > fastPow[b]) aAttack else aRelease
                fastPow[b] += a * (pw - fastPow[b])
            }
            if (++blockPos >= BLOCK) {
                blockPos = 0
                updateTargets(p, fadingOut)
            }
            // Gains follow their targets; bands sum back with them.
            for (b in 0 until nb) gain[b] += aSmooth * (target[b] - gain[b])
            outCur += aFade * (outLin - outCur)
            var peak = 0f
            for (ch in 0 until nc) {
                var y = 0f
                for (b in 0 until nb) y += gain[b] * split[b * nc + ch]
                y *= outCur
                frame[ch] = y
                peak = max(peak, abs(y))
            }
            // Peak limiter: instant attack, smooth release.
            if (peak * limGain > ceiling) {
                limGain = ceiling / peak
            } else {
                limGain += aLimRelease * (1f - limGain)
                // Float steps this small stall short of 1: land there.
                if (limGain > 0.99995f) limGain = 1f
            }
            for (ch in 0 until nc) {
                val y = frame[ch] * limGain
                if (float) {
                    out.putFloat(y)
                } else {
                    val s = (y * 32768f).toInt().coerceIn(-32768, 32767)
                    out.putShort(s.toShort())
                }
            }
        }
        // Any trailing partial frame passes through untouched.
        while (inputBuffer.hasRemaining()) out.put(inputBuffer.get())
        out.flip()

        Punch.meterDb = meter.copyOf()
        Punch.limiterDb = 20f * log10(max(limGain, 1e-6f))
        Punch.meterAt = System.nanoTime()
        if (fadingOut && settled()) {
            // Back at unity: from the next buffer on, bit-exact bypass.
            built = null
            Punch.meterDb = Punch.EMPTY
        }
    }

    private fun settled(): Boolean {
        // Within 0.01 dB of unity: the step into bypass is inaudible.
        if (abs(outCur - 1f) > 1e-3f || limGain < 0.999f) return false
        for (b in 0 until bands) if (abs(gain[b] - 1f) > 1e-3f) return false
        return true
    }

    private fun updateTargets(p: Punch.Params, fadingOut: Boolean) {
        if (!primed) {
            // Gains stay at unity while the detector settles; the average
            // starts at what it then reads.
            val need = max(2, (PRIME_MS / 1000f * rate / BLOCK).toInt())
            primeBlocks++
            if (primeBlocks > need / 2) {
                for (b in 0 until bands) primeSum[b] += 10f * log10(fastPow[b] + 1e-12f)
            }
            if (primeBlocks < need) return
            for (b in 0 until bands) slowDb[b] = primeSum[b] / (need - need / 2)
            primed = true
        }
        val cap = max(0f, p.maxBoostDb)
        for (b in 0 until bands) {
            if (!fastPow[b].isFinite()) {
                // Can't happen with clean input; if it does, start over
                // rather than stay broken.
                fresh()
                return
            }
            if (fastPow[b] < TINY) fastPow[b] = 0f
            val fastDb = 10f * log10(fastPow[b] + 1e-12f)
            slowDb[b] += aMemory * (fastDb - slowDb[b])
            val rise = max(0f, fastDb - max(slowDb[b], p.floorDb))
            val amount = if (b < p.amounts.size) p.amounts[b] else 0f
            val db = if (fadingOut) 0f else (amount * rise).coerceIn(-cap, cap)
            target[b] = 10f.pow(db / 20f)
            meter[b] = db
        }
        for (i in state.indices) if (abs(state[i]) < TINY) state[i] = 0f
    }

    /** One Linkwitz-Riley lowpass (two Butterworth biquads, transposed
     *  direct form II) for split [k] on channel [ch]. */
    private fun lr4(k: Int, ch: Int, x: Float): Float {
        val c = k * 5
        val b0 = coef[c]; val b1 = coef[c + 1]; val b2 = coef[c + 2]
        val a1 = coef[c + 3]; val a2 = coef[c + 4]
        val s = (k * channels + ch) * 4
        val y1 = b0 * x + state[s]
        state[s] = b1 * x - a1 * y1 + state[s + 1]
        state[s + 1] = b2 * x - a2 * y1
        val y2 = b0 * y1 + state[s + 2]
        state[s + 2] = b1 * y1 - a1 * y2 + state[s + 3]
        state[s + 3] = b2 * y1 - a2 * y2
        return y2
    }

    /** Levels, filters and gains from scratch, at unity. */
    private fun fresh() {
        val nb = bands
        state = FloatArray((nb - 1) * channels * 4)
        fastPow = FloatArray(nb)
        slowDb = FloatArray(nb)
        primeSum = FloatArray(nb)
        gain = FloatArray(nb) { 1f }
        target = FloatArray(nb) { 1f }
        meter = FloatArray(nb)
        primed = false
        primeBlocks = 0
        limGain = 1f
        outCur = 1f
        blockPos = 0
    }

    private fun build(p: Punch.Params) {
        val nyq = rate / 2f
        val cuts = p.crossoversHz.filter { it.isFinite() && it > 10f && it < nyq * 0.9f }
            .take(Punch.MAX_BANDS - 1)
        val nb = cuts.size + 1
        val reshaped = nb != bands || state.size != cuts.size * channels * 4
        bands = nb
        coef = FloatArray(cuts.size * 5)
        for ((k, fc) in cuts.withIndex()) {
            val w0 = 2.0 * PI * fc / rate
            val alpha = sin(w0) / (2.0 * 0.7071067811865476)
            val cw = cos(w0)
            val a0 = 1.0 + alpha
            coef[k * 5] = ((1.0 - cw) / 2.0 / a0).toFloat()
            coef[k * 5 + 1] = ((1.0 - cw) / a0).toFloat()
            coef[k * 5 + 2] = ((1.0 - cw) / 2.0 / a0).toFloat()
            coef[k * 5 + 3] = (-2.0 * cw / a0).toFloat()
            coef[k * 5 + 4] = ((1.0 - alpha) / a0).toFloat()
        }
        // Changed settings keep the running levels (and the band split sums
        // back exactly whatever the filters' state, so moving a crossover
        // can't click); a new layout, a format change, a flush or switching
        // on start them over.
        if (reshaped || built == null) fresh()
        frame = FloatArray(channels)
        split = FloatArray(nb * channels)

        fun coeff(ms: Float, per: Int, minMs: Float): Float {
            val t = if (ms.isFinite()) max(ms, minMs) else minMs
            return (1.0 - exp(-per / (t / 1000.0 * rate))).toFloat()
        }
        aAttack = coeff(p.attackMs, 1, 0.05f)
        aRelease = coeff(p.releaseMs, 1, 0.05f)
        aMemory = coeff(p.memoryMs, BLOCK, 1f)
        aSmooth = coeff(p.smoothMs, 1, 0.05f)
        aFade = coeff(FADE_MS, 1, 1f)
        aLimRelease = coeff(p.limiterReleaseMs, 1, 0.05f)
        val o = 10f.pow(p.outputDb / 20f)
        outLin = if (!p.enabled) 1f else if (o.isFinite()) o.coerceIn(0f, 16f) else 1f
        val c = 10f.pow(p.ceilingDb / 20f)
        ceiling = if (c.isFinite() && c > 0.01f) min(1f, c) else 1f
        built = p
    }
}
