package com.mitsakopoulos.maianlab.mai_an_lab

import android.content.Context
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.os.Handler
import android.os.Looper
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * Targeted Android instrumentation tests for Search 5.2 C3 ([TranscodeBridge]).
 *
 * Exercises the real production `TranscodeBridge.attach(...)` over
 * `MethodChannel("mai_an/transcode")` on a running Android runtime using real
 * `MediaExtractor`, `MediaCodec`, `MediaMuxer`, `MediaMetadataRetriever`, and
 * `BatteryManager` broadcasts (via `dumpsys battery`):
 * - Generated 16-bit 44.1 kHz stereo WAV -> AAC-LC (320 / 256 / 192 kbps)
 * - Generated 16-bit 44.1 kHz stereo FLAC and 24-bit 96 kHz Hi-Res FLAC -> AAC-LC 320 kbps
 * - Playable AAC-LC verification (MIME, codec decode to PCM, duration within 0.5 s)
 * - Mid-flight cancellation cleaning up staged `.part.m4a` and preserving input bytes
 * - Low-battery pause on unplugged <= 15% and immediate resume on plug-in (D6)
 * - Cancellation while paused on low battery preserving input bytes
 */
@RunWith(AndroidJUnit4::class)
class TranscodeBridgeInstrumentedTest {

    private lateinit var appContext: Context
    private lateinit var workDir: File
    private lateinit var messenger: InProcessBinaryMessenger

    @Before
    fun setUp() {
        appContext = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext
        workDir = File(appContext.cacheDir, "c3_transcode_test_${System.nanoTime()}").apply {
            mkdirs()
        }
        messenger = InProcessBinaryMessenger()
        runOnMainSync {
            TranscodeBridge.attach(messenger, appContext)
        }
    }

    @After
    fun tearDown() {
        resetBattery()
        workDir.deleteRecursively()
    }

    @Test
    fun wavToAacAcrossAllTiersProducesPlayableAacWithinToleranceAndKeepsInput() {
        val wavFile = File(workDir, "tone_44k_stereo.wav")
        writeSineWav(wavFile, sampleRate = 44100, channels = 2, durationSec = 2.0)
        val originalBytes = wavFile.readBytes()

        for (kbps in listOf(320, 256, 192)) {
            val outFile = File(workDir, "out_wav_$kbps.m4a")
            val progressEvents = CopyOnWriteArrayList<Double>()
            messenger.onProgress = { _, frac -> progressEvents.add(frac) }

            val res = invokeToAac(
                jobId = "inst-wav-$kbps",
                inputPath = wavFile.absolutePath,
                outputPath = outFile.absolutePath,
                kbps = kbps,
                pauseOnLowBattery = false,
            )

            assertEquals("kbps=$kbps failed: $res", true, res["ok"])
            assertEquals(outFile.absolutePath, res["outputPath"])
            assertNull(res["reason"])
            assertEquals(false, res["cancelled"])

            val inMs = (res["inputDurationMs"] as Number).toLong()
            val outMs = (res["durationMs"] as Number).toLong()
            assertTrue("Expected ~2000ms input duration, got $inMs", inMs in 1900L..2100L)
            assertTrue(
                "Duration drift ${abs(outMs - inMs)}ms exceeded 500ms",
                abs(outMs - inMs) <= 500L,
            )
            assertTrue("Output file missing or empty", outFile.exists() && outFile.length() > 0L)
            assertTrue("Expected progress callbacks", progressEvents.isNotEmpty())
            assertEquals(1.0, progressEvents.last(), 0.001)
            assertNoStagedFilesLeft()

            // Independently verify output is playable AAC-LC via MediaExtractor + MediaCodec + MMR.
            verifyPlayableAac(outFile, expectedDurationMs = inMs, expectedChannels = 2)
        }

        // Input must survive completely untouched.
        assertTrue(wavFile.exists())
        assertArrayEquals(originalBytes, wavFile.readBytes())
    }

