import 'package:flutter/material.dart';

import '../../core/haptics.dart';
import '../../library/library_controller.dart';
import '../../ui/app_switch.dart';
import '../../ui/frost.dart';
import '../../ui/tokens.dart';
import '../autoplay.dart';
import '../player_controller.dart';

/// The small label above a control, as AUTO-PLAY's.
class ControlLabel extends StatelessWidget {
  const ControlLabel(this.text, {super.key, required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 11),
    child: Text(
      text,
      textAlign: MediaQuery.textScalerOf(context).scale(8) > 8
          ? TextAlign.center
          : null,
      style: TextStyle(
        fontSize: 8,
        height: 11 / 8,
        fontWeight: FontWeight.w700,
        color: color,
      ),
    ),
  );
}

/// Shuffle | Auto-Play as one switch with three states: off, or either side.
/// The player already keeps the two apart (Shuffle turns Auto-Play off and
/// back), so one thumb shows which is on. Tap a side to turn it on and slide
/// the thumb there; tap the lit side to go back to the queue in order. A
/// fling across the switch moves the thumb too. Auto-Play's side keeps the
/// old chain button's extras: an amber dot while some tracks lack acoustic
/// features, and a long press (or a tap while nothing is analysed) opens the
/// coverage sheet with the Analyse button.
class PlayModeSwitch extends StatelessWidget {
  const PlayModeSwitch({
    super.key,
    required this.player,
    required this.autoplay,
    required this.accent,
  });

  final PlayerController player;
  final AutoPlay? autoplay;
  final Color accent;

  static const double _seg = 44;
  static const double _pad = 3;

