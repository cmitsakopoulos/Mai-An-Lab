import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart' show DeviceRecord, DeviceRole;

import '../sync/companion_client.dart' show ComputerPlayerRefused;
import 'player_controller.dart';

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
class ComputerRemote extends ChangeNotifier {
  ComputerRemote(
    this.player, {
    required this.link,
    this.phoneName = 'the phone',
    this.every = const Duration(seconds: 1),
  });

  final PlayerController player;

  /// The connected Companion's player, or null with none connected.
  final ComputerPlayerLink? Function() link;

  /// This phone, as the computer says who handed it over.
  final String phoneName;

  /// How often the computer is asked what it plays.
  final Duration every;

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
    if (l == null) return _ended();
    _asking = true;
    try {
      final s = await l.state();
      if (s['open'] != true) return _ended();
      now = _now(s);
      notifyListeners();
    } catch (_) {
      // A missed answer: asked again next time.
    } finally {
      _asking = false;
    }
  }

  /// The computer's page closed or the link went: the phone stays paused
  /// where it was.
  void _ended() {
    _poll?.cancel();
    _poll = null;
    on = null;
    open = false;
    notifyListeners();
  }

  /// Works the computer's player: toggle, next, previous, seek (`ms`).
  Future<void> cmd(String op, [Map<String, Object?> extra = const {}]) async {
    final l = link();
    if (!active || l == null) return;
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
