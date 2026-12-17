import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mai_an_core/download_jobs.dart' as remote;

import '../downloads/download_queue.dart';
import '../downloads/download_dock.dart' show DownloadSummary;
import '../search/search_controller.dart';
import '../soulseek/soulseek_models.dart';
import '../soulseek/soulseek_session.dart';
import '../soulseek/soulseek_ui.dart'
    show showSoulseekSheet, soulseekShortStatus;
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
///   (collapses after ~3 s), or "! N failed" (tinted warning, stays until tapped).
/// - No looping animations (§3.4c); numbers use tabular figures with fixed
///   minimum width so ticks never jitter (§3.4b).
class SourceCapsule extends StatefulWidget {
  const SourceCapsule({
    super.key,
    this.search,
    this.soulseek,
    this.downloads,
    required this.onSearchTab,
    required this.onOpenDownloads,
    this.onOpenSoulseek,
    this.grouped = true,
  });

  final SearchTabController? search;
  final SoulseekSession? soulseek;
  final DownloadQueue? downloads;
  final bool onSearchTab;
  final VoidCallback onOpenDownloads;
  final VoidCallback? onOpenSoulseek;
  final bool grouped;

  @override
  State<SourceCapsule> createState() => _SourceCapsuleState();
}

enum _RightMode { hidden, active, done, failed }

class _SourceCapsuleState extends State<SourceCapsule> {
  int _prevActive = 0;
  int _prevSaved = 0;
  int _seenFailures = 0;
  bool _justDone = false;
  Timer? _doneTimer;
  bool _leftPressed = false;
  bool _rightPressed = false;

  @override
  void initState() {
    super.initState();
    _prevActive = widget.downloads?.visibleActiveCount ?? 0;
    _prevSaved = _summary?.saved ?? 0;
    _seenFailures = _currentFailures();
    widget.downloads?.addListener(_onDownloadsChanged);
    widget.downloads?.household?.addListener(_onDownloadsChanged);
  }

