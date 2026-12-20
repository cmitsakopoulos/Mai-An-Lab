import 'dart:async';

import 'package:flutter/material.dart';

import '../ui/tokens.dart';

/// One line of the Hub's activity card (5.3 fixes round 5): a friend's
/// request, listening along, or what a friend is playing.
class HubActivity {
  const HubActivity({
    required this.id,
    required this.avatar,
    required this.title,
    this.subtitle,
    this.mark,
    this.actions = const [],
  });

  /// Stable across rebuilds, so the card keeps its place in the rotation.
  final String id;
  final Widget avatar;
  final String title;
  final String? subtitle;

  /// Before the subtitle (the song): whether it's in this library
  /// ([LibraryDisk]).
  final Widget? mark;

  /// Compact buttons at the end (Accept, Listen along, Leave…).
  final List<Widget> actions;
}

/// The friends' activity on top of the Hub: one compact card, full width,
/// showing one line at a time and rolling to the next every few seconds
/// (swipe to move on). Tapping it opens Friends. Hidden when there's
/// nothing to show.
class HubActivityCard extends StatefulWidget {
  const HubActivityCard({super.key, required this.items, this.onTap});
  final List<HubActivity> items;
  final VoidCallback? onTap;

  /// How long each line stays.
  static const dwell = Duration(seconds: 5);

  @override
  State<HubActivityCard> createState() => _HubActivityCardState();
}

class _HubActivityCardState extends State<HubActivityCard> {
  int _at = 0;
  String? _id;
  Timer? _timer;

  /// +1 slides the next line up from below; -1 brings the last one back
  /// from above.
  int _dir = 1;

  @override
  void initState() {
    super.initState();
    _restart();
  }

  @override
  void didUpdateWidget(HubActivityCard old) {
    super.didUpdateWidget(old);
    // Stay on the same line when the list changes around it.
    final i = widget.items.indexWhere((x) => x.id == _id);
    _at = i >= 0
        ? i
        : _at.clamp(0, widget.items.isEmpty ? 0 : widget.items.length - 1);
    _restart();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _restart() {
    _timer?.cancel();
    _timer = widget.items.length < 2
        ? null
        : Timer.periodic(HubActivityCard.dwell, (_) => _step(1));
  }

  void _step(int d) {
    final n = widget.items.length;
    if (n < 2 || !mounted) return;
    setState(() {
      _dir = d;
      _at = (_at + d) % n;
      if (_at < 0) _at += n;
    });
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    if (items.isEmpty) return const SizedBox.shrink();
    final item = items[_at.clamp(0, items.length - 1)];
    _id = item.id;
    final hPad = Tokens.pagePad(context);
    final noMotion = MediaQuery.disableAnimationsOf(context);
    final dir = _dir.toDouble();
    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 4),
      child: Material(
        color: context.tones.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Tokens.radiusCard),
          side: BorderSide(color: context.tones.edge, width: Tokens.edgeWidth),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: widget.onTap,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragEnd: (d) {
              final v = d.primaryVelocity ?? 0;
              if (v.abs() > 200) {
                _step(v < 0 ? 1 : -1);
                _restart();
              }
            },
            child: SizedBox(
              height: 64,
              child: Row(
                children: [
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: noMotion ? Duration.zero : Tokens.motionSlow,
                      switchInCurve: Tokens.curveIn,
                      switchOutCurve: Tokens.curveOut,
                      transitionBuilder: (child, a) {
                        final incoming = child.key == ValueKey(item.id);
                        final from = Offset(0, (incoming ? 0.6 : -0.6) * dir);
                        return ClipRect(
                          child: SlideTransition(
                            position: Tween(
                              begin: from,
                              end: Offset.zero,
                            ).animate(a),
                            child: FadeTransition(opacity: a, child: child),
                          ),
                        );
                      },
                      layoutBuilder: (current, previous) => Stack(
                        alignment: Alignment.centerLeft,
                        children: [...previous, ?current],
                      ),
                      child: _Line(key: ValueKey(item.id), item: item),
                    ),
                  ),
                  if (items.length > 1)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: _Dots(n: items.length, at: _at),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({super.key, required this.item});
  final HubActivity item;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 0, 6, 0),
    child: Row(
      children: [
        item.avatar,
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.tones.text,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (item.subtitle case final s? when s.isNotEmpty)
                Row(
                  children: [
                    if (item.mark case final m?) ...[
                      m,
                      const SizedBox(width: 5),
                    ],
                    Flexible(
                      child: Text(
                        s,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.tones.dim,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
        for (final a in item.actions) ...[const SizedBox(width: 4), a],
      ],
    ),
  );
}

/// Where the card is in its rotation: a short column of dots.
class _Dots extends StatelessWidget {
  const _Dots({required this.n, required this.at});
  final int n;
  final int at;

  @override
  Widget build(BuildContext context) {
    final shown = n.clamp(0, 5);
    final pos = n <= 5 ? at : (at * (shown - 1) / (n - 1)).round();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < shown; i++)
          AnimatedContainer(
            duration: Tokens.motionBase,
            margin: const EdgeInsets.symmetric(vertical: 2),
            width: 4,
            height: i == pos ? 12 : 4,
            decoration: BoxDecoration(
              color: i == pos ? context.tones.text : context.tones.textTertiary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
      ],
    );
  }
}

/// A compact button for the activity card.
class HubActivityButton extends StatelessWidget {
  const HubActivityButton(
    this.label, {
    super.key,
    required this.onPressed,
    this.filled = false,
  });
  final String label;
  final VoidCallback? onPressed;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final style = ButtonStyle(
      visualDensity: VisualDensity.compact,
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 12),
      ),
      minimumSize: const WidgetStatePropertyAll(Size(0, 34)),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: const WidgetStatePropertyAll(
        TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      ),
    );
    return filled
        ? FilledButton(onPressed: onPressed, style: style, child: Text(label))
        : TextButton(onPressed: onPressed, style: style, child: Text(label));
  }
}

