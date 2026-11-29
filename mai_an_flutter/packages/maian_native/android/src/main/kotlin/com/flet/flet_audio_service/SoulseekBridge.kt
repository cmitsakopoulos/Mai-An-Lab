package com.flet.flet_audio_service

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat

/**
 * The Android half of Mai-An's Soulseek gate (docs/SOULSEEK_INVESTIGATION.md
 * §1 and §2). It never touches the Soulseek network itself. It answers two
 * questions for the Dart session and keeps the user told:
 *
 * - Is this app's default network a VPN right now, and which one? Watched
 *   with registerDefaultNetworkCallback, so a VPN that drops, reconnects or
 *   switches server reaches Dart as a change of networkId.
 * - Can the user see our notifications? Android 13+ hides foreground-service
 *   cards when notifications are off, so the session refuses to go online.
 *
 * The ongoing "online" card is put straight back when swiped away (Android
 * 14+ lets users dismiss ongoing cards).
 */
object SoulseekBridge {
    private const val TAG = "SoulseekBridge"

    const val CHANNEL_STATUS = "soulseek_session"
    const val CHANNEL_ALERTS = "soulseek_alerts"
    const val STATUS_ID = 9900
    const val ALERT_ID = 9901
    private const val ACTION_REQUEST_OFFSET = 100_000
    private const val COLOR = 0xFFFFD60A.toInt()

    const val ACTION_OFFLINE = "com.flet.flet_audio_service.ACTION_SOULSEEK_OFFLINE"
    const val ACTION_DISMISSED = "com.flet.flet_audio_service.ACTION_SOULSEEK_DISMISSED"

    private var appContext: Context? = null
    private var send: ((String, Map<String, Any?>) -> Unit)? = null
    // The FlutterEngine whose Dart owns the session. Another engine
    // attaching (a background isolate) must not take over or clear it.
    private var owner: Any? = null
    private var callback: ConnectivityManager.NetworkCallback? = null
    // Capability updates arrive often (bandwidth estimates and the like);
    // Dart only hears about a change in what the gate reads.
    @Volatile private var lastSent: Map<String, Any?>? = null

    /**
     * The engine APK. Mai-An only ever binds to this package, with an
     * explicit Intent, and only when [engineIdentity] says it is trusted.
     */
    const val ENGINE_PACKAGE = "com.maian.soulseek_engine"

    /**
     * SHA-256 of engine signing certificates trusted besides Mai-An's own
     * key (hex, no separators). Empty: only an engine signed with the same
     * key as Mai-An is trusted, which is the case when both are built here.
     */
    private val PINNED_ENGINE_CERTS: Set<String> = emptySet()

    // The card currently up, so a swipe can put it back.
    @Volatile private var shown: Triple<String, String, Long>? = null

    fun attach(context: Context, engine: Any, toDart: (String, Map<String, Any?>) -> Unit) {
        if (owner != null) return
        owner = engine
        appContext = context
        send = toDart
        // A card left by a process that died is stale: nothing is online.
        clearStatus()
    }

    fun detach(engine: Any) {
        if (owner !== engine) return
        // The Dart that owned the session is gone, so nothing is online:
        // the engine disconnects too (fail closed).
        SoulseekEngineLink.shutdown()
        watch(false)
        clearStatus()
        send = null
        appContext = null
        owner = null
    }

    /** For [SoulseekEngineLink]: the app context while Dart is attached. */
    val context: Context? get() = appContext

    /** For [SoulseekEngineLink]: an event to the Dart that owns the session. */
    fun toDart(method: String, args: Map<String, Any?>) {
        send?.invoke(method, args)
    }

    // ── Network ──────────────────────────────────────────────────────────

