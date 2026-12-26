/// What a sync round is doing: the two sides compare what they have
/// ([incoming] null), or changes come in here, or go out.
class SyncStep {
  const SyncStep.comparing() : incoming = null, rows = 0;
  const SyncStep.moving({required bool this.incoming, required this.rows});

  final bool? incoming;
  final int rows;

  bool get comparing => incoming == null;

  /// In words, for a screen: what the device that asks does.
  String get said => comparing
      ? 'Comparing…'
      : '${incoming! ? 'Getting' : 'Sending'} ${changesCount(rows)}';

  @override
  String toString() =>
      comparing ? 'comparing' : '${incoming! ? 'getting' : 'sending'} $rows';
}

/// "1 change", "12 changes".
String changesCount(int n) => '$n change${n == 1 ? '' : 's'}';

/// A round is often over in a blink. This plays its steps one after the
/// other, each for long enough to be seen, so the Hub's arrows run the way
/// the changes went: first in, then out. It holds no timer: [now] says what
/// to draw, and [wait] when to look again.
class SyncShow {
  SyncShow({
    this.least = const Duration(milliseconds: 1500),
    this.glance = const Duration(milliseconds: 700),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// How long changes on their way are shown at least.
  final Duration least;

  /// How long comparing is shown at least, once changes follow it.
  final Duration glance;
  final DateTime Function() _clock;

  final _steps = <({SyncStep step, DateTime from, DateTime until})>[];
  bool _on = false;

  /// The round does [step] now. More of what is shown adds up. With [hold]
  /// the last step stays until [end].
  void add(SyncStep step, {bool hold = false}) {
    final at = _clock();
    _drop(at);
    _on = hold;
    final last = _steps.lastOrNull;
    if (last == null) {
      _steps.add((step: step, from: at, until: at.add(least)));
      return;
    }
    // Compared again right after changes: they are the news.
    if (step.comparing && !last.step.comparing) return;
    if (step.incoming == last.step.incoming) {
      _steps.last = (
        step: step.comparing
            ? step
            : SyncStep.moving(
                incoming: step.incoming!,
                rows: last.step.rows + step.rows,
              ),
        from: last.from,
        until: _later(last.until, at.add(least)),
      );
      return;
    }
    // One seen for long enough makes room at once.
    final seen = last.from.add(last.step.comparing ? glance : least);
    final from = _later(seen, at);
    _steps
      ..last = (step: last.step, from: last.from, until: from)
      ..add((step: step, from: from, until: from.add(least)));
  }

  /// The round is over: what it did is still shown for its moment.
  void end() => _on = false;

  static DateTime _later(DateTime a, DateTime b) => a.isAfter(b) ? a : b;

  void _drop(DateTime at) {
    while (_steps.isNotEmpty &&
        !(_on && _steps.length == 1) &&
        !_steps.first.until.isAfter(at)) {
      _steps.removeAt(0);
    }
  }

  /// What to draw; null when there is nothing.
  SyncStep? get now {
    _drop(_clock());
    return _steps.firstOrNull?.step;
  }

  /// Until [now] changes by itself; null when it won't.
  Duration? get wait {
    final at = _clock();
    _drop(at);
    if (_steps.isEmpty || (_on && _steps.length == 1)) return null;
    return _steps.first.until.difference(at);
  }
}
