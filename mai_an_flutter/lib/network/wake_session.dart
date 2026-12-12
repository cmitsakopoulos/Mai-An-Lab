import 'dart:async';

import '../sync/sync_manager.dart';
import 'wake_channel.dart';

/// Runs a wake (5.1 N3) between [WakeChannel] and the sync manager: the
/// ticket goes to each computer the phone connects to; after a wake, the
/// link is looked for at once and its state shows on the wake's
/// notification.
///
/// The wake lasts while the phone is in use from the computer: something
/// moving, music playing (the computer can still pause it), a request in
/// the last [inUse], or a Companion page open (for [watchHold] after the
/// wake). Past [cap], only playing music holds it. Once nothing holds it
/// for [idle], it ends; never reached within [reachWithin], it ends too.
/// While it lasts, [WakeChannel.keep] tells Wake.kt (which ends a wake by
/// itself a few minutes after the last keep, should Dart stop).
class WakeSession {
  WakeSession(
    this.wake,
    this.sync, {
    this.idle = const Duration(seconds: 30),
    this.inUse = const Duration(minutes: 3),
    this.watchHold = const Duration(minutes: 10),
    this.cap = const Duration(hours: 1),
    this.reachWithin = const Duration(minutes: 4, seconds: 30),
    Duration tick = const Duration(seconds: 5),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    sync.addListener(_changed);
    wake.addListener(_wakeChanged);
    _timer = Timer.periodic(tick, (_) => _check());
    _changed();
    _wakeChanged();
  }

  final WakeChannel wake;
  final CompanionSyncManager sync;
  final Duration idle, inUse, watchHold, cap, reachWithin;
  final DateTime Function() _clock;
  Timer? _timer;

  DateTime? _since, _quietSince, _reachedAt;

  void _wakeChanged() {
    if (wake.woken && _since == null) {
      _since = _clock();
      _quietSince = null;
      _reachedAt = sync.isConnected ? _since : null;
    } else if (!wake.woken) {
      _since = null;
    }
  }

  void _changed() {
    if (sync.isConnected) {
      final c = sync.client, key = sync.wakeComputerKey;
      if (c != null && key != null && wake.ticket != null) {
        unawaited(wake.offerTo(key, c.postWake));
      }
      if (_since != null) _reachedAt ??= _clock();
    }
    if (wake.woken) wake.say(wakeText(sync.reachInfo));
  }

  /// Whether the phone is in use from the computer now.
  bool _held(DateTime now, DateTime since, DateTime reached) {
    if (sync.playingForWake) return true;
    if (now.difference(since) >= cap) return false;
    if (sync.busyForWake) return true;
    // Used since it was reached: not the wake's own start.
    final use = sync.sinceUse;
    if (use < inUse && use < now.difference(reached)) return true;
    return sync.macWatching && now.difference(since) < watchHold;
  }

  void _check() {
    final since = _since;
    if (since == null || !wake.woken) return;
    final now = _clock();
    final reached = _reachedAt;
    bool end;
    if (reached == null) {
      end = now.difference(since) >= reachWithin;
    } else if (_held(now, since, reached)) {
      _quietSince = null;
      end = false;
    } else {
      _quietSince ??= now;
      end = now.difference(_quietSince!) >= idle;
    }
    if (end) {
      unawaited(_end());
    } else {
      wake.keep();
    }
  }

  Future<void> _end() async {
    _since = null;
    _reachedAt = null;
    await wake.finish();
    sync.wakeEnded();
  }

  void dispose() {
    _timer?.cancel();
    sync.removeListener(_changed);
    wake.removeListener(_wakeChanged);
  }
}

/// The wake-up notification's text from the link info ([reachNotice]):
/// "Connected to Studio Mac · Remote · direct · 14 ms" on the first line
/// (the collapsed view), then one fact a line.
String wakeText(Map<String, Object?> info) {
  final first = [
    '${info['title'] ?? ''}',
    '${info['text'] ?? ''}',
  ].where((s) => s.isNotEmpty).toSet().join(' · ');
  final lines = info['lines'];
  return [first, if (lines is List) ...lines.map((l) => '$l')].join('\n');
}
