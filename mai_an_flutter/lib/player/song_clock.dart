import 'dart:async';

import 'package:flutter/foundation.dart';

import 'player_controller.dart';
import 'ui/player_transport.dart';

/// Wakes at exact moments of the playing song, on this phone or on the
/// computer it plays on, instead of on every frame or every second.
///
/// The owner says when it next needs to look ([next]); [onTime] is called
/// then, and whenever playback itself changes: play, pause, seek, buffering
/// or another song. Nothing runs while paused, after the last moment, while
/// the app is hidden, or while [active] is false.
class SongClock {
  SongClock(
    this.player, {
    required this.next,
    required this.onTime,
    bool active = true,
  }) : _active = active {
    _listening = Listenable.merge([
      player,
      player.position,
      player.onScreen,
      ?player.computer?.time,
    ])..addListener(_look);
    // Not at once: the owner is usually still being built.
    scheduleMicrotask(_look);
  }

  final PlayerController player;

  /// The next moment that matters after the given one; null if none does.
  final Duration? Function(Duration now) next;
  final void Function(Duration now) onTime;

  late final Listenable _listening;
  Timer? _timer;
  Duration? _planned;
  bool _active;
  bool _disposed = false;

  Duration get now => PlayerTransport(player).livePosition;

  /// Off while the owner can't be seen. Safe to set while building.
  set active(bool value) {
    if (_active == value) return;
    _active = value;
    if (value) {
      scheduleMicrotask(_look);
    } else {
      _timer?.cancel();
    }
  }

  /// Ask [next] again: what the owner waits for has changed.
  void replan() => _look();

  void _look() {
    if (_disposed) return;
    _timer?.cancel();
    if (!_active || !player.onScreen.value) return;
    final transport = PlayerTransport(player);
    final at = transport.livePosition;
    onTime(at);
    final stuck = at == _planned;
    _planned = at;
    if (_disposed || !transport.advancing) return;
    final to = next(at);
    if (to == null || to <= at) return;
    // Rounded up: a timer that wakes a hair early would only wait again. A
    // player that says it runs but stands still isn't asked constantly.
    var wait = (to - at).inMilliseconds + 1;
    if (stuck && wait < 250) wait = 250;
    _timer = Timer(Duration(milliseconds: wait), _look);
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _listening.removeListener(_look);
  }
}
