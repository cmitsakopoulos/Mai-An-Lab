import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'format_badge.dart';
import 'tokens.dart';
import 'tree_lines.dart';

/// Visual density for [MediaRow] and [ExpandableTile].
/// [library] preserves the compact Library layout and goldens;
/// [search] gives Search bigger scannable titles and single-inset padding.
enum RowLook { library, search }

/// One list row as the Library draws it (library.py `_track_row`): a
/// format badge (or a checkbox while selecting), a title, one subtitle
/// line and a trailing slot. The playing row is drawn in the accent, with
/// dancing bars in its badge; a row for something that can't play now is dimmed. Kept light:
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
    this.cloud,
    this.playing = false,
    this.moves = true,
    this.depth = 0,
    this.dimmed = false,
    this.selected,
    this.leading,
    this.tag,
    this.trailing,
    this.onTap,
    this.onLongPress,
    this.look = RowLook.library,
  });

  /// library.py ROW_H. An iPhone's rows grow with large text: [heightFor].
  static const height = 64.0;

  /// Search row base height (grows with system text scale so 16 px titles
  /// never clip at 1.3×+).
  static const searchHeight = 72.0;

  static double heightFor(
    BuildContext context, {
    RowLook look = RowLook.library,
  }) {
    if (look == RowLook.library) {
      if (Theme.of(context).platform != TargetPlatform.iOS) return height;
      // An iPhone's text goes past 3x: both lines at their full height.
      final lines = MediaQuery.textScalerOf(context).scale(14 + 12) * 1.43;
      return math.max(height, lines + 6);
    }
    final scale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 2.0);
    return searchHeight * scale;
  }

  /// The format badge's label (FLAC, MP3…).
  final String badge;

  /// Draws the badge in the accent; defaults to [playing].
  final bool? badgeHighlighted;
  final FormatBadgeTone? badgeTone;

  /// [FormatBadge.cloud]: a song this phone streams.
  final bool? cloud;
  final String title;
  final String subtitle;
  final bool playing;

  /// Whether the song that plays moves, or is paused.
  final bool moves;

  /// Tree depth under an artist or album row: one [TreeLines.step] a level.
  final int depth;
  final bool dimmed;

  /// Selection mode: a checkbox in place of the badge, ticked when true.
  /// Null outside selection mode; [onTap] then toggles it.
  final bool? selected;

  /// In place of the format badge.
  final Widget? leading;

  /// A small mark before the subtitle: a result's format.
  final Widget? tag;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final RowLook look;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final isSearch = look == RowLook.search;
    final leftPad = isSearch
        ? depth * 12.0
        : TreeLines.edge + depth * TreeLines.step;
    final rightPad = isSearch ? 0.0 : 16.0;
    final row = Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: EdgeInsets.only(left: leftPad, right: rightPad),
          child: Row(
            children: [
              AnimatedSwitcher(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : Tokens.motionFast,
                child: switch (selected) {
                  final ticked? => SizedBox(
                    // The switcher drops the old child at once without keys.
                    key: const ValueKey('tick'),
                    // A result's cover is wider; the text stays where it is.
                    width: isSearch && leading != null && depth == 0 ? 48 : 42,
                    child: Checkbox(
                      value: ticked,
                      onChanged: onTap == null ? null : (_) => onTap!(),
                    ),
                  ),
                  null when leading != null => leading!,
                  null => FormatBadge(
                    // A cloud fades into the format as its file arrives.
                    key: ValueKey(cloud == null ? 'badge' : 'cloud'),
                    label: badge,
                    cloud: cloud,
                    tone: badgeTone,
                    highlighted: badgeHighlighted ?? playing,
                    moves: moves,
                  ),
                },
              ),
              SizedBox(width: isSearch ? 12 : 16),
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
                        fontSize: isSearch ? 16 : 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    TaggedLine(
                      tag: tag,
                      line: Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: playing ? accent : context.tones.dim,
                          fontSize: isSearch ? 13 : 12,
                        ),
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
    return AnimatedOpacity(
      opacity: dimmed ? 0.55 : 1,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : Tokens.motionSlow,
      child: row,
    );
  }
}

/// A row's second line, after its [tag] where it has one.
class TaggedLine extends StatelessWidget {
  const TaggedLine({super.key, required this.tag, required this.line});

  final Widget? tag;
  final Widget line;

  @override
  Widget build(BuildContext context) => switch (tag) {
    null => line,
    final tag => Row(
      children: [
        tag,
        const SizedBox(width: 7),
        Expanded(child: line),
      ],
    ),
  };
}
