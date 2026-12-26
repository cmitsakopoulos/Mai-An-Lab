// Runs every scenario of a folder through the app's own PunchProcessor.kt
// (compiled against stubs/). See parity.py for the files.
import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import com.flet.flet_audio_service.Punch
import com.flet.flet_audio_service.PunchClock
import com.flet.flet_audio_service.PunchProcessor
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder

private fun params(text: String): Map<String, Any> = text.split(';').filter { it.isNotBlank() }.associate {
    val (k, v) = it.trim().split('=', limit = 2)
    k to when {
        v == "true" || v == "false" -> v == "true"
        k == "crossoversHz" || k == "amounts" -> v.split(',').filter { n -> n.isNotEmpty() }.map { n -> n.toDouble() }
        else -> v.toDouble()
    }
}

/** What Punch hands its meter, read out of the ring after each buffer. */
private class Readings {
    private val meter = Punch::class.java.getDeclaredField("meter").apply { isAccessible = true }.get(null)
    private fun field(n: String) = meter.javaClass.getDeclaredField(n).apply { isAccessible = true }
    private val count = field("count")
    private val times = field("times").get(meter) as LongArray
    private val counts = field("counts").get(meter) as IntArray
    private val values = field("values").get(meter) as FloatArray
    private var seen = 0
    fun reset() { count.setInt(meter, 0); seen = 0 }
    fun write(out: java.io.PrintWriter) {
        val now = count.getInt(meter)
        // The count folds from 1024 back to 512.
        val fresh = if (now >= seen) now - seen else if (now >= 512 && seen >= 512) now + 512 - seen else now
        for (n in now - fresh until now) {
            val i = Math.floorMod(n, 512)
            val o = i * 26
            val nb = counts[i]
            val row = (0 until nb).map { values[o + it] } + (0 until nb).map { values[o + 8 + it] } +
                (0 until nb).map { values[o + 16 + it] } + listOf(values[o + 24], values[o + 25])
            out.println("${times[i]} $nb ${row.joinToString(" ")}")
        }
        seen = now
    }
}

fun main(args: Array<String>) {
    val readings = Readings()
    for (scenario in File(args[0]).listFiles()!!.filter { it.extension == "scn" }.sorted()) {
        val base = scenario.path.removeSuffix(".scn")
        val input = ByteBuffer.wrap(File("$base.in").readBytes()).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
        val out = ByteBuffer.allocate(input.capacity() * 4).order(ByteOrder.LITTLE_ENDIAN)
        val meter = File("$base.ktm").printWriter()
        var rate = 0; var channels = 0; var chunk = 4096; var pos = 0L
        Punch.params = Punch.Params()
        readings.reset()
        val p = PunchProcessor()
        fun take(b: ByteBuffer) { while (b.hasRemaining()) out.putFloat(b.getFloat()) }
        for (line in scenario.readLines()) {
            val w = line.split(' ', limit = 2)
            when (w[0]) {
                "format" -> {
                    rate = w[1].split(' ')[0].toInt(); channels = w[1].split(' ')[1].toInt()
                    p.configure(AudioProcessor.AudioFormat(rate, channels, C.ENCODING_PCM_FLOAT)); p.flush()
                }
                "buffer" -> chunk = w[1].toInt()
                "params" -> Punch.params = Punch.fromMap(params(w[1]))
                "seek" -> { p.flush(); readings.reset(); pos = w[1].toLong() }
                "feed" -> {
                    var left = w[1].toInt()
                    while (left > 0) {
                        val n = minOf(chunk, left)
                        val b = ByteBuffer.allocateDirect(n * channels * 4).order(ByteOrder.nativeOrder())
                        repeat(n * channels) { b.putFloat(input.get()) }
                        b.flip()
                        PunchClock.queued(pos * 1_000_000L / rate)
                        p.queueInput(b)
                        take(p.getOutput())
                        readings.write(meter)
                        pos += n; left -= n
                    }
                }
            }
        }
        p.queueEndOfStream()
        while (!p.isEnded()) take(p.getOutput())
        meter.close()
        File("$base.kt.out").writeBytes(out.array().copyOf(out.position()))
    }
}
