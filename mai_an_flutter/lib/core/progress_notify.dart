import 'package:flutter/foundation.dart';
import 'package:maian_native/maian_native.dart';

/// progress_notify.py: system notifications for long jobs (sync, downloads,
/// later analysis and metadata). Jobs can run for many minutes with the app
/// in the background. Android posts progress and summaries. iOS posts summaries.

/// What the notifications go through; tests swap in a recorder.
abstract class NotificationBridge {
  Future<void> showProgress({
    required String job,
    required String title,
    required String content,
    required int progress,
    required int total,
    required bool done,
    required bool cancellable,
    String? actionLabel,
    String? actionTarget,
    Map<String, Object?> look = const {},
  });

  Future<void> showAlert({
    required String key,
    required String title,
    required String content,
    String navigateTo = '',
    String? actionLabel,
    String? actionTarget,
    bool urgent = false,
    String icon = '',
    String channel = '',
    int timeoutMs = 0,
    String? replyTo,
  });

  Future<void> cancelAlert(String key);

  /// Taps on notification buttons (`cancel`) and notifications (`navigate`).
  Stream<NotificationAction> get actions;

  static NotificationBridge instance = const _NativeBridge();
}

class _NativeBridge implements NotificationBridge {
  const _NativeBridge();

  @override
  Future<void> showProgress({
    required String job,
    required String title,
    required String content,
    required int progress,
    required int total,
    required bool done,
    required bool cancellable,
    String? actionLabel,
    String? actionTarget,
    Map<String, Object?> look = const {},
  }) => MaianNative.showProgressNotification(
    job: job,
    title: title,
    content: content,
    progress: progress,
    total: total,
    done: done,
    cancellable: cancellable,
    actionLabel: actionLabel,
    actionTarget: actionTarget,
    look: look,
  );

  @override
  Future<void> showAlert({
    required String key,
    required String title,
    required String content,
    String navigateTo = '',
    String? actionLabel,
    String? actionTarget,
    bool urgent = false,
    String icon = '',
    String channel = '',
    int timeoutMs = 0,
    String? replyTo,
  }) => MaianNative.showAlert(
    key: key,
    icon: icon,
    title: title,
    content: content,
    navigateTo: navigateTo,
    actionLabel: actionLabel ?? '',
    actionTarget: actionTarget ?? '',
    urgent: urgent,
    channel: channel,
    timeoutMs: timeoutMs,
    replyTo: replyTo,
  );

  @override
  Future<void> cancelAlert(String key) => MaianNative.cancelAlert(key);

  @override
  Stream<NotificationAction> get actions => MaianNative.notificationActions;
}

/// A notification button: (label, navigate target), e.g.
/// ("Retry", "downloads:retry").
typedef NotifyAction = (String label, String target);

const _minInterval = Duration(seconds: 1);

/// Where a job's data comes from or goes to: picks the icons at either end
/// of the bar on Android 16 (PLAN_LIVE_NOTIFICATIONS.md, L2).
enum ProgressEnd { none, phone, computer, server, github, soulseek }

/// What a job is, for its card's looks: the tracker icon, the end icons,
/// the phases of its bar, and whether it may ask for the status bar chip
/// (L0). Kotlin treats every field as optional.
class ProgressLook {
  const ProgressLook({
    this.kind = '',
    this.from = ProgressEnd.none,
    this.to = ProgressEnd.none,
    this.peer = '',
    this.phases = const [],
    this.live = false,
  });

  /// receive, send, analyse, download, update, backup, convert.
  final String kind;
  final ProgressEnd from, to;

  /// The other device's name ("Studio Mac"), when there is one.
  final String peer;

  /// The bar's segments in order ("Upload", "Analyse", "Results").
  final List<String> phases;

  /// A long job: it may ask Android 16 for the Live Update chip (L3).
  final bool live;

  ProgressLook copyWith({bool? live, String? peer}) => ProgressLook(
    kind: kind,
    from: from,
    to: to,
    peer: peer ?? this.peer,
    phases: phases,
    live: live ?? this.live,
  );
}

