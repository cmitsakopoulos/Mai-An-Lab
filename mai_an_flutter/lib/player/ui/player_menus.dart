import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart'
    show CopyChoice, FormatProfile, QualityMenu, StreamQuality;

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
import 'quality_morph.dart';
import 'stream_says.dart';

/// Quality (5.0 D2.7): a small pill at the top right of Plays on, with the
/// copy of the song that plays, "FLAC 24/96", and how much it takes right now
/// if that varies. Opens the copies: on this phone, or streamed from a device
/// that has one, each with its size and where it is; one that can't play
/// greyed with why. A copy holds for this play only. A streamed song shows
/// first what plays now, then Original and Optimised (5.3): a pick there
/// holds for the songs that follow, and the pill is marked while it does.
/// While a copy is made the pill itself turns from the one into the other
/// ([QualityMorph]); what goes on is in words at the top of the menu.
class QualityButton extends StatefulWidget {
  const QualityButton({super.key, required this.player, required this.accent});
  final PlayerController player;
  final Color accent;

  /// Above and under the pill, where a tap still counts.
  static const reach = 9.0;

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
  late final _says = StreamSays(widget.player);

  /// The menu is over the page: it shows how the song does, live.
  bool _menuUp = false;

  @override
  void initState() {
    super.initState();
    widget.player.streamChanges?.addListener(_changed);
  }

  /// Another copy streams now, or the quality was picked elsewhere.
  void _changed() {
    if (mounted) setState(() => _menus = null);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Not under a menu or another page.
    _rate.active = ModalRoute.isCurrentOf(context) ?? true;
    _watch();
  }

  void _watch() =>
      _says.active = _menuUp || (ModalRoute.isCurrentOf(context) ?? true);

  @override
  void dispose() {
    _retry?.cancel();
    _says.dispose();
    widget.player.streamChanges?.removeListener(_changed);
    _rate.dispose();
    super.dispose();
  }

  String? _path;
  Future<_Menus>? _menus;

  /// Asks again for a song nothing was found for: the library may still be
  /// opening, or a lookup failed. A few times, further and further apart.
  Timer? _retry;
  int _tries = 0;
  static const _mostTries = 5;

  Future<_Menus> _load({bool again = false}) {
    final path = widget.player.currentPath;
    if (path != _path) _tries = 0;
    if (again || path != _path || _menus == null) {
      _path = path;
      _retry?.cancel();
      _menus = _ask(path);
    }
    return _menus!;
  }

  Future<_Menus> _ask(String path) async {
    final p = widget.player, ask = p.copyChoices, menu = p.qualityMenu;
    var copies = const <CopyChoice>[];
    QualityMenu? quality;
    if (path.isEmpty) return (copies: copies, quality: quality);
    try {
      if (ask != null) copies = await ask(path);
    } catch (e) {
      debugPrint('Looking up the copies failed: $e');
    }
    try {
      if (menu != null) quality = await menu(path);
    } catch (e) {
      debugPrint('Looking up the streaming quality failed: $e');
    }
    if (mounted &&
        path == _path &&
        ask != null &&
        copies.isEmpty &&
        quality == null &&
        _tries < _mostTries) {
      _retry?.cancel();
      _retry = Timer(Duration(seconds: 2 << _tries++), () {
        if (mounted) setState(() => _menus = null);
      });
    }
    return (copies: copies, quality: quality);
  }

  /// The menu was asked for and isn't up yet.
  bool _opening = false;

  /// Opens a menu once; the pill dims while what goes in it is looked up,
  /// which takes a moment when a computer has to be asked.
  Future<void> _openOnce(Future<void> Function() open) async {
    if (_opening || _menuUp) return;
    setState(() => _opening = true);
    try {
      await open();
    } finally {
      _opening = _menuUp = false;
      if (mounted) {
        setState(() {});
        _watch();
      }
    }
  }

  void _shows() => setState(() {
    _opening = false;
    _menuUp = true;
  });

  List<ChoiceEntry> _qualities(
    QualityMenu? q,
    VoidCallback? Function(FormatProfile? f) choose,
  ) => [
    if (q != null) ...[
      for (final e in q.picks)
        ChoiceEntry(
          title: e.title,
          detail: e.detail,
          icon: e.quality == FormatProfile.original
              ? Icons.graphic_eq_rounded
              : Icons.bolt_rounded,
          chosen: e.chosen,
          onChoose: choose(e.quality),
        ),
      if (q.yours)
        ChoiceEntry(
          title: 'Let the app choose',
          detail: q.setting,
          icon: Icons.settings_backup_restore_rounded,
          onChoose: choose(null),
        ),
    ],
  ];

