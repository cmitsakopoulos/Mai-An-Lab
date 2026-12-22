import 'dart:async';

/// A system grant to keep running in the background (iOS: a continued
/// processing task with its progress, else UIKit's short grace).
abstract class CopyGrant {
  void progress(int done, int total, String detail);
  Future<void> end({required bool success});
}

/// Starts a grant titled [title]; [paused] is called with iOS's reason when
/// it takes the time back. Null where none is needed (Android keeps the
/// link with its foreground service) or none could start.
typedef CopyGrantStarter =
    Future<CopyGrant?> Function(
      String title,
      String path,
      void Function(String reason) paused,
    );

/// The computer copying this phone's songs for its queue, so they play on
/// while this phone is locked (the computer's `keepAhead`): its `file.range`
/// parts say `keep: {i, n}`.
///
/// Songs that only this phone holds play on the computer from the parts it
/// fetches. An iPhone stops answering soon after its screen locks, so the
/// computer fetches the queue's songs whole first. While those parts come,
/// the link is held in the background ([active]: the sync manager keeps it,
/// as for a transfer) and on iOS a background task with its progress keeps
/// the app running until they are all there, or iOS ends it. The hold ends
/// when the last song has been sent in full, or no part came for
/// [quiet] (the computer's queue changed, or it has them all).
class MacCopyHold {
  MacCopyHold({
    required this.computer,
    this.grant,
    this.onChange,
    this.say,
    this.quiet = const Duration(seconds: 12),
  });

  /// The computer's name, for the words.
  final String Function() computer;
  final CopyGrantStarter? grant;

  /// The hold started or ended: the background link is decided again.
  final void Function()? onChange;

  /// A short message for the listener.
  final void Function(String text)? say;
  final Duration quiet;

  CopyGrant? _grant;
  Timer? _quietTimer;
  final _uploads = <Timer>{};
  bool _active = false;
  bool _announced = false;
  int _run = 0;
  (String, int, int, int)? _song;
  final _sent = <(int, int)>[];
  (int, int, String)? _progress;

  bool get active => _active;

  // The idle timeout applies between uploads only. Companion waits up to
  // 30 seconds for file.range. Don't give up the original iOS task while
  // an upload is still answering, or let a hung request hold it forever.
  void _watchIdle() {
    _quietTimer?.cancel();
    if (_uploads.isEmpty) {
      _quietTimer = Timer(quiet, () => _end(success: !_announced));
    }
  }

  /// Call the returned function once in finally. A false result means
  /// the request expired or iOS ended its task. Discard late progress.
  bool Function() beginRange(String path) {
    prepare(path);
    _quietTimer?.cancel();
    late final Timer limit;
    bool finish() {
      if (!_uploads.remove(limit)) return false;
      limit.cancel();
      _watchIdle();
      return true;
    }

    limit = Timer(const Duration(seconds: 30), finish);
    _uploads.add(limit);
    return finish;
  }

  /// Request execution while the handover gesture is still in the foreground.
  /// Waiting for the Mac to resolve the queue and receive the first upload
  /// can miss the window in which iOS accepts a continued task.
  void prepare(String path) {
    _watchIdle();
    if (_active) return;
    _active = true;
    final run = ++_run;
    onChange?.call();
    final start = grant;
    if (start != null) unawaited(_request(start, run, path));
  }

  Future<void> _request(CopyGrantStarter start, int run, String path) async {
    final g = await start('Copying songs to ${computer()}', path, (_) {
      if (run == _run) _end(success: false);
    });
    if (run != _run) {
      await g?.end(success: false);
      return;
    }
    _grant = g;
    if (_progress case final p?) g?.progress(p.$1, p.$2, p.$3);
  }

  /// The Mac may request the playhead and tail before the beginning.
  /// Merge overlapping ranges so seeks and retries never double-count.
  int _record(int start, int end) {
    var i = 0;
    while (i < _sent.length && _sent[i].$2 < start) {
      i++;
    }
    while (i < _sent.length && _sent[i].$1 <= end) {
      final (a, b) = _sent.removeAt(i);
      if (a < start) start = a;
      if (b > end) end = b;
    }
    _sent.insert(i, (start, end));
    return _sent.fold<int>(0, (sum, r) => sum + r.$2 - r.$1);
  }

  void served(
    Map<String, Object?> keep,
    String path,
    int start,
    int length,
    int total,
  ) {
    final i = keep['i'], n = keep['n'];
    if (i is! int ||
        n is! int ||
        i < 0 ||
        i >= n ||
        start < 0 ||
        length <= 0 ||
        start + length > total) {
      return;
    }
    prepare(path);
    if (!_announced) {
      _announced = true;
      say?.call(
        n == 1
            ? 'Copying this song to ${computer()}'
            : 'Copying $n songs to ${computer()}',
      );
    }
    final key = (path, i, n, total);
    if (key != _song) {
      _sent.clear();
      _song = key;
    }
    final sent = _record(start, start + length);
    final done = i * 1000 + sent * 1000 ~/ total;
    final detail = 'Song ${i + 1} of $n';
    _progress = (done, n * 1000, detail);
    _grant?.progress(done, n * 1000, detail);
    // Previously cached bytes may never be requested. The quiet timeout
    // handles that case. Only the Mac knows what it has actually stored.
    if (i == n - 1 && sent == total) _end(success: true);
  }

  void _end({required bool success}) {
    _quietTimer?.cancel();
    _quietTimer = null;
    for (final timer in _uploads) {
      timer.cancel();
    }
    _uploads.clear();
    if (!_active) return;
    _active = false;
    _announced = false;
    _progress = null;
    _sent.clear();
    _song = null;
    _run++;
    final g = _grant;
    _grant = null;
    unawaited(g?.end(success: success));
    onChange?.call();
  }

  void dispose() => _end(success: false);
}
