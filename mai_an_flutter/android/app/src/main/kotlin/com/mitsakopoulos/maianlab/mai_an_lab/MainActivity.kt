package com.mitsakopoulos.maianlab.mai_an_lab

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.media.MediaScannerConnection
import android.net.ConnectivityManager
import android.net.wifi.WifiManager
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address

/**
 * AudioServiceActivity, not FlutterActivity: audio_service keeps the Flutter
 * engine cached, so the Dart isolate (player, queue, controllers) outlives
 * this activity. Playback continues with the activity gone, and reopening the
 * app attaches a new activity to the same engine. (The Flet build patched its
 * generated MainActivity to the same base class at build time.)
 */
class MainActivity : AudioServiceActivity() {
    companion object {
        // Process-wide, like the engine: a new activity must release the
        // lock an earlier one took.
        private var multicastLock: WifiManager.MulticastLock? = null
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        UsbLink.onIntent(intent)
    }

    // singleTop: plugging in while the app is open lands here.
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        UsbLink.onIntent(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // The USB cable link to the Mac Companion (no USB debugging).
        val usb = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "mai_an/usb")
        UsbLink.listener = { status -> usb.invokeMethod("status", status) }
        usb.setMethodCallHandler { call, result ->
            if (call.method == "status") result.success(UsbLink.status())
            else result.notImplemented()
        }
        UsbLink.start(applicationContext)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "mai_an/app")
        // Install results arrive on a receiver; Dart hears them here.
        AppUpdates.listener = { status, message, pkg ->
            runOnUiThread {
                channel.invokeMethod("appUpdateStatus",
                    mapOf("status" to status, "message" to message, "package" to pkg))
            }
        }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                // Back on the root screen: go to the background like Home,
                // instead of finishing the activity. Music keeps playing
                // and the UI comes back exactly as it was.
                "moveTaskToBack" -> result.success(moveTaskToBack(true))
                // Companion discovery (PORT_MAP §1 row 17).
                "defaultRouteIpv4" -> result.success(defaultRouteIpv4())
                "acquireMulticastLock" -> {
                    acquireMulticastLock()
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
                        MediaScannerConnection.scanFile(
                            applicationContext, arrayOf(path), null, null)
                    }
                    result.success(null)
                }
                // Phone app updates from the Mac Companion.
                "appInfo" -> result.success(AppUpdates.info(applicationContext))
                // The Soulseek engine, which ships with app updates.
                "packageInfo" -> {
                    val pkg = call.arguments as? String
                    if (pkg == null) result.error("args", "no package", null)
                    else result.success(AppUpdates.info(applicationContext, pkg))
                }
                "canInstallPackages" ->
                    result.success(AppUpdates.canInstall(applicationContext))
                "openInstallSettings" -> {
                    AppUpdates.openInstallSettings(this)
                    result.success(null)
                }
                "installApk" -> {
                    // A path (this app), or {path, package} (the engine).
                    val args = call.arguments
                    val path = (args as? String) ?: ((args as? Map<*, *>)?.get("path") as? String)
                    val pkg = ((args as? Map<*, *>)?.get("package") as? String)
                        ?: applicationContext.packageName
                    if (path == null) {
                        result.error("args", "no path", null)
                    } else {
                        Thread {
                            try {
                                AppUpdates.install(applicationContext, path, pkg)
                                runOnUiThread { result.success(null) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("install", e.message, null) }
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
                else -> result.notImplemented()
            }
        }
    }

    /**
     * The IPv4 address of the active (default-route) network: what Python's
     * resolve_local_ip learns by "connecting" a UDP socket to 8.8.8.8, which
     * dart:io can't do.
     */
    private fun defaultRouteIpv4(): String? = try {
        val cm = applicationContext.getSystemService(ConnectivityManager::class.java)
        cm?.getLinkProperties(cm.activeNetwork)?.linkAddresses
            ?.map { it.address }
            ?.firstOrNull { it is Inet4Address && !it.isLoopbackAddress }
            ?.hostAddress
    } catch (e: Exception) {
        null
    }

    /** Without it Android drops inbound broadcast datagrams (the Mac's beacons). */
    private fun acquireMulticastLock() {
        if (multicastLock?.isHeld == true) return
        try {
            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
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
