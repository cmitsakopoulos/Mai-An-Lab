package com.mitsakopoulos.maianlab.mai_an_lab

import android.app.Application
import com.ryanheise.audioservice.AudioServicePlugin

/**
 * Puts the app's channels ([AppChannels]) on the Flutter engine the moment
 * audio_service creates it, before its Dart runs. The engine isn't only
 * started by the activity, Stay reachable or a wake-up: Android starts the
 * media service on its own (Pixel's media resumption, a Bluetooth button,
 * after an update), and that engine had none of the `mai_an` channels, so the
 * remote link couldn't open its key and probes failed until the app was
 * opened (2026-12-11).
 */
class MaiAnApp : Application() {
    override fun onCreate() {
        super.onCreate()
        AudioServicePlugin.engineCreatedListener =
            AudioServicePlugin.EngineCreatedListener { engine ->
                AppChannels.attach(engine, this)
            }
    }
}
