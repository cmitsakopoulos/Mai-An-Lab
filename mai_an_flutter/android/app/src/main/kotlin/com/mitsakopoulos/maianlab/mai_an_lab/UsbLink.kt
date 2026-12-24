package com.mitsakopoulos.maianlab.mai_an_lab

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbAccessory
import android.hardware.usb.UsbManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.Log
import org.json.JSONObject
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * The phone's half of the USB cable link to the Mac Companion, with no USB
 * debugging: the Mac switches the phone into Android Open Accessory mode
 * (what wired Android Auto runs on) and this side opens the accessory.
 *
 * The app's Dart code talks to the Mac as before, over HTTP and WebSocket,
 * only to 127.0.0.1:[port]: each connection made there is carried over the
 * accessory's bulk pipe and the Mac connects it to its own server, which
 * trusts it as a loopback client (as it trusted `adb reverse`).
 *
 * Wire format: mai_an_mac/src/aoa_mux.dart, which documents it. Keep the
 * two in step.
 *
 * Process-wide, like the Flutter engine: the link outlives the activity
 * while the audio service keeps the process.
 */
object UsbLink {
    private const val TAG = "MaiAnUsb"
    const val MANUFACTURER = "Mai An"
    const val MODEL = "Companion"
    private const val ACTION_PERMISSION = "com.mitsakopoulos.maianlab.USB_PERMISSION"

    private const val PAD = 0
    private const val HELLO = 1
    private const val OPEN = 2
    private const val DATA = 3
    private const val CLOSE = 4
    private const val RESET = 5
    private const val ACK = 6
    private const val PING = 7
    private const val BYE = 8
    private const val HELLO_MAGIC = 0x4D414941 // 'MAIA'
    private const val HEADER = 9
    private const val MAX_CHUNK = 16000
    private const val MAX_PAYLOAD = 65536
    private const val MAX_HELLO = 4096
    private const val WINDOW = 256 * 1024
    private const val BATCH = 16384
    private const val PACKET = 512
    private const val PING_MS = 5_000L
    private const val DEAD_MS = 15_000L
    private const val HELLO_MS = 2_000L

    /** Status for Dart; called on the main thread. */
    @Volatile
    var listener: ((Map<String, Any?>) -> Unit)? = null

