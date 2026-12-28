import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../core/haptics.dart';
import 'size_reporter.dart';
import 'tokens.dart';

/// The top inset occupied by the enclosing [PageHeader] (status bar + title
/// row + large title + any `bottom` rows), measured with the large title
/// fully shown. Scrollables under a header pad their top by
/// [HeaderInsets.topOf] so content starts below the chrome but can still
/// scroll behind it. While the large title collapses the header gets
/// shorter by exactly the distance scrolled, so content and chrome move
/// together; [HeaderInsets.collapseOf] tells how far it has collapsed, for
/// overlays pinned under the header.
class HeaderInsets extends InheritedWidget {
  const HeaderInsets({
    super.key,
    required this.top,
    this.collapse,
    required super.child,
  });

  final double top;

  /// How many pixels the large title has collapsed by (0 when it is fully
  /// shown or the header has none).
  final ValueListenable<double>? collapse;

  static double topOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HeaderInsets>()?.top ??
      MediaQuery.paddingOf(context).top;

  static const ValueListenable<double> _none = _Zero();

  static ValueListenable<double> collapseOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HeaderInsets>()?.collapse ??
      _none;

  @override
  bool updateShouldNotify(HeaderInsets old) =>
      old.top != top || old.collapse != collapse;
}

class _Zero implements ValueListenable<double> {
  const _Zero();
  @override
  double get value => 0;
  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}
}

/// The one top bar used by every page (Hub, Search, Library, Settings and
/// pushed pages).
///
/// Always floats over [child] behind [Tokens.headerScrim]. It has a
/// top row (leading, title, trailing [actions]), then optional stacked
/// [bottom] rows (search bar, view pills, banners). On a tall enough screen
/// the title is large (5.3 hub polish L1) and sits in the same row as the
/// actions, centred on them (5.3 fixes P10): the row is a little taller
/// while it shows, and as the page scrolls the title shrinks in place to
/// the compact size and the row to [titleRowHeight]. Tapping either title scrolls the page back to the top. The header
/// measures itself and publishes its height through [HeaderInsets], so
/// screens never hard-code chrome heights.
class PageHeader extends StatefulWidget {
  const PageHeader({
    super.key,
    required this.title,
    this.leading,
    this.titleLeading,
    this.caption,
    this.captionBelow = false,
    this.actions = const [],
    this.bottom = const [],
    this.largeTitle = true,
    this.onTitleTap,
    required this.child,
  });

  /// Height of the top row with the compact title (excluding status bar
  /// and [bottom]); taller while a large title shows.
  static const titleRowHeight = 52.0;

  /// Large title type size, and the screen height below which (a phone in
  /// landscape, a short window) the large title is never shown.
  static const largeTitleSize = 34.0;
  static const largeTitleMinScreen = 600.0;

  /// Text scale is capped here so the bar keeps its shape at large font
  /// settings (the large title is big already).
  static const maxTextScale = 1.3;

  /// The large title, for tests.
  @visibleForTesting
  static const largeTitleKey = ValueKey('page-header-large-title');

  final String title;

  /// Before the title in the top row; a [HeaderBackButton] on pushed pages.
  final Widget? leading;

  /// Right before the title text (an avatar in a chat).
  final Widget? titleLeading;

  /// Short secondary text: on the title's baseline in the compact title, or
  /// under the large title.
  final String? caption;
  final bool captionBelow;

  /// Trailing controls; use [HeaderAction] (or [HeaderAction.style] for
  /// other buttons) so sizes and spacing match across tabs. Settings last.
  final List<Widget> actions;

  /// Rows stacked under the title, inside one [BackdropGroup] so grouped
  /// glass surfaces share a single blur pass.
  final List<Widget> bottom;

  /// Show the large, collapsing title. Pages whose list starts at the
  /// bottom (chats) turn it off.
  final bool largeTitle;

  /// Replaces the default tap on the title (scroll the page to the top).
  final VoidCallback? onTitleTap;

  /// The page content. Read [HeaderInsets.topOf] for its top padding.
  final Widget child;

  @override
  State<PageHeader> createState() => _PageHeaderState();
}

