import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../core/progress_notify.dart';
import '../core/py_num.dart';
import '../data/library_repository.dart' show kFeaturesVersion;
import 'companion_client.dart'
    show
        CompanionAuthError,
        CompanionClient,
        CompanionHttpError,
        isNetworkError;
import 'link_cost.dart' show HeavyVerdict;
import '../network/ride_through.dart' show rideBackoff;
import 'offload_library.dart';
import 'sync_manager.dart';

/// How a run ended.
enum OffloadEnd {
  /// No Mac, or one already running: nothing was started.
  notConnected,
  busy,

  /// Away from home, the user said not now to what it would move.
  declined,

  /// Every track already has features.
  nothing,
  done,
  cancelled,

  /// The Mac no longer accepts this phone (it was unpaired).
  authLost,

  /// The link dropped mid-run; what was computed is stored.
  netLost,

  /// Analysis is turned off on the Mac.
  macOff,
  error,
}

typedef OffloadOutcome = ({
  OffloadEnd end,
  int analysed,
  int failed,
  int total,
  String summary,
});

/// The DSP offload (sync_hub.py `_do_start_offload`), out of the settings
/// card so it can also start on its own: with "Analyse on the Mac
/// automatically" on, a live link to the Mac and the phone charging, the
/// tracks without features go to the Mac. Progress is a ChangeNotifier the
/// card shows, plus the `sync` notification with its Cancel.
class DspOffload extends ChangeNotifier {
  DspOffload({
    required this.manager,
    required this.library,
    Future<bool> Function()? charging,
    Duration Function()? clock,
    bool Function()? linkUp,
    List<Duration> backoff = rideBackoff,
  }) : _charging = charging ?? _neverCharging,
       _clock = clock ?? _wallClock,
       _linkUp = linkUp,
       _backoff = backoff;

  /// The pauses before carrying on after a lost link (5.1 N2).
  final List<Duration> _backoff;

  static Future<bool> _neverCharging() async => false;
  static final _wall = Stopwatch()..start();
  static Duration _wallClock() => _wall.elapsed;

  static const autoPref = 'companion_auto_offload';

  /// How often the automatic check looks (it asks the library and the
  /// battery), and how long it waits after a run that got nowhere.
  static const autoEvery = Duration(minutes: 2);
  static const autoBackoff = Duration(hours: 1);

  final CompanionSyncManager manager;
  final OffloadLibrary library;
  final Future<bool> Function() _charging;
  final Duration Function() _clock;

  /// Whether the live link is up (tests stand in for the socket).
  final bool Function()? _linkUp;
  bool get _live => _linkUp?.call() ?? manager.isLive;

  bool running = false;

  /// The run in progress was started by [maybeAuto].
  bool automatic = false;
  double progress = 0;
  String detail = '';
  bool _cancel = false;

  Duration? _checkedAt;
  Duration? _quietUntil;

  /// Tracks an automatic run could not analyse: not retried on their own
  /// (an unreadable file would otherwise go to the Mac every two minutes).
  final _autoFailed = <String>{};

  bool get autoEnabled => manager.host.pref(autoPref) == true;

  Future<void> setAuto(bool on) async {
    await manager.host.savePref(autoPref, on);
    _checkedAt = null;
    _quietUntil = null;
    notifyListeners();
    if (on) unawaited(maybeAuto());
  }

  void cancel() => _cancel = true;
  bool get cancelling => _cancel && running;

  /// Start an automatic run when everything says yes. Cheap to call often
  /// (the manager calls it when the live link comes up and on heartbeats):
  /// it looks at most every [autoEvery] unless [force]d.
  Future<bool> maybeAuto({bool force = false}) async {
    if (!autoEnabled || running || !_live) return false;
    // In low power (5.3) the computer analyses nothing until it is off.
    if (manager.computerLowPower ?? false) return false;
    // Away from home on a relay or mobile data: only when the setting
    // says always.
    if (manager.heavy(automatic: true) != HeavyVerdict.go) return false;
    final now = _clock();
    if (_quietUntil case final q? when now < q) return false;
    if (!force && _checkedAt != null && now - _checkedAt! < autoEvery) {
      return false;
    }
    _checkedAt = now;
    try {
      if (!await _charging()) return false;
      final missing = [
        for (final p
            in await library.tracksMissingFeatures() ?? const <String>[])
          if (!_autoFailed.contains(p)) p,
      ];
      if (missing.isEmpty || running || !_live) return false;
      final r = await run(automatic: true, paths: missing);
      if (r.end == OffloadEnd.done && r.analysed == 0 ||
          r.end == OffloadEnd.macOff ||
          r.end == OffloadEnd.error) {
        _quietUntil = _clock() + autoBackoff;
      }
      // What a finished run left missing failed: not again on its own. A
      // drop instead resumes on the next link, where the Mac's cache
      // answers for what it already analysed.
      if (r.end == OffloadEnd.done && r.failed > 0) {
        final left = (await library.tracksMissingFeatures() ?? const <String>[])
            .toSet();
        _autoFailed.addAll(missing.where(left.contains));
      }
      return true;
    } catch (e) {
      debugPrint('automatic offload: $e');
      return false;
    }
  }