    private lateinit var app: Context
    private var started = false
    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newCachedThreadPool { r ->
        Thread(r, "MaiAnUsb").apply { isDaemon = true }
    }
    private val timer = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "MaiAnUsbTimer").apply { isDaemon = true }
    }

    @Volatile
    private var session: Session? = null
    private var server: ServerSocket? = null

    /** The accessory a permission dialog was shown for (once per plug-in). */
    /** The accessory we last asked permission for, as [key]: comparing
     *  UsbAccessory objects reads their serials, which throws without
     *  permission. */
    private var asked: String? = null

    private fun key(a: UsbAccessory) = "${a.manufacturer}|${a.model}|${a.version}|${a.uri}"

    @Volatile
    private var status: Map<String, Any?> = mapOf("state" to "off")

    private fun now() = SystemClock.elapsedRealtime()

    fun start(ctx: Context) {
        synchronized(this) {
            if (started) return
            started = true
            app = ctx.applicationContext
        }
        val filter = IntentFilter().apply {
            addAction(UsbManager.ACTION_USB_ACCESSORY_DETACHED)
            addAction(ACTION_PERMISSION)
        }
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) {
                when (i.action) {
                    UsbManager.ACTION_USB_ACCESSORY_DETACHED ->
                        session?.close("unplugged")
                    ACTION_PERMISSION -> io.execute { safely { check() } }
                }
            }
        }
        if (Build.VERSION.SDK_INT >= 33) {
            app.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            app.registerReceiver(receiver, filter)
        }
        timer.scheduleWithFixedDelay({ safely { check() } }, 0, 2, TimeUnit.SECONDS)
        timer.scheduleWithFixedDelay(
            { safely { session?.tick() } }, 500, 500, TimeUnit.MILLISECONDS)
    }

    /** An accessory was attached: opens it now, or says that Mai An isn't
     *  running to do so. */
    fun attached(): Boolean {
        synchronized(this) { if (!started) return false }
        io.execute { safely { check() } }
        return true
    }

    fun status(): Map<String, Any?> = status

    private inline fun safely(f: () -> Unit) {
        try {
            f()
        } catch (e: Throwable) {
            Log.w(TAG, "USB link: $e")
        }
    }

    private fun publish(state: String, detail: String? = null) {
        val s = session
        val m = mapOf(
            "state" to state,
            "detail" to detail,
            "port" to if (state == "live") server?.localPort else null,
            "mac" to s?.peer,
        )
        if (m == status) return
        status = m
        main.post { listener?.invoke(m) }
    }

    @Synchronized
    private fun check() {
        if (session != null) return
        val um = app.getSystemService(UsbManager::class.java) ?: return
        val acc = um.accessoryList?.firstOrNull {
            it.manufacturer == MANUFACTURER && it.model == MODEL
        }
        if (acc == null) {
            asked = null
            publish("off")
            return
        }
        if (!um.hasPermission(acc)) {
            if (asked != key(acc)) {
                asked = key(acc)
                val i = Intent(ACTION_PERMISSION).setPackage(app.packageName)
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
                um.requestPermission(acc, PendingIntent.getBroadcast(app, 0, i, flags))
            }
            publish("permission", "Allow Mai An to use the cable to the Mac")
            return
        }
        val pfd = try {
            um.openAccessory(acc)
        } catch (e: Exception) {
            null
        }
        if (pfd == null) {
            publish("error", "Could not open the cable link")
            return
        }
        ensureServer()
        val s = Session(pfd)
        session = s
        s.begin()
        Log.i(TAG, "USB link opened")
    }

    /** The loopback port the app's connections to the Mac go to. */
    private fun ensureServer() {
        if (server != null) return
        // Explicit IPv4: InetAddress.getLoopbackAddress() returns ::1 on
        // Android, which rejects Dart's 127.0.0.1 connections (ECONNREFUSED).
        val srv = ServerSocket(0, 50, InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1)))
        server = srv
        io.execute {
            while (true) {
                val sock = try {
                    srv.accept()
                } catch (e: IOException) {
                    break
                }
                val s = session
                if (s == null || !s.live) {
                    try { sock.close() } catch (_: IOException) {}
                    continue
                }
                s.openStream(sock)
            }
        }
    }

    private fun u32(v: Int) = byteArrayOf(
        (v ushr 24).toByte(), (v ushr 16).toByte(), (v ushr 8).toByte(), v.toByte())

    private fun readU32(b: ByteArray, o: Int): Long =
        ((b[o].toLong() and 0xff) shl 24) or ((b[o + 1].toLong() and 0xff) shl 16) or
            ((b[o + 2].toLong() and 0xff) shl 8) or (b[o + 3].toLong() and 0xff)

    private val CLOSE_MARK = ByteArray(0)

    private class Stream(val id: Int, val sock: Socket) {
        val toSock = LinkedBlockingQueue<ByteArray>()
        val lock = Object()
        var inflight = 0
        @Volatile var dead = false
        var localDone = false
        var remoteDone = false
    }

    private class Session(val pfd: ParcelFileDescriptor) {
        val input = FileInputStream(pfd.fileDescriptor)
        val output = FileOutputStream(pfd.fileDescriptor)
        val outbox = LinkedBlockingQueue<ByteArray>()
        val streams = ConcurrentHashMap<Int, Stream>()
        val nextId = AtomicInteger(1)
        @Volatile var live = false
        @Volatile var peer: String? = null
        @Volatile var closed = false
        @Volatile var lastRx = 0L
        @Volatile var lastTx = 0L
        private var buf = ByteArray(64 * 1024)
        private var len = 0

        fun begin() {
            lastRx = now()
            publish("waiting", "Waiting for the Mac")
            hello(false)
            io.execute { readLoop() }
            io.execute { writeLoop() }
        }

        fun close(why: String) {
            synchronized(this) {
                if (closed) return
                closed = true
            }
            Log.i(TAG, "USB link closed: $why")
            drop()
            live = false
            try { pfd.close() } catch (_: IOException) {}
            synchronized(UsbLink) { if (session === this) session = null }
            publish("off", why)
            // Still attached (the Mac re-enumerates, or the pipe hiccuped):
            // the next check reopens it.
        }

        // ── outbound ──────────────────────────────────────────────────────

        fun frame(type: Int, id: Int, p: ByteArray? = null, off: Int = 0, n: Int = p?.size ?: 0) {
            if (closed) return
            val f = ByteArray(HEADER + n)
            f[0] = type.toByte()
            u32(id).copyInto(f, 1)
            u32(n).copyInto(f, 5)
            if (p != null) System.arraycopy(p, off, f, HEADER, n)
            outbox.offer(f)
            lastTx = now()
        }

        fun hello(reply: Boolean) {
            val j = JSONObject()
                .put("aoa", 1)
                .put("reply", reply)
                .put("name", Build.MODEL ?: "Phone")
            frame(HELLO, HELLO_MAGIC, j.toString().toByteArray(Charsets.UTF_8))
        }

        private fun writeLoop() {
            val batch = ByteArray(BATCH + 1)
            try {
                while (!closed) {
                    val first = outbox.poll(1, TimeUnit.SECONDS) ?: continue
                    var n = first.size
                    first.copyInto(batch, 0)
                    while (true) {
                        val next = outbox.peek() ?: break
                        if (n + next.size > BATCH) break
                        outbox.poll()
                        next.copyInto(batch, n)
                        n += next.size
                    }
                    // A transfer of whole packets would wait for the next one.
                    if (n % PACKET == 0) batch[n++] = PAD.toByte()
                    output.write(batch, 0, n)
                }
            } catch (e: IOException) {
                close("the cable link broke")
            } catch (_: InterruptedException) {
            }
        }

        fun tick() {
            if (closed) return
            val t = now()
            if (live) {
                if (t - lastRx > DEAD_MS) {
                    Log.i(TAG, "No word from the Mac for ${DEAD_MS / 1000} s")
                    goDown()
                } else if (t - lastTx >= PING_MS && outbox.isEmpty()) {
                    frame(PING, 0)
                }
            } else if (t - lastTx >= HELLO_MS && outbox.isEmpty()) {
                hello(false)
            }
        }

        private fun goDown() {
            drop()
            live = false
            peer = null
            publish("waiting", "Waiting for the Mac")
        }

        // ── inbound ───────────────────────────────────────────────────────

        private fun readLoop() {
            // The accessory driver needs reads of at least 16 KiB.
            val chunk = ByteArray(16384)
            try {
                while (!closed) {
                    val n = input.read(chunk)
                    if (n < 0) throw IOException("end of stream")
                    if (n == 0) continue
                    lastRx = now()
                    feed(chunk, n)
                }
            } catch (e: IOException) {
                close("the cable link closed")
            }
        }

        private fun findHello(from: Int): Int {
            var i = from
            while (i + 5 <= len) {
                if (buf[i].toInt() == HELLO && buf[i + 1].toInt() == 0x4D &&
                    buf[i + 2].toInt() == 0x41 && buf[i + 3].toInt() == 0x49 &&
                    buf[i + 4].toInt() == 0x41
                ) return i
                i++
            }
            return -1
        }

        private fun feed(b: ByteArray, n: Int) {
            if (len + n > buf.size) buf = buf.copyOf(maxOf(buf.size * 2, len + n))
            System.arraycopy(b, 0, buf, len, n)
            len += n
            var off = 0
            while (!closed) {
                if (!live) {
                    val i = findHello(off)
                    if (i < 0) {
                        off = maxOf(off, len - HEADER)
                        break
                    }
                    off = i
                }
                if (len - off < 1) break
                val t = buf[off].toInt() and 0xff
                if (t == PAD) {
                    off++
                    continue
                }
                if (len - off < HEADER) break
                val id = readU32(buf, off + 1)
                val size = readU32(buf, off + 5)
                val bad = t > BYE || size > MAX_PAYLOAD ||
                    (t == HELLO && (id != HELLO_MAGIC.toLong() || size > MAX_HELLO))
                if (bad) {
                    if (live) {
                        Log.w(TAG, "Garbled frame (type $t, $size bytes): resyncing")
                        goDown()
                    }
                    off++
                    continue
                }
                val sz = size.toInt()
                if (len - off < HEADER + sz) break
                val p = buf.copyOfRange(off + HEADER, off + HEADER + sz)
                if (t == HELLO) {
                    if (!onHello(p)) {
                        off++
                        continue
                    }
                } else if (live) {
                    onFrame(t, id.toInt(), p)
                }
                off += HEADER + sz
            }
            if (off > 0) {
                System.arraycopy(buf, off, buf, 0, len - off)
                len -= off
            }
        }

        private fun onHello(p: ByteArray): Boolean {
            val j = try {
                JSONObject(String(p, Charsets.UTF_8))
            } catch (e: Exception) {
                return false
            }
            if (j.optInt("aoa") != 1) return false
            val reply = j.optBoolean("reply")
            if (!reply || !live) drop()
            if (!reply) hello(true)
            peer = j.optString("name").ifEmpty { null }
            if (!live) {
                live = true
                Log.i(TAG, "USB link live with ${peer ?: "the Mac"}")
            }
            publish("live", peer)
            return true
        }

        private fun onFrame(t: Int, id: Int, p: ByteArray) {
            val s = streams[id]
            when (t) {
                PING -> {}
                BYE -> {
                    Log.i(TAG, "The Mac closed the link")
                    goDown()
                }
                OPEN -> frame(RESET, id) // the phone opens, never the Mac
                DATA -> if (s == null) frame(RESET, id) else s.toSock.offer(p)
                CLOSE -> s?.toSock?.offer(CLOSE_MARK)
                RESET -> if (s != null) reset(s, false)
                ACK -> if (s != null && p.size >= 4) {
                    synchronized(s.lock) {
                        s.inflight -= readU32(p, 0).toInt()
                        s.lock.notifyAll()
                    }
                }
            }
        }

        // ── streams ───────────────────────────────────────────────────────

        fun openStream(sock: Socket) {
            val s = Stream(nextId.getAndIncrement(), sock)
            try { sock.tcpNoDelay = true } catch (_: IOException) {}
            streams[s.id] = s
            frame(OPEN, s.id)
            io.execute { pumpOut(s) }
            io.execute { pumpIn(s) }
        }

        /** The app's socket → the Mac, within the window. */
        private fun pumpOut(s: Stream) {
            val b = ByteArray(MAX_CHUNK)
            try {
                val inp = s.sock.getInputStream()
                while (!s.dead) {
                    synchronized(s.lock) {
                        while (s.inflight >= WINDOW && !s.dead) s.lock.wait(1000)
                    }
                    if (s.dead) return
                    val n = inp.read(b)
                    if (n < 0) break
                    if (n == 0) continue
                    synchronized(s.lock) { s.inflight += n }
                    frame(DATA, s.id, b, 0, n)
                }
                if (!s.dead) {
                    frame(CLOSE, s.id)
                    synchronized(s) { s.localDone = true }
                    maybeFinish(s)
                }
            } catch (e: IOException) {
                reset(s, true)
            } catch (_: InterruptedException) {
            }
        }

        /** The Mac → the app's socket, acked once written. */
        private fun pumpIn(s: Stream) {
            try {
                val out = s.sock.getOutputStream()
                while (!s.dead) {
                    val d = s.toSock.poll(1, TimeUnit.SECONDS) ?: continue
                    if (d === CLOSE_MARK) {
                        try { s.sock.shutdownOutput() } catch (_: IOException) {}
                        synchronized(s) { s.remoteDone = true }
                        maybeFinish(s)
                        return
                    }
                    out.write(d)
                    out.flush()
                    if (!s.dead) frame(ACK, s.id, u32(d.size))
                }
            } catch (e: IOException) {
                reset(s, true)
            } catch (_: InterruptedException) {
            }
        }

        private fun maybeFinish(s: Stream) {
            synchronized(s) {
                if (!s.localDone || !s.remoteDone || s.dead) return
                s.dead = true
            }
            try { s.sock.close() } catch (_: IOException) {}
            streams.remove(s.id)
        }

        private fun reset(s: Stream, tell: Boolean) {
            synchronized(s) {
                if (s.dead) return
                s.dead = true
            }
            try { s.sock.close() } catch (_: IOException) {}
            streams.remove(s.id)
            synchronized(s.lock) { s.lock.notifyAll() }
            if (tell && live) frame(RESET, s.id)
        }

        private fun drop() {
            for (s in streams.values.toList()) reset(s, false)
            streams.clear()
        }
    }
}

/** Android opens this when the cable to the Companion connects. It opens
 *  Mai An only when Mai An isn't running yet. */
class UsbAttachActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (!UsbLink.attached()) {
            // As the launcher does, so that its icon comes back to this one.
            packageManager.getLaunchIntentForPackage(packageName)
                ?.let { startActivity(it) }
        }
        finish()
    }
}
