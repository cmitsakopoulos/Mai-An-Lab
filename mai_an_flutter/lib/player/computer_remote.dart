import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart' show DeviceRecord, DeviceRole;

import '../sync/companion_client.dart' show ComputerPlayerRefused;
import 'player_controller.dart';
import 'queue_store.dart' show Prefs;

/// The connected computer's player, as the phone reaches it (5.0 D2.9):
/// `GET /api/v1/player` and `POST /api/v1/player`.
typedef ComputerPlayerLink = ({
  String name,
  Future<Map<String, Object?>> Function() state,
  Future<void> Function(Map<String, Object?> cmd) send,
});

/// The plays-on menu (5.0 D2.9): this phone, then each Companion of the
/// household. Only the one connected can play, and only while its page is
/// open ([open]); a server never appears (nothing plays there).
List<PlayPlace> playPlacesFor(
  List<DeviceRecord> household, {
  String? connected,
  String? connectedName,
  bool? open,
}) {
  final companions = [
    for (final d in household)
      if (d.role == DeviceRole.companion) (uid: d.uid, name: d.name),
  ];
  // Connected to a Companion the household list doesn't have yet.
  if (connected != null &&
      connectedName != null &&
      open != null &&
      !household.any((d) => d.uid == connected)) {
    companions.add((uid: connected, name: connectedName));
  }
  return [
    (name: 'This phone', detail: 'Plays here', here: true, why: null),
    for (final d in companions)
      (
        name: d.name.isEmpty ? 'A computer' : d.name,
        detail: 'Companion',
        here: false,
        why: d.uid != connected
            ? 'Connect to ${d.name.isEmpty ? 'it' : d.name} to play there'
            : open == true
            ? null
            : 'Open Mai An on ${d.name.isEmpty ? 'it' : d.name} to play there',
      ),
  ];
}

