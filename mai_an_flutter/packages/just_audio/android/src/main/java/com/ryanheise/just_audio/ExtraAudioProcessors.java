package com.ryanheise.just_audio;

import android.util.Log;
import androidx.media3.common.audio.AudioProcessor;
import java.util.ArrayList;
import java.util.List;

/**
 * Mai-An patch: audio processors the app adds to every player's sink,
 * looked up by class name so this package needs no dependency on the
 * app's plugin (maian_native). A missing class is skipped.
 */
final class ExtraAudioProcessors {
    private static final String TAG = "ExtraAudioProcessors";
    private static final String[] CLASSES = {
        "com.flet.flet_audio_service.PunchProcessor",
    };

    private ExtraAudioProcessors() {}

    static AudioProcessor[] create() {
        List<AudioProcessor> out = new ArrayList<>();
        for (String name : CLASSES) {
            try {
                out.add((AudioProcessor) Class.forName(name).getDeclaredConstructor().newInstance());
            } catch (Throwable t) {
                Log.w(TAG, "audio processor " + name + " unavailable", t);
            }
        }
        return out.toArray(new AudioProcessor[0]);
    }
}
