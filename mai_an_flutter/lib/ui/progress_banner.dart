import 'package:flutter/material.dart';

import 'tokens.dart';

/// Long work shown in the header, under the view bar: a tinted edge, a
/// progress bar (indeterminate when [value] is null) and one status line.
/// Library's scan banner (library.py `_scan_progress_container`), shared
/// since 5.2 R4 so Search's progress uses the same look (U4) with an
/// optional [action] such as Stop.
class ProgressBanner extends StatelessWidget {
  const ProgressBanner({
    super.key,
    required this.value,
    required this.status,
    this.action,
    this.overlay = false,
  });

  /// 0–1, or null while the amount of work is unknown.
  final double? value;
  final String status;

  /// Placed after the status line (e.g. a Stop button).
  final Widget? action;

  /// When true, paints an opaque frosted surface so the banner is legible
  /// floating over a scrollable list (F2) without altering Library's inline
  /// scan banner.
  final bool overlay;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final line = Text(
      status,
      maxLines: context.isIPhone ? 2 : 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: context.tones.dim,
        fontSize: context.isIPhone ? 13 : 11,
      ),
    );
    return Container(
      margin: overlay
          ? const EdgeInsets.only(bottom: 6)
          : const EdgeInsets.fromLTRB(16, 0, 16, 8),
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
      decoration: BoxDecoration(
        color: context.isIPhone
            ? context.tones.surface
            : overlay
            ? context.tones.surface.withValues(alpha: 0.95)
            : null,
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
        border: Border.all(color: context.tones.tintEdge(accent)),
        boxShadow: overlay
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.18),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ]
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LinearProgressIndicator(
            value: value,
            color: accent,
            backgroundColor: context.tones.surface2,
          ),
          const SizedBox(height: 8),
          if (action case final a?)
            Row(
              children: [
                Expanded(child: line),
                const SizedBox(width: 8),
                a,
              ],
            )
          else
            line,
        ],
      ),
    );
  }
}
