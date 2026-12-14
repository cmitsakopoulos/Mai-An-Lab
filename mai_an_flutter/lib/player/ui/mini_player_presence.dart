import 'dart:async';

import 'package:flutter/foundation.dart';

import '../computer_remote.dart';
import '../player_controller.dart';
import 'player_transport.dart';

/// iPhone: when the compact player is on screen. It follows the selected
/// output (this phone or the paired Mac, [PlayerTransport]):
///
/// - shown while that output plays;
/// - hidden once it has been paused or idle for [grace], so a buffering
///   stall, a track change or a Mac poll in between never makes it flicker;
/// - [reveal]ed by a deliberate pull up from the tab bar while paused, and
///   then kept for [keep] after the last touch so it can be operated;
/// - always shown while [pinned] (VoiceOver or Switch Control, which can't
///   rely on the pull);
/// - never shown without a track to show, so an empty queue leaves no
///   controls that do nothing.
class MiniPlayerPresence extends ChangeNotifier {
  MiniPlayerPresence(
    this.source, {
    this.grace = const Duration(milliseconds: 1500),
    this.keep = const Duration(seconds: 8),
  }) {
    source.addListener(_attach);
    _attach();
  }

  final ValueListenable<PlayerController?> source;

  /// How long the output must stay paused before the player hides.
  final Duration grace;

  /// How long a revealed (or just used) player stays after the last touch.
  final Duration keep;

  PlayerController? _player;
  ComputerRemote? _remote;
  bool _shown = false;
  bool _had = false;
  bool _pinned = false;
  bool _held = false;
  Timer? _hide;
  Timer? _keep;

  /// Whether the compact player should be on screen now.
  bool get visible => _shown;

  /// Whether the selected output has a song to show.
  bool get hasTrack {
    final p = _player;
    if (p == null) return false;
    final transport = PlayerTransport(p);
    if (transport.remote case final remote?) {
      return remote.now != null || transport.title != null;
    }
    return p.hasEverPlayed && p.nowPlaying != null && p.queue.isNotEmpty;
  }

  /// Whether the selected output is playing.
  bool get playing {
    final p = _player;
    return p != null && hasTrack && PlayerTransport(p).playing;
  }

  /// Whether a pull up from the tab bar would show it now.
  bool get canReveal => hasTrack && !_shown;

  bool get pinned => _pinned;
  set pinned(bool value) {
    if (value == _pinned) return;
    _pinned = value;
    _update();
  }

  /// Shows the paused player (a pull from the tab bar). Never plays.
  /// False with nothing to show.
  bool reveal() {
    if (!hasTrack) return false;
    _restartKeep();
    _update();
    return true;
  }

  /// A finger is on the player: it stays while held.
  void hold() {
    if (!_shown) return;
    _held = true;
    _update();
  }

  /// The finger lifted: it stays [keep] longer, so a pause tapped on it
  /// doesn't take it away under the finger.
  void release() {
    if (!_held) return;
    _held = false;
    _restartKeep();
    _update();
  }

  void _restartKeep() {
    _keep?.cancel();
    _keep = Timer(keep, () {
      _keep = null;
      _update();
    });
  }

  void _attach() {
    final p = source.value;
    if (!identical(p, _player)) {
      _player?.removeListener(_onPlayer);
      _player = p;
      p?.addListener(_onPlayer);
    }
    _onPlayer();
  }

  void _onPlayer() {
    final remote = _player?.computer;
    if (!identical(remote, _remote)) {
      _remote?.removeListener(_update);
      _remote = remote;
      remote?.addListener(_update);
    }
    _update();
  }

  void _update() {
    final has = hasTrack;
    if (has != _had) {
      // [canReveal] changed: the tab bar's VoiceOver action follows it.
      _had = has;
      notifyListeners();
    }
    if (!has) {
      _hide?.cancel();
      _hide = null;
      _keep?.cancel();
      _keep = null;
      _held = false;
      _set(false);
      return;
    }
    if (_pinned || playing || _held || _keep != null) {
      _hide?.cancel();
      _hide = null;
      _set(true);
      return;
    }
    if (!_shown) return;
    _hide ??= Timer(grace, () {
      _hide = null;
      if (_pinned || playing || _held || _keep != null) return;
      _set(false);
    });
  }

  void _set(bool shown) {
    if (shown == _shown) return;
    _shown = shown;
    notifyListeners();
  }

  @override
  void dispose() {
    source.removeListener(_attach);
    _player?.removeListener(_onPlayer);
    _remote?.removeListener(_update);
    _hide?.cancel();
    _keep?.cancel();
    super.dispose();
  }
}
