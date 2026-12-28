import 'dart:async';

import 'package:mai_an_lab/player/audio_handler.dart' show QueueShuffleOrder;
import 'package:mai_an_lab/player/play_queue.dart';
import 'package:mai_an_lab/player/playback_backend.dart';
import 'package:mai_an_lab/player/queue_entry.dart';

/// The native playlist as a list, like tests/test_queue_divergence.py's
/// FakeDart: applies ops (optionally slowly) and reports what it holds.
class FakeBackend implements PlaybackBackend {
  final rows = <QueueEntry>[];
  final ops = <String>[];
  Duration latency = Duration.zero;

  /// What a [seek] or [swapSource] waits for before it starts.
  Future<void>? busy;

  /// Makes the next splice throw, like Dart's RangeError on a bad edit.
  bool failNextSplice = false;

  @override
  bool playing = false;
  @override
  Processing processing = Processing.idle;
  @override
  Duration position = Duration.zero;
  @override
  Duration? duration;
  @override
  int? currentIndex;
  bool shuffleOn = false;
  List<int> order = const [];
  Repeat repeat = Repeat.none;
  String? ledgerPath;
  String? resumePath;

  final _changes = StreamController<void>.broadcast(sync: true);
  final _failures = StreamController<PlaybackFailure>.broadcast(sync: true);

  void emit() => _changes.add(null);

  @override
  Stream<void> get changes => _changes.stream;
  @override
  Stream<PlaybackFailure> get failures => _failures.stream;

  final listenEvents = StreamController<Listen>.broadcast(sync: true);
  @override
  Stream<Listen> get listens => listenEvents.stream;
  @override
  List<int> get shuffleIndices => shuffleOn ? order : const [];
  @override
  int get length => rows.length;
  @override
  String? idAt(int? i) =>
      (i == null || i < 0 || i >= rows.length) ? null : rows[i].src;
  @override
  String? artFor(String src) => covers[src];

  /// The covers found so far, and those [findArt] will find.
  final covers = <String, String>{};
  final hidden = <String, String>{};
  @override
  Future<void> findArt(QueueEntry row) async {
    if (hidden.remove(row.src) case final cover?) covers[row.src] = cover;
  }

  Future<void> _lag() =>
      latency == Duration.zero ? Future.value() : Future.delayed(latency);

  /// The player moving on by itself (gapless auto-advance, a notification
  /// skip).
  void advance([int by = 1]) {
    currentIndex = currentIndex! + by;
    position = Duration.zero;
    emit();
  }

  @override
  void setPaths({required String ledgerPath, required String resumePath}) {
    this.ledgerPath = ledgerPath;
    this.resumePath = resumePath;
  }

  @override
  Future<void> setPlaylist(
    List<QueueEntry> items,
    int start, {
    required bool autoplay,
    bool? shuffle,
    bool inOrder = false,
    bool keepListen = false,
  }) async {
    await _lag();
    ops.add('set_playlist');
    rows
      ..clear()
      ..addAll(items);
    if (shuffle != null) shuffleOn = shuffle;
    currentIndex = items.isEmpty ? null : start.clamp(0, items.length - 1);
    if (shuffleOn) {
      order = inOrder
          ? [for (var i = 0; i < rows.length; i++) i]
          : _shuffled(currentIndex ?? 0);
    }
    position = Duration.zero;
    processing = Processing.ready;
    if (autoplay) playing = true;
    emit();
  }

  List<int> _shuffled(int first) => [
    first,
    for (var i = rows.length - 1; i >= 0; i--)
      if (i != first) i,
  ];

  @override
  Future<void> splice(List<SpliceEdit> edits) async {
    await _lag();
    ops.add('splice');
    if (failNextSplice) {
      failNextSplice = false;
      throw RangeError('injected');
    }
    for (final e in edits) {
      if (e.start + e.deleteCount > rows.length) throw RangeError('splice');
      rows.removeRange(e.start, e.start + e.deleteCount);
      rows.insertAll(e.start, e.items);
      if (shuffleOn && e.behind != null) {
        order =
            (QueueShuffleOrder()
                  ..indices.addAll(order)
                  ..behind = e.behind
                  ..insert(e.start, e.items.length))
                .indices;
      }
      _shift(e);
    }
    emit();
  }

  /// How just_audio's index follows a ConcatenatingAudioSource edit: rows
  /// removed or inserted before the playing one shift it; removing the
  /// playing row leaves the index on the row that slid into its place.
  void _shift(SpliceEdit e) {
    var cur = currentIndex;
    if (cur == null) return;
    if (e.deleteCount > 0) {
      if (e.start + e.deleteCount <= cur) {
        cur -= e.deleteCount;
      } else if (e.start <= cur) {
        cur = e.start;
      }
    }
    if (e.items.isNotEmpty && e.start <= cur) cur += e.items.length;
    currentIndex = rows.isEmpty ? null : cur.clamp(0, rows.length - 1);
  }

  @override
  Future<void> swapSource(int index, QueueEntry row) async {
    if (busy case final wait?) await wait;
    await _lag();
    ops.add('swap_source');
    if (index < 0 || index >= rows.length) throw RangeError('swap');
    rows[index] = row;
    emit();
  }

  @override
  Future<void> move(int from, int to) async {
    await _lag();
    ops.add('move');
    final cur = currentIndex;
    rows.insert(to, rows.removeAt(from));
    if (cur != null) {
      if (from == cur) {
        currentIndex = to;
      } else if (from < cur && cur <= to) {
        currentIndex = cur - 1;
      } else if (to <= cur && cur < from) {
        currentIndex = cur + 1;
      }
    }
    emit();
  }

  @override
  Future<void> skipTo(int index, {bool autoplay = true}) async {
    await _lag();
    ops.add('skip');
    currentIndex = index;
    position = Duration.zero;
    if (autoplay) playing = true;
    emit();
  }

  @override
  Future<void> setShuffle(bool enabled) async {
    ops.add('shuffle');
    shuffleOn = enabled;
    order = enabled ? _shuffled(currentIndex ?? 0) : const [];
    emit();
  }

  @override
  Future<void> setRepeat(Repeat mode) async => repeat = mode;

  @override
  Future<void> play() async {
    ops.add('play');
    playing = true;
    emit();
  }

  @override
  Future<void> pause() async {
    ops.add('pause');
    playing = false;
    emit();
  }

  @override
  Future<void> stop() async {
    ops.add('stop');
    playing = false;
    processing = Processing.idle;
    emit();
  }

  @override
  Future<void> seek(Duration p) async {
    if (busy case final wait?) await wait;
    ops.add('seek');
    position = p;
    emit();
  }

  var eq = List<double>.filled(10, 0);

  @override
  @override
  Future<void> setEqGains(List<double> gains) async => eq = List.of(gains);

  /// Like the handler: the system's buttons go to the controller once it
  /// has registered, else move the player.
  @override
  RemoteControls? remoteControls;

  @override
  Future<void> skipToNext() async {
    final r = remoteControls;
    r == null ? advance() : r.next();
  }

  @override
  Future<void> skipToPrevious() async {
    final r = remoteControls;
    r == null ? advance(-1) : r.previous();
  }
}
