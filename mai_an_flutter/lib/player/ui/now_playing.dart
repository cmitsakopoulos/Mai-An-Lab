import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../library/library_controller.dart';
import '../../library/playlist_actions.dart';
import 'package:mai_an_core/catalogue.dart' show CopyChoice;

import '../../ui/app_switch.dart';
import '../../ui/choice_menu.dart';
import '../../ui/frost.dart';
import '../../ui/tokens.dart';
import '../autoplay.dart';
import '../computer_remote.dart';
import '../playback_backend.dart';
import '../player_controller.dart';
import 'artwork.dart';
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

  void _tapArt() {
    p.toggle();
    setState(() => _overlay = true);
    Future.delayed(const Duration(milliseconds: 600), () {
      if (mounted) setState(() => _overlay = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Scaffold(
      backgroundColor: Tokens.bg,
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onVerticalDragEnd: (d) {
          if ((d.primaryVelocity ?? 0) > 320) {
            Navigator.of(context).maybePop();
          }
        },
        child: ListenableBuilder(
          listenable: Listenable.merge([p, ?p.autoplay, ?p.autoplay?.library]),
          builder: (context, _) {
            final row = p.nowPlaying;
            final ap = p.autoplay;
            final similar = ap?.enabled ?? false;
            // update_meta: `value or "Unknown"`.
            String or(String? v) => (v == null || v.isEmpty) ? 'Unknown' : v;
            final title = or(row?.title);
            final artist = or(row?.artist);
            final album = or(row?.album);
            return ArtTint(
              path: p.art,
              fallback: accent,
              builder: (context, tint) => Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    child: BlurredArtBackdrop(path: p.art, tint: tint),
                  ),
                  LayoutBuilder(
                    builder: (context, box) {
                      final h = box.maxHeight;
                      final w = box.maxWidth;
                      final artSize = math
                          .min(w - 56, h * 0.40)
                          .clamp(140.0, 360.0);
                      final compactH = h < 700;
                      final hPad = Tokens.pagePad(context) + 8;
                      return SafeArea(
                        child: Padding(
                          padding: EdgeInsets.only(
                            top: compactH ? 4 : 10,
                            bottom: compactH ? 12 : 20,
                          ),
                          child: Column(
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(
                                  top: 8,
                                  bottom: 4,
                                ),
                                child: Container(
                                  width: 36,
                                  height: 5,
                                  decoration: BoxDecoration(
                                    color: Tokens.border,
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
                                      color: Tokens.dim,
                                      iconSize: 30,
                                      onPressed: () =>
                                          Navigator.of(context).pop(),
                                    ),
                                    const Spacer(),
                                    if (PlaylistActions.current case final pl?
                                        when pl.canWrite)
                                      IconButton(
                                        icon: const Icon(
                                          Icons.playlist_add_rounded,
                                        ),
                                        color: Tokens.dim,
                                        tooltip: 'Add to playlist',
                                        onPressed: () => pl.addPlaying(context),
                                      ),
                                    _QueuePill(
                                      onTap: () => QueueSheet.open(context, p),
                                    ),
                                  ],
                                ),
                              ),
                              const Spacer(),
                              SizedBox(
                                width: artSize,
                                height: artSize,
                                child: GestureDetector(
                                  onTap: _tapArt,
                                  onHorizontalDragEnd: (d) {
                                    final v = d.primaryVelocity ?? 0;
                                    if (v < -250) {
                                      p.next();
                                    } else if (v > 250) {
                                      p.previous();
                                    }
                                  },
                                  child: Hero(
                                    tag: 'now_playing_artwork',
                                    child: DecoratedBox(
                                      // update_play_similar: a 3 px border while
                                      // auto-play is on.
                                      position: DecorationPosition.foreground,
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(22),
                                        border: similar
                                            ? Border.all(
                                                color: accent,
                                                width: 3,
                                              )
                                            : null,
                                      ),
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(
                                            22,
                                          ),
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
                                              path: p.art,
                                              size: null,
                                              radius: 22,
                                              placeholder: Icons.album_rounded,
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
                                                  p.playing
                                                      ? Icons.pause
                                                      : Icons.play_arrow,
                                                  size: 64,
                                                  color: Tokens.text,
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
                              const Spacer(),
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
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Tokens.text,
                                        fontSize: 20,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      '$artist  ·  $album',
                                      textAlign: TextAlign.center,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Tokens.dim,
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
                                Padding(
                                  padding: EdgeInsets.fromLTRB(
                                    hPad,
                                    compactH ? 6 : 10,
                                    hPad,
                                    0,
                                  ),
                                  child: ComputerCard(
                                    remote: c,
                                    accent: accent,
                                  ),
                                ),
                              SizedBox(height: compactH ? 10 : 16),
                              Padding(
                                padding: EdgeInsets.symmetric(horizontal: hPad),
                                child: _Scrubber(
                                  player: p,
                                  scrub: _scrub,
                                  onScrub: (v) => setState(() => _scrub = v),
                                  onCommit: (v) {
                                    setState(() => _scrub = null);
                                    p.seek(p.duration * v);
                                  },
                                ),
                              ),
                              Padding(
                                padding: EdgeInsets.symmetric(horizontal: hPad),
                                // shuffle · quality · AUTO-PLAY · plays on ·
                                // repeat, each in an equal fifth (5.0 D2.7).
                                child: Row(
                                  children: [
                                    _Fifth(
                                      child: IconButton(
                                        icon: const Icon(Icons.shuffle_rounded),
                                        iconSize: 20,
                                        color: p.shuffle ? accent : Tokens.dim,
                                        tooltip: 'Shuffle',
                                        onPressed: p.toggleShuffle,
                                      ),
                                    ),
                                    _Fifth(
                                      child: _QualityButton(
                                        player: p,
                                        accent: accent,
                                      ),
                                    ),
                                    _Fifth(
                                      labelled: true,
                                      child: _AutoPlayButton(
                                        autoplay: ap,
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
                                            ? Tokens.dim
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
                                child: Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceEvenly,
                                  children: [
                                    IconButton(
                                      icon: const Icon(Icons.replay_10_rounded),
                                      color: accent,
                                      iconSize: 26,
                                      onPressed: () => p.seekBy(
                                        const Duration(seconds: -10),
                                      ),
                                    ),
                                    IconButton(
                                      icon: const Icon(
                                        Icons.skip_previous_rounded,
                                      ),
                                      color: Tokens.text,
                                      iconSize: 34,
                                      onPressed: p.previous,
                                    ),
                                    Container(
                                      width: 68,
                                      height: 68,
                                      decoration: const BoxDecoration(
                                        color: Tokens.surfaceElevated,
                                        shape: BoxShape.circle,
                                      ),
                                      child: IconButton(
                                        icon: Icon(
                                          p.playing
                                              ? Icons.pause_rounded
                                              : Icons.play_arrow_rounded,
                                        ),
                                        color: Tokens.text,
                                        iconSize: 38,
                                        onPressed: p.toggle,
                                      ),
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.skip_next_rounded),
                                      color: Tokens.text,
                                      iconSize: 34,
                                      onPressed: p.next,
                                    ),
                                    IconButton(
                                      icon: const Icon(
                                        Icons.forward_10_rounded,
                                      ),
                                      color: accent,
                                      iconSize: 26,
                                      onPressed: () =>
                                          p.seekBy(const Duration(seconds: 10)),
                                    ),
                                  ],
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

class _Scrubber extends StatelessWidget {
  const _Scrubber({
    required this.player,
    required this.scrub,
    required this.onScrub,
    required this.onCommit,
  });

  final PlayerController player;
  final double? scrub;
  final ValueChanged<double> onScrub;
  final ValueChanged<double> onCommit;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: player.position,
      builder: (context, pos, _) {
        final dur = player.duration;
        final frac =
            scrub ??
            (dur.inMilliseconds > 0
                ? (pos.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0)
                : 0.0);
        final shown = scrub != null ? dur * scrub! : pos;
        const time = TextStyle(
          color: Tokens.dim,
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
            Row(
              children: [
                Text(fmtTime(shown), style: time),
                const Spacer(),
                Text(fmtTime(dur), style: time),
              ],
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
        shape: StadiumBorder(side: BorderSide(color: Tokens.tintEdge(accent))),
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
                const Text(
                  'Queue',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Tokens.text,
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
      child: Row(
        mainAxisSize: MainAxisSize.min,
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
            style: const TextStyle(
              color: Tokens.text,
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
  const _Fifth({required this.child, this.labelled = false});
  final Widget child;
  final bool labelled;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Center(
      child: labelled || child is _QualityButton || child is _PlaysOnButton
          ? child
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const _ControlLabel('', color: Tokens.dim),
                child,
              ],
            ),
    ),
  );
}

/// The small label above a control, as AUTO-PLAY's.
class _ControlLabel extends StatelessWidget {
  const _ControlLabel(this.text, {required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 11,
    child: Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 8, fontWeight: FontWeight.w700, color: color),
    ),
  );
}

/// Quality (5.0 D2.7): which copy of the song plays, "FLAC 24/96" above
/// the icon. Opens the copies: on this phone, or streamed from a device
/// that has one, each with its size and where it is; one that can't play
/// greyed with why. A choice holds for this play only.
class _QualityButton extends StatefulWidget {
  const _QualityButton({required this.player, required this.accent});
  final PlayerController player;
  final Color accent;

  @override
  State<_QualityButton> createState() => _QualityButtonState();
}

class _QualityButtonState extends State<_QualityButton> {
  String? _path;
  Future<List<CopyChoice>>? _choices;

  Future<List<CopyChoice>> _load({bool again = false}) {
    final p = widget.player, path = p.currentPath;
    if (again || path != _path || _choices == null) {
      _path = path;
      final ask = p.copyChoices;
      _choices = path.isEmpty || ask == null
          ? Future.value(const <CopyChoice>[])
          : ask(path).catchError((_) => const <CopyChoice>[]);
    }
    return _choices!;
  }

  Future<void> _open() async {
    final p = widget.player, path = p.currentPath;
    final list = await _load(again: true);
    if (!mounted) return;
    setState(() {});
    await showChoiceMenu(
      context,
      title: 'Play from',
      note: 'For this play only.',
      entries: [
        for (final c in list)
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
                    if (mounted) setState(() => _choices = null);
                  },
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<CopyChoice>>(
    future: _load(),
    builder: (context, snap) {
      final list = snap.data ?? const <CopyChoice>[];
      CopyChoice? now;
      for (final c in list) {
        if (c.chosen) now = c;
      }
      final choice = list.where((c) => c.playable).length > 1;
      final color = choice ? widget.accent : Tokens.dim;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ControlLabel((now?.title ?? 'QUALITY').toUpperCase(), color: color),
          IconButton(
            icon: const Icon(Icons.high_quality_outlined),
            iconSize: 20,
            color: color,
            tooltip: 'Quality: which copy plays',
            onPressed: widget.player.copyChoices == null ? null : _open,
          ),
        ],
      );
    },
  );
}

/// Plays on (5.0 D2.7): where songs play, "PHONE" above the icon. Opens
/// this phone and each Companion; a server never appears (nothing plays
/// there).
class _PlaysOnButton extends StatelessWidget {
  const _PlaysOnButton({required this.player, required this.accent});
  final PlayerController player;
  final Color accent;

  List<PlayPlace> get _places =>
      player.playPlaces?.call() ??
      const <PlayPlace>[
        (name: 'This phone', detail: 'Plays here', here: true, why: null),
      ];

  Future<void> _open(BuildContext context) async {
    await player.refreshPlaces?.call();
    if (!context.mounted) return;
    final on = player.computer?.on;
    await showChoiceMenu(
      context,
      title: 'Plays on',
      entries: [
        for (final x in _places)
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

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: player.computer ?? const _Never(),
    builder: (context, _) {
      final on = player.computer?.on;
      final others = _places.where((x) => !x.here).length;
      final color = on != null || others > 0 ? accent : Tokens.dim;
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

/// Playing on a Companion (5.0 D2.9): what plays there, its controls, and
/// back to this phone.
class ComputerCard extends StatelessWidget {
  const ComputerCard({super.key, required this.remote, required this.accent});
  final ComputerRemote remote;
  final Color accent;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: remote,
    builder: (context, _) {
      final on = remote.on;
      if (on == null) return const SizedBox.shrink();
      final n = remote.now;
      final playing = n?['playing'] == true;
      final title = '${n?['title'] ?? ''}';
      return DecoratedBox(
        decoration: BoxDecoration(
          color: Tokens.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: accent.withValues(alpha: 0.5)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
          child: Row(
            children: [
              Icon(Icons.computer_rounded, size: 18, color: accent),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Playing on $on',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: accent,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (title.isNotEmpty)
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Tokens.dim, fontSize: 12),
                      ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.skip_previous_rounded),
                color: Tokens.text,
                tooltip: 'Previous on $on',
                onPressed: () => remote.cmd('previous'),
              ),
              IconButton(
                icon: Icon(
                  playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                ),
                color: Tokens.text,
                tooltip: playing ? 'Pause on $on' : 'Play on $on',
                onPressed: () => remote.cmd('toggle'),
              ),
              IconButton(
                icon: const Icon(Icons.skip_next_rounded),
                color: Tokens.text,
                tooltip: 'Next on $on',
                onPressed: () => remote.cmd('next'),
              ),
              IconButton(
                icon: const Icon(Icons.smartphone_rounded),
                color: accent,
                tooltip: 'Back to this phone',
                onPressed: remote.bringBack,
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// The chain: on/off toggle for auto-play with a subtle amber dot whenever some
/// tracks still lack acoustic features. Tapping when unavailable (0 analysed)
/// or long-pressing anytime opens a frosted sheet with exact coverage and a
/// 1-tap Analyse button.
class _AutoPlayButton extends StatelessWidget {
  const _AutoPlayButton({required this.autoplay, required this.accent});

  final AutoPlay? autoplay;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final ap = autoplay;
    final lib = ap?.library is LibraryController
        ? ap!.library as LibraryController
        : null;
    final on = ap?.enabled ?? false;
    final available = ap != null && ap.library.stationsAvailable;
    final missing = lib?.dspMissing ?? 0;
    final color = on ? accent : Tokens.dim;

    void openSheet() {
      if (ap == null || lib == null) return;
      _showAutoPlaySheet(context, ap, lib, accent);
    }

    return GestureDetector(
      onLongPress: lib != null ? openSheet : null,
      child: Opacity(
        opacity: available ? 1 : 0.55,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ControlLabel('AUTO-PLAY', color: color),
            Stack(
              clipBehavior: Clip.none,
              children: [
                IconButton(
                  icon: Icon(on ? Icons.link_rounded : Icons.link_off_rounded),
                  iconSize: 20,
                  color: color,
                  tooltip: missing > 0
                      ? 'Auto-Play ($missing unanalysed — hold for details)'
                      : 'Auto-Play',
                  onPressed: available
                      ? () {
                          final enabling = !ap.enabled;
                          ap.setMode(enabling);
                          ap.player.say(
                            enabling
                                ? 'Auto-play on. Your queue is on hold.'
                                : 'Auto-play off. Back to your queue.',
                          );
                        }
                      : (lib != null ? openSheet : null),
                ),
                if (missing > 0)
                  Positioned(
                    top: 7,
                    right: 7,
                    child: Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: context.warning,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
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
                    const Expanded(
                      child: Text(
                        'Auto-Play & Acoustic Index',
                        style: TextStyle(
                          color: Tokens.text,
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
                        style: const TextStyle(
                          color: Tokens.text,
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
                            ? context.success
                            : context.warning,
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
                    color: missing == 0 && total > 0 ? context.success : accent,
                    backgroundColor: Tokens.surface2,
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
                  style: const TextStyle(color: Tokens.dim, fontSize: 12),
                ),
                if (analysis.running || (missing > 0 && lib.canWrite)) ...[
                  const SizedBox(height: 16),
                  if (analysis.running)
                    OutlinedButton.icon(
                      icon: const Icon(Icons.close_rounded, size: 17),
                      label: const Text('Cancel Analysis'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: context.danger,
                        side: BorderSide(
                          color: Tokens.tintEdge(context.danger),
                        ),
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
                        foregroundColor: Colors.black,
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
