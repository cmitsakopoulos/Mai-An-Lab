import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';

import 'ffmpeg.dart';
import 'home.dart';

/// Play anywhere (Library 4.0 step 2.9): which file plays a song on this
/// Mac, and serving it to the page's player.
///
/// The page names songs by the phone path its rows carry (the Library
/// lists the phone's tracks), or `song:<id>` for a song only the catalogue
/// knows. The best copy on one of this Mac's folders or drives plays
/// (lossless first, then the highest bitrate); a song only the phone holds
/// is streamed from it ([phoneUrl], step 2.9b), else it can't play here,
/// with the reason.
///
/// Formats the browser can't decode (it says which it can) are converted
/// once to FLAC, losslessly, and kept in a small cache.
class MacPlayback {
  MacPlayback(this._home, {this.ffmpeg, this.phoneUrl, this.phoneName});

  final MaiAnHome _home;
  final Ffmpeg? ffmpeg;

  /// A URL that streams [path] from the phone, or null when the phone
  /// can't send it now.
  final String? Function(String path)? phoneUrl;

  /// The phone's name, for "only on the Pixel".
  final String? Function()? phoneName;

  Catalogue get _cat => _home.catalogue;

  Directory get cacheDir => Directory('${_home.root.path}/cache/play');

  /// Converted copies kept: about 30 MB each.
  static const maxCached = 40;

  static const _lossless = {'FLAC', 'WAV', 'AIFF', 'AIF', 'ALAC', 'APE', 'WV'};

  /// The format the browser has to decode, by the names the page uses.
  static String formatOf(Map<String, Object?> f) {
    final c = '${f['codec'] ?? ''}'.toUpperCase();
    return switch (c) {
      'FLAC' => 'flac',
      'MP3' => 'mp3',
      'M4A' ||
      'MP4' ||
      'AAC' ||
      'ALAC' => f['bit_depth'] != null || c == 'ALAC' ? 'alac' : 'aac',
      'OGG' || 'OGA' => 'ogg',
      'OPUS' => 'opus',
      'WAV' => 'wav',
      'AIFF' || 'AIF' => 'aiff',
      _ => c.toLowerCase(),
    };
  }

  static bool _isLossless(Map<String, Object?> f) =>
      _lossless.contains('${f['codec'] ?? ''}'.toUpperCase()) ||
      formatOf(f) == 'alac';

  /// The song behind a page reference, or null.
  int? songOf(String ref) {
    if (ref.startsWith('song:')) {
      final id = int.tryParse(ref.substring(5));
      return id != null && _cat.song(id) != null ? id : null;
    }
    final r = _cat.db.select(
      'SELECT f.song_id FROM files f JOIN locations l ON l.id = f.location_id '
      "WHERE l.kind = 'phone' AND f.path = ? LIMIT 1",
      [ref],
    );
    return r.isEmpty ? null : r.first['song_id'] as int;
  }

  /// This Mac's copies of [songId] that are there now, best first.
  List<Map<String, Object?>> copies(int songId) {
    final rows = [
      for (final r in _cat.db.select(
        'SELECT f.*, l.root, l.name AS location, l.kind FROM files f '
        'JOIN locations l ON l.id = f.location_id '
        "WHERE f.song_id = ? AND l.kind != 'phone' AND l.root IS NOT NULL",
        [songId],
      ))
        {...r},
    ];
    rows.retainWhere(
      (r) =>
          File(pathAt(r['root'] as String, r['path'] as String)).existsSync(),
    );
    int rank(Map<String, Object?> r) =>
        (_isLossless(r) ? 1 << 30 : 0) +
        ((r['bitrate'] as int? ?? 0) << 8) +
        ((r['sample_rate'] as int? ?? 0) >> 10);
    rows.sort((a, b) => rank(b).compareTo(rank(a)));
    return rows;
  }

  /// Where each reference plays from on this Mac. [can] is what the
  /// browser decodes (`flac`, `aac`, `alac`, `mp3`, …).
  List<Map<String, Object?>> resolve(List<String> refs, Set<String> can) {
    final out = <Map<String, Object?>>[];
    for (final ref in refs) {
      final sid = songOf(ref);
      final song = sid == null ? null : _cat.song(sid);
      final item = <String, Object?>{
        'ref': ref,
        'song': sid,
        if (song != null) ...{
          'title': song['title'],
          'artist': song['artist'],
          'album': song['album'],
          'dur': song['duration'],
        },
      };
      final mine = sid == null ? const <Map<String, Object?>>[] : copies(sid);
      if (mine.isNotEmpty) {
        final f = mine.first;
        final fmt = formatOf(f);
        final direct = can.contains(fmt);
        item.addAll({
          'from': 'mac',
          'file': f['id'],
          'location': f['location'],
          'format': fmt,
          'lossless': _isLossless(f),
          'dur': f['duration'] ?? item['dur'],
          'url': '/api/play/file?id=${f['id']}${direct ? '' : '&as=flac'}',
          if (!direct && ffmpeg == null)
            'why':
                'This browser can\'t play ${fmt.toUpperCase()}, '
                'and converting it needs ffmpeg (brew install ffmpeg)',
        });
        if (item['why'] != null) item.remove('url');
      } else if (!ref.startsWith('song:')) {
        final url = phoneUrl?.call(ref);
        item['from'] = 'phone';
        if (url != null) {
          item['url'] = url;
        } else {
          item['why'] =
              'Only on ${phoneName?.call() ?? 'the phone'}, '
              'which isn\'t connected';
        }
      } else {
        item['why'] = 'No copy of it is here now';
      }
      out.add(item);
    }
    return out;
  }

