package com.mitsakopoulos.maianlab.mai_an_lab

import android.app.Activity
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.SharedPreferences
import android.content.pm.ServiceInfo
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import com.ryanheise.audioservice.AudioServicePlugin
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngine.EngineLifecycleListener
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.Date
import org.json.JSONObject

/**
 * Stay reachable (REMOTE_PARITY_PLAN.md, step A4): the phone keeps its
 * remote link to the Mac up with the app closed, so the Mac's changes
 * arrive at once. Off by default; turned on from the Quick Settings tile
 * ("Mai An Remote"), Companion & Sync, or nothing else.
 *
 * While on, [ReachableService] is a foreground service with a notification
 * (Turn off, +1 hour) and keeps the app's Dart side running, starting it
 * with no screen when needed: the link itself lives there.
 *
 * It turns itself off, whichever comes first: after the timer (default
 * 1 h; "never" allowed), when Battery Saver comes on, or when the battery
 * falls below a floor (default 15%). A Saver already on, or a battery
 * already under the floor, when the user turns it on doesn't count: they
 * chose it as things were.
 *
 * The state is here, in its own preferences, because the tile reads it
 * with no Dart running. Dart says whether there is a Mac to reach
 * ([KEY_AVAILABLE]) and what the link is doing ([KEY_INFO]: title, text,
 * lines, short, since, synced, retry; see `reachNotice` in
 * reachability.dart).
 */
object Reachable {
    private const val TAG = "MaiAnReachable"
    private const val PREFS = "maian_reachable"
    private const val KEY_ON = "on"
    private const val KEY_UNTIL = "until"
    private const val KEY_TIMER = "timer_min"
    private const val KEY_FLOOR = "battery_floor"
    private const val KEY_AVAILABLE = "available"
    private const val KEY_INFO = "info"
    private const val KEY_OFF = "off_reason"
    private const val KEY_START_LEVEL = "start_level"
    private const val KEY_START_SAVER = "start_saver"

    const val DEFAULT_TIMER_MIN = 60
    const val DEFAULT_FLOOR = 15
    const val EXTEND_MIN = 60

    private val main = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null

    private fun prefs(c: Context): SharedPreferences =
        c.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun isOn(c: Context) = prefs(c).getBoolean(KEY_ON, false)
    fun available(c: Context) = prefs(c).getBoolean(KEY_AVAILABLE, false)
    /** When it turns itself off (epoch ms), or 0 for never. */
    fun until(c: Context) = prefs(c).getLong(KEY_UNTIL, 0L)
    /** What Dart last said about the link; empty before it has. */
    fun info(c: Context): JSONObject = try {
        JSONObject(prefs(c).getString(KEY_INFO, "") ?: "")
    } catch (_: Exception) {
        JSONObject()
    }
    fun timerMinutes(c: Context) = prefs(c).getInt(KEY_TIMER, DEFAULT_TIMER_MIN)
    fun batteryFloor(c: Context) = prefs(c).getInt(KEY_FLOOR, DEFAULT_FLOOR)

    fun state(c: Context): Map<String, Any?> = mapOf(
        "on" to isOn(c),
        "until" to until(c),
        "available" to available(c),
        "timer_min" to timerMinutes(c),
        "battery_floor" to batteryFloor(c),
        "off_reason" to prefs(c).getString(KEY_OFF, ""),
        // A screen is up: the app was opened, not started by the tile.
        "activity" to (AppChannels.activity?.get() != null),
    )