/// A transfer of this many songs or more is long enough for the status bar
/// chip (L3); so is anything expected to take [liveSeconds] or more.
const liveSongs = 10;
const liveSeconds = 30;

/// A computer's kind as a bar end: the server, or a Mac (Linux) computer.
ProgressEnd endFor({bool server = false}) =>
    server ? ProgressEnd.server : ProgressEnd.computer;

/// "2 min left", "40 s left": the sub-text and chip for time left.
String shortEta(int seconds) {
  if (seconds < 60) return '${seconds < 5 ? 5 : (seconds + 4) ~/ 5 * 5} s left';
  if (seconds < 3600) return '${(seconds + 30) ~/ 60} min left';
  final h = seconds ~/ 3600, m = (seconds % 3600) ~/ 60;
  return m == 0 ? '$h h left' : '$h h $m min left';
}

/// `ProgressNotifier`: one job's notification, throttled to about one
/// update a second (Android silently drops faster updates), with an
/// optional Cancel button and a summary when the job ends.
class ProgressNotifier {
  ProgressNotifier(
    this.job,
    this.title, {
    void Function()? onCancel,
    this.onTimeout,
    this.asksPermission = false,
    this.look = const ProgressLook(),
    NotificationBridge? bridge,
    Stopwatch? clock,
  }) : _bridge = bridge ?? NotificationBridge.instance,
       _clock = clock ?? (Stopwatch()..start()) {
    setCancelHandler(onCancel);
  }

  /// LibraryTaskService hit Android 15+'s daily `dataSync` limit and is
  /// stopping (the Kotlin's `fgs_timeout`): the job should wind down
  /// cleanly. Only jobs with a Cancel handler are reached.
  final void Function()? onTimeout;

  final String job;
  final String title;

  /// The card's looks (L0); [live] can be raised once the job knows it
  /// will be long (10 songs or more, say).
  ProgressLook look;

  /// Whether long jobs may ask for the status bar chip: Settings →
  /// Notifications → "Show progress in the status bar" (L3).
  static bool liveAllowed = true;

  /// Something to do on [onTimeout] besides the job's own handler: the
  /// app posts "paused until you open Mai An" (H5).
  static void Function()? onDailyLimit;

  /// Runs once, when the first long job ([ProgressLook.live]) shows
  /// progress: the app checks Android's battery setting there (H4).
  static void Function()? onLongJob;

  /// Every job's notifier, for the wake card's fold (L4) and the app's
  /// activity pill (L7): the newest state of each running job.
  static final running = ValueNotifier<Map<String, ProgressSnapshot>>({});

  void _snapshot(ProgressSnapshot? s) {
    final next = Map<String, ProgressSnapshot>.of(running.value);
    if (s == null) {
      if (next.remove(job) == null) return;
    } else {
      next[job] = s;
    }
    running.value = next;
  }

  /// This job may be the one that asks for notification permission on iOS
  /// ([askPermission]).
  final bool asksPermission;
  final NotificationBridge _bridge;
  final Stopwatch _clock;
  void Function()? _onCancel;

  /// User-initiated jobs may prompt for permission while the UI is visible.
  static bool appInForeground = false;

  /// iOS asks for permission to notify here, the first time a job the
  /// person started ([asksPermission]: downloads, sending to the Mac,
  /// analysis) shows progress with the app on screen, so its summary can
  /// reach the lock screen later. Background jobs such as the metadata
  /// catch-up after launch never ask. Android asks at start (main.dart) and
  /// leaves this null.
  static Future<Object?> Function()? askPermission;
  static bool _askedPermission = false;
  static Future<Object?>? _permissionRequest;

  @visibleForTesting
  static void resetPermissionAsk() => _askedPermission = false;

  /// The cancel handler per job, as the extension keeps them: a newer run's
  /// notifier replaces an older one's, and finishing the older one leaves
  /// the newer one registered.
  static final _registry = <String, ProgressNotifier>{};
  static final _subscribed = <NotificationBridge>{};

