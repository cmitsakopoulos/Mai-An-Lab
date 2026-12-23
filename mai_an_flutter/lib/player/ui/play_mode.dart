import 'package:flutter/material.dart';

import '../../core/haptics.dart';
import '../../library/library_controller.dart';
import '../../ui/app_switch.dart';
import '../../ui/frost.dart';
import '../../ui/tokens.dart';
import '../autoplay.dart';
import '../playback_backend.dart';
import '../player_controller.dart';

/// What decides the order of the queue, by name: Shuffle, Auto-Play, Repeat.
/// Shuffle and Auto-Play turn each other off. Auto-Play has an amber dot while
/// some songs aren't analysed; holding it (or tapping it while none are) opens
/// the sheet that analyses them.
class QueueModes extends StatelessWidget {
  const QueueModes({super.key, required this.player, required this.accent});

  final PlayerController player;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final ap = player.autoplay;
    final lib = autoPlayLibrary(player);
    final apOn = ap?.enabled ?? false;
    final shuffled = !apOn && player.shuffle;
    final missing = lib?.dspMissing ?? 0;

    void openSheet() {
      if (ap != null && lib != null) {
        showAutoPlaySheet(context, ap, lib, accent);
      }
    }

    void shuffle() {
      Haptics.current?.trigger('select');
      if (!shuffled && player.shuffle) {
        ap?.setMode(false);
      } else {
        player.toggleShuffle(); // turning on also turns Auto-Play off
      }
    }

    void autoPlay() {
      if (ap == null) return;
      if (!apOn && !ap.library.stationsAvailable) return openSheet();
      Haptics.current?.trigger('select');
      ap.setMode(!apOn);
    }

    final pills = [
      _Pill(
        icon: Icons.shuffle_rounded,
        label: 'Shuffle',
        lit: shuffled,
        accent: accent,
        hint: shuffled
            ? 'Back to your queue in order'
            : 'Play the whole library shuffled',
        onTap: shuffle,
      ),
      if (ap != null)
        _Pill(
          icon: Icons.auto_awesome_rounded,
          label: 'Auto-Play',
          say: missing > 0 ? 'Auto-Play, $missing songs not analysed' : null,
          lit: apOn,
          accent: accent,
          dim: !ap.library.stationsAvailable,
          dot: missing > 0,
          hint: apOn
              ? 'Back to your queue'
              : 'Keep similar songs coming. Hold for details',
          onTap: autoPlay,
          onLongPress: lib != null ? openSheet : null,
        ),
      _Pill(
        icon: player.repeat == Repeat.one
            ? Icons.repeat_one_rounded
            : Icons.repeat_rounded,
        label: switch (player.repeat) {
          Repeat.none => 'Repeat',
          Repeat.one => 'This song',
          Repeat.all => 'All songs',
        },
        say: switch (player.repeat) {
          Repeat.none => null,
          Repeat.one => 'Repeat this song',
          Repeat.all => 'Repeat all songs',
        },
        lit: player.repeat != Repeat.none,
        accent: accent,
        onTap: () {
          Haptics.current?.trigger('select');
          player.cycleRepeat();
        },
      ),
    ];
    if (MediaQuery.textScalerOf(context).scale(13) > 17) {
      return Wrap(spacing: 8, runSpacing: 8, children: pills);
    }
    return Row(
      children: [
        for (final (i, pill) in pills.indexed) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(child: pill),
        ],
      ],
    );
  }
}

LibraryController? autoPlayLibrary(PlayerController player) =>
    switch (player.autoplay?.library) {
      final LibraryController lib => lib,
      _ => null,
    };

class _Pill extends StatelessWidget {
  const _Pill({
    required this.icon,
    required this.label,
    required this.lit,
    required this.accent,
    required this.onTap,
    this.say,
    this.hint,
    this.onLongPress,
    this.dim = false,
    this.dot = false,
  });

  final IconData icon;
  final String label;

  /// The label for screen readers, when it takes more words.
  final String? say;
  final String? hint;
  final bool lit, dim, dot;
  final Color accent;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final color = lit
        ? Tokens.onAccent(accent)
        : context.tones.text.withValues(alpha: dim ? .5 : .85);
    final radius = BorderRadius.circular(Tokens.radiusPill);
    return Semantics(
      button: true,
      toggled: lit,
      label: say ?? label,
      hint: hint,
      excludeSemantics: true,
      onTap: onTap,
      onLongPress: onLongPress,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: radius,
        // 38 px to look at, 48 to touch.
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: AnimatedContainer(
            duration: Tokens.motionBase,
            curve: Tokens.curveIn,
            constraints: const BoxConstraints(minHeight: 38),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: lit ? accent : context.tones.text.withValues(alpha: .08),
              borderRadius: radius,
            ),
            child: Center(
              widthFactor: 1,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 17, color: color),
                    const SizedBox(width: 6),
                    Text(
                      label,
                      style: TextStyle(
                        color: color,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (dot) ...[
                      const SizedBox(width: 6),
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: lit ? color : context.warning,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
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