    /** Dart's side: `mai_an/reachable` on whichever engine runs. */
    fun attach(messenger: BinaryMessenger, app: Context) {
        val ch = MethodChannel(messenger, "mai_an/reachable")
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "state" -> result.success(state(app))
                "turnOn" -> result.success(turnOn(app))
                "turnOff" -> {
                    turnOff(app, "you")
                    result.success(null)
                }
                "extend" -> {
                    extend(app, (call.arguments as? Int) ?: EXTEND_MIN)
                    result.success(null)
                }
                "configure" -> {
                    val a = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                    val e = prefs(app).edit()
                    (a["timer_min"] as? Int)?.let { e.putInt(KEY_TIMER, it.coerceAtLeast(0)) }
                    (a["battery_floor"] as? Int)?.let { e.putInt(KEY_FLOOR, it.coerceIn(0, 90)) }
                    e.apply()
                    changed(app)
                    result.success(state(app))
                }
                "setAvailable" -> {
                    val v = call.arguments as? Boolean ?: false
                    if (v != available(app)) {
                        prefs(app).edit().putBoolean(KEY_AVAILABLE, v).apply()
                        // Unpaired: nothing left to be reachable for.
                        if (!v && isOn(app)) turnOff(app, "unpaired") else changed(app)
                    }
                    result.success(null)
                }
                "setInfo" -> {
                    val v = (call.arguments as? Map<*, *>)?.let { JSONObject(it).toString() } ?: ""
                    if (v != prefs(app).getString(KEY_INFO, "")) {
                        prefs(app).edit().putString(KEY_INFO, v).apply()
                        ReachableService.instance?.refresh()
                        try {
                            TileService.requestListeningState(
                                app, ComponentName(app, ReachableTileService::class.java))
                        } catch (_: Throwable) {
                        }
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /**
     * Turns it on (or restarts the timer). False when there's no Mac to
     * reach, or Android refused the foreground service (the tile then
     * starts it from an activity).
     */
    fun turnOn(c: Context): Boolean {
        val app = c.applicationContext
        if (!available(app)) return false
        val p = prefs(app)
        val timer = timerMinutes(app)
        p.edit()
            .putBoolean(KEY_ON, true)
            .putLong(KEY_UNTIL, if (timer > 0) System.currentTimeMillis() + timer * 60_000L else 0L)
            .putInt(KEY_START_LEVEL, batteryLevel(app)?.first ?: 100)
            .putBoolean(KEY_START_SAVER, powerSave(app))
            .putString(KEY_OFF, "")
            .apply()
        return try {
            ContextCompat.startForegroundService(app, Intent(app, ReachableService::class.java))
            changed(app)
            true
        } catch (t: Throwable) {
            Log.w(TAG, "foreground start refused: ${t.message}")
            p.edit().putBoolean(KEY_ON, false).apply()
            changed(app)
            false
        }
    }

    /** [reason]: you, timer, battery, saver, unpaired, android. */
    fun turnOff(c: Context, reason: String) {
        val app = c.applicationContext
        if (!isOn(app)) return
        Log.i(TAG, "off: $reason")
        prefs(app).edit().putBoolean(KEY_ON, false).putString(KEY_OFF, reason).apply()
        cancelAlarm(app)
        app.stopService(Intent(app, ReachableService::class.java))
        changed(app)
    }

    /** +[minutes] from the later of now and the current end. */
    fun extend(c: Context, minutes: Int) {
        val app = c.applicationContext
        if (!isOn(app)) return
        val u = until(app)
        if (u == 0L) return
        val from = maxOf(u, System.currentTimeMillis())
        prefs(app).edit().putLong(KEY_UNTIL, from + minutes * 60_000L).apply()
        changed(app)
    }

    /** Tells Dart, the tile, the notification and the alarm. */
    fun changed(c: Context) {
        val app = c.applicationContext
        val s = state(app)
        main.post { channel?.invokeMethod("changed", s) }
        ReachableService.instance?.refresh()
        if (isOn(app)) scheduleAlarm(app)
        try {
            TileService.requestListeningState(app, ComponentName(app, ReachableTileService::class.java))
        } catch (_: Throwable) {
        }
    }

    // ── auto-off ────────────────────────────────────────────────────────────

    /** Battery percent and whether it's charging, from the sticky broadcast. */
    fun batteryLevel(c: Context, i: Intent? = null): Pair<Int, Boolean>? {
        val b = i ?: c.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            ?: return null
        val level = b.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = b.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
        if (level < 0 || scale <= 0) return null
        val plugged = b.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0
        return Pair(level * 100 / scale, plugged)
    }

    fun powerSave(c: Context) =
        (c.getSystemService(Context.POWER_SERVICE) as PowerManager).isPowerSaveMode

    /** Called on every battery or Saver change, and by the alarm. */
    fun check(c: Context, battery: Intent? = null) {
        val app = c.applicationContext
        if (!isOn(app)) return
        val p = prefs(app)
        val u = until(app)
        if (u != 0L && System.currentTimeMillis() >= u - 30_000L) {
            turnOff(app, "timer")
            return
        }
        val saver = powerSave(app)
        if (saver && !p.getBoolean(KEY_START_SAVER, false)) {
            turnOff(app, "saver")
            return
        }
        // Saver went off since: turning it on again counts.
        if (!saver && p.getBoolean(KEY_START_SAVER, false)) {
            p.edit().putBoolean(KEY_START_SAVER, false).apply()
        }
        val floor = batteryFloor(app)
        val (level, plugged) = batteryLevel(app, battery) ?: return
        val start = p.getInt(KEY_START_LEVEL, 100)
        if (floor > 0 && !plugged && level < floor && (start >= floor || level < start)) {
            turnOff(app, "battery")
        }
    }

    private fun alarmIntent(c: Context) = PendingIntent.getBroadcast(
        c, 9601,
        Intent(c, ReachableReceiver::class.java).setAction(ReachableReceiver.ACTION_CHECK),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    /** Inexact (no exact-alarm permission), so it may end a few minutes late in Doze. */
    private fun scheduleAlarm(c: Context) {
        val am = c.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val u = until(c)
        if (u == 0L) {
            am.cancel(alarmIntent(c))
            return
        }
        am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, u, alarmIntent(c))
    }

    private fun cancelAlarm(c: Context) {
        (c.getSystemService(Context.ALARM_SERVICE) as AlarmManager).cancel(alarmIntent(c))
    }

    /** "18:40", in the phone's own time format. */
    fun clock(c: Context, ms: Long): String =
        android.text.format.DateFormat.getTimeFormat(c).format(Date(ms))

    /** The notification's Retry: Dart looks for the Mac now. */
    fun retry() {
        main.post { channel?.invokeMethod("retry", null) }
    }

    /** Opens the app on Companion & Sync (the notification router's "sync"). */
    fun openSyncIntent(c: Context): Intent? =
        c.packageManager.getLaunchIntentForPackage(c.packageName)?.apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or
                Intent.FLAG_ACTIVITY_CLEAR_TOP)
            putExtra("navigate_to", "sync")
        }
}

/**
 * The foreground service behind Stay reachable. Type connectedDevice (a
 * network link to the user's Mac), which Android doesn't cap the way it
 * caps dataSync at 6 h a day.
 *
 * It keeps the app's Flutter engine running: it starts it with no screen
 * when the app isn't open, and starts it again if Android destroys it
 * (audio_service drops the engine when the last screen goes and nothing
 * plays).
 *
 * It holds a partial wake lock while on. Without one the phone suspended
 * within a minute of the screen going off: the app's heartbeat, its
 * answers to the Mac's pings and its reconnects all stopped, and the Mac
 * lost the phone at once (2026-12-05). The cost is what a paused player
 * already pays for its 10 minutes, and it is bounded by the timer, the
 * battery floor and Battery Saver.
 */
class ReachableService : Service() {
    companion object {
        private const val TAG = "MaiAnReachable"
        const val NOTIFICATION_ID = 9600
        private const val CHANNEL = "maian_reachable"

        @Volatile var instance: ReachableService? = null
    }

