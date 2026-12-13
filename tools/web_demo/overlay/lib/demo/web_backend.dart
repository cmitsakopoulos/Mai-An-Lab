// The web demo's player. A file the visitor opened plays for real through
// an <audio> element; the made-up library has no audio, so its tracks run
// on a clock: the position moves and the queue advances as if they played.
import 'dart:async';

import 'package:maian_web_shims/audio.dart';
import 'package:maian_web_shims/io.dart' show MemDisk;

import '../player/play_queue.dart';
import '../player/playback_backend.dart';
import '../player/queue_entry.dart';

class WebPlaybackBackend implements PlaybackBackend {
  WebPlaybackBackend() {
    _audio.ticks.listen((_) => _emit());
    _audio.ended.listen((_) => _finished());
    _audio.errors.listen((m) {
      final r = _row;
      _failures.add((
        message: m,
        title: r?.title ?? '',
        artist: r?.artist ?? '',
        action: 'skipped',
      ));
      _finished();
    });
  }

  final _audio = HtmlAudio();
  final _rows = <QueueEntry>[];
  final _changes = StreamController<void>.broadcast();
  final _failures = StreamController<PlaybackFailure>.broadcast();
  final _listens = StreamController<Listen>.broadcast();

  int? _index;
  bool _playing = false;
  Processing _processing = Processing.idle;
  bool _shuffle = false;
  List<int> _order = const [];
  Repeat _repeat = Repeat.none;

  // The clock for tracks without audio.
  Timer? _timer;
  double _simPos = 0;

  QueueEntry? get _row =>
      (_index == null || _index! >= _rows.length) ? null : _rows[_index!];
  bool get _real => _audio.loaded;

  void _emit() => _changes.add(null);

  @override
  Stream<void> get changes => _changes.stream;
  @override
  Stream<PlaybackFailure> get failures => _failures.stream;
  @override
  Stream<Listen> get listens => _listens.stream;

  @override
  bool get playing => _playing;
  @override
  Processing get processing => _processing;
  @override
  Duration get position =>
      _secs(_real ? _audio.position : _simPos);
  @override
  Duration? get duration {
    if (_real) return _audio.duration == null ? null : _secs(_audio.duration!);
    final d = _row?.duration ?? 0;
    return _row == null ? null : _secs(d > 0 ? d : 180);
  }

  double get _durS => (duration?.inMilliseconds ?? 0) / 1000;

  @override
  int? get currentIndex => _index;
  @override
  List<int> get shuffleIndices => _shuffle ? _order : const [];
  @override
  int get length => _rows.length;
  @override
  String? idAt(int? i) =>
      (i == null || i < 0 || i >= _rows.length) ? null : _rows[i].src;
  @override
  String? artFor(String src) {
    final path = src.startsWith('file:') ? Uri.parse(src).toFilePath() : src;
    final dir = MemDisk.parentOf(path);
    for (final name in const ['cover.jpg', 'cover.png']) {
      final f = '$dir/$name';
      if (MemDisk.files[f]?.isNotEmpty ?? false) return f;
    }
    return null;
  }

  static Duration _secs(double s) =>
      Duration(milliseconds: (s * 1000).round());

  static String _mime(String path) {
    final p = path.toLowerCase();
    if (p.endsWith('.mp3')) return 'audio/mpeg';
    if (p.endsWith('.m4a') || p.endsWith('.aac') || p.endsWith('.alac')) {
      return 'audio/mp4';
    }
    if (p.endsWith('.ogg') || p.endsWith('.opus')) return 'audio/ogg';
    if (p.endsWith('.wav')) return 'audio/wav';
    if (p.endsWith('.flac')) return 'audio/flac';
    return 'audio/*';
  }

  /// Loads row [_index]: its bytes if the visitor opened the file, else the
  /// clock.
  void _load() {
    _timer?.cancel();
    _simPos = 0;
    final r = _row;
    if (r == null) {
      _audio.unload();
      _processing = Processing.idle;
      return;
    }
    final bytes = MemDisk.files[MemDisk.norm(r.path)];
    if (bytes != null && bytes.isNotEmpty) {
      _audio.load(bytes, _mime(r.path));
    } else {
      _audio.unload();
    }
    _processing = Processing.ready;
  }

