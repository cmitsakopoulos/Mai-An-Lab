import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart' show GrowingCopy, OpusMp4;

import 'ffmpeg.dart';

/// Smaller copies made for streaming over a thin link (5.3 R7): a song's
/// file converted once, kept in [dir] and served in parts like the
/// original. The oldest are removed past [capBytes]; with none, all stay.
class LiteCopies {
  LiteCopies(this.dir, {this.capBytes = 1024 * 1024 * 1024});

  final Directory dir;
  final int? capBytes;

  final _making = <String, Future<File>>{};
  final _coming = <String, Future<LiteCopy>>{};

  /// Files that couldn't be made while they are sent: converted whole.
  final _wholeOnly = <String>{};

  File _file(String key, FormatProfile format, {bool streamed = false}) {
    // AAC 256 was the only one at first, and its files keep that name. What
    // was made as it was sent has no tags and no cover: a name of its own,
    // so no device ever keeps it.
    final name = format == FormatProfile.aac256
        ? _safe(key)
        : _safe('$key.${format.wire}${format.isOpus && !streamed ? '.t' : ''}');
    return File('${dir.path}/$name.${format.extension ?? 'm4a'}');
  }

  /// The copy of [key] for a listener, when all of it is here.
  File? ready(String key, FormatProfile format) {
    for (final streamed in [true, false]) {
      final f = _file(key, format, streamed: streamed);
      if (_whole(f)) return f;
    }
    return null;
  }

  /// There while [out] is written in place: without it, it is whole.
  static File _mark(File out) => File('${out.path}.part');

  static bool _whole(File out) =>
      out.existsSync() && out.lengthSync() > 0 && !_mark(out).existsSync();

  /// Touched so the cap removes the least recently used first.
  static void _touch(File f) {
    try {
      f.setLastModifiedSync(DateTime.now());
    } catch (_) {}
  }

  /// The converted file for [key], made from [src] the first time. Two
  /// asks at once share one conversion. [format]: AAC 256 for a thin link
  /// (5.3 R7), any device format for a device that keeps its songs in it
  /// (5.3 H3): with the song's tags and cover.
  Future<File> get(
    String key,
    String src,
    Ffmpeg ffmpeg, {
    FormatProfile format = FormatProfile.aac256,
  }) {
    final out = _file(key, format);
    if (_whole(out)) {
      _touch(out);
      return Future.value(out);
    }
    return _making[out.path] ??= () async {
      try {
        dir.createSync(recursive: true);
        await ffmpeg.convert(src, format, out.path, verify: false);
        _clear(_mark(out));
        _trim(keep: out.path);
        return out;
      } finally {
        _making.remove(out.path);
      }
    }();
  }

  /// The copy of [key] for a listener, who has it as it is made: Opus
  /// of a lossless file, whose size is known before it is converted
  /// ([OpusMp4]). Any other is converted whole first, as [get] does; so is
  /// one that couldn't be made this way.
  Future<LiteCopy> stream(
    String key,
    String src,
    Ffmpeg ffmpeg, {
    required FormatProfile format,
  }) async {
    final out = _file(key, format, streamed: true);
    if (ready(key, format) case final f?) {
      _touch(f);
      return LiteCopy.whole(f);
    }
    if (!format.isOpus || _wholeOnly.contains(out.path)) {
      return LiteCopy.whole(await get(key, src, ffmpeg, format: format));
    }
    final coming = _coming[out.path];
    if (coming != null) return coming;
    final made = Completer<LiteCopy>();
    _coming[out.path] = made.future;
    // Its own listeners hear of a failure; without one it isn't news.
    made.future.ignore();
    void over() => _coming.remove(out.path);
    try {
      final probe = await ffmpeg.probeAudio(src);
      // Only a lossless file says its length to the sample; an MP3's can
      // be a guess, and a song must not lose its end to one.
      final m = _exact(probe?.codec)
          ? OpusMp4.of(probe?.durationSeconds, kbps: format.bitrateKbps!)
          : null;
      if (m == null) {
        final whole = LiteCopy.whole(
          await get(key, src, ffmpeg, format: format),
        );
        over();
        made.complete(whole);
        return whole;
      }
      dir.createSync(recursive: true);
      final copy = LiteCopy._(out, m.size);
      _mark(out).writeAsStringSync('');
      copy
          ._make(await ffmpeg.opusPackets(src, m), m)
          .then(
            (_) {
              _clear(_mark(out));
              over();
              copy.finish();
              _trim(keep: out.path);
            },
            onError: (Object e, StackTrace st) {
              _clear(out);
              _clear(_mark(out));
              _wholeOnly.add(out.path);
              over();
              copy.fail(e, st);
            },
          );
      made.complete(copy);
      return copy;
    } catch (e, st) {
      over();
      made.completeError(e, st);
      rethrow;
    }
  }

  static bool _exact(String? codec) =>
      codec != null &&
      (const {'flac', 'alac', 'wavpack', 'ape', 'tta'}.contains(codec) ||
          codec.startsWith('pcm_'));

  static void _clear(File f) {
    try {
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  void _trim({required String keep}) {
    final cap = capBytes;
    if (cap == null) return;
    try {
      final files = [
        for (final e in dir.listSync())
          if (e is File && const ['.m4a', '.mp3', '.flac'].any(e.path.endsWith))
            e,
      ]..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
      var total = 0;
      for (final f in files) {
        total += f.lengthSync();
        if (total > cap && f.path != keep && !_coming.containsKey(f.path)) {
          f.deleteSync();
          _clear(_mark(f));
        }
      }
    } catch (_) {}
  }

  /// Removes every copy of [key] but the one in [format].
  void dropOthers(String key, FormatProfile format) {
    if (!dir.existsSync()) return;
    final keep = {
      for (final streamed in [true, false])
        _file(key, format, streamed: streamed).path,
    };
    final name = _safe(key);
    for (final f in dir.listSync()) {
      final at = f.uri.pathSegments.last;
      if (f is! File || keep.contains(f.path) || at.contains('.is.')) continue;
      if (!at.startsWith('$name.') || at.endsWith('.part')) continue;
      _clear(f);
      _clear(_mark(f));
    }
  }

  static String _safe(String key) =>
      key.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
}

/// Opus as ffmpeg makes it, sent on while it does.
class LiteCopy extends GrowingCopy {
  LiteCopy._(super.file, super.size);
  LiteCopy.whole(super.file) : super.whole();

  Future<void> _make(Process p, OpusMp4 m) async {
    final said = StringBuffer();
    final errors = p.stderr
        .transform(const SystemEncoding().decoder)
        .listen(said.write);
    final out = await file.open(mode: FileMode.write);
    try {
      await out.writeFrom(m.header);
      reached(m.header.length);
      await for (final bytes in p.stdout) {
        if (here + bytes.length > size) {
          throw StateError('ffmpeg made more than the song is long');
        }
        await out.writeFrom(bytes);
        reached(here + bytes.length);
      }
      final code = await p.exitCode;
      if (code != 0 || here != size) {
        throw StateError(
          'ffmpeg transcode failed ($code, $here of $size bytes): '
          '${'$said'.trim()}',
        );
      }
    } catch (_) {
      p.kill();
      rethrow;
    } finally {
      await out.close();
      await errors.cancel();
    }
  }
}