/// Whether a song is in this library: a floppy disk, filled green with a
/// check when it is, an outline in red with a slash when it isn't. Shape
/// and colour both differ, so it reads without colour too.
class LibraryDisk extends StatelessWidget {
  const LibraryDisk({super.key, required this.have, this.size = 16});
  final bool have;
  final double size;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: have ? 'In your library' : 'Not in your library',
    excludeFromSemantics: true,
    child: Semantics(
      label: have ? 'In your library' : 'Not in your library',
      child: CustomPaint(
        size: Size.square(size),
        painter: _DiskPainter(
          have: have,
          surface: context.tones.surface,
          color: have
              ? context.tones.ink(Tokens.accentGreen)
              : context.tones.ink(Tokens.accentRed),
        ),
      ),
    ),
  );
}

class _DiskPainter extends CustomPainter {
  _DiskPainter({
    required this.surface,
    required this.have,
    required this.color,
  });
  final bool have;
  final Color color, surface;

  @override
  void paint(Canvas canvas, Size size) {
    final u = size.width / 16;
    final stroke = 1.4 * u;
    // The body: a square with the top-right corner cut off.
    final body = Path()
      ..moveTo(2 * u, 2.6 * u)
      ..quadraticBezierTo(2 * u, 1.5 * u, 3.1 * u, 1.5 * u)
      ..lineTo(11.2 * u, 1.5 * u)
      ..lineTo(14.5 * u, 4.8 * u)
      ..lineTo(14.5 * u, 13.4 * u)
      ..quadraticBezierTo(14.5 * u, 14.5 * u, 13.4 * u, 14.5 * u)
      ..lineTo(3.1 * u, 14.5 * u)
      ..quadraticBezierTo(2 * u, 14.5 * u, 2 * u, 13.4 * u)
      ..close();
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    final shutter = Rect.fromLTWH(4.8 * u, 1.5 * u, 5.4 * u, 3.6 * u);
    final label = RRect.fromRectAndRadius(
      Rect.fromLTWH(4.4 * u, 8.6 * u, 7.6 * u, 5.9 * u),
      Radius.circular(0.8 * u),
    );
    if (have) {
      canvas.drawPath(body, Paint()..color = color);
      // Shutter and label cut out of the filled body.
      final hole = Paint()..color = surface;
      canvas.drawRect(shutter.deflate(0.2 * u), hole);
      canvas.drawRRect(label, hole);
      // A check on the label.
      final check = Path()
        ..moveTo(6.2 * u, 11.6 * u)
        ..lineTo(7.7 * u, 13 * u)
        ..lineTo(10.4 * u, 10.1 * u);
      canvas.drawPath(check, line..strokeWidth = 1.3 * u);
    } else {
      canvas.drawPath(body, line);
      canvas.drawRect(shutter, line);
      canvas.drawRRect(label, line);
      // A slash through it all.
      canvas.drawLine(
        Offset(1.2 * u, 15 * u),
        Offset(15 * u, 1.2 * u),
        Paint()
          ..color = surface
          ..strokeWidth = stroke * 2.6
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawLine(Offset(1.2 * u, 15 * u), Offset(15 * u, 1.2 * u), line);
    }
  }

  @override
  bool shouldRepaint(_DiskPainter old) =>
      old.surface != surface || old.have != have || old.color != color;
}

/// One of the Hub's tiles: an icon and a title, nothing more on screen
/// (5.3 fixes R6), plus a count or a status dot. [detail] is read out to
/// screen readers only. Comes in after [index] × 50 ms the first time it
/// shows, and gives a little when pressed.
class HubTile extends StatefulWidget {
  const HubTile({
    super.key,
    required this.icon,
    required this.title,
    required this.onTap,
    this.detail,
    this.tint,
    this.count = 0,
    this.dot,
    this.index = 0,
  });

