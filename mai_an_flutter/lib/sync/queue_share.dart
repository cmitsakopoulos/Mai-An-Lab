import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/library_repository.dart' show Track;
import '../player/player_controller.dart';
import '../player/queue_entry.dart';

/// What the Mac may see of the play queue and do with it.
abstract interface class RemoteQueue implements Listenable {
  /// Every row, in row order.
  List<QueueEntry> get rows;

  /// The playing row's index (row 0 after a stop, as the queue sheet shows).
  int get current;
  bool get shuffle;

  /// Rows from the playing one on, in play order: (row index, row).
  List<(int, QueueEntry)> upcoming();

  /// Something only the play order changes (shuffle), folded into the rev.
  int get orderHash;

  void playAt(int index);
  void removeAt(int index);
  void move(int from, int to);

  /// Right after the playing row, in this order (Play next).
  void insertNext(List<QueueEntry> rows);

  /// Last of the listener's picks (Add to queue).
  void addLast(List<QueueEntry> rows);
  void removeIndices(List<int> indices);

  /// The queue becomes [rows], playing from [start] (a playlist played
  /// from the Mac, as a tap in a list does on the phone).
  void replaceWith(List<QueueEntry> rows, int start);

  /// Rows for the [paths] that are tracks in the library.
  Future<Map<String, QueueEntry>> lookup(List<String> paths);
}

/// [RemoteQueue] over the app's [PlayerController].
class PlayerQueue implements RemoteQueue {
  PlayerQueue(this.p, this.tracks);
  final PlayerController p;
  final Future<Map<String, Track>> Function(List<String> paths) tracks;

  @override
  void addListener(VoidCallback l) => p.addListener(l);
  @override
  void removeListener(VoidCallback l) => p.removeListener(l);
  @override
  List<QueueEntry> get rows => p.queue.entries;
  @override
  int get current => p.queue.currentIndex;
  @override
  bool get shuffle => p.shuffle;
  @override
  List<(int, QueueEntry)> upcoming() =>
      p.queue.isEmpty ? const [] : p.queue.upcoming(p.shuffleIndices);
  @override
  int get orderHash => p.shuffle ? Object.hashAll(p.shuffleIndices) : 0;
  @override
  void playAt(int index) => p.playTrackAt(index);
  @override
  void removeAt(int index) => p.removeAt(index);
  @override
  void move(int from, int to) => p.moveRow(from, to);
  @override
  void insertNext(List<QueueEntry> rows) =>
      p.insertAfter([for (final r in rows) r.asQueued()]);
  @override
  void addLast(List<QueueEntry> rows) => p.queueLastEntries(rows);
  @override
  void removeIndices(List<int> indices) => p.removeIndices(indices);
  @override
  void replaceWith(List<QueueEntry> rows, int start) =>
      p.setQueueEntries(rows, startIndex: start);
  @override
  Future<Map<String, QueueEntry>> lookup(List<String> paths) async => {
    for (final e in (await tracks(paths)).entries)
      e.key: QueueEntry.fromTrack(e.value),
  };
}

/// Companion v3 step 4: the play queue on the Mac. While the live link is
/// up the phone sends a `queue` frame when the queue changes (debounced):
/// the playing row and the next [cap] in play order, with a `rev`. The
/// Mac's queue commands carry the `rev` they saw (and the row's `path`);
/// one that edits by index against an older queue is refused unless that
/// row is still the track named, and the Mac redraws from the next frame.
class QueueShare {
  QueueShare(
    this.queue, {
    this.debounce = const Duration(milliseconds: 150),
    this.cap = 200,
  });

  final RemoteQueue queue;
  final Duration debounce;

  /// Upcoming rows sent after the playing one.
  final int cap;

  /// Tracks in one Play next / Add to queue.
  static const maxPaths = 500;

  /// The commands this handles (the rest of `cmd` is [NowShare]'s).
  static const ops = {
    'queue_next',
    'queue_last',
    'move',
    'remove',
    'play_at',
    'clear_upcoming',
    'play_paths',
  };

  void Function(Map<String, Object?> frame)? _send;
  Timer? _debounce;
  int _sig = 0;
  int _rev = 0;
  int _sentRev = -1;

  bool get attached => _send != null;

  /// The queue's revision: it moves on every change the Mac must see.
  int get rev {
    _refresh();
    return _rev;
  }

  void attach(void Function(Map<String, Object?> frame) send) {
    detach();
    _send = send;
    queue.addListener(_changed);
    _refresh();
    _sendNow();
  }

  void detach() {
    if (_send == null) return;
    _send = null;
    queue.removeListener(_changed);
    _debounce?.cancel();
    _debounce = null;
    _sentRev = -1;
  }

