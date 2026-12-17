import 'package:flutter/material.dart';

import 'dock_material.dart';
import 'format_badge.dart';
import 'tokens.dart';

/// Visual density for [MediaRow] and [ExpandableTile].
/// [library] preserves the compact Library layout and goldens;
/// [search] gives Search bigger scannable titles and single-inset padding.
enum RowLook { library, search }

/// One list row as the Library draws it (library.py `_track_row`): a
/// format badge (or a checkbox while selecting), a title, one subtitle
/// line and a trailing slot. The playing row is tinted and drawn in the
/// accent; a row for something not on this phone is dimmed. Kept light:
/// one InkWell with metadata below the title at large iPhone text sizes.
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
    this.look = RowLook.library,
  });

  /// library.py ROW_H.
  static const height = 64.0;

  /// Search row base height (grows with system text scale so 16 px titles
  /// never clip at 1.3×+).
  static const searchHeight = 72.0;

  static double heightFor(
    BuildContext context, {
    RowLook look = RowLook.library,
  }) {
    if (look == RowLook.library) return heightOf(context);
    // iPhone reflows into two title lines plus metadata. At accessibility
    // sizes the row must grow with the actual title beyond 200% as well.
    final scaler = MediaQuery.textScalerOf(context);
    final scale = context.isIPhone
        ? scaler.scale(16) / 16
        : scaler.scale(1.0).clamp(1.0, 2.0);
    final scaled = searchHeight * scale;
    final minimum = heightOf(context);
    return scaled < minimum ? minimum : scaled;
  }

  // The Library uses a fixed item extent for fast scrolling. Keep it
  // consistent with the title and subtitle even at accessibility sizes.
  static double heightOf(BuildContext context) {
    if (!context.isIPhone) return height;
    final scaler = MediaQuery.textScalerOf(context);
    return ((scaler.scale(16) + scaler.scale(13)) * 1.5 + 16).clamp(
      height,
      double.infinity,
    );
  }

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
  final RowLook look;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final iphone = context.isIPhone;
    final isSearch = look == RowLook.search;
    final tint = Color.alphaBlend(
      accent.withValues(alpha: .1),
      context.tones.bg,
    );
    final ink = iphone
        ? DockMaterial.legible(accent, tint, min: 4.5, ink: context.tones.text)
        : accent;
    final reflow =
        iphone && isSearch && MediaQuery.textScalerOf(context).scale(16) > 20;
    final titleText = Text(
      title,
      maxLines: reflow ? 2 : 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: playing
            ? ink
            : dimmed && iphone
            ? context.tones.dimOnTint
            : context.tones.text,
        fontSize: iphone || isSearch ? 16 : 14,
        fontWeight: FontWeight.w600,
      ),
    );
    final style = TextStyle(
      color: playing ? ink : context.tones.dim,
      fontSize: iphone || isSearch ? 13 : 12,
    );
    final detail = iphone
        ? _IPhoneSubtitle(subtitle, style)
        : Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          );
    final format = FormatBadge(
      label: badge,
      tone: badgeTone,
      highlighted: badgeHighlighted ?? playing,
      compact: reflow,
    );
    final row = Material(
      color: playing ? accent.withValues(alpha: 0.1) : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: EdgeInsets.only(
            left: isSearch
                ? depth * 12.0
                : iphone
                ? 12.0 + depth * 10
                : 16.0 + depth * 16,
            right: isSearch
                ? 0
                : iphone
                ? 8
                : 16,
          ),
          child: reflow && selected == null
              ? Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Row(
                      children: [
                        Expanded(child: titleText),
                        ?trailing,
                      ],
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        format,
                        const SizedBox(width: 8),
                        Expanded(child: detail),
                      ],
                    ),
                  ],
                )
              : Row(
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
                      format,
                    SizedBox(
                      width: iphone
                          ? 10
                          : isSearch
                          ? 12
                          : 16,
                    ),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          titleText,
                          const SizedBox(height: 2),
                          detail,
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
    if (dimmed && iphone) {
      return Semantics(hint: 'Not on this iPhone', child: row);
    }
    return dimmed ? Opacity(opacity: 0.55, child: row) : row;
  }
}

/// Never end a metadata line with a separator or a fragment of the next
/// field. VoiceOver still gets the whole description, even on narrow phones.
class _IPhoneSubtitle extends StatelessWidget {
  const _IPhoneSubtitle(this.text, this.style);
  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final parts = text.split(' · ');
      var visible = text;
      if (parts.length > 1) {
        var effective = DefaultTextStyle.of(context).style.merge(style);
        if (MediaQuery.boldTextOf(context)) {
          effective = effective.copyWith(fontWeight: FontWeight.bold);
        }
        final measure = TextPainter(
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          locale: Localizations.maybeLocaleOf(context),
          maxLines: 1,
        );
        visible = parts.first.trim();
        for (final part in parts.skip(1)) {
          final candidate = '$visible · ${part.trim()}';
          measure.text = TextSpan(text: candidate, style: effective);
          measure.layout();
          if (measure.width > constraints.maxWidth) break;
          visible = candidate;
        }
        measure.dispose();
      }
      return Text(
        visible,
        semanticsLabel: text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    },
  );
}