  static const _copiesTitle = 'Play this song from';
  static const _copiesNote = 'For this play only.';

  /// The menu for the song the computer plays: the same choices, made there.
  Future<void> _openThere(ComputerRemote computer) async {
    final song = computer.now?['path'];
    final found = await computer.choices();
    if (!mounted || found == null || !computer.active) return;
    final n = computer.now, q = found.quality, name = computer.on;
    // The next song started while the computer was asked.
    if (n?['path'] != song) return;
    final streams = n?['from'] == 'phone' || n?['from'] == 'computer';
    final label = [
      n?['label'],
      (n?['format'] as String?)?.toUpperCase(),
    ].whereType<String>().where((s) => s.isNotEmpty).firstOrNull;
    final holder = n?['holder'];
    final copies = found.copies;
    final others = copies.length > 1 || copies.where((c) => c.chosen).isEmpty;
    _shows();
    await showChoiceMenu(
      context,
      live: _says,
      liveText: () => computer.active && computer.now?['path'] == song
          ? _says.value.full
          : null,
      head: (
        over: 'Playing on $name',
        title: [
          if (n?['optimised'] == true) 'Optimised' else if (streams) 'Original',
          ?label,
        ].join(' · '),
        detail: !streams
            ? 'From $name'
            : holder == computer.phoneName
            ? 'From this phone'
            : holder is String && holder.isNotEmpty
            ? 'From $holder'
            : null,
      ),
      lead: _qualities(
        q,
        (f) =>
            () => unawaited(computer.pickQuality(f)),
      ),
      leadNote: q != null
          ? q.yours
                ? 'Your choice for $name, for the next songs too, until the '
                      'network changes.'
                : 'Chosen for you. ${q.setting}.'
          : others
          ? null
          : 'The song\'s own file, and the only copy.',
      title: _copiesTitle,
      note: _copiesNote,
      entries: [
        if (others)
          for (final c in copies)
            ChoiceEntry(
              title: c.title,
              detail: c.detail,
              icon: c.phone ? Icons.smartphone_rounded : Icons.computer_rounded,
              chosen: c.chosen,
              why: c.why,
              onChoose: () => unawaited(computer.pickCopy(c)),
            ),
      ],
    );
  }