  /// Cancels [job] as its card's Cancel would (the wake card's fold).
  /// Running jobs that move data to or from the computer (or server):
  /// offload, backup, downloads from it.
  static Iterable<ProgressSnapshot> get computerJobs =>
      running.value.values.where(
        (s) =>
            s.job == 'offload' ||
            s.job == 'backup' ||
            s.look.from == ProgressEnd.computer ||
            s.look.from == ProgressEnd.server,
      );

  static void cancelJob(String job) {
    try {
      _registry[job]?._onCancel?.call();
    } catch (e) {
      debugPrint('on_cancel callback for $job failed: $e');
    }
  }

  Duration? _lastAt;
  int _lastPct = -1;
  String _lastContent = '';
  int _lastDone = 0, _lastTotal = 0, _phase = 0;
  String? _lastTitle;
  bool _paused = false;

  /// Only a notifier that showed something posts a summary, so a run with
  /// nothing to do stays silent.
  bool posted = false;

  void setCancelHandler(void Function()? fn) {
    _onCancel = fn;
    if (fn == null) return;
    _registry[job] = this;
    if (_subscribed.add(_bridge)) {
      _bridge.actions.listen((a) {
        if (a.action == 'fgs_timeout') {
          try {
            onDailyLimit?.call();
          } catch (e) {
            debugPrint('daily limit notice failed: $e');
          }
          for (final n in _registry.values.toList()) {
            try {
              n.onTimeout?.call();
            } catch (e) {
              debugPrint('on_timeout callback for ${n.job} failed: $e');
            }
          }
          return;
        }
        if (a.action != 'cancel') return;
        cancelJob(a.job);
      });
    }
  }

  /// Whether this notifier's Cancel button reaches it (tests).
  @visibleForTesting
  bool get cancelRegistered => identical(_registry[job], this);

  Map<String, Object?> _lookMap({
    int? eta,
    bool paused = false,
    bool keep = false,
  }) => lookMapOf(look, phase: _phase, eta: eta, paused: paused, keep: keep);

  /// While a computer has woken the phone, its jobs show on the wake card
  /// instead of a card of their own (L4): this says which. Null: none.
  static bool Function(ProgressNotifier n)? _fold;
  static final _active = <String, ProgressNotifier>{};

  /// Whether this job's card is folded into the wake card now.
  bool _folded = false;

  /// Whether this job's own card is up (posted and not finished).
  bool _native = false;
  int? _lastEta;

  /// Sets which jobs fold into the wake card ([test] null: none) and
  /// moves running jobs' cards over at once: folded cards go, unfolded
  /// ones come back where they were.
  static set fold(bool Function(ProgressNotifier n)? test) {
    _fold = test;
    for (final n in _active.values.toList()) {
      n._refold();
    }
  }

  void _refold() {
    final want = _fold?.call(this) ?? false;
    if (want == _folded) return;
    _folded = want;
    if (want) {
      if (_native) _removeNative();
    } else if (_lastAt != null) {
      _post(
        _lastContent,
        _lastDone,
        _lastTotal,
        done: false,
        titleOverride: _lastTitle,
        eta: _paused ? null : _lastEta,
        paused: _paused,
      );
    }
  }

  void _removeNative() {
    _native = false;
    _bridge
        .showProgress(
          job: job,
          title: title,
          content: '',
          progress: 0,
          total: 0,
          done: true,
          cancellable: false,
        )
        .catchError((Object e) => debugPrint('fold ($job) failed: $e'));
  }

