import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../scan/scan_report.dart';
import '../ui/tokens.dart';

/// The Library's scan banner (PLAN_SCAN_UI.md S1–S3). It listens to the
/// scan's own notifier, so a scan redraws this card and nothing else: the
/// header and the song list stay put.
///
/// It slides in when a scan starts and folds away after the done line; the
/// bar glides between values, the stage line cross-fades, and in stages that
/// can't count a light passes over the bar with each report. Reduce Motion keeps the words and drops the movement.
class ScanBanner extends StatefulWidget {
  const ScanBanner({super.key, required this.state});

  final ValueListenable<ScanReport?> state;

  @override
  State<ScanBanner> createState() => _ScanBannerState();
}

class _ScanBannerState extends State<ScanBanner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _show = AnimationController(
    vsync: this,
    duration: Tokens.motionSlow,
    value: _shown == null ? 0 : 1,
  );

  /// The report on show: the last one while the banner folds away.
  ScanReport? _shown;

  @override
  void initState() {
    super.initState();
    _shown = widget.state.value;
    widget.state.addListener(_changed);
  }

  @override
  void didUpdateWidget(ScanBanner old) {
    super.didUpdateWidget(old);
    if (old.state != widget.state) {
      old.state.removeListener(_changed);
      widget.state.addListener(_changed);
      _changed();
    }
  }

  @override
  void dispose() {
    widget.state.removeListener(_changed);
    _show.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    final r = widget.state.value;
    final still = MediaQuery.disableAnimationsOf(context);
    if (r == null) {
      if (still) {
        _show.value = 0;
      } else {
        _show.reverse();
      }
      return;
    }
    setState(() => _shown = r);
    if (still) {
      _show.value = 1;
    } else {
      _show.forward();
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _shown;
    return SizeTransition(
      sizeFactor: CurvedAnimation(parent: _show, curve: Curves.easeOutCubic),
      alignment: Alignment.topCenter,
      child: FadeTransition(
        opacity: _show,
        child: r == null ? const SizedBox(width: double.infinity) : _card(r),
      ),
    );
  }

  Widget _card(ScanReport r) {
    final accent = Theme.of(context).colorScheme.primary;
    final tones = context.tones;
    final still = MediaQuery.disableAnimationsOf(context);
    final fade = still ? Duration.zero : const Duration(milliseconds: 220);
    final done = r.stage == ScanStage.done;
    final fraction = r.fraction;
    final right = done
        ? ''
        : [
            if (fraction != null && r.stage != ScanStage.done)
              '${(fraction * 100).floor()}%',
            if (r.etaText.isNotEmpty) r.etaText,
          ].join(' · ');
    const tabular = [FontFeature.tabularFigures()];
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
        border: Border.all(color: tones.tintEdge(accent)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: AnimatedSwitcher(
                  duration: fade,
                  layoutBuilder: (current, previous) => Stack(
                    alignment: Alignment.centerLeft,
                    children: [...previous, ?current],
                  ),
                  child: Row(
                    key: ValueKey(r.title),
                    children: [
                      if (done) ...[
                        Icon(
                          Icons.check_circle_rounded,
                          size: 14,
                          color: accent,
                        ),
                        const SizedBox(width: 6),
                      ],
                      Flexible(
                        child: Text(
                          r.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: tones.text,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (right.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  right,
                  style: TextStyle(
                    fontSize: 11,
                    color: tones.dim,
                    fontFeatures: tabular,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 4,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: fraction == null
                  ? _Shimmer(color: accent, report: r, still: still)
                  : TweenAnimationBuilder<double>(
                      tween: Tween(end: fraction),
                      duration: still
                          ? Duration.zero
                          : const Duration(milliseconds: 450),
                      curve: Curves.easeOutCubic,
                      builder: (context, v, _) => LinearProgressIndicator(
                        value: v,
                        minHeight: 4,
                        color: accent,
                        backgroundColor: tones.surface2,
                      ),
                    ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            r.detail.isEmpty ? ' ' : r.detail,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: tones.dim,
              fontSize: 11,
              fontFeatures: tabular,
            ),
          ),
        ],
      ),
    );
  }
}

/// Work whose size isn't known yet: a faint full bar, and a slow band of light
/// along it as each report comes in. So the light says that something was
/// heard, and a quiet stage rests. No light under Reduce Motion.
class _Shimmer extends StatefulWidget {
  const _Shimmer({
    required this.color,
    required this.report,
    required this.still,
  });

  final Color color;
  final ScanReport report;
  final bool still;

  @override
  State<_Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<_Shimmer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _run =
      AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 1800),
      )..addStatusListener((status) {
        if (status == AnimationStatus.completed && _heard) _sweep();
      });

  /// A report came while the light was under way: it goes once more.
  bool _heard = false;

  void _sweep() {
    _heard = false;
    _run.forward(from: 0);
  }

  @override
  void initState() {
    super.initState();
    if (!widget.still) _sweep();
  }

  @override
  void didUpdateWidget(_Shimmer old) {
    super.didUpdateWidget(old);
    if (widget.still) {
      _heard = false;
      _run.reset();
    } else if (!identical(old.report, widget.report)) {
      _run.isAnimating ? _heard = true : _sweep();
    }
  }

  @override
  void dispose() {
    _run.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: widget.color.withValues(alpha: 0.35),
    child: LayoutBuilder(
      builder: (context, box) {
        final band = box.maxWidth * 0.4;
        return AnimatedBuilder(
          animation: _run,
          builder: (context, child) {
            // Out of sight at both ends, where it rests.
            final t = Curves.easeInOutSine.transform(_run.value);
            return Stack(
              children: [
                Positioned(
                  left: -band + (box.maxWidth + band) * t,
                  top: 0,
                  bottom: 0,
                  width: band,
                  child: child!,
                ),
              ],
            );
          },
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  widget.color.withValues(alpha: 0),
                  widget.color,
                  widget.color.withValues(alpha: 0),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}