  /// Rows by identity (the same song may be queued twice), the playing
  /// row and the play order.
  int _signature() {
    final rows = queue.rows;
    return Object.hash(
      Object.hashAll([for (final r in rows) identityHashCode(r)]),
      rows.length,
      queue.current,
      queue.shuffle,
      queue.orderHash,
    );
  }

  /// Bumps [_rev] when the queue changed; true if it did.
  bool _refresh() {
    final s = _signature();
    if (s == _sig && _rev > 0) return false;
    _sig = s;
    _rev++;
    return true;
  }

  void _changed() {
    _refresh();
    if (_rev != _sentRev) _soon();
  }

  void _soon() {
    if (_send == null) return;
    _debounce?.cancel();
    _debounce = Timer(debounce, _sendNow);
  }

  void _sendNow() {
    final send = _send;
    if (send == null) return;
    _debounce?.cancel();
    _debounce = null;
    _refresh();
    _sentRev = _rev;
    final up = queue.upcoming();
    send({
      't': 'queue',
      'rev': _rev,
      'current': up.isEmpty ? null : up.first.$1,
      'shuffle': queue.shuffle,
      'total': up.length,
      'rows': [
        for (final (i, r) in up.take(cap + 1))
          {
            'i': i,
            'path': r.path,
            'title': r.title,
            'artist': r.artist,
            'dur': (r.duration * 1000).round(),
            if (r.queued) 'q': true,
            if (r.autoplay) 'ap': true,
          },
      ],
    });
  }

  /// A queue `cmd` from the Mac: applied, and the `ack` to send back.
  Future<Map<String, Object?>> handle(Map<String, Object?> f) async {
    Map<String, Object?> ack(bool ok, [String? error]) => {
      't': 'ack',
      'id': f['id'],
      'ok': ok,
      'error': ?error,
    };
    final op = f['op'];
    if (!ops.contains(op)) return ack(false, 'Unknown command $op');
    _refresh();
    final rows = queue.rows;
    final cur = queue.current;
    int? index(String key) {
      final v = f[key];
      return v is num && v >= 0 && v < rows.length ? v.toInt() : null;
    }

    // Edits by index only make sense against the queue the Mac saw, or
    // when the row there is still the track it names (edits in a row,
    // sent before the frame of the one before came back).
    if (const {'move', 'remove', 'play_at'}.contains(op) && f['rev'] != _rev) {
      final i = index(op == 'move' ? 'from' : 'index');
      final path = f['path'];
      if (i == null || path is! String || rows[i].path != path) {
        return ack(false, 'The queue just changed on the phone. Try again.');
      }
    }
    switch (op) {
      case 'queue_next' || 'queue_last' || 'play_paths':
        final paths = [
          for (final p in (f['paths'] is List ? f['paths'] as List : const []))
            if (p is String && p.isNotEmpty) p,
        ];
        if (paths.isEmpty) return ack(false, 'Which tracks?');
        if (paths.length > maxPaths) return ack(false, 'Too many tracks');
        final Map<String, QueueEntry> found;
        try {
          found = await queue.lookup(paths.toSet().toList());
        } catch (e) {
          return ack(false, 'The library is busy: $e');
        }
        final add = [for (final p in paths) ?found[p]];
        if (add.isEmpty) return ack(false, 'Those tracks are not on the phone');
        if (op == 'play_paths') {
          // `start` names a row of [paths]; tracks gone from the library
          // drop out, so find where it landed.
          final s = f['start'];
          final want = s is num && s >= 0 && s < paths.length
              ? paths[s.toInt()]
              : null;
          final at = want == null
              ? 0
              : add.indexWhere((r) => r.path == want).clamp(0, add.length - 1);
          queue.replaceWith(add, at);
        } else if (op == 'queue_next') {
          queue.insertNext(add);
        } else {
          queue.addLast(add);
        }
      case 'play_at':
        final i = index('index');
        if (i == null) return ack(false, 'That row is gone');
        queue.playAt(i);
      case 'remove':
        final i = index('index');
        if (i == null) return ack(false, 'That row is gone');
        if (i == cur) return ack(false, 'That one is playing: skip it instead');
        queue.removeAt(i);
      case 'move':
        if (queue.shuffle) {
          return ack(false, 'Turn shuffle off on the phone to reorder');
        }
        final from = index('from'), to = index('to');
        if (from == null || to == null) return ack(false, 'That row is gone');
        if (from <= cur || to <= cur) {
          return ack(false, 'Only what plays next can be moved');
        }
        queue.move(from, to);
      case 'clear_upcoming':
        final after = [for (final (i, _) in queue.upcoming().skip(1)) i];
        if (after.isNotEmpty) queue.removeIndices(after);
    }
    // The Mac hears the result at once, not after the debounce.
    if (_refresh() || _rev != _sentRev) _soon();
    return ack(true);
  }
}
