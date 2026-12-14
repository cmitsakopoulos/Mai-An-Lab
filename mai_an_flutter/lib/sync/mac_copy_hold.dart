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
/// when the last part of the last song is sent, or no part came for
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
  bool _granting = false;
  Timer? _quietTimer;
  bool _active = false;
  int _songs = 0;
  int _run = 0;

  /// Whether the computer is copying now.
  bool get active => _active;

  /// One part sent: song [keep]`.i` of `n`, bytes `[start, start + length)`
  /// of [total].
  void served(
    Map<String, Object?> keep,
    String path,
    int start,
    int length,
    int total,
  ) {
    final i = (keep['i'] as num?)?.toInt() ?? 0;
    final n = (keep['n'] as num?)?.toInt() ?? 1;
    if (n <= 0 || total <= 0) return;
    _quietTimer?.cancel();
    _quietTimer = Timer(quiet, () => _end(success: true, finished: false));
    final name = computer();
    if (!_active) {
      _active = true;
      _songs = n;
      final run = ++_run;
      say?.call(
        n == 1
            ? 'Copying this song to $name, so it keeps playing when this '
                  'iPhone locks'
            : 'Copying $n songs to $name, so they keep playing when this '
                  'iPhone locks',
      );
      onChange?.call();
      _startGrant(run, name, path);
    }
    _songs = n;
    final per = 1000;
    final done = i * per + ((start + length) * per ~/ total).clamp(0, per);
    _grant?.progress(done, n * per, 'Song ${i + 1} of $n');
    if (i >= n - 1 && start + length >= total) {
      _end(success: true, finished: true);
    }
  }

  void _startGrant(int run, String name, String path) {
    final start = grant;
    if (start == null || _granting) return;
    _granting = true;
    unawaited(
      start('Copying songs to $name', path, (reason) {
        // iOS took the time back: what reached the computer plays.
        if (run == _run) _end(success: false, finished: false);
      }).then((g) {
        _granting = false;
        if (run != _run || !_active) {
          unawaited(g?.end(success: true));
          return;
        }
        _grant = g;
      }),
    );
  }

  void _end({required bool success, required bool finished}) {
    _quietTimer?.cancel();
    _quietTimer = null;
    if (!_active) return;
    _active = false;
    _run++;
    final g = _grant;
    _grant = null;
    unawaited(g?.end(success: success));
    if (finished && _songs > 0) {
      say?.call(
        _songs == 1
            ? 'The song is on ${computer()}: it plays on if this iPhone locks'
            : 'The queue is on ${computer()}: it plays on if this iPhone '
                  'locks',
      );
    }
    onChange?.call();
  }

  void dispose() {
    _quietTimer?.cancel();
    _run++;
    unawaited(_grant?.end(success: false));
  }
}