  /// A song heard on this Mac: a listen when 30 s or half of it played
  /// (as the phone counts), else an early skip. Returns the event, or null
  /// when there's no such song.
  String? played(
    String ref, {
    required double seconds,
    double? dur,
    String? source,
  }) {
    final sid = songOf(ref);
    if (sid == null || seconds <= 0) return null;
    final listen =
        seconds >= 30 || (dur != null && dur > 0 && seconds >= dur / 2);
    final event = listen ? 'completed' : 'skipped_early';
    _cat.recordPlay(
      sid,
      at: Catalogue.now(),
      event: event,
      seconds: seconds,
      source: source,
      device: 'mac',
    );
    return event;
  }

  /// The file to serve for catalogue file [id]: the file itself, or a FLAC
  /// copy when [asFlac]. Null when it isn't one of this Mac's files, or it
  /// has gone.
  Future<File?> fileFor(int id, {bool asFlac = false}) async {
    final r = _cat.db.select(
      'SELECT f.path, f.size, f.mtime, l.root, l.kind FROM files f '
      'JOIN locations l ON l.id = f.location_id WHERE f.id = ?',
      [id],
    );
    if (r.isEmpty || r.first['kind'] == 'phone' || r.first['root'] == null) {
      return null;
    }
    final src = File(
      pathAt(r.first['root'] as String, r.first['path'] as String),
    );
    if (!src.existsSync()) return null;
    if (!asFlac) return src;
    final st = src.statSync();
    final key = '$id-${st.size}-${st.modified.millisecondsSinceEpoch}';
    return convert(src.path, key);
  }

  final _converting = <String, Future<File?>>{};

  /// [src] converted to FLAC under [key], once.
  Future<File?> convert(String src, String key) {
    final ff = ffmpeg;
    if (ff == null) return Future.value(null);
    final out = File('${cacheDir.path}/$key.flac');
    if (out.existsSync()) {
      out.setLastModifiedSync(DateTime.now());
      return Future.value(out);
    }
    return _converting[key] ??= () async {
      try {
        cacheDir.createSync(recursive: true);
        final tmp = File('${cacheDir.path}/.$key.flac');
        final r = await Process.run(ff.path, [
          '-hide_banner',
          '-loglevel',
          'error',
          '-y',
          '-i',
          src,
          '-map',
          '0:a:0',
          '-c:a',
          'flac',
          tmp.path,
        ]);
        if (r.exitCode != 0 || !tmp.existsSync()) {
          if (tmp.existsSync()) tmp.deleteSync();
          return null;
        }
        tmp.renameSync(out.path);
        _trim();
        return out;
      } finally {
        unawaited(Future(() => _converting.remove(key)));
      }
    }();
  }

  void _trim() {
    final files =
        cacheDir
            .listSync()
            .whereType<File>()
            .where((f) => !f.uri.pathSegments.last.startsWith('.'))
            .toList()
          ..sort(
            (a, b) => b.statSync().modified.compareTo(a.statSync().modified),
          );
    for (final f in files.skip(maxCached)) {
      try {
        f.deleteSync();
      } catch (_) {}
    }
  }

  static const _types = {
    'flac': 'audio/flac',
    'mp3': 'audio/mpeg',
    'm4a': 'audio/mp4',
    'mp4': 'audio/mp4',
    'aac': 'audio/aac',
    'ogg': 'audio/ogg',
    'oga': 'audio/ogg',
    'opus': 'audio/ogg',
    'wav': 'audio/wav',
    'aiff': 'audio/aiff',
    'aif': 'audio/aiff',
  };

  static String typeOf(String path) =>
      _types[path.substring(path.lastIndexOf('.') + 1).toLowerCase()] ??
      'application/octet-stream';

  /// Sends [f] to [req], honouring a byte range (Safari's player asks for
  /// ranges and won't play without them).
  static Future<void> serve(HttpRequest req, File f, {String? type}) async {
    final res = req.response;
    final len = f.lengthSync();
    res.headers
      ..set(HttpHeaders.contentTypeHeader, type ?? typeOf(f.path))
      ..set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..set(HttpHeaders.cacheControlHeader, 'no-store');
    var start = 0, end = len - 1;
    final range = req.headers.value(HttpHeaders.rangeHeader);
    final m = range == null
        ? null
        : RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range.trim());
    if (m != null) {
      final a = m[1]!, b = m[2]!;
      if (a.isEmpty && b.isNotEmpty) {
        start = len - int.parse(b);
        if (start < 0) start = 0;
      } else if (a.isNotEmpty) {
        start = int.parse(a);
        if (b.isNotEmpty) end = int.parse(b);
      }
      if (end >= len) end = len - 1;
      if (start > end || start >= len) {
        res
          ..statusCode = HttpStatus.requestedRangeNotSatisfiable
          ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$len');
        return res.close();
      }
      res
        ..statusCode = HttpStatus.partialContent
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$len');
    } else {
      res.statusCode = HttpStatus.ok;
    }
    res.contentLength = end - start + 1;
    if (req.method == 'HEAD') return res.close();
    try {
      await res.addStream(f.openRead(start, end + 1));
    } catch (_) {
      // The page moved on (seeked, skipped): nothing to tell.
    }
    try {
      await res.close();
    } catch (_) {}
  }
}
