import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/haptics.dart';
import '../../library/library_controller.dart';
import '../../library/playlist_actions.dart';
import '../../settings/friend_cards_ui.dart' show cardFriends, sendToFriend;
import '../../stream/stream_path.dart' show streamedSong;
import '../../sync/friends_phone.dart' show PhoneFriends;
import 'package:mai_an_core/catalogue.dart'
    show CopyChoice, FormatProfile, QualityMenu;

import '../../ui/app_switch.dart';
import '../../ui/choice_menu.dart';
import '../../ui/frost.dart';
import '../../ui/tokens.dart';
import '../autoplay.dart';
import '../computer_remote.dart';
import '../playback_backend.dart';
import '../player_controller.dart';
import 'art_hero.dart';
import 'artwork.dart';
import 'lyrics_panel.dart';
import 'player_transport.dart';
import 'queue_sheet.dart';
import 'art_tint.dart';

/// ui/player/now_playing.py: the full-screen sheet, swiped down to close.
class NowPlaying extends StatefulWidget {
  const NowPlaying({super.key, required this.player});

  final PlayerController player;

  static Future<void> open(BuildContext context, PlayerController player) =>
      Navigator.of(context).push<void>(
        PageRouteBuilder<void>(
          transitionDuration: Tokens.motionSlow,
          reverseTransitionDuration: Tokens.motionBase,
          opaque: true,
          pageBuilder: (_, _, _) => NowPlaying(player: player),
          transitionsBuilder: (_, anim, _, child) {
            final curved = CurvedAnimation(
              parent: anim,
              curve: Tokens.curveIn,
              reverseCurve: Tokens.curveOut,
            );
            return FadeTransition(
              opacity: curved,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0, 0.08),
                  end: Offset.zero,
                ).animate(curved),
                child: child,
              ),
            );
          },
        ),
      );

  @override
  State<NowPlaying> createState() => _NowPlayingState();
}

class _NowPlayingState extends State<NowPlaying> {
  PlayerController get p => widget.player;

  /// While dragging, the slider shows the thumb, not the player.
  double? _scrub;

  /// The play/pause glyph flashed over the art after a tap on it.
  bool _overlay = false;

  /// The lyrics shown in place of the artwork (5.1).
  bool _lyrics = false;

  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _toggleLyrics() {
    setState(() => _lyrics = !_lyrics);
    // Bring the new panel into view when the toggle was below the fold.
    _scroll.jumpTo(0);
  }

