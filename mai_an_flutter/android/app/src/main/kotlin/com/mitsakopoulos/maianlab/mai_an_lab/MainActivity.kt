package com.mitsakopoulos.maianlab.mai_an_lab

import android.content.Intent
import android.os.Bundle
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import java.lang.ref.WeakReference

/**
 * AudioServiceActivity, not FlutterActivity: audio_service keeps the Flutter
 * engine cached, so the Dart isolate (player, queue, controllers) outlives
 * this activity. Playback continues with the activity gone, and reopening the
 * app attaches a new activity to the same engine. (The Flet build patched its
 * generated MainActivity to the same base class at build time.)
 *
 * The method channels live in [AppChannels], because the engine can also be
 * started with no activity ([ReachableService]).
 */
class MainActivity : AudioServiceActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        // Before super: it starts the engine, whose Dart side asks whether
        // a screen is up.
        AppChannels.activity = WeakReference(this)
        super.onCreate(savedInstanceState)
        UsbLink.onIntent(intent)
        val replay = savedInstanceState != null ||
            ((intent?.flags ?: 0) and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0
        if (!replay) FriendLinks.receive(intent)
    }

    override fun onDestroy() {
        if (AppChannels.activity?.get() === this) AppChannels.activity = null
        super.onDestroy()
    }

    // singleTop: plugging in or a deep link while the app is open lands here.
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        UsbLink.onIntent(intent)
        FriendLinks.receive(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        AppChannels.attach(flutterEngine, this)
    }
}
