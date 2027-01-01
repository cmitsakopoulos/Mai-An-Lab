import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../ui/tokens.dart';
import '../player_controller.dart';
import 'player_transport.dart';

/// How many kbps the song takes right now, when that changes along the way
/// (FLAC, or a variable bitrate). Null for a constant one, while nothing is
/// known, and on a computer, which doesn't tell.
///
/// It asks every other second, and only while the song plays and [active].
/// Paused, the last number stays. On an iPhone it goes after a seek and when
/// the player doesn't know; on Android it stays until the next one. It goes
/// with the copy it was of.
class LiveRate extends ValueNotifier<int?> {
  LiveRate(this.player) : _at = player.position.value, super(null) {
    _listening = Listenable.merge([player, player.onScreen, ?player.computer])
      ..addListener(_look);
    player.swaps.addListener(_swapped);
    if (_clears) {
      player.position.addListener(_moved);
      player.seeks.addListener(_forget);
    }
  }

  final PlayerController player;
  late final Listenable _listening;
  Timer? _timer;
  String _path = '';
  int _least = 0, _most = 0;
  bool _active = false, _disposed = false;

  final bool _clears = defaultTargetPlatform == TargetPlatform.iOS;
  Duration _at;

  /// Counts what makes an answer still on its way one of before (iPhone).
  int _since = 0;

  static const every = Duration(seconds: 2);

  /// The last song found to vary, so that opening the player again doesn't
  /// wait to find out.
  static String? _varies;

  /// Off while nobody can see it. Safe to set while building.
  set active(bool v) {
    if (_active == v) return;
    _active = v;
    scheduleMicrotask(_look);
  }

  void _look() {
    if (_disposed) return;
    final transport = PlayerTransport(player), ask = player.liveBitrate;
    final path = transport.remote == null ? player.currentPath : '';
    if (path != _path) {
      _path = path;
      _least = _most = 0;
      value = null;
      if (_clears) _since++;
    }
    final run =
        _active &&
        ask != null &&
        path.isNotEmpty &&
        player.onScreen.value &&
        transport.advancing;
    if (!run) {
      _timer?.cancel();
      _timer = null;
    } else if (_timer == null) {
      _timer = Timer.periodic(every, (_) => _ask(ask));
      _ask(ask);
    }
  }

  /// The number on show and any answer on its way are of before.
  void _forget() {
    _since++;
    value = null;
  }

  /// Another copy of the same song plays: what was learnt is of the one
  /// before.
  void _swapped() {
    _least = _most = 0;
    if (_varies == _path) _varies = null;
    _forget();
  }

  /// A seek says so itself ([PlayerController.seeks]). What is left is the song
  /// starting over by itself, or time that went by unseen. Less than a second
  /// back is the player correcting its time, as it does while a song loads.
  void _moved() {
    final step = player.position.value - _at;
    _at = player.position.value;
    if (step <= const Duration(seconds: -1) ||
        step >= const Duration(seconds: 2)) {
      _forget();
    }
  }

  Future<void> _ask(Future<int?> Function() ask) async {
    // A seek that still waits for the player: it would tell of before.
    if (_clears && !player.advancing) return;
    final path = _path, since = _since;
    final kbps = ((await ask() ?? 0) / 1000).round();
    if (_disposed || path != _path || since != _since) return;
    if (kbps <= 0) {
      if (_clears) value = null;
      return;
    }
    _least = _least == 0 ? kbps : math.min(_least, kbps);
    _most = math.max(_most, kbps);
    // A constant bitrate is only ever a rounding off.
    if (_most - _least > math.max(4, _most * .03)) _varies = path;
    if (_varies == path) value = kbps;
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _listening.removeListener(_look);
    player.swaps.removeListener(_swapped);
    if (_clears) {
      player.position.removeListener(_moved);
      player.seeks.removeListener(_forget);
    }
    super.dispose();
  }
}

/// A number whose digits roll to the new ones, each by itself: up for more,
/// down for less. Digits that stay don't move, and nothing runs in between.
class RollingNumber extends StatefulWidget {
  const RollingNumber(this.value, {super.key, required this.style});

  final int value;
  final TextStyle style;

  @override
  State<RollingNumber> createState() => _RollingNumberState();
}

class _RollingNumberState extends State<RollingNumber> {
  bool _more = true;

  @override
  void didUpdateWidget(RollingNumber old) {
    super.didUpdateWidget(old);
    if (widget.value != old.value) _more = widget.value > old.value;
  }

  @override
  Widget build(BuildContext context) {
    final digits = '${widget.value}'.split('');
    final style = widget.style.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, d) in digits.indexed)
          ClipRect(
            // Counted from the right: 998 to 1002 adds a digit in front.
            key: ValueKey(digits.length - i),
            child: AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : Tokens.motionSlow,
              switchInCurve: Tokens.curveIn,
              switchOutCurve: Tokens.curveIn.flipped,
              transitionBuilder: (child, animation) {
                final comes = child.key == ValueKey(d);
                return SlideTransition(
                  position: Tween(
                    begin: Offset(0, comes == _more ? 1 : -1),
                    end: Offset.zero,
                  ).animate(animation),
                  child: child,
                );
              },
              child: Text(d, key: ValueKey(d), style: style),
            ),
          ),
      ],
    );
  }
}