  void _tapArt() {
    PlayerTransport(p).toggle();
    setState(() => _overlay = true);
    Future.delayed(const Duration(milliseconds: 600), () {
      if (mounted) setState(() => _overlay = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Scaffold(
      backgroundColor: context.tones.bg,
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onVerticalDragEnd: (d) {
          if ((d.primaryVelocity ?? 0) > 320) {
            Navigator.of(context).maybePop();
          }
        },
        child: ListenableBuilder(
          listenable: Listenable.merge([
            p,
            ?p.computer,
            ?p.autoplay,
            ?p.autoplay?.library,
          ]),
          builder: (context, _) {
            final transport = PlayerTransport(p);
            final ap = p.autoplay;
            final similar = ap?.enabled ?? false;
            // update_meta: `value or "Unknown"`.
            String or(String? v) => (v == null || v.isEmpty) ? 'Unknown' : v;
            final title = or(transport.title);
            final artist = or(transport.artist);
            final album = transport.album;
            return ArtTint(
              path: transport.art,
              fallback: accent,
              builder: (context, tint) => Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    child: BlurredArtBackdrop(path: transport.art, tint: tint),
                  ),
                  LayoutBuilder(
                    builder: (context, box) {
                      final h = box.maxHeight;
                      final safe = MediaQuery.paddingOf(context);
                      final w = box.maxWidth - safe.horizontal;
                      final compactH = h < 700;
                      final scaler = MediaQuery.textScalerOf(context);
                      final large = scaler.scale(14) > 18;
                      final artFraction = large ? .23 : (compactH ? .30 : .40);
                      final artSize = math.min(
                        w - 56,
                        (h * artFraction).clamp(140.0, 360.0),
                      );
                      final hPad = Tokens.pagePad(context) + 8;
                      return SafeArea(
                        child: Padding(
                          padding: EdgeInsets.only(
                            top: compactH ? 4 : 10,
                            bottom: compactH ? 12 : 20,
                          ),
                          child: _PlayerLayout(
                            controller: _scroll,
                            onPulledDown: () =>
                                Navigator.of(context).maybePop(),
                            header: [
                              Padding(
                                padding: const EdgeInsets.only(
                                  top: 8,
                                  bottom: 4,
                                ),
                                child: Container(
                                  width: 36,
                                  height: 5,
                                  decoration: BoxDecoration(
                                    color: context.tones.border,
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  14,
                                  2,
                                  14,
                                  4,
                                ),
                                child: Row(
                                  children: [
                                    IconButton(
                                      icon: const Icon(
                                        Icons.keyboard_arrow_down_rounded,
                                      ),
                                      color: context.tones.dim,
                                      iconSize: 30,
                                      tooltip: 'Minimize',
                                      onPressed: () =>
                                          Navigator.of(context).pop(),
                                    ),
                                    Expanded(
                                      child: Wrap(
                                        alignment: WrapAlignment.end,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: [
                                          if (PlaylistActions.current
                                              case final pl? when pl.canWrite)
                                            IconButton(
                                              icon: const Icon(
                                                Icons.playlist_add_rounded,
                                              ),
                                              color: context.tones.dim,
                                              tooltip: 'Add to playlist',
                                              onPressed: () =>
                                                  pl.addPlaying(context),
                                            ),
                                          if (PhoneFriends.active case final f?
                                              when p.currentPath.isNotEmpty &&
                                                  cardFriends(f).isNotEmpty)
                                            IconButton(
                                              icon: const Icon(
                                                Icons.send_rounded,
                                              ),
                                              color: context.tones.dim,
                                              tooltip: 'Send to a friend',
                                              onPressed: () => sendToFriend(
                                                context,
                                                f,
                                                path: p.currentPath,
                                                songUid: streamedSong(
                                                  p.currentPath,
                                                ),
                                                what:
                                                    '“${p.queue.current?.title ?? 'This song'}”',
                                                startMs: p
                                                    .position
                                                    .value
                                                    .inMilliseconds,
                                              ),
                                            ),
                                          _QueuePill(
                                            onTap: () =>
                                                QueueSheet.open(context, p),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                            media: _lyrics
                                ? SizedBox(
                                    height: math.max(
                                      artSize,
                                      120 + scaler.scale(14) * 8,
                                    ),
                                    child: Padding(
                                      padding: EdgeInsets.fromLTRB(
                                        hPad,
                                        4,
                                        hPad - 8,
                                        8,
                                      ),
                                      child: LyricsPanel(
                                        player: p,
                                        accent: accent,
                                      ),
                                    ),
                                  )
                                : SizedBox(
                                    width: artSize,
                                    height: artSize,
                                    child: GestureDetector(
                                      onTap: _tapArt,
                                      onHorizontalDragEnd: (d) {
                                        final v = d.primaryVelocity ?? 0;
                                        if (v < -250) {
                                          transport.next();
                                        } else if (v > 250) {
                                          transport.previous();
                                        }
                                      },
                                      child: ArtHero(
                                        path: transport.art,
                                        child: DecoratedBox(
                                          // update_play_similar: a 3 px border while
                                          // auto-play is on.
                                          position:
                                              DecorationPosition.foreground,
                                          decoration: BoxDecoration(
                                            borderRadius: BorderRadius.circular(
                                              22,
                                            ),
                                            border: similar
                                                ? Border.all(
                                                    color: accent,
                                                    width: 3,
                                                  )
                                                : null,
                                          ),
                                          child: DecoratedBox(
                                            decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(22),
                                              boxShadow: const [
                                                BoxShadow(
                                                  blurRadius: 32,
                                                  spreadRadius: -4,
                                                  offset: Offset(0, 14),
                                                  color: Color(0x80000000),
                                                ),
                                              ],
                                            ),
                                            child: Stack(
                                              fit: StackFit.expand,
                                              children: [
                                                Artwork(
                                                  path: transport.art,
                                                  size: null,
                                                  radius: 22,
                                                  placeholder:
                                                      Icons.album_rounded,
                                                  placeholderSize: 96,
                                                  cacheWidth: 1024,
                                                ),
                                                Center(
                                                  child: AnimatedOpacity(
                                                    opacity: _overlay ? 1 : 0,
                                                    duration: const Duration(
                                                      milliseconds: 400,
                                                    ),
                                                    child: Icon(
                                                      transport.playing
                                                          ? Icons.pause
                                                          : Icons.play_arrow,
                                                      size: 64,
                                                      color: context.tones.text,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                            controls: [
                              Padding(
                                padding: EdgeInsets.symmetric(horizontal: hPad),
                                child: Column(
                                  children: [
                                    Text(
                                      'NOW PLAYING',
                                      style: TextStyle(
                                        color: accent.withValues(alpha: 0.7),
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      title,
                                      textAlign: TextAlign.center,
                                      // Large text already scrolls, and one
                                      // long word needs more than two lines.
                                      maxLines: large ? 5 : 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: context.tones.text,
                                        fontSize: 20,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      album == null || album.isEmpty
                                          ? artist
                                          : large
                                          ? '$artist\n$album'
                                          : '$artist  ·  $album',
                                      textAlign: TextAlign.center,
                                      maxLines: large ? 5 : 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: context.tones.dim,
                                        fontSize: 14,
                                      ),
                                    ),
                                    ValueListenableBuilder(
                                      valueListenable: p.loudnessBoost,
                                      builder: (context, boost, _) => boost > 0
                                          ? Padding(
                                              padding: const EdgeInsets.only(
                                                top: 8,
                                              ),
                                              child: _DynamismBadge(
                                                boostDb: boost,
                                              ),
                                            )
                                          : const SizedBox.shrink(),
                                    ),
                                  ],
                                ),
                              ),
                              if (p.computer case final c?)
                                PlayingOnLine(
                                  player: p,
                                  remote: c,
                                  accent: accent,
                                ),
                              SizedBox(height: compactH ? 10 : 16),
                              Padding(
                                padding: EdgeInsets.symmetric(horizontal: hPad),
                                child: _Scrubber(
                                  transport: transport,
                                  scrub: _scrub,
                                  onScrub: (v) => setState(() => _scrub = v),
                                  onCommit: (v) {
                                    setState(() => _scrub = null);
                                    transport.seek(transport.duration * v);
                                  },
                                ),
                              ),
                              Padding(
                                padding: EdgeInsets.symmetric(horizontal: hPad),
                                // Shuffle|Auto-Play switch (two sixths) ·
                                // lyrics · quality · plays on · repeat.
                                child: _Options(
                                  mode: Expanded(
                                    flex: 2,
                                    child: Center(
                                      child: _PlayModeSwitch(
                                        player: p,
                                        autoplay: ap,
                                        accent: accent,
                                      ),
                                    ),
                                  ),
                                  buttons: [
                                    _Fifth(
                                      child: _LyricsButton(
                                        on: _lyrics,
                                        accent: accent,
                                        onTap: _toggleLyrics,
                                      ),
                                    ),
                                    _Fifth(
                                      child: _QualityButton(
                                        player: p,
                                        accent: accent,
                                      ),
                                    ),
                                    _Fifth(
                                      child: _PlaysOnButton(
                                        player: p,
                                        accent: accent,
                                      ),
                                    ),
                                    _Fifth(
                                      child: IconButton(
                                        icon: Icon(
                                          p.repeat == Repeat.one
                                              ? Icons.repeat_one_rounded
                                              : Icons.repeat_rounded,
                                        ),
                                        iconSize: 20,
                                        color: p.repeat == Repeat.none
                                            ? context.tones.dim
                                            : accent,
                                        tooltip: 'Repeat',
                                        onPressed: p.cycleRepeat,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              SizedBox(height: compactH ? 4 : 8),
                              Padding(
                                padding: EdgeInsets.only(
                                  bottom: compactH ? 12 : 24,
                                ),
                                child: SizedBox(
                                  width: double.infinity,
                                  child: Wrap(
                                    alignment: WrapAlignment.spaceEvenly,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      IconButton(
                                        icon: const Icon(
                                          Icons.replay_10_rounded,
                                        ),
                                        color: accent,
                                        iconSize: 26,
                                        onPressed: () => transport.seek(
                                          transport.position -
                                              const Duration(seconds: 10),
                                        ),
                                      ),
                                      IconButton(
                                        icon: const Icon(
                                          Icons.skip_previous_rounded,
                                        ),
                                        color: context.tones.text,
                                        iconSize: 34,
                                        onPressed: transport.previous,
                                      ),
                                      Container(
                                        width: 68,
                                        height: 68,
                                        decoration: BoxDecoration(
                                          color: context.tones.surfaceElevated,
                                          shape: BoxShape.circle,
                                        ),
                                        child: IconButton(
                                          icon: Icon(
                                            transport.playing
                                                ? Icons.pause_rounded
                                                : Icons.play_arrow_rounded,
                                          ),
                                          color: context.tones.text,
                                          iconSize: 38,
                                          onPressed: transport.toggle,
                                        ),
                                      ),
                                      IconButton(
                                        icon: const Icon(
                                          Icons.skip_next_rounded,
                                        ),
                                        color: context.tones.text,
                                        iconSize: 34,
                                        onPressed: transport.next,
                                      ),
                                      IconButton(
                                        icon: const Icon(
                                          Icons.forward_10_rounded,
                                        ),
                                        color: accent,
                                        iconSize: 26,
                                        onPressed: () => transport.seek(
                                          transport.position +
                                              const Duration(seconds: 10),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// The header stays outside the scrollable so Queue and Minimize remain
/// available even at the end. Split any spare height around the artwork,
/// just like the two spacers in the original full-height player.
class _PlayerLayout extends StatefulWidget {
  const _PlayerLayout({
    required this.controller,
    required this.onPulledDown,
    required this.header,
    required this.media,
    required this.controls,
  });
  final ScrollController controller;
  final List<Widget> header, controls;
  final Widget media;

  /// The page was dragged down while already at its top. A page long enough
  /// to scroll claims the drag that would otherwise close the player.
  final VoidCallback onPulledDown;

  @override
  State<_PlayerLayout> createState() => _PlayerLayoutState();
}

class _PlayerLayoutState extends State<_PlayerLayout> {
  /// How far past the top the finger must pull to mean "close".
  static const _closeAt = 48.0;

  /// Pulled past the top by the drag under way; null unless it began there,
  /// so scrolling back up in one go doesn't also close the player.
  double? _pull;

  bool _onScroll(ScrollNotification n) {
    // Lyrics scroll inside this page and must not close it.
    if (n.depth != 0) return false;
    var lifted = false;
    switch (n) {
      case ScrollStartNotification(:final dragDetails):
        final atTop = n.metrics.pixels <= n.metrics.minScrollExtent;
        _pull = dragDetails != null && atTop ? 0 : null;
      // Android holds the page still at its top and reports the excess.
      case OverscrollNotification(:final overscroll, dragDetails: _?):
        if (_pull case final p?) {
          _pull = p - math.min(0.0, overscroll);
        }
      // iPhone stretches the page, then lets it spring back.
      case ScrollUpdateNotification(:final dragDetails):
        if (dragDetails == null) {
          lifted = true;
        } else if (_pull != null) {
          _pull = math.max(0, -n.metrics.pixels);
        }
      case ScrollEndNotification():
        lifted = true;
    }
    if (lifted) {
      final far = (_pull ?? 0) >= _closeAt;
      _pull = null;
      if (far) widget.onPulledDown();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      ...widget.header,
      Expanded(
        child: LayoutBuilder(
          builder: (context, box) => NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: SingleChildScrollView(
              controller: widget.controller,
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: box.maxHeight),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const SizedBox(height: 8),
                    widget.media,
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Column(children: widget.controls),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

/// Keep the six equal slots when they fit. Allow labels to grow above
/// aligned buttons, and give the two-part mode switch its own line at
/// the largest sizes.
class _Options extends StatelessWidget {
  const _Options({required this.mode, required this.buttons});
  final Widget mode;
  final List<Widget> buttons;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final scale = MediaQuery.textScalerOf(context).scale(8) / 8;
      Widget row(List<Widget> items) =>
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: items);
      if (box.maxWidth >= math.max(288, 270 * scale)) {
        return row([mode, ...buttons]);
      }
      if (box.maxWidth >= 150 * scale) {
        return Column(
          children: [
            row([mode, buttons.last]),
            row(buttons.take(3).toList()),
          ],
        );
      }
      return Column(
        children: [
          row([mode]),
          row(buttons.take(2).toList()),
          row(buttons.skip(2).toList()),
        ],
      );
    },
  );
}

class _Scrubber extends StatelessWidget {
  const _Scrubber({
    required this.transport,
    required this.scrub,
    required this.onScrub,
    required this.onCommit,
  });

  final PlayerTransport transport;
  final double? scrub;
  final ValueChanged<double> onScrub;
  final ValueChanged<double> onCommit;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: transport.player.position,
      builder: (context, _, _) {
        final pos = transport.position;
        final dur = transport.duration;
        final frac =
            scrub ??
            (dur.inMilliseconds > 0
                ? (pos.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0)
                : 0.0);
        final shown = scrub != null ? dur * scrub! : pos;
        final time = TextStyle(
          color: context.tones.dim,
          fontSize: 12,
          fontFeatures: [FontFeature.tabularFigures()],
        );
        return Column(
          children: [
            SizedBox(
              height: 32,
              child: Slider(
                value: frac,
                onChanged: dur > Duration.zero ? onScrub : null,
                onChangeEnd: dur > Duration.zero ? onCommit : null,
              ),
            ),
            SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                children: [
                  Text(fmtTime(shown), style: time),
                  Text(fmtTime(dur), style: time),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _QueuePill extends StatelessWidget {
  const _QueuePill({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Tooltip(
      message: 'Playback Queue',
      child: Material(
        color: accent.withValues(alpha: 0.14),
        shape: StadiumBorder(
          side: BorderSide(color: context.tones.tintEdge(accent)),
        ),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.queue_music_rounded, color: accent, size: 17),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    'Queue',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: context.tones.text,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// now_playing.py `_dynamism_badge`: shown while Dynamism boosts the track.
class _DynamismBadge extends StatelessWidget {
  const _DynamismBadge({required this.boostDb});
  final double boostDb;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: context.warning.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(Tokens.radiusPill),
      ),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Icon(Icons.flash_on_rounded, color: context.warning, size: 14),
          const SizedBox(width: 6),
          Text(
            'DYNAMISM ACTIVE',
            style: TextStyle(
              color: context.warning,
              fontSize: 10,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            '|',
            style: TextStyle(
              color: context.warning.withValues(alpha: 0.2),
              fontSize: 10,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            '+${boostDb.toStringAsFixed(1)} dB',
            style: TextStyle(
              color: context.tones.text,
              fontSize: 10,
              fontWeight: FontWeight.w700,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// One fifth of Now playing's controls row (5.0 D2.7): the control is
/// centred in it, so the gaps between all five are equal. A control
/// without its own label gets an empty one, so the icons line up.
class _Fifth extends StatelessWidget {
  const _Fifth({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Center(
      child:
          child is _QualityButton ||
              child is _PlaysOnButton ||
              child is _LyricsButton
          ? child
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _ControlLabel('', color: context.tones.dim),
                child,
              ],
            ),
    ),
  );
}

/// Lyrics (5.1): shows the song's words in place of the artwork, "LYRICS"
/// above the icon, lit while they show.
class _LyricsButton extends StatelessWidget {
  const _LyricsButton({
    required this.on,
    required this.accent,
    required this.onTap,
  });
  final bool on;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = on ? accent : context.tones.dim;
    return Semantics(
      toggled: on,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ControlLabel('LYRICS', color: color),
          IconButton(
            icon: Icon(on ? Icons.lyrics_rounded : Icons.lyrics_outlined),
            iconSize: 20,
            color: color,
            tooltip: on ? 'Show the artwork' : 'Lyrics',
            onPressed: onTap,
          ),
        ],
      ),
    );
  }
}

/// The small label above a control, as AUTO-PLAY's.
class _ControlLabel extends StatelessWidget {
  const _ControlLabel(this.text, {required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 11),
    child: Text(
      text,
      textAlign: MediaQuery.textScalerOf(context).scale(8) > 8
          ? TextAlign.center
          : null,
      style: TextStyle(
        fontSize: 8,
        height: 11 / 8,
        fontWeight: FontWeight.w700,
        color: color,
      ),
    ),
  );
}

/// Quality (5.0 D2.7): which copy of the song plays, "FLAC 24/96" above
/// the icon. Opens the copies: on this phone, or streamed from a device
/// that has one, each with its size and where it is; one that can't play
/// greyed with why. A copy holds for this play only. A streamed song also
/// lists the streaming quality (5.3): a pick there holds for the songs
/// that follow, "AAC 320 · YOUR CHOICE" above the icon.
class _QualityButton extends StatefulWidget {
  const _QualityButton({required this.player, required this.accent});
  final PlayerController player;
  final Color accent;

  @override
  State<_QualityButton> createState() => _QualityButtonState();
}

typedef _QualityPick = ({
  FormatProfile quality,
  String title,
  String? detail,
  bool chosen,
});

typedef _Menus = ({List<CopyChoice> copies, QualityMenu? quality});

class _QualityButtonState extends State<_QualityButton> {
  String? _path;
  Future<_Menus>? _menus;

  Future<_Menus> _load({bool again = false}) {
    final p = widget.player, path = p.currentPath;
    if (again || path != _path || _menus == null) {
      _path = path;
      final ask = p.copyChoices, quality = p.qualityMenu;
      _menus = path.isEmpty
          ? Future.value((copies: const <CopyChoice>[], quality: null))
          : () async {
              final copies = ask == null
                  ? const <CopyChoice>[]
                  : await ask(path).catchError((_) => const <CopyChoice>[]);
              final menu = quality == null
                  ? null
                  : await quality(path).catchError((_) => null);
              return (copies: copies, quality: menu);
            }();
    }
    return _menus!;
  }

  Future<void> _open() async {
    final p = widget.player, path = p.currentPath;
    final menus = await _load(again: true);
    if (!mounted) return;
    setState(() {});
    final q = menus.quality;
    final pick = p.pickQuality;
    await showChoiceMenu(
      context,
      leadTitle: 'Stream at',
      lead: [
        if (q != null) ...[
          for (final e in q.picks)
            ChoiceEntry(
              title: e.title,
              detail: e.detail,
              icon: Icons.graphic_eq_rounded,
              chosen: e.chosen,
              onChoose: pick == null
                  ? null
                  : () async {
                      await pick(path, e.quality);
                      if (mounted) setState(() => _menus = null);
                    },
            ),
          if (q.yours)
            ChoiceEntry(
              title: 'Back to the setting',
              detail: q.setting,
              icon: Icons.settings_backup_restore_rounded,
              onChoose: pick == null
                  ? null
                  : () async {
                      await pick(path, null);
                      if (mounted) setState(() => _menus = null);
                    },
            ),
        ],
      ],
      leadNote:
          'Holds for the songs after this too, until you change '
          'networks between Wi-Fi and mobile data.',
      title: 'Play from',
      note: 'For this play only.',
      entries: [
        for (final c in menus.copies)
          ChoiceEntry(
            title: c.title,
            detail: c.detail,
            icon: c.copy.here
                ? Icons.smartphone_rounded
                : Icons.cloud_download_outlined,
            chosen: c.chosen,
            why: c.why,
            onChoose: p.chooseCopy == null
                ? null
                : () async {
                    await p.chooseCopy!(path, c);
                    if (mounted) setState(() => _menus = null);
                  },
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_Menus>(
    future: _load(),
    builder: (context, snap) {
      final list = snap.data?.copies ?? const <CopyChoice>[];
      final q = snap.data?.quality;
      CopyChoice? now;
      for (final c in list) {
        if (c.chosen) now = c;
      }
      String? streamsAt;
      for (final e in q?.picks ?? const <_QualityPick>[]) {
        if (e.chosen) streamsAt = e.title;
      }
      final label = q != null && q.yours && streamsAt != null
          ? '$streamsAt · your choice'
          : now?.title ?? streamsAt ?? 'Quality';
      final choice = q != null || list.where((c) => c.playable).length > 1;
      final color = choice ? widget.accent : context.tones.dim;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ControlLabel(label.toUpperCase(), color: color),
          IconButton(
            icon: const Icon(Icons.high_quality_outlined),
            iconSize: 20,
            color: color,
            tooltip: 'Quality: which copy plays, and at what quality',
            onPressed: widget.player.copyChoices == null ? null : _open,
          ),
        ],
      );
    },
  );
}

List<PlayPlace> _placesOf(PlayerController player) =>
    player.playPlaces?.call() ??
    const <PlayPlace>[
      (name: 'This phone', detail: 'Plays here', here: true, why: null),
    ];

/// The Plays on menu: this phone and each Companion it can play on.
Future<void> openPlaysOn(BuildContext context, PlayerController player) async {
  await player.refreshPlaces?.call();
  if (!context.mounted) return;
  final on = player.computer?.on;
  await showChoiceMenu(
    context,
    title: 'Plays on',
    entries: [
      for (final x in _placesOf(player))
        ChoiceEntry(
          title: x.name,
          detail: x.detail,
          icon: x.here ? Icons.smartphone_rounded : Icons.computer_rounded,
          chosen: on == null ? x.here : !x.here && x.name == on,
          why: x.why,
          onChoose: player.playOn == null
              ? null
              : () async {
                  final err = await player.playOn!(x);
                  if (err != null) player.say(err);
                },
        ),
    ],
  );
}

/// Plays on (5.0 D2.7): where songs play, "PHONE" above the icon. Opens
/// this phone and each Companion; a server never appears (nothing plays
/// there).
class _PlaysOnButton extends StatelessWidget {
  const _PlaysOnButton({required this.player, required this.accent});
  final PlayerController player;
  final Color accent;

  List<PlayPlace> get _places => _placesOf(player);

  Future<void> _open(BuildContext context) => openPlaysOn(context, player);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: player.computer ?? const _Never(),
    builder: (context, _) {
      final on = player.computer?.on;
      final others = _places.where((x) => !x.here).length;
      final color = on != null || others > 0 ? accent : context.tones.dim;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ControlLabel(on == null ? 'PHONE' : 'COMPUTER', color: color),
          IconButton(
            icon: Icon(
              on == null
                  ? Icons.speaker_group_outlined
                  : Icons.computer_rounded,
            ),
            iconSize: 20,
            color: color,
            tooltip: on == null ? 'Plays on' : 'Plays on $on',
            onPressed: () => _open(context),
          ),
        ],
      );
    },
  );
}

/// A listenable that never changes, for a player with no computer.
class _Never implements Listenable {
  const _Never();
  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}
}

/// Playing on a Companion (5.3 H1): one line under the title, "Playing on
/// Studio Mac" or "Reconnecting to Studio Mac". The main controls already
/// drive the computer; tapping the line opens Plays on, where "This phone"
/// takes the music back.
class PlayingOnLine extends StatelessWidget {
  const PlayingOnLine({
    super.key,
    required this.player,
    required this.remote,
    required this.accent,
  });
  final PlayerController player;
  final ComputerRemote remote;
  final Color accent;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: remote,
    builder: (context, _) {
      final on = remote.on;
      if (on == null) return const SizedBox.shrink();
      final text = remote.reconnecting
          ? 'Reconnecting to $on'
          : 'Playing on $on';
      return Center(
        child: TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: accent,
            visualDensity: VisualDensity.compact,
            textStyle: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          icon: const Icon(Icons.computer_rounded, size: 16),
          label: Text(text),
          onPressed: () => openPlaysOn(context, player),
        ),
      );
    },
  );
}

/// Shuffle | Auto-Play as one switch with three states: off, or either side.
/// The player already keeps the two apart (Shuffle turns Auto-Play off and
/// back), so one thumb shows which is on. Tap a side to turn it on and slide
/// the thumb there; tap the lit side to go back to the queue in order. A
/// fling across the switch moves the thumb too. Auto-Play's side keeps the
/// old chain button's extras: an amber dot while some tracks lack acoustic
/// features, and a long press (or a tap while nothing is analysed) opens the
/// coverage sheet with the Analyse button.
class _PlayModeSwitch extends StatelessWidget {
  const _PlayModeSwitch({
    required this.player,
    required this.autoplay,
    required this.accent,
  });

  final PlayerController player;
  final AutoPlay? autoplay;
  final Color accent;

  static const double _seg = 44;
  static const double _pad = 3;

  @override
  Widget build(BuildContext context) {
    final ap = autoplay;
    final lib = ap?.library is LibraryController
        ? ap!.library as LibraryController
        : null;
    final apOn = ap?.enabled ?? false;
    final shufOn = !apOn && player.shuffle;
    final apAvailable = ap != null && ap.library.stationsAvailable;
    final missing = lib?.dspMissing ?? 0;
    final on = apOn ? 1 : (shufOn ? 0 : -1);

    void openSheet() {
      if (ap == null || lib == null) return;
      _showAutoPlaySheet(context, ap, lib, accent);
    }

    void shuffle(bool want) {
      if (want == shufOn) return;
      Haptics.current?.trigger('select');
      if (want != player.shuffle) {
        player.toggleShuffle(); // turning on also turns Auto-Play off
      } else if (want) {
        ap?.setMode(false);
      }
    }

    void autoPlay(bool want) {
      if (ap == null) return;
      if (!apAvailable && want) return openSheet();
      if (want == ap.enabled) return;
      Haptics.current?.trigger('select');
      ap.setMode(want);
      player.say(
        want
            ? 'Auto-play on. Your queue is on hold.'
            : 'Auto-play off. Back to your queue.',
      );
    }

    final label = switch (on) {
      1 => 'AUTO-PLAY',
      0 => 'SHUFFLE',
      _ => 'IN ORDER',
    };

    Widget side({
      required IconData icon,
      required bool lit,
      required String name,
      required String hint,
      required VoidCallback onTap,
      VoidCallback? onLongPress,
      bool dim = false,
      bool dot = false,
    }) => Semantics(
      button: true,
      toggled: lit,
      label: name,
      hint: hint,
      excludeSemantics: true,
      child: Tooltip(
        message: name,
        child: InkResponse(
          onTap: onTap,
          onLongPress: onLongPress,
          radius: 24,
          child: SizedBox(
            width: _seg,
            height: 48,
            child: Stack(
              alignment: Alignment.center,
              clipBehavior: Clip.none,
              children: [
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  child: Icon(
                    icon,
                    key: ValueKey(lit),
                    size: 19,
                    color: lit
                        ? context.tones.bg
                        : context.tones.dim.withValues(alpha: dim ? 0.55 : 1),
                  ),
                ),
                if (dot)
                  Positioned(
                    top: 13,
                    right: 8,
                    child: Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: context.warning,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    final hasAp = ap != null;
    final width = _seg * (hasAp ? 2 : 1) + _pad * 2;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _ControlLabel(label, color: on >= 0 ? accent : context.tones.dim),
        GestureDetector(
          // A fling across the pill: right turns Auto-Play on, left Shuffle.
          onHorizontalDragEnd: hasAp
              ? (d) {
                  final v = d.primaryVelocity ?? 0;
                  if (v > 200 && !apOn) autoPlay(true);
                  if (v < -200 && !shufOn) shuffle(true);
                }
              : null,
          child: SizedBox(
            width: width,
            height: 48,
            child: Stack(
              alignment: Alignment.center,
              children: [
                // The track.
                Container(
                  width: width,
                  height: 34,
                  decoration: BoxDecoration(
                    color: context.tones.surface2,
                    borderRadius: BorderRadius.circular(17),
                    border: Border.all(color: context.tones.border),
                  ),
                ),
                // The thumb: slides under the side that's on, shrinks away
                // when neither is.
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  left: _pad + (on == 1 ? _seg : 0),
                  top: 10,
                  width: _seg,
                  height: 28,
                  child: AnimatedScale(
                    scale: on >= 0 ? 1 : 0.4,
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    child: AnimatedOpacity(
                      opacity: on >= 0 ? 1 : 0,
                      duration: const Duration(milliseconds: 160),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: accent,
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    side(
                      icon: Icons.shuffle_rounded,
                      lit: shufOn,
                      name: 'Shuffle',
                      hint: shufOn
                          ? 'Back to your queue in order'
                          : 'Play the whole library shuffled',
                      onTap: () => shuffle(!shufOn),
                    ),
                    if (hasAp)
                      side(
                        icon: Icons.auto_awesome_rounded,
                        lit: apOn,
                        name: missing > 0
                            ? 'Auto-Play ($missing unanalysed)'
                            : 'Auto-Play',
                        hint: apOn
                            ? 'Back to your queue'
                            : 'Keep similar songs coming. Hold for details',
                        onTap: () => autoPlay(!apOn),
                        onLongPress: lib != null ? openSheet : null,
                        dim: !apAvailable,
                        dot: missing > 0 && !apOn,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

void _showAutoPlaySheet(
  BuildContext context,
  AutoPlay ap,
  LibraryController lib,
  Color accent,
) {
  showFrostedSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => ListenableBuilder(
      listenable: Listenable.merge([ap, lib, lib.analysis]),
      builder: (ctx, _) {
        final total = lib.dspTotal;
        final missing = lib.dspMissing;
        final analysed = lib.dspAnalysed;
        final ratio = total > 0 ? (analysed / total).clamp(0.0, 1.0) : 0.0;
        final analysis = lib.analysis;
        final available = lib.stationsAvailable;

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.link_rounded, color: accent, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Auto-Play & Acoustic Index',
                        style: TextStyle(
                          color: ctx.tones.text,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (available)
                      AppSwitch(
                        value: ap.enabled,
                        onChanged: (v) => ap.setMode(v),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        total == 0
                            ? 'No tracks in library yet'
                            : '$analysed of $total tracks indexed',
                        style: TextStyle(
                          color: ctx.tones.text,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      missing == 0 && total > 0
                          ? '100% Ready'
                          : '$missing missing',
                      style: TextStyle(
                        color: missing == 0 && total > 0
                            ? ctx.success
                            : ctx.warning,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: analysis.running ? analysis.progress : ratio,
                    minHeight: 5,
                    color: missing == 0 && total > 0 ? ctx.success : accent,
                    backgroundColor: ctx.tones.surface2,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  analysis.running
                      ? (analysis.status.isEmpty
                            ? 'Analysing acoustic features…'
                            : analysis.status)
                      : missing > 0
                      ? 'Unanalysed tracks are skipped by Auto-Play until their acoustic features are computed.'
                      : 'Every track in your library is ready for Auto-Play recommendations.',
                  style: TextStyle(color: ctx.tones.dim, fontSize: 12),
                ),
                if (analysis.running || (missing > 0 && lib.canWrite)) ...[
                  const SizedBox(height: 16),
                  if (analysis.running)
                    OutlinedButton.icon(
                      icon: const Icon(Icons.close_rounded, size: 17),
                      label: const Text('Cancel Analysis'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: ctx.danger,
                        side: BorderSide(color: ctx.tones.tintEdge(ctx.danger)),
                      ),
                      onPressed: analysis.cancel,
                    )
                  else
                    FilledButton.icon(
                      icon: const Icon(Icons.graphic_eq_rounded, size: 18),
                      label: Text(
                        'Analyse $missing Track${missing == 1 ? '' : 's'} Now',
                      ),
                      style: FilledButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: ctx.tones.bg,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      onPressed: () {
                        lib.analyseLibrary().ignore();
                        Navigator.pop(ctx);
                      },
                    ),
                ],
              ],
            ),
          ),
        );
      },
    ),
  );
}
