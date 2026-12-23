package com.ryanheise.just_audio;

import android.net.Uri;
import androidx.media3.extractor.DefaultExtractorsFactory;
import androidx.media3.extractor.Extractor;
import androidx.media3.extractor.ExtractorsFactory;
import androidx.media3.extractor.mp3.Mp3Extractor;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.util.List;
import java.util.Map;

/**
 * Mai An: seeks in a variable-bitrate MP3 land where they say they do.
 *
 * <p>Such a file only carries a table of 100 places, each to 1/256 of the
 * file. Media3 trusts it: a seek can land more than a second away while the
 * position claims it was exact, and lyrics are off from then on. For these
 * files, and only when they are on the phone, Media3 is asked to index the
 * frames instead. A song played without seeking costs nothing more.
 */
final class ExactMp3Seeking implements ExtractorsFactory {
    private final DefaultExtractorsFactory factory;
    private final int mp3Flags;

    ExactMp3Seeking(DefaultExtractorsFactory factory, int mp3Flags) {
        this.factory = factory;
        this.mp3Flags = mp3Flags;
    }

    @Override
    public Extractor[] createExtractors() {
        return factory.createExtractors();
    }

    /** Called on the thread that loads the song. */
    @Override
    public Extractor[] createExtractors(Uri uri, Map<String, List<String>> responseHeaders) {
        final boolean exact = "file".equals(uri.getScheme())
                && uri.getPath() != null
                && uri.getPath().toLowerCase(java.util.Locale.ROOT).endsWith(".mp3")
                && hasSeekTable(uri.getPath());
        synchronized (factory) {
            factory.setMp3ExtractorFlags(
                    exact ? mp3Flags | Mp3Extractor.FLAG_ENABLE_INDEX_SEEKING : mp3Flags);
            return factory.createExtractors(uri, responseHeaders);
        }
    }

    /** Whether the first frame is a "Xing" or "VBRI" one. A constant bitrate says "Info". */
    static boolean hasSeekTable(String path) {
        try (RandomAccessFile file = new RandomAccessFile(path, "r")) {
            final byte[] b = new byte[4096];
            long start = 0;
            int n = file.read(b);
            // Past the tag, which may hold a large picture. Some files have two.
            for (int tags = 0; tags < 3 && n >= 10 && b[0] == 'I' && b[1] == 'D' && b[2] == '3'; tags++) {
                start += 10 + ((b[6] & 127) << 21 | (b[7] & 127) << 14 | (b[8] & 127) << 7 | b[9] & 127)
                        + ((b[5] & 0x10) != 0 ? 10 : 0);
                file.seek(start);
                n = file.read(b);
            }
            for (int i = 0; i + 40 < n; i++) {
                if ((b[i] & 0xff) != 0xff || (b[i + 1] & 0xe6) != 0xe2) continue; // layer III
                final boolean mpeg1 = (b[i + 1] & 0x18) == 0x18;
                final boolean mono = (b[i + 3] & 0xc0) == 0xc0;
                final int xing = i + (mpeg1 ? (mono ? 21 : 36) : (mono ? 13 : 21));
                return is(b, xing, "Xing") || is(b, i + 36, "VBRI");
            }
        } catch (IOException | RuntimeException e) {
            // The player says what is wrong with the file, if anything is.
        }
        return false;
    }

    private static boolean is(byte[] b, int at, String word) {
        for (int i = 0; i < 4; i++) {
            if (b[at + i] != word.charAt(i)) return false;
        }
        return true;
    }
}
