import 'catalogue.dart';
import 'tinytag.dart';

/// What a file's tags say about its song, as catalogue fields. Empty tags
/// are left out, so they never propose clearing a field.
Map<String, Object?> songTagsOf(TinyTag t) {
  String? first(String k) {
    final v = t.other[k];
    return v == null || v.isEmpty ? null : v.first;
  }

  final out = <String, Object?>{
    'title': t.title,
    'artist': t.artist,
    'album_artist': t.albumartist,
    'album': t.album,
    'track_no': t.track,
    'disc_no': t.disc,
    'year': t.year,
    'genre': t.genre,
    'composer': t.composer,
    'isrc': first('isrc'),
    'lyrics': first('lyrics'),
  };
  out.removeWhere((_, v) => v == null || (v is String && v.trim().isEmpty));
  return out;
}

/// A file's technical facts from its tags. [codec] is the scanner's format
/// (the extension), [mtime] in seconds.
FileFacts fileFactsOf(TinyTag t, {String? codec, double? mtime}) {
  final br = t.bitrate;
  final d = t.duration;
  return FileFacts(
    // An MP4 can hold Opus or FLAC: its name says only M4A.
    codec: switch (t.mimeType) {
      'audio/mp4; codecs="opus"' => 'OPUS',
      'audio/mp4; codecs="flac"' => 'FLAC',
      _ => codec,
    },
    bitrate: br == null || br <= 0 ? null : br.round(),
    sampleRate: t.samplerate,
    bitDepth: t.bitdepth,
    channels: t.channels,
    size: t.filesize > 0 ? t.filesize : null,
    mtime: mtime,
    duration: d == null || d <= 0 ? null : d,
  );
}

/// The song uid a file says it is (the `MAIAN_SONG` tag), or null.
String? songUidOf(TinyTag t) {
  final v = t.other['maian_song'];
  final s = v == null || v.isEmpty ? null : v.first.trim();
  return s == null || s.isEmpty ? null : s;
}