  void _post(
    String content,
    int progress,
    int total, {
    required bool done,
    String? titleOverride,
    NotifyAction? action,
    int? eta,
    bool paused = false,
    bool keep = false,
  }) {
    if (!done) posted = true;
    if (!done && asksPermission && appInForeground && !_askedPermission) {
      if (askPermission case final ask?) {
        _askedPermission = true;
        _permissionRequest = ask()
            .catchError((Object e) {
              debugPrint('notification permission request failed: $e');
              return null;
            })
            .whenComplete(() => _permissionRequest = null);
      }
    }
    if (!done && look.live && onLongJob != null) {
      final f = onLongJob!;
      onLongJob = null;
      try {
        f();
      } catch (e) {
        debugPrint('long job check failed: $e');
      }
    }
    final shownTitle = titleOverride ?? title;
    _snapshot(
      done
          ? null
          : ProgressSnapshot(
              job: job,
              title: shownTitle,
              content: content,
              done: progress,
              total: total,
              look: look,
              phase: _phase,
              eta: eta,
              paused: paused,
            ),
    );
    _lastEta = eta;
    if (done) {
      if (identical(_active[job], this)) _active.remove(job);
      _folded = false;
      _native = false;
    } else {
      _active[job] = this;
      final fold = _fold?.call(this) ?? false;
      if (fold) {
        // The wake card shows it (from [running]); its own card goes.
        if (!_folded && _native) _removeNative();
        _folded = true;
        return;
      }
      _folded = false;
      _native = true;
    }
    final lookMap = _lookMap(eta: eta, paused: paused, keep: keep);
    // Fire and forget: a notification is never worth failing the job over.
    Future<void> post() => _bridge
        .showProgress(
          job: job,
          title: shownTitle,
          content: content,
          progress: progress,
          total: total,
          done: done,
          // A Cancel button nothing listens to would do nothing on tap.
          cancellable: _onCancel != null,
          actionLabel: action?.$1,
          actionTarget: action?.$2,
          look: lookMap,
        )
        .catchError(
          (Object e) => debugPrint('progress notification ($job) failed: $e'),
        );
    final pending = _permissionRequest;
    if (done && pending != null) {
      pending.then((_) => post());
    } else {
      post();
    }
  }

  /// Progress; throttled, but the first and the last update always go, and
  /// a changed text or percentage goes once the interval has passed.
  /// [total] <= 0 shows an indeterminate bar. [phase] moves the bar to
  /// another of [ProgressLook.phases]; [eta] is seconds left.
  void update(
    int done,
    int total,
    String content, {
    String? title,
    int? phase,
    int? eta,
  }) {
    final now = _clock.elapsed;
    final pct = total > 0 ? done * 100 ~/ total : -1;
    final first = _lastAt == null;
    final last = total > 0 && done >= total;
    final moved = phase != null && phase != _phase;
    // After a pause (L6), the first update says so and always goes.
    final resumed = _paused;
    if (resumed) {
      _paused = false;
      content = 'Resumed · $content';
    }
    // Expected to take a while: long enough for the chip. Only jobs that
    // move something between two ends; on-phone work (analysis, copies,
    // song details) never asks.
    if (!look.live &&
        eta != null &&
        eta >= liveSeconds &&
        look.from != ProgressEnd.none) {
      look = look.copyWith(live: true);
    }
    if (!(first || last || moved || resumed)) {
      if (now - _lastAt! < _minInterval) return;
      if (pct == _lastPct && content == _lastContent) return;
    }
    if (phase != null) _phase = phase;
    _lastAt = now;
    _lastPct = pct;
    _lastContent = content;
    _lastDone = done;
    _lastTotal = total;
    _lastTitle = title;
    _post(content, done, total, done: false, titleOverride: title, eta: eta);
  }

  /// An indeterminate bar with a new message, unthrottled.
  void stage(String content, {String? title, int? phase}) {
    if (phase != null) _phase = phase;
    _lastAt = _clock.elapsed;
    _lastPct = -1;
    _lastContent = content;
    _lastDone = 0;
    _lastTotal = 0;
    _lastTitle = title;
    _post(content, 0, 0, done: false, titleOverride: title);
  }

  /// The link dropped mid-way (L6): the bar stays where it was, says
  /// [content] ("Paused · Studio Mac out of reach"), and loses the chip.
  /// The next [update] carries on in the same card.
  void pause(String content) {
    if (!posted) return;
    _paused = true;
    _lastAt = _clock.elapsed;
    _lastContent = content;
    _post(
      content,
      _lastDone,
      _lastTotal,
      done: false,
      titleOverride: _lastTitle,
      paused: true,
    );
  }

