package com.flet.flet_audio_service

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Binder
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import com.maian.soulseek_engine.api.ISoulseekEngine
import com.maian.soulseek_engine.api.ISoulseekEngineCallback
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Mai-An's end of the binder link to the Soulseek engine APK
 * (docs/SOULSEEK_ENGINE_CONTRACT.md, ISoulseekEngine.aidl).
 *
 * - Binds only to [SoulseekBridge.ENGINE_PACKAGE], by explicit package,
 *   and only when [SoulseekBridge.engineIdentity] says it is signed with
 *   Mai-An's key. It asks again once connected, because the package can be
 *   replaced between the check and the bind.
 * - Refuses an engine whose [ISoulseekEngine.apiVersion] isn't [API_VERSION].
 * - Fails closed: if the engine dies or the binding breaks, Dart hears
 *   `ended`/`died` and the link unbinds (no automatic rebind). If Mai-An's
 *   Dart goes away, [shutdown] tells the engine to disconnect first.
 * - Callbacks are accepted only from the engine's own UID.
 *
 * Every engine call runs off the main thread (they are IPC). The login
 * blocks for seconds, so it gets its own thread: a disconnect during a
 * login must reach the engine at once, not queue behind it. API version
 * 2's general `call`s can wait on the network too (a browse, a user's
 * info), so they get their own small pool, never the queue that carries
 * disconnect, search and download.
 */
object SoulseekEngineLink {
    /** Keep in step with ISoulseekEngine.aidl and the engine. */
    const val API_VERSION = 2
    const val ACTION_BIND = "com.maian.soulseek_engine.BIND_ENGINE"
    private const val BIND_TIMEOUT_MS = 10_000L
    private const val EVENT = "soulseekEngineEvent"

    private val main = Handler(Looper.getMainLooper())
    private val calls = Executors.newSingleThreadExecutor { r ->
        Thread(r, "soulseek-engine").apply { isDaemon = true }
    }
    private val generalCalls = Executors.newFixedThreadPool(4) { r ->
        Thread(r, "soulseek-engine-call").apply { isDaemon = true }
    }

    // Main-thread state.
    private var connection: ServiceConnection? = null
    private var boundContext: Context? = null
    private val waiting = mutableListOf<MethodChannel.Result>()
    private var timeout: Runnable? = null

    @Volatile private var engine: ISoulseekEngine? = null
    @Volatile private var engineBinder: IBinder? = null
    @Volatile private var engineUid = -1

    private val death = IBinder.DeathRecipient { main.post { lost("The engine process stopped") } }

    private val callback = object : ISoulseekEngineCallback.Stub() {
        override fun onSearchResponse(id: Int, responseJson: String?) {
            if (fromEngine()) emit(mapOf("kind" to "searchResponse", "id" to id, "json" to responseJson))
        }

        override fun onSearchDone(id: Int, error: String?) {
            if (fromEngine()) emit(mapOf("kind" to "searchDone", "id" to id, "error" to error))
        }

        override fun onTransfer(id: Int, updateJson: String?) {
            if (fromEngine()) emit(mapOf("kind" to "transfer", "id" to id, "json" to updateJson))
        }

        override fun onEnded(reason: String?, message: String?) {
            if (fromEngine()) {
                emit(mapOf("kind" to "ended", "reason" to (reason ?: "kicked"), "message" to message))
            }
        }

        override fun onEvent(type: String?, json: String?) {
            if (fromEngine() && type != null) emit(mapOf("kind" to "event", "type" to type, "json" to json))
        }
    }

    /** Only the bound engine holds our callback, but check who's calling. */
    private fun fromEngine(): Boolean {
        val uid = engineUid
        return uid >= 0 && Binder.getCallingUid() == uid
    }

    private fun emit(args: Map<String, Any?>) = SoulseekBridge.toDart(EVENT, args)