  final IconData icon;
  final String title;
  final String? detail;
  final VoidCallback onTap;

  /// The icon's colour (the accent when null).
  final Color? tint;

  /// A badge with this number when above 0 (unread messages, requests).
  final int count;

  /// A status dot (linked, party on).
  final Color? dot;
  final int index;

  @override
  State<HubTile> createState() => _HubTileState();
}

class _HubTileState extends State<HubTile> {
  bool _shown = false;
  bool _down = false;

  @override
  void initState() {
    super.initState();
    Future<void>.delayed(Duration(milliseconds: 40 + 50 * widget.index), () {
      if (mounted) setState(() => _shown = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final noMotion = MediaQuery.disableAnimationsOf(context);
    final shown = _shown || noMotion;
    final tint = widget.tint ?? Theme.of(context).colorScheme.primary;
    final accent = Theme.of(context).colorScheme.primary;
    final tile = Material(
      color: context.tones.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
        side: BorderSide(color: context.tones.edge, width: Tokens.edgeWidth),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.onTap,
        onHighlightChanged: (v) => setState(() => _down = v),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 12, 14),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      tint.withValues(alpha: 0.26),
                      tint.withValues(alpha: 0.10),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(color: context.tones.tintEdge(tint)),
                ),
                child: Icon(widget.icon, color: tint, size: 24),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.tones.text,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (widget.count > 0)
                AnimatedScale(
                  scale: shown ? 1 : 0.4,
                  duration: noMotion ? Duration.zero : Tokens.motionSlow,
                  curve: Curves.easeOutBack,
                  child: Container(
                    constraints: const BoxConstraints(minWidth: 22),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: accent,
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Text(
                      widget.count > 99 ? '99+' : '${widget.count}',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Tokens.onAccent(accent),
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                )
              else if (widget.dot case final d?)
                Container(
                  margin: const EdgeInsets.only(left: 6, right: 4),
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(color: d, shape: BoxShape.circle),
                ),
            ],
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      excludeSemantics: true,
      onTap: widget.onTap,
      label: widget.count > 0
          ? '${widget.title}, ${widget.count} new'
          : widget.title,
      hint: widget.detail,
      child: AnimatedSlide(
        offset: shown ? Offset.zero : const Offset(0, 0.12),
        duration: noMotion ? Duration.zero : Tokens.motionSlow,
        curve: Tokens.curveIn,
        child: AnimatedOpacity(
          opacity: shown ? 1 : 0,
          duration: noMotion ? Duration.zero : Tokens.motionSlow,
          child: AnimatedScale(
            scale: _down ? 0.97 : 1,
            duration: Tokens.motionFast,
            child: tile,
          ),
        ),
      ),
    );
  }
}

/// Tiles two to a row, equal heights per row.
class HubTileGrid extends StatelessWidget {
  const HubTileGrid({super.key, required this.tiles});
  final List<Widget> tiles;

  @override
  Widget build(BuildContext context) {
    final hPad = Tokens.pagePad(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 0),
      child: Column(
        children: [
          for (var i = 0; i < tiles.length; i += 2)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 10),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: tiles[i]),
                    const SizedBox(width: 10),
                    Expanded(
                      child: i + 1 < tiles.length
                          ? tiles[i + 1]
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
