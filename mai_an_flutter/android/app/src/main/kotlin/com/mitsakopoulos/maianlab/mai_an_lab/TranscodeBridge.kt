package com.mitsakopoulos.maianlab.mai_an_lab

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Search 5.2 (C3): on-device file-to-file AAC-LC (.m4a) transcoder over
 * Android [MediaExtractor] + [MediaCodec] + [MediaMuxer].
 *
 * Guarantees:
 * - Strictly serialized on a single worker thread (one file at a time).
 * - Allowed bitrates: 192, 256, 320 kbps (default 320; nothing below 192).
 * - Writes to a staged sibling temp file (`<dir>/.<name>.<jobId>.part.m4a`),
 *   verifies decodability and duration within [DEFAULT_DURATION_TOLERANCE_MS]
 *   (0.5 s) before atomic promotion to [outputPath]. `verify: "container"`
 *   (a passing copy for the computer's player) checks the written file's own
 *   length instead of decoding it all once more.
 * - Never modifies or deletes [inputPath]; C2 removes the input after `ok`.
 * - Cleans up the staged file on failure, invalid output, or cancellation.
 * - Pauses automatically on low battery (unplugged and at/below floor or in
 *   Battery Saver) and resumes when plugged in or recovered (not limited to
 *   charging, per D6). Emits `pauseState` and `progress` events to Dart.
 */
object TranscodeBridge {
    private const val TAG = "MaiAnTranscode"
    const val CHANNEL_NAME = "mai_an/transcode"
    const val DEFAULT_KBPS = 320
    const val DEFAULT_LOW_BATTERY_FLOOR = 15
    const val BATTERY_RESUME_HYSTERESIS = 2
    const val DEFAULT_DURATION_TOLERANCE_MS = 500L

    val ALLOWED_BITRATES_KBPS: Set<Int> = setOf(192, 256, 320)

    private val STANDARD_AAC_RATES = intArrayOf(
        8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000
    )

    // How long to wait for a codec when neither side has anything to do.
    // Every other call asks without waiting: with a wait per block, a song
    // took minutes where the codecs need seconds.
    private const val CODEC_WAIT_US = 2_000L
    private const val HANG_TIMEOUT_MS = 15_000L
    private const val PROGRESS_INTERVAL_MS = 150L
    private const val BATTERY_WAIT_POLL_MS = 2_000L
    private const val MAX_CODEC_OPEN_ATTEMPTS = 4
    private const val WAKE_LOCK_TIMEOUT_MS = 10 * 60_000L

    // API 31 AudioFormat constants replicated numerically so minSdk 24 compiles
    // cleanly while still handling 24-bit/32-bit PCM decoders on newer Androids.
    private const val ENCODING_PCM_24BIT_PACKED_VAL = 21
    private const val ENCODING_PCM_32BIT_VAL = 22

    private val main = Handler(Looper.getMainLooper())
    private val executor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "MaiAnTranscode").apply { isDaemon = true }
    }

    @Volatile
    private var channel: MethodChannel? = null

    @Volatile
    private var appContext: Context? = null

    private val jobsLock = Any()
    private val cancelledJobs = HashSet<String>()
    private var activeJob: ActiveJob? = null
    private var jobCounter = 0L

    private class ActiveJob(val jobId: String) {
        val cancelled = AtomicBoolean(false)
        val pauseLock = Object()
    }

    internal data class BatterySnapshot(
        val percent: Int?,
        val plugged: Boolean,
        val powerSave: Boolean,
        val batteryLowFlag: Boolean = false,
    )

    private data class VerifiedAudio(
        val durationMs: Long,
        val decodedDurationMs: Long,
        val decodedFrames: Long,
    )

    private class TranscodeException(
        val code: String,
        override val message: String,
        val durationMs: Long? = null,
        val inputDurationMs: Long? = null,
        val cancelled: Boolean = false,
    ) : Exception(message)

    /**
     * Attaches `mai_an/transcode` to whichever Flutter engine is running
     * (activity or screenless foreground service via [AppChannels.attach]).
     */
    fun attach(messenger: BinaryMessenger, app: Context) {
        val ctx = app.applicationContext
        appContext = ctx
        val ch = MethodChannel(messenger, CHANNEL_NAME)
        channel = ch
        ch.setMethodCallHandler { call, result ->
            handleCall(ctx, call, result)
        }
    }

    private fun handleCall(
        app: Context,
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        when (call.method) {
            "toAac" -> handleToAac(app, call, result)
            "cancel" -> {
                val jobId = (call.arguments as? Map<*, *>)?.get("jobId") as? String
                result.success(requestCancel(jobId))
            }
            "batteryStatus" -> {
                val args = call.arguments as? Map<*, *>
                val floor = (args?.get("lowBatteryFloor") as? Number)?.toInt()
                    ?: DEFAULT_LOW_BATTERY_FLOOR
                val snap = readBatterySnapshot(app)
                val isLow = shouldPauseForBattery(snap, floor, currentlyPaused = false)
                result.success(
                    mapOf(
                        "percent" to snap.percent,
                        "plugged" to snap.plugged,
                        "powerSave" to snap.powerSave,
                        "isLow" to isLow,
                    )
                )
            }
            else -> result.notImplemented()
        }
    }

    private fun handleToAac(
        app: Context,
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val args = call.arguments as? Map<*, *>
        if (args == null) {
            result.success(
                failureMap(
                    code = "invalid_arguments",
                    reason = "Expected argument map for toAac.",
                )
            )
            return
        }
        val jobId = (args["jobId"] as? String)?.takeIf { it.isNotBlank() }
            ?: synchronized(jobsLock) { "job-${++jobCounter}" }
        val inputPath = (args["inputPath"] as? String)?.trim().orEmpty()
        val outputPath = (args["outputPath"] as? String)?.trim().orEmpty()
        val kbps = (args["kbps"] as? Number)?.toInt() ?: DEFAULT_KBPS
        val pauseOnLowBattery = (args["pauseOnLowBattery"] as? Boolean) ?: true
        val lowBatteryFloor = (args["lowBatteryFloor"] as? Number)?.toInt()
            ?.coerceIn(0, 95) ?: DEFAULT_LOW_BATTERY_FLOOR
        val durationToleranceMs = (args["durationToleranceMs"] as? Number)?.toLong()
            ?.coerceAtLeast(0L) ?: DEFAULT_DURATION_TOLERANCE_MS
        val lowBatteryTimeoutMs = (args["lowBatteryPauseTimeoutMs"] as? Number)?.toLong()
            ?.takeIf { it > 0L }
        val containerCheckOnly = args["verify"] == "container"

        // Fast synchronous parameter checks before queueing on the worker.
        if (kbps !in ALLOWED_BITRATES_KBPS) {
            result.success(
                failureMap(
                    code = "unsupported_bitrate",
                    reason = "Unsupported AAC bitrate $kbps kbps (supported: 192, 256, 320).",
                )
            )
            return
        }
        if (inputPath.isEmpty() || outputPath.isEmpty()) {
            result.success(
                failureMap(
                    code = "input_missing",
                    reason = "Both inputPath and outputPath are required.",
                )
            )
            return
        }

        executor.submit {
            val outcome = runSerializedJob(
                app = app,
                jobId = jobId,
                inputPath = inputPath,
                outputPath = outputPath,
                kbps = kbps,
                pauseOnLowBattery = pauseOnLowBattery,
                lowBatteryFloor = lowBatteryFloor,
                durationToleranceMs = durationToleranceMs,
                lowBatteryTimeoutMs = lowBatteryTimeoutMs,
                containerCheckOnly = containerCheckOnly,
            )
            main.post { result.success(outcome) }
        }
    }

    private fun requestCancel(jobId: String?): Boolean {
        synchronized(jobsLock) {
            if (jobId.isNullOrEmpty()) {
                val job = activeJob ?: return false
                job.cancelled.set(true)
                synchronized(job.pauseLock) { job.pauseLock.notifyAll() }
                return true
            }
            cancelledJobs.add(jobId)
            val job = activeJob
            if (job != null && job.jobId == jobId) {
                job.cancelled.set(true)
                synchronized(job.pauseLock) { job.pauseLock.notifyAll() }
            }
            return true
        }
    }

    private fun runSerializedJob(
        app: Context,
        jobId: String,
        inputPath: String,
        outputPath: String,
        kbps: Int,
        pauseOnLowBattery: Boolean,
        lowBatteryFloor: Int,
        durationToleranceMs: Long,
        lowBatteryTimeoutMs: Long?,
        containerCheckOnly: Boolean,
    ): Map<String, Any?> {
        val job = ActiveJob(jobId)
        val alreadyCancelled = synchronized(jobsLock) {
            val wasCancelled = cancelledJobs.remove(jobId)
            if (wasCancelled) {
                true
            } else {
                activeJob = job
                false
            }
        }
        if (alreadyCancelled) {
            return failureMap(
                code = "cancelled",
                reason = "Transcode was cancelled before starting.",
                cancelled = true,
            )
        }

        var stagedFile: File? = null
        var promoted = false
        var batteryReceiver: BroadcastReceiver? = null
        var currentlyPaused = false
        var latestBattery = readBatterySnapshot(app)
        // The computer asks for songs while the phone is locked in a pocket:
        // without this the processor may sleep between two blocks.
        val wakeLock = newWakeLock(app)

        try {
            acquire(wakeLock)
            val inputFile = File(inputPath)
            val outputFile = File(outputPath)

            if (!inputFile.exists() || !inputFile.isFile || inputFile.length() <= 0L) {
                throw TranscodeException(
                    code = "input_missing",
                    message = "Input audio file is missing or empty: $inputPath",
                )
            }

            val inputCanon = try {
                inputFile.canonicalFile
            } catch (_: IOException) {
                inputFile.absoluteFile
            }
            val outputCanon = try {
                outputFile.canonicalFile
            } catch (_: IOException) {
                outputFile.absoluteFile
            }
            if (inputCanon == outputCanon) {
                throw TranscodeException(
                    code = "same_path",
                    message = "Output path must differ from input path so input is never overwritten.",
                )
            }

            val parentDir = outputFile.parentFile
            if (parentDir != null && !parentDir.exists() && !parentDir.mkdirs()) {
                throw TranscodeException(
                    code = "invalid_output",
                    message = "Could not create output directory: ${parentDir.absolutePath}",
                )
            }

            val safeId = jobId.replace(Regex("[^A-Za-z0-9._-]"), "_")
            val stageDir = parentDir ?: app.cacheDir
            stagedFile = File(stageDir, ".${outputFile.name}.$safeId.part.m4a")
            if (stagedFile.exists()) {
                stagedFile.delete()
            }

            if (pauseOnLowBattery && lowBatteryFloor > 0) {
                val receiver = object : BroadcastReceiver() {
                    override fun onReceive(c: Context, intent: Intent) {
                        val snap = readBatterySnapshot(
                            c,
                            if (intent.action == Intent.ACTION_BATTERY_CHANGED) intent else null,
                        )
                        val adjusted = when (intent.action) {
                            Intent.ACTION_BATTERY_LOW -> snap.copy(batteryLowFlag = true)
                            Intent.ACTION_BATTERY_OKAY -> snap.copy(batteryLowFlag = false)
                            else -> snap
                        }
                        latestBattery = adjusted
                        synchronized(job.pauseLock) { job.pauseLock.notifyAll() }
                    }
                }
                val filter = IntentFilter().apply {
                    addAction(Intent.ACTION_BATTERY_CHANGED)
                    addAction(Intent.ACTION_BATTERY_LOW)
                    addAction(Intent.ACTION_BATTERY_OKAY)
                    addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
                }
                if (Build.VERSION.SDK_INT >= 33) {
                    app.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
                } else {
                    @Suppress("UnspecifiedRegisterReceiverFlag")
                    app.registerReceiver(receiver, filter)
                }
                batteryReceiver = receiver
            }

            val awaitBatteryGate: () -> Boolean = {
                if (job.cancelled.get()) {
                    throw TranscodeException(
                        code = "cancelled",
                        message = "Transcode cancelled.",
                        cancelled = true,
                    )
                }
                var didPause = false
                if (pauseOnLowBattery && lowBatteryFloor > 0) {
                    var snap = latestBattery
                    if (shouldPauseForBattery(snap, lowBatteryFloor, currentlyPaused)) {
                        didPause = true
                        val pauseStartMs = System.currentTimeMillis()
                        release(wakeLock)
                        if (!currentlyPaused) {
                            currentlyPaused = true
                            emitPauseState(
                                jobId = jobId,
                                paused = true,
                                reason = if (snap.powerSave) "battery_saver" else "low_battery",
                                snap = snap,
                            )
                        }
                        while (!job.cancelled.get() &&
                            shouldPauseForBattery(snap, lowBatteryFloor, currentlyPaused = true)
                        ) {
                            if (lowBatteryTimeoutMs != null &&
                                System.currentTimeMillis() - pauseStartMs >= lowBatteryTimeoutMs
                            ) {
                                throw TranscodeException(
                                    code = "low_battery_timeout",
                                    message = "Paused for low battery longer than timeout.",
                                )
                            }
                            synchronized(job.pauseLock) {
                                if (!job.cancelled.get()) {
                                    try {
                                        job.pauseLock.wait(BATTERY_WAIT_POLL_MS)
                                    } catch (_: InterruptedException) {
                                        // Re-check cancel and battery below.
                                    }
                                }
                            }
                            // Refresh sticky battery state in case a broadcast was missed.
                            snap = readBatterySnapshot(app)
                            latestBattery = snap
                        }
                        if (job.cancelled.get()) {
                            throw TranscodeException(
                                code = "cancelled",
                                message = "Transcode cancelled while paused for low battery.",
                                cancelled = true,
                            )
                        }
                        currentlyPaused = false
                        acquire(wakeLock)
                        emitPauseState(
                            jobId = jobId,
                            paused = false,
                            reason = null,
                            snap = snap,
                        )
                    }
                }
                didPause
            }

            // Pause before opening codecs if battery is already low.
            awaitBatteryGate()
            emitProgress(jobId, 0.0)

            // Phase 1: decode input -> encode AAC-LC -> mux into staged M4A.
            val startedMs = SystemClock.elapsedRealtime()
            val inputDurationMs = transcodeToStagedFile(
                job = job,
                inputFile = inputFile,
                stagedFile = stagedFile,
                kbps = kbps,
                awaitBatteryGate = awaitBatteryGate,
            )

            val encodedMs = SystemClock.elapsedRealtime() - startedMs

            // Final battery/cancel check before verification.
            awaitBatteryGate()
            emitProgress(jobId, 0.96)

            // Phase 2: verify staged M4A actually decodes cleanly and matches
            // input duration within durationToleranceMs (default 500 ms).
            val verified = verifyStagedOutput(
                job = job,
                stagedFile = stagedFile,
                inputDurationMs = inputDurationMs,
                durationToleranceMs = durationToleranceMs,
                containerCheckOnly = containerCheckOnly,
                awaitBatteryGate = awaitBatteryGate,
            )

            if (job.cancelled.get()) {
                throw TranscodeException(
                    code = "cancelled",
                    message = "Transcode cancelled before finalizing output.",
                    inputDurationMs = inputDurationMs,
                    cancelled = true,
                )
            }

            // Phase 3: atomic promotion of staged file to final outputPath.
            promoteStagedFile(stagedFile, outputFile)
            promoted = true
            emitProgress(jobId, 1.0)

            Log.i(
                TAG,
                "toAac OK job=$jobId kbps=$kbps inMs=$inputDurationMs " +
                    "outMs=${verified.durationMs} decodedMs=${verified.decodedDurationMs} " +
                    "encodeTook=$encodedMs " +
                    "totalTook=${SystemClock.elapsedRealtime() - startedMs}"
            )
            return mapOf(
                "ok" to true,
                "outputPath" to outputFile.absolutePath,
                "durationMs" to verified.durationMs,
                "inputDurationMs" to inputDurationMs,
                "reason" to null,
                "code" to null,
                "cancelled" to false,
            )
        } catch (e: TranscodeException) {
            Log.w(TAG, "toAac failed job=$jobId code=${e.code}: ${e.message}")
            return failureMap(
                code = e.code,
                reason = e.message,
                durationMs = e.durationMs,
                inputDurationMs = e.inputDurationMs,
                cancelled = e.cancelled,
            )
        } catch (t: Throwable) {
            Log.e(TAG, "toAac unexpected failure job=$jobId", t)
            return failureMap(
                code = "codec_error",
                reason = t.message?.takeIf { it.isNotBlank() } ?: t.javaClass.simpleName,
            )
        } finally {
            release(wakeLock)
            if (currentlyPaused) {
                emitPauseState(
                    jobId = jobId,
                    paused = false,
                    reason = null,
                    snap = latestBattery,
                )
            }
            batteryReceiver?.let { r ->
                try {
                    app.unregisterReceiver(r)
                } catch (_: Throwable) {
                }
            }
            if (!promoted) {
                stagedFile?.let { f ->
                    try {
                        if (f.exists()) f.delete()
                    } catch (_: Throwable) {
                    }
                }
            }
            synchronized(jobsLock) {
                if (activeJob === job) {
                    activeJob = null
                }
                cancelledJobs.remove(jobId)
            }
        }
    }

    private fun newWakeLock(app: Context): PowerManager.WakeLock? = try {
        (app.getSystemService(Context.POWER_SERVICE) as? PowerManager)
            ?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "maian:transcode")
            ?.apply { setReferenceCounted(false) }
    } catch (_: Throwable) {
        null
    }

    private fun acquire(lock: PowerManager.WakeLock?) {
        try {
            lock?.acquire(WAKE_LOCK_TIMEOUT_MS)
        } catch (t: Throwable) {
            Log.w(TAG, "No wake lock for the conversion: ${t.message}")
        }
    }

    private fun release(lock: PowerManager.WakeLock?) {
        try {
            if (lock?.isHeld == true) lock.release()
        } catch (_: Throwable) {
        }
    }

    private fun transcodeToStagedFile(
        job: ActiveJob,
        inputFile: File,
        stagedFile: File,
        kbps: Int,
        awaitBatteryGate: () -> Boolean,
    ): Long {
        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        var encoder: MediaCodec? = null
        var muxer: MediaMuxer? = null
        var muxerStarted = false
        var muxerTrackIndex = -1
        var muxedFrames = 0L

        try {
            try {
                extractor.setDataSource(inputFile.absolutePath)
            } catch (t: Throwable) {
                throw TranscodeException(
                    code = "codec_error",
                    message = "Failed to open input audio: ${t.message ?: t.javaClass.simpleName}",
                )
            }

            val (trackIndex, inputFormat) = selectAudioTrack(extractor)
                ?: throw TranscodeException(
                    code = "codec_error",
                    message = "No audio track found in input file.",
                )
            extractor.selectTrack(trackIndex)

            val inputMime = inputFormat.getString(MediaFormat.KEY_MIME)
                ?: throw TranscodeException(
                    code = "codec_error",
                    message = "Input audio track has no MIME type.",
                )

            val initialSampleRate = if (inputFormat.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                inputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            } else {
                44100
            }
            val initialChannels = if (inputFormat.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                inputFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            } else {
                2
            }
            var metadataDurationUs = if (inputFormat.containsKey(MediaFormat.KEY_DURATION)) {
                inputFormat.getLong(MediaFormat.KEY_DURATION)
            } else {
                0L
            }
            if (metadataDurationUs <= 0L) {
                metadataDurationUs = probeDurationUsFallback(inputFile.absolutePath)
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                inputFormat.setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
            }

            decoder = openCodecWithRetry(job, awaitBatteryGate) {
                MediaCodec.createDecoderByType(inputMime).also { c ->
                    c.configure(inputFormat, null, null, 0)
                    c.start()
                }
            }

            // Authoritative decoder format; initialized lazily once decoder
            // reports INFO_OUTPUT_FORMAT_CHANGED or emits its first PCM buffer.
            var decSampleRate = initialSampleRate
            var decChannels = initialChannels
            var decPcmEncoding = AudioFormat.ENCODING_PCM_16BIT
            var encSampleRate = chooseAacSampleRate(decSampleRate)
            var encChannels = chooseAacChannels(decChannels)
            var resampler: LinearResampler? = null

            var decodedInputFrames = 0L
            var encodedPcmFrames = 0L

            val decInfo = MediaCodec.BufferInfo()
            val encInfo = MediaCodec.BufferInfo()
            var extractorDone = false
            var decoderDone = false
            var encoderInputDone = false
            var encoderOutputDone = false

            var lastProgressMs = 0L
            var lastProgressFrac = -1.0
            var lastActivityMs = System.currentTimeMillis()

            fun ensureEncoderInitialized() {
                if (encoder != null) return
                val outFmt = try {
                    decoder!!.outputFormat
                } catch (_: Throwable) {
                    null
                }
                if (outFmt != null) {
                    if (outFmt.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                        decSampleRate = outFmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    }
                    if (outFmt.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                        decChannels = outFmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
                        outFmt.containsKey(MediaFormat.KEY_PCM_ENCODING)
                    ) {
                        decPcmEncoding = outFmt.getInteger(MediaFormat.KEY_PCM_ENCODING)
                    }
                }
                encSampleRate = chooseAacSampleRate(decSampleRate)
                encChannels = chooseAacChannels(decChannels)
                resampler = if (decSampleRate != encSampleRate) {
                    LinearResampler(decSampleRate, encSampleRate, encChannels)
                } else {
                    null
                }
                encoder = openCodecWithRetry(job, awaitBatteryGate) {
                    createAacEncoder(encSampleRate, encChannels, kbps)
                }
                muxer = MediaMuxer(
                    stagedFile.absolutePath,
                    MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4,
                )
            }

            // Takes everything the encoder has ready; [waitUs] only for the
            // first of it, never to find out that there is no more.
            fun drainEncoder(waitUs: Long): Boolean {
                val enc = encoder ?: return false
                var didWork = false
                while (true) {
                    val outIdx = enc.dequeueOutputBuffer(encInfo, if (didWork) 0L else waitUs)
                    when {
                        outIdx >= 0 -> {
                            didWork = true
                            lastActivityMs = System.currentTimeMillis()
                            val isConfig =
                                (encInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
                            val isEos =
                                (encInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0
                            if (!isConfig && encInfo.size > 0) {
                                if (!muxerStarted) {
                                    val fmt = enc.outputFormat
                                    muxerTrackIndex = muxer!!.addTrack(fmt)
                                    muxer!!.start()
                                    muxerStarted = true
                                }
                                val outBuf = enc.getOutputBuffer(outIdx)
                                if (outBuf != null) {
                                    outBuf.position(encInfo.offset)
                                    outBuf.limit(encInfo.offset + encInfo.size)
                                    muxer!!.writeSampleData(muxerTrackIndex, outBuf, encInfo)
                                    muxedFrames++
                                }
                            }
                            enc.releaseOutputBuffer(outIdx, false)
                            if (isEos) {
                                encoderOutputDone = true
                                return didWork
                            }
                        }
                        outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            didWork = true
                            lastActivityMs = System.currentTimeMillis()
                            if (!muxerStarted) {
                                muxerTrackIndex = muxer!!.addTrack(enc.outputFormat)
                                muxer!!.start()
                                muxerStarted = true
                            }
                        }
                        outIdx == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                            return didWork
                        }
                        else -> {
                            // Deprecated INFO_OUTPUT_BUFFERS_CHANGED etc.
                        }
                    }
                }
            }

            // Decoded audio the encoder hasn't taken yet. The next block is
            // decoded only once this one is in.
            var pending: ByteArray? = null
            var pendingAt = 0

            fun offerPending(): Boolean {
                val pcm16 = pending ?: return false
                val enc = encoder!!
                val bytesPerFrame = encChannels * 2
                var didWork = false
                while (pendingAt < pcm16.size) {
                    val inIdx = enc.dequeueInputBuffer(0L)
                    if (inIdx < 0) return didWork
                    didWork = true
                    lastActivityMs = System.currentTimeMillis()
                    val inBuf = enc.getInputBuffer(inIdx)!!
                    inBuf.clear()
                    // Keep whole stereo/mono frames aligned per buffer.
                    val maxCopy = (inBuf.capacity() / bytesPerFrame) * bytesPerFrame
                    val chunk = min(pcm16.size - pendingAt, maxCopy)
                    inBuf.put(pcm16, pendingAt, chunk)
                    val ptsUs = (encodedPcmFrames * 1_000_000L) / encSampleRate
                    enc.queueInputBuffer(inIdx, 0, chunk, ptsUs, 0)
                    encodedPcmFrames += chunk / bytesPerFrame
                    pendingAt += chunk
                }
                pending = null
                pendingAt = 0
                return didWork
            }

            fun reportProgress() {
                // Up to 0.95 during the transcode.
                if (metadataDurationUs <= 0L) return
                val nowMs = System.currentTimeMillis()
                val decodedUs = (decodedInputFrames * 1_000_000L) / decSampleRate
                val frac = (decodedUs.toDouble() / metadataDurationUs.toDouble())
                    .coerceIn(0.0, 0.95)
                if (nowMs - lastProgressMs >= PROGRESS_INTERVAL_MS ||
                    frac - lastProgressFrac >= 0.02
                ) {
                    lastProgressMs = nowMs
                    lastProgressFrac = frac
                    emitProgress(job.jobId, frac)
                }
            }

            // Takes one decoded block into [pending], waiting [waitUs] at most.
            fun takeDecoded(waitUs: Long): Boolean {
                val outIdx = decoder.dequeueOutputBuffer(decInfo, waitUs)
                if (outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    lastActivityMs = System.currentTimeMillis()
                    ensureEncoderInitialized()
                    return true
                }
                if (outIdx < 0) return false
                lastActivityMs = System.currentTimeMillis()
                ensureEncoderInitialized()
                if (decInfo.size > 0) {
                    val outBuf = decoder.getOutputBuffer(outIdx)!!
                    outBuf.position(decInfo.offset)
                    outBuf.limit(decInfo.offset + decInfo.size)
                    val rawPcm16 = convertToPcm16(
                        buffer = outBuf,
                        encoding = decPcmEncoding,
                        srcChannels = decChannels,
                        dstChannels = encChannels,
                    )
                    decodedInputFrames += rawPcm16.size / (encChannels * 2)
                    val ready = resampler?.process(rawPcm16) ?: rawPcm16
                    if (ready.isNotEmpty()) {
                        pending = ready
                        pendingAt = 0
                    }
                    reportProgress()
                }
                decoder.releaseOutputBuffer(outIdx, false)
                if ((decInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                    decoderDone = true
                }
                return true
            }

            // Main decode -> convert -> encode -> mux loop. Both codecs work
            // at the same time on their own threads: this one only hands
            // buffers over, and waits when nothing at all could move.
            while (!encoderOutputDone) {
                if (awaitBatteryGate()) {
                    lastActivityMs = System.currentTimeMillis()
                }
                var activity = false

                // 1. Every free decoder input gets the file's next sample.
                while (!extractorDone) {
                    val inIdx = decoder.dequeueInputBuffer(0L)
                    if (inIdx < 0) break
                    activity = true
                    lastActivityMs = System.currentTimeMillis()
                    extractorDone = !queueNextSample(extractor, decoder, inIdx)
                }

                // 2. What the encoder made goes into the file, which also
                // frees its inputs.
                if (drainEncoder(0L)) activity = true

                // 3. The decoded block goes to the encoder; the next one is
                // taken once it is in.
                if (offerPending()) activity = true
                if (!encoderOutputDone && !decoderDone && pending == null && takeDecoded(0L)) {
                    activity = true
                }

                // 4. When decoder finishes, flush encoder EOS.
                if (decoderDone && pending == null && !encoderInputDone) {
                    val enc = encoder
                    if (enc == null || decodedInputFrames == 0L) {
                        throw TranscodeException(
                            code = "codec_error",
                            message = "Input produced no decodable audio frames.",
                        )
                    }
                    val inIdx = enc.dequeueInputBuffer(0L)
                    if (inIdx >= 0) {
                        activity = true
                        lastActivityMs = System.currentTimeMillis()
                        val eosPtsUs = (encodedPcmFrames * 1_000_000L) / encSampleRate
                        enc.queueInputBuffer(
                            inIdx, 0, 0, eosPtsUs,
                            MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                        )
                        encoderInputDone = true
                    }
                }

                // 5. Nothing moved: wait for whichever codec is behind.
                if (!activity) {
                    val moved = if (pending != null || decoderDone) {
                        drainEncoder(CODEC_WAIT_US)
                    } else {
                        takeDecoded(CODEC_WAIT_US)
                    }
                    if (!moved &&
                        System.currentTimeMillis() - lastActivityMs > HANG_TIMEOUT_MS
                    ) {
                        throw TranscodeException(
                            code = "codec_error",
                            message = "MediaCodec transcode stalled (no progress for ${HANG_TIMEOUT_MS / 1000}s).",
                        )
                    }
                }
            }

            if (!muxerStarted || muxedFrames == 0L) {
                throw TranscodeException(
                    code = "invalid_output",
                    message = "AAC encoder produced no audio frames.",
                )
            }

            // Compute authoritative input duration: prefer container metadata
            // if positive, otherwise fall back to actual decoded PCM duration.
            val decodedDurationMs = if (decSampleRate > 0 && decodedInputFrames > 0L) {
                (decodedInputFrames * 1000L) / decSampleRate
            } else {
                0L
            }
            val metaMs = metadataDurationUs / 1000L
            val effectiveInputMs = when {
                metaMs > 0L -> metaMs
                decodedDurationMs > 0L -> decodedDurationMs
                else -> throw TranscodeException(
                    code = "codec_error",
                    message = "Could not determine input audio duration.",
                )
            }
            return effectiveInputMs
        } finally {
            try {
                decoder?.stop()
            } catch (_: Throwable) {
            }
            try {
                decoder?.release()
            } catch (_: Throwable) {
            }
            try {
                encoder?.stop()
            } catch (_: Throwable) {
            }
            try {
                encoder?.release()
            } catch (_: Throwable) {
            }
            try {
                if (muxerStarted) muxer?.stop()
            } catch (_: Throwable) {
            }
            try {
                muxer?.release()
            } catch (_: Throwable) {
            }
            try {
                extractor.release()
            } catch (_: Throwable) {
            }
        }
    }

    /**
     * Hands [extractor]'s next sample to [decoder]'s input [index], or the end
     * of the stream when there is none left (false).
     */
    private fun queueNextSample(
        extractor: MediaExtractor,
        decoder: MediaCodec,
        index: Int,
    ): Boolean {
        val size = extractor.readSampleData(decoder.getInputBuffer(index)!!, 0)
        if (size < 0) {
            decoder.queueInputBuffer(index, 0, 0, 0L, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
            return false
        }
        val pts = extractor.sampleTime.coerceAtLeast(0L)
        decoder.queueInputBuffer(index, 0, size, pts, extractor.sampleFlags)
        extractor.advance()
        return true
    }

    /**
     * Verifies the staged M4A file BEFORE atomic promotion:
     * 1. Non-empty file.
     * 2. Contains an audio track in [MediaExtractor].
     * 3. Decodes cleanly through [MediaCodec] to non-zero PCM frames.
     * 4. Container duration and decoded duration both match [inputDurationMs]
     *    within [durationToleranceMs] (default 500 ms).
     *
     * With [containerCheckOnly] step 3 and the decoded length are left out: a
     * file cut short has no index and doesn't open, and its index gives the
     * length of what was written.
     */
    private fun verifyStagedOutput(
        job: ActiveJob,
        stagedFile: File,
        inputDurationMs: Long,
        durationToleranceMs: Long,
        containerCheckOnly: Boolean,
        awaitBatteryGate: () -> Boolean,
    ): VerifiedAudio {
        if (!stagedFile.exists() || stagedFile.length() <= 0L) {
            throw TranscodeException(
                code = "invalid_output",
                message = "Staged AAC output file is missing or empty.",
                inputDurationMs = inputDurationMs,
            )
        }

        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        try {
            try {
                extractor.setDataSource(stagedFile.absolutePath)
            } catch (t: Throwable) {
                throw TranscodeException(
                    code = "invalid_output",
                    message = "Staged AAC output could not be opened: ${t.message ?: t.javaClass.simpleName}",
                    inputDurationMs = inputDurationMs,
                )
            }

            val (trackIndex, format) = selectAudioTrack(extractor)
                ?: throw TranscodeException(
                    code = "invalid_output",
                    message = "Staged AAC output has no audio track.",
                    inputDurationMs = inputDurationMs,
                )
            extractor.selectTrack(trackIndex)

            val mime = format.getString(MediaFormat.KEY_MIME)
                ?: throw TranscodeException(
                    code = "invalid_output",
                    message = "Staged AAC output track has no MIME type.",
                    inputDurationMs = inputDurationMs,
                )

            val metaDurationMs = if (format.containsKey(MediaFormat.KEY_DURATION)) {
                format.getLong(MediaFormat.KEY_DURATION) / 1000L
            } else {
                0L
            }

            if (containerCheckOnly && metaDurationMs > 0L) {
                if (!isDurationWithinTolerance(inputDurationMs, metaDurationMs, durationToleranceMs)) {
                    throw TranscodeException(
                        code = "duration_mismatch",
                        message = "Output duration (${metaDurationMs}ms) differs from input " +
                            "(${inputDurationMs}ms) by more than ${durationToleranceMs}ms.",
                        durationMs = metaDurationMs,
                        inputDurationMs = inputDurationMs,
                    )
                }
                return VerifiedAudio(
                    durationMs = metaDurationMs,
                    decodedDurationMs = 0L,
                    decodedFrames = 0L,
                )
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                format.setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
            }

            decoder = openCodecWithRetry(job, awaitBatteryGate) {
                MediaCodec.createDecoderByType(mime).also { c ->
                    c.configure(format, null, null, 0)
                    c.start()
                }
            }

            var outSampleRate = if (format.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            } else {
                44100
            }
            var outChannels = if (format.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            } else {
                2
            }
            var outPcmEncoding = AudioFormat.ENCODING_PCM_16BIT

            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            var decodedFrames = 0L
            var lastActivityMs = System.currentTimeMillis()

            while (!outputDone) {
                if (job.cancelled.get()) {
                    throw TranscodeException(
                        code = "cancelled",
                        message = "Transcode cancelled during verification.",
                        inputDurationMs = inputDurationMs,
                        cancelled = true,
                    )
                }
                var activity = false

                while (!inputDone) {
                    val inIdx = decoder.dequeueInputBuffer(0L)
                    if (inIdx < 0) break
                    activity = true
                    lastActivityMs = System.currentTimeMillis()
                    inputDone = !queueNextSample(extractor, decoder, inIdx)
                }

                val outIdx = decoder.dequeueOutputBuffer(info, CODEC_WAIT_US)
                when {
                    outIdx >= 0 -> {
                        activity = true
                        lastActivityMs = System.currentTimeMillis()
                        if (info.size > 0) {
                            val bytesPerSample = bytesPerPcmSample(outPcmEncoding)
                            val frameBytes = (outChannels * bytesPerSample).coerceAtLeast(1)
                            decodedFrames += info.size / frameBytes
                        }
                        decoder.releaseOutputBuffer(outIdx, false)
                        if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                            outputDone = true
                        }
                    }
                    outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        activity = true
                        lastActivityMs = System.currentTimeMillis()
                        val f = decoder.outputFormat
                        if (f.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                            outSampleRate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        }
                        if (f.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                            outChannels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
                            f.containsKey(MediaFormat.KEY_PCM_ENCODING)
                        ) {
                            outPcmEncoding = f.getInteger(MediaFormat.KEY_PCM_ENCODING)
                        }
                    }
                    outIdx == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                        if (!activity &&
                            System.currentTimeMillis() - lastActivityMs > HANG_TIMEOUT_MS
                        ) {
                            throw TranscodeException(
                                code = "invalid_output",
                                message = "Verification decoder stalled on staged output.",
                                inputDurationMs = inputDurationMs,
                            )
                        }
                    }
                }
            }

            if (decodedFrames <= 0L || outSampleRate <= 0) {
                throw TranscodeException(
                    code = "invalid_output",
                    message = "Staged AAC output decoded zero audio frames.",
                    inputDurationMs = inputDurationMs,
                )
            }

            val decodedDurationMs = (decodedFrames * 1000L) / outSampleRate
            val reportedDurationMs = if (metaDurationMs > 0L) metaDurationMs else decodedDurationMs

            if (!isDurationWithinTolerance(inputDurationMs, reportedDurationMs, durationToleranceMs)) {
                throw TranscodeException(
                    code = "duration_mismatch",
                    message = "Output duration (${reportedDurationMs}ms) differs from input " +
                        "(${inputDurationMs}ms) by more than ${durationToleranceMs}ms.",
                    durationMs = reportedDurationMs,
                    inputDurationMs = inputDurationMs,
                )
            }

            if (!isDurationWithinTolerance(inputDurationMs, decodedDurationMs, durationToleranceMs)) {
                throw TranscodeException(
                    code = "duration_mismatch",
                    message = "Decoded AAC duration (${decodedDurationMs}ms) differs from input " +
                        "(${inputDurationMs}ms) by more than ${durationToleranceMs}ms.",
                    durationMs = decodedDurationMs,
                    inputDurationMs = inputDurationMs,
                )
            }

            return VerifiedAudio(
                durationMs = reportedDurationMs,
                decodedDurationMs = decodedDurationMs,
                decodedFrames = decodedFrames,
            )
        } finally {
            try {
                decoder?.stop()
            } catch (_: Throwable) {
            }
            try {
                decoder?.release()
            } catch (_: Throwable) {
            }
            try {
                extractor.release()
            } catch (_: Throwable) {
            }
        }
    }

    private fun createAacEncoder(
        sampleRate: Int,
        channels: Int,
        kbps: Int,
    ): MediaCodec {
        val enc = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
        try {
            var targetBitrate = kbps * 1000
            try {
                val caps = enc.codecInfo
                    .getCapabilitiesForType(MediaFormat.MIMETYPE_AUDIO_AAC)
                    ?.audioCapabilities
                val range = caps?.bitrateRange
                if (range != null && targetBitrate > range.upper) {
                    Log.w(
                        TAG,
                        "Clamping AAC bitrate $targetBitrate to codec upper bound ${range.upper}"
                    )
                    targetBitrate = range.upper
                }
            } catch (_: Throwable) {
            }
            val fmt = MediaFormat.createAudioFormat(
                MediaFormat.MIMETYPE_AUDIO_AAC,
                sampleRate,
                channels,
            ).apply {
                setInteger(
                    MediaFormat.KEY_AAC_PROFILE,
                    MediaCodecInfo.CodecProfileLevel.AACObjectLC,
                )
                setInteger(MediaFormat.KEY_BIT_RATE, targetBitrate)
                setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 64 * 1024)
            }
            try {
                enc.configure(fmt, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            } catch (firstErr: Throwable) {
                // AAC-LC frame ceiling is 6144 bits/channel/1024 samples
                // (~6 * sampleRate * channels bps). Mono or low-rate inputs
                // may exceed that ceiling at 320 kbps on FDK-AAC.
                val specCeiling = (6L * sampleRate * channels)
                    .coerceIn(32_000L, Int.MAX_VALUE.toLong()).toInt()
                if (targetBitrate > specCeiling) {
                    Log.w(
                        TAG,
                        "Retrying AAC configure at spec ceiling $specCeiling bps " +
                            "(requested $targetBitrate for ${sampleRate}Hz ${channels}ch)"
                    )
                    fmt.setInteger(MediaFormat.KEY_BIT_RATE, specCeiling)
                    enc.configure(fmt, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                } else {
                    throw firstErr
                }
            }
            enc.start()
            return enc
        } catch (t: Throwable) {
            try {
                enc.release()
            } catch (_: Throwable) {
            }
            throw t
        }
    }

    private fun <T> openCodecWithRetry(
        job: ActiveJob,
        awaitBatteryGate: () -> Boolean,
        factory: () -> T,
    ): T {
        var lastErr: Throwable? = null
        for (attempt in 0 until MAX_CODEC_OPEN_ATTEMPTS) {
            awaitBatteryGate()
            try {
                return factory()
            } catch (t: Throwable) {
                lastErr = t
                Log.w(TAG, "MediaCodec open attempt $attempt failed: ${t.message}")
                if (attempt + 1 < MAX_CODEC_OPEN_ATTEMPTS) {
                    val delayMs = 250L * (1L shl attempt)
                    synchronized(job.pauseLock) {
                        if (!job.cancelled.get()) {
                            try {
                                job.pauseLock.wait(delayMs)
                            } catch (_: InterruptedException) {
                            }
                        }
                    }
                    if (job.cancelled.get()) {
                        throw TranscodeException(
                            code = "cancelled",
                            message = "Transcode cancelled.",
                            cancelled = true,
                        )
                    }
                }
            }
        }
        throw TranscodeException(
            code = "codec_error",
            message = "MediaCodec unavailable after retries: ${lastErr?.message ?: "unknown"}",
        )
    }

    private fun promoteStagedFile(stagedFile: File, outputFile: File) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                Files.move(
                    stagedFile.toPath(),
                    outputFile.toPath(),
                    StandardCopyOption.REPLACE_EXISTING,
                    StandardCopyOption.ATOMIC_MOVE,
                )
                return
            } catch (_: Throwable) {
                // Fall back to standard REPLACE_EXISTING or renameTo below.
            }
            try {
                Files.move(
                    stagedFile.toPath(),
                    outputFile.toPath(),
                    StandardCopyOption.REPLACE_EXISTING,
                )
                return
            } catch (_: Throwable) {
            }
        }
        if (stagedFile.renameTo(outputFile)) return
        // On some older Android filesystems renameTo fails when destination exists.
        if (outputFile.exists() && outputFile.delete() && stagedFile.renameTo(outputFile)) {
            return
        }
        throw TranscodeException(
            code = "invalid_output",
            message = "Failed to move verified output into place: ${outputFile.absolutePath}",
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

    private fun probeDurationUsFallback(path: String): Long {
        val mmr = MediaMetadataRetriever()
        return try {
            mmr.setDataSource(path)
            val ms = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: 0L
            if (ms > 0L) ms * 1000L else 0L
        } catch (_: Throwable) {
            0L
        } finally {
            try {
                mmr.release()
            } catch (_: Throwable) {
            }
        }
    }

    internal fun readBatterySnapshot(
        context: Context,
        intent: Intent? = null,
    ): BatterySnapshot {
        val b = intent ?: try {
            context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        } catch (_: Throwable) {
            null
        }
        val level = b?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = b?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
        val percent = if (level >= 0 && scale > 0) (level * 100) / scale else null
        val pluggedExtra = b?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0
        val plugged = pluggedExtra != 0
        val batteryLowFlag = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            b?.getBooleanExtra(BatteryManager.EXTRA_BATTERY_LOW, false) ?: false
        } else {
            false
        }
        val powerSave = try {
            (context.getSystemService(Context.POWER_SERVICE) as? PowerManager)
                ?.isPowerSaveMode == true
        } catch (_: Throwable) {
            false
        }
        return BatterySnapshot(
            percent = percent,
            plugged = plugged,
            powerSave = powerSave,
            batteryLowFlag = batteryLowFlag,
        )
    }

    // ── Pure, unit-testable policy & PCM helpers ─────────────────────────────

    internal fun shouldPauseForBattery(
        snap: BatterySnapshot,
        floor: Int,
        currentlyPaused: Boolean,
    ): Boolean {
        // D6: never limited to charging; plugging in resumes immediately.
        if (snap.plugged) return false
        if (floor <= 0) return false
        if (snap.powerSave) return true
        val pct = snap.percent
        if (pct != null) {
            return if (!currentlyPaused) {
                pct <= floor
            } else {
                pct < (floor + BATTERY_RESUME_HYSTERESIS).coerceAtMost(100)
            }
        }
        return snap.batteryLowFlag
    }

    internal fun isDurationWithinTolerance(
        inputDurationMs: Long,
        outputDurationMs: Long,
        toleranceMs: Long = DEFAULT_DURATION_TOLERANCE_MS,
    ): Boolean {
        if (inputDurationMs <= 0L || outputDurationMs <= 0L) return false
        return abs(outputDurationMs - inputDurationMs) <= toleranceMs
    }

    internal fun chooseAacChannels(srcChannels: Int): Int =
        if (srcChannels <= 1) 1 else 2

    internal fun chooseAacSampleRate(srcRate: Int): Int {
        if (srcRate <= 8000) return 8000
        if (srcRate > 48000) {
            return if (srcRate % 44100 == 0) 44100 else 48000
        }
        for (rate in STANDARD_AAC_RATES) {
            if (rate == srcRate) return rate
        }
        for (rate in STANDARD_AAC_RATES) {
            if (rate > srcRate) return rate
        }
        return 48000
    }

    private fun bytesPerPcmSample(encoding: Int): Int = when (encoding) {
        AudioFormat.ENCODING_PCM_8BIT -> 1
        AudioFormat.ENCODING_PCM_16BIT -> 2
        ENCODING_PCM_24BIT_PACKED_VAL -> 3
        AudioFormat.ENCODING_PCM_FLOAT, ENCODING_PCM_32BIT_VAL -> 4
        else -> 2
    }

    /**
     * Converts decoded PCM (8/16/24/32-bit int or 32-bit float) and arbitrary
     * channel counts to little-endian signed 16-bit PCM with [dstChannels]
     * (1 or 2) channels for the AAC-LC encoder.
     */
    internal fun convertToPcm16(
        buffer: ByteBuffer,
        encoding: Int,
        srcChannels: Int,
        dstChannels: Int,
    ): ByteArray {
        val channelsIn = srcChannels.coerceAtLeast(1)
        val channelsOut = dstChannels.coerceIn(1, 2)
        val srcOrder = buffer.duplicate().order(ByteOrder.LITTLE_ENDIAN)
        val bytesPerSample = bytesPerPcmSample(encoding)
        val frameBytesIn = channelsIn * bytesPerSample
        val frameCount = srcOrder.remaining() / frameBytesIn
        if (frameCount <= 0) return ByteArray(0)

        // Fast path: already 16-bit LE with matching channel count.
        if (encoding == AudioFormat.ENCODING_PCM_16BIT && channelsIn == channelsOut) {
            val out = ByteArray(frameCount * frameBytesIn)
            srcOrder.get(out)
            return out
        }

        val out = ByteArray(frameCount * channelsOut * 2)
        val outBuf = ByteBuffer.wrap(out).order(ByteOrder.LITTLE_ENDIAN)
        val frameSamples = FloatArray(channelsIn)

        for (f in 0 until frameCount) {
            for (c in 0 until channelsIn) {
                frameSamples[c] = readNormalizedSample(srcOrder, encoding)
            }
            if (channelsOut == 1) {
                var sum = 0f
                for (c in 0 until channelsIn) sum += frameSamples[c]
                outBuf.putShort(floatToPcm16(sum / channelsIn))
            } else {
                // Stereo output from 1, 2, or multi-channel input.
                val left: Float
                val right: Float
                when {
                    channelsIn == 1 -> {
                        left = frameSamples[0]
                        right = frameSamples[0]
                    }
                    channelsIn == 2 -> {
                        left = frameSamples[0]
                        right = frameSamples[1]
                    }
                    channelsIn >= 6 -> {
                        // Standard 5.1 layout: FL, FR, FC, LFE, BL, BR (+ optional sides).
                        val center = frameSamples[2] * 0.7071f
                        var l = frameSamples[0] + center + frameSamples[4] * 0.7071f
                        var r = frameSamples[1] + center + frameSamples[5] * 0.7071f
                        for (c in 6 until channelsIn) {
                            if (c % 2 == 0) l += frameSamples[c] * 0.5f
                            else r += frameSamples[c] * 0.5f
                        }
                        // Soft-normalize to prevent multi-channel clipping.
                        val norm = 1f / 2.4142f
                        left = l * norm
                        right = r * norm
                    }
                    else -> {
                        var l = 0f
                        var r = 0f
                        var lc = 0
                        var rc = 0
                        for (c in 0 until channelsIn) {
                            if (c % 2 == 0) {
                                l += frameSamples[c]
                                lc++
                            } else {
                                r += frameSamples[c]
                                rc++
                            }
                        }
                        left = if (lc > 0) l / lc else 0f
                        right = if (rc > 0) r / rc else left
                    }
                }
                outBuf.putShort(floatToPcm16(left))
                outBuf.putShort(floatToPcm16(right))
            }
        }
        return out
    }

    private fun readNormalizedSample(buf: ByteBuffer, encoding: Int): Float = when (encoding) {
        AudioFormat.ENCODING_PCM_16BIT -> buf.short.toFloat() / 32768f
        AudioFormat.ENCODING_PCM_FLOAT -> buf.float
        AudioFormat.ENCODING_PCM_8BIT -> ((buf.get().toInt() and 0xFF) - 128) / 128f
        ENCODING_PCM_24BIT_PACKED_VAL -> {
            val b0 = buf.get().toInt() and 0xFF
            val b1 = buf.get().toInt() and 0xFF
            val b2 = buf.get().toInt() // sign-extended top byte
            val v = (b2 shl 16) or (b1 shl 8) or b0
            v / 8388608f
        }
        ENCODING_PCM_32BIT_VAL -> buf.int.toFloat() / 2147483648f
        else -> buf.short.toFloat() / 32768f
    }

    private fun floatToPcm16(sample: Float): Short {
        val clamped = sample.coerceIn(-1f, 1f)
        val scaled = (clamped * 32767f).roundToInt()
        return scaled.coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
    }

    /**
     * Streaming resampler for Hi-Res inputs (> 48 kHz) or non-standard rates.
     * Uses exact averaging decimation for clean integer ratios (96->48,
     * 192->48, 88.2->44.1, 176.4->44.1) and phase-continuous linear
     * interpolation for arbitrary ratios.
     */
    internal class LinearResampler(
        private val srcRate: Int,
        private val dstRate: Int,
        private val channels: Int,
    ) {
        private val integerFactor = if (srcRate > dstRate && srcRate % dstRate == 0) {
            srcRate / dstRate
        } else {
            0
        }
        private val decAcc = LongArray(channels)
        private var decCount = 0

        private val ratio = srcRate.toDouble() / dstRate.toDouble()
        private var srcIndex = 0L
        private var nextOutAt = 0.0
        private val prev = ShortArray(channels)
        private val last = ShortArray(channels)

        fun process(pcm16: ByteArray): ByteArray {
            val frameBytes = channels * 2
            val frames = pcm16.size / frameBytes
            if (frames <= 0) return ByteArray(0)
            val inBuf = ByteBuffer.wrap(pcm16).order(ByteOrder.LITTLE_ENDIAN)

            if (integerFactor >= 2) {
                val maxOutFrames = (decCount + frames) / integerFactor
                if (maxOutFrames <= 0) {
                    for (f in 0 until frames) {
                        for (c in 0 until channels) decAcc[c] += inBuf.short.toLong()
                        decCount++
                    }
                    return ByteArray(0)
                }
                val out = ByteArray(maxOutFrames * frameBytes)
                val outBuf = ByteBuffer.wrap(out).order(ByteOrder.LITTLE_ENDIAN)
                for (f in 0 until frames) {
                    for (c in 0 until channels) decAcc[c] += inBuf.short.toLong()
                    decCount++
                    if (decCount == integerFactor) {
                        for (c in 0 until channels) {
                            val avg = (decAcc[c] / integerFactor)
                                .coerceIn(Short.MIN_VALUE.toLong(), Short.MAX_VALUE.toLong())
                            outBuf.putShort(avg.toShort())
                            decAcc[c] = 0L
                        }
                        decCount = 0
                    }
                }
                return out
            }

            // General streaming linear interpolation.
            val estOutFrames = ((frames / ratio) + 4).toInt().coerceAtLeast(1)
            val out = ByteBuffer.allocate(estOutFrames * frameBytes).order(ByteOrder.LITTLE_ENDIAN)
            var outFrames = 0
            var dynOut = out

            for (f in 0 until frames) {
                for (c in 0 until channels) {
                    prev[c] = last[c]
                    last[c] = inBuf.short
                }
                srcIndex++
                while (nextOutAt <= srcIndex) {
                    if (dynOut.remaining() < frameBytes) {
                        val grown = ByteBuffer.allocate(dynOut.capacity() * 2)
                            .order(ByteOrder.LITTLE_ENDIAN)
                        dynOut.flip()
                        grown.put(dynOut)
                        dynOut = grown
                    }
                    val frac = nextOutAt - (srcIndex - 1)
                    for (c in 0 until channels) {
                        val interp = (prev[c] + (last[c] - prev[c]) * frac)
                            .roundToInt()
                            .coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
                        dynOut.putShort(interp.toShort())
                    }
                    outFrames++
                    nextOutAt += ratio
                }
            }
            val result = ByteArray(outFrames * frameBytes)
            dynOut.flip()
            dynOut.get(result)
            return result
        }
    }

    // ── MethodChannel helpers ────────────────────────────────────────────────

    private fun emitProgress(jobId: String, fraction: Double) {
        val clamped = fraction.coerceIn(0.0, 1.0)
        main.post {
            try {
                channel?.invokeMethod(
                    "progress",
                    mapOf("jobId" to jobId, "fraction" to clamped),
                )
            } catch (_: Throwable) {
            }
        }
    }

    private fun emitPauseState(
        jobId: String,
        paused: Boolean,
        reason: String?,
        snap: BatterySnapshot,
    ) {
        main.post {
            try {
                channel?.invokeMethod(
                    "pauseState",
                    mapOf(
                        "jobId" to jobId,
                        "paused" to paused,
                        "reason" to reason,
                        "percent" to snap.percent,
                        "powerSave" to snap.powerSave,
                    ),
                )
            } catch (_: Throwable) {
            }
        }
    }

    private fun failureMap(
        code: String,
        reason: String,
        durationMs: Long? = null,
        inputDurationMs: Long? = null,
        cancelled: Boolean = false,
    ): Map<String, Any?> = mapOf(
        "ok" to false,
        "outputPath" to null,
        "durationMs" to durationMs,
        "inputDurationMs" to inputDurationMs,
        "reason" to reason,
        "code" to code,
        "cancelled" to cancelled,
    )
}
