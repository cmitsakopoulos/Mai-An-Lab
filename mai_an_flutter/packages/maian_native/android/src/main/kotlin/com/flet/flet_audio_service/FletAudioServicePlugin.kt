package com.flet.flet_audio_service

import android.app.NotificationManager
import android.app.Activity
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.app.ActivityManager
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.os.StatFs
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.media.MediaMetadataRetriever
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.Handler
import android.os.Looper
import android.net.Uri
import android.provider.MediaStore
import android.os.PowerManager
import android.util.Log
import androidx.core.app.ServiceCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.PluginRegistry
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.min

class FletAudioServicePlugin : FlutterPlugin, MethodChannel.MethodCallHandler,
    ActivityAware, PluginRegistry.NewIntentListener, PluginRegistry.ActivityResultListener {

    companion object {
        private const val TAG = "FletAudioServiceDsp"
        private const val CHANNEL = "com.flet.flet_audio_service/decode"
        // Target rate for the analyser. Keeps tempo/timbre features intact while
        // cutting PCM size: 2x vs 44.1k. 22050 Hz is also the librosa default,
        // so any reference checks line up.
        private const val TARGET_SAMPLE_RATE = 22050
        // Decode window. v3 set this to 120 s to match the offload script's
        // canonical window (utils/dsp.py:MAX_SECONDS). On-device decode is
        // no longer the primary feature-extraction path — the laptop
        // offload script owns that — but we keep this constant in sync so
        // any fallback / interactive analyse on-device produces features
        // comparable to offload output.
        private const val MAX_SECONDS = 120
        private const val DECODE_TIMEOUT_US = 10_000L

        private var pluginInstance: FletAudioServicePlugin? = null
        val dismissedJobs: MutableSet<String> = java.util.Collections.synchronizedSet(mutableSetOf<String>())

        fun handleNotificationAction(job: String, action: String) {
            pluginInstance?.let { plugin ->
                plugin.mainHandler.post {
                    plugin.channel?.invokeMethod("notificationAction", mapOf(
                        "job" to job,
                        "action" to action
                    ))
                }
            }
        }

        private const val REPLIES_PREFS = "maian_friend_replies"

        /**
         * A Reply typed on a friend's message notification (T5). Straight
         * to Dart when it runs; otherwise kept on disk until Dart asks
         * ([takePendingReplies]), so a reply is never lost to a cold start.
         */
        fun friendReply(context: Context, identity: String, text: String) {
            val plugin = pluginInstance
            if (plugin?.channel != null) {
                plugin.mainHandler.post {
                    plugin.channel?.invokeMethod("notificationAction", mapOf(
                        "job" to "friend_reply",
                        "action" to "$identity\n$text"
                    ))
                }
                return
            }
            val prefs = context.getSharedPreferences(REPLIES_PREFS, Context.MODE_PRIVATE)
            val list = org.json.JSONArray(prefs.getString("pending", "[]"))
            list.put("$identity\n$text")
            prefs.edit().putString("pending", list.toString()).apply()
        }

        fun handleNotificationDismissed(job: String) {
            dismissedJobs.add(job)
        }

        // Extra set by ProgressNotifications on the tap intent.
        const val EXTRA_NAVIGATE_TO = "navigate_to"
        // A notification tap whose target hasn't reached Dart yet (cold start:
        // the activity intent arrives before Dart sets its channel handler).
        // Dart drains it with takePendingNavigate once its handler is up.
        @Volatile var pendingNavigate: String? = null
    }

    private var activityBinding: ActivityPluginBinding? = null

    private var channel: MethodChannel? = null
    private var appContext: Context? = null
    // Single-thread executor: MediaCodec instances are not thread-safe and we
    // don't want concurrent decodes thrashing the device's hardware decoder.
    private val executor = Executors.newSingleThreadExecutor()
    // Artwork gets its own worker so a track change never waits behind a
    // multi-second PCM decode during library analysis.
    private val artExecutor = Executors.newSingleThreadExecutor()
    // MethodChannel.Result callbacks MUST be invoked on the main thread.
    // Replying from the decode worker silently drops the reply on some
    // Flutter/Android combos: the Dart side then sees `null`, emits a
    // decode_complete event without `ok`, and Python surfaces it as
    // "decode failed" even though the Kotlin decode ran to EOS cleanly.
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        pluginInstance = this
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL)
        channel?.setMethodCallHandler(this)
        SoulseekBridge.attach(binding.applicationContext, this) { method, args ->
            mainHandler.post { channel?.invokeMethod(method, args) }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        if (pluginInstance === this) pluginInstance = null
        SoulseekBridge.detach(this)
        channel?.setMethodCallHandler(null)
        channel = null
        appContext = null
    }

    // ── Notification tap → in-app navigation ─────────────────────────────

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addOnNewIntentListener(this)
        binding.addActivityResultListener(this)
        consumeNavigateExtra(binding.activity.intent)
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivity() {
        activityBinding?.removeOnNewIntentListener(this)
        activityBinding?.removeActivityResultListener(this)
        activityBinding = null
    }

    // singleTop activity: a tap while running arrives here, not as a relaunch.
    override fun onNewIntent(intent: Intent): Boolean {
        consumeNavigateExtra(intent)
        return false
    }

    private fun consumeNavigateExtra(intent: Intent?) {
        if (intent == null) return
        val target = intent.getStringExtra(EXTRA_NAVIGATE_TO) ?: return
        // Strip it so a re-attach (rotation) doesn't navigate again.
        intent.removeExtra(EXTRA_NAVIGATE_TO)
        // Reopened from Recents after the process died: Android hands back the
        // ORIGINAL tap intent (the removeExtra above lived only in the dead
        // process), so this is an old tap, not a new one.
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        pendingNavigate = target
        mainHandler.post {
            channel?.invokeMethod(
                "notificationAction",
                mapOf("job" to "navigate", "action" to target),
                object : MethodChannel.Result {
                    // Dart got it: nothing left to replay.
                    override fun success(r: Any?) { if (pendingNavigate == target) pendingNavigate = null }
                    override fun error(code: String, msg: String?, details: Any?) {}
                    override fun notImplemented() {}
                },
            )
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "takePendingNavigate") {
            val target = pendingNavigate
            pendingNavigate = null
            result.success(target)
            return
        }
        if (call.method == "takePendingReplies") {
            val ctx = appContext
            if (ctx == null) {
                result.success(emptyList<String>())
                return
            }
            val prefs = ctx.getSharedPreferences(REPLIES_PREFS, Context.MODE_PRIVATE)
            val list = org.json.JSONArray(prefs.getString("pending", "[]"))
            prefs.edit().remove("pending").apply()
            result.success((0 until list.length()).map { list.getString(it) })
            return
        }
        if (call.method == "decodePcm") {
            val path = call.argument<String>("path")
            if (path.isNullOrEmpty()) {
                result.error("BAD_ARGS", "missing 'path'", null)
                return
            }
            executor.submit {
                try {
                    val out = decodePcm(path)
                    mainHandler.post { result.success(out) }
                } catch (t: Throwable) {
                    Log.e(TAG, "decodePcm failed for $path", t)
                    mainHandler.post {
                        result.error("DECODE_FAILED", t.message ?: "unknown", null)
                    }
                }
            }
        } else if (call.method == "showProgressNotification") {
            val job = call.argument<String>("job") ?: "library"
            val title = call.argument<String>("title") ?: ""
            val content = call.argument<String>("content") ?: ""
            val progress = call.argument<Int>("progress") ?: 0
            val total = call.argument<Int>("total") ?: 0
            val done = call.argument<Boolean>("done") ?: false
            val cancellable = call.argument<Boolean>("cancellable") ?: true
            val actionLabel = call.argument<String>("actionLabel")
            val actionTarget = call.argument<String>("actionTarget")
            val look = (call.argument<Map<String, Any?>>("look")) ?: emptyMap()

            showProgressNotification(job, title, content, progress, total, done, cancellable,
                actionLabel, actionTarget, look)
            result.success(null)
        } else if (call.method == "showAlertNotification") {
            showAlertNotification(
                key = call.argument<String>("key") ?: "alert",
                icon = call.argument<String>("icon") ?: "",
                title = call.argument<String>("title") ?: "",
                content = call.argument<String>("content") ?: "",
                navigateTo = call.argument<String>("navigateTo") ?: "",
                actionLabel = call.argument<String>("actionLabel"),
                actionTarget = call.argument<String>("actionTarget"),
                urgent = call.argument<Boolean>("urgent") ?: false,
                channel = call.argument<String>("channel") ?: "",
                timeoutMs = (call.argument<Number>("timeoutMs") ?: 0).toLong(),
                replyTo = call.argument<String>("replyTo"),
            )
            result.success(null)
        } else if (call.method == "cancelAlertNotification") {
            val context = appContext
            if (context != null) {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                nm.cancel(alertIdFor(call.argument<String>("key") ?: "alert"))
            }
            result.success(null)
        } else if (call.method.startsWith("eq")) {
            EqEffect.handle(call, result)
        } else if (call.method.startsWith("punch")) {
            Punch.handle(call, result)
        } else if (call.method.startsWith("soulseekEngine") &&
            call.method != "soulseekEngineIdentity") {
            // The binder link to the engine APK.
            SoulseekEngineLink.handle(call, result)
        } else if (call.method.startsWith("soulseek") ||
            call.method == "openNotificationSettings") {
            when (call.method) {
                "soulseekNetworkStatus" -> result.success(SoulseekBridge.networkStatus())
                "soulseekWatchNetwork" -> {
                    SoulseekBridge.watch(call.argument<Boolean>("on") ?: false)
                    result.success(null)
                }
                "soulseekNotificationHealth" -> result.success(SoulseekBridge.notificationHealth())
                "soulseekShowStatus" -> {
                    SoulseekBridge.showStatus(
                        call.argument<String>("title") ?: "",
                        call.argument<String>("content") ?: "")
                    result.success(null)
                }
                "soulseekEngineIdentity" -> result.success(SoulseekBridge.engineIdentity())
                "soulseekClearStatus" -> {
                    SoulseekBridge.clearStatus()
                    result.success(null)
                }
                "soulseekAlert" -> {
                    SoulseekBridge.alert(
                        call.argument<String>("title") ?: "",
                        call.argument<String>("content") ?: "")
                    result.success(null)
                }
                "openNotificationSettings" -> {
                    SoulseekBridge.openNotificationSettings()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } else if (call.method == "notificationBlocks") {
            val ctx = appContext
            result.success(if (ctx == null) null else ProgressNotifications.blocks(ctx))
        } else if (call.method == "deviceHealth") {
            result.success(deviceHealth())
        } else if (call.method == "releasePlaybackService") {
            result.success(releasePlaybackService())
        } else if (call.method == "resolveArtwork") {
            val audioPath = call.argument<String>("path") ?: ""
            val sidecar = call.argument<String>("sidecar")
            val key = call.argument<String>("key") ?: audioPath
            artExecutor.submit {
                val out = try {
                    resolveArtwork(audioPath, sidecar, key)
                } catch (t: Throwable) {
                    Log.w(TAG, "resolveArtwork failed for $audioPath", t)
                    null
                }
                mainHandler.post { result.success(out) }
            }
        } else if (call.method == "smallCover") {
            val audioPath = call.argument<String>("path") ?: ""
            val sidecar = call.argument<String>("sidecar")
            val maxPx = call.argument<Int>("maxPx") ?: 250
            val maxBytes = call.argument<Int>("maxBytes") ?: 40000
            artExecutor.submit {
                val out = try {
                    smallCover(audioPath, sidecar, maxPx, maxBytes)
                } catch (t: Throwable) {
                    Log.w(TAG, "smallCover failed for $audioPath", t)
                    null
                }
                mainHandler.post { result.success(out) }
            }
        } else if (call.method == "pickPicture") {
            pickPicture(
                call.argument<Int>("maxPx") ?: 500, call.argument<Int>("maxBytes") ?: 40000, result)
        } else {
            result.notImplemented()
        }
    }

    // ── A picture of the user's own ───────────────────────────────────────

    private class PicturePick(val maxPx: Int, val maxBytes: Int, val result: MethodChannel.Result)

    private var picking: PicturePick? = null
    private val pickRequest = 0x5061

    /**
     * Opens the phone's photo picker, which needs no permission. Answers the
     * chosen picture as a square JPEG of at most [maxPx] and [maxBytes], or
     * null when none was chosen.
     */
    private fun pickPicture(maxPx: Int, maxBytes: Int, result: MethodChannel.Result) {
        val activity = activityBinding?.activity
        if (activity == null || picking != null) {
            result.success(null)
            return
        }
        val files = Intent(Intent.ACTION_GET_CONTENT)
            .addCategory(Intent.CATEGORY_OPENABLE).setType("image/*")
        val photos =
            if (Build.VERSION.SDK_INT >= 33) Intent(MediaStore.ACTION_PICK_IMAGES) else files
        picking = PicturePick(maxPx, maxBytes, result)
        for (intent in listOf(photos, files)) {
            try {
                activity.startActivityForResult(intent, pickRequest)
                return
            } catch (e: Exception) {
                Log.w(TAG, "no picker for ${intent.action}", e)
            }
        }
        picking = null
        result.error("no_picker", "No app here can pick a picture.", null)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != pickRequest) return false
        val pick = picking ?: return true
        picking = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            pick.result.success(null)
            return true
        }
        artExecutor.submit {
            val out = try {
                squarePicture(uri, pick.maxPx, pick.maxBytes)
            } catch (t: Throwable) {
                Log.w(TAG, "can't read the picked picture", t)
                null
            }
            mainHandler.post {
                if (out != null) pick.result.success(out)
                else pick.result.error("unreadable", "This picture can’t be read.", null)
            }
        }
        return true
    }

    /** The middle square of the picture at [uri], the right way up. */
    private fun squarePicture(uri: Uri, maxPx: Int, maxBytes: Int): ByteArray? {
        val resolver = appContext?.contentResolver ?: return null
        val bytes = resolver.openInputStream(uri)?.use { it.readBytes() } ?: return null
        val turn = if (Build.VERSION.SDK_INT < 24) 0f else try {
            when (ExifInterface(bytes.inputStream()).getAttributeInt(
                ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                else -> 0f
            }
        } catch (e: Exception) {
            0f // not a JPEG
        }
        val bmp = decodeScaled(bytes, null, maxPx * 3) ?: return null
        // A picture with a lot in it needs more bytes: smaller, then coarser.
        for (px in intArrayOf(maxPx, maxPx * 4 / 5, maxPx * 3 / 5, maxPx / 2)) {
            val side = min(bmp.width, bmp.height)
            val to = min(px, side)
            val fit = Matrix().apply {
                postScale(to.toFloat() / side, to.toFloat() / side)
                postRotate(turn)
            }
            val square = Bitmap.createBitmap(
                bmp, (bmp.width - side) / 2, (bmp.height - side) / 2, side, side, fit, true)
            for (quality in intArrayOf(88, 80, 70)) {
                val out = ByteArrayOutputStream()
                square.compress(Bitmap.CompressFormat.JPEG, quality, out)
                if (out.size() <= maxBytes) return out.toByteArray()
            }
        }
        return null
    }

    /**
     * Decodes the audio at [srcPath] to mono 16-bit little-endian PCM, written
     * raw (header-less) to a file in the app cache. Returns a map with the
     * output path, sample rate, and sample count.
     *
     * Resampling is a plain linear interpolation. That's good enough for the
     * analysis features we extract (RMS, spectral centroid, onset autocorr,
     * MFCC mean); none of them are sensitive to the small aliasing artefacts
     * a non-anti-aliased decimator introduces. If we ever add pitch detection
     * we should switch to a proper polyphase filter.
     */
    private fun decodePcm(srcPath: String): Map<String, Any> {
        val cacheDir = appContext?.cacheDir
            ?: throw IllegalStateException("no cache dir")
        val pcmDir = File(cacheDir, "dsp_pcm").apply { mkdirs() }
        // Use a stable filename derived from the input so repeated calls for
        // the same track overwrite cleanly and the Python side can locate it
        // without round-tripping the path.
        val outFile = File(pcmDir, "${srcPath.hashCode().toUInt()}.pcm")

        val extractor = MediaExtractor()
        extractor.setDataSource(srcPath)

        val (trackIndex, format) = selectAudioTrack(extractor)
            ?: throw IllegalStateException("no audio track in $srcPath")
        extractor.selectTrack(trackIndex)

        val mime = format.getString(MediaFormat.KEY_MIME)
            ?: throw IllegalStateException("track has no mime")
        val srcSampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        val srcChannels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        val durationUs = if (format.containsKey(MediaFormat.KEY_DURATION))
            format.getLong(MediaFormat.KEY_DURATION) else 0L

        Log.d(TAG, "decodePcm: $srcPath ($mime, ${srcSampleRate}Hz, $srcChannels ch, ${durationUs/1_000_000}s)")

        // Force 16-bit PCM output.
        format.setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT)

        // Seek to the middle minus MAX_SECONDS/2, clamped to 0. Picking the
        // middle skips intros/outros that are often silent or atypical.
        val maxUs = MAX_SECONDS * 1_000_000L
        val startUs = if (durationUs > maxUs)
            (durationUs - maxUs) / 2 else 0L
        val endUs = if (durationUs > maxUs) startUs + maxUs else Long.MAX_VALUE
        if (startUs > 0) {
            Log.d(TAG, "decodePcm: seeking to ${startUs/1_000_000}s")
            extractor.seekTo(startUs, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
        }

        // MediaCodec creation can transiently fail when the foreground
        // player still holds a hardware codec instance; Android logs
        // `Failed to query component interface for required system
        // resources: 6`. Retry with a small back-off so a brief overlap
        // doesn't kill the whole DSP run. Python pauses playback before
        // calling us, but the framework needs a beat to actually free
        // the slot, and on some devices the second/third decode in a
        // batch hits the same window even after the first succeeded.
        val codec = run {
            var lastErr: Throwable? = null
            for (attempt in 0 until 4) {
                try {
                    val c = MediaCodec.createDecoderByType(mime)
                    try {
                        c.configure(format, null, null, 0)
                        c.start()
                        Log.d(TAG, "decodePcm: codec started on attempt $attempt")
                        return@run c
                    } catch (t: Throwable) {
                        try { c.release() } catch (_: Throwable) {}
                        throw t
                    }
                } catch (t: Throwable) {
                    lastErr = t
                    Log.w(TAG, "decodePcm: codec init attempt $attempt failed: ${t.message}")
                    if (attempt < 3) {
                        // 250 ms, 500 ms, 1000 ms back-off.
                        Thread.sleep(250L * (1L shl attempt))
                    }
                }
            }
            throw IllegalStateException(
                "MediaCodec unavailable after retries: ${lastErr?.message}",
                lastErr,
            )
        }

        val raf = RandomAccessFile(outFile, "rw")
        raf.setLength(0)
        val outChannel = raf.channel

        // Resample state. We work in the source-rate timeline:
        //   srcIndex   = number of mono source-rate samples consumed (1-indexed
        //                after each iteration: lastSample is at srcIndex,
        //                prevSample is at srcIndex - 1).
        //   nextOutAt  = position (in source-rate units) where the next output
        //                sample should land. Each emitted output advances this
        //                by `ratio`. Doubles give us sub-sample precision and
        //                no drift over the ~1.3M-sample window we cap at.
        val ratio = srcSampleRate.toDouble() / TARGET_SAMPLE_RATE.toDouble()
        var srcIndex = 0L
        var nextOutAt = 0.0
        var lastSample: Short = 0  // sample at srcIndex
        var prevSample: Short = 0  // sample at srcIndex - 1
        // Output buffer batched to disk in 256KB chunks for better I/O performance.
        // Use Direct buffer for zero-copy file I/O writes.
        val outBuf = ByteBuffer.allocateDirect(256 * 1024).order(ByteOrder.LITTLE_ENDIAN)
        var totalOutSamples = 0L

        // Reusable array to hold decoded shorts, avoiding allocations in the hot loop
        var tempShortArray = ShortArray(0)

        val info = MediaCodec.BufferInfo()
        var inputDone = false
        var outputDone = false
        var lastProgressLogUs = startUs
        var lastDataActivityMs = System.currentTimeMillis()

        try {
            while (!outputDone) {
                var activity = false
                if (!inputDone) {
                    val inIdx = codec.dequeueInputBuffer(DECODE_TIMEOUT_US)
                    if (inIdx >= 0) {
                        activity = true
                        val inBuf = codec.getInputBuffer(inIdx)!!
                        val sampleSize = extractor.readSampleData(inBuf, 0)
                        val sampleTime = extractor.sampleTime
                        if (sampleSize < 0 || sampleTime > endUs) {
                            codec.queueInputBuffer(
                                inIdx, 0, 0, 0,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM
                            )
                            inputDone = true
                        } else {
                            codec.queueInputBuffer(inIdx, 0, sampleSize, sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }

                val outIdx = codec.dequeueOutputBuffer(info, DECODE_TIMEOUT_US)
                when {
                    outIdx >= 0 -> {
                        activity = true
                        lastDataActivityMs = System.currentTimeMillis()
                        if (info.size > 0) {
                            val pcmBuf = codec.getOutputBuffer(outIdx)!!
                            pcmBuf.position(info.offset)
                            pcmBuf.limit(info.offset + info.size)

                            // Periodic progress logging (every 10s of audio)
                            if (info.presentationTimeUs - lastProgressLogUs > 10_000_000L) {
                                Log.d(TAG, "decodePcm: progress ${info.presentationTimeUs / 1_000_000}s")
                                lastProgressLogUs = info.presentationTimeUs
                            }
                            // PCM 16-bit interleaved per Android docs for
                            // OUTPUT_FORMAT_AUDIO_PCM_16BIT (the default).
                            val shorts = pcmBuf.order(ByteOrder.LITTLE_ENDIAN)
                                .asShortBuffer()
                            val remaining = shorts.remaining()
                            val frameCount = remaining / srcChannels

                            // Ensure our reusable array is large enough
                            if (tempShortArray.size < remaining) {
                                tempShortArray = ShortArray(remaining)
                            }
                            // Bulk JNI transfer to local JVM heap memory
                            shorts.get(tempShortArray, 0, remaining)

                            var arrayIdx = 0
                            for (f in 0 until frameCount) {
                                // Downmix: average channels into a single mono
                                // sample, clamped to int16 range.
                                var acc = 0
                                for (c in 0 until srcChannels) {
                                    acc += tempShortArray[arrayIdx++].toInt()
                                }
                                val mono = (acc / srcChannels)
                                    .coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
                                    .toShort()
                                prevSample = lastSample
                                lastSample = mono
                                srcIndex++
                                // Emit every output sample whose position lies
                                // in [srcIndex - 1, srcIndex]. Both endpoint
                                // sample values are now known (prev, last).
                                while (nextOutAt <= srcIndex) {
                                    val frac = nextOutAt - (srcIndex - 1)
                                    // Optimized linear interpolation math: 1 multiplication instead of 2
                                    val interp = (prevSample + (lastSample - prevSample) * frac)
                                        .toInt()
                                        .coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
                                    if (outBuf.remaining() < 2) {
                                        outBuf.flip()
                                        outChannel.write(outBuf)
                                        outBuf.clear()
                                    }
                                    outBuf.putShort(interp.toShort())
                                    totalOutSamples++
                                    nextOutAt += ratio
                                }
                            }
                        }
                        codec.releaseOutputBuffer(outIdx, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                            outputDone = true
                        }
                    }
                    outIdx == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                        // If no activity on either input or output, sleep briefly
                        // to avoid pegged CPU consumption which can actually
                        // slow down the hardware codec.
                        if (!activity) {
                            Thread.sleep(1)
                            // Hang detection: if no data for 5s while expecting it, bail.
                            if (System.currentTimeMillis() - lastDataActivityMs > 5000L) {
                                throw IllegalStateException("MediaCodec hang detected (no output for 5s)")
                            }
                        }
                    }
                    outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        // Some codecs emit this once after start(). The new
                        // format has authoritative sample-rate/channels but in
                        // practice it matches what we read above. Ignore.
                    }
                }
            }
            if (outBuf.position() > 0) {
                outBuf.flip()
                outChannel.write(outBuf)
            }
        } finally {
            try { codec.stop() } catch (_: Throwable) {}
            try { codec.release() } catch (_: Throwable) {}
            try { extractor.release() } catch (_: Throwable) {}
            try { outChannel.close() } catch (_: Throwable) {}
            try { raf.close() } catch (_: Throwable) {}
        }

        val finalSize = try { outFile.length() } catch (_: Throwable) { -1L }
        Log.d(TAG, "decodePcm: DONE path=${outFile.absolutePath} bytes=$finalSize samples=$totalOutSamples")
        return mapOf(
            "ok" to true,
            "output_path" to outFile.absolutePath,
            "sample_rate" to TARGET_SAMPLE_RATE,
            "num_samples" to totalOutSamples,
            "channels" to 1,
            "src_sample_rate" to srcSampleRate,
            "src_channels" to srcChannels,
        )
    }

    private fun selectAudioTrack(extractor: MediaExtractor): Pair<Int, MediaFormat>? {
        for (i in 0 until extractor.trackCount) {
            val fmt = extractor.getTrackFormat(i)
            val mime = fmt.getString(MediaFormat.KEY_MIME) ?: continue
            if (mime.startsWith("audio/")) return Pair(i, fmt)
        }
        return null
    }

    // ── Playback service release ───────────────────────────────────────────
    // We run audio_service with androidStopForegroundOnPause=false, so it only
    // leaves the foreground in onDestroy. Its stop() is deactivate + stopSelf(),
    // but the activity's MediaBrowser binding keeps the service alive past
    // stopSelf() and the system refuses to cancel a foreground notification:
    // a stopped player kept a stale notification, the foreground slot and the
    // wakelock until the activity died. The handler calls this after stop().
    // AudioService.instance / wakeLock aren't public, hence reflection; the
    // app's `-keepnames class * { *; }` rule keeps both names. Main thread.

    private fun releasePlaybackService(): Boolean {
        return try {
            val cls = Class.forName("com.ryanheise.audioservice.AudioService")
            val service = cls.getDeclaredField("instance")
                .apply { isAccessible = true }
                .get(null) as? Service ?: return false
            ServiceCompat.stopForeground(service, ServiceCompat.STOP_FOREGROUND_REMOVE)
            val wakeLock = cls.getDeclaredField("wakeLock")
                .apply { isAccessible = true }
                .get(service) as? PowerManager.WakeLock
            if (wakeLock?.isHeld == true) wakeLock.release()
            true
        } catch (t: Throwable) {
            Log.w(TAG, "releasePlaybackService failed", t)
            false
        }
    }

    // ── Now-playing artwork ────────────────────────────────────────────────
    // audio_service decodes MediaItem.artUri itself, but on our side that URI
    // was only ever a sidecar cover.jpg in shared storage: tracks with embedded
    // art got none, and on Android 13+ a sidecar image is unreadable without
    // READ_MEDIA_IMAGES / All-files access (we only hold READ_MEDIA_AUDIO), so
    // BitmapFactory silently returned null. Resolve here instead: embedded
    // picture first (readable under READ_MEDIA_AUDIO), sidecar as fallback,
    // downscaled into the app's private cache where audio_service can always
    // read it. Cached per album key, so each album is decoded once.

    private val artMaxPx = 512

    private fun resolveArtwork(audioPath: String, sidecar: String?, key: String): String? {
        val context = appContext ?: return null
        val dir = File(context.cacheDir, "np_art").apply { mkdirs() }
        val out = File(dir, sha1(key) + ".jpg")
        // The key is album-level and the file persists across launches, so an
        // art or tag edit (metadata workbench) must invalidate it: reuse only
        // while neither the audio file nor the sidecar is newer than the cache.
        // lastModified() is one stat and returns 0 when unreadable (→ reuse).
        if (out.exists() && out.length() > 0) {
            val audioMod = if (audioPath.isNotEmpty() && !audioPath.startsWith("http"))
                File(audioPath).lastModified() else 0L
            val sideMod = if (!sidecar.isNullOrEmpty()) File(sidecar).lastModified() else 0L
            if (maxOf(audioMod, sideMod) <= out.lastModified()) return out.absolutePath
        }

        var bitmap: Bitmap? = null
        if (audioPath.isNotEmpty() && !audioPath.startsWith("http")) {
            try {
                embeddedCover(audioPath)?.let { bytes -> bitmap = decodeScaled(bytes, null) }
            } catch (t: Throwable) {
                Log.d(TAG, "embedded art unreadable in $audioPath: ${t.message}")
            }
        }
        if (bitmap == null && !sidecar.isNullOrEmpty()) {
            try {
                bitmap = decodeScaled(null, sidecar)
            } catch (t: Throwable) {
                Log.d(TAG, "sidecar art unreadable $sidecar: ${t.message}")
            }
        }
        val bmp = bitmap ?: return null
        val tmp = File(dir, out.name + ".tmp")
        FileOutputStream(tmp).use { bmp.compress(Bitmap.CompressFormat.JPEG, 88, it) }
        bmp.recycle()
        return if (tmp.renameTo(out)) out.absolutePath else null
    }

    private fun embeddedCover(audioPath: String): ByteArray? {
        val mmr = MediaMetadataRetriever()
        return try {
            mmr.setDataSource(audioPath)
            mmr.embeddedPicture
        } catch (t: Throwable) {
            Log.d(TAG, "no embedded art for $audioPath: ${t.message}")
            null
        } finally {
            try { mmr.release() } catch (_: Throwable) {}
        }
    }

    private fun boundsOf(bytes: ByteArray?, path: String?): BitmapFactory.Options {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        if (bytes != null) BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        else BitmapFactory.decodeFile(path, bounds)
        return bounds
    }

    /**
     * The small copy of a song's cover the library keeps on every device
     * (5.3): its own picture, else its folder's, as a JPEG of at most [maxPx]
     * and [maxBytes], with the size of the whole picture. Null without one.
     */
    private fun smallCover(audioPath: String, sidecar: String?, maxPx: Int, maxBytes: Int): Map<String, Any>? {
        for (fromFile in listOf(true, false)) {
            val bytes = if (fromFile) (embeddedCover(audioPath) ?: continue) else null
            val path = if (fromFile) null else (sidecar ?: continue)
            val bounds = boundsOf(bytes, path)
            val bmp = decodeScaled(bytes, path, maxPx) ?: continue
            try {
                // A picture with a lot in it needs more bytes: coarser then.
                for (quality in intArrayOf(85, 70, 50)) {
                    val out = ByteArrayOutputStream()
                    bmp.compress(Bitmap.CompressFormat.JPEG, quality, out)
                    if (out.size() > maxBytes) continue
                    return mapOf(
                        "bytes" to out.toByteArray(),
                        "width" to bounds.outWidth,
                        "height" to bounds.outHeight,
                    )
                }
            } finally {
                bmp.recycle()
            }
        }
        return null
    }

    private fun decodeScaled(bytes: ByteArray?, path: String?, maxPx: Int = artMaxPx): Bitmap? {
        val bounds = boundsOf(bytes, path)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= maxPx && bounds.outHeight / (sample * 2) >= maxPx) {
            sample *= 2
        }
        val opts = BitmapFactory.Options().apply { inSampleSize = sample }
        val decoded = (if (bytes != null) BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
                       else BitmapFactory.decodeFile(path, opts)) ?: return null
        val longest = max(decoded.width, decoded.height)
        if (longest <= maxPx) return decoded
        val scale = maxPx.toFloat() / longest
        val scaled = Bitmap.createScaledBitmap(
            decoded, (decoded.width * scale).toInt(), (decoded.height * scale).toInt(), true)
        if (scaled !== decoded) decoded.recycle()
        return scaled
    }

    private fun sha1(s: String): String =
        MessageDigest.getInstance("SHA-1").digest(s.toByteArray())
            .joinToString("") { "%02x".format(it) }

    // ── Library-task progress notifications ────────────────────────────────
    // One notification per job ("dsp", "metadata", "download", ...) so
    // concurrent tasks don't overwrite each other. While any job runs,
    // LibraryTaskService holds the foreground (keeping the job alive with the
    // screen off) and shows the progress in its own notification instead; the
    // per-job ones remain for done summaries, and as the fallback when the
    // service can't start (a job begun with the app in the background).

    // Jobs whose progress went to a per-job fallback notification, which must
    // be cancelled once the service takes over.
    private val fallbackShown = mutableSetOf<String>()

    private fun notificationIdFor(job: String): Int = LibraryTaskService.notificationIdFor(job)

    // Alert cards (ProgressNotifications.buildAlert) — one id per key, so a
    // newer "Couldn't play" replaces the older one instead of stacking.
    private fun alertIdFor(key: String): Int = when (key) {
        "transfers" -> 9700
        "scan" -> 9710
        "playback_error" -> 9720
        "confirm" -> 9730
        // One card per friend: a newer message replaces their last one.
        else -> if (key.startsWith("friend:")) 11000 + (key.hashCode() and 0x3FF) else 9800 + (key.hashCode() and 0xFF)
    }

    private fun showAlertNotification(
        key: String, icon: String, title: String, content: String, navigateTo: String,
        actionLabel: String?, actionTarget: String?, urgent: Boolean,
        channel: String = "", timeoutMs: Long = 0L, replyTo: String? = null,
    ) {
        val context = appContext ?: return
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val id = alertIdFor(key)
        try {
            nm.notify(id, ProgressNotifications.buildAlert(
                context, id, icon, title, content, navigateTo, actionLabel, actionTarget, urgent,
                channel, timeoutMs, replyTo))
        } catch (e: SecurityException) {
            // POST_NOTIFICATIONS revoked (Android 13+).
            Log.w(TAG, "notify denied for alert '$key': ${e.message}")
        }
    }

    private fun showProgressNotification(
        job: String, title: String, content: String, progress: Int, total: Int, done: Boolean,
        cancellable: Boolean, actionLabel: String? = null, actionTarget: String? = null,
        look: Map<String, Any?> = emptyMap(),
    ) {
        val context = appContext ?: return
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val notificationId = notificationIdFor(job)
        if (!nm.areNotificationsEnabled()) {
            Log.w(TAG, "notifications disabled for app; progress for '$job' not shown")
        }

        if (!done) {
            val inService = LibraryTaskService.update(
                context, job, LibraryTaskService.Job(job, title, content, progress, total, cancellable, look))
            if (inService) {
                if (fallbackShown.remove(job)) nm.cancel(notificationId)
                return
            }
            fallbackShown.add(job)
        } else {
            dismissedJobs.remove(job)
            LibraryTaskService.finish(job)
            fallbackShown.remove(job)
            if (content.isEmpty()) {
                nm.cancel(notificationId)
                return
            }
        }

        try {
            nm.notify(notificationId, ProgressNotifications.build(
                context, notificationId, job, title, content, progress, total, done, cancellable,
                actionLabel, actionTarget, look))
        } catch (e: SecurityException) {
            // POST_NOTIFICATIONS revoked (Android 13+).
            Log.w(TAG, "notify denied for '$job': ${e.message}")
        }
    }

    /// For the Mac companion's Health page: battery, storage, memory and
    /// the device. Read on demand (no listeners, no permissions).
    private fun deviceHealth(): Map<String, Any?> {
        val ctx = appContext ?: return emptyMap()
        val out = HashMap<String, Any?>()
        try {
            val bi = ctx.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            if (bi != null) {
                val level = bi.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
                val scale = bi.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
                if (level >= 0 && scale > 0) out["battery_level"] = level * 100 / scale
                val status = bi.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
                out["charging"] = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                    status == BatteryManager.BATTERY_STATUS_FULL
                out["plugged"] = when (bi.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0)) {
                    BatteryManager.BATTERY_PLUGGED_AC -> "ac"
                    BatteryManager.BATTERY_PLUGGED_USB -> "usb"
                    BatteryManager.BATTERY_PLUGGED_WIRELESS -> "wireless"
                    else -> null
                }
                val t = bi.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE)
                if (t != Int.MIN_VALUE) out["battery_temp"] = t / 10.0
                out["battery_health"] = when (bi.getIntExtra(BatteryManager.EXTRA_HEALTH, -1)) {
                    BatteryManager.BATTERY_HEALTH_GOOD -> "good"
                    BatteryManager.BATTERY_HEALTH_OVERHEAT -> "overheat"
                    BatteryManager.BATTERY_HEALTH_DEAD -> "dead"
                    BatteryManager.BATTERY_HEALTH_COLD -> "cold"
                    BatteryManager.BATTERY_HEALTH_OVER_VOLTAGE -> "over voltage"
                    else -> null
                }
                if (Build.VERSION.SDK_INT >= 34) {
                    val c = bi.getIntExtra(BatteryManager.EXTRA_CYCLE_COUNT, -1)
                    if (c >= 0) out["battery_cycles"] = c
                }
            }
        } catch (t: Throwable) {
            Log.w(TAG, "battery read failed", t)
        }
        try {
            @Suppress("DEPRECATION")
            val st = StatFs(Environment.getExternalStorageDirectory().path)
            out["storage_free"] = st.availableBytes
            out["storage_total"] = st.totalBytes
        } catch (t: Throwable) {
            Log.w(TAG, "storage read failed", t)
        }
        try {
            val am = ctx.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
            val mi = ActivityManager.MemoryInfo()
            am.getMemoryInfo(mi)
            out["mem_total"] = mi.totalMem
            out["mem_free"] = mi.availMem
        } catch (_: Throwable) {}
        try {
            val pm = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
            out["power_save"] = pm.isPowerSaveMode
            if (Build.VERSION.SDK_INT >= 29) out["thermal"] = pm.currentThermalStatus
        } catch (_: Throwable) {}
        out["model"] = Build.MODEL
        out["manufacturer"] = Build.MANUFACTURER
        out["android"] = Build.VERSION.RELEASE
        out["sdk"] = Build.VERSION.SDK_INT
        return out
    }

}
