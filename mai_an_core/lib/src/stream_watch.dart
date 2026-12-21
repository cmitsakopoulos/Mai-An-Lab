import 'dart:async';
import 'dart:math' as math;

/// Receives what a [StreamWatch] saw: a kind (`stream.start`, …) and its
/// facts, for the link journal and the log.
typedef StreamWatchEmit =
    void Function(String kind, Map<String, Object?> data);

/// Watches streams for the logs (5.3): remote streaming failed and left
/// no trace. Each stream, named by a key the caller picks, reports once
/// when it starts (song, from, to, route, quality), how long its first
/// part took, any part slow enough to pause playback, why it failed, and
/// a summary once it goes quiet. Watching only: nothing here changes how
/// a stream behaves.
class StreamWatch {
  StreamWatch(
    this.emit, {
    this.slowPart = const Duration(seconds: 4),
    this.slowEvery = const Duration(seconds: 30),
    this.quiet = const Duration(seconds: 20),
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  final StreamWatchEmit emit;

  /// A part that takes this long is said (512 KB in 4 s is ~1 Mbit/s,
  /// slower than a CD-quality FLAC plays).
  final Duration slowPart;

  /// At most one slow-part line per stream this often.
  final Duration slowEvery;

  /// A stream with no part for this long is summed up and closed.
  final Duration quiet;
  final DateTime Function() _now;

  final _open = <String, _Watched>{};

  /// What each stream was, so a part after its summary (a seek, the
  /// player asking again) carries on under the same name.
  final _about = <String, Map<String, Object?>>{};

  /// Streams open now, for tests.
  int get openCount => _open.length;

  /// A stream starts: [about] says what it is (`song`, `from`, `to`,
  /// `via`, `quality`, …). A stream open under [key] is summed up first.
  void start(String key, Map<String, Object?> about) {
    final was = _open.remove(key);
    if (was != null) _close(key, was);
    _remember(key, about);
    final w = _open[key] = _Watched(_now());
    emit('stream.start', about);
    _arm(key, w);
  }

  /// A part of [bytes] arrived, or went out, in [ms].
  void part(String key, int bytes, int ms) {
    var w = _open[key];
    final fresh = w == null;
    w ??= _open[key] = _Watched(_now())..resumed = true;
    w.parts++;
    w.bytes += bytes;
    w.busyMs += ms;
    w.slowest = math.max(w.slowest, ms);
    final now = _now();
    if (w.parts == 1 && !fresh) {
      emit('stream.first', {
        ..._tag(key),
        'ms': now.difference(w.started).inMilliseconds,
        'bytes': bytes,
      });
    } else if (ms >= slowPart.inMilliseconds &&
        (w.saidSlow == null || now.difference(w.saidSlow!) >= slowEvery)) {
      w.saidSlow = now;
      emit('stream.slow', {
        ..._tag(key),
        'ms': ms,
        'bytes': bytes,
        'kbps': kbps(bytes, ms),
      });
    }
    _arm(key, w);
  }

  /// The stream failed: [why] in words.
  void fail(String key, String why, [Map<String, Object?> about = const {}]) {
    if (about.isNotEmpty) _remember(key, {...?_about[key], ...about});
    final w = _open.remove(key);
    w?.timer?.cancel();
    emit('stream.fail', {
      ..._tag(key),
      'why': why,
      if (w != null) ...{
        'parts': w.parts,
        'bytes': w.bytes,
        'secs': _secs(w.started),
      },
    });
  }

  /// The stream is done (whole, or let go): its summary now.
  void end(String key) {
    final w = _open.remove(key);
    if (w != null) _close(key, w);
  }

  /// Every open stream summed up (the app is closing).
  void flush() {
    for (final k in [..._open.keys]) {
      end(k);
    }
  }

  void _arm(String key, _Watched w) {
    w.timer?.cancel();
    w.timer = Timer(quiet, () {
      if (!identical(_open[key], w)) return;
      if (w.parts == 0) {
        // Started, and nothing came: said once, still waiting.
        if (w.saidStuck) return;
        w.saidStuck = true;
        emit('stream.stuck', {..._tag(key), 'secs': _secs(w.started)});
        return;
      }
      _open.remove(key);
      _close(key, w);
    });
  }

  void _close(String key, _Watched w) {
    w.timer?.cancel();
    if (w.parts == 0) return;
    emit('stream.done', {
      ..._tag(key),
      'parts': w.parts,
      'bytes': w.bytes,
      'secs': _secs(w.started),
      // The rate while parts were moving: the wire's speed, not the
      // player's pace.
      'kbps': kbps(w.bytes, w.busyMs),
      'slowest_ms': w.slowest,
      if (w.resumed) 'resumed': true,
    });
  }

  int _secs(DateTime from) => _now().difference(from).inSeconds;

  void _remember(String key, Map<String, Object?> about) {
    _about.remove(key);
    _about[key] = about;
    while (_about.length > 64) {
      _about.remove(_about.keys.first);
    }
  }

  /// The few facts every later line repeats, so each reads alone.
  Map<String, Object?> _tag(String key) {
    final a = _about[key];
    if (a == null) return {'key': short(key)};
    return {
      for (final k in const ['song', 'from', 'to', 'via', 'quality'])
        if (a[k] != null) k: a[k],
    };
  }

  /// kbit/s for [bytes] in [ms].
  static int kbps(int bytes, int ms) =>
      ms <= 0 ? 0 : (bytes * 8 / ms).round();

  /// A cache key cut short for a log line.
  static String short(String key) =>
      key.length <= 12 ? key : key.substring(0, 12);

  /// The event as one line for a log file: `Stream "Song" from Pixel to
  /// Mac (remote relay): first part in 7.2 s`.
  static String line(String kind, Map<String, Object?> d) {
    final song = d['song'] == null ? 'a song' : '"${d['song']}"';
    final ends = [
      if (d['from'] != null) 'from ${d['from']}',
      if (d['to'] != null) 'to ${d['to']}',
    ].join(' ');
    final how = [
      if (d['via'] != null) '${d['via']}',
      if (d['quality'] != null) '${d['quality']}',
    ].join(', ');
    final head = [
      'Stream $song',
      if (ends.isNotEmpty) ends,
      if (how.isNotEmpty) '($how)',
    ].join(' ');
    String s(Object? ms) => ms is num ? (ms / 1000).toStringAsFixed(1) : '?';
    return switch (kind) {
      'stream.start' => '$head: starting',
      'stream.first' => '$head: first part in ${s(d['ms'])} s',
      'stream.slow' =>
        '$head: a part took ${s(d['ms'])} s (${d['kbps']} kbit/s), '
            'playback may pause',
      'stream.stuck' => '$head: nothing arrived in ${d['secs']} s',
      'stream.done' =>
        '$head: ${d['parts']} parts, ${_mb(d['bytes'])} in ${d['secs']} s '
            '(${d['kbps']} kbit/s), slowest part ${s(d['slowest_ms'])} s',
      'stream.fail' => '$head failed: ${d['why']}',
      'stream.ask' => '$head: asked first (${d['why']})',
      _ => '$head: $kind',
    };
  }

  static String _mb(Object? bytes) => bytes is num
      ? bytes >= 1 << 20
            ? '${(bytes / (1 << 20)).toStringAsFixed(1)} MB'
            : '${(bytes / 1024).round()} KB'
      : '?';
}

class _Watched {
  _Watched(this.started);
  final DateTime started;
  int parts = 0;
  int bytes = 0;
  int busyMs = 0;
  int slowest = 0;
  bool resumed = false;
  bool saidStuck = false;
  DateTime? saidSlow;
  Timer? timer;
}
