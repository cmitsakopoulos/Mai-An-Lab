package com.mitsakopoulos.maianlab.mai_an_lab

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Friend invitation links (`maian://friend?…`, PLAN_FRIENDS P0) handed to
 * Dart on `mai_an/friend_links`.
 *
 * The link holds a one-time token: it is kept in memory only, at most one
 * at a time (the newest wins), never written to prefs or logcat, and only
 * crosses to Dart when Dart asks (`take`), which empties the slot. On a
 * new link Dart is only told that one is `pending`; Dart takes it once the
 * library is open, so a link that cold-started the app waits here rather
 * than race it. `maian://pair` and any other link never land here: the
 * intent filter and [receive] both take scheme `maian`, host `friend`
 * only.
 */
object FriendLinks {
    /** Longer is not a link Mai An made: handed over empty (damaged). */
    const val MAX_LENGTH = 32768

    private var pending: String? = null
    private var channel: MethodChannel? = null

    fun attach(messenger: BinaryMessenger) {
        val ch = MethodChannel(messenger, "mai_an/friend_links")
        ch.setMethodCallHandler { call, result ->
            if (call.method == "take") {
                val link = pending
                pending = null
                result.success(link)
            } else {
                result.notImplemented()
            }
        }
        channel = ch
        // A link that came while no engine listened: Dart takes it when
        // it is ready (it asks on start anyway).
        if (pending != null) ch.invokeMethod("pending", null)
    }

    /** Keeps [intent]'s friend link, if it carries one; true if it did. */
    fun receive(intent: Intent?): Boolean {
        if (intent == null || intent.action != Intent.ACTION_VIEW) return false
        val uri = intent.data ?: return false
        if (!"maian".equals(uri.scheme, ignoreCase = true) ||
            !"friend".equals(uri.host, ignoreCase = true)) return false
        val link = intent.dataString ?: ""
        pending = if (link.length <= MAX_LENGTH) link else ""
        // No link in the call: Dart takes it (and only once it is ready).
        channel?.invokeMethod("pending", null)
        return true
    }
}

/**
 * Where a tapped `maian://friend` link lands (exported, no UI): it keeps
 * the link in [FriendLinks] and brings Mai An's own task forward, then
 * goes. A link opened from a messenger would otherwise start a second
 * MainActivity inside the messenger's task, on the same cached Flutter
 * engine as the first. The link itself is not passed on in an intent.
 */
class FriendLinkActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Not again when Android restores this or replays it from Recents.
        val replay = savedInstanceState != null ||
            ((intent?.flags ?: 0) and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0
        if (!replay) FriendLinks.receive(intent)
        val launch = (packageManager.getLaunchIntentForPackage(packageName)
            ?: Intent(this, MainActivity::class.java))
            .addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP
            )
        startActivity(launch)
        finish()
    }
}