  Future<void> _open() async {
    final p = widget.player, path = p.currentPath;
    final menus = await _load(again: true);
    if (!mounted) return;
    final q = menus.quality;
    final pick = p.pickQuality;
    VoidCallback? choose(FormatProfile? f) => pick == null
        ? null
        : () async {
            await pick(path, f);
            if (mounted) setState(() => _menus = null);
          };
    final now = menus.copies.where((c) => c.chosen).firstOrNull;
    final as = p.streamsAs?.call(path);
    _shows();
    await showChoiceMenu(
      context,
      live: _says,
      // Not the next song's, when that starts with the menu open.
      liveText: () => p.currentPath == path ? _says.value.full : null,
      head: now == null
          ? null
          : (
              over: 'Playing now',
              title: as != null
                  ? 'Optimised · $as'
                  : now.copy.here || q == null
                  ? now.title
                  : 'Original · ${now.title}',
              detail: now.copy.here
                  ? 'From this phone'
                  : 'From ${now.copy.deviceName}',
            ),
      lead: _qualities(q, choose),
      leadNote: q == null
          ? null
          : q.yours
          ? 'Your choice, for the next songs too, until you change networks '
                'between Wi-Fi and mobile data.'
          : 'Chosen for you. ${q.setting}.',
      title: _copiesTitle,
      note: _copiesNote,
      entries: [
        // One copy, already playing, is no choice.
        if (menus.copies.length > 1 || now == null)
          for (final c in menus.copies)
            ChoiceEntry(
              title: c.title,
              detail: c.detail,
              icon: c.copy.here
                  ? Icons.smartphone_rounded
                  : Icons.computer_rounded,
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
  Widget build(BuildContext context) {
    // The phone's own queue waits: what the computer plays is the
    // computer's to say, and a pick is made there.
    if (PlayerTransport(widget.player).remote case final computer?) {
      final now = computer.now;
      final label = [
        if (now?['optimised'] == true) 'Optimised',
        now?['label'],
        now?['format'],
      ].whereType<String>().where((s) => s.isNotEmpty).firstOrNull;
      return _pill(
        context,
        label: label ?? 'Quality',
        song: now?['path'],
        from: switch (now?['stream']) {
          {'file': final String file} => file,
          _ => (now?['format'] as String?)?.toUpperCase(),
        },
        yours: computer.picked,
        color: computer.picked
            ? widget.accent
            : computer.canPick
            ? context.tones.text.withValues(alpha: .82)
            : context.tones.dim,
        onTap: computer.canPick
            ? () => _openOnce(() => _openThere(computer))
            : null,
      );
    }
    return _here();
  }

  Widget _here() => FutureBuilder<_Menus>(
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
      final yours = q != null && q.yours && streamsAt != null;
      // What plays, in the words of the menu: a file streamed as it is says
      // which it is.
      final label = widget.player.streamsAs?.call(_path ?? '') != null
          ? StreamQuality.words(StreamQuality.optimised)
          : now?.title ?? streamsAt ?? 'Quality';
      final choice = q != null || list.where((c) => c.playable).length > 1;
      final can = widget.player.copyChoices != null;
      // Quiet beside the controls; lit only by a choice of one's own.
      final color = yours
          ? widget.accent
          : can && choice
          ? context.tones.text.withValues(alpha: .82)
          : context.tones.dim;
      return _pill(
        context,
        label: label,
        song: _path,
        from: now?.title,
        color: color,
        yours: yours,
        onTap: can ? () => _openOnce(_open) : null,
      );
    },
  );

  Widget _pill(
    BuildContext context, {
    required String label,
    required Color color,
    Object? song,
    String? from,
    bool yours = false,
    VoidCallback? onTap,
  }) {
    final style = TextStyle(
      color: color,
      fontSize: 11,
      height: 1.2,
      fontWeight: FontWeight.w600,
    );
    final settled = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (yours)
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Icon(Icons.tune_rounded, size: 11, color: color),
          ),
        _QualityText(label: label, rate: _rate, style: style),
      ],
    );
    return ValueListenableBuilder(
      valueListenable: _says,
      builder: (context, says, _) => Semantics(
        button: onTap != null,
        label: [
          yours ? 'Quality: $label, your choice' : 'Quality: $label',
          ?says.full,
        ].join('. '),
        onTap: onTap,
        excludeSemantics: true,
        child: GestureDetector(
          // All of its box takes the tap; the pill in it is smaller.
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Align(
            alignment: Alignment.centerLeft,
            widthFactor: 1,
            heightFactor: 1,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                vertical: QualityButton.reach,
              ),
              child: AnimatedOpacity(
                opacity: _opening ? .45 : 1,
                duration: Tokens.motionBase,
                // A long one gives a little on a narrow phone.
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: QualityMorph(
                    key: ValueKey(song),
                    stage: says.stage,
                    from: from,
                    to: label,
                    style: style,
                    accent: widget.accent,
                    child: settled,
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
      alignment: Alignment.centerLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            // "MP3 245" names the average; the number now takes its place.
            now == null ? label : label.replaceFirst(RegExp(r' \d+$'), ''),
            maxLines: 1,
            style: style,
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

List<PlayPlace> _placesOf(PlayerController player) =>
    player.playPlaces?.call() ??
    const <PlayPlace>[
      (
        name: 'This phone',
        detail: 'Move the music here',
        here: true,
        why: null,
      ),
    ];

bool _isOn(PlayPlace x, String? on) =>
    on == null ? x.here : !x.here && x.name == on;

/// The Plays on menu: this phone and each Companion it can play on.
Future<void> openPlaysOn(BuildContext context, PlayerController player) async {
  await player.refreshPlaces?.call();
  if (!context.mounted) return;
  final on = player.computer?.on;
  final says = StreamSays(player)..active = true;
  await showChoiceMenu(
    context,
    title: 'Plays on',
    live: says,
    liveText: () => says.value.full,
    entries: [
      for (final x in _placesOf(player))
        ChoiceEntry(
          title: x.name,
          // One line: where it plays now, why it can't, or what a tap does.
          detail: _isOn(x, on)
              ? (PlayerTransport(player).playing
                    ? 'Playing now'
                    : 'Songs play here')
              : x.why == null
              ? x.detail
              : null,
          icon: x.here ? Icons.smartphone_rounded : Icons.computer_rounded,
          chosen: _isOn(x, on),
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
  says.dispose();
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
      listenable: Listenable.merge([player, ?player.computer]),
      builder: (sheet, _) {
        final transport = PlayerTransport(player);
        final lists = PlaylistActions.current;
        final friends = PhoneFriends.active;
        final album = transport.album ?? '';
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
                const SizedBox(height: 8),
              ],
            ),
          ),
        );
      },
    ),
  );
}
