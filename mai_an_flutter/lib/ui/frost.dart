import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import 'tokens.dart';

/// Provides the user-configured glass opacity (`0.15` ultra-clear to `1.0`
/// solid / non-glass) to every [GlassSurface] and [showFrostedSheet] in the
/// tree. Placed above the Navigator so modal sheets pick it up too.
class GlassScope extends InheritedTheme {
  const GlassScope({super.key, required this.opacity, required super.child});

  final double opacity;

  static double opacityOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlassScope>()?.opacity ??
      Tokens.defaultGlassOpacity;

  @override
  bool updateShouldNotify(GlassScope old) => old.opacity != opacity;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      GlassScope(opacity: opacity, child: child);
}

/// Live insets occupied by the shell's floating bottom chrome (tab bar,
/// mini player, download pill). Scrollable tabs read [ShellInsets.bottomOf]
/// so content scrolls behind the floating glass pills while the last item
/// can still clear them.
class ShellInsets extends InheritedWidget {
  const ShellInsets({super.key, required this.bottom, required super.child});

  final double bottom;

  static double bottomOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellInsets>()?.bottom ?? 0;

  @override
  bool updateShouldNotify(ShellInsets old) => old.bottom != bottom;
}

/// Real Apple-style frosted glass surface for persistent floating chrome
/// (mini player, tab bar, floating Library controls, download pill, sheets).
///
/// Reads [GlassScope.opacityOf] unless [opacity] is passed explicitly.
/// At `opacity >= 0.99`, `BackdropFilter` is skipped automatically so "Solid"
/// mode pays zero GPU blur cost.
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.radius = Tokens.radiusPill,
    this.borderRadius,
    this.padding,
    this.margin,
    this.opacity,
    this.tintColor,
    this.borderColor,
    this.sigma,
    this.grouped = false,
    this.elevated = true,
  });

  final Widget child;
  final double radius;
  final BorderRadius? borderRadius;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;

  /// Optional override (used by the Appearance live preview).
  final double? opacity;
  final Color? tintColor;
  final Color? borderColor;

  /// Optional blur override. When null, blur scales smoothly with opacity:
  /// lighter/clearer at low opacity (~10), frosted in the middle (~22),
  /// tapering cleanly to 0 at solid (1.0).
  final double? sigma;
  final bool grouped;
  final bool elevated;

  /// Perceptual blur curve so the slider feels continuous from crystal-clear
  /// all the way to solid:
  /// - 0.00 (crystal clear): ~1.5px micro-refraction (content & colors read
  ///   almost completely sharp through the pill)
  /// - 0.46 (balanced): ~13px blur (classic frosted Apple glass)
  /// - 0.85 (smoked): ~22px blur (dense frosted)
  /// - 0.99+ (solid): 0px (BackdropFilter skipped)
  static double _effectiveSigma(double op) {
    if (op >= 0.99) return 0;
    final t =
        ((op - Tokens.minGlassOpacity) /
                (Tokens.maxGlassOpacity - Tokens.minGlassOpacity))
            .clamp(0.0, 1.0);
    return 1.5 + t * 24.5;
  }

  @override
  Widget build(BuildContext context) {
    final r = borderRadius ?? BorderRadius.circular(radius);
    final op = (opacity ?? GlassScope.opacityOf(context)).clamp(
      Tokens.minGlassOpacity,
      Tokens.maxGlassOpacity,
    );
    final isSolid = op >= 0.99;
    final tones = context.tones;
    final tint = tintColor ?? tones.surface;

    // Flat tint plus an opaque edge. A translucent white rim or a sheen
    // gradient picks up the colour of whatever is blurred behind and reads
    // as a glow; an opaque edge stays one clean line at every opacity.
    final inner = DecoratedBox(
      decoration: BoxDecoration(
        color: isSolid ? tint : tint.withValues(alpha: op),
        borderRadius: r,
        border: Border.all(
          color: tones.solidEdge(borderColor ?? tones.glassEdge),
          width: Tokens.edgeWidth,
        ),
      ),
      // Its own see-through Material: list tiles and ink splashes inside
      // paint on it, above the tint (Flutter 3.44 checks for this).
      child: Material(
        type: MaterialType.transparency,
        child: padding != null
            ? Padding(padding: padding!, child: child)
            : child,
      ),
    );

    final Widget body;
    if (isSolid) {
      body = ClipRRect(borderRadius: r, child: inner);
    } else {
      final blur = sigma ?? _effectiveSigma(op);
      final filter = ImageFilter.blur(sigmaX: blur, sigmaY: blur);
      body = ClipRRect(
        borderRadius: r,
        child: grouped
            ? BackdropFilter.grouped(filter: filter, child: inner)
            : BackdropFilter(filter: filter, child: inner),
      );
    }

    final surface = RepaintBoundary(
      child: elevated
          ? CustomPaint(painter: _OuterShadow(r), child: body)
          : body,
    );

    return margin != null ? Padding(padding: margin!, child: surface) : surface;
  }
}

/// The floating chrome's drop shadow, painted only outside the shape. A
/// plain BoxShadow also paints under the box, and a translucent pill then
/// blurs that dark patch into its own fill: a murky lower half and a dark
/// halo along the edge.
class _OuterShadow extends CustomPainter {
  const _OuterShadow(this.radius);

  final BorderRadius radius;

