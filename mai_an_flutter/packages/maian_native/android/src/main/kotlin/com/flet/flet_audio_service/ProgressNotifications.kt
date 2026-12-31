package com.flet.flet_audio_service

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat

/**
 * Modern, visually appealing Android progress notifications for long-running
 * background tasks (Downloads, Device Sync, DSP Analysis, Metadata Sync).
 *
 * Provides:
 * - Granular notification channels with silent LOW importance.
 * - Dynamic color accents and tailored vector silhouette icons per job.
 * - Structured text hierarchy: setSubText (category/ETA), setContentTitle (milestone), setContentText (details).
 * - Inline [Cancel] action button with PendingIntent to NotificationActionReceiver.
 * - Swipe-away dismissal tracking via deleteIntent.
 * - Deep-link navigation via tap intent.
 * - Robust Android 14/15/16 compatibility with graceful fallback.
 */
object ProgressNotifications {
    private const val TAG = "FletProgressNotifs"

    const val CHANNEL_DOWNLOADS = "channel_downloads"
    const val CHANNEL_SYNC = "channel_sync"
    const val CHANNEL_DSP = "channel_dsp"
    const val CHANNEL_METADATA = "channel_metadata"
    const val CHANNEL_FALLBACK = "library_tasks"
    // App and engine updates downloading (PLAN_LIVE_NOTIFICATIONS.md, L5).
    const val CHANNEL_UPDATES = "channel_updates"
    // One-shot cards that aren't progress: results that need a decision
    // (failed downloads, unanalysed tracks, a track that wouldn't play) are
    // quiet; the alerts channel is for things worth a sound (the Mac has
    // tracks waiting). Separate channels so either can be muted alone.
    const val CHANNEL_RESULTS = "task_results"
    const val CHANNEL_ALERTS = "alerts"
    // The app's messages since they left the screen (PLAN_NOTIFICATIONS.md,
    // N): what a tap did ("Plays next", Undo), and what went wrong. Both pop
    // up while the app is open (high importance) and make no sound; the
    // user can turn either down in Android's settings.
    const val CHANNEL_CONFIRM = "confirmations"
    const val CHANNEL_PROBLEMS = "problems"
    // Friends (PLAN_5.3_TOGETHER.md, T5): messages, songs, invites. They
    // make a sound, like any messaging app; each kind can be switched off
    // in Mai An, and the whole channel in Android's settings.
    const val CHANNEL_FRIENDS = "friends"
    const val REPLY_KEY = "friend_reply_text"

    // A done card with an action button stays until dismissed or acted on;
    // a plain summary still clears itself.
    private const val SUMMARY_TIMEOUT_MS = 12_000L
    // Request-code offset so an action's PendingIntent never collides with
    // the same notification's tap PendingIntent (same id → same request code
    // → FLAG_UPDATE_CURRENT would overwrite one with the other).
    private const val ACTION_REQUEST_OFFSET = 100_000
    private const val REPLY_REQUEST_OFFSET = 200_000

    // build() runs on every progress tick; creating five channels there was
    // five binder calls a second. Once per process is enough (re-creating an
    // existing channel never changes what the user set on it anyway).
    @Volatile private var channelsReady = false

    fun ensureChannels(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || channelsReady) return
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        fun create(id: String, name: String, desc: String,
                   importance: Int = NotificationManager.IMPORTANCE_LOW,
                   silent: Boolean = false) {
            val ch = NotificationChannel(id, name, importance).apply {
                description = desc
                if (silent) {
                    setSound(null, null)
                    enableVibration(false)
                }
                if (importance <= NotificationManager.IMPORTANCE_LOW) {
                    setShowBadge(false)
                    setSound(null, null)
                    enableVibration(false)
                }
            }
            nm.createNotificationChannel(ch)
        }