  @override
  void didUpdateWidget(SourceCapsule oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.downloads != widget.downloads ||
        oldWidget.downloads?.household != widget.downloads?.household) {
      oldWidget.downloads?.removeListener(_onDownloadsChanged);
      oldWidget.downloads?.household?.removeListener(_onDownloadsChanged);
      widget.downloads?.addListener(_onDownloadsChanged);
      widget.downloads?.household?.addListener(_onDownloadsChanged);
      _prevActive = widget.downloads?.visibleActiveCount ?? 0;
      _prevSaved = _summary?.saved ?? 0;
      _seenFailures = _currentFailures();
    }
  }

  @override
  void dispose() {
    _doneTimer?.cancel();
    widget.downloads?.removeListener(_onDownloadsChanged);
    widget.downloads?.household?.removeListener(_onDownloadsChanged);
    super.dispose();
  }

  DownloadSummary? get _summary {
    final queue = widget.downloads;
    return queue == null ? null : DownloadSummary.of(queue);
  }

  int _currentFailures() {
    final q = widget.downloads;
    if (q == null) return 0;
    final phoneFailed = q.jobs.where((j) => j.state == JobState.failed).length;
    final slskFailed =
        q.soulseek?.transfers
            .where((t) => t.state == TransferState.failed)
            .length ??
        0;
    final remoteFailed =
        q.household?.jobs
            .where((j) => j.phase == remote.DownloadJobPhase.failed)
            .length ??
        0;
    return phoneFailed + slskFailed + remoteFailed;
  }

  void _onDownloadsChanged() {
    final active = widget.downloads?.visibleActiveCount ?? 0;
    final failures = _currentFailures();
    final saved = _summary?.saved ?? 0;
    // Stopping or pausing the last item must not announce a successful save.
    if (_prevActive > 0 &&
        active == 0 &&
        failures <= _seenFailures &&
        (!context.isIPhone || saved > _prevSaved)) {
      _doneTimer?.cancel();
      if (mounted) {
        setState(() => _justDone = true);
        unawaited(HapticFeedback.lightImpact());
      }
      _doneTimer = Timer(const Duration(seconds: 3), () {
        if (mounted) setState(() => _justDone = false);
      });
    } else if (active > 0 && _justDone) {
      _doneTimer?.cancel();
      if (mounted) setState(() => _justDone = false);
    }
    _prevActive = active;
    _prevSaved = saved;
  }

  double? _overallProgress(DownloadQueue q) {
    final current = q.currentJob;
    if (current != null && current.percent >= 0) {
      return (current.percent / 100).clamp(0.0, 1.0);
    }
    final activeSlsk = q.soulseek?.transfers
        .where((t) => t.state == TransferState.transferring)
        .toList();
    if (activeSlsk != null && activeSlsk.isNotEmpty) {
      final sum = activeSlsk.fold<double>(0, (a, t) => a + t.progress);
      return (sum / activeSlsk.length).clamp(0.0, 1.0);
    }
    final activeRemote = q.household?.jobs
        .where((j) => j.phase == remote.DownloadJobPhase.transferring)
        .toList();
    if (activeRemote != null && activeRemote.isNotEmpty) {
      var done = 0;
      var total = 0;
      for (final j in activeRemote) {
        total += j.items.length;
        done += j.progress.items
            .where((i) => i.state == remote.DownloadItemState.done)
            .length;
      }
      if (total > 0) return (done / total).clamp(0.0, 1.0);
    }
    return null;
  }

  /// Returns the target Companion name when active downloads are running
  /// exclusively on a Companion device (not on this phone), else null.
  String? _companionHostLabel(DownloadQueue? q) {
    if (q == null) return null;
    final localActive =
        q.activeCount +
        (q.soulseek?.activeCount ?? 0) +
        (q.soulseek?.waitingCount ?? 0);
    if (localActive > 0) return null;
    final hh = q.household;
    if (hh == null) return null;
    final remoteActive = hh.jobs.where((j) => !j.phase.terminal).toList();
    if (remoteActive.isEmpty) return null;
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
      ?widget.downloads?.household,
    ];
    return ListenableBuilder(
      listenable: Listenable.merge(listenables),
      builder: (context, _) {
        final q = widget.downloads;
        final s = widget.soulseek;
        final search = widget.search;
        final summary = context.isIPhone ? _summary : null;
        final active = summary?.active ?? q?.visibleActiveCount ?? 0;
        final failures = _currentFailures();
        final unseenFailed = failures > _seenFailures
            ? failures - _seenFailures
            : 0;
        final soulseekUp =
            s != null && (s.phase != SoulseekPhase.offline || s.endedUnseen);

        final _RightMode rightMode;
        if (active > 0) {
          rightMode = _RightMode.active;
        } else if (unseenFailed > 0) {
          rightMode = _RightMode.failed;
        } else if (_justDone) {
          rightMode = _RightMode.done;
        } else {
          rightMode = _RightMode.hidden;
        }

        // §3.4e: Active downloads or a Soulseek session → every tab;
        // idle + Soulseek offline → only on Search tab with a remote source.
        final showCapsule =
            (summary != null &&
                (widget.onSearchTab || summary.needsAttention)) ||
            soulseekUp ||
            rightMode != _RightMode.hidden ||
            (widget.onSearchTab && (search?.remoteEnabled ?? false));
        final noMotion = context.reduceMotion;

        Widget capsuleBody() {
          final src = soulseekUp && (summary != null || !widget.onSearchTab)
              ? 'soulseek'
              : (search?.selectedSource ?? 'soulseek');
          final isSlsk =
              src == 'soulseek' || (soulseekUp && !widget.onSearchTab);
          final ended = isSlsk && s != null && s.phase == SoulseekPhase.offline;
          final dotColor = ended ? context.tones.dim : context.source(src);
          final leftTitle = isSlsk ? 'Soulseek' : sourceDisplayName(src);
          final leftStatus =
              context.isIPhone && (src == 'qobuz' || src == 'deezer')
              ? 'Needs computer'
              : context.isIPhone && ended && !s.endedUnseen
              ? 'Offline'
              : isSlsk && s != null
              ? soulseekShortStatus(s)
              : (search?.sourceStatus(src).text ?? 'Ready');
          final unread = isSlsk && !ended ? (s?.chat.badgeCount ?? 0) : 0;
          final showRight = rightMode != _RightMode.hidden;
          final companionHost = _companionHostLabel(q);
          final borderColor = rightMode == _RightMode.failed
              ? context.warning.withValues(alpha: 0.55)
              : dotColor.withValues(alpha: 0.45);

          void openDownloads() {
            if (failures > _seenFailures) {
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

          if (summary != null) {
            // Keep the page reachable even with an idle or paused queue.
            // Each half has one hit target and a complete VoiceOver label.
            final progress = active > 0 ? _overallProgress(q!) : null;
            final percent = progress == null
                ? null
                : '${(progress * 100).round()}%';
            final detail = [
              if (companionHost != null) 'On $companionHost',
              summary.label,
              ?percent,
            ].join(' · ');
            final status = switch (summary) {
              DownloadSummary(failed: final n) when n > 0 => '$n failed',
              DownloadSummary(paused: final n) when n > 0 => '$n paused',
              DownloadSummary(downloading: final n) when n > 0 =>
                percent ?? '$n active',
              DownloadSummary(queued: final n) when n > 0 => '$n queued',
              _ => _justDone ? 'Done' : '',
            };
            final large = MediaQuery.textScalerOf(context).scale(12) > 16;
            // When neither label fits a half, the Search header already
            // names the source. Keep the session action, and give Downloads
            // the rest of the row so the player leaves room for results.
            final compact =
                widget.onSearchTab &&
                MediaQuery.textScalerOf(context).scale(12) * 11.5 + 32 >
                    MediaQuery.sizeOf(context).width;
            // The full counts remain in the spoken value. At large text,
            // let the other half describe active downloads.
            final connection =
                large && isSlsk && s?.phase == SoulseekPhase.online
                ? (s!.uploadingCount > 0 ? 'Sharing' : 'Online')
                : leftStatus;
            Widget half(
              String label,
              String value,
              IconData icon,
              Color color,
              String caption,
              VoidCallback? tap,
            ) => Expanded(
              child: Semantics(
                label: label,
                value: value,
                button: tap != null,
                onTap: tap,
                excludeSemantics: true,
                child: InkWell(
                  onTap: tap,
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 4,
                    ),
                    alignment: Alignment.center,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (!large ||
                                (compact && summary.needsAttention) ||
                                icon == Icons.circle ||
                                icon == Icons.mark_chat_unread_rounded) ...[
                              Icon(
                                icon,
                                color: color,
                                size: icon == Icons.circle ? 9 : 17,
                              ),
                              const SizedBox(width: 5),
                            ],
                            Flexible(
                              child: Text(
                                label,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: context.tones.text,
                                  fontSize: 12,
                                  height: 1.2,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (caption.isNotEmpty)
                          Text(
                            caption,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: context.tones.dimOnTint,
                              fontSize: 12,
                              height: 1.2,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            );
            return Padding(
              key: const ValueKey('source-capsule-visible'),
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              child: GlassSurface(
                radius: 24,
                grouped: widget.grouped,
                borderColor: borderColor,
                child: Material(
                  type: MaterialType.transparency,
                  child: Row(
                    children: [
                      if (compact)
                        Tooltip(
                          message: '$leftTitle · $leftStatus',
                          excludeFromSemantics: true,
                          child: Semantics(
                            label: leftTitle,
                            value:
                                leftStatus +
                                (unread > 0 ? ', $unread new' : ''),
                            button: isSlsk && s != null,
                            onTap: isSlsk && s != null ? tapLeft : null,
                            excludeSemantics: true,
                            child: IconButton(
                              onPressed: isSlsk && s != null ? tapLeft : null,
                              color: dotColor,
                              icon: Icon(
                                unread > 0
                                    ? Icons.mark_chat_unread_rounded
                                    : ended
                                    ? Icons.cloud_off_rounded
                                    : Icons.hub_outlined,
                              ),
                            ),
                          ),
                        )
                      else
                        half(
                          leftTitle,
                          leftStatus + (unread > 0 ? ', $unread new' : ''),
                          unread > 0
                              ? Icons.mark_chat_unread_rounded
                              : Icons.circle,
                          dotColor,
                          unread > 0 ? '$unread new' : connection,
                          isSlsk && s != null ? tapLeft : null,
                        ),
                      Container(
                        width: 1,
                        height: 24,
                        color: context.tones.edge,
                      ),
                      half(
                        'Downloads',
                        detail,
                        summary.needsAttention
                            ? Icons.error_outline_rounded
                            : _justDone
                            ? Icons.check_rounded
                            : Icons.arrow_circle_down_rounded,
                        summary.needsAttention
                            ? context.warning
                            : context.tones.text,
                        compact ? '' : status,
                        openDownloads,
                      ),
                    ],
                  ),
                ),
              ),
            );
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
                                    progress: q == null
                                        ? null
                                        : _overallProgress(q),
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

        if (noMotion) {
          return showCapsule ? capsuleBody() : const SizedBox.shrink();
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
        final countPct = pct != null ? '$active · $pct' : '$active';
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