    @Test
    fun flacCdAndHiRes96kToAacProducesPlayableAacWithinToleranceAndKeepsInput() {
        val cdFlac = File(workDir, "tone_cd_44k_16bit.flac")
        writeVerbatimFlac(cdFlac, sampleRate = 44100, channels = 2, bitsPerSample = 16, blocks = 22)
        val cdBytes = cdFlac.readBytes()

        val cdOut = File(workDir, "out_cd_flac_320.m4a")
        val cdRes = invokeToAac(
            jobId = "inst-flac-cd",
            inputPath = cdFlac.absolutePath,
            outputPath = cdOut.absolutePath,
            kbps = 320,
            pauseOnLowBattery = false,
        )
        assertEquals("CD FLAC failed: $cdRes", true, cdRes["ok"])
        val cdInMs = (cdRes["inputDurationMs"] as Number).toLong()
        val cdOutMs = (cdRes["durationMs"] as Number).toLong()
        assertTrue("Expected ~2043ms CD FLAC input, got $cdInMs", cdInMs in 1900L..2200L)
        assertTrue("CD FLAC drift ${abs(cdOutMs - cdInMs)}ms > 500ms", abs(cdOutMs - cdInMs) <= 500L)
        verifyPlayableAac(cdOut, expectedDurationMs = cdInMs, expectedChannels = 2)
        assertArrayEquals(cdBytes, cdFlac.readBytes())

        // 24-bit 96 kHz Hi-Res stereo FLAC -> must downsample cleanly to <= 48 kHz AAC-LC.
        val hiResFlac = File(workDir, "tone_hires_96k_24bit.flac")
        writeVerbatimFlac(hiResFlac, sampleRate = 96000, channels = 2, bitsPerSample = 24, blocks = 47)
        val hiResBytes = hiResFlac.readBytes()

        val hiResOut = File(workDir, "out_hires_flac_320.m4a")
        val hiResRes = invokeToAac(
            jobId = "inst-flac-hires",
            inputPath = hiResFlac.absolutePath,
            outputPath = hiResOut.absolutePath,
            kbps = 320,
            pauseOnLowBattery = false,
        )
        assertEquals("Hi-Res FLAC failed: $hiResRes", true, hiResRes["ok"])
        val hiInMs = (hiResRes["inputDurationMs"] as Number).toLong()
        val hiOutMs = (hiResRes["durationMs"] as Number).toLong()
        assertTrue("Expected ~2005ms Hi-Res FLAC input, got $hiInMs", hiInMs in 1900L..2150L)
        assertTrue("Hi-Res FLAC drift ${abs(hiOutMs - hiInMs)}ms > 500ms", abs(hiOutMs - hiInMs) <= 500L)
        val hiSampleRate = verifyPlayableAac(hiResOut, expectedDurationMs = hiInMs, expectedChannels = 2)
        assertEquals("96 kHz Hi-Res input should resample to 48 kHz AAC-LC", 48000, hiSampleRate)
        assertArrayEquals(hiResBytes, hiResFlac.readBytes())
        assertNoStagedFilesLeft()
    }

    @Test
    fun containerCheckedCopyIsWholeAndMadeFasterThanItPlays() {
        val wavFile = File(workDir, "stream_30s.wav")
        writeSineWav(wavFile, sampleRate = 44100, channels = 2, durationSec = 30.0)
        val outFile = File(workDir, "stream_30s.m4a")

        val startedMs = android.os.SystemClock.elapsedRealtime()
        val res = invokeToAac(
            jobId = "inst-stream",
            inputPath = wavFile.absolutePath,
            outputPath = outFile.absolutePath,
            kbps = 192,
            pauseOnLowBattery = false,
            verify = "container",
        )
        val tookMs = android.os.SystemClock.elapsedRealtime() - startedMs

        assertEquals("Stream copy failed: $res", true, res["ok"])
        verifyPlayableAac(outFile, expectedDurationMs = 30_000L, expectedChannels = 2)
        // Waiting on the codecs per block made this take most of the song.
        assertTrue("30 s of audio took $tookMs ms", tookMs < 10_000L)
        assertNoStagedFilesLeft()
    }

