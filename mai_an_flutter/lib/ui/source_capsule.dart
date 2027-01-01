import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/download_jobs.dart' as remote;

import '../downloads/download_queue.dart';
import '../search/search_controller.dart';
import '../soulseek/soulseek_models.dart';
import '../soulseek/soulseek_session.dart';
import '../soulseek/soulseek_ui.dart'
    show showSoulseekSheet, soulseekShortStatus;
import '../sync/coming.dart';
import 'frost.dart';
import 'tokens.dart';

/// Unified dock capsule for the active search source and downloads (D6, D7, C2, C4).
///
/// - Left half: selected source dot, name, status (and Soulseek unread count).
///   Tapping opens the Soulseek sheet when Soulseek is selected or online,
///   else opens the Downloads page (with a small ↓ cue).
/// - Right half (grows sideways with [AnimatedSize] + 6 dp horizontal slide
///   and fade): active download progress ring + count + percent (distinguishing
///   `On <Mac>` Companion offloads from on-phone downloads), "✓ Done"
///   (collapses after ~3 s), or "! N failed" (tinted warning, stays until
///   tapped or the app is opened again: one shown once is not news twice).
/// - Songs coming from the household's other devices are downloads like any
///   other. While they are all there is, the left half says so.
/// - No looping animations (§3.4c); numbers use tabular figures with fixed
///   minimum width so ticks never jitter (§3.4b).
class SourceCapsule extends StatefulWidget {
  const SourceCapsule({
    super.key,
    this.search,
    this.soulseek,
    this.downloads,
    this.coming,
    this.pref,
    this.savePref,
    required this.onSearchTab,
    required this.onOpenDownloads,
    this.onOpenSoulseek,
    this.grouped = true,
  });

  final SearchTabController? search;
  final SoulseekSession? soulseek;
  final DownloadQueue? downloads;
  final ComingSongs? coming;

  /// Where the failures already shown are kept ([shownPref]).
  final Object? Function(String key)? pref;
  final Future<void> Function(String key, Object? value)? savePref;
  static const shownPref = 'download_failures_shown';
  final bool onSearchTab;
  final VoidCallback onOpenDownloads;
  final VoidCallback? onOpenSoulseek;
  final bool grouped;

  @override
  State<SourceCapsule> createState() => _SourceCapsuleState();
}

enum _RightMode { hidden, active, done, failed }

class _SourceCapsuleState extends State<SourceCapsule> {
  Object? _completion;
  int _batches = 0;

  /// What the right half shows, or showed last, came from the devices.
  bool _devices = false;
  Set<Object> _seenFailures = {};

  /// Shown when the app was open before. Jobs of the household are read from
  /// the library at every start, and songs that can't come are tried again,
  /// so both would be new each time.
  late final Set<String> _shownBefore = _stored().toSet();

  /// Plenty: the page lists 30 finished jobs.
  static const _shownMost = 200;

  List<String> _stored() => [
    ...?(widget.pref?.call(SourceCapsule.shownPref) as List?)
        ?.whereType<String>(),
  ];

  /// What a failure is called in the next run; null for one that ends with
  /// this one.
  static String? _lasting(Object failure) => switch (failure) {
    (final String kind, final String uid) => '$kind:$uid',
    _ => null,
  };

  Set<Object> _unseen(Set<Object> failures) => {
    for (final f in failures)
      if (!_seenFailures.contains(f) && !_shownBefore.contains(_lasting(f))) f,
  };

  void _keepShown(Set<Object> shown) {
    final save = widget.savePref;
    if (save == null) return;
    final was = _stored();
    final more = [
      for (final f in shown)
        if (_lasting(f) case final k? when !was.contains(k)) k,
    ];
    if (more.isEmpty) return;
    final all = [...was, ...more];
    unawaited(
      save(
        SourceCapsule.shownPref,
        all.sublist(all.length > _shownMost ? all.length - _shownMost : 0),
      ),
    );
  }

  /// Songs that failed and are tried again: failing once more is news.
  Set<String> _failedSongs = {};
  void _forgetRetried() {
    final now = {...?widget.coming?.failed.keys};
    final again = {for (final uid in _failedSongs.difference(now)) 'song:$uid'};
    _failedSongs = now;
    if (again.isEmpty) return;
    _shownBefore.removeAll(again);
    final was = _stored();
    if (was.any(again.contains)) {
      unawaited(
        widget.savePref?.call(SourceCapsule.shownPref, [
          for (final k in was)
            if (!again.contains(k)) k,
        ]),
      );
    }
  }

