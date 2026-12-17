package com.mitsakopoulos.maianlab.mai_an_lab

import android.content.Context
import android.media.AudioAttributes
import android.os.Build
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * `mai_an/haptics`: plays a haptic pattern (a list of primitives with
 * scale and delay) so each action can feel different. Uses Android's
 * composed primitives where the vibrator has them (Pixel 6+), a short
 * waveform where it only has amplitude control, and answers false
 * otherwise so Dart falls back to the stock taps.
 *
 * Played as touch feedback, so the system's "Vibration & haptics → Touch
 * feedback" switch still silences it.
 */
object HapticsBridge {
    private var vibrator: Vibrator? = null

    fun attach(messenger: BinaryMessenger, app: Context) {
        vibrator = if (Build.VERSION.SDK_INT >= 31) {
            app.getSystemService(VibratorManager::class.java)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            app.getSystemService(Vibrator::class.java)
        }
        MethodChannel(messenger, "mai_an/haptics").setMethodCallHandler { call, result ->
            when (call.method) {
                "play" -> {
                    val raw = call.argument<List<List<Any>>>("steps") ?: emptyList()
                    val strength = (call.argument<Number>("strength")?.toFloat() ?: 1f)
                        .coerceIn(0.05f, 1f)
                    val steps = raw.mapNotNull { s ->
                        val name = s.getOrNull(0) as? String ?: return@mapNotNull null
                        val scale = (s.getOrNull(1) as? Number)?.toFloat() ?: 1f
                        val delay = (s.getOrNull(2) as? Number)?.toInt() ?: 0
                        Step(name, (scale * strength).coerceIn(0f, 1f), delay.coerceIn(0, 1000))
                    }
                    result.success(try { play(steps) } catch (e: Exception) { false })
                }
                else -> result.notImplemented()
            }
        }
    }

    private data class Step(val name: String, val scale: Float, val delay: Int)

    private fun primitive(name: String): Int? = if (Build.VERSION.SDK_INT < 30) null else when (name) {
        "click" -> VibrationEffect.Composition.PRIMITIVE_CLICK
        "tick" -> VibrationEffect.Composition.PRIMITIVE_TICK
        "low_tick" -> if (Build.VERSION.SDK_INT >= 31) VibrationEffect.Composition.PRIMITIVE_LOW_TICK else VibrationEffect.Composition.PRIMITIVE_TICK
        "thud" -> if (Build.VERSION.SDK_INT >= 31) VibrationEffect.Composition.PRIMITIVE_THUD else VibrationEffect.Composition.PRIMITIVE_CLICK
        "spin" -> if (Build.VERSION.SDK_INT >= 31) VibrationEffect.Composition.PRIMITIVE_SPIN else VibrationEffect.Composition.PRIMITIVE_QUICK_RISE
        "quick_rise" -> VibrationEffect.Composition.PRIMITIVE_QUICK_RISE
        "slow_rise" -> VibrationEffect.Composition.PRIMITIVE_SLOW_RISE
        "quick_fall" -> VibrationEffect.Composition.PRIMITIVE_QUICK_FALL
        else -> null
    }

    /** (duration ms, amplitude 1–255) approximating each primitive. */
    private fun pulse(name: String): Pair<Long, Int> = when (name) {
        "low_tick" -> 8L to 60
        "tick" -> 10L to 110
        "click" -> 18L to 200
        "thud" -> 40L to 255
        "spin" -> 70L to 150
        "quick_rise" -> 35L to 190
        "slow_rise" -> 90L to 170
        "quick_fall" -> 30L to 140
        else -> 15L to 160
    }

    private fun play(steps: List<Step>): Boolean {
        if (Build.VERSION.SDK_INT < 26) return false
        val v = vibrator ?: return false
        if (steps.isEmpty() || !v.hasVibrator()) return false
        val effect = composed(v, steps) ?: waveform(v, steps) ?: return false
        if (Build.VERSION.SDK_INT >= 33) {
            v.vibrate(effect, VibrationAttributes.createForUsage(VibrationAttributes.USAGE_TOUCH))
        } else {
            @Suppress("DEPRECATION")
            v.vibrate(
                effect,
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                    .build(),
            )
        }
        return true
    }

    private fun composed(v: Vibrator, steps: List<Step>): VibrationEffect? {
        if (Build.VERSION.SDK_INT < 30) return null
        val ids = steps.map { primitive(it.name) ?: return null }
        if (!v.areAllPrimitivesSupported(*ids.toIntArray())) return null
        val c = VibrationEffect.startComposition()
        steps.forEachIndexed { i, s -> c.addPrimitive(ids[i], s.scale, s.delay) }
        return c.compose()
    }

    private fun waveform(v: Vibrator, steps: List<Step>): VibrationEffect? {
        if (!v.hasAmplitudeControl()) return null
        val timings = mutableListOf<Long>()
        val amps = mutableListOf<Int>()
        for (s in steps) {
            timings += s.delay.toLong(); amps += 0
            val (ms, amp) = pulse(s.name)
            timings += ms; amps += (amp * s.scale).toInt().coerceIn(1, 255)
        }
        return VibrationEffect.createWaveform(timings.toLongArray(), amps.toIntArray(), -1)
    }
}