    @Test
    fun midFlightCancelCleansStagedOutputAndPreservesSource() {
        // Generate a longer (20 s) stereo WAV so mid-flight cancellation reliably
        // catches the active transcode loop.
        val longWav = File(workDir, "long_20s.wav")
        writeSineWav(longWav, sampleRate = 44100, channels = 2, durationSec = 20.0)
        val originalBytes = longWav.readBytes()
        val outFile = File(workDir, "cancelled_out.m4a")
        val jobId = "inst-cancel-mid"

        val cancelSent = CountDownLatch(1)
        messenger.onProgress = { id, frac ->
            if (id == jobId && frac > 0.0 && cancelSent.count > 0) {
                cancelSent.countDown()
                invokeCancelAsync(jobId)
            }
        }

        val res = invokeToAac(
            jobId = jobId,
            inputPath = longWav.absolutePath,
            outputPath = outFile.absolutePath,
            kbps = 320,
            pauseOnLowBattery = false,
        )

        assertEquals("Expected cancelled outcome, got: $res", false, res["ok"])
        assertEquals(true, res["cancelled"])
        assertEquals("cancelled", res["code"])
        assertNull(res["outputPath"])
        assertFalse("Cancelled job must not create outputPath", outFile.exists())
        assertNoStagedFilesLeft()
        assertTrue("Input must survive cancellation", longWav.exists())
        assertArrayEquals(originalBytes, longWav.readBytes())
    }

    @Test
    fun lowBatteryPausesUnpluggedAndResumesWhenPluggedIn() {
        val wavFile = File(workDir, "battery_pause.wav")
        writeSineWav(wavFile, sampleRate = 44100, channels = 2, durationSec = 2.0)
        val originalBytes = wavFile.readBytes()
        val outFile = File(workDir, "battery_resumed.m4a")
        val jobId = "inst-battery-resume"

        val pausedLatch = CountDownLatch(1)
        val resumedLatch = CountDownLatch(1)
        val pauseEvents = CopyOnWriteArrayList<Pair<Boolean, String?>>()
        messenger.onPauseState = { id, paused, reason ->
            if (id == jobId) {
                pauseEvents.add(paused to reason)
                if (paused) pausedLatch.countDown() else resumedLatch.countDown()
            }
        }

        // Simulate unplugged 12% battery via Android's real battery service.
        shell("dumpsys battery unplug")
        shell("dumpsys battery set status 3")
        shell("dumpsys battery set level 12")
        Thread.sleep(250)

        val status = invokeBatteryStatus(15)
        assertEquals(true, status["isLow"])
        assertEquals(false, status["plugged"])

        val resultRef = AtomicReference<Map<*, *>>()
        val doneLatch = CountDownLatch(1)
        invokeToAacAsync(
            jobId = jobId,
            inputPath = wavFile.absolutePath,
            outputPath = outFile.absolutePath,
            kbps = 320,
            pauseOnLowBattery = true,
            lowBatteryFloor = 15,
        ) { map ->
            resultRef.set(map)
            doneLatch.countDown()
        }

        assertTrue(
            "Expected TranscodeBridge to emit paused=true on 12% unplugged battery",
            pausedLatch.await(10, TimeUnit.SECONDS),
        )
        assertFalse("Job must stay paused while battery is low", doneLatch.await(400, TimeUnit.MILLISECONDS))
        assertFalse("Output must not exist while paused", outFile.exists())

        // Plug in AC while still at 12%: per D6, charging resumes immediately.
        shell("dumpsys battery set ac 1")
        shell("dumpsys battery set status 2")
        assertTrue(
            "Expected TranscodeBridge to emit paused=false after plug-in",
            resumedLatch.await(10, TimeUnit.SECONDS),
        )
        assertTrue("Expected transcode to finish after resume", doneLatch.await(30, TimeUnit.SECONDS))

        val res = resultRef.get()
        assertNotNull(res)
        assertEquals("Expected ok=true after resume, got $res", true, res!!["ok"])
        assertTrue(outFile.exists() && outFile.length() > 0L)
        assertEquals(true, pauseEvents.first().first)
        assertEquals(false, pauseEvents.last().first)
        verifyPlayableAac(outFile, expectedDurationMs = 2000L, expectedChannels = 2)
        assertArrayEquals(originalBytes, wavFile.readBytes())
        assertNoStagedFilesLeft()
    }

