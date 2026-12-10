import 'dart:async';

import '../sync/sync_manager.dart';
import 'wake_channel.dart';

/// Runs a wake (5.1 N3) between [WakeChannel] and the sync manager: the
/// ticket goes to each computer the phone connects to; after a wake, the
/// link is looked for at once, its state shows on the wake's notification,
/// and the wake ends once the computer has been reached and nothing has
/// moved for [idle], or after [cap] regardless (Wake.kt stops by itself
/// soon after too).
class WakeSession {
  WakeSession(
    this.wake,
    this.sync, {
    this.idle = const Duration(seconds: 30),
    this.cap = const Duration(minutes: 4, seconds: 30),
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
  final Duration idle, cap;
  final DateTime Function() _clock;
  Timer? _timer;

  DateTime? _since, _quietSince;
  bool _reached = false;

  void _wakeChanged() {
    if (wake.woken && _since == null) {
      _since = _clock();
      _quietSince = null;
      _reached = sync.isConnected;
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
      if (_since != null) _reached = true;
    }
    if (wake.woken) wake.say(sync.reachableStatus);
  }

  void _check() {
    final since = _since;
    if (since == null || !wake.woken) return;
    final now = _clock();
    var end = now.difference(since) >= cap;
    if (!end && _reached && sync.isConnected && !sync.busyForWake) {
      _quietSince ??= now;
      end = now.difference(_quietSince!) >= idle;
    } else {
      _quietSince = null;
    }
    if (end) unawaited(_end());
  }

  Future<void> _end() async {
    _since = null;
    await wake.finish();
    sync.wakeEnded();
  }

  void dispose() {
    _timer?.cancel();
    sync.removeListener(_changed);
    wake.removeListener(_wakeChanged);
  }
}