    private fun describe(network: Network?, caps: NetworkCapabilities?): Map<String, Any?> {
        if (network == null || caps == null) {
            return mapOf("known" to true, "vpn" to false, "internet" to false,
                "validated" to false, "networkId" to "")
        }
        val id = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M)
            network.networkHandle.toString() else network.toString()
        return mapOf(
            "known" to true,
            "vpn" to caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN),
            "internet" to caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET),
            "validated" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
                caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)),
            "networkId" to id,
        )
    }

    fun networkStatus(): Map<String, Any?> {
        val ctx = appContext ?: return mapOf("known" to false)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return mapOf("known" to false)
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        // activeNetwork is per-app: an app the VPN excludes (split tunnelling)
        // sees the underlying network here, which is exactly the answer we
        // want (no VPN for us means no Soulseek).
        val net = cm.activeNetwork
        return describe(net, net?.let { cm.getNetworkCapabilities(it) })
    }

    fun watch(on: Boolean) {
        val ctx = appContext ?: return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        if (!on) {
            callback?.let { runCatching { cm.unregisterNetworkCallback(it) } }
            callback = null
            lastSent = null
            return
        }
        if (callback != null) return
        lastSent = null
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                report(describe(network, caps))
            }

            override fun onLost(network: Network) {
                report(describe(null, null))
            }
        }
        try {
            cm.registerDefaultNetworkCallback(cb)
            callback = cb
        } catch (e: Exception) {
            Log.w(TAG, "network callback failed: ${e.message}")
        }
    }

    private fun report(status: Map<String, Any?>) {
        if (status == lastSent) return
        lastSent = status
        send?.invoke("soulseekNetwork", status)
    }

    // ── The engine's identity ────────────────────────────────────────────

    /**
     * Is the engine installed, and is it the engine? Any app can claim a
     * package name that isn't taken, so the name proves nothing: only a
     * signature match with Mai-An's own key (or a pinned engine key) does.
     * Mai-An gives the password and the session to nothing else.
     *
     * The binder client must ask again in onServiceConnected (the package
     * can be replaced between this check and the bind) and must bind with
     * an explicit Intent whose package is [ENGINE_PACKAGE].
     */
    fun engineIdentity(): Map<String, Any?> {
        val ctx = appContext ?: return mapOf("installed" to false, "trusted" to false)
        val pm = ctx.packageManager
        val info: PackageInfo = try {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(ENGINE_PACKAGE, 0)
        } catch (e: PackageManager.NameNotFoundException) {
            return mapOf("installed" to false, "trusted" to false)
        }
        val sameKey = pm.checkSignatures(ctx.packageName, ENGINE_PACKAGE) ==
            PackageManager.SIGNATURE_MATCH
        val pinned = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
            PINNED_ENGINE_CERTS.any { hex ->
                runCatching {
                    pm.hasSigningCertificate(ENGINE_PACKAGE, hexBytes(hex),
                        PackageManager.CERT_INPUT_SHA256)
                }.getOrDefault(false)
            }
        val version = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P)
            info.longVersionCode else @Suppress("DEPRECATION") info.versionCode.toLong()
        return mapOf("installed" to true, "trusted" to (sameKey || pinned),
            "package" to ENGINE_PACKAGE, "versionCode" to version)
    }

    private fun hexBytes(hex: String): ByteArray {
        val clean = hex.filter { it.isLetterOrDigit() }
        return ByteArray(clean.length / 2) { i ->
            clean.substring(i * 2, i * 2 + 2).toInt(16).toByte()
        }
    }

    // ── Notifications ────────────────────────────────────────────────────

    private fun ensureChannels(ctx: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (nm.getNotificationChannel(CHANNEL_STATUS) == null) {
            nm.createNotificationChannel(NotificationChannel(
                CHANNEL_STATUS, "Soulseek connection", NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Shown the whole time Mai-An is connected to Soulseek"
                setShowBadge(false)
            })
        }
        if (nm.getNotificationChannel(CHANNEL_ALERTS) == null) {
            nm.createNotificationChannel(NotificationChannel(
                CHANNEL_ALERTS, "Soulseek alerts", NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Going online, going offline, VPN lost"
            })
        }
    }

    fun notificationHealth(): Map<String, Any?> {
        val ctx = appContext ?: return mapOf("enabled" to false)
        ensureChannels(ctx)
        val enabled = NotificationManagerCompat.from(ctx).areNotificationsEnabled()
        var statusOk = enabled
        var alertsOk = enabled
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val s = nm.getNotificationChannel(CHANNEL_STATUS)?.importance
                ?: NotificationManager.IMPORTANCE_NONE
            val a = nm.getNotificationChannel(CHANNEL_ALERTS)?.importance
                ?: NotificationManager.IMPORTANCE_NONE
            // MIN hides the status-bar icon, so the card would be easy to miss.
            statusOk = enabled && s >= NotificationManager.IMPORTANCE_LOW
            alertsOk = enabled && a >= NotificationManager.IMPORTANCE_DEFAULT
        }
        return mapOf("enabled" to enabled, "statusChannelOk" to statusOk,
            "alertsChannelOk" to alertsOk)
    }

    private fun broadcast(ctx: Context, action: String, requestCode: Int): PendingIntent {
        val i = Intent(ctx, NotificationActionReceiver::class.java).setAction(action)
        return PendingIntent.getBroadcast(ctx, requestCode, i,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    fun showStatus(title: String, content: String) {
        val since = shown?.third ?: System.currentTimeMillis()
        shown = Triple(title, content, since)
        post()
    }

    private fun post() {
        val ctx = appContext ?: return
        val (title, content, since) = shown ?: return
        ensureChannels(ctx)
        val b = NotificationCompat.Builder(ctx, CHANNEL_STATUS)
            .setSmallIcon(R.drawable.ic_stat_sync)
            .setColor(COLOR)
            .setColorized(true)
            .setContentTitle(title)
            .setContentText(content)
            .setStyle(NotificationCompat.BigTextStyle().bigText(content))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_STATUS)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setWhen(since)
            .setShowWhen(true)
            .setUsesChronometer(true)
            .setDeleteIntent(broadcast(ctx, ACTION_DISMISSED, STATUS_ID))
            .addAction(R.drawable.ic_stat_sync, "Go offline",
                broadcast(ctx, ACTION_OFFLINE, STATUS_ID + ACTION_REQUEST_OFFSET))
        ProgressNotifications.launchPendingIntent(ctx, STATUS_ID, "soulseek")
            ?.let { b.setContentIntent(it) }
        try {
            NotificationManagerCompat.from(ctx).notify(STATUS_ID, b.build())
        } catch (e: SecurityException) {
            Log.w(TAG, "status card denied: ${e.message}")
        }
    }

    fun clearStatus() {
        shown = null
        val ctx = appContext ?: return
        NotificationManagerCompat.from(ctx).cancel(STATUS_ID)
    }

    fun alert(title: String, content: String) {
        val ctx = appContext ?: return
        ensureChannels(ctx)
        val b = NotificationCompat.Builder(ctx, CHANNEL_ALERTS)
            .setSmallIcon(R.drawable.ic_stat_sync)
            .setColor(COLOR)
            .setContentTitle(title)
            .setContentText(content)
            .setStyle(NotificationCompat.BigTextStyle().bigText(content))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_STATUS)
            .setAutoCancel(true)
        ProgressNotifications.launchPendingIntent(ctx, ALERT_ID, "soulseek")
            ?.let { b.setContentIntent(it) }
        try {
            NotificationManagerCompat.from(ctx).notify(ALERT_ID, b.build())
        } catch (e: SecurityException) {
            Log.w(TAG, "alert denied: ${e.message}")
        }
    }

    fun openNotificationSettings() {
        val ctx = appContext ?: return
        val i = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, ctx.packageName)
        } else {
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                .setData(android.net.Uri.parse("package:${ctx.packageName}"))
        }
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        runCatching { ctx.startActivity(i) }
    }

    // ── From NotificationActionReceiver ──────────────────────────────────

    /** The card was swiped away: put it back while a session is up. */
    fun onDismissed() {
        if (shown == null) return
        if (send == null) {
            // No Dart to own a session: nothing can be online.
            shown = null
            return
        }
        post()
        send?.invoke("notificationAction", mapOf("job" to "soulseek", "action" to "dismissed"))
    }

    fun onGoOffline() {
        if (send == null) {
            clearStatus()
            return
        }
        send?.invoke("notificationAction", mapOf("job" to "soulseek", "action" to "offline"))
    }
}