    @Test
    fun cancelWhilePausedOnLowBatteryAbortsImmediatelyAndKeepsSource() {
        val wavFile = File(workDir, "battery_cancel.wav")
        writeSineWav(wavFile, sampleRate = 44100, channels = 2, durationSec = 2.0)
        val originalBytes = wavFile.readBytes()
        val outFile = File(workDir, "battery_cancelled.m4a")
        val jobId = "inst-battery-cancel"

        val pausedLatch = CountDownLatch(1)
        messenger.onPauseState = { id, paused, _ ->
            if (id == jobId && paused) pausedLatch.countDown()
        }

        shell("dumpsys battery unplug")
        shell("dumpsys battery set status 3")
        shell("dumpsys battery set level 10")
        Thread.sleep(250)

        val resultRef = AtomicReference<Map<*, *>>()
        val doneLatch = CountDownLatch(1)
        invokeToAacAsync(
            jobId = jobId,
            inputPath = wavFile.absolutePath,
            outputPath = outFile.absolutePath,
            kbps = 320,
            pauseOnLowBattery = true,
            lowBatteryFloor = 15,
        ) { map ->
            resultRef.set(map)
            doneLatch.countDown()
        }

        assertTrue("Expected pauseState(paused=true)", pausedLatch.await(10, TimeUnit.SECONDS))
        invokeCancelAsync(jobId)
        assertTrue("Expected immediate cancel while paused", doneLatch.await(5, TimeUnit.SECONDS))

        val res = resultRef.get()!!
        assertEquals(false, res["ok"])
        assertEquals(true, res["cancelled"])
        assertEquals("cancelled", res["code"])
        assertFalse(outFile.exists())
        assertNoStagedFilesLeft()
        assertArrayEquals(originalBytes, wavFile.readBytes())
    }

    @Test
    fun lowBatteryPausesUnpluggedAndResumesWhenLevelRecoversAboveHysteresis() {
        val wavFile = File(workDir, "battery_hysteresis.wav")
        writeSineWav(wavFile, sampleRate = 44100, channels = 2, durationSec = 2.0)
        val outFile = File(workDir, "battery_hysteresis.m4a")
        val jobId = "inst-battery-hysteresis"

        val pausedLatch = CountDownLatch(1)
        val resumedLatch = CountDownLatch(1)
        messenger.onPauseState = { id, paused, _ ->
            if (id == jobId) {
                if (paused) pausedLatch.countDown() else resumedLatch.countDown()
            }
        }

        shell("dumpsys battery unplug")
        shell("dumpsys battery set status 3")
        shell("dumpsys battery set level 14")
        Thread.sleep(250)

        val resultRef = AtomicReference<Map<*, *>>()
        val doneLatch = CountDownLatch(1)
        invokeToAacAsync(
            jobId = jobId,
            inputPath = wavFile.absolutePath,
            outputPath = outFile.absolutePath,
            kbps = 320,
            pauseOnLowBattery = true,
            lowBatteryFloor = 15,
        ) { map ->
            resultRef.set(map)
            doneLatch.countDown()
        }

        assertTrue("Expected pauseState(paused=true)", pausedLatch.await(10, TimeUnit.SECONDS))
        // 16% is still below 15 + 2 hysteresis -> stays paused.
        shell("dumpsys battery set level 16")
        assertFalse("Should remain paused at 16% (within hysteresis)", doneLatch.await(400, TimeUnit.MILLISECONDS))

        // 17% reaches floor + 2 -> resumes unplugged (D6: not limited to charging).
        shell("dumpsys battery set level 17")
        assertTrue("Expected resume at 17% unplugged", resumedLatch.await(10, TimeUnit.SECONDS))
        assertTrue("Expected completion after unplugged recovery", doneLatch.await(30, TimeUnit.SECONDS))
        assertEquals(true, resultRef.get()!!["ok"])
        verifyPlayableAac(outFile, expectedDurationMs = 2000L, expectedChannels = 2)
    }

