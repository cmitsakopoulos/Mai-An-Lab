import 'package:flutter/material.dart';

import 'format_badge.dart';
import 'tokens.dart';

/// One list row as the Library draws it (library.py `_track_row`): a
/// format badge (or a checkbox while selecting), a title, one subtitle
/// line and a trailing slot. The playing row is tinted and drawn in the
/// accent; a row for something not on this phone is dimmed. Kept light:
/// one InkWell, one Row.
///
/// Shared since 5.2 R4: [TrackRow] builds it from a library track, and
/// Search builds it from a result with its own trailing (source count,
/// availability, download button) so the two never drift (U6).
class MediaRow extends StatelessWidget {
  const MediaRow({
    super.key,
    required this.badge,
    required this.title,
    required this.subtitle,
    this.badgeHighlighted,
    this.badgeTone,
    this.playing = false,
    this.depth = 0,
    this.dimmed = false,
    this.selected,
    this.trailing,
    this.onTap,
    this.onLongPress,
  });

  /// library.py ROW_H.
  static const height = 64.0;

  /// The format badge's label (FLAC, MP3…).
  final String badge;

  /// Draws the badge in the accent; defaults to [playing].
  final bool? badgeHighlighted;
  final FormatBadgeTone? badgeTone;
  final String title;
  final String subtitle;
  final bool playing;

  /// Tree depth under an artist or album row: 16 px of indent per level.
  final int depth;
  final bool dimmed;

  /// Selection mode: a checkbox in place of the badge, ticked when true.
  /// Null outside selection mode; [onTap] then toggles it.
  final bool? selected;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final row = Material(
      color: playing ? accent.withValues(alpha: 0.1) : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: EdgeInsets.only(left: 16.0 + depth * 16, right: 16),
          child: Row(
            children: [
              if (selected case final ticked?)
                SizedBox(
                  width: 42,
                  child: Checkbox(
                    value: ticked,
                    onChanged: onTap == null ? null : (_) => onTap!(),
                  ),
                )
              else
                FormatBadge(
                  label: badge,
                  tone: badgeTone,
                  highlighted: badgeHighlighted ?? playing,
                ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: playing ? accent : context.tones.text,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: playing ? accent : context.tones.dim,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
        ),
      ),
    );
    // Not here: the row is there but dimmed, until the file is.
    return dimmed ? Opacity(opacity: 0.55, child: row) : row;
  }
}
