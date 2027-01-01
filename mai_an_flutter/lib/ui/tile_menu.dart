import 'package:flutter/material.dart';

import 'choice_menu.dart' show ChoiceEntry;
import 'frost.dart';
import 'tokens.dart';

/// Choices side by side in a [showTileMenu], under [title] when it has one.
/// [compact]: the icon beside the words instead of over them.
class TileGroup {
  const TileGroup(this.tiles, {this.title, this.note, this.compact = false})
    : child = null;

  /// One thing in place of tiles; what it does, it does with the menu open.
  const TileGroup.of(Widget this.child, {this.title, this.note})
    : tiles = const [],
      compact = false;

  final List<ChoiceEntry> tiles;
  final Widget? child;
  final String? title;

  /// A line under the tiles.
  final String? note;
  final bool compact;
}

/// The player's menus (5.3): a low sheet with its choices side by side, each
/// an icon with a name and a few words, the one in use framed and ticked. A
/// tap picks it, and it runs after the sheet has closed. A greyed one says
/// why under the tiles when it is tapped.
///
/// [title] is what plays, [liveTitle] the same as it changes; [detail] the line under it. [liveText], asked
/// again whenever [live] changes, takes its place while it has something to
/// say.
Future<void> showTileMenu(
  BuildContext context, {
  required String title,
  required List<TileGroup> groups,
  String? detail,
  Listenable? live,
  String? Function()? liveText,
  String? Function()? liveTitle,
}) async {
  final picked = await showFrostedSheet<VoidCallback>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(0, 0, 0, Tokens.s16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: _edge),
              child: ListenableBuilder(
                listenable: live ?? const AlwaysStoppedAnimation(0),
                builder: (_, _) => Text(
                  liveTitle?.call() ?? title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: sheet.tones.text,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            ListenableBuilder(
              listenable: live ?? const AlwaysStoppedAnimation(0),
              builder: (_, _) => _Line(liveText?.call() ?? detail),
            ),
            for (final g in groups) _Group(g),
          ],
        ),
      ),
    ),
  );
  picked?.call();
}

const _edge = Tokens.s16 + Tokens.s4;

/// A small quiet line that makes room for itself.
class _Line extends StatelessWidget {
  const _Line(this.text, {this.top = 1});

  final String? text;
  final double top;

  @override
  Widget build(BuildContext context) => AnimatedSize(
    duration: Tokens.motionBase,
    curve: Tokens.curveIn,
    alignment: Alignment.topLeft,
    child: text == null || text!.isEmpty
        ? const SizedBox(width: double.infinity)
        : Padding(
            padding: EdgeInsets.fromLTRB(_edge, top, _edge, 0),
            child: Text(
              text!,
              style: TextStyle(color: context.tones.dim, fontSize: 12),
            ),
          ),
  );
}

class _Group extends StatefulWidget {
  const _Group(this.group);

  final TileGroup group;

  @override
  State<_Group> createState() => _GroupState();
}

class _GroupState extends State<_Group> {
  /// Why the greyed tile tapped last can't be picked.
  String? _why;

  static const _gap = Tokens.s8;

  @override
  Widget build(BuildContext context) {
    final g = widget.group, n = g.tiles.length;
    if (g.child case final child?) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Line(g.title, top: Tokens.s16),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Tokens.s16,
              Tokens.s12,
              Tokens.s16,
              0,
            ),
            child: child,
          ),
          _Line(g.note, top: Tokens.s8),
        ],
      );
    }
    if (n == 0) return _Line(g.note, top: Tokens.s12);
    // Bigger type gets wider tiles; what doesn't fit is scrolled to.
    final scale = (MediaQuery.textScalerOf(context).scale(12) / 12).clamp(
      1.0,
      2.0,
    );
    final least = (g.compact ? 118.0 : 78.0) * scale;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Line(g.title, top: Tokens.s16),
        const SizedBox(height: Tokens.s8),
        LayoutBuilder(
          builder: (context, box) {
            final room = box.maxWidth - 2 * Tokens.s16 - _gap * (n - 1);
            final width = room / n > least ? room / n : least;
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: Tokens.s16),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (i, e) in g.tiles.indexed) ...[
                      if (i > 0) const SizedBox(width: _gap),
                      SizedBox(
                        width: width,
                        child: _Tile(
                          e,
                          compact: g.compact,
                          onTap: e.chosen
                              ? () => Navigator.pop(context)
                              : e.enabled
                              ? () => Navigator.pop(context, e.onChoose)
                              : e.why == null
                              ? null
                              : () => setState(() => _why = e.why),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
        _Line(_why ?? g.note, top: Tokens.s8),
      ],
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile(this.entry, {required this.compact, this.onTap});

  final ChoiceEntry entry;
  final bool compact;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final e = entry, tones = context.tones;
    final accent = Theme.of(context).colorScheme.primary;
    final on = e.chosen, off = !on && !e.enabled;
    final shape = BorderRadius.circular(Tokens.radiusCard);
    final icon = Icon(
      e.icon,
      size: compact ? 22 : 26,
      color: on
          ? accent
          : off
          ? tones.dim
          : tones.text.withValues(alpha: .82),
    );
    final words = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: compact
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        Text(
          e.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: off ? tones.dim : tones.text,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (e.why ?? e.detail case final String line)
          Text(
            // Over a narrow tile's two lines; "112 MB" is never broken.
            compact
                ? line
                      .split(' · ')
                      .map((s) => s.replaceAll(' ', '\u00a0'))
                      .join(' · ')
                : line.replaceFirst(' · ', '\n'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: compact ? TextAlign.start : TextAlign.center,
            style: TextStyle(color: tones.dim, fontSize: 11, height: 1.25),
          ),
      ],
    );
    return Semantics(
      button: true,
      selected: on,
      enabled: on || e.enabled,
      label: [e.title, ?e.detail, ?e.why].join(', '),
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: on
            ? accent.withValues(alpha: .14)
            : tones.text.withValues(alpha: off ? .03 : .07),
        shape: RoundedRectangleBorder(
          borderRadius: shape,
          side: BorderSide(color: on ? accent : Colors.transparent, width: 1.5),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Padding(
                padding: compact
                    ? const EdgeInsets.symmetric(horizontal: 12, vertical: 9)
                    : const EdgeInsets.fromLTRB(6, 11, 6, 10),
                child: compact
                    ? Row(
                        children: [
                          icon,
                          const SizedBox(width: 10),
                          Expanded(child: words),
                        ],
                      )
                    : Column(
                        children: [icon, const SizedBox(height: 6), words],
                      ),
              ),
              if (on)
                Positioned(
                  top: 6,
                  right: 6,
                  child: Icon(
                    Icons.check_circle_rounded,
                    size: 14,
                    color: accent,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