    @Test
    fun corruptInputAndInvalidBitrateFailCleanlyAndKeepInput() {
        val corrupt = File(workDir, "corrupt.flac").apply {
            writeBytes(ByteArray(512) { (it xor 0x5A).toByte() })
        }
        val corruptBytes = corrupt.readBytes()
        val outCorrupt = File(workDir, "corrupt_out.m4a")

        val rCorrupt = invokeToAac(
            jobId = "inst-corrupt",
            inputPath = corrupt.absolutePath,
            outputPath = outCorrupt.absolutePath,
            kbps = 320,
            pauseOnLowBattery = false,
        )
        assertEquals(false, rCorrupt["ok"])
        assertNull(rCorrupt["outputPath"])
        assertFalse(outCorrupt.exists())
        assertNoStagedFilesLeft()
        assertArrayEquals(corruptBytes, corrupt.readBytes())

        val rBadKbps = invokeToAac(
            jobId = "inst-bad-kbps",
            inputPath = corrupt.absolutePath,
            outputPath = File(workDir, "bad_kbps.m4a").absolutePath,
            kbps = 128,
            pauseOnLowBattery = false,
        )
        assertEquals(false, rBadKbps["ok"])
        assertEquals("unsupported_bitrate", rBadKbps["code"])
    }

    // ── Channel invocation helpers ───────────────────────────────────────────

    private fun invokeToAac(
        jobId: String,
        inputPath: String,
        outputPath: String,
        kbps: Int,
        pauseOnLowBattery: Boolean,
        lowBatteryFloor: Int = 15,
        verify: String? = null,
    ): Map<*, *> {
        val latch = CountDownLatch(1)
        val ref = AtomicReference<Map<*, *>>()
        invokeToAacAsync(
            jobId = jobId,
            inputPath = inputPath,
            outputPath = outputPath,
            kbps = kbps,
            pauseOnLowBattery = pauseOnLowBattery,
            lowBatteryFloor = lowBatteryFloor,
            verify = verify,
        ) { map ->
            ref.set(map)
            latch.countDown()
        }
        assertTrue("Timed out waiting for toAac($jobId)", latch.await(60, TimeUnit.SECONDS))
        return ref.get()!!
    }

    private fun invokeToAacAsync(
        jobId: String,
        inputPath: String,
        outputPath: String,
        kbps: Int,
        pauseOnLowBattery: Boolean,
        lowBatteryFloor: Int = 15,
        verify: String? = null,
        onResult: (Map<*, *>) -> Unit,
    ) {
        val args = mapOf(
            "jobId" to jobId,
            "inputPath" to inputPath,
            "outputPath" to outputPath,
            "kbps" to kbps,
            "pauseOnLowBattery" to pauseOnLowBattery,
            "lowBatteryFloor" to lowBatteryFloor,
            "durationToleranceMs" to 500,
            "verify" to verify,
        )
        messenger.invokeFromDart("toAac", args) { reply ->
            onResult(reply as Map<*, *>)
        }
    }

    private fun invokeCancelAsync(jobId: String) {
        messenger.invokeFromDart("cancel", mapOf("jobId" to jobId)) {}
    }

    private fun invokeBatteryStatus(floor: Int): Map<*, *> {
        val latch = CountDownLatch(1)
        val ref = AtomicReference<Map<*, *>>()
        messenger.invokeFromDart("batteryStatus", mapOf("lowBatteryFloor" to floor)) { reply ->
            ref.set(reply as Map<*, *>)
            latch.countDown()
        }
        assertTrue("Timed out waiting for batteryStatus", latch.await(5, TimeUnit.SECONDS))
        return ref.get()!!
    }

    // ── Independent Android playback/decode verifier ─────────────────────────

    private fun verifyPlayableAac(
        file: File,
        expectedDurationMs: Long,
        expectedChannels: Int,
    ): Int {
        val mmr = MediaMetadataRetriever()
        val mmrDurMs: Long
        try {
            mmr.setDataSource(file.absolutePath)
            mmrDurMs = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: 0L
        } finally {
            mmr.release()
        }
        assertTrue(
            "MediaMetadataRetriever duration $mmrDurMs ms vs expected $expectedDurationMs ms",
            mmrDurMs > 0L && abs(mmrDurMs - expectedDurationMs) <= 500L,
        )

        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        try {
            extractor.setDataSource(file.absolutePath)
            var audioIdx = -1
            var fmt: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val f = extractor.getTrackFormat(i)
                val mime = f.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    audioIdx = i
                    fmt = f
                    break
                }
            }
            assertTrue("No audio track in ${file.name}", audioIdx >= 0 && fmt != null)
            assertEquals(MediaFormat.MIMETYPE_AUDIO_AAC, fmt!!.getString(MediaFormat.KEY_MIME))
            val sampleRate = fmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            val channels = fmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            assertEquals(expectedChannels, channels)

