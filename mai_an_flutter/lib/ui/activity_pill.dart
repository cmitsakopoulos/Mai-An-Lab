import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../analysis/library_analysis.dart';
import '../core/progress_notify.dart';
import 'frost.dart';
import 'reveal.dart';
import 'tokens.dart';

/// Floating frosted glass pill above the mini player for on-phone DSP Acoustic
/// Analysis (downloads moved into [SourceCapsule] in 5.2.2, §3.4d).
class ActivityPill extends StatefulWidget {
  const ActivityPill({
    super.key,
    required this.analysis,
    this.onSnack,
    this.onOpenAudioSettings,
    this.onOpenDevices,
    this.grouped = true,
  });

  final DspAnalysis analysis;
  final void Function(String text)? onSnack;
  final VoidCallback? onOpenAudioSettings;

  /// Opens Devices & Sync, from a transfer's pill (L7).
  final VoidCallback? onOpenDevices;
  final bool grouped;

  /// Whether [ActivityPill] currently occupies space above the mini player.
  static bool isVisible(DspAnalysis analysis) =>
      analysis.running || transfer() != null;

  /// The job with another device to show (L7): sending, receiving, backup
  /// or analysis on a computer. Soulseek downloads have the source capsule.
  static ProgressSnapshot? transfer() =>
      ProgressNotifier.computerJobs.firstOrNull;

  @override
  State<ActivityPill> createState() => _ActivityPillState();
}

class _ActivityPillState extends State<ActivityPill> {
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.analysis, ProgressNotifier.running]),
      builder: (context, _) {
        final t = ActivityPill.transfer();
        final card = widget.analysis.running
            ? _buildAnalysisCard(context, widget.analysis)
            : t != null
            ? _buildTransferCard(context, t)
            : null;
        return AnimatedSize(
          duration: Tokens.motionBase,
          curve: Tokens.curveIn,
          alignment: Alignment.bottomCenter,
          child: AnimatedSwitcher(
            duration: Tokens.motionFast,
            switchInCurve: Tokens.curveIn,
            switchOutCurve: Tokens.curveOut,
            transitionBuilder: (child, anim) => FadeTransition(
              opacity: anim,
              child: SlideTransition(
                position: Tween(
                  begin: const Offset(0, 0.25),
                  end: Offset.zero,
                ).animate(anim),
                child: child,
              ),
            ),
            child: card ?? const SizedBox.shrink(),
          ),
        );
      },
    );
  }

  Widget _buildAnalysisCard(BuildContext context, DspAnalysis analysis) {
    final accent = Theme.of(context).colorScheme.primary;
    final headline = analysis.stageTitle.isNotEmpty
        ? analysis.stageTitle
        : 'Analysing library';
    final progress = analysis.progress;
    final pct = progress != null ? '${(progress * 100).round()}%' : null;

    final detailParts = <String>[];
    if (analysis.totalCount > 0) {
      detailParts.add('${analysis.doneCount} / ${analysis.totalCount} tracks');
    }
    if (analysis.etaText != null && analysis.etaText!.isNotEmpty) {
      detailParts.add(analysis.etaText!);
    }
    if (analysis.failedCount > 0) {
      detailParts.add('${analysis.failedCount} failed');
    }
    final detail = detailParts.isNotEmpty
        ? detailParts.join(' · ')
        : (analysis.status.isNotEmpty
              ? analysis.status
              : 'Extracting acoustic features…');

    return _PillFrame(
      key: const ValueKey('active_dsp'),
      grouped: widget.grouped,
      progress: progress,
      progressColor: accent,
      onTap: widget.onOpenAudioSettings,
      leading: _IconBadge(
        color: accent,
        child: _EqualizerPulse(color: accent),
      ),
      headline: headline,
      detail: detail,
      pctText: pct,
      pctColor: accent,
      trailing: [
        IconButton(
          icon: const Icon(Icons.close_rounded, size: 18),
          color: context.tones.dim,
          tooltip: 'Cancel analysis',
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          onPressed: analysis.cancel,
        ),
      ],
    );
  }
}

extension on _ActivityPillState {
  /// "Sending to Studio Mac · 12 of 48 songs", with a moving arrow (still
  /// with Reduce Motion) and Cancel.
  Widget _buildTransferCard(BuildContext context, ProgressSnapshot s) {
    final accent = Theme.of(context).colorScheme.primary;
    final out =
        s.look.to == ProgressEnd.computer ||
        s.look.to == ProgressEnd.server ||
        s.job == 'backup' ||
        s.job == 'offload';
    final f = s.fraction;
    return _PillFrame(
      key: const ValueKey('active_transfer'),
      grouped: widget.grouped,
      progress: s.paused ? 0 : f,
      progressColor: s.paused ? context.tones.dim : accent,
      onTap: widget.onOpenDevices,
      leading: _IconBadge(
        color: accent,
        child: _FlowArrow(color: accent, up: out, still: s.paused),
      ),
      headline: s.title,
      detail: s.content.isEmpty ? 'Starting…' : s.content,
      pctText: f == null || s.paused ? null : '${(f * 100).round()}%',
      pctColor: accent,
      trailing: [
        IconButton(
          icon: const Icon(Icons.close_rounded, size: 18),
          color: context.tones.dim,
          tooltip: 'Stop',
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          onPressed: () => ProgressNotifier.cancelJob(s.job),
        ),
      ],
    );
  }
}

