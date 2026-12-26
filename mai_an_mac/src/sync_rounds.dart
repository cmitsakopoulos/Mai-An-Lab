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

  /// Without a request for this long, a device's round is over.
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

  /// What device [name] moved since [ask], once its round is over; null when
  /// it didn't come within [max].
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
