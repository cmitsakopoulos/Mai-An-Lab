import 'dart:async';
import 'dart:io';

import 'ffmpeg.dart';

/// Smaller copies made for streaming over a thin link (5.3 R7): a song's
/// file converted to AAC 256 once, kept in [dir] and served in parts like
/// the original. The oldest are removed past [capBytes].
class LiteCopies {
  LiteCopies(this.dir, {this.capBytes = 1024 * 1024 * 1024, this.limit});

  final Directory dir;
  final int capBytes;

  /// Runs each conversion when its turn comes (low power, 5.3: one at a
  /// time); a copy already made never waits.
  final Future<String> Function(Future<String> Function() job)? limit;
  final _making = <String, Future<File>>{};

  /// The converted file for [key], made from [src] the first time. Two
  /// asks at once share one conversion. [format]: AAC 256 for a thin link
  /// (5.3 R7), any device format for a fill at lower res (5.3 H3).
  Future<File> get(
    String key,
    String src,
    Ffmpeg ffmpeg, {
    FormatProfile format = FormatProfile.aac256,
  }) {
    final name = format == FormatProfile.aac256
        ? _safe(key)
        : _safe('$key.${format.wire}');
    final out = File('${dir.path}/$name.${format.extension ?? 'm4a'}');
    key = name;
    if (out.existsSync() && out.lengthSync() > 0) {
      // Touched so the cap removes the least recently used first.
      try {
        out.setLastModifiedSync(DateTime.now());
      } catch (_) {}
      return Future.value(out);
    }
    return _making[key] ??= () async {
      try {
        dir.createSync(recursive: true);
        Future<String> convert() =>
            ffmpeg.convert(src, format, out.path, verify: false);
        await (limit?.call(convert) ?? convert());
        _trim(keep: out.path);
        return out;
      } finally {
        _making.remove(key);
      }
    }();
  }

  void _trim({required String keep}) {
    try {
      final files = [
        for (final e in dir.listSync())
          if (e is File &&
              (e.path.endsWith('.m4a') || e.path.endsWith('.flac')))
            e,
      ]..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
      var total = 0;
      for (final f in files) {
        total += f.lengthSync();
        if (total > capBytes && f.path != keep) f.deleteSync();
      }
    } catch (_) {}
  }

  static String _safe(String key) =>
      key.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
}
