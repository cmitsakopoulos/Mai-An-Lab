/// Wrong pairing PINs. A PIN has 4 digits and a server listens all year, so
/// a new PIN after a few wrong ones isn't enough: a script on the same
/// network tries them all in under a second. Every [tries] wrong ones also
/// pause pairing, a minute at first and four times longer each time, up to
/// a day.
class PinGuard {
  PinGuard({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  final DateTime Function() _clock;

  static const tries = 5;
  static const longest = Duration(days: 1);

  int _wrong = 0, _pauses = 0;
  DateTime? _until, _last;

  /// How long pairing stays paused; null when it is open.
  Duration? get paused {
    final left = _until?.difference(_clock());
    return left == null || left <= Duration.zero ? null : left;
  }

  /// A wrong PIN. True when pairing pauses for it, and the PIN should
  /// change.
  bool wrong() {
    final now = _clock();
    // A quiet day (after any pause) forgets the earlier ones.
    final quietSince = switch ((_last, _until)) {
      (final a?, final b?) => a.isAfter(b) ? a : b,
      (final a, final b) => a ?? b,
    };
    if (quietSince != null && now.difference(quietSince) >= longest) reset();
    _last = now;
    if (++_wrong < tries) return false;
    _wrong = 0;
    var pause = const Duration(minutes: 1) * (1 << (2 * _pauses.clamp(0, 6)));
    if (pause > longest) pause = longest;
    _pauses++;
    _until = now.add(pause);
    return true;
  }

  /// A device paired, or someone at this computer asked for a new PIN.
  void reset() {
    _wrong = _pauses = 0;
    _until = _last = null;
  }

  /// What a device that asks meanwhile is told.
  String? get said => switch (paused) {
    null => null,
    final p =>
      'Too many wrong PINs. Pairing opens again in ${words(p)}, or at once '
          'with a new PIN from the computer.',
  };

  /// "1 minute", "17 minutes", "5 hours": rounded up.
  static String words(Duration d) {
    final m = (d.inSeconds / 60).ceil();
    if (m <= 90) return m == 1 ? '1 minute' : '$m minutes';
    return '${(m / 60).ceil()} hours';
  }
}