  /// Send the tracks without current features (or [paths]) to the Mac,
  /// store what comes back, then rebuild the similarity graph.
  /// [costConfirmed]: the cost question was already asked (on the Mac,
  /// which started it), so the phone doesn't ask again.
  Future<OffloadOutcome> run({
    bool automatic = false,
    List<String>? paths,
    bool costConfirmed = false,
  }) async {
    OffloadOutcome out(OffloadEnd e, [String summary = '']) =>
        (end: e, analysed: 0, failed: 0, total: 0, summary: summary);
    final client = manager.client;
    if (client == null || !manager.isConnected) {
      return out(OffloadEnd.notConnected);
    }
    if (running) return out(OffloadEnd.busy);
    running = true;
    this.automatic = automatic;
    final List<String> missing;
    try {
      missing = paths ?? await library.tracksMissingFeatures() ?? const [];
    } catch (e) {
      running = false;
      rethrow;
    }
    if (missing.isEmpty) {
      running = false;
      return out(OffloadEnd.nothing, 'All tracks already analysed!');
    }
    // Their audio goes to the Mac (what its cache knows doesn't): over a
    // relay or mobile data, say how much at most and ask.
    if (!automatic &&
        !costConfirmed &&
        !await manager.okToMove(
          'Analyse ${missing.length} tracks on the computer?',
          () => offloadSizeOf(missing),
          go: 'Start',
        )) {
      running = false;
      return out(OffloadEnd.declined);
    }
    _cancel = false;
    progress = 0;
    detail = 'Starting…';
    notifyListeners();
    final mac = manager.macName('the computer');
    void stop() {
      _cancel = true;
      debugPrint('DSP offload cancelled via system notification');
    }

    // PLAN_LIVE_NOTIFICATIONS.md, L0/L2: its own card, phone → computer,
    // two phases; long enough for the status bar chip.
    final notifier = ProgressNotifier(
      'offload',
      'Analysing on $mac',
      onCancel: stop,
      onTimeout: stop,
      look: manager.transferLook(
        'analyse',
        phases: const ['Analyse', 'Update library'],
        live: true,
      ),
    );

    void onProgress(int done, int total, String current, double rate) {
      final r = pyRound1(rate).toStringAsFixed(1);
      final eta = rate > 0 && done < total
          ? ((total - done) / rate).round()
          : null;
      notifier.update(
        done,
        total,
        '$done of $total songs · $current',
        phase: 0,
        eta: eta,
      );
      progress = done / math.max(1, total);
      detail = 'Processed $done/$total ($r tracks/s) • $current';
      if (!manager.host.inBackground) notifyListeners();
    }

    var result = out(OffloadEnd.error);
    try {
      await manager.activity(() async {
        var summary = '';
        try {
          notifier.stage('Sending ${missing.length} songs to $mac…', phase: 0);
          final res = await _rideThrough(client, missing, onProgress, (m) {
            // L6: the same card says it's paused, and "Resumed" after.
            notifier.pause('Paused · $mac out of reach. $m');
            detail = m;
            if (!manager.host.inBackground) notifyListeners();
          });
          final OffloadEnd end;
          if (_cancel) {
            end = OffloadEnd.cancelled;
            summary =
                'Analysis on $mac stopped: ${res.analysed} of '
                '${missing.length} songs done.';
          } else if (res.failed > 0) {
            end = OffloadEnd.done;
            summary =
                '${res.analysed} songs analysed on $mac · '
                '${res.failed} failed.';
          } else {
            end = OffloadEnd.done;
            summary = res.analysed == 1
                ? '1 song analysed on $mac.'
                : '${res.analysed} songs analysed on $mac.';
          }
          result = (
            end: end,
            analysed: res.analysed,
            failed: res.failed,
            total: missing.length,
            summary: summary,
          );
          _finish(result);
          if (res.analysed > 0) {
            notifier.stage('Updating mixes and suggestions…', phase: 1);
            await library.rebuildSimilarityGraph();
          }
        } on CompanionAuthError {
          summary =
              'Analysis stopped: $mac no longer accepts this phone. '
              'Pair again.';
          result = out(OffloadEnd.authLost, summary);
          _finish(result);
          await manager.unpair();
        } catch (e) {
          if (e is CompanionHttpError && e.status == 503) {
            summary =
                (manager.computerLowPower ?? false) ||
                    e.message.startsWith('Low power')
                ? 'Low power is on for $mac: analysis waits until it is off.'
                : 'Analysis is turned off in Mai An Companion on the computer.';
            result = out(OffloadEnd.macOff, summary);
          } else if (isNetworkError(e)) {
            summary =
                'Analysis stopped: lost the connection to $mac. What was done '
                'is saved.';
            result = out(OffloadEnd.netLost, summary);
          } else {
            debugPrint('DSP offload failed: $e');
            summary = 'Analysis on $mac failed: $e';
            result = out(OffloadEnd.error, summary);
          }
          _finish(result);
        } finally {
          // Always finish: an unfinished notifier keeps the native task
          // service (and its wakelock) alive.
          notifier.finish(summary);
        }
      });
    } finally {
      running = false;
      _cancel = false;
      notifyListeners();
    }
    return result;
  }