  /// Replace the bar with a short summary, or remove it when [content] is
  /// empty. Nothing happens if nothing was ever shown. [action] adds a
  /// button that opens the app at its target, so it still works after this
  /// run has ended. The summary shows whether the app is open or not: it
  /// is the only place a job's outcome is said. [title] replaces the
  /// card's title ("Mai An 5.3.1 is ready").
  void finish([
    String content = '',
    NotifyAction? action,
    String? title,
    bool keep = false,
  ]) {
    if (posted) {
      _post(
        content,
        0,
        0,
        done: true,
        action: content.isEmpty ? null : action,
        titleOverride: title,
        keep: keep,
      );
    }
    if (identical(_registry[job], this)) _registry.remove(job);
  }
}

/// The card's looks as Kotlin reads them (L0).
Map<String, Object?> lookMapOf(
  ProgressLook l, {
  int phase = 0,
  int? eta,
  bool paused = false,
  bool keep = false,
}) => {
  if (l.kind.isNotEmpty) 'kind': l.kind,
  if (l.from != ProgressEnd.none) 'from': l.from.name,
  if (l.to != ProgressEnd.none) 'to': l.to.name,
  if (l.peer.isNotEmpty) 'peer': l.peer,
  if (l.phases.isNotEmpty) ...{'phases': l.phases, 'phase': phase},
  if (l.live && ProgressNotifier.liveAllowed && !paused) 'live': true,
  if (eta != null && eta > 0) 'eta': eta,
  if (paused) 'paused': true,
  if (keep) 'keep': true,
};

/// A running job as it shows now: what the wake card folds in (L4) and the
/// app's activity pill shows (L7).
class ProgressSnapshot {
  const ProgressSnapshot({
    required this.job,
    required this.title,
    required this.content,
    required this.done,
    required this.total,
    required this.look,
    this.phase = 0,
    this.eta,
    this.paused = false,
  });
  final String job, title, content;
  final int done, total, phase;
  final ProgressLook look;
  final int? eta;
  final bool paused;

  double? get fraction => total > 0 ? (done / total).clamp(0.0, 1.0) : null;

  Map<String, Object?> get lookMap =>
      lookMapOf(look, phase: phase, eta: eta, paused: paused);
}

/// `post_alert`: a one-shot card. [key] names it, so a newer card replaces
/// an older one.
void postAlert(
  String key,
  String title,
  String content, {
  String navigateTo = '',
  NotifyAction? action,
  bool urgent = false,
  String icon = '',
  NotificationBridge? bridge,
}) {
  (bridge ?? NotificationBridge.instance)
      .showAlert(
        key: key,
        title: title,
        content: content,
        navigateTo: navigateTo,
        actionLabel: action?.$1 ?? '',
        actionTarget: action?.$2 ?? '',
        urgent: urgent,
        icon: icon,
      )
      .catchError((Object e) => debugPrint('alert ($key) failed: $e'));
}

/// `cancel_alert`.
void cancelAlert(String key, {NotificationBridge? bridge}) {
  (bridge ?? NotificationBridge.instance)
      .cancelAlert(key)
      .catchError((Object e) => debugPrint('cancel alert ($key) failed: $e'));
}

/// `dsp_progress_cb`'s text: "3 / 10 tracks · 1 failed · ~12s left".
String dspProgressText(int done, int total, int failures, Duration elapsed) {
  var text = '$done / $total tracks';
  if (failures > 0) text += ' · $failures failed';
  if (done > 0 && done < total) {
    final rate = elapsed.inMicroseconds / 1e6 / done;
    text += ' · ${formatEta(rate * (total - done))}';
  }
  return text;
}

/// `format_eta`.
String formatEta(double seconds) {
  final s = seconds.truncate();
  if (s < 60) return '~${s}s left';
  if (s < 3600) return '~${s ~/ 60}m ${s % 60}s left';
  return '~${s ~/ 3600}h ${(s % 3600) ~/ 60}m left';
}