  bool _justDone = false;
  Timer? _doneTimer;
  bool _leftPressed = false;
  bool _rightPressed = false;

  @override
  void initState() {
    super.initState();
    _completion = widget.downloads?.completion;
    _seenFailures = _currentFailures();
    widget.downloads?.addListener(_onDownloadsChanged);
    _batches = widget.coming?.batches ?? 0;
    _devices = widget.coming?.running ?? false;
    widget.coming?.addListener(_onComingChanged);
  }

  @override
  void didUpdateWidget(SourceCapsule oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.downloads != widget.downloads) {
      oldWidget.downloads?.removeListener(_onDownloadsChanged);
      widget.downloads?.addListener(_onDownloadsChanged);
      _doneTimer?.cancel();
      _justDone = false;
      _completion = widget.downloads?.completion;
      _seenFailures = _currentFailures();
    }
    if (oldWidget.coming != widget.coming) {
      oldWidget.coming?.removeListener(_onComingChanged);
      widget.coming?.addListener(_onComingChanged);
      _batches = widget.coming?.batches ?? 0;
      _devices = widget.coming?.running ?? false;
      _seenFailures = _currentFailures();
    }
  }

  @override
  void dispose() {
    _doneTimer?.cancel();
    widget.downloads?.removeListener(_onDownloadsChanged);
    widget.coming?.removeListener(_onComingChanged);
    super.dispose();
  }

  Set<Object> _currentFailures() {
    final q = widget.downloads;
    return {
      for (final uid in widget.coming?.failed.keys ?? const <String>[])
        ('song', uid),
      if (q != null) ..._queueFailures(q),
    };
  }

  static Set<Object> _queueFailures(DownloadQueue q) => {
    for (final j in q.jobs)
      if (j.state == JobState.failed) j,
    for (final t in q.soulseek?.transfers ?? const <SoulseekTransfer>[])
      if (t.state == TransferState.failed) t,
    for (final j in q.household?.jobs ?? const <remote.DownloadJob>[])
      if (j.phase == remote.DownloadJobPhase.failed) ('job', j.uid),
  };

  void _onComingChanged() {
    final coming = widget.coming!;
    _forgetRetried();
    _seenFailures.retainAll(_currentFailures());
    if (coming.running) _devices = true;
    if (coming.batches == _batches) return;
    _batches = coming.batches;
    if ((widget.downloads?.visibleActiveCount ?? 0) == 0) _showDone();
  }

  void _showDone() {
    _doneTimer?.cancel();
    if (mounted) setState(() => _justDone = true);
    _doneTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _justDone = false);
    });
  }

  void _onDownloadsChanged() {
    final completion = widget.downloads?.completion;
    final failures = _currentFailures();
    _seenFailures.retainAll(failures);
    final failed = _unseen(failures).isNotEmpty;
    if (_completion == completion && !failed) return;
    _completion = completion;
    if (completion != null && !failed) {
      // The finish is felt via Haptics 'download_done' (download queue).
      _showDone();
    } else if (_justDone) {
      _doneTimer?.cancel();
      if (mounted) setState(() => _justDone = false);
    }
  }

  double? _overallProgress(DownloadQueue q) {
    final current = q.currentJob;
    if (current != null && current.percent >= 0) {
      return (current.percent / 100).clamp(0.0, 1.0);
    }
    final activeSlsk = q.soulseek?.transfers
        .where((t) => t.state == TransferState.transferring && !t.filing)
        .toList();
    if (activeSlsk != null && activeSlsk.isNotEmpty) {
      final sum = activeSlsk.fold<double>(0, (a, t) => a + t.progress);
      return (sum / activeSlsk.length).clamp(0.0, 1.0);
    }
    final activeRemote = q.household?.jobs
        .where((j) => j.phase == remote.DownloadJobPhase.transferring)
        .toList();
    if (activeRemote != null && activeRemote.isNotEmpty) {
      final came = [for (final j in activeRemote) ?j.fraction];
      if (came.isNotEmpty) {
        return came.fold(0.0, (a, f) => a + f) / activeRemote.length;
      }
    }
    return null;
  }

  /// Both kinds of download as one, each by how many it is.
  double? _together(DownloadQueue? q, int queued) {
    final part = q == null || queued == 0 ? null : _overallProgress(q);
    final left = widget.coming?.left ?? 0;
    if (left == 0) return part;
    final came = widget.coming!.fraction ?? 0;
    return queued == 0
        ? came
        : ((part ?? 0) * queued + came * left) / (queued + left);
  }

  /// Returns the target Companion name when active downloads are running
  /// exclusively on a Companion device (not on this phone), else null.
  String? _companionHostLabel(DownloadQueue? q) {
    if (q == null) return null;
    if (q.activeCount > 0) return null;
    final hh = q.household;
    if (hh == null) return null;
    final remoteActive = hh.jobs.where((j) => !j.phase.terminal).toList();
    if (remoteActive.isEmpty || remoteActive.length != q.visibleActiveCount) {
      return null;
    }
    final targets = {for (final j in remoteActive) hh.name(j.targetDevice)};
    return targets.length == 1 ? targets.first : 'Companion';
  }

  @override
  Widget build(BuildContext context) {
    final listenables = <Listenable>[
      ?widget.search,
      ?widget.soulseek?.listenable,
      ?widget.soulseek?.chat.listenable,
      ?widget.downloads,
      ?widget.coming,
    ];
    return ListenableBuilder(
      listenable: Listenable.merge(listenables),
      builder: (context, _) {
        final q = widget.downloads;
        final s = widget.soulseek;
        final search = widget.search;
        final queued = q?.visibleActiveCount ?? 0;
        final active = queued + (widget.coming?.left ?? 0);
        if (queued > 0) _devices = false;
        final failures = _currentFailures();
        final unseen = _unseen(failures);
        final unseenFailed = unseen.length;
        final soulseekUp =
            s != null && (s.phase != SoulseekPhase.offline || s.endedUnseen);

        final _RightMode rightMode;
        if (active > 0) {
          rightMode = _RightMode.active;
        } else if (unseenFailed > 0) {
          rightMode = _RightMode.failed;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _keepShown(unseen);
          });
        } else if (_justDone) {
          rightMode = _RightMode.done;
        } else {
          rightMode = _RightMode.hidden;
        }

        // §3.4e: Active downloads or a Soulseek session → every tab;
        // idle + Soulseek offline → only on Search tab with a remote source.
        final showCapsule =
            soulseekUp ||
            rightMode != _RightMode.hidden ||
            (widget.onSearchTab && (search?.remoteEnabled ?? false));
        final noMotion = MediaQuery.disableAnimationsOf(context);

        Widget capsuleBody() {
          // No source has a part in these.
          final devices =
              _devices &&
              queued == 0 &&
              !soulseekUp &&
              !widget.onSearchTab &&
              rightMode != _RightMode.hidden;
          final src = soulseekUp && !widget.onSearchTab
              ? 'soulseek'
              : (search?.selectedSource ?? 'soulseek');
          final isSlsk =
              !devices &&
              (src == 'soulseek' || (soulseekUp && !widget.onSearchTab));
          final ended = isSlsk && s != null && s.phase == SoulseekPhase.offline;
          final dotColor = ended
              ? context.tones.dim
              : context.source(devices ? 'companion' : src);
          final leftTitle = devices
              ? 'Your devices'
              : isSlsk && s?.isIPhone == true
              ? switch (s!.iphoneMode) {
                  IPhoneSoulseekMode.direct => 'Soulseek · Direct',
                  IPhoneSoulseekMode.companion => 'Soulseek · Mac',
                  null => 'Soulseek',
                }
              : isSlsk
              ? 'Soulseek'
              : sourceDisplayName(src);
          final leftStatus = devices
              ? ''
              : isSlsk && s != null
              ? soulseekShortStatus(s)
              : (search?.sourceStatus(src).text ?? 'Ready');
          final unread = isSlsk && !ended ? (s?.chat.badgeCount ?? 0) : 0;
          final showRight = rightMode != _RightMode.hidden;
          final companionHost = active > queued ? null : _companionHostLabel(q);
          final borderColor = rightMode == _RightMode.failed
              ? context.warning.withValues(alpha: 0.55)
              : dotColor.withValues(alpha: 0.45);

          void openDownloads() {
            if (unseenFailed > 0) {
              setState(() => _seenFailures = failures);
            }
            if (_justDone) {
              _doneTimer?.cancel();
              setState(() => _justDone = false);
            }
            widget.onOpenDownloads();
          }

          void tapLeft() {
            if ((isSlsk || soulseekUp) && s != null) {
              s.acknowledgeEnded();
              if (widget.onOpenSoulseek != null) {
                widget.onOpenSoulseek!();
              } else {
                unawaited(showSoulseekSheet(context, s));
              }
            } else {
              openDownloads();
            }
          }

          return Padding(
            key: const ValueKey('source-capsule-visible'),
            padding: const EdgeInsets.only(bottom: 6, left: 12, right: 12),
            child: Center(
              child: TweenAnimationBuilder<Color?>(
                tween: ColorTween(end: borderColor),
                duration: noMotion ? Duration.zero : Tokens.motionBase,
                builder: (context, border, child) => GlassSurface(
                  radius: 999,
                  grouped: widget.grouped,
                  borderColor: border,
                  child: child!,
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: IntrinsicHeight(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: AnimatedScale(
                            scale: _leftPressed && !noMotion ? 0.97 : 1.0,
                            duration: const Duration(milliseconds: 90),
                            child: InkWell(
                              borderRadius: BorderRadius.horizontal(
                                left: const Radius.circular(999),
                                right: Radius.circular(showRight ? 0 : 999),
                              ),
                              onHighlightChanged: (v) =>
                                  setState(() => _leftPressed = v),
                              onTap: tapLeft,
                              child: Padding(
                                padding: EdgeInsets.fromLTRB(
                                  12,
                                  6,
                                  showRight ? 10 : 12,
                                  6,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    TweenAnimationBuilder<Color?>(
                                      tween: ColorTween(end: dotColor),
                                      duration: noMotion
                                          ? Duration.zero
                                          : Tokens.motionBase,
                                      builder: (_, c, _) => Container(
                                        width: 8,
                                        height: 8,
                                        decoration: BoxDecoration(
                                          color: c,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 7),
                                    AnimatedSwitcher(
                                      duration: noMotion
                                          ? Duration.zero
                                          : Tokens.motionBase,
                                      child: Text(
                                        leftTitle,
                                        key: ValueKey(leftTitle),
                                        style: TextStyle(
                                          color: ended
                                              ? context.tones.text
                                              : dotColor,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    if (leftStatus.isNotEmpty)
                                      const SizedBox(width: 6),
                                    Flexible(
                                      child: Text(
                                        leftStatus,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: context.tones.dim,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                    if (unread > 0) ...[
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 1,
                                        ),
                                        decoration: BoxDecoration(
                                          color: dotColor.withValues(
                                            alpha: 0.2,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            999,
                                          ),
                                        ),
                                        child: Text(
                                          '$unread new',
                                          style: TextStyle(
                                            color: dotColor,
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                    ],
                                    if (!isSlsk && !showRight) ...[
                                      const SizedBox(width: 6),
                                      Icon(
                                        Icons.arrow_downward_rounded,
                                        size: 13,
                                        color: context.tones.dim,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        AnimatedSize(
                          duration: noMotion
                              ? Duration.zero
                              : (showRight
                                    ? const Duration(milliseconds: 280)
                                    : const Duration(milliseconds: 200)),
                          curve: Curves.easeOutCubic,
                          alignment: Alignment.centerLeft,
                          child: AnimatedSwitcher(
                            duration: noMotion
                                ? Duration.zero
                                : const Duration(milliseconds: 220),
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeInCubic,
                            transitionBuilder: (child, anim) => AnimatedBuilder(
                              animation: anim,
                              builder: (_, c) => Transform.translate(
                                offset: Offset(-6.0 * (1.0 - anim.value), 0),
                                child: FadeTransition(opacity: anim, child: c),
                              ),
                              child: child,
                            ),
                            child: showRight
                                ? _buildRightHalf(
                                    context,
                                    key: const ValueKey('capsule-right'),
                                    mode: rightMode,
                                    active: active,
                                    progress: _together(q, queued),
                                    companionHost: companionHost,
                                    unseenFailed: unseenFailed,
                                    noMotion: noMotion,
                                    onTap: openDownloads,
                                  )
                                : const SizedBox.shrink(
                                    key: ValueKey('capsule-right-empty'),
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        return AnimatedSize(
          duration: noMotion ? Duration.zero : Tokens.motionBase,
          curve: Curves.easeOutCubic,
          alignment: Alignment.bottomCenter,
          child: AnimatedSwitcher(
            duration: noMotion ? Duration.zero : Tokens.motionFast,
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (child, anim) => AnimatedBuilder(
              animation: anim,
              builder: (_, c) => Transform.translate(
                offset: Offset(0, 6.0 * (1.0 - anim.value)),
                child: FadeTransition(opacity: anim, child: c),
              ),
              child: child,
            ),
            child: showCapsule
                ? capsuleBody()
                : const SizedBox.shrink(key: ValueKey('source-capsule-hidden')),
          ),
        );
      },
    );
  }

  Widget _buildRightHalf(
    BuildContext context, {
    Key? key,
    required _RightMode mode,
    required int active,
    required double? progress,
    required String? companionHost,
    required int unseenFailed,
    required bool noMotion,
    required VoidCallback onTap,
  }) {
    final accent = Theme.of(context).colorScheme.primary;
    final failed = mode == _RightMode.failed;
    final tint = failed ? context.warning : accent;
    final pct = progress != null ? '${(progress * 100).round()}%' : null;
    final onCompanion = companionHost != null;

    Widget glyph;
    String label;
    switch (mode) {
      case _RightMode.active:
        final innerIcon = onCompanion
            ? Icons.devices_rounded
            : Icons.arrow_downward_rounded;
        glyph = progress != null
            ? SizedBox.square(
                dimension: 15,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    CircularProgressIndicator(
                      value: progress,
                      strokeWidth: 2,
                      color: tint,
                      backgroundColor: context.tones.edge,
                    ),
                    Icon(innerIcon, size: 9, color: tint),
                  ],
                ),
              )
            : Icon(innerIcon, size: 14, color: tint);
        final countPct =
            widget.downloads?.filingOnly == true &&
                (widget.coming?.left ?? 0) == 0
            ? 'Saving…'
            : pct != null
            ? '$active · $pct'
            : '$active';
        label = onCompanion ? 'On $companionHost · $countPct' : countPct;
      case _RightMode.done:
        glyph = Icon(Icons.check_rounded, size: 15, color: context.success);
        label = 'Done';
      case _RightMode.failed:
        glyph = Icon(Icons.error_outline_rounded, size: 15, color: tint);
        label = '$unseenFailed failed';
      case _RightMode.hidden:
        glyph = const SizedBox.shrink();
        label = '';
    }

    return Row(
      key: key,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 1, color: context.tones.edge),
        AnimatedScale(
          scale: _rightPressed && !noMotion ? 0.97 : 1.0,
          duration: const Duration(milliseconds: 90),
          child: InkWell(
            borderRadius: const BorderRadius.horizontal(
              right: Radius.circular(999),
            ),
            onHighlightChanged: (v) => setState(() => _rightPressed = v),
            onTap: onTap,
            child: TweenAnimationBuilder<Color?>(
              tween: ColorTween(
                end: failed
                    ? context.warning.withValues(alpha: 0.14)
                    : Colors.transparent,
              ),
              duration: noMotion ? Duration.zero : Tokens.motionBase,
              builder: (_, bg, child) => Container(
                color: bg,
                padding: const EdgeInsets.fromLTRB(10, 6, 12, 6),
                child: child,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedSwitcher(
                    duration: noMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 180),
                    transitionBuilder: (child, anim) => FadeTransition(
                      opacity: anim,
                      child: ScaleTransition(scale: anim, child: child),
                    ),
                    child: KeyedSubtree(key: ValueKey(mode), child: glyph),
                  ),
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 38,
                      maxWidth: 150,
                    ),
                    child: Text(
                      label,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: failed
                            ? context.warning
                            : (mode == _RightMode.done
                                  ? context.success
                                  : context.tones.text),
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
