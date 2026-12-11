package com.flet.flet_audio_service

import android.media.audiofx.DynamicsProcessing
import android.os.Build
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * The player's graphic EQ: Android's DynamicsProcessing (API 28+) on the
 * player's audio session, with any number of EQ bands, in place of the
 * stock Equalizer's five. Dart sends the band layout (each band's upper
 * cutoff, Hz) when it attaches and the gains (dB) as they change.
 *
 * Stages: the pre-EQ, and a limiter at 0 dBFS that only catches what the
 * EQ's boosts push over full scale. The effect is bypassed while every
 * gain is flat, so the EQ off changes nothing.
 */
object EqEffect {
    private const val TAG = "MaianEq"

    private var dp: DynamicsProcessing? = null
    private var cutoffs = FloatArray(0)
    private var gains = FloatArray(0)

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "eqAttach" -> {
                val session = (call.argument<Any>("session") as? Number)?.toInt() ?: 0
                result.success(attach(session, floats(call.argument<Any>("cutoffs"))))
            }
            "eqSetGains" -> {
                setGains(floats(call.argument<Any>("gains")))
                result.success(null)
            }
            // Whether this device has DynamicsProcessing (Android 9+): the
            // player then never builds the stock Equalizer, which only
            // stands in for it below that.
            "eqHasDynamics" ->
                result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.P)
            "eqRelease" -> {
                release()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /** True when the effect is running on [session]; false where the device
     *  can't (below Android 9, or the effect refused), so the caller falls
     *  back to the stock Equalizer. */
    private fun attach(session: Int, bandCutoffs: FloatArray): Boolean {
        release()
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P || session == 0 ||
            bandCutoffs.isEmpty()) return false
        cutoffs = bandCutoffs
        if (gains.size != cutoffs.size) gains = FloatArray(cutoffs.size)
        return try {
            val n = cutoffs.size
            val config = DynamicsProcessing.Config.Builder(
                DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION,
                2,          // channels
                true, n,    // pre-EQ
                false, 0,   // multiband compressor
                false, 0,   // post-EQ
                true,       // limiter
            )
                .setPreferredFrameDuration(20f)
                .setPreEqAllChannelsTo(eq())
                .setLimiterAllChannelsTo(
                    DynamicsProcessing.Limiter(
                        true, true, 0,
                        1f,     // attack, ms
                        60f,    // release, ms
                        10f,    // ratio
                        0f,     // threshold, dBFS
                        0f,     // post gain, dB
                    )
                )
                .build()
            val effect = DynamicsProcessing(0, session, config)
            effect.enabled = !flat()
            dp = effect
            true
        } catch (t: Throwable) {
            Log.w(TAG, "DynamicsProcessing unavailable on session $session", t)
            dp = null
            false
        }
    }

    private fun setGains(g: FloatArray) {
        gains = if (g.size == cutoffs.size || cutoffs.isEmpty()) g else
            FloatArray(cutoffs.size) { if (it < g.size) g[it] else 0f }
        val effect = dp ?: return
        try {
            effect.setPreEqAllChannelsTo(eq())
            effect.enabled = !flat()
        } catch (t: Throwable) {
            Log.w(TAG, "setting EQ gains failed", t)
        }
    }

    private fun release() {
        try {
            dp?.release()
        } catch (t: Throwable) {
            Log.w(TAG, "release failed", t)
        }
        dp = null
    }

    /** A list of numbers from Dart (ints or doubles); anything else, or a
     *  non-finite value, counts as 0. */
    private fun floats(v: Any?): FloatArray {
        val l = v as? List<*> ?: return FloatArray(0)
        return FloatArray(l.size) {
            val f = (l[it] as? Number)?.toFloat() ?: 0f
            if (f.isFinite()) f else 0f
        }
    }

    private fun eq(): DynamicsProcessing.Eq {
        val eq = DynamicsProcessing.Eq(true, true, cutoffs.size)
        for (i in cutoffs.indices) {
            eq.setBand(i, DynamicsProcessing.EqBand(true, cutoffs[i], gains[i]))
        }
        return eq
    }

    private fun flat() = gains.all { kotlin.math.abs(it) < 0.05f }
}
