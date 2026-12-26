import 'dart:async';

import 'package:mai_an_core/catalogue.dart';

/// The sync rounds between this computer and each device as the Hub shows
/// them: which way the changes go and how many, slowly enough to be seen
/// ([SyncShow]). Rounds this computer runs say every step ([show] with
/// `hold`, then [end]); of a phone's, or another computer's, only the
/// requests are seen ([came]).
class SyncRounds {
  SyncRounds({required this.onChange, this.quiet = const Duration(seconds: 1)});

  /// What [flows] gives has changed.
  final void Function() onChange;

  /// Without a request for this long, stop counting for this summary.
  final Duration quiet;

  final _of = <String, ({SyncShow show, Timer? next})>{};
  final _asks = <String, ({DateTime at, int got, int sent})>{};

  /// The round with [uid] does [step] now.
  void show(String uid, SyncStep step, {bool hold = false}) {
    (_of[uid] ??= (show: SyncShow(), next: null)).show.add(step, hold: hold);
    _play(uid);
  }

  void end(String uid) {
    _of[uid]?.show.end();
    _play(uid);
  }

  void _play(String uid) {
    final x = _of[uid];
    if (x == null) return;
    x.next?.cancel();
    if (x.show.now == null) {
      _of.remove(uid);
    } else {
      _of[uid] = (
        show: x.show,
        next: switch (x.show.wait) {
          final w? => Timer(w, () => _play(uid)),
          null => null,
        },
      );
    }
    onChange();
  }

  List<Flow> flows() => [
    for (final e in _of.entries)
      if (e.value.show.now case final s?)
        Flow(
          e.key,
          what: 'sync',
          toThem: s.incoming == false,
          rows: s.comparing ? null : s.rows,
        ),
  ];

  /// Forgets what has come so far: from now on [settled] waits, and counts.
  void ask() => _asks.clear();

  /// Device [name] asked for a page of its round: it [got] or [sent] rows.
  void came(String name, {int got = 0, int sent = 0}) {
    final was = _asks[name];
    _asks[name] = (
      at: DateTime.now(),
      got: (was?.got ?? 0) + got,
      sent: (was?.sent ?? 0) + sent,
    );
  }

  /// Rows observed before a quiet interval or timeout. This is not an
  /// acknowledgement that both directions finished. Null if absent.
  Future<({int got, int sent})?> settled(
    String name, {
    required Duration max,
  }) async {
    final end = DateTime.now().add(max);
    while (true) {
      final x = _asks[name], now = DateTime.now();
      if (x != null && (now.difference(x.at) >= quiet || now.isAfter(end))) {
        return (got: x.got, sent: x.sent);
      }
      if (now.isAfter(end)) return null;
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
  }

  void forget(String uid) {
    _of.remove(uid)?.next?.cancel();
  }

  void close() {
    for (final x in _of.values) {
      x.next?.cancel();
    }
    _of.clear();
  }
}

/// A phone initiates its own round. Its requests tell us how many rows
/// moved, but even a quiet interval after hello cannot establish completion.
class SyncSummary {
  int _got = 0, _sent = 0;
  bool _seen = false, _unknown = false, _complete = true;

  void phone(({int got, int sent}) observed) {
    _seen = _unknown = true;
    _got += observed.sent;
    _sent += observed.got;
  }

  void computer(SyncReport report) {
    _seen = true;
    _complete = _complete && report.complete;
    _got += report.pulled;
    _sent += report.pushed;
  }

  String? get said {
    if (!_seen) return null;
    if (_complete && _unknown && _got == 0 && _sent == 0) {
      return 'Phone sync not confirmed';
    }
    final text = SyncReport(
      peer: '',
      peerName: '',
      pulled: _got,
      pushed: _sent,
      complete: _complete,
    ).said;
    return _unknown ? '$text. Phone sync not confirmed' : text;
  }
}
