import 'dart:async';

import '../core/progress_notify.dart';
import '../sync/sync_manager.dart';
import 'wake_channel.dart';

/// The jobs that show on the wake card while a computer has woken the
/// phone (L4), instead of a card of their own: the ones with that
/// computer.
bool foldsIntoWake(String job, ProgressLook look) =>
    job == 'offload' ||
    job == 'backup' ||
    (job == 'download' && look.from == ProgressEnd.computer);

/// The jobs Disconnect stops: what goes to the computer. Songs coming
/// from it stop with the link and carry on next time.
const _stopOnDisconnect = {'offload', 'backup'};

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
    ProgressNotifier.running.addListener(_show);
    wake.onDisconnect = disconnect;
    _timer = Timer.periodic(tick, (_) => _check());
    _changed();
    _wakeChanged();
  }

  final WakeChannel wake;
  final CompanionSyncManager sync;
  final Duration idle, inUse, watchHold, cap, reachWithin;
  final DateTime Function() _clock;
  Timer? _timer;

  DateTime? _since, _quietSince, _reachedAt, _droppedAt;

  /// A drop shorter than this, with nothing running, leaves the card as it
  /// was (L6): Wi-Fi hand-overs and path switches don't flicker it.
  static const dropGrace = Duration(seconds: 10);

  void _wakeChanged() {
    if (wake.woken && _since == null) {
      _since = _clock();
      _quietSince = null;
      _reachedAt = sync.isConnected ? _since : null;
    } else if (!wake.woken) {
      _since = null;
    }
    ProgressNotifier.fold = wake.woken
        ? (n) => foldsIntoWake(n.job, n.look)
        : null;
  }

  String get _peer => sync.macName('your computer');

  /// What the wake card shows (Wake.kt): reaching the computer, connected
  /// to it, or busy with one of its jobs (which then has no card of its
  /// own). The computer's name, never "your computer" when it is known.
  Map<String, Object?> card() {
    final info = sync.reachInfo;
    final peer = _peer;
    final lines = info['lines'];
    final busy = ProgressNotifier.running.value.values
        .where((s) => foldsIntoWake(s.job, s.look))
        .firstOrNull;
    final connected =
        sync.isConnected ||
        (busy == null &&
            _droppedAt != null &&
            _clock().difference(_droppedAt!) < dropGrace);
    return {
      'state': busy != null
          ? 'busy'
          : connected
          ? 'connected'
          : 'reaching',
      'peer': peer,
      'from': sync.computerEnd.name,
      'title':
          busy?.title ?? (connected ? 'Connected to $peer' : 'Reaching $peer…'),
      'text': busy?.content ?? '${info['text'] ?? ''}',
      'lines': [if (lines is List) ...lines.map((l) => '$l')],
      'sub': '${info['short'] ?? ''}',
      if (busy != null) ...{
        'job': busy.job,
        'progress': busy.done,
        'total': busy.total,
        'look': busy.lookMap,
      },
    };
  }

  /// The card's Disconnect: the computer's jobs stop, the link goes for
  /// now, and the card says so for a moment.
  void disconnect() {
    final peer = _peer;
    for (final job in ProgressNotifier.running.value.keys.toList()) {
      if (_stopOnDisconnect.contains(job)) ProgressNotifier.cancelJob(job);
    }
    sync.disconnectForNow();
    unawaited(_end(summary: 'Disconnected from $peer'));
  }

  void _changed() {
    if (sync.isConnected) {
      final c = sync.client, key = sync.wakeComputerKey;
      // Only over the connection that carries this key: just paired over the
      // cable, the one still up has none, and the computer would keep the
      // ticket under no device.
      if (c != null &&
          key != null &&
          c.authToken == key &&
          wake.ticket != null) {
        unawaited(wake.offerTo(key, c.postWake));
      }
      if (_since != null) _reachedAt ??= _clock();
      _droppedAt = null;
    } else if (_reachedAt != null) {
      _droppedAt ??= _clock();
    }
    _show();
  }

  void _show() {
    if (wake.woken) wake.say(card());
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
      // The grace for a drop ran out: the card says it is reaching.
      if (_droppedAt != null) _show();
    }
  }

  Future<void> _end({String? summary}) async {
    final since = _since, reached = _reachedAt;
    _since = null;
    _reachedAt = null;
    _droppedAt = null;
    // "Studio Mac was connected for 4 min": only after a real visit.
    var text = summary ?? '';
    if (summary == null && since != null && reached != null) {
      final min = _clock().difference(reached).inMinutes;
      text = min < 1
          ? '$_peer was connected for a moment'
          : '$_peer was connected for $min min';
    }
    await wake.finish(summary: text);
    sync.wakeEnded();
  }

  void dispose() {
    _timer?.cancel();
    sync.removeListener(_changed);
    wake.removeListener(_wakeChanged);
    ProgressNotifier.running.removeListener(_show);
    wake.onDisconnect = null;
    ProgressNotifier.fold = null;
  }
}
