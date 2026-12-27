import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart' show OpusMp4;

import 'ffmpeg.dart';

/// Smaller copies made for streaming over a thin link (5.3 R7): a song's
/// file converted once, kept in [dir] and served in parts like the
/// original. The oldest are removed past [capBytes].
class LiteCopies {
  LiteCopies(this.dir, {this.capBytes = 1024 * 1024 * 1024});

  final Directory dir;
  final int capBytes;

  final _making = <String, Future<File>>{};
  final _coming = <String, Future<LiteCopy>>{};

  /// Files that couldn't be made while they are sent: converted whole.
  final _wholeOnly = <String>{};

  File _file(String key, FormatProfile format) {
    // AAC 256 was the only one at first, and its files keep that name.
    final name = format == FormatProfile.aac256
        ? _safe(key)
        : _safe('$key.${format.wire}');
    return File('${dir.path}/$name.${format.extension ?? 'm4a'}');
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
  /// (5.3 R7), any device format for a fill at lower res (5.3 H3).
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

  /// The copy of [key] for a listener, who has it as it is made: Opus 256
  /// of a lossless file, whose size is known before it is converted
  /// ([OpusMp4]). Any other is converted whole first, as [get] does; so is
  /// one that couldn't be made this way.
  Future<LiteCopy> stream(
    String key,
    String src,
    Ffmpeg ffmpeg, {
    required FormatProfile format,
  }) async {
    final out = _file(key, format);
    if (_whole(out) ||
        format != FormatProfile.opus256 ||
        _wholeOnly.contains(out.path)) {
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
          ? OpusMp4.of(probe?.durationSeconds)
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
              copy._finish();
              _trim(keep: out.path);
            },
            onError: (Object e, StackTrace st) {
              _clear(out);
              _clear(_mark(out));
              _wholeOnly.add(out.path);
              over();
              copy._fail(e, st);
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
        if (total > capBytes &&
            f.path != keep &&
            !_coming.containsKey(f.path)) {
          f.deleteSync();
          _clear(_mark(f));
        }
      }
    } catch (_) {}
  }

  static String _safe(String key) =>
      key.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
}

/// A converted copy that may still be growing: [size] is what it will be,
/// and [upTo] waits for the part wanted.
class LiteCopy {
  LiteCopy._(this.file, this.size);

  LiteCopy.whole(this.file) : size = file.lengthSync() {
    _finish();
  }

  final File file;
  final int size;

  int _here = 0;
  final _done = Completer<void>();
  final _waiting = <(int, Completer<void>)>[];

  /// Ends when all of it is there, or with why it can't be.
  Future<void> get done => _done.future;

  /// Once the first [end] bytes are in [file]; throws when they won't be.
  Future<void> upTo(int end) {
    if (_done.isCompleted) return done;
    if (_here >= end) return Future.value();
    final c = Completer<void>();
    _waiting.add((end, c));
    return c.future;
  }

  Future<void> _make(Process p, OpusMp4 m) async {
    final said = StringBuffer();
    final errors = p.stderr
        .transform(const SystemEncoding().decoder)
        .listen(said.write);
    final out = await file.open(mode: FileMode.write);
    try {
      await out.writeFrom(m.header);
      _reached(m.header.length);
      await for (final bytes in p.stdout) {
        if (_here + bytes.length > size) {
          throw StateError('ffmpeg made more than the song is long');
        }
        await out.writeFrom(bytes);
        _reached(_here + bytes.length);
      }
      final code = await p.exitCode;
      if (code != 0 || _here != size) {
        throw StateError(
          'ffmpeg transcode failed ($code, $_here of $size bytes): '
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

  void _reached(int at) {
    _here = at;
    _waiting.removeWhere((w) {
      if (w.$1 > at) return false;
      w.$2.complete();
      return true;
    });
  }

  void _finish() {
    _reached(size);
    if (!_done.isCompleted) _done.complete();
  }

  void _fail(Object e, StackTrace st) {
    _done.future.ignore();
    _done.completeError(e, st);
    for (final (_, c) in _waiting) {
      c.completeError(e, st);
    }
    _waiting.clear();
  }
}
