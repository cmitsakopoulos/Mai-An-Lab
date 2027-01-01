import 'package:flutter/material.dart';

import 'media_row.dart' show RowLook, TaggedLine;
import 'press_wave.dart';
import 'tokens.dart';

/// The chevron of everything that opens in place: it turns a quarter, and as
/// it opens a soft wave in [accent] runs out from it. That is the row's answer
/// to the tap; the row itself stays as it is ([QuietPress]). A screen reader
/// hears from it whether the row is open. At rest it holds no animation.
class ExpandChevron extends StatefulWidget {
  const ExpandChevron({
    super.key,
    required this.expanded,
    required this.accent,
    this.size = 18,
  });
  final bool expanded;
  final Color accent;
  final double size;

  @override
  State<ExpandChevron> createState() => _ExpandChevronState();
}

class _ExpandChevronState extends State<ExpandChevron>
    with SingleTickerProviderStateMixin {
  /// Made the first time it opens: most rows of a list never do.
  AnimationController? _wave;

  @override
  void didUpdateWidget(ExpandChevron oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expanded == widget.expanded) return;
    if (widget.expanded && !MediaQuery.disableAnimationsOf(context)) {
      (_wave ??= AnimationController(
        vsync: this,
        duration: Tokens.motionWave,
      )).forward(from: 0);
    } else {
      _wave?.value = 1;
    }
  }

  @override
  void dispose() {
    _wave?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final wave = _wave;
    return Semantics(
      expanded: widget.expanded,
      child: CustomPaint(
        painter: wave == null ? null : _WavePainter(wave, widget.accent),
        child: AnimatedRotation(
          turns: widget.expanded ? 0.25 : 0,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : Tokens.motionBase,
          curve: Curves.decelerate,
          child: Icon(
            Icons.chevron_right_rounded,
            size: widget.size,
            color: widget.expanded ? widget.accent : context.tones.dim,
          ),
        ),
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter(this.wave, this.color) : super(repaint: wave);

  final Animation<double> wave;
  final Color color;

  /// It reaches a little past the chevron and takes no room in the layout.
  @override
  void paint(Canvas canvas, Size size) => paintWave(
    canvas,
    size.center(Offset.zero),
    size.shortestSide * .3,
    size.shortestSide * 1.3,
    wave.value,
    PressWave.colorOf(color),
  );

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.wave != wave || old.color != color;
}

/// Rows in it don't light up under a finger. For those that open in place,
/// where the [ExpandChevron] answers. The keyboard's focus still shows.
class QuietPress extends StatelessWidget {
  const QuietPress({super.key, required this.child});

  final Widget child;

  /// One quiet theme for each theme, not one for each row.
  static final _quiet = Expando<ThemeData>();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Theme(
      data: _quiet[theme] ??= theme.copyWith(
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
      ),
      child: child,
    );
  }
}

/// A row that opens inline onto its children: icon, title, subtitle,
/// trailing widgets and the turning chevron. The Library's artist, album,
/// genre and playlist rows, shared since 5.2 R4 so Search's albums,
/// folders and artists open the same way (U7).
class ExpandableTile extends StatelessWidget {
  const ExpandableTile({
    super.key,
    required this.icon,
    this.leading,
    required this.accent,
    required this.indent,
    required this.title,
    this.titleLines = 1,
    required this.subtitle,
    this.tag,
    required this.expanded,
    this.trailing = const [],
    required this.onTap,
    this.onLongPress,
    this.look = RowLook.library,
  });

  final IconData icon;
  final Widget? leading;
  final Color accent;
  final double indent;
  final String title;
  final int titleLines;
  final String subtitle;

  /// A small mark before the subtitle, which then takes one line.
  final Widget? tag;
  final bool expanded;

  final List<Widget> trailing;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final RowLook look;

  @override
  Widget build(BuildContext context) {
    final isSearch = look == RowLook.search;
    final theme = Theme.of(context);
    return QuietPress(
      child: ListTile(
        contentPadding: EdgeInsets.only(
          left: (isSearch ? (expanded ? 12.0 : 0.0) : 16.0) + indent,
          right: isSearch ? (expanded ? 8.0 : 0.0) : 12.0,
        ),
        horizontalTitleGap: isSearch ? 12 : null,
        // Neutral at rest, the category colour once open: a long list stays
        // calm and the open branch stands out.
        leading:
            leading ??
            AnimatedSwitcher(
              duration: Tokens.motionFast,
              child: Icon(
                icon,
                key: ValueKey(expanded),
                color: expanded ? accent : context.tones.dim,
              ),
            ),
        title: Text(
          title,
          maxLines: titleLines,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: context.tones.text,
            fontSize: isSearch ? 16 : 14,
            fontWeight: FontWeight.w600,
          ),
        ),
        subtitle: TaggedLine(
          tag: tag,
          line: Text(
            subtitle,
            maxLines: tag == null ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.tones.dim,
              fontSize: isSearch ? 13 : 12,
            ),
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Buttons of their own, which do light up.
            for (final own in trailing) Theme(data: theme, child: own),
            ExpandChevron(expanded: expanded, accent: accent),
          ],
        ),
        onTap: onTap,
        onLongPress: onLongPress,
      ),
    );
  }
}