  @override
  Widget build(BuildContext context) {
    final ap = autoplay;
    final lib = ap?.library is LibraryController
        ? ap!.library as LibraryController
        : null;
    final apOn = ap?.enabled ?? false;
    final shufOn = !apOn && player.shuffle;
    final apAvailable = ap != null && ap.library.stationsAvailable;
    final missing = lib?.dspMissing ?? 0;
    final on = apOn ? 1 : (shufOn ? 0 : -1);

    void openSheet() {
      if (ap == null || lib == null) return;
      showAutoPlaySheet(context, ap, lib, accent);
    }

    void shuffle(bool want) {
      if (want == shufOn) return;
      Haptics.current?.trigger('select');
      if (want != player.shuffle) {
        player.toggleShuffle(); // turning on also turns Auto-Play off
      } else if (want) {
        ap?.setMode(false);
      }
    }

    void autoPlay(bool want) {
      if (ap == null) return;
      if (!apAvailable && want) return openSheet();
      if (want == ap.enabled) return;
      Haptics.current?.trigger('select');
      ap.setMode(want);
      player.say(
        want
            ? 'Auto-play on. Your queue is on hold.'
            : 'Auto-play off. Back to your queue.',
      );
    }

    final label = switch (on) {
      1 => 'AUTO-PLAY',
      0 => 'SHUFFLE',
      _ => 'IN ORDER',
    };

    Widget side({
      required IconData icon,
      required bool lit,
      required String name,
      required String hint,
      required VoidCallback onTap,
      VoidCallback? onLongPress,
      bool dim = false,
      bool dot = false,
    }) => Semantics(
      button: true,
      toggled: lit,
      label: name,
      hint: hint,
      excludeSemantics: true,
      child: Tooltip(
        message: name,
        child: InkResponse(
          onTap: onTap,
          onLongPress: onLongPress,
          radius: 24,
          child: SizedBox(
            width: _seg,
            height: 48,
            child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: [
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  child: Icon(
                    icon,
                    key: ValueKey(lit),
                    size: 19,
                    color: lit
                        ? context.tones.bg
                        : context.tones.dim.withValues(alpha: dim ? 0.55 : 1),
                  ),
                ),
                if (dot)
                  Positioned(
                    top: 13,
                    right: 8,
                    child: Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: context.warning,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    final hasAp = ap != null;
    final width = _seg * (hasAp ? 2 : 1) + _pad * 2;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ControlLabel(label, color: on >= 0 ? accent : context.tones.dim),
        GestureDetector(
          // A fling across the pill: right turns Auto-Play on, left Shuffle.
          onHorizontalDragEnd: hasAp
              ? (d) {
                  final v = d.primaryVelocity ?? 0;
                  if (v > 200 && !apOn) autoPlay(true);
                  if (v < -200 && !shufOn) shuffle(true);
                }
              : null,
          child: SizedBox(
            width: width,
            height: 48,
            child: Stack(
              alignment: Alignment.center,
              children: [
                // The track.
                Container(
                  width: width,
                  height: 34,
                  decoration: BoxDecoration(
                    color: context.tones.surface2,
                    borderRadius: BorderRadius.circular(17),
                    border: Border.all(color: context.tones.border),
                  ),
                ),
                // The thumb: slides under the side that's on, shrinks away
                // when neither is.
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  left: _pad + (on == 1 ? _seg : 0),
                  top: 10,
                  width: _seg,
                  height: 28,
                  child: AnimatedScale(
                    scale: on >= 0 ? 1 : 0.4,
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    child: AnimatedOpacity(
                      opacity: on >= 0 ? 1 : 0,
                      duration: const Duration(milliseconds: 160),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: accent,
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    side(
                      icon: Icons.shuffle_rounded,
                      lit: shufOn,
                      name: 'Shuffle',
                      hint: shufOn
                          ? 'Back to your queue in order'
                          : 'Play the whole library shuffled',
                      onTap: () => shuffle(!shufOn),
                    ),
                    if (hasAp)
                      side(
                        icon: Icons.auto_awesome_rounded,
                        lit: apOn,
                        name: missing > 0
                            ? 'Auto-Play ($missing unanalysed)'
                            : 'Auto-Play',
                        hint: apOn
                            ? 'Back to your queue'
                            : 'Keep similar songs coming. Hold for details',
                        onTap: () => autoPlay(!apOn),
                        onLongPress: lib != null ? openSheet : null,
                        dim: !apAvailable,
                        dot: missing > 0 && !apOn,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

void showAutoPlaySheet(
  BuildContext context,
  AutoPlay ap,
  LibraryController lib,
  Color accent,
) {
  showFrostedSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => ListenableBuilder(
      listenable: Listenable.merge([ap, lib, lib.analysis]),
      builder: (ctx, _) {
        final total = lib.dspTotal;
        final missing = lib.dspMissing;
        final analysed = lib.dspAnalysed;
        final ratio = total > 0 ? (analysed / total).clamp(0.0, 1.0) : 0.0;
        final analysis = lib.analysis;
        final available = lib.stationsAvailable;

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.link_rounded, color: accent, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Auto-Play & Acoustic Index',
                        style: TextStyle(
                          color: ctx.tones.text,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (available)
                      AppSwitch(
                        value: ap.enabled,
                        onChanged: (v) => ap.setMode(v),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        total == 0
                            ? 'No tracks in library yet'
                            : '$analysed of $total tracks indexed',
                        style: TextStyle(
                          color: ctx.tones.text,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      missing == 0 && total > 0
                          ? '100% Ready'
                          : '$missing missing',
                      style: TextStyle(
                        color: missing == 0 && total > 0
                            ? ctx.success
                            : ctx.warning,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: analysis.running ? analysis.progress : ratio,
                    minHeight: 5,
                    color: missing == 0 && total > 0 ? ctx.success : accent,
                    backgroundColor: ctx.tones.surface2,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  analysis.running
                      ? (analysis.status.isEmpty
                            ? 'Analysing acoustic features…'
                            : analysis.status)
                      : missing > 0
                      ? 'Unanalysed tracks are skipped by Auto-Play until their acoustic features are computed.'
                      : 'Every track in your library is ready for Auto-Play recommendations.',
                  style: TextStyle(color: ctx.tones.dim, fontSize: 12),
                ),
                if (analysis.running || (missing > 0 && lib.canWrite)) ...[
                  const SizedBox(height: 16),
                  if (analysis.running)
                    OutlinedButton.icon(
                      icon: const Icon(Icons.close_rounded, size: 17),
                      label: const Text('Cancel Analysis'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: ctx.danger,
                        side: BorderSide(color: ctx.tones.tintEdge(ctx.danger)),
                      ),
                      onPressed: analysis.cancel,
                    )
                  else
                    FilledButton.icon(
                      icon: const Icon(Icons.graphic_eq_rounded, size: 18),
                      label: Text(
                        'Analyse $missing Track${missing == 1 ? '' : 's'} Now',
                      ),
                      style: FilledButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: ctx.tones.bg,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      onPressed: () {
                        lib.analyseLibrary().ignore();
                        Navigator.pop(ctx);
                      },
                    ),
                ],
              ],
            ),
          ),
        );
      },
    ),
  );
}