            extractor.selectTrack(audioIdx)
            decoder = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_AUDIO_AAC).apply {
                configure(fmt, null, null, 0)
                start()
            }
            val info = MediaCodec.BufferInfo()
            var inDone = false
            var outDone = false
            var decodedBytes = 0L
            while (!outDone) {
                if (!inDone) {
                    val inIdx = decoder.dequeueInputBuffer(10_000L)
                    if (inIdx >= 0) {
                        val buf = decoder.getInputBuffer(inIdx)!!
                        val n = extractor.readSampleData(buf, 0)
                        if (n < 0) {
                            decoder.queueInputBuffer(inIdx, 0, 0, 0L, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inDone = true
                        } else {
                            decoder.queueInputBuffer(inIdx, 0, n, extractor.sampleTime.coerceAtLeast(0L), 0)
                            extractor.advance()
                        }
                    }
                }
                val outIdx = decoder.dequeueOutputBuffer(info, 10_000L)
                if (outIdx >= 0) {
                    decodedBytes += info.size
                    decoder.releaseOutputBuffer(outIdx, false)
                    if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                        outDone = true
                    }
                }
            }
            assertTrue("Decoded zero PCM bytes from ${file.name}", decodedBytes > 0L)
            val decodedMs = (decodedBytes / (channels * 2L)) * 1000L / sampleRate
            assertTrue(
                "Decoded PCM duration $decodedMs ms vs expected $expectedDurationMs ms",
                abs(decodedMs - expectedDurationMs) <= 500L,
            )
            return sampleRate
        } finally {
            try { decoder?.stop() } catch (_: Throwable) {}
            try { decoder?.release() } catch (_: Throwable) {}
            try { extractor.release() } catch (_: Throwable) {}
        }
    }

    private fun assertNoStagedFilesLeft() {
        val staged = workDir.listFiles()?.filter { it.name.endsWith(".part.m4a") }.orEmpty()
        assertTrue("Staged .part.m4a files leaked: $staged", staged.isEmpty())
    }

    private fun shell(cmd: String) {
        val pfd = InstrumentationRegistry.getInstrumentation().uiAutomation.executeShellCommand(cmd)
        pfd.use { fd ->
            java.io.FileInputStream(fd.fileDescriptor).use { it.readBytes() }
        }
    }

    private fun resetBattery() {
        try {
            shell("dumpsys battery reset")
        } catch (_: Throwable) {
        }
    }

    private fun runOnMainSync(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
            return
        }
        val latch = CountDownLatch(1)
        val err = AtomicReference<Throwable?>()
        Handler(Looper.getMainLooper()).post {
            try {
                block()
            } catch (t: Throwable) {
                err.set(t)
            } finally {
                latch.countDown()
            }
        }
        assertTrue("Main thread setup timed out", latch.await(5, TimeUnit.SECONDS))
        err.get()?.let { throw it }
    }

    // ── In-process BinaryMessenger speaking MethodChannel('mai_an/transcode') ─

    private class InProcessBinaryMessenger : BinaryMessenger {
        private val codec = StandardMethodCodec.INSTANCE
        private val main = Handler(Looper.getMainLooper())
        @Volatile
        private var handler: BinaryMessenger.BinaryMessageHandler? = null

        @Volatile
        var onProgress: ((jobId: String, fraction: Double) -> Unit)? = null

        @Volatile
        var onPauseState: ((jobId: String, paused: Boolean, reason: String?) -> Unit)? = null

        override fun send(channel: String, message: ByteBuffer?) {
            send(channel, message, null)
        }

        override fun send(
            channel: String,
            message: ByteBuffer?,
            callback: BinaryMessenger.BinaryReply?,
        ) {
            if (channel != TranscodeBridge.CHANNEL_NAME || message == null) return
            message.rewind()
            val call = codec.decodeMethodCall(message)
            val args = call.arguments as? Map<*, *> ?: return
            val jobId = args["jobId"]?.toString() ?: return
            when (call.method) {
                "progress" -> {
                    val frac = (args["fraction"] as? Number)?.toDouble() ?: return
                    onProgress?.invoke(jobId, frac)
                }
                "pauseState" -> {
                    val paused = args["paused"] == true
                    val reason = args["reason"]?.toString()
                    onPauseState?.invoke(jobId, paused, reason)
                }
            }
            callback?.reply(codec.encodeSuccessEnvelope(null))
        }

        override fun setMessageHandler(
            channel: String,
            handler: BinaryMessenger.BinaryMessageHandler?,
        ) {
            if (channel == TranscodeBridge.CHANNEL_NAME) {
                this.handler = handler
            }
        }

        fun invokeFromDart(
            method: String,
            arguments: Any?,
            onReply: (Any?) -> Unit,
        ) {
            val encoded = codec.encodeMethodCall(MethodCall(method, arguments))
            encoded.rewind()
            main.post {
                val h = handler ?: throw IllegalStateException("No handler attached for $method")
                h.onMessage(encoded) { replyBuf ->
                    if (replyBuf == null) {
                        onReply(null)
                    } else {
                        replyBuf.rewind()
                        onReply(codec.decodeEnvelope(replyBuf))
                    }
                }
            }
        }
    }

    // ── Pure-Kotlin decodable WAV & RFC 9639 VERBATIM FLAC fixture generators ─

    private fun writeSineWav(
        file: File,
        sampleRate: Int,
        channels: Int,
        durationSec: Double,
    ) {
        val totalFrames = (sampleRate * durationSec).roundToInt()
        val dataBytes = totalFrames * channels * 2
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN).apply {
            put("RIFF".toByteArray(Charsets.US_ASCII))
            putInt(36 + dataBytes)
            put("WAVE".toByteArray(Charsets.US_ASCII))
            put("fmt ".toByteArray(Charsets.US_ASCII))
            putInt(16)
            putShort(1) // PCM
            putShort(channels.toShort())
            putInt(sampleRate)
            putInt(sampleRate * channels * 2)
            putShort((channels * 2).toShort())
            putShort(16)
            put("data".toByteArray(Charsets.US_ASCII))
            putInt(dataBytes)
        }
        FileOutputStream(file).use { out ->
            out.write(header.array())
            val chunkFrames = 4096
            val buf = ByteBuffer.allocate(chunkFrames * channels * 2).order(ByteOrder.LITTLE_ENDIAN)
            var frame = 0
            while (frame < totalFrames) {
                val n = minOf(chunkFrames, totalFrames - frame)
                buf.clear()
                for (i in 0 until n) {
                    val sample = (sin(2.0 * PI * 440.0 * (frame + i) / sampleRate) * 16000.0)
                        .roundToInt().toShort()
                    for (c in 0 until channels) {
                        buf.putShort(sample)
                    }
                }
                out.write(buf.array(), 0, n * channels * 2)
                frame += n
            }
        }
    }

    /**
     * Writes a spec-compliant RFC 9639 FLAC file using fixed 4096-sample
     * VERBATIM subframes (supports 16-bit 44.1 kHz and 24-bit 96 kHz stereo)
     * with valid CRC-8 frame headers and CRC-16 frame footers.
     */
    private fun writeVerbatimFlac(
        file: File,
        sampleRate: Int,
        channels: Int,
        bitsPerSample: Int,
        blocks: Int,
    ) {
        val blockSize = 4096
        val totalSamples = blocks.toLong() * blockSize
        val srCode = when (sampleRate) {
            44100 -> 0x09
            48000 -> 0x0A
            96000 -> 0x0B
            else -> throw IllegalArgumentException("Unsupported fixture rate $sampleRate")
        }
        val bpsCode = when (bitsPerSample) {
            16 -> 0x04
            24 -> 0x06
            else -> throw IllegalArgumentException("Unsupported fixture bit depth $bitsPerSample")
        }

        FileOutputStream(file).use { out ->
            // Stream marker
            out.write("fLaC".toByteArray(Charsets.US_ASCII))

            // Last metadata block: STREAMINFO (type 0, length 34)
            out.write(byteArrayOf(0x80.toByte(), 0x00, 0x00, 0x22))
            val si = ByteArray(34)
            si[0] = (blockSize shr 8).toByte()
            si[1] = (blockSize and 0xFF).toByte()
            si[2] = (blockSize shr 8).toByte()
            si[3] = (blockSize and 0xFF).toByte()
            // min/max frame size = 0 (bytes 4..9)
            // 20-bit sampleRate | 3-bit (channels-1) | 5-bit (bps-1) | 36-bit totalSamples
            val packed: Long = (sampleRate.toLong() shl 44) or
                ((channels - 1).toLong() shl 41) or
                ((bitsPerSample - 1).toLong() shl 36) or
                (totalSamples and 0xFFFFFFFFFL)
            for (i in 0 until 8) {
                si[10 + i] = ((packed ushr (56 - i * 8)) and 0xFF).toByte()
            }
            // MD5 signature left as 16 zero bytes (valid unset MD5 per RFC 9639).
            out.write(si)

            var globalSample = 0L
            for (frameNum in 0 until blocks) {
                val frameBuf = ByteArrayOutputStream()
                // Frame header
                frameBuf.write(0xFF)
                frameBuf.write(0xF8) // sync + fixed blocksize
                frameBuf.write((0x0C shl 4) or srCode) // blocksize=4096 + sample rate
                frameBuf.write(((channels - 1) shl 4) or (bpsCode shl 1))
                writeFlacUtf8Number(frameBuf, frameNum.toLong())
                val headerBytes = frameBuf.toByteArray()
                frameBuf.write(flacCrc8(headerBytes))

                // Independent VERBATIM subframe per channel (byte-aligned!).
                for (c in 0 until channels) {
                    frameBuf.write(0x02) // pad=0, type=000001 (VERBATIM), wasted=0
                    for (i in 0 until blockSize) {
                        val phase = 2.0 * PI * 440.0 * (globalSample + i) / sampleRate
                        if (bitsPerSample == 16) {
                            val s = (sin(phase) * 16000.0).roundToInt()
                            frameBuf.write((s shr 8) and 0xFF)
                            frameBuf.write(s and 0xFF)
                        } else {
                            val s = (sin(phase) * 4_000_000.0).roundToInt()
                            frameBuf.write((s shr 16) and 0xFF)
                            frameBuf.write((s shr 8) and 0xFF)
                            frameBuf.write(s and 0xFF)
                        }
                    }
                }
                globalSample += blockSize

                val body = frameBuf.toByteArray()
                val crc16 = flacCrc16(body)
                out.write(body)
                out.write((crc16 shr 8) and 0xFF)
                out.write(crc16 and 0xFF)
            }
        }
    }

    private fun writeFlacUtf8Number(out: ByteArrayOutputStream, value: Long) {
        when {
            value < 0x80 -> out.write(value.toInt())
            value < 0x800 -> {
                out.write((0xC0 or ((value shr 6).toInt() and 0x1F)))
                out.write((0x80 or (value.toInt() and 0x3F)))
            }
            else -> {
                out.write((0xE0 or ((value shr 12).toInt() and 0x0F)))
                out.write((0x80 or ((value shr 6).toInt() and 0x3F)))
                out.write((0x80 or (value.toInt() and 0x3F)))
            }
        }
    }

    private fun flacCrc8(data: ByteArray): Int {
        var crc = 0
        for (b in data) {
            crc = crc xor (b.toInt() and 0xFF)
            for (bit in 0 until 8) {
                crc = if ((crc and 0x80) != 0) {
                    ((crc shl 1) xor 0x07) and 0xFF
                } else {
                    (crc shl 1) and 0xFF
                }
            }
        }
        return crc
    }

    private fun flacCrc16(data: ByteArray): Int {
        var crc = 0
        for (b in data) {
            crc = crc xor ((b.toInt() and 0xFF) shl 8)
            for (bit in 0 until 8) {
                crc = if ((crc and 0x8000) != 0) {
                    ((crc shl 1) xor 0x8005) and 0xFFFF
                } else {
                    (crc shl 1) and 0xFFFF
                }
            }
        }
        return crc
    }
}