    private val handler = Handler(Looper.getMainLooper())
    private var engine: FlutterEngine? = null
    private var receiver: BroadcastReceiver? = null
    private var wakeLock: PowerManager.WakeLock? = null

    private val engineListener = object : EngineLifecycleListener {
        override fun onPreEngineRestart() {}
        override fun onEngineWillDestroy() {
            engine = null
            // After audio_service has dropped it from its cache.
            handler.postDelayed({ if (instance === this@ReachableService) bootEngine() }, 1000)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
            ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE else 0
        try {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, build(), type)
        } catch (t: Throwable) {
            Log.w(TAG, "startForeground failed: ${t.message}")
            Reachable.turnOff(this, "android")
            stopSelf()
            return START_NOT_STICKY
        }
        if (!Reachable.isOn(this)) {
            stop()
            return START_NOT_STICKY
        }
        instance = this
        listen()
        holdAwake()
        bootEngine()
        Reachable.check(this)
        return START_NOT_STICKY
    }

    private fun bootEngine() {
        if (!Reachable.isOn(this)) return
        try {
            val e = AudioServicePlugin.getFlutterEngine(applicationContext)
            if (e !== engine) {
                engine?.removeEngineLifecycleListener(engineListener)
                engine = e
                AppChannels.attach(e, applicationContext)
                e.addEngineLifecycleListener(engineListener)
            }
        } catch (t: Throwable) {
            Log.w(TAG, "couldn't start the app's engine: ${t.message}")
        }
    }

