import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart'
    show FormatProfile, StreamQuality, StreamStage, StreamStatus;

import '../../stream/stream_path.dart' show streamedSong;
import '../player_controller.dart';
import 'player_transport.dart';

/// What the player shows of a streamed song: its [stage], how it does in
/// [full] (for the menus; null: nothing to say), the [words] worth a line on
/// the player itself, whether there is [trouble], whether a smaller copy
/// would help ([easier]), how far the song is here, as a fraction ([until]), and
/// before it plays how much of its first part came ([arrived]).
typedef StreamView = ({
  StreamStage? stage,
  String? full,
  String? words,
  bool trouble,
  bool easier,
  double? until,
  double? arrived,
});

/// How the song playing streams (5.3), here or on the computer that plays:
/// for the seek bar, the quality pill, the menus and the mini player. It
/// looks twice a second, only for a streamed song and only while someone can
/// see it. The pill shows an ordinary wait by itself: the line gets words
/// only for trouble, or once the wait is a [longWait].
class StreamSays extends ValueNotifier<StreamView> {
  StreamSays(this.player) : super(_nothing) {
    _listening = Listenable.merge([
      player,
      player.onScreen,
      ?player.computer,
      ?player.streamChanges,
    ])..addListener(_look);
  }

  static const _nothing = (
    stage: null,
    full: null,
    words: null,
    trouble: false,
    easier: false,
    until: null,
    arrived: null,
  );
  static const every = Duration(milliseconds: 500);

  /// A wait this long is worth words.
  static const longWait = Duration(seconds: 5);

  final PlayerController player;
  late final Listenable _listening;
  Timer? _timer;
  bool _active = false, _disposed = false;

  /// How many looks in a row found a wait, or trouble.
  int _waits = 0, _troubles = 0;

  /// Off while nobody can see it. Safe to set while building.
  set active(bool v) {
    if (_active == v) return;
    _active = v;
    scheduleMicrotask(_look);
  }

  void _look() {
    if (_disposed) return;
    final on =
        _active &&
        player.onScreen.value &&
        (PlayerTransport(player).remote != null ||
            (player.streamStatus != null &&
                streamedSong(player.currentPath) != null));
    if (!on) {
      _timer?.cancel();
      _timer = null;
      _waits = _troubles = 0;
      value = _nothing;
    } else {
      _timer ??= Timer.periodic(every, (_) => _ask(counts: true));
      // At once, not at the next look: a copy can be made in a second.
      _ask();
    }
  }

  void _ask({bool counts = false}) {
    final now = _now();
    if (now.full == null) {
      _waits = _troubles = 0;
    } else if (counts) {
      _waits++;
      _troubles = now.trouble ? _troubles + 1 : 0;
    }
    // Trouble is heard twice: a hiccup too short to read isn't shown.
    final said =
        (now.trouble && _troubles >= 2) ||
        _waits * every.inMilliseconds >= longWait.inMilliseconds;
    value = said
        ? now
        : (
            stage: now.stage,
            full: now.full,
            words: null,
            trouble: false,
            easier: false,
            until: now.until,
            arrived: now.arrived,
          );
  }

  StreamView _now() {
    if (PlayerTransport(player).remote case final computer?) {
      final s = computer.now?['stream'];
      if (s is! Map) return _nothing;
      final words = s['words'] as String?;
      return (
        stage: StreamStage.values.asNameMap()[s['stage']],
        full: words,
        words: words,
        trouble: s['trouble'] == true,
        easier: s['easier'] == true && computer.canPick,
        until: (s['until'] as num?)?.toDouble(),
        arrived: null,
      );
    }
    final StreamStatus? s = player.streamStatus?.call();
    return s == null
        ? _nothing
        : (
            stage: s.stage,
            full: s.words,
            words: s.words,
            trouble: s.trouble,
            easier: s.easier && player.pickQuality != null,
            until: s.until,
            arrived: s.arrived,
          );
  }

  /// What [makeEasier] switches to: the household's default.
  FormatProfile get easier =>
      player.smallerFormat?.call() ?? StreamQuality.optimised;

  /// Switches what streams to [easier], from the same second.
  void makeEasier() => unawaited(
    PlayerTransport(player).remote?.pickQuality(easier) ??
        player.pickQuality?.call(player.currentPath, easier),
  );

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _listening.removeListener(_look);
    super.dispose();
  }
}
