import 'dart:async';

import 'package:flutter/material.dart';

import '../../ui/tokens.dart';
import '../player_controller.dart';
import 'player_transport.dart';

/// When the song playing ends, on the clock on the wall. The songs after it
/// start a fixed time later, so this one value moves all their times.
///
/// It stands still while a song plays and changes on a seek, a pause or
/// another song. While paused every start moves away with the clock: then,
/// and only then, it looks again as each minute begins.
class QueueTimes extends ValueNotifier<DateTime?> {
  QueueTimes(this.player, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now,
      super(null) {
    _listening = Listenable.merge([
      player,
      player.position,
      player.onScreen,
      ?player.computer?.time,
    ])..addListener(_look);
  }

  final PlayerController player;
  final DateTime Function() _clock;
  late final Listenable _listening;
  Timer? _timer;
  bool _active = false;

  /// Off while the times can't be seen.
  set active(bool v) {
    if (_active == v) return;
    _active = v;
    _look();
  }

  void _look() {
    _timer?.cancel();
    if (!_active || !player.onScreen.value) return;
    final transport = PlayerTransport(player);
    final whole = transport.duration, now = _clock();
    if (whole <= Duration.zero) {
      value = null;
      return;
    }
    final left = whole - transport.livePosition;
    final end = now.add(left.isNegative ? Duration.zero : left);
    // Playback is never exact to the millisecond; that is no news.
    final old = value;
    if (old == null || end.difference(old).abs() > const Duration(seconds: 2)) {
      value = end;
    }
    if (!transport.advancing) {
      _timer = Timer(
        Duration(milliseconds: 60000 - now.second * 1000 - now.millisecond + 1),
        _look,
      );
    }
  }

  /// How long after the song playing each of the next ones starts, given
  /// their lengths in seconds. After one whose length isn't known, and while
  /// a song repeats, nobody can say.
  static List<Duration?> starts(
    List<double> lengths, {
    bool repeatsOne = false,
  }) {
    double? at = repeatsOne ? null : 0;
    return [
      for (final length in lengths)
        () {
          final start = at;
          at = start == null || length <= 0 ? null : start + length;
          // A day on, a time alone would mislead.
          return start == null || start > 86400 - 3600
              ? null
              : Duration(milliseconds: (start * 1000).round());
        }(),
    ];
  }

  @override
  void dispose() {
    _timer?.cancel();
    _listening.removeListener(_look);
    super.dispose();
  }
}

/// The time a song will start, such as 21:40.
class StartTime extends StatelessWidget {
  const StartTime({super.key, required this.times, required this.after});

  final QueueTimes times;
  final Duration after;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: times,
    builder: (context, end, _) {
      if (end == null) return const SizedBox.shrink();
      final at = TimeOfDay.fromDateTime(end.add(after)).format(context);
      return Text(
        at,
        maxLines: 1,
        semanticsLabel: 'starts at $at',
        style: TextStyle(
          color: context.tones.dim,
          fontSize: 12,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
    },
  );
}