  void _run() {
    _timer?.cancel();
    if (!_playing || _row == null) return;
    if (_real) {
      unawaited(_audio.play());
      return;
    }
    _timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      _simPos += 0.25;
      if (_simPos >= _durS) {
        _finished();
      } else {
        _emit();
      }
    });
  }

  void _halt() {
    _timer?.cancel();
    _audio.pause();
  }

  void _logListen() {
    final r = _row;
    if (r == null) return;
    final listened = _real ? _audio.position : _simPos;
    if (listened < 1) return;
    _listens.add((path: r.path, listenedS: listened, durationS: _durS));
  }

  /// The playing row reached its end: the next one, as the native player
  /// moves on by itself.
  void _finished() {
    _logListen();
    final next = _step(1);
    if (_repeat == Repeat.one) {
      _load();
    } else if (next != null) {
      _index = next;
      _load();
    } else {
      _playing = false;
      _halt();
      _processing = Processing.completed;
      _emit();
      return;
    }
    _run();
    _emit();
  }

  /// The row [by] steps away in play order (shuffle-aware), or null.
  int? _step(int by) {
    final i = _index;
    if (i == null || _rows.isEmpty) return null;
    final order = _shuffle ? _order : [for (var k = 0; k < _rows.length; k++) k];
    var at = order.indexOf(i) + by;
    if (at >= order.length || at < 0) {
      if (_repeat != Repeat.all) return null;
      at %= order.length;
    }
    return order[at];
  }

  List<int> _shuffled(int first) {
    final rest = [for (var i = 0; i < _rows.length; i++) if (i != first) i]
      ..shuffle();
    return [first, ...rest];
  }

  @override
  void setPaths({required String ledgerPath, required String resumePath}) {}

  @override
  Future<void> setPlaylist(
    List<QueueEntry> items,
    int start, {
    required bool autoplay,
    bool? shuffle,
    bool keepListen = false,
  }) async {
    if (!keepListen) _logListen();
    _halt();
    _rows
      ..clear()
      ..addAll(items);
    if (shuffle != null) _shuffle = shuffle;
    _index = items.isEmpty ? null : start.clamp(0, items.length - 1);
    if (_shuffle) _order = _shuffled(_index ?? 0);
    _load();
    if (autoplay) _playing = true;
    _run();
    _emit();
  }

  @override
  Future<void> splice(List<SpliceEdit> edits) async {
    final before = _row;
    for (final e in edits) {
      _rows.removeRange(e.start, e.start + e.deleteCount);
      _rows.insertAll(e.start, e.items);
      _shift(e);
    }
    if (_shuffle) _order = _shuffled(_index ?? 0);
    if (!identical(before, _row)) {
      _load();
      _run();
    }
    _emit();
  }

  void _shift(SpliceEdit e) {
    var cur = _index;
    if (cur == null) return;
    if (e.deleteCount > 0) {
      if (e.start + e.deleteCount <= cur) {
        cur -= e.deleteCount;
      } else if (e.start <= cur) {
        cur = e.start;
      }
    }
    if (e.items.isNotEmpty && e.start <= cur) cur += e.items.length;
    _index = _rows.isEmpty ? null : cur.clamp(0, _rows.length - 1);
  }

  @override
  Future<void> move(int from, int to) async {
    final cur = _index;
    _rows.insert(to, _rows.removeAt(from));
    if (cur != null) {
      if (from == cur) {
        _index = to;
      } else if (from < cur && cur <= to) {
        _index = cur - 1;
      } else if (to <= cur && cur < from) {
        _index = cur + 1;
      }
    }
    _emit();
  }

  @override
  Future<void> skipTo(int index, {bool autoplay = true}) async {
    _logListen();
    _halt();
    _index = index;
    _load();
    if (autoplay) _playing = true;
    _run();
    _emit();
  }

  @override
  Future<void> setShuffle(bool enabled) async {
    _shuffle = enabled;
    _order = enabled ? _shuffled(_index ?? 0) : const [];
    _emit();
  }

  @override
  Future<void> setRepeat(Repeat mode) async => _repeat = mode;

  @override
  Future<void> play() async {
    if (_row == null) return;
    if (_processing == Processing.completed) _load();
    _playing = true;
    _run();
    _emit();
  }

  @override
  Future<void> pause() async {
    _playing = false;
    _halt();
    _emit();
  }

  @override
  Future<void> stop() async {
    _playing = false;
    _halt();
    _processing = Processing.idle;
    _emit();
  }

  @override
  Future<void> seek(Duration p) async {
    final s = p.inMilliseconds / 1000;
    if (_real) {
      _audio.position = s;
    } else {
      _simPos = s;
    }
    _emit();
  }

  @override
  Future<void> setLoudnessBoost(double gainDb) async {}

  @override
  Future<void> setEqGains(List<double> gains) async {}

  @override
  RemoteControls? remoteControls;

  @override
  Future<void> skipToNext() async {
    final r = remoteControls;
    if (r != null) return r.next();
    final n = _step(1);
    if (n != null) await skipTo(n, autoplay: _playing);
  }

  @override
  Future<void> skipToPrevious() async {
    final r = remoteControls;
    if (r != null) return r.previous();
    final n = _step(-1);
    if (n != null) await skipTo(n, autoplay: _playing);
  }
}