/// An arrow that drifts the way the data goes, again and again.
class _FlowArrow extends StatefulWidget {
  const _FlowArrow({required this.color, required this.up, this.still = false});

  final Color color;
  final bool up, still;

  @override
  State<_FlowArrow> createState() => _FlowArrowState();
}

class _FlowArrowState extends State<_FlowArrow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(_FlowArrow old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final move = !widget.still && !MediaQuery.disableAnimationsOf(context);
    if (move && !_ctrl.isAnimating) {
      _ctrl.repeat();
    } else if (!move && _ctrl.isAnimating) {
      _ctrl
        ..stop()
        ..value = 0.5;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final icon = Icon(
      widget.still
          ? Icons.pause_rounded
          : widget.up
          ? Icons.arrow_upward_rounded
          : Icons.arrow_downward_rounded,
      size: 16,
      color: widget.color,
    );
    return ClipRect(
      child: AnimatedBuilder(
        animation: _ctrl,
        builder: (_, child) {
          final t = _ctrl.value;
          final dy = (widget.up ? -1 : 1) * (t - 0.5) * 12;
          final fade = 1 - (2 * (t - 0.5)).abs();
          return Opacity(
            opacity: _ctrl.isAnimating ? fade.clamp(0.0, 1.0) : 1,
            child: Transform.translate(
              offset: Offset(0, _ctrl.isAnimating ? dy : 0),
              child: child,
            ),
          );
        },
        child: icon,
      ),
    );
  }
}

class _PillFrame extends StatelessWidget {
  const _PillFrame({
    super.key,
    required this.grouped,
    required this.leading,
    required this.headline,
    required this.detail,
    required this.progressColor,
    this.progress,
    this.pctText,
    this.pctColor,
    this.trailing = const [],
    this.onTap,
  });

  final bool grouped;
  final Widget leading;
  final String headline;
  final String detail;
  final double? progress;
  final Color progressColor;
  final String? pctText;
  final Color? pctColor;
  final List<Widget> trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final hPad = Tokens.dockPad(context);
    return GlassSurface(
      radius: 16,
      grouped: grouped,
      margin: EdgeInsets.fromLTRB(hPad, 0, hPad, 8),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          child: Stack(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 9, 8, 10),
                child: Row(
                  children: [
                    leading,
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  headline,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: context.tones.text,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (pctText != null) ...[
                                const SizedBox(width: 8),
                                Text(
                                  pctText!,
                                  style: TextStyle(
                                    color: pctColor ?? progressColor,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            detail,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: context.tones.dim,
                              fontSize: 11,
                              height: 1.22,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (trailing.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      ...trailing,
                    ],
                  ],
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: _SmoothProgressBar(
                  value: progress,
                  color: progressColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SmoothProgressBar extends StatelessWidget {
  const _SmoothProgressBar({required this.value, required this.color});

  final double? value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final bg = context.tones.edge;
    if (value == null) {
      return LinearProgressIndicator(
        minHeight: 2.5,
        color: color,
        backgroundColor: bg,
      );
    }
    return TweenAnimationBuilder<double>(
      tween: Tween(end: value!.clamp(0.0, 1.0)),
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      builder: (_, v, _) => LinearProgressIndicator(
        value: v,
        minHeight: 2.5,
        color: color,
        backgroundColor: bg,
      ),
    );
  }
}

class _IconBadge extends StatelessWidget {
  const _IconBadge({required this.color, required this.child});

  final Color color;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    width: 32,
    height: 32,
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.16),
      borderRadius: BorderRadius.circular(Tokens.tileRadius(32)),
    ),
    child: Center(child: child),
  );
}

/// 3-bar living equalizer pulse shown while DSP analysis is running.
class _EqualizerPulse extends StatefulWidget {
  const _EqualizerPulse({required this.color});

  final Color color;

  @override
  State<_EqualizerPulse> createState() => _EqualizerPulseState();
}

class _EqualizerPulseState extends State<_EqualizerPulse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    repeatUnlessStill(context, _ctrl);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _ctrl,
    builder: (_, _) {
      final t = _ctrl.value * 2 * math.pi;
      final heights = [
        5.0 + 9.0 * (0.5 + 0.5 * math.sin(t)),
        5.0 + 11.0 * (0.5 + 0.5 * math.sin(t + 2.1)),
        5.0 + 9.0 * (0.5 + 0.5 * math.sin(t + 4.2)),
      ];
      return Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < 3; i++) ...[
            if (i > 0) const SizedBox(width: 2.5),
            Container(
              width: 3,
              height: heights[i],
              decoration: BoxDecoration(
                color: widget.color,
                borderRadius: BorderRadius.circular(1.5),
              ),
            ),
          ],
        ],
      );
    },
  );
}