    private fun holdAwake() {
        if (wakeLock?.isHeld == true) return
        try {
            wakeLock = (getSystemService(Context.POWER_SERVICE) as PowerManager)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "MaiAnLab:reachable")
                .apply { setReferenceCounted(false); acquire() }
        } catch (t: Throwable) {
            Log.w(TAG, "wake lock refused: ${t.message}")
        }
    }

    private fun letSleep() {
        try {
            wakeLock?.takeIf { it.isHeld }?.release()
        } catch (_: Throwable) {
        }
        wakeLock = null
    }

    private fun listen() {
        if (receiver != null) return
        val r = object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) {
                Reachable.check(c, if (i.action == Intent.ACTION_BATTERY_CHANGED) i else null)
            }
        }
        val f = IntentFilter().apply {
            addAction(Intent.ACTION_BATTERY_CHANGED)
            addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
        }
        // System broadcasts: the flag only matters for the API's sake.
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(r, f, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(r, f)
        }
        receiver = r
    }

    fun refresh() {
        if (instance !== this) return
        try {
            (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                .notify(NOTIFICATION_ID, build())
        } catch (e: SecurityException) {
            Log.w(TAG, "notify denied: ${e.message}")
        }
    }

    private fun stop() {
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        handler.removeCallbacksAndMessages(null)
        engine?.removeEngineLifecycleListener(engineListener)
        engine = null
        receiver?.let { try { unregisterReceiver(it) } catch (_: Exception) {} }
        receiver = null
        letSleep()
        // Stopped by Android rather than by us: say so.
        if (Reachable.isOn(this)) Reachable.turnOff(this, "android")
        super.onDestroy()
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        Reachable.turnOff(this, "android")
    }

    private fun build(): Notification {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL, "Stay reachable", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "Shown while your Mac can reach this phone from anywhere."
                    setShowBadge(false)
                })
        }
        val u = Reachable.until(this)
        val ends = if (u == 0L) "On until you turn it off" else "Turns off at ${Reachable.clock(this, u)}"
        val info = Reachable.info(this)
        val title = info.optString("title").ifEmpty { "Looking for your Mac…" }
        val text = info.optString("text")
        val since = info.optLong("since", 0L)
        val synced = info.optLong("synced", 0L)
        val lines = mutableListOf<String>()
        info.optJSONArray("lines")?.let { a -> for (i in 0 until a.length()) lines.add(a.optString(i)) }
        if (synced > 0L) lines.add("Last library sync: ${Reachable.clock(this, synced)}")
        lines.add(ends)
        val open = Reachable.openSyncIntent(this)?.let {
            PendingIntent.getActivity(this, 9602, it,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        }
        val short = if (u == 0L) "" else "until ${Reachable.clock(this, u)}"
        val inbox = NotificationCompat.InboxStyle().setBigContentTitle(title)
        lines.forEach { inbox.addLine(it) }
        val b = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_qs_remote)
            .setSubText("Stay reachable")
            .setContentTitle(title)
            .setContentText(listOf(text, short).filter { it.isNotEmpty() }.joinToString(" · "))
            .setStyle(inbox)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .setContentIntent(open)
            .addAction(0, "Turn off", ReachableReceiver.pending(this, ReachableReceiver.ACTION_OFF))
        // Connected: the header counts up from when, without our updates.
        if (since > 0L) {
            b.setWhen(since).setShowWhen(true).setUsesChronometer(true)
        } else {
            b.setShowWhen(false)
        }
        if (info.optBoolean("retry", false)) {
            b.addAction(0, "Retry now", ReachableReceiver.pending(this, ReachableReceiver.ACTION_RETRY))
        }
        if (u != 0L) {
            b.addAction(0, "+1 hour", ReachableReceiver.pending(this, ReachableReceiver.ACTION_EXTEND))
        }
        return b.build()
    }
}