    // ── Dart's calls ─────────────────────────────────────────────────────

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "soulseekEngineBind" -> bind(result)
            "soulseekEngineUnbind" -> {
                unbind()
                result.success(null)
            }
            "soulseekEngineConnect" -> {
                val e = engine ?: return notBound(result)
                val user = call.argument<String>("username") ?: ""
                val pass = call.argument<String>("password") ?: ""
                val port = call.argument<Int>("listenPort") ?: 0
                val net = call.argument<String>("networkId") ?: ""
                Thread({
                    reply(result) { e.connect(user, pass, port, net) }
                }, "soulseek-login").apply { isDaemon = true }.start()
            }
            "soulseekEngineDisconnect" -> run(result) { it.disconnect() }
            "soulseekEngineSetDraining" -> {
                val on = call.argument<Boolean>("on") ?: false
                run(result) { it.setDraining(on) }
            }
            "soulseekEngineSearch" -> {
                val id = call.argument<Int>("id") ?: 0
                val query = call.argument<String>("query") ?: ""
                run(result) { it.search(id, query) }
            }
            "soulseekEngineCancelSearch" -> {
                val id = call.argument<Int>("id") ?: 0
                run(result) { it.cancelSearch(id) }
            }
            "soulseekEngineDownload" -> {
                val id = call.argument<Int>("id") ?: 0
                val user = call.argument<String>("username") ?: ""
                val file = call.argument<String>("filename") ?: ""
                val size = call.argument<Number>("size")?.toLong() ?: 0L
                run(result) { it.download(id, user, file, size) }
            }
            "soulseekEngineCancelDownload" -> {
                val id = call.argument<Int>("id") ?: 0
                run(result) { it.cancelDownload(id) }
            }
            "soulseekEngineGrantStorage" -> grantStorage(result)
            "soulseekEngineCall" -> {
                val e = engine ?: return notBound(result)
                val method = call.argument<String>("method") ?: ""
                val args = call.argument<String>("args") ?: "{}"
                generalCalls.execute { reply(result) { e.call(method, args) } }
            }
            else -> result.notImplemented()
        }
    }

    /**
     * Opens the engine's PermissionActivity: Android's prompt to let the
     * engine read the music the user shares. Only an engine signed with
     * Mai-An's key, by explicit component.
     */
    private fun grantStorage(result: MethodChannel.Result) {
        val ctx = SoulseekBridge.context
            ?: return result.error("unavailable", "Mai-An isn't ready yet.", null)
        if (SoulseekBridge.engineIdentity()["trusted"] != true) {
            return result.error("untrusted",
                "The app installed as the Soulseek engine isn't signed with Mai-An's key.", null)
        }
        val intent = Intent()
            .setClassName(SoulseekBridge.ENGINE_PACKAGE, "${SoulseekBridge.ENGINE_PACKAGE}.PermissionActivity")
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            ctx.startActivity(intent)
            result.success(null)
        } catch (e: Exception) {
            result.error("grant", "Couldn't open the engine's permission prompt: ${e.message}", null)
        }
    }

    private fun notBound(result: MethodChannel.Result) =
        result.error("unbound", "Mai-An isn't connected to the Soulseek engine.", null)

    private fun run(result: MethodChannel.Result, body: (ISoulseekEngine) -> Unit) {
        val e = engine ?: return notBound(result)
        calls.execute { reply(result) { body(e); null } }
    }

    private fun reply(result: MethodChannel.Result, body: () -> Any?) {
        try {
            val v = body()
            main.post { result.success(v) }
        } catch (e: Exception) {
            // DeadObjectException (a RemoteException): the engine is gone.
            main.post { result.error("engine", e.message ?: e.javaClass.simpleName, null) }
        }
    }

    // ── Binding ──────────────────────────────────────────────────────────

    private fun bind(result: MethodChannel.Result) {
        if (engine != null && engineBinder?.isBinderAlive == true) {
            return result.success(mapOf("apiVersion" to API_VERSION))
        }
        val ctx = SoulseekBridge.context
            ?: return result.error("unavailable", "Mai-An isn't ready yet.", null)
        val id = SoulseekBridge.engineIdentity()
        if (id["installed"] != true) {
            return result.error("missing", "The Soulseek engine isn't installed.", null)
        }
        if (id["trusted"] != true) {
            return result.error("untrusted",
                "The app installed as the Soulseek engine isn't signed with Mai-An's key.", null)
        }
        waiting.add(result)
        if (connection != null) return // a bind is already on its way

        val conn = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
                if (connection !== this || binder == null) return
                calls.execute { handshake(this, binder) }
            }

            override fun onServiceDisconnected(name: ComponentName?) {
                if (connection === this) lost("The engine process stopped")
            }

            override fun onBindingDied(name: ComponentName?) {
                if (connection === this) lost("The engine was replaced or stopped")
            }

            override fun onNullBinding(name: ComponentName?) {
                if (connection === this) fail("refused", "The Soulseek engine refused the connection.")
            }
        }
        connection = conn
        boundContext = ctx
        val intent = Intent(ACTION_BIND).setPackage(SoulseekBridge.ENGINE_PACKAGE)
        val ok = try {
            ctx.bindService(intent, conn, Context.BIND_AUTO_CREATE)
        } catch (e: SecurityException) {
            fail("denied", "Android wouldn't let Mai-An connect to the engine: ${e.message}")
            return
        }
        if (!ok) {
            fail("noservice", "The Soulseek engine has no service Mai-An can connect to. " +
                "Update the engine from your Mac.")
            return
        }
        val t = Runnable {
            if (connection === conn && engine == null) {
                fail("timeout", "The Soulseek engine didn't answer.")
            }
        }
        timeout = t
        main.postDelayed(t, BIND_TIMEOUT_MS)
    }

    /** Off the main thread: identity again, version, callback, death watch. */
    private fun handshake(conn: ServiceConnection, binder: IBinder) {
        try {
            val id = SoulseekBridge.engineIdentity()
            if (id["trusted"] != true) {
                main.post { if (connection === conn) fail("untrusted",
                    "The Soulseek engine changed and isn't signed with Mai-An's key.") }
                return
            }
            val e = ISoulseekEngine.Stub.asInterface(binder)
            val version = e.apiVersion()
            if (version != API_VERSION) {
                main.post { if (connection === conn) fail("version",
                    "The Soulseek engine speaks version $version; this Mai-An needs " +
                    "$API_VERSION. Update both from your Mac.") }
                return
            }
            val uid = SoulseekBridge.context?.packageManager
                ?.getApplicationInfo(SoulseekBridge.ENGINE_PACKAGE, 0)?.uid ?: -1
            engineUid = uid
            e.attach(callback)
            binder.linkToDeath(death, 0)
            main.post {
                if (connection !== conn) {
                    runCatching { binder.unlinkToDeath(death, 0) }
                    return@post
                }
                timeout?.let { main.removeCallbacks(it) }
                timeout = null
                engine = e
                engineBinder = binder
                val ws = waiting.toList()
                waiting.clear()
                ws.forEach { it.success(mapOf("apiVersion" to version)) }
            }
        } catch (e: Exception) {
            main.post { if (connection === conn) fail("handshake",
                "Couldn't talk to the Soulseek engine: ${e.message}") }
        }
    }

    /** The bind didn't work out: tell everyone waiting, and let go. */
    private fun fail(code: String, message: String) {
        val ws = waiting.toList()
        waiting.clear()
        unbind()
        ws.forEach { it.error(code, message, null) }
    }

    /** A live link broke: Dart goes offline (fail closed), no rebind. */
    private fun lost(why: String) {
        val wasLive = engine != null
        if (!wasLive && waiting.isNotEmpty()) return fail("died", why)
        unbind()
        if (wasLive) emit(mapOf("kind" to "ended", "reason" to "died", "message" to why))
    }

    /** Main thread. Safe to call twice. */
    fun unbind() {
        timeout?.let { main.removeCallbacks(it) }
        timeout = null
        engineBinder?.let { runCatching { it.unlinkToDeath(death, 0) } }
        engine = null
        engineBinder = null
        engineUid = -1
        val conn = connection ?: return
        val ctx = boundContext
        connection = null
        boundContext = null
        runCatching { ctx?.unbindService(conn) }
    }

    /** Mai-An's Dart is going away: the engine must not stay online. */
    fun shutdown() {
        val e = engine
        if (e != null) calls.execute { runCatching { e.disconnect() } }
        // Unbind after the disconnect has been handed over.
        calls.execute { main.post { unbind() } }
        val ws = waiting.toList()
        waiting.clear()
        ws.forEach { it.error("closed", "Mai-An is closing.", null) }
    }
}
