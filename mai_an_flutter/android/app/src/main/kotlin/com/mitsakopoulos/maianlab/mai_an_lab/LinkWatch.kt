package com.mitsakopoulos.maianlab.mai_an_lab

import android.app.usage.UsageStatsManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * What the phone is doing, for the link journal (PLAN_5.1_NETWORK.md, N0):
 * the default network (Wi-Fi, mobile, VPN, none; validated; metered), the
 * screen, Doze (deep and light), Battery Saver and the charger. Each change
 * goes to Dart as `event` on `mai_an/link_watch`; `state` answers the whole
 * picture at once (with the app's standby bucket and whether it is exempt
 * from battery optimisation).
 *
 * Watching only: nothing here changes how the phone behaves. Receivers are
 * registered once per process; a new engine only takes over the channel.
 */
object LinkWatch {
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var channel: MethodChannel? = null
    private var started = false
    private var lastNet: Map<String, Any?>? = null

    // Events from before Dart listened (the process starting with no
    // engine yet), handed over on attach.
    private val early = ArrayList<Map<String, Any?>>()

    fun attach(messenger: BinaryMessenger, context: Context) {
        val app = context.applicationContext
        val ch = MethodChannel(messenger, "mai_an/link_watch")
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "state" -> result.success(state(app))
                // H4: the app's page in Settings, where Battery is.
                "openBattery" -> {
                    val i = Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        android.net.Uri.fromParts("package", app.packageName, null))
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    result.success(runCatching { app.startActivity(i) }.isSuccess)
                }
                else -> result.notImplemented()
            }
        }
        channel = ch
        start(app)
        val held: List<Map<String, Any?>>
        synchronized(early) { held = ArrayList(early); early.clear() }
        held.forEach { send(it) }
    }

    private fun start(app: Context) {
        if (started) return
        started = true
        val f = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED)
            addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
            if (Build.VERSION.SDK_INT >= 33) {
                addAction(PowerManager.ACTION_DEVICE_LIGHT_IDLE_MODE_CHANGED)
            }
            addAction(Intent.ACTION_POWER_CONNECTED)
            addAction(Intent.ACTION_POWER_DISCONNECTED)
        }
        val r = object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) {
                val pm = c.getSystemService(PowerManager::class.java)
                when (i.action) {
                    Intent.ACTION_SCREEN_ON -> emit("screen", mapOf("on" to true))
                    Intent.ACTION_SCREEN_OFF -> emit("screen", mapOf("on" to false))
                    PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED ->
                        emit("idle", mapOf("doze" to (pm?.isDeviceIdleMode ?: false)))
                    PowerManager.ACTION_DEVICE_LIGHT_IDLE_MODE_CHANGED ->
                        if (Build.VERSION.SDK_INT >= 33) {
                            emit("idle", mapOf("light" to (pm?.isDeviceLightIdleMode ?: false)))
                        }
                    PowerManager.ACTION_POWER_SAVE_MODE_CHANGED ->
                        emit("power", mapOf("saver" to (pm?.isPowerSaveMode ?: false)))
                    Intent.ACTION_POWER_CONNECTED ->
                        emit("power", mapOf("charging" to true, "battery" to battery(c)))
                    Intent.ACTION_POWER_DISCONNECTED ->
                        emit("power", mapOf("charging" to false, "battery" to battery(c)))
                }
            }
        }
        if (Build.VERSION.SDK_INT >= 33) {
            app.registerReceiver(r, f, Context.RECEIVER_NOT_EXPORTED)
        } else {
            app.registerReceiver(r, f)
        }
        val cm = app.getSystemService(ConnectivityManager::class.java) ?: return
        try {
            cm.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
                override fun onCapabilitiesChanged(n: Network, caps: NetworkCapabilities) =
                    net(describe(caps, cm.getLinkProperties(n)))
                override fun onLinkPropertiesChanged(n: Network, lp: LinkProperties) {
                    val caps = cm.getNetworkCapabilities(n) ?: return
                    net(describe(caps, lp))
                }
                override fun onLost(n: Network) = net(mapOf("transport" to "none"))
            }, main)
        } catch (e: Exception) {
            emit("net", mapOf("error" to (e.message ?: "$e")))
        }
    }

    /** A network change, sent only when what Dart sees would differ. */
    private fun net(d: Map<String, Any?>) {
        if (d == lastNet) return
        lastNet = d
        emit("net", d)
    }

    private fun describe(caps: NetworkCapabilities, lp: LinkProperties?): Map<String, Any?> {
        val t = when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cell"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_USB) -> "usb"
            else -> "other"
        }
        return mapOf(
            "transport" to t,
            // Through a VPN, what carries it.
            "under" to if (t == "vpn") when {
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cell"
                else -> null
            } else null,
            "validated" to caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED),
            "metered" to !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED),
            "captive_portal" to caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_CAPTIVE_PORTAL),
            "iface" to lp?.interfaceName,
        )
    }

    private fun battery(c: Context): Int? =
        c.getSystemService(BatteryManager::class.java)
            ?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
            ?.takeIf { it in 0..100 }

    fun state(app: Context): Map<String, Any?> {
        val pm = app.getSystemService(PowerManager::class.java)
        val bucket = if (Build.VERSION.SDK_INT >= 28) {
            when (app.getSystemService(UsageStatsManager::class.java)?.appStandbyBucket) {
                UsageStatsManager.STANDBY_BUCKET_ACTIVE -> "active"
                UsageStatsManager.STANDBY_BUCKET_WORKING_SET -> "working_set"
                UsageStatsManager.STANDBY_BUCKET_FREQUENT -> "frequent"
                UsageStatsManager.STANDBY_BUCKET_RARE -> "rare"
                UsageStatsManager.STANDBY_BUCKET_RESTRICTED -> "restricted"
                null -> null
                else -> "other"
            }
        } else null
        return mapOf(
            "screen" to (pm?.isInteractive ?: true),
            "doze" to (pm?.isDeviceIdleMode ?: false),
            "light" to if (Build.VERSION.SDK_INT >= 33) pm?.isDeviceLightIdleMode else null,
            "saver" to (pm?.isPowerSaveMode ?: false),
            "exempt" to (pm?.isIgnoringBatteryOptimizations(app.packageName) ?: false),
            "bucket" to bucket,
            // Battery set to Restricted: long jobs get stopped off screen.
            "restricted" to if (Build.VERSION.SDK_INT >= 28)
                app.getSystemService(android.app.ActivityManager::class.java)
                    ?.isBackgroundRestricted else null,
            "battery" to battery(app),
            "net" to lastNet,
            "sdk" to Build.VERSION.SDK_INT,
        )
    }

    private fun emit(kind: String, data: Map<String, Any?>) {
        val e = mapOf("kind" to kind, "data" to data, "at" to System.currentTimeMillis())
        if (channel == null) {
            synchronized(early) { if (early.size < 200) early.add(e) }
            return
        }
        send(e)
    }

    private fun send(e: Map<String, Any?>) {
        main.post { channel?.invokeMethod("event", e) }
    }
}