/// Plays on a Companion (5.0 D2.9): the phone hands its queue, from the
/// playing song on, to the computer's page, pauses here, and works the
/// computer's player until it takes it back, at the song and second the
/// computer reached.
///
/// A handover rides through (5.1): a link that drops for a moment, or a
/// page that reconnects, doesn't end it before [grace]; and it is kept in
/// [prefs], so a phone that restarts (an update, a crash) takes the
/// computer's player back in hand if it still plays what was handed over.
class ComputerRemote extends ChangeNotifier {
  ComputerRemote(
    this.player, {
    required this.link,
    this.phoneName = 'the phone',
    this.every = const Duration(seconds: 1),
    this.grace = const Duration(seconds: 20),
    this.prefs,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final PlayerController player;

  /// The connected Companion's player, or null with none connected.
  final ComputerPlayerLink? Function() link;

  /// This phone, as the computer says who handed it over.
  final String phoneName;

  /// How often the computer is asked what it plays.
  final Duration every;

  /// How long the computer may go unheard, or its page closed, before the
  /// handover ends here.
  final Duration grace;

  /// Where the handover is kept across restarts ([key]).
  final Prefs? prefs;
  static const key = 'computer_handover';

  final DateTime Function() _clock;

  /// Since when the computer has been unheard or its page closed.
  DateTime? _lostSince;
  bool _resuming = false;

  /// The most songs handed over at once.
  static const most = 500;

  /// The computer it plays on now, or null: it plays here.
  String? on;

  /// Whether the connected Companion's page is open (it plays in there),
  /// as it said last; null: not asked yet.
  bool? open;

  /// What the computer said it plays last (`title`, `artist`, `pos`,
  /// `dur` in ms, `playing`, `i`: its place in what was handed over).
  Map<String, Object?>? now;

  /// The queue index handed over from.
  int _start = 0;
  Timer? _poll;
  bool _asking = false;

  bool get active => on != null;

  /// Asks the connected Companion whether its page is open.
  Future<void> refresh() async {
    final l = link();
    if (l == null) {
      open = null;
      return;
    }
    try {
      final s = await l.state();
      open = s['open'] == true;
      if (active) now = _now(s);
    } catch (_) {
      open = null;
    }
    if (!active) await resume();
  }

  /// After a restart or a reconnect: the handover this phone made, if the
  /// computer still plays it, is worked from here again. One the computer
  /// no longer plays is forgotten.
  Future<void> resume() async {
    final h = prefs?[key];
    if (active || _resuming || h is! Map) return;
    final l = link();
    if (l == null || l.name != h['on']) return;
    _resuming = true;
    try {
      final s = await l.state();
      final n = _now(s);
      if (active) return;
      if (s['open'] == true && n != null && n['i'] is int) {
        on = l.name;
        _start = (h['start'] as num?)?.toInt() ?? 0;
        open = true;
        now = n;
        _lostSince = null;
        _poll?.cancel();
        _poll = Timer.periodic(every, (_) => unawaited(_tick()));
        debugPrint('Plays on ${l.name} again, as handed over');
        notifyListeners();
      } else {
        unawaited(prefs?.set(key, null));
      }
    } catch (_) {
      // Not heard: tried again at the next reconnect.
    } finally {
      _resuming = false;
    }
  }

  static Map<String, Object?>? _now(Map<String, Object?> s) =>
      s['now'] is Map ? (s['now'] as Map).cast<String, Object?>() : null;

  /// Hands the queue over from the playing song: same second, same
  /// play or pause. Returns what went wrong, or null.
  Future<String?> handOver() async {
    final l = link();
    if (l == null) return 'Not connected to a computer';
    final q = player.queue;
    final i = q.currentIndex;
    if (q.isEmpty || i < 0 || i >= q.length) return 'Nothing to hand over';
    final paths = [
      for (final e in q.entries.skip(i).take(most))
        if (e.path.isNotEmpty) e.path,
    ];
    final pos = player.livePosition;
    final wasPlaying = player.playing;
    try {
      await l.send({
        'op': 'play_paths',
        'paths': paths,
        'start': 0,
        'at': pos.inMilliseconds / 1000,
        'paused': !wasPlaying,
        'from': phoneName,
      });
    } catch (e) {
      return _say(e);
    }
    if (wasPlaying) player.pause();
    _start = i;
    on = l.name;
    open = true;
    _lostSince = null;
    unawaited(prefs?.set(key, {'on': l.name, 'start': i}));
    now = {
      'title': q.current?.data['track_title'],
      'artist': q.current?.data['artist_name'],
      'pos': pos.inMilliseconds,
      'dur': player.duration.inMilliseconds,
      'playing': wasPlaying,
      'i': 0,
    };
    _poll?.cancel();
    _poll = Timer.periodic(every, (_) => unawaited(_tick()));
    notifyListeners();
    return null;
  }

  static String _say(Object e) =>
      e is ComputerPlayerRefused ? e.message : 'The computer didn\'t answer';

  Future<void> _tick() async {
    final l = link();
    if (!active || _asking) return;
    if (l == null) return _lost(closed: false);
    _asking = true;
    try {
      final s = await l.state();
      if (s['open'] != true) return _lost(closed: true);
      _lostSince = null;
      now = _now(s);
      notifyListeners();
    } catch (_) {
      // A missed answer: asked again next time.
      _lost(closed: false);
    } finally {
      _asking = false;
    }
  }

  /// Unheard, or the page closed: ends it once that has lasted [grace]. A
  /// closed page forgets the handover; a lost link keeps it, for [resume].
  void _lost({required bool closed}) {
    final t = _clock();
    final since = _lostSince ??= t;
    if (t.difference(since) >= grace) _ended(forget: closed);
  }

  /// The computer's page closed or the link went: the phone stays paused
  /// where it was.
  void _ended({bool forget = true}) {
    _poll?.cancel();
    _poll = null;
    _lostSince = null;
    on = null;
    open = false;
    if (forget) unawaited(prefs?.set(key, null));
    notifyListeners();
  }

  /// Works the computer's player: toggle, next, previous, seek (`ms`).
  Future<void> cmd(String op, [Map<String, Object?> extra = const {}]) async {
    final l = link();
    if (!active) return;
    // Not linked right now: nothing to send; counts toward [grace].
    if (l == null) return _tick();
    // Shown at once; the next answer corrects it.
    final n = now;
    if (n != null && op == 'toggle') {
      now = {...n, 'playing': n['playing'] != true};
      notifyListeners();
    }
    try {
      await l.send({'op': op, ...extra});
    } catch (_) {}
    await _tick();
  }

  /// Back to this phone: it stops there, and plays here from the song and
  /// second it reached (playing or paused as it was there).
  Future<void> bringBack() async {
    final l = link();
    await _tick();
    final n = now;
    _poll?.cancel();
    _poll = null;
    on = null;
    _lostSince = null;
    unawaited(prefs?.set(key, null));
    notifyListeners();
    if (l != null) {
      try {
        await l.send({'op': 'stop'});
      } catch (_) {}
    }
    final i = n?['i'];
    if (i is! int) return; // It plays something else: stays as it was here.
    final at = (n?['pos'] as num?)?.round() ?? 0;
    final index = _start + i;
    if (index >= player.queue.length) return;
    if (index == player.queue.currentIndex) {
      player.seek(Duration(milliseconds: at));
      if (n?['playing'] == true) player.play();
      return;
    }
    player.playTrackAt(index);
    // Once it has loaded: loading starts the song from the top.
    await player.settled;
    player.seek(Duration(milliseconds: at));
    if (n?['playing'] != true) player.pause();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }
}
