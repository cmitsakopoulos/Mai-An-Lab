package com.mitsakopoulos.maianlab.mai_an_lab

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.ServiceInfo
import android.database.Cursor
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import com.flet.flet_audio_service.ProgressNotifications
import com.flet.flet_audio_service.R as PR
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import com.ryanheise.audioservice.AudioServicePlugin
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Wake-ups (PLAN_5.1_NETWORK.md, N3): a computer in the household reaches
 * a sleeping phone through Firebase, the way Gmail and WhatsApp are
 * reached, with no connection of the app's own.
 *
 * The Firebase options come from Mai An's wake gateway (Dart asks it and
 * passes them to [Wake.setup]); there is no google-services.json, so a
 * build without a gateway runs as before, only not wakeable. They are
 * kept here so Firebase starts with the process ([WakeInit]) when a push
 * arrives with nothing else running.
 *
 * A push carries nothing but "wake up". [WakeMessaging] starts
 * [WakeService]: a foreground service (Android allows one from a
 * high-priority push) that shows it (the connection card: "Reaching
 * Studio Mac…", then connected or busy), starts the app's Dart side with no screen, and holds a wake
 * lock while it runs. Dart opens the link, takes what waits, and calls
 * `done`; the service stops by itself after [WakeService.MAX_MS] anyway.
 */
object Wake {
    private const val TAG = "MaiAnWake"
    private const val PREFS = "maian_wake"
    private val main = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null

    fun prefs(c: Context): SharedPreferences =
        c.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** Firebase from the kept options; whether it is up. */
    fun init(c: Context): Boolean {
        val app = c.applicationContext
        try {
            if (FirebaseApp.getApps(app).isNotEmpty()) return true
            val p = prefs(app)
            val appId = p.getString("appId", null) ?: return false
            val opts = FirebaseOptions.Builder()
                .setApplicationId(appId)
                .setApiKey(p.getString("apiKey", "") ?: "")
                .setProjectId(p.getString("projectId", "") ?: "")
                .setGcmSenderId(p.getString("messagingSenderId", "") ?: "")
                .build()
            FirebaseApp.initializeApp(app, opts)
            return true
        } catch (t: Throwable) {
            Log.w(TAG, "Firebase didn't start: ${t.message}")
            return false
        }
    }

    fun attach(messenger: BinaryMessenger, app: Context) {
        val ch = MethodChannel(messenger, "mai_an/wake")
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                // {apiKey, appId, projectId, messagingSenderId} -> token or null.
                "setup" -> {
                    val a = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                    val p = prefs(app)
                    val appId = a["appId"] as? String
                    if (appId.isNullOrEmpty()) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    val changed = p.getString("appId", null) != appId
                    if (changed && FirebaseApp.getApps(app).isNotEmpty()) {
                        // Another project: takes effect at the next start.
                        Log.i(TAG, "Firebase project changed; next start")
                    }
                    p.edit()
                        .putString("appId", appId)
                        .putString("apiKey", a["apiKey"] as? String ?: "")
                        .putString("projectId", a["projectId"] as? String ?: "")
                        .putString("messagingSenderId", a["messagingSenderId"] as? String ?: "")
                        .apply()
                    if (!init(app)) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    try {
                        FirebaseMessaging.getInstance().token
                            .addOnSuccessListener { main.post { result.success(it) } }
                            .addOnFailureListener {
                                Log.w(TAG, "no token: ${it.message}")
                                main.post { result.success(null) }
                            }
                    } catch (t: Throwable) {
                        Log.w(TAG, "no token: ${t.message}")
                        result.success(null)
                    }
                }
                // Whether this start of Dart is a wake (and by when to finish).
                "state" -> result.success(mapOf(
                    "woken" to (WakeService.instance != null),
                    "at" to prefs(app).getLong("woken_at", 0L),
                ))
                // The card's state (wake_session.dart's card()); a plain
                // line from an older Dart side.
                "status" -> {
                    when (val a = call.arguments) {
                        is Map<*, *> -> WakeService.instance?.show(
                            a.entries.associate { "${it.key}" to it.value })
                        is String -> WakeService.instance?.show(mapOf("text" to a))
                    }
                    result.success(null)
                }
                // Still in use: the wake's time limit starts again.
                "keep" -> {
                    WakeService.instance?.keep()
                    result.success(null)
                }
                "done" -> {
                    WakeService.instance?.finish(call.arguments as? String ?: "")
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /** A push came: wake. */
    fun woken(c: Context) {
        val app = c.applicationContext
        prefs(app).edit().putLong("woken_at", System.currentTimeMillis()).apply()
        try {
            ContextCompat.startForegroundService(app, Intent(app, WakeService::class.java))
        } catch (t: Throwable) {
            // Android rations high-priority pushes that never show anything;
            // past that, the computer's queue waits for the next time.
            Log.w(TAG, "couldn't start the wake service: ${t.message}")
        }
        main.post { channel?.invokeMethod("woken", null) }
    }

    fun newToken(token: String) {
        main.post { channel?.invokeMethod("token", token) }
    }

    /** The card's Disconnect: Dart ends the session; false with no Dart. */
    fun disconnect(): Boolean {
        val ch = channel ?: return false
        main.post { ch.invokeMethod("disconnect", null) }
        return true
    }
}

/** Starts Firebase with the process, from the options Dart kept. */
class WakeInit : ContentProvider() {
    override fun onCreate(): Boolean {
        context?.let { Wake.init(it) }
        return true
    }

    override fun query(u: Uri, p: Array<out String>?, s: String?, a: Array<out String>?, o: String?): Cursor? = null
    override fun getType(u: Uri): String? = null
    override fun insert(u: Uri, v: ContentValues?): Uri? = null
    override fun delete(u: Uri, s: String?, a: Array<out String>?): Int = 0
    override fun update(u: Uri, v: ContentValues?, s: String?, a: Array<out String>?): Int = 0
}

/** Firebase's messages: only ever "wake up". */
class WakeMessaging : FirebaseMessagingService() {
    override fun onMessageReceived(message: RemoteMessage) {
        if (message.data["w"] == "1") Wake.woken(this)
    }

    override fun onNewToken(token: String) {
        Wake.newToken(token)
    }
}

/**
 * The few minutes after a wake: shown, the app's Dart side running, the
 * CPU awake while it works.
 */
class WakeService : Service() {
    companion object {
        private const val TAG = "MaiAnWake"
        const val NOTIFICATION_ID = 9610
        private const val CHANNEL = "maian_wake"
        const val MAX_MS = 5 * 60_000L
        private const val ENDED_ID = 9612
        private const val ENDED_MS = 12_000L
        const val ACTION_DISCONNECT = "com.mitsakopoulos.maianlab.WAKE_DISCONNECT"

        @Volatile var instance: WakeService? = null
    }

    private val handler = Handler(Looper.getMainLooper())
    private var wakeLock: PowerManager.WakeLock? = null
    private var engine: FlutterEngine? = null

    /** What the card shows now (wake_session.dart's card()). */
    private var card: Map<String, Any?> = emptyMap()
    private var channelReady = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_DISCONNECT) {
            // Dart stops the computer's jobs, lets the link go and ends the
            // wake; with no Dart side to ask, the wake just ends.
            if (instance == null || !Wake.disconnect()) {
                finish("")
            } else {
                handler.postDelayed({ if (instance === this) finish("") }, 5_000L)
            }
            return START_NOT_STICKY
        }
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
            ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE else 0
        try {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, build(), type)
        } catch (t: Throwable) {
            Log.w(TAG, "startForeground failed: ${t.message}")
            stopSelf()
            return START_NOT_STICKY
        }
        instance = this
        if (wakeLock?.isHeld != true) {
            try {
                wakeLock = (getSystemService(Context.POWER_SERVICE) as PowerManager)
                    .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "MaiAnLab:wake")
                    .apply { setReferenceCounted(false); acquire(MAX_MS + 10_000L) }
            } catch (t: Throwable) {
                Log.w(TAG, "wake lock refused: ${t.message}")
            }
        }
        try {
            val e = AudioServicePlugin.getFlutterEngine(applicationContext)
            if (e !== engine) {
                engine = e
                AppChannels.attach(e, applicationContext)
            }
        } catch (t: Throwable) {
            Log.w(TAG, "couldn't start the app's engine: ${t.message}")
        }
        // Another wake while awake: a fresh few minutes.
        keep()
        return START_NOT_STICKY
    }

    /** Dart is still using the wake: [MAX_MS] from now, not from the push. */
    fun keep() {
        handler.removeCallbacksAndMessages(null)
        handler.postDelayed({ finish() }, MAX_MS)
        try {
            wakeLock?.acquire(MAX_MS + 10_000L)
        } catch (_: Throwable) {
        }
    }

    fun show(next: Map<String, Any?>) {
        if (next == card) return
        card = next
        try {
            (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                .notify(NOTIFICATION_ID, build())
        } catch (_: SecurityException) {
        }
    }

    /**
     * The wake is over. [summary] ("Studio Mac was connected for 4 min",
     * "Disconnected from Studio Mac") stays for a few seconds on a quiet
     * card of its own.
     */
    fun finish(summary: String = "") {
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        if (summary.isNotEmpty()) {
            try {
                val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                ensureChannel(nm)
                nm.notify(ENDED_ID, NotificationCompat.Builder(this, CHANNEL)
                    .setSmallIcon(R.drawable.ic_qs_remote)
                    .setContentTitle(summary)
                    .setOnlyAlertOnce(true)
                    .setSilent(true)
                    .setAutoCancel(true)
                    .setTimeoutAfter(ENDED_MS)
                    .setContentIntent(openIntent())
                    .build())
            } catch (_: Throwable) {
            }
        }
        stopSelf()
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        handler.removeCallbacksAndMessages(null)
        try {
            wakeLock?.takeIf { it.isHeld }?.release()
        } catch (_: Throwable) {
        }
        wakeLock = null
        engine = null
        super.onDestroy()
    }

    override fun onTimeout(startId: Int, fgsType: Int) = finish()

    private fun ensureChannel(nm: NotificationManager) {
        // Created again each time: Android keeps the user's settings and
        // takes the new name and description (it was "Wake-ups").
        if (Build.VERSION.SDK_INT >= 26 && !channelReady) {
            channelReady = true
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL, "Connection", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Shown while one of your computers is connected to this phone."
                    setShowBadge(false)
                })
        }
    }

    private fun openIntent(): PendingIntent? = Reachable.openSyncIntent(this)?.let {
        PendingIntent.getActivity(this, 9611, it,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    private fun disconnectAction(): ProgressNotifications.ExtraAction =
        ProgressNotifications.ExtraAction(
            PR.drawable.ic_action_disconnect, "Disconnect",
            PendingIntent.getService(this, 9613,
                Intent(this, WakeService::class.java).setAction(ACTION_DISCONNECT),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))

    /**
     * The connection card (PLAN_LIVE_NOTIFICATIONS.md, L4), in one of three
     * states: reaching the computer (a moving bar, computer → phone),
     * connected (the link's facts, one a line), or busy with one of the
     * computer's jobs, which then has no card of its own (its bar, icons,
     * chip and Cancel). Disconnect on all three.
     */
    private fun build(): Notification {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        ensureChannel(nm)
        val state = card["state"] as? String ?: "reaching"
        val peer = (card["peer"] as? String)?.takeIf { it.isNotEmpty() } ?: "your computer"
        val title = (card["title"] as? String)?.takeIf { it.isNotEmpty() }
            ?: "Reaching $peer…"
        val text = card["text"] as? String ?: ""
        val lines = (card["lines"] as? List<*>)?.map { "$it" }?.filter { it.isNotEmpty() }
            ?: emptyList()
        val sub = (card["sub"] as? String)?.takeIf { it.isNotEmpty() }
        val from = card["from"] as? String ?: "computer"
        val open = openIntent()
        val disconnect = disconnectAction()

        if (state == "busy" || state == "reaching") {
            val job = card["job"] as? String ?: "wake"
            @Suppress("UNCHECKED_CAST")
            val look = (card["look"] as? Map<String, Any?>)
                ?: mapOf("from" to from, "to" to "phone")
            try {
                return ProgressNotifications.build(
                    this, NOTIFICATION_ID, job, title, text,
                    (card["progress"] as? Number)?.toInt() ?: 0,
                    (card["total"] as? Number)?.toInt() ?: 0,
                    done = false,
                    // The job's own Cancel when busy; reaching has nothing
                    // to cancel but the visit (Disconnect).
                    cancellable = state == "busy",
                    look = look,
                    channelOverride = CHANNEL,
                    extraAction = disconnect,
                    tapOverride = if (state == "busy") null else open,
                    subTextOverride = if (state == "busy") null else peer,
                )
            } catch (t: Throwable) {
                Log.w(TAG, "wake card: ${t.message}")
            }
        }

        val body = listOf(text).plus(lines).filter { it.isNotEmpty() }.distinct()
        return NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_qs_remote)
            .setContentTitle(title)
            .setContentText(text.ifEmpty { lines.firstOrNull() ?: "" })
            .setSubText(sub)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body.joinToString("\n")))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .setContentIntent(open)
            .addAction(disconnect.icon, disconnect.label, disconnect.intent)
            .build()
    }
}