  static const _shadow = BoxShadow(
    blurRadius: 18,
    spreadRadius: -4,
    offset: Offset(0, 6),
    color: Color(0x59000000),
  );

  @override
  void paint(Canvas canvas, Size size) {
    final shape = radius.toRRect(Offset.zero & size);
    final reach = _shadow.blurRadius * 2 + _shadow.offset.distance;
    canvas
      ..save()
      ..clipPath(
        Path.combine(
          PathOperation.difference,
          Path()..addRect((Offset.zero & size).inflate(reach)),
          Path()..addRRect(shape),
        ),
      )
      ..drawRRect(
        shape.shift(_shadow.offset).inflate(_shadow.spreadRadius),
        _shadow.toPaint(),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_OuterShadow old) => old.radius != radius;
}

/// Clean elevated card decoration for surfaces inside scrolling lists
/// (no backdrop blur, zero extra GPU pass).
BoxDecoration cardDecoration({
  double radius = Tokens.radiusCard,
  Color color = Tokens.surface,
  Color border = Tokens.edge,
}) => BoxDecoration(
  color: color,
  borderRadius: BorderRadius.circular(radius),
  border: Border.all(color: Tokens.solidEdge(border), width: Tokens.edgeWidth),
);

/// An elevated card for scrollable content (Settings, Search, etc.);
/// tappable when [onTap] is given.
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.margin,
    this.radius = Tokens.radiusCard,
    this.flat,
    this.flatBorder,
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;
  final double radius;
  final Color? flat, flatBorder;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    Widget body = Padding(padding: padding, child: child);
    // Always a Material: ink from rows inside the card otherwise paints on
    // the page beneath the card's opaque fill and never shows.
    body = Material(
      type: MaterialType.transparency,
      child: onTap != null
          ? InkWell(borderRadius: r, onTap: onTap, child: body)
          : body,
    );
    return Container(
      margin: margin,
      decoration: cardDecoration(
        radius: radius,
        color: flat ?? context.tones.surface,
        border: flatBorder ?? context.tones.edge,
      ),
      child: onTap != null ? ClipRRect(borderRadius: r, child: body) : body,
    );
  }
}

/// A modal bottom sheet in the same frosted glass as the floating chrome
/// ([GlassSurface]: tint, solid edge and blur), so it follows the
/// Appearance glass opacity slider, solid at 100%.
Future<T?> showFrostedSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  bool useSafeArea = false,
  bool showDragHandle = false,
  bool dismissOnHandleTap = false,
  double minOpacity = 0.22,
  Color? backgroundColor,
  ShapeBorder? shape,
}) {
  final radius = switch (shape) {
    RoundedRectangleBorder(borderRadius: final BorderRadius b) => b,
    _ => const BorderRadius.vertical(top: Radius.circular(Tokens.radiusSheet)),
  };
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: isScrollControlled,
    // Flutter caps a sheet that isn't scroll-controlled at 9/16 of the
    // screen, which cut the last rows off long menus (a playlist song's
    // "Remove from this playlist"). Short sheets still size to their rows.
    scrollControlDisabledMaxHeightRatio: 0.9,
    useSafeArea: useSafeArea,
    backgroundColor: Colors.transparent,
    // Lighter than the default black54 so the glass reads as glass, not as
    // a grey panel over a blacked-out page.
    barrierColor: const Color(0x52000000),
    elevation: 0,
    builder: (ctx) => _GlassSheet(
      radius: radius,
      minOpacity: minOpacity,
      tint: backgroundColor ?? ctx.tones.surface,
      dragHandle: showDragHandle,
      dismissOnHandleTap: dismissOnHandleTap,
      child: builder(ctx),
    ),
  );
}

class _GlassSheet extends StatelessWidget {
  const _GlassSheet({
    required this.radius,
    required this.minOpacity,
    required this.tint,
    required this.dragHandle,
    required this.dismissOnHandleTap,
    required this.child,
  });

  /// A sheet is mostly text, so it never goes fully clear: below this the
  /// rows sit on barely-blurred artwork and stop being readable.
  final double minOpacity;

  final BorderRadius radius;
  final Color tint;
  final bool dragHandle;
  final bool dismissOnHandleTap;
  final Widget child;

  Widget _handle(BuildContext context) {
    final grip = Container(
      width: 36,
      height: 4,
      margin: const EdgeInsets.only(top: 10, bottom: 6),
      decoration: BoxDecoration(
        color: context.tones.textTertiary,
        borderRadius: BorderRadius.circular(2),
      ),
    );
    if (!dismissOnHandleTap) return grip;
    // Keep the whole strip outside the scrollable so the modal route
    // still owns vertical drags, even at the end of the list.
    return Semantics(
      button: true,
      label: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (ModalRoute.isCurrentOf(context) == true) {
            Navigator.of(context).pop();
          }
        },
        child: SizedBox(height: 44, child: Center(child: grip)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final op = GlassScope.opacityOf(context);
    // A light sheet also covers the route's dark dismissal barrier.
    final minimum = minOpacity.clamp(context.tones.isLight ? .82 : 0.0, 1.0);
    final body = SafeArea(
      top: false,
      child: dragHandle
          ? Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _handle(context),
                Flexible(child: child),
              ],
            )
          : child,
    );
    return GlassSurface(
      borderRadius: radius,
      tintColor: tint,
      opacity: op < minimum ? minimum : op,
      elevated: false,
      child: body,
    );
  }
}
