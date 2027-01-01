package com.mitsakopoulos.maianlab.mai_an_lab

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.MediaScannerConnection
import android.net.ConnectivityManager
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.net.Inet4Address

/**
 * The app's own method channels (`mai_an/app`, `mai_an/usb`,
 * `mai_an/reachable`), set on the Flutter engine whoever started it: the
 * activity, or [ReachableService] starting the app with no screen (Stay
 * reachable from the Quick Settings tile). Without them a screenless
 * engine couldn't unseal the remote link's key.
 *
 * Calls that need a screen ([activity]) answer false or do nothing
 * without one.
 */
object AppChannels {
    private val main = Handler(Looper.getMainLooper())

    /** The activity on screen, if any (MainActivity sets it). */
    @Volatile var activity: WeakReference<Activity>? = null

    // Process-wide, like the engine: a new activity must release the lock
    // an earlier one took.
    private var multicastLock: WifiManager.MulticastLock? = null

    fun attach(engine: FlutterEngine, context: Context) {
        val app = context.applicationContext
        val messenger = engine.dartExecutor.binaryMessenger

        // The USB cable link to the Mac Companion (no USB debugging).
        val usb = MethodChannel(messenger, "mai_an/usb")
        UsbLink.listener = { status -> usb.invokeMethod("status", status) }
        usb.setMethodCallHandler { call, result ->
            if (call.method == "status") result.success(UsbLink.status())
            else result.notImplemented()
        }
        UsbLink.start(app)

        Reachable.attach(messenger, app)
        LinkWatch.attach(messenger, app)
        Wake.attach(messenger, app)
        TranscodeBridge.attach(messenger, app)
        HapticsBridge.attach(messenger, app)
        // Friend invitation links (maian://friend), taken by Dart.
        FriendLinks.attach(messenger)

        val channel = MethodChannel(messenger, "mai_an/app")
        // Install results arrive on a receiver; Dart hears them here.
        AppUpdates.listener = { status, message, pkg ->
            main.post {
                channel.invokeMethod("appUpdateStatus",
                    mapOf("status" to status, "message" to message, "package" to pkg))
            }
        }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                // Back on the root screen: go to the background like Home,
                // instead of finishing the activity. Music keeps playing
                // and the UI comes back exactly as it was.
                "moveTaskToBack" ->
                    result.success(activity?.get()?.moveTaskToBack(true) ?: false)
                // Timed lyrics, for listeners who ask for it.
                "keepScreenOn" -> {
                    val flag = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                    activity?.get()?.window?.let {
                        if (call.arguments == true) it.addFlags(flag)
                        else it.clearFlags(flag)
                    }
                    result.success(null)
                }
                // How full the phone is, for its row on Devices & Sync.
                "diskRoom" -> result.success(
                    try {
                        val s = android.os.StatFs(
                            android.os.Environment.getExternalStorageDirectory().path)
                        mapOf("free" to s.availableBytes, "total" to s.totalBytes)
                    } catch (e: Exception) {
                        null
                    }
                )
                // Companion discovery (PORT_MAP §1 row 17).
                "defaultRouteIpv4" -> result.success(defaultRouteIpv4(app))
                // Remote link (A5): heavy transfers say when they'd use
                // mobile data. Through a VPN, Android answers for the
                // network underneath.
                "activeNetworkMetered" -> result.success(
                    try {
                        app.getSystemService(ConnectivityManager::class.java)
                            ?.isActiveNetworkMetered ?: false
                    } catch (e: Exception) {
                        false
                    }
                )
                "acquireMulticastLock" -> {
                    acquireMulticastLock(app)
                    result.success(null)
                }
                "releaseMulticastLock" -> {
                    releaseMulticastLock()
                    result.success(null)
                }
                // A file the app saved (a Mac transfer): index it in
                // MediaStore so other apps see it.
                "scanMediaFile" -> {
                    val path = call.arguments as? String
                    if (path != null) {
                        MediaScannerConnection.scanFile(app, arrayOf(path), null, null)
                    }
                    result.success(null)
                }
                // Phone app updates from the Mac Companion.
                "appInfo" -> result.success(AppUpdates.info(app))
                // The Soulseek engine, which ships with app updates.
                "packageInfo" -> {
                    val pkg = call.arguments as? String
                    if (pkg == null) result.error("args", "no package", null)
                    else result.success(AppUpdates.info(app, pkg))
                }
                // A downloaded APK, before it is installed.
                "archiveInfo" -> {
                    val path = call.arguments as? String
                    if (path == null) result.error("args", "no path", null)
                    else Thread {
                        val info = try {
                            AppUpdates.archiveInfo(app, path)
                        } catch (_: Exception) {
                            null
                        }
                        main.post { result.success(info) }
                    }.start()
                }
                "canInstallPackages" -> result.success(AppUpdates.canInstall(app))
                "openInstallSettings" -> {
                    AppUpdates.openInstallSettings(activity?.get() ?: app)
                    result.success(null)
                }
                "installApk" -> {
                    // A path (this app), or {path, package} (the engine).
                    val args = call.arguments
                    val path = (args as? String) ?: ((args as? Map<*, *>)?.get("path") as? String)
                    val pkg = ((args as? Map<*, *>)?.get("package") as? String)
                        ?: app.packageName
                    if (path == null) {
                        result.error("args", "no path", null)
                    } else {
                        Thread {
                            try {
                                AppUpdates.install(app, path, pkg)
                                main.post { result.success(null) }
                            } catch (e: Exception) {
                                main.post { result.error("install", e.message, null) }
                            }
                        }.start()
                    }
                }
                // The remote link's key, sealed by Keystore (KeyVault).
                "sealSecret" -> {
                    val plain = call.arguments as? String
                    if (plain == null) result.error("args", "no secret", null)
                    else try {
                        result.success(KeyVault.seal(plain))
                    } catch (e: Exception) {
                        result.error("keystore", e.message, null)
                    }
                }
                "openSecret" -> {
                    val sealed = call.arguments as? String
                    if (sealed == null) result.error("args", "no secret", null)
                    else result.success(KeyVault.open(sealed))
                }
                // Share a plain text invitation via Android's share sheet (PLAN_FRIENDS P1).
                "shareText" -> {
                    val text = call.arguments as? String
                    if (text.isNullOrEmpty()) {
                        result.success(false)
                    } else {
                        val send = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, text)
                        }
                        val chooser = Intent.createChooser(send, null)
                        val host = activity?.get()
                        if (host != null) {
                            host.startActivity(chooser)
                        } else {
                            chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            app.startActivity(chooser)
                        }
                        result.success(true)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    /**
     * The IPv4 address of the active (default-route) network: what Python's
     * resolve_local_ip learns by "connecting" a UDP socket to 8.8.8.8, which
     * dart:io can't do.
     */
    private fun defaultRouteIpv4(app: Context): String? = try {
        val cm = app.getSystemService(ConnectivityManager::class.java)
        cm?.getLinkProperties(cm.activeNetwork)?.linkAddresses
            ?.map { it.address }
            ?.firstOrNull { it is Inet4Address && !it.isLoopbackAddress }
            ?.hostAddress
    } catch (e: Exception) {
        null
    }

    /** Without it Android drops inbound broadcast datagrams (the Mac's beacons). */
    private fun acquireMulticastLock(app: Context) {
        if (multicastLock?.isHeld == true) return
        try {
            val wifi = app.getSystemService(Context.WIFI_SERVICE) as WifiManager
            multicastLock = wifi.createMulticastLock("MaiAnLab:Discovery").apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (e: Exception) {
            multicastLock = null
        }
    }

    private fun releaseMulticastLock() {
        try {
            multicastLock?.takeIf { it.isHeld }?.release()
        } catch (_: Exception) {
        }
        multicastLock = null
    }
}