class _PageHeaderState extends State<PageHeader>
    with SingleTickerProviderStateMixin {
  /// Header height with the large title fully shown.
  double? _expanded;

  /// Pixels the header was shorter by in the last build, so a measured
  /// height can be turned back into [_expanded].
  double _builtCollapse = 0;

  /// How far the page has scrolled into the collapse, 0 to [_travel].
  double _scrolled = 0;

  /// Pixels the header is shorter by: published for overlays under it.
  final _collapse = ValueNotifier<double>(0);

  /// The vertical scroll position seen last, for tap-to-top.
  ScrollPosition? _position;

  /// Plays when the page comes back on screen (a tab switch, a route popped
  /// back to): the title fades and slides in.
  late final AnimationController _entrance = AnimationController(
    vsync: this,
    duration: Tokens.motionSlow,
    value: 1,
  );
  bool? _tickerOn;

  /// It went off screen under another page, not with a change of tab.
  bool _covered = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final on = TickerMode.valuesOf(context).enabled;
    final was = _tickerOn;
    _tickerOn = on;
    final route = ModalRoute.of(context);
    if (!on && was == true) _covered = !(route?.isCurrent ?? true);
    // A page the full player shrinks away from never moved.
    final stood = _covered && (route?.secondaryAnimation?.value ?? 0) == 0;
    if (was == false &&
        on &&
        !stood &&
        !MediaQuery.disableAnimationsOf(context)) {
      unawaited(_entrance.forward(from: 0));
    }
  }

  @override
  void dispose() {
    _entrance.dispose();
    _collapse.dispose();
    super.dispose();
  }

  bool _showsLarge(BuildContext context) =>
      widget.largeTitle &&
      MediaQuery.sizeOf(context).height >= PageHeader.largeTitleMinScreen;

  double _scale(BuildContext context) => MediaQuery.textScalerOf(context)
      .clamp(maxScaleFactor: PageHeader.maxTextScale)
      .scale(1)
      .clamp(1.0, PageHeader.maxTextScale);

  /// How much taller the top row is with the large title fully shown.
  double _extra(BuildContext context) {
    if (!_showsLarge(context)) return 0;
    final s = _scale(context);
    final want = (widget.caption != null ? 72.0 : 58.0) * s;
    return math.max(0, want - PageHeader.titleRowHeight);
  }

  /// The scroll it takes to shrink the large title to the compact one.
  double _travel(BuildContext context) =>
      _showsLarge(context) ? 48 * _scale(context) : 0;

  void _onSize(Size size) {
    final expanded = size.height + _builtCollapse;
    if (_expanded == null || (expanded - _expanded!).abs() > 0.5) {
      setState(() => _expanded = expanded);
    }
  }

  bool _onScroll(ScrollNotification n) {
    final m = n.metrics;
    if (m.axis != Axis.vertical || m.axisDirection != AxisDirection.down) {
      return false;
    }
    final ctx = n.context;
    if (ctx != null) _position = Scrollable.maybeOf(ctx)?.position;
    _setCollapse(m.pixels - m.minScrollExtent);
    return false;
  }

  bool _onMetrics(ScrollMetricsNotification n) {
    final m = n.metrics;
    if (m.axis != Axis.vertical || m.axisDirection != AxisDirection.down) {
      return false;
    }
    _position = Scrollable.maybeOf(n.context)?.position;
    _setCollapse(m.pixels - m.minScrollExtent);
    return false;
  }

  void _setCollapse(double scrolled) {
    final travel = _travel(context);
    final c = travel == 0 ? 0.0 : scrolled.clamp(0.0, travel);
    if (c == _scrolled) return;
    // Sub-pixel steps mid-way aren't worth a frame; the ends always land.
    if ((c - _scrolled).abs() < 0.25 && c != 0 && c != travel) return;
    _scrolled = c;
    _collapse.value = travel == 0 ? 0 : _extra(context) * c / travel;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      // Reported during layout (a list correcting its offset).
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  void _titleTap() {
    if (widget.onTitleTap case final tap?) {
      tap();
      return;
    }
    final p = _position;
    if (p == null || !p.hasPixels || p.pixels <= p.minScrollExtent) return;
    unawaited(Haptics.current?.trigger('select'));
    final noMotion = MediaQuery.disableAnimationsOf(context);
    if (noMotion) {
      p.jumpTo(p.minScrollExtent);
    } else {
      // Far down a long list, jump most of the way first so the ride up
      // stays short.
      final far = p.viewportDimension * 3;
      if (p.pixels - p.minScrollExtent > far) {
        p.jumpTo(p.minScrollExtent + far);
      }
      unawaited(
        p.animateTo(
          p.minScrollExtent,
          duration: Tokens.motionSlow,
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final hPad = Tokens.pagePad(context);
    final safeTop = MediaQuery.paddingOf(context).top;
    final large = _showsLarge(context);
    final extra = _extra(context);
    final travel = _travel(context);
    final t = travel == 0 ? 1.0 : math.min(_scrolled, travel) / travel;
    final shrink = extra * t;
    _builtCollapse = shrink;
    final top =
        _expanded ??
        safeTop + PageHeader.titleRowHeight + extra + kPageHeaderGap;
    final rowHeight = PageHeader.titleRowHeight + extra - shrink;

    // The large title shrinks towards the compact size as the page scrolls,
    // then hands over to the compact title (same place, same row).
    final smallOpacity = !large
        ? 1.0
        : Curves.easeOut.transform(((t - 0.6) / 0.4).clamp(0.0, 1.0));
    final largeOpacity = !large ? 0.0 : (1 - (t - 0.5) / 0.5).clamp(0.0, 1.0);
    final largeScale = 1 - (1 - 20 / PageHeader.largeTitleSize) * t;

    Widget entrance(Widget child) => AnimatedBuilder(
      animation: _entrance,
      builder: (context, c) {
        final v = Tokens.curveIn.transform(_entrance.value);
        return Opacity(
          opacity: v,
          child: Transform.translate(offset: Offset(12 * (1 - v), 0), child: c),
        );
      },
      child: child,
    );

    final small = smallOpacity <= 0
        ? const SizedBox.shrink()
        : ExcludeSemantics(
            excluding: smallOpacity < 0.5,
            child: Opacity(
              opacity: smallOpacity,
              child: IgnorePointer(
                ignoring: smallOpacity < 0.5,
                child: _Tappable(
                  onTap: _titleTap,
                  child: _Title(
                    title: widget.title,
                    titleLeading: widget.titleLeading,
                    caption: widget.caption,
                    below: widget.captionBelow,
                    compact: large,
                  ),
                ),
              ),
            ),
          );

    final big = !large || largeOpacity <= 0
        ? null
        : KeyedSubtree(
            key: PageHeader.largeTitleKey,
            child: OverflowBox(
              alignment: AlignmentDirectional.centerStart,
              minHeight: 0,
              maxHeight: PageHeader.titleRowHeight + extra,
              child: ExcludeSemantics(
                excluding: largeOpacity < 0.5,
                child: IgnorePointer(
                  ignoring: largeOpacity < 0.5,
                  child: Opacity(
                    opacity: largeOpacity,
                    child: Transform.scale(
                      scale: largeScale,
                      alignment: AlignmentDirectional.centerStart,
                      child: _Tappable(
                        onTap: _titleTap,
                        child: _LargeTitle(
                          title: widget.title,
                          titleLeading: widget.titleLeading,
                          caption: widget.caption,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

    return NotificationListener<ScrollMetricsNotification>(
      onNotification: _onMetrics,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: Stack(
          fit: StackFit.expand,
          children: [
            HeaderInsets(
              top: top,
              collapse: large ? _collapse : null,
              child: widget.child,
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SizeReporter(
                onSize: _onSize,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: context.tones.headerScrim,
                  ),
                  child: MediaQuery.withClampedTextScaling(
                    maxScaleFactor: PageHeader.maxTextScale,
                    child: Padding(
                      padding: EdgeInsets.only(top: safeTop),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            height: rowHeight,
                            child: Padding(
                              // 44px targets with 22px icons: an 11px inner
                              // inset, so the last icon's edge lines up with
                              // the gutter.
                              padding: EdgeInsets.fromLTRB(
                                widget.leading == null ? hPad : hPad - 11,
                                0,
                                hPad - 11,
                                0,
                              ),
                              child: Row(
                                children: [
                                  ?widget.leading,
                                  Expanded(
                                    child: entrance(
                                      Stack(
                                        alignment:
                                            AlignmentDirectional.centerStart,
                                        children: [?big, small],
                                      ),
                                    ),
                                  ),
                                  ...widget.actions,
                                ],
                              ),
                            ),
                          ),
                          if (widget.bottom.isNotEmpty)
                            BackdropGroup(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: widget.bottom,
                              ),
                            ),
                          const SizedBox(height: kPageHeaderGap),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Space under the last header row before the scrim fades out.
const kPageHeaderGap = 4.0;

/// A title that scrolls the page to the top when tapped.
class _Tappable extends StatelessWidget {
  const _Tappable({required this.onTap, required this.child});
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    onTapHint: 'Scroll to top',
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Theme.of(context).platform == TargetPlatform.iOS
          ? ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                heightFactor: 1,
                child: child,
              ),
            )
          : child,
    ),
  );
}

/// Swaps title text with a short cross-fade (a playlist's name becoming
/// "3 selected", a sub-page's title).
class _SwapText extends StatelessWidget {
  const _SwapText(this.text, {required this.style, this.lines = 1});
  final String text;
  final TextStyle style;
  final int lines;

  @override
  Widget build(BuildContext context) {
    final noMotion = MediaQuery.disableAnimationsOf(context);
    return AnimatedSwitcher(
      duration: noMotion ? Duration.zero : Tokens.motionFast,
      switchInCurve: Tokens.curveIn,
      switchOutCurve: Tokens.curveOut,
      layoutBuilder: (current, previous) => Stack(
        alignment: AlignmentDirectional.centerStart,
        children: [...previous, ?current],
      ),
      child: Text(
        text,
        key: ValueKey(text),
        maxLines: lines,
        softWrap: lines > 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
    );
  }
}

/// The large title: as big as [PageHeader.largeTitleSize], shrinking to fit
/// a long title on one line instead of cutting it off, or on two when one
/// would make it small print; the caption under it.
class _LargeTitle extends StatelessWidget {
  const _LargeTitle({required this.title, this.titleLeading, this.caption});
  final String title;
  final Widget? titleLeading;
  final String? caption;

  /// The type size of a title on two lines: both fit the row.
  static const _twoLineSize = 20.0;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      color: context.tones.text,
      fontSize: PageHeader.largeTitleSize,
      fontWeight: FontWeight.w800,
      letterSpacing: -0.9,
      height: 1.15,
    );
    final heading = LayoutBuilder(
      builder: (context, room) {
        final line = TextPainter(
          text: TextSpan(
            text: title,
            style: DefaultTextStyle.of(context).style.merge(style),
          ),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout();
        final width = line.width;
        line.dispose();
        if (width * _twoLineSize / PageHeader.largeTitleSize > room.maxWidth) {
          return _SwapText(
            title,
            lines: 2,
            style: style.copyWith(fontSize: _twoLineSize, letterSpacing: -0.3),
          );
        }
        return FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: _SwapText(title, style: style),
        );
      },
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (titleLeading case final l?) ...[l, const SizedBox(width: 10)],
            Expanded(child: heading),
          ],
        ),
        if (caption case final c?)
          Text(
            c,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.tones.dim,
              fontSize: 13,
              fontWeight: FontWeight.w500,
            ),
          ),
      ],
    );
  }
}

class _Title extends StatelessWidget {
  const _Title({
    required this.title,
    this.titleLeading,
    this.caption,
    required this.below,
    required this.compact,
  });
  final bool below;
  final String title;
  final Widget? titleLeading;
  final String? caption;

  /// The collapsed form of a large title: a little smaller.
  final bool compact;

  /// A long title shrinks to this size at most, then is cut short.
  static const _smallest = 14.0;

  @override
  Widget build(BuildContext context) {
    final size = compact ? 20.0 : 24.0;
    final heading = LayoutBuilder(
      builder: (context, room) => FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: room.maxWidth * size / _smallest,
          ),
          child: _SwapText(
            title,
            style: TextStyle(
              color: context.tones.text,
              fontSize: size,
              fontWeight: compact ? FontWeight.w700 : FontWeight.w800,
              letterSpacing: compact ? -0.2 : -0.4,
            ),
          ),
        ),
      ),
    );
    final detail = caption == null
        ? null
        : Text(
            caption!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.tones.dim,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          );
    final Widget text;
    if (below && detail != null) {
      text = FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [heading, detail],
        ),
      );
    } else {
      text = Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Flexible(flex: 3, child: heading),
          if (detail != null) ...[
            const SizedBox(width: 8),
            Flexible(flex: 2, child: detail),
          ],
        ],
      );
    }
    if (titleLeading case final l?) {
      return Row(
        children: [
          l,
          const SizedBox(width: 10),
          Expanded(child: text),
        ],
      );
    }
    return text;
  }
}

/// A [PageHeader] action: 22px icon in a 44px target, dim unless [accent].
class HeaderAction extends StatelessWidget {
  const HeaderAction({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.accent = false,
    this.color,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  /// Tint with the theme accent (an active toggle or the screen's primary
  /// action).
  final bool accent;

  /// Explicit colour; overrides [accent].
  final Color? color;

  static const iconSize = 22.0;

  /// Button style for non-[IconButton] actions (e.g. an `AnchoredMenuButton`).
  static final style = IconButton.styleFrom(
    fixedSize: const Size.square(44),
    minimumSize: const Size.square(44),
    padding: EdgeInsets.zero,
  );

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: Icon(icon, size: iconSize),
      color:
          color ??
          (accent ? Theme.of(context).colorScheme.primary : context.tones.dim),
      tooltip: tooltip,
      style: style,
      onPressed: onPressed,
    );
  }
}

/// The [PageHeader.leading] back chevron for pushed pages, in the accent.
class HeaderBackButton extends StatelessWidget {
  const HeaderBackButton({super.key, required this.onPressed});
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
    color: Theme.of(context).colorScheme.primary,
    tooltip: 'Back',
    style: HeaderAction.style,
    onPressed: onPressed,
  );
}