        // Re-creating a channel updates its name and description (never
        // what the user set on it), so these reach existing installs too.
        create(CHANNEL_DOWNLOADS, "Downloads", "Songs coming to this phone: from Soulseek and from your other devices")
        create(CHANNEL_SYNC, "Sync", "Sending, receiving and backups with your other devices")
        create(CHANNEL_DSP, "Analysis", "Working out how songs sound, for mixes and suggestions")
        create(CHANNEL_METADATA, "Song details", "Looking up artists, albums and artwork")
        create(CHANNEL_UPDATES, "Updates", "Downloading updates of Mai An and its Soulseek engine")
        create(CHANNEL_FALLBACK, "Library tasks", "Other work on your library, such as making copies in another format")
        create(CHANNEL_RESULTS, "Results", "How a long job went: failed downloads, songs to analyse, songs that couldn't play")
        create(CHANNEL_ALERTS, "Alerts", "Songs waiting for this phone on another device",
            NotificationManager.IMPORTANCE_DEFAULT)
        create(CHANNEL_CONFIRM, "Confirmations",
            "What a tap did: plays next, added, saved, with Undo where it can be undone",
            NotificationManager.IMPORTANCE_HIGH, silent = true)
        create(CHANNEL_PROBLEMS, "Problems",
            "Something didn't work: a save, an export, a connection",
            NotificationManager.IMPORTANCE_HIGH, silent = true)
        create(CHANNEL_FRIENDS, "Friends",
            "Messages, songs and invites from friends",
            NotificationManager.IMPORTANCE_HIGH)

