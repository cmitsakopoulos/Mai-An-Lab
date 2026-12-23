import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:mai_an_core/catalogue.dart'
    show CopyChoice, FormatProfile, QualityMenu;

import '../../library/playlist_actions.dart';
import '../../settings/friend_cards_ui.dart' show cardFriends, sendToFriend;
import '../../stream/stream_path.dart' show streamedSong;
import '../../sync/friends_phone.dart' show PhoneFriends;
import '../../ui/choice_menu.dart';
import '../../ui/frost.dart';
import '../../ui/tokens.dart';
import '../computer_remote.dart';
import '../player_controller.dart';
import 'artwork.dart';
import 'live_rate.dart';
import 'player_transport.dart';

/// Quality (5.0 D2.7): which copy of the song plays, "FLAC 24/96" under
/// the cover, and how much it takes right now if that varies. Opens the copies: on this phone, or streamed from a device
/// that has one, each with its size and where it is; one that can't play
/// greyed with why. A copy holds for this play only. A streamed song also
/// lists the streaming quality (5.3): a pick there holds for the songs
/// that follow, "AAC 320 · your choice".
class QualityButton extends StatefulWidget {
  const QualityButton({super.key, required this.player, required this.accent});
  final PlayerController player;
  final Color accent;

  @override
  State<QualityButton> createState() => _QualityButtonState();
}

typedef _QualityPick = ({
  FormatProfile quality,
  String title,
  String? detail,
  bool chosen,
});

typedef _Menus = ({List<CopyChoice> copies, QualityMenu? quality});

class _QualityButtonState extends State<QualityButton> {
  late final _rate = LiveRate(widget.player);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Not under a menu or another page.
    _rate.active = ModalRoute.isCurrentOf(context) ?? true;
  }

  @override
  void dispose() {
    _rate.dispose();
    super.dispose();
  }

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
      final can = widget.player.copyChoices != null;
      final color = can && choice ? widget.accent : context.tones.dim;
      return _Reach(
        child: Semantics(
          button: can,
          label: 'Quality: $label',
          excludeSemantics: true,
          child: InkWell(
            onTap: can ? _open : null,
            borderRadius: BorderRadius.circular(Tokens.radiusChip),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // Dynamism lifts this song: a mark that takes no room of
                  // its own. The amount is in the song's menu.
                  ValueListenableBuilder(
                    valueListenable: widget.player.loudnessBoost,
                    builder: (context, boost, _) => boost > 0
                        ? Icon(
                            Icons.flash_on_rounded,
                            size: 14,
                            color: context.warning,
                          )
                        : const SizedBox.shrink(),
                  ),
                  Flexible(
                    child: _QualityText(
                      label: label,
                      rate: _rate,
                      style: TextStyle(
                        color: color,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// "FLAC 16/44.1 · 874 kbps": the second half only while it says something.
class _QualityText extends StatelessWidget {
  const _QualityText({
    required this.label,
    required this.rate,
    required this.style,
  });

  final String label;
  final LiveRate rate;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: rate,
    builder: (context, now, _) => AnimatedSize(
      duration: Tokens.motionBase,
      curve: Tokens.curveIn,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              // "MP3 245" names the average; the number now takes its place.
              now == null ? label : label.replaceFirst(RegExp(r' \d+$'), ''),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
          if (now != null) ...[
            Text(' · ', style: style),
            // The page behind doesn't repaint with the digits.
            RepaintBoundary(child: RollingNumber(now, style: style)),
            Text(' kbps', style: style),
          ],
        ],
      ),
    ),
  );
}

/// Takes taps a little above itself too, over the end of the cover: the line
/// stands close to it, and would be hard to hit otherwise.
class _Reach extends SingleChildRenderObjectWidget {
  const _Reach({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderReach();
}

class _RenderReach extends RenderProxyBox {
  static const _above = 14.0;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      super.hitTest(
        result,
        position: position.dy < 0 && position.dy >= -_above
            ? Offset(position.dx, 0)
            : position,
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

/// What else can be done with the playing song, and its whole name: the
/// player's title is cut after two lines.
Future<void> openSongMenu(BuildContext context, PlayerController player) {
  final page = context;
  return showFrostedSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) => ListenableBuilder(
      listenable: Listenable.merge([
        player,
        ?player.computer,
        player.loudnessBoost,
      ]),
      builder: (sheet, _) {
        final transport = PlayerTransport(player);
        final lists = PlaylistActions.current;
        final friends = PhoneFriends.active;
        final album = transport.album ?? '';
        final boost = player.loudnessBoost.value;
        void then(void Function() act) {
          Navigator.pop(sheet);
          act();
        }

        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: MediaMenuCard(
                    child: Row(
                      children: [
                        Artwork(
                          path: transport.art,
                          size: 56,
                          radius: Tokens.radiusThumb,
                          placeholder: Icons.music_note_rounded,
                          placeholderSize: 26,
                          cacheWidth: 192,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                transport.title ?? 'Unknown',
                                style: TextStyle(
                                  color: sheet.tones.text,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                transport.artist ?? '',
                                style: TextStyle(
                                  color: sheet.tones.dim,
                                  fontSize: 13,
                                ),
                              ),
                              if (album.isNotEmpty)
                                Text(
                                  album,
                                  style: TextStyle(
                                    color: sheet.tones.dim,
                                    fontSize: 13,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (lists != null && lists.canWrite)
                  MenuRow(
                    icon: Icons.playlist_add_rounded,
                    title: 'Add to playlist',
                    onTap: () => then(() => lists.addPlaying(page)),
                  ),
                if (friends != null &&
                    player.currentPath.isNotEmpty &&
                    cardFriends(friends).isNotEmpty)
                  MenuRow(
                    icon: Icons.send_rounded,
                    title: 'Send to a friend',
                    onTap: () => then(
                      () => sendToFriend(
                        page,
                        friends,
                        path: player.currentPath,
                        songUid: streamedSong(player.currentPath),
                        what: '“${player.queue.current?.title ?? 'This song'}”',
                        startMs: player.position.value.inMilliseconds,
                      ),
                    ),
                  ),
                if (boost > 0)
                  ListTile(
                    leading: Icon(Icons.flash_on_rounded, color: sheet.warning),
                    title: const Text('Dynamism is on'),
                    subtitle: Text(
                      'Plays this song ${boost.toStringAsFixed(1)} dB louder',
                      style: TextStyle(color: sheet.tones.dim, fontSize: 12),
                    ),
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        );
      },
    ),
  );
}
