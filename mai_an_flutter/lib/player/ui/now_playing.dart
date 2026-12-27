import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../together/listening.dart' show ListeningLine;
import '../../ui/tokens.dart';
import '../player_controller.dart';
import 'art_backdrop.dart';
import 'art_hero.dart';
import 'artwork.dart';
import 'lyrics_panel.dart';
import 'player_controls.dart';
import 'player_menus.dart';
import 'player_route.dart';
import 'player_transport.dart';
import 'queue_sheet.dart';
import 'swipe_song.dart';

/// The full player: the cover (or the lyrics in its place), the song, and the
/// controls. Dragging it down puts it away.
class NowPlaying extends StatefulWidget {
  const NowPlaying({super.key, required this.player});

  final PlayerController player;

  /// Grows out of the mini player at [pill], whose cover flies under
  /// [coverTag].
  static Future<void> open(
    BuildContext context,
    PlayerController player, {
    RenderBox? Function()? pill,
    Object? coverTag,
  }) => Navigator.of(context).push<void>(
    PlayerRoute(
      pill: pill,
      coverTag: coverTag,
      builder: (_) => NowPlaying(player: player),
    ),
  );

  @override
  State<NowPlaying> createState() => _NowPlayingState();
}

class _NowPlayingState extends State<NowPlaying>
    with SingleTickerProviderStateMixin {
  PlayerController get p => widget.player;

  /// The lyrics shown in place of the artwork (5.1).
  bool _lyrics = false;

  /// Keeps the lyrics where they were when the phone is turned.
  final _lyricsKey = GlobalKey();
  final _scroll = ScrollController();

  /// The time under the finger on the seek bar.
  final _held = ValueNotifier<Duration?>(null);

  // ── the cover between its two places ─────────────────────────────────────
  // The lyrics take the large cover's place, and it shrinks into the small one
  // beside the names; back again when they close. On the way both places are
  // laid out, empty, and one cover goes between them.

  /// 0 with the cover, 1 with the lyrics.
  late final _swap = AnimationController(
    vsync: this,
    duration: Tokens.motionSlow,
  );
  late final _swapped = CurvedAnimation(
    parent: _swap,
    curve: Tokens.curveIn,
    reverseCurve: Tokens.curveIn.flipped,
  );
  final _screen = GlobalKey(), _large = GlobalKey(), _small = GlobalKey();

  Rect? _placeOf(GlobalKey key) {
    final place = key.currentContext?.findRenderObject();
    final screen = _screen.currentContext?.findRenderObject();
    if (place is! RenderBox || !place.hasSize || screen == null) return null;
    return MatrixUtils.transformRect(
      place.getTransformTo(screen),
      Offset.zero & place.size,
    );
  }

  @override
  void initState() {
    super.initState();
    // What the swap put away is let go at its end.
    _swap.addStatusListener((status) {
      if (!status.isAnimating && mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _swapped.dispose();
    _swap.dispose();
    _held.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _toggleLyrics() {
    setState(() => _lyrics = !_lyrics);
    if (MediaQuery.disableAnimationsOf(context)) {
      _swap.value = _lyrics ? 1 : 0;
    } else {
      _lyrics ? _swap.forward() : _swap.reverse();
    }
    // Bring the new panel into view when the toggle was below the fold.
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  /// How far a drag has gone up, for opening the queue.
  double _up = 0;

  void _dragStart() {
    _up = 0;
    PlayerRoute.of(context)?.dragStart();
  }

  void _dragBy(double dy) {
    _up = math.max(0, _up - dy);
    PlayerRoute.of(context)?.dragBy(dy);
  }

  void _dragEnd(double velocity) {
    if (!mounted) return;
    PlayerRoute.of(context)?.dragEnd(velocity);
    if (_up > 40 && velocity < -500) QueueSheet.open(context, p);
  }

  @override
  Widget build(BuildContext context) {
    final accent = controlAccent(context);
    final controls =
        PlayerRoute.of(context)?.controls ?? kAlwaysCompleteAnimation;
    // The middle of the screen, from where the page under the handle begins.
    final middle =
        MediaQuery.sizeOf(context).height / 2 -
        MediaQuery.paddingOf(context).top -
        _Handle.height;
    return Scaffold(
      backgroundColor: context.tones.bg,
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onVerticalDragStart: (_) => _dragStart(),
        onVerticalDragUpdate: (d) => _dragBy(d.primaryDelta ?? 0),
        onVerticalDragEnd: (d) => _dragEnd(d.primaryVelocity ?? 0),
        onVerticalDragCancel: () => _dragEnd(0),
        child: ListenableBuilder(
          listenable: Listenable.merge([
            p,
            p.movingTo,
            ?p.computer,
            ?p.autoplay,
          ]),
          builder: (context, _) {
            final transport = PlayerTransport(p);
            return Stack(
              key: _screen,
              fit: StackFit.expand,
              children: [
                ArtBackdrop(
                  path: transport.art,
                  next: transport.nextArt,
                  tint: accent,
                ),
                FadeTransition(
                  opacity: controls,
                  child: SafeArea(
                    child: Column(
                      children: [
                        const _Handle(key: ValueKey('close player')),
                        Expanded(
                          child: LayoutBuilder(
                            builder: (context, box) =>
                                _page(context, box, middle, transport, accent),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_swap.isAnimating)
                  IgnorePointer(child: _coverBetween(transport.art)),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _coverBetween(String? path) => AnimatedBuilder(
    animation: _swapped,
    child: CoverInFlight(path: path),
    builder: (context, child) {
      final large = _placeOf(_large), small = _placeOf(_small);
      // The place it goes to is there from the second frame on.
      final from = large ?? small, to = small ?? large;
      if (from == null || to == null) return const SizedBox.shrink();
      final t = _swapped.value;
      var rect = Rect.lerp(from, to, t)!;
      if (to.top > from.bottom) {
        // Down to the names only once it is small, so that it doesn't cover
        // them on the way.
        final down = const Interval(.7, 1).transform(t);
        rect = rect.shift(
          Offset(0, lerpDouble(from.bottom, to.bottom, down)! - rect.bottom),
        );
      }
      return Stack(
        children: [
          Positioned.fromRect(
            rect: rect,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(_Cover.radius),
                boxShadow: BoxShadow.lerpList(_Cover.shadow, null, t),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(
                  lerpDouble(_Cover.radius, Tokens.radiusThumb, t)!,
                ),
                child: child,
              ),
            ),
          ),
        ],
      );
    },
  );

  /// One of the cover's two places. It shows nothing while the cover is
  /// between them, and only the place it is in or goes to is met by the mini
  /// player's.
  Widget _place(GlobalKey key, {required bool here, required Widget child}) =>
      HeroMode(
        enabled: here,
        child: Opacity(
          opacity: _swap.isAnimating ? 0 : 1,
          child: KeyedSubtree(key: key, child: child),
        ),
      );

  /// The cover on a large tablet.
  static const _widest = 640.0;

  /// Between the cover and the names.
  static const _gap = 12.0;

  /// Room under the last button.
  static double _under(BuildContext context) =>
      MediaQuery.sizeOf(context).height < 700 ? 8 : 16;

  Widget _page(
    BuildContext context,
    BoxConstraints box,
    double middle,
    PlayerTransport transport,
    Color accent,
  ) {
    final scaler = MediaQuery.textScalerOf(context);
    final large = scaler.scale(14) > 18;
    // Side by side when the page is wider than tall: a phone on its side, or
    // a tablet.
    final wide = box.maxWidth > box.maxHeight && box.maxWidth >= 480;
    final pad = Tokens.pagePad(context) + 10;
    final media = _media(transport, accent, pad, wide ? middle : null);
    final controls = _controls(context, transport, accent, pad, large, wide);
    if (wide) {
      return Row(
        children: [
          Expanded(child: media),
          Expanded(
            child: _scroller(
              ConstrainedBox(
                constraints: BoxConstraints(minHeight: box.maxHeight),
                child: _Centred(
                  middle: middle,
                  child: Center(
                    heightFactor: 1,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 520),
                      child: controls,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }
    return _scroller(
      _MediaOverControls(
        height: box.maxHeight,
        middle: middle,
        cover: math.min(box.maxWidth - 2 * pad, _widest),
        under: _under(context),
        minMedia: _lyrics
            ? math.max(200, 100 + scaler.scale(14) * 8)
            : (large ? 180 : 220),
        media: media,
        controls: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            // As wide as the widest cover, its margins included.
            constraints: BoxConstraints(maxWidth: _widest + 2 * pad),
            child: controls,
          ),
        ),
      ),
    );
  }

  Widget _scroller(Widget child) => _ClosesFromTop(
    onStart: _dragStart,
    onMove: _dragBy,
    onEnd: _dragEnd,
    child: SingleChildScrollView(
      controller: _scroll,
      // The page itself moves when pulled at the top; it doesn't stretch.
      physics: const ClampingScrollPhysics(),
      child: child,
    ),
  );

  /// The cover or the lyrics; both while one takes the other's place. Beside
  /// the controls the cover is centred on [middle], else it is right above the
  /// names.
  Widget _media(
    PlayerTransport transport,
    Color accent,
    double pad,
    double? middle,
  ) {
    final wide = middle != null;
    final cover = Padding(
      padding: EdgeInsets.fromLTRB(pad, wide ? 8 : 0, pad, 0),
      child: Align(
        alignment: Alignment.bottomCenter,
        heightFactor: wide ? 1 : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _widest),
          child: AspectRatio(
            aspectRatio: 1,
            child: _Cover(
              transport: transport,
              place: (child) => _place(_large, here: !_lyrics, child: child),
            ),
          ),
        ),
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        if (!_lyrics || _swap.isAnimating)
          IgnorePointer(
            key: const ValueKey('cover'),
            ignoring: _lyrics,
            child: wide ? _Centred(middle: middle, child: cover) : cover,
          ),
        if (_lyrics || _swap.isAnimating)
          IgnorePointer(
            key: const ValueKey('lyrics'),
            ignoring: !_lyrics,
            child: FadeTransition(
              opacity: _swapped,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: pad),
                child: LyricsPanel(
                  key: _lyricsKey,
                  player: p,
                  accent: accent,
                  seeking: _held,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _controls(
    BuildContext context,
    PlayerTransport transport,
    Color accent,
    double pad,
    bool large,
    bool wide,
  ) {
    // update_meta: `value or "Unknown"`.
    String or(String? v) => (v == null || v.isEmpty) ? 'Unknown' : v;
    final artist = or(transport.artist), album = transport.album ?? '';
    final on = p.computer?.on, moving = p.movingTo.value;
    final short = MediaQuery.sizeOf(context).height < 700;
    // Large names need rows, and a phone on its side hasn't the height.
    final dial =
        MediaQuery.textScalerOf(context).scale(12) <= 17 && !(wide && short);
    final places = [
      PlayerPlace(
        icon: _lyrics ? Icons.lyrics_rounded : Icons.lyrics_outlined,
        label: 'Lyrics',
        lit: _lyrics,
        hint: _lyrics ? 'Show the cover' : 'Show the words',
        onTap: _toggleLyrics,
      ),
      PlayerPlace(
        // The device it plays on, or is on its way to.
        icon: moving ?? on != null
            ? Icons.computer_rounded
            : Icons.smartphone_rounded,
        label: 'Plays on',
        lit: on != null,
        busy: moving != null,
        hint: moving != null ? 'Moving' : on ?? 'This phone',
        onTap: () => openPlaysOn(context, p),
      ),
      PlayerPlace(
        icon: Icons.queue_music_rounded,
        label: 'Queue',
        marks: queueModes(p),
        onTap: () => QueueSheet.open(context, p),
      ),
    ];
    final quality = QualityButton(player: p, accent: accent);
    return Padding(
      padding: EdgeInsets.fromLTRB(pad, 4, pad, _under(context)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The button reaches over the end of the names, where nothing else
          // is to be tapped, so that they get the room.
          Stack(
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 22),
                child: Row(
                  children: [
                    // With the lyrics open the cover waits here, and is the way
                    // back to it.
                    if (_lyrics || _swap.isAnimating)
                      _MakesRoom(
                        room: _swapped,
                        child: Semantics(
                          button: true,
                          label: 'Show the cover',
                          child: GestureDetector(
                            onTap: _toggleLyrics,
                            child: _place(
                              _small,
                              here: _lyrics,
                              child: ArtHero(
                                path: transport.art,
                                tag: PlayerRoute.of(context)?.coverTag,
                                radius: Tokens.radiusThumb,
                                child: Artwork(
                                  path: transport.art,
                                  size: 48,
                                  radius: Tokens.radiusThumb,
                                  placeholder: Icons.album_rounded,
                                  placeholderSize: 24,
                                  cacheWidth: ArtHero.smallDecode,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    Expanded(
                      child: _Names(
                        song: (transport.title, artist, album),
                        children: [
                          Text(
                            or(transport.title),
                            // Large text already scrolls, and one long word needs
                            // more than two lines.
                            maxLines: large ? null : 2,
                            overflow: large ? null : TextOverflow.ellipsis,
                            style: TextStyle(
                              color: context.tones.text,
                              fontSize: 21,
                              height: 1.2,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            album.isEmpty ? artist : '$artist · $album',
                            maxLines: large ? null : 1,
                            overflow: large ? null : TextOverflow.ellipsis,
                            style: TextStyle(
                              color: context.tones.dim,
                              fontSize: 15,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Positioned(
                right: 0,
                top: 0,
                bottom: 0,
                child: Center(
                  child: IconButton(
                    // The dots end where the seek bar does.
                    icon: Transform.translate(
                      offset: const Offset(14, 0),
                      child: const Icon(Icons.more_vert_rounded),
                    ),
                    // Its light would be off the dots' centre.
                    style: IconButton.styleFrom(
                      overlayColor: Colors.transparent,
                    ),
                    alignment: Alignment.centerRight,
                    padding: EdgeInsets.zero,
                    color: context.tones.text,
                    tooltip: 'More about this song',
                    onPressed: () => openSongMenu(context, p),
                  ),
                ),
              ),
            ],
          ),
          if (p.computer case final c? when c.on != null)
            Align(
              alignment: Alignment.centerLeft,
              child: PlayingOnLine(player: p, remote: c, accent: accent),
            ),
          ListeningLine(accent: accent),
          SizedBox(height: short ? 6 : 14),
          SeekBar(player: p, held: _held),
          if (dial)
            PlayerDial(
              transport: transport,
              places: places,
              pill: quality,
              tight: short,
            )
          else ...[
            SizedBox(height: short ? 2 : 8),
            TransportRow(transport: transport),
            // Over the places, right of Plays on; large text needs the width.
            Align(
              alignment: large ? Alignment.center : const Alignment(.5, 0),
              child: quality,
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [for (final x in places) Expanded(child: x)],
            ),
          ],
        ],
      ),
    );
  }
}

/// The names of the song. A new song's take the place of the old ones: those
/// go first, so the two are never read through each other.
class _Names extends StatelessWidget {
  const _Names({required this.song, required this.children});
  final Object song;
  final List<Widget> children;

  static const _late = Interval(.5, 1, curve: Curves.easeOut);

  @override
  Widget build(BuildContext context) => AnimatedSize(
    // A title of two lines makes its room as it comes.
    duration: Tokens.motionSong,
    curve: Tokens.curveIn,
    alignment: Alignment.topLeft,
    clipBehavior: Clip.none,
    child: AnimatedSwitcher(
      duration: Tokens.motionSong,
      switchInCurve: _late,
      switchOutCurve: _late,
      layoutBuilder: (now, was) => Stack(
        children: [
          // The new names alone say how much room there is.
          for (final w in was) Positioned(top: 0, left: 0, right: 0, child: w),
          ?now,
        ],
      ),
      child: Column(
        key: ValueKey(song),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    ),
  );
}

/// The handle at the top: drag the page by it, or tap it to close.
class _Handle extends StatelessWidget {
  const _Handle({super.key});

  static const height = 44.0;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: 'Close',
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => Navigator.of(context).maybePop(),
      child: SizedBox(
        width: double.infinity,
        height: height,
        child: Center(
          child: Container(
            width: 40,
            height: 5,
            decoration: BoxDecoration(
              color: context.tones.text.withValues(alpha: .35),
              borderRadius: BorderRadius.circular(3),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The cover. Swipe it to another song; tap twice on a side for ten seconds
/// back or forward. It steps back a little while paused.
class _Cover extends StatefulWidget {
  const _Cover({required this.transport, required this.place});
  final PlayerTransport transport;

  /// Goes around the cover itself, as large as it is while paused too.
  final Widget Function(Widget cover) place;

  static const radius = ArtHero.fullRadius;
  static const shadow = [
    BoxShadow(
      blurRadius: 28,
      spreadRadius: -6,
      offset: Offset(0, 12),
      color: Color(0x70000000),
    ),
  ];

  @override
  State<_Cover> createState() => _CoverState();
}

class _CoverState extends State<_Cover> {
  bool _right = false;

  /// Which side shows "10 s": 0 for none.
  int _shown = 0;

  String? _next;

  /// The next cover is decoded in advance, so a swipe brings it in whole.
  void _readyNext() {
    final next = widget.transport.nextArt;
    if (next == _next) return;
    _next = next;
    Artwork.ready(context, next, 1024);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _readyNext();
  }

  @override
  void didUpdateWidget(_Cover old) {
    super.didUpdateWidget(old);
    _readyNext();
  }

  void _jump(bool forward) {
    final t = widget.transport;
    t.seek(t.livePosition + Duration(seconds: forward ? 10 : -10));
    setState(() => _shown = forward ? 1 : -1);
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.transport;
    return Semantics(
      image: true,
      label: 'Cover',
      customSemanticsActions: {
        const CustomSemanticsAction(label: 'Back 10 seconds'): () =>
            _jump(false),
        const CustomSemanticsAction(label: 'Forward 10 seconds'): () =>
            _jump(true),
      },
      child: SwipeSong(
        onNext: t.next,
        onPrevious: t.previous,
        child: GestureDetector(
          onDoubleTapDown: (d) =>
              _right = d.localPosition.dx > (context.size?.width ?? 0) / 2,
          onDoubleTap: () => _jump(_right),
          child: AnimatedScale(
            scale: t.playing ? 1 : .92,
            duration: Tokens.motionSlow,
            curve: Tokens.curveIn,
            child: widget.place(
              ArtHero(
                path: t.art,
                tag: PlayerRoute.of(context)?.coverTag,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(_Cover.radius),
                    boxShadow: _Cover.shadow,
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Artwork(
                        path: t.art,
                        size: null,
                        radius: _Cover.radius,
                        placeholder: Icons.album_rounded,
                        placeholderSize: 96,
                        cacheWidth: 1024,
                      ),
                      if (_shown != 0)
                        Align(
                          alignment: Alignment(_shown * .7, 0),
                          child: _TenSeconds(
                            key: UniqueKey(),
                            forward: _shown > 0,
                            onDone: () {
                              if (mounted) setState(() => _shown = 0);
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The small cover's room beside the names, which opens as they move over.
class _MakesRoom extends StatelessWidget {
  const _MakesRoom({required this.room, required this.child});
  final Animation<double> room;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: room,
    child: child,
    builder: (_, child) => ClipRect(
      child: Align(
        alignment: Alignment.centerLeft,
        widthFactor: room.value,
        child: Padding(padding: const EdgeInsets.only(right: 12), child: child),
      ),
    ),
  );
}

/// Says that a double tap went ten seconds, then goes.
class _TenSeconds extends StatelessWidget {
  const _TenSeconds({super.key, required this.forward, required this.onDone});
  final bool forward;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: const Duration(milliseconds: 650),
    onEnd: onDone,
    builder: (context, t, child) => Opacity(
      opacity: t < .15 ? t / .15 : (1 - (t - .5) * 2).clamp(0.0, 1.0),
      child: child,
    ),
    child: DecoratedBox(
      decoration: const BoxDecoration(
        color: Color(0x99000000),
        shape: BoxShape.circle,
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Icon(
          forward ? Icons.forward_10_rounded : Icons.replay_10_rounded,
          color: Colors.white,
          size: 34,
        ),
      ),
    ),
  );
}

/// Turns pulling a scrolled page down from its very top into moving the whole
/// player. A page long enough to scroll claims the drag that would otherwise
/// do it.
class _ClosesFromTop extends StatefulWidget {
  const _ClosesFromTop({
    required this.onStart,
    required this.onMove,
    required this.onEnd,
    required this.child,
  });

  final VoidCallback onStart;
  final ValueChanged<double> onMove, onEnd;
  final Widget child;

  @override
  State<_ClosesFromTop> createState() => _ClosesFromTopState();
}

class _ClosesFromTopState extends State<_ClosesFromTop> {
  /// The drag under way began at the top. Scrolling back up in one go is not
  /// a wish to close.
  bool _fromTop = false;
  bool _pulling = false;

  bool _on(ScrollNotification n) {
    // Lyrics scroll inside this page and must not close it.
    if (n.depth != 0) return false;
    switch (n) {
      case ScrollStartNotification(:final dragDetails):
        _fromTop =
            dragDetails != null &&
            n.metrics.pixels <= n.metrics.minScrollExtent;
      case OverscrollNotification(:final overscroll, dragDetails: _?)
          when overscroll < 0 && _fromTop:
        if (!_pulling) {
          _pulling = true;
          widget.onStart();
        }
        widget.onMove(-overscroll);
      case ScrollUpdateNotification(dragDetails: final d?) when _pulling:
        widget.onMove(d.delta.dy);
      case ScrollUpdateNotification(dragDetails: null) when _pulling:
        _end(0);
      case ScrollEndNotification(:final dragDetails) when _pulling:
        _end(dragDetails?.primaryVelocity ?? 0);
      default:
    }
    return false;
  }

  void _end(double velocity) {
    _pulling = _fromTop = false;
    widget.onEnd(velocity);
  }

  @override
  void dispose() {
    // The page took another shape under the finger, such as in a turned phone.
    if (_pulling) {
      WidgetsBinding.instance.addPostFrameCallback((_) => widget.onEnd(0));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => NotificationListener(
    onNotification: _on,
    child: ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(overscroll: false),
      child: widget.child,
    ),
  );
}

/// Its child at its own height, with the middle of it at [middle] as far as
/// there is room.
class _Centred extends SingleChildRenderObjectWidget {
  const _Centred({required this.middle, required super.child});

  final double middle;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCentred(middle);

  @override
  void updateRenderObject(BuildContext context, _RenderCentred renderObject) =>
      renderObject.middle = middle;
}

class _RenderCentred extends RenderShiftedBox {
  _RenderCentred(this._middle) : super(null);

  double _middle;
  set middle(double v) {
    if (v == _middle) return;
    _middle = v;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final child = this.child!;
    child.layout(constraints.copyWith(minHeight: 0), parentUsesSize: true);
    // All the height there is; in a page that scrolls, what it must have.
    size = Size(
      child.size.width,
      constraints.hasBoundedHeight
          ? constraints.maxHeight
          : constraints.constrainHeight(child.size.height),
    );
    final h = child.size.height;
    (child.parentData! as BoxParentData).offset = Offset(
      0,
      (_middle - h / 2).clamp(0, math.max(0, size.height - h)),
    );
  }
}

/// The cover or the lyrics, and the controls.
///
/// All of it, from the top of the cover to the last button, has its middle at
/// [middle], the middle of the screen, where there is room for that. The
/// lyrics leave the controls where the cover has them, and take the rest. The
/// cover or lyrics get no less than [minMedia]: then the page scrolls.
class _MediaOverControls extends MultiChildRenderObjectWidget {
  _MediaOverControls({
    required this.height,
    required this.middle,
    required this.cover,
    required this.under,
    required this.minMedia,
    required Widget media,
    required Widget controls,
  }) : super(children: [media, controls]);

  /// Of the page; [middle] counts from its top.
  final double height, middle;

  /// The cover's side when nothing limits it, and the room under the last
  /// button.
  final double cover, under;
  final double minMedia;

  List<double> get _sizes => [height, middle, cover, under, minMedia];

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMediaOverControls(_sizes);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMediaOverControls renderObject,
  ) => renderObject.sizes = _sizes;
}

class _Slot extends ContainerBoxParentData<RenderBox> {}

class _RenderMediaOverControls extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _Slot>,
        RenderBoxContainerDefaultsMixin<RenderBox, _Slot> {
  _RenderMediaOverControls(this._sizes);

  List<double> _sizes;
  set sizes(List<double> v) {
    if (listEquals(v, _sizes)) return;
    _sizes = v;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _Slot) child.parentData = _Slot();
  }

  @override
  void performLayout() {
    final [height, middle, cover, under, minMedia] = _sizes;
    final w = constraints.maxWidth;
    final media = firstChild!, controls = lastChild!;
    final wide = BoxConstraints.tightFor(width: w);
    controls.layout(wide, parentUsesSize: true);
    const gap = _NowPlayingState._gap;
    final below = gap + controls.size.height;
    var room = math.max(minMedia - gap, height - below);
    // Standing on the bottom of the page, how far its middle is too low; it
    // goes up by that, if the cover leaves as much. The handle has room of
    // its own.
    final top = room - math.min(cover, room), bottom = room + below - under;
    room -= ((top + bottom) / 2 - middle).clamp(0.0, math.max(0.0, top));
    media.layout(BoxConstraints.tightFor(width: w, height: room));
    (media.parentData! as _Slot).offset = Offset.zero;
    (controls.parentData! as _Slot).offset = Offset(0, room + gap);
    size = constraints.constrain(Size(w, math.max(height, room + below)));
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
}