        // Clean up legacy channel
        try {
            nm.deleteNotificationChannel("dsp_scan_channel")
        } catch (_: Throwable) {}
        channelsReady = true
    }

    /**
     * N6: whether the app's messages can be seen. `enabled` is false when
     * notifications are off for the whole app (or POST_NOTIFICATIONS was
     * refused); `off` names the message channels turned off one by one.
     */
    fun blocks(context: Context): Map<String, Any?> {
        ensureChannels(context)
        val enabled = androidx.core.app.NotificationManagerCompat.from(context)
            .areNotificationsEnabled()
        val off = mutableListOf<String>()
        if (enabled && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            for ((id, name) in listOf(CHANNEL_CONFIRM to "Confirmations",
                    CHANNEL_PROBLEMS to "Problems", CHANNEL_RESULTS to "Task Results")) {
                val importance = nm.getNotificationChannel(id)?.importance
                    ?: NotificationManager.IMPORTANCE_NONE
                if (importance == NotificationManager.IMPORTANCE_NONE) off.add(name)
            }
        }
        return mapOf("enabled" to enabled, "off" to off)
    }

    /** The job's family: per-run keys ("soulseek-file-…") share one look. */
    private fun family(job: String): String = when {
        job.startsWith("soulseek") -> "download"
        job.startsWith("household-") -> "download"
        // Songs coming from the household's other devices.
        job == "fill" -> "download"
        job == "update-engine" -> "update"
        else -> job
    }

    fun channelFor(job: String): String = when (family(job)) {
        "download", "receive" -> CHANNEL_DOWNLOADS
        "sync", "send", "offload", "backup" -> CHANNEL_SYNC
        "dsp" -> CHANNEL_DSP
        "metadata" -> CHANNEL_METADATA
        "update" -> CHANNEL_UPDATES
        else -> CHANNEL_FALLBACK
    }

    fun iconFor(job: String): Int = when (family(job)) {
        "download", "receive" -> R.drawable.ic_stat_download
        "sync" -> R.drawable.ic_stat_sync
        "send", "backup" -> R.drawable.ic_stat_upload
        "dsp", "offload" -> R.drawable.ic_stat_dsp
        "metadata" -> R.drawable.ic_stat_metadata
        "update" -> R.drawable.ic_stat_update
        else -> R.drawable.ic_stat_library
    }

    fun colorFor(job: String): Int = when (family(job)) {
        "download", "receive" -> 0xFF1DB954.toInt() // green
        "sync", "send", "backup" -> 0xFF00B8D4.toInt() // cyan
        "dsp", "offload" -> 0xFFFFB300.toInt() // amber
        "metadata" -> 0xFF7C4DFF.toInt() // violet
        "update" -> 0xFF448AFF.toInt() // blue
        else -> 0xFF00B8D4.toInt()
    }

    fun displayNameFor(job: String): String = when (family(job)) {
        "download" -> "Downloads"
        "receive" -> "Receiving"
        "sync" -> "Sync"
        "send" -> "Sending"
        "offload" -> "Analysis"
        "backup" -> "Backup"
        "dsp" -> "Analysis"
        "metadata" -> "Song details"
        "update" -> "Update"
        else -> "Library"
    }

    fun navigateTargetFor(job: String): String = when {
        job.startsWith("soulseek") -> "soulseek"
        else -> when (family(job)) {
            "download", "receive" -> "downloads"
            "sync", "send", "backup" -> "sync"
            "offload", "dsp" -> "audio"
            "metadata" -> "workbench"
            "update" -> "update"
            else -> "library"
        }
    }

    private fun endIcon(name: String?): Int? = when (name) {
        "phone" -> R.drawable.ic_end_phone
        "computer" -> R.drawable.ic_end_computer
        "server" -> R.drawable.ic_end_server
        "github" -> R.drawable.ic_end_cloud
        "soulseek" -> R.drawable.ic_end_network
        else -> null
    }

    private fun trackerIcon(kind: String?, job: String): Int? = when (kind ?: family(job)) {
        "receive", "send", "download" -> R.drawable.ic_track_note
        "analyse", "offload", "dsp" -> R.drawable.ic_track_wave
        "update" -> R.drawable.ic_track_package
        "backup" -> R.drawable.ic_track_shield
        else -> null
    }

    /** "2 min left": the same words as Dart's shortEta. */
    fun etaText(seconds: Int): String = when {
        seconds < 60 -> "${if (seconds < 5) 5 else (seconds + 4) / 5 * 5} s left"
        seconds < 3600 -> "${(seconds + 30) / 60} min left"
        else -> {
            val h = seconds / 3600; val m = (seconds % 3600) / 60
            if (m == 0) "$h h left" else "$h h $m min left"
        }
    }

    /** The chip's few characters: "2 min", "64%". */
    private fun chipText(eta: Int?, pct: Int?): String? = when {
        eta != null && eta > 0 && eta < 3600 -> if (eta < 60) "${maxOf(5, (eta + 4) / 5 * 5)}s" else "${(eta + 30) / 60} min"
        pct != null -> "$pct%"
        else -> null
    }

    /**
     * Opens the app on [target] (the navigate_to extra; "screen" or
     * "screen:action"). Buttons use this too, rather than a broadcast: an
     * activity PendingIntent works when Python is busy, backgrounded or dead
     * (a cold start replays it), and Android 12+ forbids a receiver from
     * starting the activity itself.
     */
    /**
     * Android's inline Reply for a friend's message: the text goes to
     * [NotificationActionReceiver], which hands it to Dart (or keeps it
     * until Dart is up). Mutable, as RemoteInput fills the intent in.
     */
    private fun replyAction(context: Context, notificationId: Int, identity: String):
            NotificationCompat.Action {
        val intent = Intent(context, NotificationActionReceiver::class.java).apply {
            action = NotificationActionReceiver.ACTION_REPLY
            putExtra(NotificationActionReceiver.EXTRA_JOB, identity)
            putExtra(NotificationActionReceiver.EXTRA_NOTIFICATION_ID, notificationId)
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
        val pi = PendingIntent.getBroadcast(context, notificationId + REPLY_REQUEST_OFFSET, intent, flags)
        val input = androidx.core.app.RemoteInput.Builder(REPLY_KEY).setLabel("Reply").build()
        return NotificationCompat.Action.Builder(R.drawable.ic_stat_playback, "Reply", pi)
            .addRemoteInput(input)
            .setAllowGeneratedReplies(false)
            .setSemanticAction(NotificationCompat.Action.SEMANTIC_ACTION_REPLY)
            .build()
    }

    fun launchPendingIntent(context: Context, requestCode: Int, target: String): PendingIntent? {
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)?.apply {
            // addFlags, not `flags =`: the launch intent carries NEW_TASK,
            // which a PendingIntent fired from outside any activity needs.
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or
                Intent.FLAG_ACTIVITY_CLEAR_TOP)
            putExtra(FletAudioServicePlugin.EXTRA_NAVIGATE_TO, target)
        } ?: return null
        return PendingIntent.getActivity(
            context, requestCode, launch,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    fun build(
        context: Context,
        notificationId: Int,
        job: String,
        title: String,
        content: String,
        progress: Int,
        total: Int,
        done: Boolean,
        cancellable: Boolean = true,
        actionLabel: String? = null,
        actionTarget: String? = null,
        look: Map<String, Any?> = emptyMap(),
        channelOverride: String? = null,
        extraAction: ExtraAction? = null,
        tapOverride: PendingIntent? = null,
        subTextOverride: String? = null,
    ): Notification {
        ensureChannels(context)
        val channelId = channelOverride ?: channelFor(job)
        val iconRes = iconFor(job)
        val accentColor = colorFor(job)
        val jobName = displayNameFor(job)

        // ── What Dart says about the job (PLAN_LIVE_NOTIFICATIONS.md, L0) ──
        val kind = look["kind"] as? String
        val phases = (look["phases"] as? List<*>)?.map { "$it" } ?: emptyList()
        val phase = ((look["phase"] as? Number)?.toInt() ?: 0)
            .coerceIn(0, maxOf(0, phases.size - 1))
        val paused = look["paused"] == true
        val live = look["live"] == true && !paused && !done
        val eta = (look["eta"] as? Number)?.toInt()?.takeIf { it > 0 }
        val pct = if (total > 0) (progress.toLong() * 100 / total).toInt().coerceIn(0, 100) else null

        // ── Deep-Link Tap Intent ───────────────────────────────────────────
        val tapIntent = tapOverride
            ?: launchPendingIntent(context, notificationId, navigateTargetFor(job))

        // ── Summary action (e.g. Retry, Install) — done cards only ─────────
        val summaryAction = if (done && !actionLabel.isNullOrEmpty() && !actionTarget.isNullOrEmpty()) {
            launchPendingIntent(context, notificationId + ACTION_REQUEST_OFFSET, actionTarget)
        } else null

        // ── Cancel Action Intent ───────────────────────────────────────────
        val cancelPending = if (!done && cancellable) cancelIntent(context, notificationId, job) else null

        // ── Swipe-Away Dismissal (Delete) Intent ───────────────────────────
        val deletePending = if (!done && channelOverride == null) {
            val deleteIntent = Intent(context, NotificationActionReceiver::class.java).apply {
                action = NotificationActionReceiver.ACTION_NOTIFICATION_DISMISSED
                putExtra(NotificationActionReceiver.EXTRA_JOB, job)
            }
            PendingIntent.getBroadcast(
                context, notificationId + 50000, deleteIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        } else null

        // ── Sub-text: "Receiving · Analyse · 2 min left" ───────────────────
        val subText = when {
            subTextOverride != null -> subTextOverride
            done -> jobName
            else -> listOfNotNull(
                jobName,
                phases.getOrNull(phase)?.takeIf { phases.size > 1 },
                when {
                    paused -> "Paused"
                    eta != null -> etaText(eta)
                    pct != null -> "$pct%"
                    else -> null
                },
            ).joinToString(" · ")
        }

        val displayTitle = if (title.isNotEmpty()) title else jobName
        val displayContent = content

        // ── Android 16 (Baklava) ProgressStyle with Safe Fallback ───────────
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.BAKLAVA) {
            try {
                val b = Notification.Builder(context, channelId)
                    .setSmallIcon(iconRes)
                    .setColor(accentColor)
                    .setContentTitle(displayTitle)
                    .setContentText(displayContent)
                    .setSubText(subText)
                    .setOnlyAlertOnce(true)
                    .setCategory(Notification.CATEGORY_PROGRESS)
                if (tapIntent != null) b.setContentIntent(tapIntent)
                if (deletePending != null) b.setDeleteIntent(deletePending)

                if (done) {
                    b.setOngoing(false).setAutoCancel(true)
                    if (summaryAction != null) {
                        b.addAction(Notification.Action.Builder(
                            iconRes, actionLabel, summaryAction).build())
                    } else {
                        b.setTimeoutAfter(SUMMARY_TIMEOUT_MS)
                    }
                } else {
                    b.setStyle(progressStyle(context, job, kind, look, phases, phase,
                        progress, total, accentColor, paused)).setOngoing(true)
                    if (cancelPending != null) {
                        b.addAction(
                            Notification.Action.Builder(
                                R.drawable.ic_action_cancel, "Cancel", cancelPending
                            ).build()
                        )
                    }
                    extraAction?.let {
                        b.addAction(Notification.Action.Builder(it.icon, it.label, it.intent).build())
                    }
                    if (live) promote(b, chipText(eta, pct))
                }
                return b.build()
            } catch (t: Throwable) {
                Log.w(TAG, "ProgressStyle build failed on Baklava, falling back to NotificationCompat", t)
            }
        }

        // ── Standard NotificationCompat (Android 8.0 - 15) ─────────────────
        val b = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(iconRes)
            .setColor(accentColor)
            .setContentTitle(displayTitle)
            .setContentText(displayContent)
            .setSubText(subText)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)

        if (tapIntent != null) b.setContentIntent(tapIntent)
        if (deletePending != null) b.setDeleteIntent(deletePending)

        if (done) {
            b.setOngoing(false).setAutoCancel(true)
            if (summaryAction != null) {
                b.addAction(iconRes, actionLabel, summaryAction)
            } else {
                b.setTimeoutAfter(SUMMARY_TIMEOUT_MS)
            }
        } else {
            b.setOngoing(true)
            if (phases.size > 1) {
                // One bar across every phase, so it never runs back to 0.
                val within = if (total > 0) progress.coerceIn(0, total) * PHASE_UNITS / total else 0
                b.setProgress(phases.size * PHASE_UNITS, phase * PHASE_UNITS + within, false)
            } else if (total > 0) {
                b.setProgress(total, progress.coerceIn(0, total), false)
            } else {
                b.setProgress(0, 0, true)
            }
            if (cancelPending != null) {
                b.addAction(R.drawable.ic_action_cancel, "Cancel", cancelPending)
            }
            extraAction?.let { b.addAction(it.icon, it.label, it.intent) }
        }

        return b.build()
    }

    /** One more button on a running card: the wake card's Disconnect (L4). */
    data class ExtraAction(val icon: Int, val label: String, val intent: PendingIntent)

    private const val PHASE_UNITS = 100

    fun cancelIntent(context: Context, notificationId: Int, job: String): PendingIntent {
        val cancelIntent = Intent(context, NotificationActionReceiver::class.java).apply {
            action = NotificationActionReceiver.ACTION_CANCEL_TASK
            putExtra(NotificationActionReceiver.EXTRA_JOB, job)
        }
        return PendingIntent.getBroadcast(
            context, notificationId, cancelIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun tinted(context: Context, res: Int?, color: Int): android.graphics.drawable.Icon? =
        res?.let { android.graphics.drawable.Icon.createWithResource(context, it).setTint(color) }

    /**
     * L2: the bar with an icon at each end (where the data comes from and
     * goes to), a tracker riding on it, and one segment per phase with a
     * point between phases. Without phases: one segment, as before.
     */
    @androidx.annotation.RequiresApi(36)
    fun progressStyle(
        context: Context, job: String, kind: String?, look: Map<String, Any?>,
        phases: List<String>, phase: Int, progress: Int, total: Int, accent: Int,
        paused: Boolean,
    ): Notification.ProgressStyle {
        val style = Notification.ProgressStyle()
        val dim = (accent and 0x00FFFFFF) or 0x66000000
        val color = if (paused) dim else accent
        tinted(context, endIcon(look["from"] as? String), accent)?.let { style.setProgressStartIcon(it) }
        tinted(context, endIcon(look["to"] as? String), accent)?.let { style.setProgressEndIcon(it) }
        tinted(context, trackerIcon(kind, job), accent)?.let { style.setProgressTrackerIcon(it) }
        if (phases.size > 1) {
            style.setProgressSegments(phases.map {
                Notification.ProgressStyle.Segment(PHASE_UNITS).setColor(color)
            })
            style.setProgressPoints((1 until phases.size).map {
                Notification.ProgressStyle.Point(it * PHASE_UNITS).setColor(color)
            })
            val within = if (total > 0) progress.coerceIn(0, total) * PHASE_UNITS / total else 0
            style.setProgress(phase * PHASE_UNITS + within)
        } else if (total > 0) {
            style.setProgressSegments(listOf(Notification.ProgressStyle.Segment(total).setColor(color)))
            style.setProgress(progress.coerceIn(0, total))
        } else {
            style.setProgressIndeterminate(true)
        }
        return style
    }

    /**
     * L3: ask Android 16 for the Live Update chip in the status bar. The
     * card has to stay ongoing, titled and not colorized; Android (or the
     * user, per app) may refuse, and then it is an ordinary card.
     */
    @androidx.annotation.RequiresApi(36)
    fun promote(b: Notification.Builder, chip: String?) {
        try {
            b.addExtras(android.os.Bundle().apply {
                putBoolean("android.requestPromotedOngoing", true)
            })
            if (!chip.isNullOrEmpty()) b.setShortCriticalText(chip)
        } catch (t: Throwable) {
            Log.w(TAG, "promoted notification refused: ${t.message}")
        }
    }
    /**
     * A one-shot card that isn't a progress bar: "Your Mac has 12 tracks",
     * "34 new tracks not analysed", "Couldn't play X". Tapping opens
     * [navigateTo]; the optional button opens [actionTarget]. [icon] picks the
     * job silhouette ("download", "sync", "dsp", "metadata"; anything else is
     * the playback note).
     */
    fun buildAlert(
        context: Context,
        notificationId: Int,
        icon: String,
        title: String,
        content: String,
        navigateTo: String,
        actionLabel: String?,
        actionTarget: String?,
        urgent: Boolean,
        channel: String = "",
        timeoutMs: Long = 0L,
        replyTo: String? = null,
    ): Notification {
        ensureChannels(context)
        val iconRes = if (icon in setOf("download", "sync", "dsp", "metadata"))
            iconFor(icon) else R.drawable.ic_stat_playback
        val ch = when (channel) {
            "confirm" -> CHANNEL_CONFIRM
            "problem" -> CHANNEL_PROBLEMS
            "friend" -> CHANNEL_FRIENDS
            else -> if (urgent) CHANNEL_ALERTS else CHANNEL_RESULTS
        }
        val b = NotificationCompat.Builder(context, ch)
            .setSmallIcon(iconRes)
            .setColor(colorFor(icon))
            .setContentTitle(title)
            .setContentText(content)
            .setStyle(NotificationCompat.BigTextStyle().bigText(content))
            // A confirmation replaces the last one under one id: each must
            // pop up again, not update the old one quietly.
            .setOnlyAlertOnce(ch != CHANNEL_CONFIRM && ch != CHANNEL_PROBLEMS)
            .setAutoCancel(true)
            .setCategory(when {
                ch == CHANNEL_FRIENDS -> NotificationCompat.CATEGORY_MESSAGE
                ch == CHANNEL_PROBLEMS -> NotificationCompat.CATEGORY_ERROR
                urgent -> NotificationCompat.CATEGORY_RECOMMENDATION
                else -> NotificationCompat.CATEGORY_STATUS
            })
        if (timeoutMs > 0L) b.setTimeoutAfter(timeoutMs)
        // H6: a friend's words stay off a locked screen; the lock screen
        // shows only that something came.
        if (ch == CHANNEL_FRIENDS) {
            b.setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            b.setPublicVersion(
                NotificationCompat.Builder(context, ch)
                    .setSmallIcon(iconRes)
                    .setColor(colorFor(icon))
                    .setContentTitle("Mai An")
                    .setContentText("New from a friend")
                    .build()
            )
        }
        if (navigateTo.isNotEmpty()) {
            launchPendingIntent(context, notificationId, navigateTo)?.let { b.setContentIntent(it) }
        }
        if (!actionLabel.isNullOrEmpty() && !actionTarget.isNullOrEmpty()) {
            launchPendingIntent(context, notificationId + ACTION_REQUEST_OFFSET, actionTarget)
                ?.let { b.addAction(iconRes, actionLabel, it) }
        }
        if (!replyTo.isNullOrEmpty()) b.addAction(replyAction(context, notificationId, replyTo))
        return b.build()
    }
}