  /// 5.1 N2: a run that loses the link waits for the computer (asking it
  /// at once, then up to [_rideFor]) and carries on with the tracks not
  /// yet stored, on whichever path the session uses now. What was stored
  /// stays stored either way.
  static const _rideFor = Duration(minutes: 10);

  Future<({int analysed, int failed, int total})> _rideThrough(
    CompanionClient client,
    List<String> paths,
    void Function(int, int, String, double) onProgress,
    void Function(String) say,
  ) async {
    final stored = <String>{};
    final total = paths.length;
    var c = client;
    DateTime? lostAt;
    // Losses in a row with nothing stored in between.
    var tries = 0;
    while (true) {
      final left = [
        for (final p in paths)
          if (!stored.contains(p)) p,
      ];
      final before = stored.length;
      try {
        final res = await c.offloadDsp(
          left,
          persist: (rows) async {
            await library.storeFeatureRows(rows);
            stored.addAll(rows.map((r) => r.path));
          },
          progress: (d, t, cur, rate) =>
              onProgress(before + d, total, cur, rate),
          cancelled: () => _cancel,
          featuresVersion: kFeaturesVersion,
        );
        return (analysed: stored.length, failed: res.failed, total: total);
      } catch (e) {
        if (!isNetworkError(e) || _cancel) rethrow;
        if (stored.length > before) {
          lostAt = null;
          tries = 0;
        }
        final since = lostAt ??= DateTime.now();
        final gone = DateTime.now().difference(since);
        // Again and again while the computer answers: not the path.
        if (gone >= _rideFor || ++tries >= 4) rethrow;
        await Future<void>.delayed(_backoff[tries - 1]);
        if (_cancel) rethrow;
        say(
          'The link dropped. Waiting for the computer '
          '(${stored.length} of $total done)…',
        );
        if (!await manager.linkBackAfterLoss(_rideFor - gone) || _cancel) {
          rethrow;
        }
        final now = manager.client;
        if (now == null) rethrow;
        c = now;
        say('Carrying on: ${total - stored.length} tracks to go…');
      }
    }
  }

  final _ends = StreamController<OffloadOutcome>.broadcast(sync: true);

  /// How each run ended, before the graph rebuild (the card's snackbar).
  Stream<OffloadOutcome> get finished => _ends.stream;

  void _finish(OffloadOutcome r) {
    if (_ends.hasListener) {
      _ends.add(r);
    } else if (automatic && !manager.host.inBackground) {
      // No card open: a plain snackbar (the notification has it too).
      manager.host.snack(
        r.summary,
        icon: r.end == OffloadEnd.done ? SyncIcon.check : SyncIcon.error,
      );
    }
  }

  @override
  void dispose() {
    unawaited(_ends.close());
    super.dispose();
  }
}

/// The most a run could upload: every file's size (the Mac's cache may
/// answer for some).
/// The bytes [paths] would move (what the cost question quotes).
int offloadSizeOf(List<String> paths) {
  var n = 0;
  for (final p in paths) {
    try {
      n += File(p).lengthSync();
    } on FileSystemException {
      // Skipped by the run too.
    }
  }
  return n;
}
