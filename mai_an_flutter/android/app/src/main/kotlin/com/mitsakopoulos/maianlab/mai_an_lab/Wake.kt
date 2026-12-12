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
 * high-priority push) that shows it ("Your computer is reaching this
 * phone"), starts the app's Dart side with no screen, and holds a wake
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
                "status" -> {
                    WakeService.instance?.say(call.arguments as? String ?: "")
                    result.success(null)
                }
                // Still in use: the wake's time limit starts again.
                "keep" -> {
                    WakeService.instance?.keep()
                    result.success(null)
                }
                "done" -> {
                    WakeService.instance?.finish()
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

        @Volatile var instance: WakeService? = null
    }

    private val handler = Handler(Looper.getMainLooper())
    private var wakeLock: PowerManager.WakeLock? = null
    private var engine: FlutterEngine? = null
    private var status = "Opening the link…"

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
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

    fun say(text: String) {
        if (text.isEmpty() || text == status) return
        status = text
        try {
            (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                .notify(NOTIFICATION_ID, build())
        } catch (_: SecurityException) {
        }
    }

    fun finish() {
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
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

    private fun build(): Notification {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL, "Wake-ups", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Shown for the moments your computer reaches this phone."
                    setShowBadge(false)
                })
        }
        val open = Reachable.openSyncIntent(this)?.let {
            PendingIntent.getActivity(this, 9611, it,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        }
        return NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_qs_remote)
            .setContentTitle("Your computer is reaching this phone")
            // The first line collapsed; every line of the link's details
            // expanded (wakeText in wake_session.dart).
            .setContentText(status.substringBefore('\n'))
            .setStyle(NotificationCompat.BigTextStyle().bigText(status))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .setContentIntent(open)
            .build()
    }
}
