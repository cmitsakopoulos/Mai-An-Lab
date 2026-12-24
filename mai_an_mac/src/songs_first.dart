import 'dart:async';

/// Songs go first (5.3): while one is being sent to a listener, or
/// converted for one, work nobody waits for (analysis, Convert copies,
/// hashing) starts nothing new. A listener who never pauses must not hold
/// it off for good, so after [patience] without a gap it goes on anyway,
/// at low priority (`Ffmpeg.background`).
class SongsFirst {
  SongsFirst({
    this.patience = const Duration(minutes: 2),
    this.lull = const Duration(seconds: 3),
  });

  final Duration patience;

  /// How long after a song's last part it still counts as being sent: a
  /// device asks for it in parts.
  final Duration lull;

  final _clock = Stopwatch()..start();
  int _now = 0;
  Duration? _since;
  Duration _last = Duration.zero;

  bool get _sending =>
      _since != null && (_now > 0 || _clock.elapsed - _last < lull);

  /// Whether background work should wait now.
  bool get busy => _sending && _clock.elapsed - _since! < patience;

  /// Marks a song as being sent or converted for as long as [job] runs.
  Future<T> during<T>(Future<T> Function() job) async {
    if (!_sending) _since = _clock.elapsed;
    _now++;
    try {
      return await job();
    } finally {
      _now--;
      _last = _clock.elapsed;
    }
  }

  /// Completes when it is background work's turn, or after [atMost].
  Future<void> turn({Duration? atMost}) async {
    final from = _clock.elapsed;
    while (busy && (atMost == null || _clock.elapsed - from < atMost)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }
}