/** The notification's buttons and the auto-off alarm. Not exported. */
class ReachableReceiver : BroadcastReceiver() {
    companion object {
        const val ACTION_OFF = "com.mitsakopoulos.maianlab.REACHABLE_OFF"
        const val ACTION_EXTEND = "com.mitsakopoulos.maianlab.REACHABLE_EXTEND"
        const val ACTION_CHECK = "com.mitsakopoulos.maianlab.REACHABLE_CHECK"
        const val ACTION_RETRY = "com.mitsakopoulos.maianlab.REACHABLE_RETRY"

        fun pending(c: Context, action: String): PendingIntent = PendingIntent.getBroadcast(
            c, action.hashCode(),
            Intent(c, ReachableReceiver::class.java).setAction(action),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    override fun onReceive(c: Context, i: Intent) {
        when (i.action) {
            ACTION_OFF -> Reachable.turnOff(c, "you")
            ACTION_EXTEND -> Reachable.extend(c, Reachable.EXTEND_MIN)
            ACTION_CHECK -> Reachable.check(c)
            ACTION_RETRY -> Reachable.retry()
        }
    }
}

/**
 * The "Mai An Remote" Quick Settings tile: tap toggles Stay reachable;
 * long-press opens Companion & Sync ([ReachableTileActivity]). With no Mac
 * paired for the remote link, a tap opens Companion & Sync instead.
 */
class ReachableTileService : TileService() {
    override fun onStartListening() {
        super.onStartListening()
        paint()
    }

    override fun onClick() {
        super.onClick()
        val app = applicationContext
        when {
            !Reachable.available(app) -> open(Reachable.openSyncIntent(app))
            Reachable.isOn(app) -> Reachable.turnOff(app, "you")
            // Android may refuse a foreground service started from here;
            // an activity (gone at once) may always start it.
            !Reachable.turnOn(app) ->
                open(Intent(app, ReachableStartActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
        paint()
    }

    private fun open(i: Intent?) {
        if (i == null) return
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(PendingIntent.getActivity(
                this, 9603, i,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(i)
        }
    }

    private fun paint() {
        val t = qsTile ?: return
        val app = applicationContext
        val on = Reachable.isOn(app)
        t.label = "Mai An Remote"
        t.state = if (on) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        if (Build.VERSION.SDK_INT >= 29) {
            val u = Reachable.until(app)
            val link = Reachable.info(app).optString("short")
            t.subtitle = when {
                !Reachable.available(app) -> "Not paired"
                !on -> "Off"
                link.isNotEmpty() -> link
                u == 0L -> "On"
                else -> "Until ${Reachable.clock(app, u)}"
            }
        }
        t.updateTile()
    }
}

/** Long-press on the tile: Companion & Sync. Exported (Android calls it). */
class ReachableTileActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Reachable.openSyncIntent(this)?.let { startActivity(it) }
        finish()
    }
}

/** Starts Stay reachable from an activity, when the tile alone may not. */
class ReachableStartActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Reachable.turnOn(this)
        finish()
    }
}
