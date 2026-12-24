import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import '../../core/haptics.dart';
import '../../library/playlist_actions.dart';
import '../../library/song_cover.dart';
import '../../ui/choice_menu.dart';
import '../../ui/frost.dart';
import '../../ui/sliding_segmented.dart';
import '../../ui/tokens.dart';
import '../autoplay.dart';
import '../playback_backend.dart';
import '../player_controller.dart';
import '../queue_entry.dart';
import '../song_routes.dart';
import 'art_backdrop.dart';
import 'artwork.dart';
import 'cover_flight.dart';
import 'play_mode.dart';
import 'player_controls.dart';
import 'player_transport.dart';
import 'queue_road.dart';
import 'queue_times.dart';

enum _View { list, roadmap }

/// What plays next: the playing song, pinned, and every song after it in the
/// order they will play. Hold and drag to reorder, hold and let go for more,
/// swipe to remove. Or the same as a road, on the other side of the switch.
class QueueSheet extends StatefulWidget {
  const QueueSheet({super.key, required this.player});

  final PlayerController player;

  /// How long a removal can be taken back.
  @visibleForTesting
  static Duration undoFor = const Duration(seconds: 8);

  static Future<void> open(BuildContext context, PlayerController player) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        clipBehavior: Clip.antiAlias,
        // Opaque, unlike the app's glass sheets: it covers the page, and a
        // live blur behind a scrolling list is worked out again on every
        // frame. The cover, blurred once, stands in.
        backgroundColor: context.tones.bg,
        barrierColor: const Color(0x52000000),
        elevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(Tokens.radiusSheet),
          ),
        ),
        builder: (_) => QueueSheet(player: player),
      );

  @override
  State<QueueSheet> createState() => _QueueSheetState();
}

/// The headings between the rows of the list.
enum _Heading { next, autoplay, held }

class _QueueSheetState extends State<QueueSheet>
    with SingleTickerProviderStateMixin {
  PlayerController get player => widget.player;

  /// It opens on the side last used.
  static const _roadPref = 'queue_on_road';
  late _View _view = player.prefs.getBool(_roadPref)
      ? _View.roadmap
      : _View.list;

  /// Changing sides, the covers travel from the rows to the stops and back.
  late final AnimationController _fly;
  late final _flight = CoverFlight(_fly);

  void _look(_View view) {
    if (view == _view) return;
    _flight.leave(context);
    setState(() => _view = view);
    _times.active = view == _View.list;
    unawaited(player.prefs.set(_roadPref, view == _View.roadmap));
    if (MediaQuery.disableAnimationsOf(context)) return;
    _fly.forward(from: 0);
  }

  /// When the song playing ends, for the times in the list.
  late final _times = QueueTimes(player);

  /// The held song and how far the finger has gone since it came down: let go
  /// where it was picked up, a song shows its menu.
  QueueEntry? _picked;
  Offset _down = Offset.zero;
  double _strayed = 0;

  /// Made when the road is first looked at.
  SongRoutes? _routes;

  /// The removals the bar offers to take back, oldest first.
  final List<QueueUndo> _undo = [];
  Timer? _barTimer;

  /// What the player has to say. The app's own messages appear behind an open
  /// sheet, where nobody sees them.
  String? _message;
  late final StreamSubscription<String> _messages;

  @override
  void initState() {
    super.initState();
    _times.active = _view == _View.list;
    _fly = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
      value: 1,
    );
    _messages = player.messages.listen((m) {
      setState(() => _message = m);
      _startBar();
    });
  }

  @override
  void dispose() {
    _messages.cancel();
    _barTimer?.cancel();
    _routes?.dispose();
    _times.dispose();
    _fly.dispose();
    super.dispose();
  }

  void _startBar() {
    _barTimer?.cancel();
    // Reaching the bar with a screen reader takes longer than any timer.
    if (MediaQuery.accessibleNavigationOf(context)) return;
    _barTimer = Timer(QueueSheet.undoFor, _dropBar);
  }

  void _dropBar() {
    _barTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _undo.clear();
      _message = null;
    });
  }

  void _removed(QueueUndo? undo) {
    if (undo == null) return;
    setState(() {
      _undo.add(undo);
      _message = null;
    });
    _startBar();
  }

  void _takeBack() {
    // The last to go comes back first, so that each finds its place.
    for (final undo in _undo.reversed.toList()) {
      player.undoRemoval(undo);
    }
    _dropBar();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: MediaQuery.sizeOf(context).height,
      child: ListenableBuilder(
        listenable: Listenable.merge([
          player,
          ?player.computer,
          ?player.autoplay,
        ]),
        builder: (context, _) {
          final transport = PlayerTransport(player);
          final accent = controlAccent(context);
          return Stack(
            fit: StackFit.expand,
            children: [
              ArtBackdrop(path: transport.art, tint: accent),
              // Plain behind the road.
              AnimatedContainer(
                duration: Tokens.motionBase,
                color: context.tones.bg.withValues(
                  alpha: _view == _View.list ? .5 : 1,
                ),
              ),
              Material(
                type: MaterialType.transparency,
                child: SafeArea(
                  top: false,
                  child: LayoutBuilder(
                    builder: (context, box) =>
                        _layout(context, box, transport, accent),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _layout(
    BuildContext context,
    BoxConstraints box,
    PlayerTransport transport,
    Color accent,
  ) {
    final large = MediaQuery.textScalerOf(context).scale(13) > 17;
    final wide = box.maxWidth > box.maxHeight && box.maxWidth >= 480;
    // What stands above the list would leave it no room: it scrolls along.
    final along = large || box.maxHeight < 500;
    // The first is the playing one, unless the computer is playing something
    // this queue doesn't hold.
    final after = transport.upcoming
        .skip(transport.currentIndex == null ? 0 : 1)
        .toList();
    final top = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _handle(context),
        _heading(context, accent, large),
        // Where there is little room, the road gets it: these are on the
        // list's side too.
        if (_view == _View.list || !along || wide)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: QueueModes(player: player, accent: accent),
          ),
        if (_view == _View.list && transport.title != null)
          _Playing(
            player: player,
            transport: transport,
            accent: accent,
            onMenu: transport.remote == null ? _menuForPlaying : null,
          ),
      ],
    );
    final foot = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _bar(accent),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: _view == _View.list
              ? TransportRow(transport: transport, compact: true)
              : _roadButtons(transport, accent),
        ),
      ],
    );
    Widget main({Widget? header}) => _view == _View.roadmap
        ? player.queue.isEmpty && transport.remote == null
              ? _nothing(context, _playSomething)
              : _road(context)
        : _list(context, transport, after, accent, header);

    if (wide) {
      return Row(
        children: [
          Expanded(
            child: Column(
              children: [
                Expanded(child: SingleChildScrollView(child: top)),
                foot,
              ],
            ),
          ),
          Expanded(child: main()),
        ],
      );
    }
    final scrolls = along && _view == _View.list;
    return Column(
      children: [
        if (!scrolls) top,
        Expanded(child: main(header: scrolls ? top : null)),
        foot,
      ],
    );
  }

  // ── top ──────────────────────────────────────────────────────────────────

  Widget _handle(BuildContext context) => Semantics(
    button: true,
    label: 'Close the queue',
    child: InkResponse(
      onTap: () => Navigator.of(context).pop(),
      radius: 40,
      child: SizedBox(
        width: double.infinity,
        height: 28,
        child: Center(
          child: Container(
            width: 36,
            height: 5,
            decoration: BoxDecoration(
              color: context.tones.text.withValues(alpha: .32),
              borderRadius: BorderRadius.circular(3),
            ),
          ),
        ),
      ),
    ),
  );

  /// List or Roadmap, and what can be done with the queue as a whole.
  Widget _heading(BuildContext context, Color accent, bool large) {
    final actions = [
      if (PlaylistActions.current case final pl? when pl.canSaveQueue)
        IconButton(
          icon: const Icon(Icons.playlist_add_rounded),
          color: context.tones.text,
          iconSize: 24,
          tooltip: 'Save as playlist',
          onPressed: () => pl.saveQueue(context, openAfter: false),
        ),
      if (player.canClearNext)
        TextButton(
          onPressed: () => _removed(player.clearNext()),
          child: Text(
            'Clear',
            style: TextStyle(
              color: accent,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
    ];
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 2, actions.isEmpty ? 16 : 8, 4),
      child: large
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _switch(accent, large),
                Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: actions,
                ),
              ],
            )
          // As high without the buttons: nothing jumps when they go.
          : ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Row(
                children: [
                  Expanded(child: _switch(accent, large)),
                  if (actions.isNotEmpty) const SizedBox(width: 4),
                  ...actions,
                ],
              ),
            ),
    );
  }

  /// What is left to play, and what happens after that.
  static String _summary(PlayerController p, List<(int, QueueEntry)> after) {
    if (p.repeat == Repeat.one) return 'after this song stops repeating';
    var seconds = 0.0;
    var known = true;
    for (final (_, row) in after) {
      seconds += row.duration;
      known = known && row.duration > 0;
    }
    final minutes = (seconds / 60).round();
    return [
      '${after.length} song${after.length == 1 ? '' : 's'}',
      if (known && minutes > 0)
        minutes < 60
            ? '$minutes min'
            : '${minutes ~/ 60} h${minutes % 60 == 0 ? '' : ' ${minutes % 60} min'}',
      if (p.repeat == Repeat.all) 'then starts over',
    ].join(' · ');
  }

  Widget _switch(Color accent, bool large) {
    const views = [
      (_View.list, 'List', Icons.format_list_bulleted_rounded),
      (_View.roadmap, 'Roadmap', Icons.route_rounded),
    ];
    if (!large) {
      return SlidingSegmented<_View>(
        selected: _view,
        accent: accent,
        height: 36,
        iconSize: 16,
        onSelect: _look,
        segments: [
          for (final (view, label, icon) in views)
            Segment(value: view, label: label, icon: icon),
        ],
      );
    }
    return Wrap(
      spacing: 12,
      runSpacing: 4,
      alignment: WrapAlignment.spaceEvenly,
      children: [
        for (final (view, label, icon) in views)
          Semantics(
            selected: _view == view,
            child: TextButton.icon(
              onPressed: () => _look(view),
              icon: Icon(icon),
              label: Text(label),
              style: TextButton.styleFrom(
                backgroundColor: _view == view
                    ? accent.withValues(alpha: .22)
                    : null,
              ),
            ),
          ),
      ],
    );
  }

  // ── road ─────────────────────────────────────────────────────────────────

  SongRoutes get _ways => _routes ??= SongRoutes(player);

  Widget _road(BuildContext context) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
        child: RoadCard(player: player, routes: _ways),
      ),
      Expanded(
        child: QueueRoad(
          player: player,
          routes: _ways,
          flight: _flight,
          onSong: (row, {required first}) => _menu(row, first: first),
        ),
      ),
    ],
  );

  /// The playback buttons, or the choice while a route is looked at.
  Widget _roadButtons(PlayerTransport transport, Color accent) =>
      ListenableBuilder(
        listenable: _ways,
        builder: (context, _) => AnimatedSwitcher(
          duration: Tokens.motionBase,
          child: _ways.picked == null
              ? TransportRow(
                  key: const ValueKey('transport'),
                  transport: transport,
                  compact: true,
                )
              : RouteButtons(
                  key: const ValueKey('route'),
                  accent: accent,
                  onCancel: _ways.cancel,
                  onTake: () {
                    final same =
                        !player.shuffle && player.autoplay?.enabled == true;
                    final said = _ways.take();
                    if (said == null) return;
                    Haptics.current?.trigger('route_take');
                    if (same) {
                      // The road shows it. Only say more when Auto-Play or
                      // shuffle changed as well.
                      SemanticsService.sendAnnouncement(
                        View.of(context),
                        said,
                        Directionality.of(context),
                      );
                      return;
                    }
                    setState(() => _message = said);
                    _startBar();
                  },
                ),
        ),
      );

  static const _playSomething =
      'Play something, and what comes next shows here.';

  Widget _nothing(BuildContext context, String text) => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(color: context.tones.dim, fontSize: 14),
      ),
    ),
  );

  // ── list ─────────────────────────────────────────────────────────────────

  Widget _list(
    BuildContext context,
    PlayerTransport transport,
    List<(int, QueueEntry)> after,
    Color accent,
    Widget? header,
  ) {
    final ap = player.autoplay;
    final apOn = ap != null && ap.enabled && transport.title != null;
    var split = after.length;
    if (apOn) {
      final first = after.indexWhere((r) => r.$2.autoplay);
      if (first >= 0) split = first;
    }
    final items = <Object>[
      if (split > 0) _Heading.next,
      for (final r in after.take(split)) r.$2,
      if (apOn) ...[
        _Heading.autoplay,
        for (final r in after.skip(split)) r.$2,
        if (ap.held.isNotEmpty || ap.back != null) _Heading.held,
      ],
    ];
    final starts = QueueTimes.starts([
      for (final r in after) r.$2.duration,
    ], repeatsOne: player.repeat == Repeat.one);
    // The line ends at the last song, or at Auto-Play while it still looks.
    final last = items.length - (items.lastOrNull == _Heading.held ? 2 : 1);
    final own = apOn ? items.indexOf(_Heading.autoplay) : items.length;
    _Thread thread(int i, {bool sign = false}) => _Thread(
      color: player.repeat == Repeat.one
          ? context.tones.text.withValues(alpha: .14)
          : accent.withValues(alpha: i < own ? .6 : .28),
      ends: i == last,
      sign: sign,
      seen: _flight.arrival,
    );
    if (items.isEmpty) {
      final empty = _nothing(
        context,
        player.queue.isEmpty && transport.title == null
            ? _playSomething
            : player.repeat != Repeat.none
            ? 'This song repeats.'
            : ap == null
            ? 'Nothing after this song.'
            : 'Nothing after this song. Turn on Auto-Play to keep similar '
                  'songs coming.',
      );
      return header == null ? empty : ListView(children: [header, empty]);
    }
    final list = ReorderableListView.builder(
      header: header,
      buildDefaultDragHandles: false,
      padding: const EdgeInsets.only(bottom: 12),
      itemCount: items.length,
      onReorderItem: (from, to) => _reorder(items, after, split, from, to),
      onReorderStart: (i) {
        Haptics.current?.trigger('select');
        if (items[i] case final QueueEntry row) _picked = row;
      },
      onReorderEnd: (_) {
        final row = _picked;
        _picked = null;
        if (row == null || _strayed > kTouchSlop) return;
        _menu(row, first: after.first.$2 == row);
      },
      proxyDecorator: (child, _, _) => _Lifted(
        child: Material(
          color: context.tones.surfaceElevated,
          elevation: 6,
          borderRadius: BorderRadius.circular(Tokens.radiusCard),
          child: child,
        ),
      ),
      itemBuilder: (context, i) => switch (items[i]) {
        final QueueEntry row => _Row(
          key: ObjectKey(row),
          row: row,
          index: i,
          flight: _flight,
          thread: thread(i),
          time: starts[i - (split > 0 ? 1 : 0) - (i > own ? 1 : 0)],
          times: _times,
          canMove: !player.shuffle,
          // Later songs wait while this one repeats.
          faded: player.repeat == Repeat.one,
          onTap: () {
            final index = player.queue.indexOfRow(row);
            if (index != null) player.selectQueueRow(index);
          },
          onMenu: () => _menu(row, first: after.first.$2 == row),
          onRemove: () => _removed(player.removeRow(row)),
        ),
        _Heading.next => _Section(
          key: const ValueKey(_Heading.next),
          title: 'Next up',
          thread: thread(i),
          detail: _summary(player, after.take(split).toList()),
        ),
        _Heading.autoplay => _Section(
          key: const ValueKey(_Heading.autoplay),
          title: 'Auto-Play',
          thread: thread(i, sign: true),
          icon: Icons.auto_awesome_rounded,
          detail: _from(ap!, finding: split == after.length),
          onTap: switch (autoPlayLibrary(player)) {
            final lib? => () => showAutoPlaySheet(context, ap, lib, accent),
            _ => null,
          },
        ),
        _ => Padding(
          key: const ValueKey(_Heading.held),
          padding: const EdgeInsets.fromLTRB(_textAt, 14, 12, 8),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                ap!.held.isEmpty
                    ? 'Your queue is on hold.'
                    : '${ap.held.length} song'
                          '${ap.held.length == 1 ? '' : 's'} of your queue on '
                          'hold${ap.back == null ? ' until you turn Auto-Play '
                                    'off' : ''}.',
                style: TextStyle(color: context.tones.dim, fontSize: 12.5),
              ),
              if (ap.back != null)
                TextButton(
                  onPressed: ap.goBack,
                  child: Text(
                    'Back to my queue',
                    style: TextStyle(color: accent, fontSize: 13),
                  ),
                ),
            ],
          ),
        ),
      },
    );
    // Around the list: a row that is picked up leaves its place.
    return Listener(
      onPointerDown: (e) {
        if (_picked != null) return; // a second finger
        _down = e.position;
        _strayed = 0;
      },
      onPointerMove: (e) =>
          _strayed = math.max(_strayed, (e.position - _down).distance),
      child: list,
    );
  }

  static String _from(AutoPlay ap, {required bool finding}) {
    if (finding) return 'finding similar songs…';
    final label = anchorLabel(ap);
    return label.isEmpty ? 'similar songs' : 'from $label';
  }

  /// Rows are found again by identity, not position. The listener's own songs
  /// come before Auto-Play's: dropped below its heading they go last among
  /// their own, and one of Auto-Play's moved above it becomes a pick.
  void _reorder(
    List<Object> items,
    List<(int, QueueEntry)> after,
    int split,
    int oldItem,
    int newItem,
  ) {
    final row = items[oldItem];
    if (row is! QueueEntry) return;
    int rowsIn(Iterable<Object> of) => of.whereType<QueueEntry>().length;
    final left = [...items]..removeAt(oldItem);
    final above = left.take(newItem);
    final oldPos = rowsIn(items.take(oldItem));
    var newPos = rowsIn(above);
    final own = oldPos < split;
    final underAutoPlay = above.contains(_Heading.autoplay);
    if (own && underAutoPlay) newPos = split - 1;
    final pick = !own && !underAutoPlay && items.contains(_Heading.autoplay);
    if (newPos == oldPos && !pick) return;
    final from = player.queue.indexOfRow(row);
    final to = player.queue.indexOfRow(after[newPos].$2);
    if (from == null || to == null) return;
    if (from == player.queue.currentIndex || to == player.queue.currentIndex) {
      return;
    }
    player.moveRow(from, to, pick: pick);
  }

  // ── one song ─────────────────────────────────────────────────────────────

  void _menuForPlaying() {
    if (player.queue.current case final row?) _menu(row, playing: true);
  }

  /// What a row offers, for those who don't swipe or drag.
  void _menu(QueueEntry row, {bool playing = false, bool first = false}) {
    showFrostedSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) {
        void then(void Function(int index) act) {
          Navigator.pop(sheet);
          final index = player.queue.indexOfRow(row);
          if (index != null) act(index);
        }

        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: SongCover.of(row, size: 48),
                title: Text(row.title),
                subtitle: Text(row.artist),
              ),
              if (!playing)
                MenuRow(
                  icon: Icons.play_arrow_rounded,
                  title: 'Play now',
                  onTap: () => then(player.selectQueueRow),
                ),
              if (!playing && !first && !player.shuffle)
                MenuRow(
                  icon: Icons.vertical_align_top_rounded,
                  title: 'Play next',
                  onTap: () => then(
                    (i) => player.moveRow(
                      i,
                      player.queue.currentIndex + 1,
                      pick: true,
                    ),
                  ),
                ),
              MenuRow(
                icon: Icons.remove_circle_outline_rounded,
                title: 'Remove from queue',
                iconColor: sheet.danger,
                onTap: () => then((_) => _removed(player.removeRow(row))),
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  // ── bar ──────────────────────────────────────────────────────────────────

  /// What was just removed with the way back, or what the player has to say.
  Widget _bar(Color accent) {
    final undo = _undo.where(player.canUndo).toList();
    final count = undo.fold(0, (n, u) => n + u.length);
    return _Bar(
      text:
          _message ??
          (count == 0
              ? null
              : count == 1 && undo.single.title.isNotEmpty
              ? 'Removed “${undo.single.title}”'
              : 'Removed $count song${count == 1 ? '' : 's'}'),
      accent: accent,
      onUndo: count > 0 ? _takeBack : null,
    );
  }
}

/// The song playing, above the list.
class _Playing extends StatelessWidget {
  const _Playing({
    required this.player,
    required this.transport,
    required this.accent,
    required this.onMenu,
  });

  final PlayerController player;
  final PlayerTransport transport;
  final Color accent;
  final VoidCallback? onMenu;

  @override
  Widget build(BuildContext context) {
    final artist = transport.artist ?? '';
    return InkWell(
      onTap: () => Navigator.of(context).pop(),
      onLongPress: onMenu,
      child: Padding(
        // Its middle is in line with the covers below.
        padding: const EdgeInsets.fromLTRB(18, 8, 20, 0),
        child: Column(
          children: [
            Row(
              children: [
                Artwork(
                  path: transport.art,
                  size: 48,
                  radius: Tokens.radiusThumb,
                  placeholder: Icons.music_note_rounded,
                  placeholderSize: 22,
                  cacheWidth: 144,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Semantics(
                    label: transport.playing ? 'Playing' : 'Paused',
                    hint: 'Back to the player',
                    child: _Names(
                      title: transport.title ?? 'Unknown',
                      artist: artist,
                      titleColor: accent,
                      bold: true,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            // The only thing here that moves by itself: once a second.
            RepaintBoundary(
              child: ExcludeSemantics(
                child: ListenableBuilder(
                  listenable: transport.ticks,
                  builder: (context, _) {
                    final whole = transport.duration.inMilliseconds;
                    return LinearProgressIndicator(
                      value: whole > 0
                          ? (transport.position.inMilliseconds / whole).clamp(
                              0.0,
                              1.0,
                            )
                          : 0,
                      minHeight: 2,
                      color: accent,
                      backgroundColor: context.tones.text.withValues(
                        alpha: .12,
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Names extends StatelessWidget {
  const _Names({
    required this.title,
    required this.artist,
    this.titleColor,
    this.bold = false,
    this.time,
  });

  final String title, artist;

  /// Stands at the end of the artist's line, so that the title keeps its own.
  final Widget? time;
  final Color? titleColor;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    final large = MediaQuery.textScalerOf(context).scale(13) > 17;
    final both =
        artist.isNotEmpty &&
        artist.trim().toLowerCase() != title.trim().toLowerCase();
    final under = both
        ? Text(
            artist,
            maxLines: large ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: context.tones.dim, fontSize: 13),
          )
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          maxLines: large ? 3 : 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: titleColor ?? context.tones.text,
            fontSize: 15,
            fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
        if (under != null || time != null) const SizedBox(height: 2),
        if (large || time == null) ...[
          ?under,
          ?time,
        ] else
          Row(
            children: [
              Expanded(child: under ?? const SizedBox.shrink()),
              const SizedBox(width: 8),
              time!,
            ],
          ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({
    super.key,
    required this.title,
    required this.thread,
    this.detail,
    this.icon,
    this.onTap,
  });

  final String title;
  final _Thread thread;
  final String? detail;

  /// A sign on the line.
  final IconData? icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final accent = controlAccent(context);
    return Semantics(
      header: true,
      child: CustomPaint(
        painter: thread,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(_lineAt - 9, 16, 16, 6),
            child: Row(
              children: [
                SizedBox(
                  width: _textAt - _lineAt + 9,
                  child: icon == null
                      ? null
                      : Align(
                          alignment: Alignment.centerLeft,
                          child: Icon(icon, size: 18, color: accent),
                        ),
                ),
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      text: title,
                      children: [
                        if (detail case final d?)
                          TextSpan(
                            text: '  $d',
                            style: const TextStyle(
                              fontWeight: FontWeight.w400,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                      ],
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.tones.dim,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (onTap != null)
                  Icon(
                    Icons.tune_rounded,
                    size: 18,
                    color: context.tones.dim,
                    semanticLabel: 'About Auto-Play',
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The middle of the covers, and where the words beside them start.
const _lineAt = 42.0, _textAt = 76.0;

/// The line that links the covers, as the road does: stops on one way. Each
/// row draws its own piece behind itself, so it stays while a row is swiped.
class _Thread extends CustomPainter {
  _Thread({
    required this.color,
    required this.ends,
    required this.sign,
    required this.seen,
  }) : super(repaint: seen);

  final Color color;

  /// Nothing comes after this piece.
  final bool ends;

  /// There is a sign on the line, which stays clear of it.
  final bool sign;
  final Animation<double> seen;

  @override
  void paint(Canvas canvas, Size size) {
    if (seen.value == 0) return;
    final line = Paint()..color = color.withValues(alpha: color.a * seen.value);
    void piece(double from, double to) => canvas.drawRect(
      Rect.fromLTRB(_lineAt - 1, from, _lineAt + 1, to),
      line,
    );
    // The space above a heading is 10 more than below it.
    final middle = size.height / 2 + (sign ? 5 : 0);
    if (sign) {
      piece(0, middle - 13);
      if (!ends) piece(middle + 13, size.height);
    } else {
      piece(0, ends ? middle : size.height);
    }
  }

  @override
  bool shouldRepaint(_Thread old) =>
      color != old.color || ends != old.ends || sign != old.sign;
}

/// Around a row in the hand: it is off the line.
class _Lifted extends InheritedWidget {
  const _Lifted({required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Lifted>() != null;

  @override
  bool updateShouldNotify(_Lifted old) => false;
}

/// A song to come.
class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.row,
    required this.index,
    required this.flight,
    required this.thread,
    required this.time,
    required this.times,
    required this.canMove,
    required this.faded,
    required this.onTap,
    required this.onMenu,
    required this.onRemove,
  });

  final QueueEntry row;

  /// Among the list's children, headings included.
  final int index;
  final CoverFlight flight;
  final _Thread thread;

  /// How long after the song playing it starts; null when nobody knows.
  final Duration? time;
  final QueueTimes times;
  final bool canMove, faded;
  final VoidCallback onTap, onMenu, onRemove;

  @override
  Widget build(BuildContext context) {
    final danger = context.danger;
    return Semantics(
      customSemanticsActions: {
        const CustomSemanticsAction(label: 'Remove from queue'): onRemove,
      },
      onLongPress: onMenu,
      child: CustomPaint(
        painter: _Lifted.of(context) ? null : thread,
        child: Dismissible(
          key: ObjectKey(row),
          direction: DismissDirection.endToStart,
          resizeDuration: Tokens.motionBase,
          dismissThresholds: const {DismissDirection.endToStart: .35},
          onDismissed: (_) => onRemove(),
          background: ColoredBox(
            color: danger.withValues(alpha: .16),
            child: Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.only(right: 24),
                child: Icon(Icons.delete_outline_rounded, color: danger),
              ),
            ),
          ),
          // Held, a song can be moved; let go in place, it shows its menu.
          child: ReorderableDelayedDragStartListener(
            index: index,
            enabled: canMove,
            child: InkWell(
              onTap: onTap,
              onLongPress: canMove ? null : onMenu,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 7, 20, 7),
                child: Row(
                  children: [
                    FlyingCover(
                      row: row,
                      order: index,
                      flight: flight,
                      child: SongCover.of(row, size: 44),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: CoverFlight.rest(
                        flight,
                        _Names(
                          title: row.title,
                          artist: row.artist,
                          titleColor: faded ? context.tones.dim : null,
                          time: time == null
                              ? null
                              : StartTime(times: times, after: time!),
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
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({required this.text, required this.accent, required this.onUndo});

  /// Null while there is nothing to say.
  final String? text;
  final Color accent;
  final VoidCallback? onUndo;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final text = this.text;
    return AnimatedSize(
      duration: still ? Duration.zero : Tokens.motionBase,
      curve: Tokens.curveIn,
      alignment: Alignment.topCenter,
      child: text == null
          ? const SizedBox(width: double.infinity)
          : Container(
              margin: const EdgeInsets.fromLTRB(12, 6, 12, 0),
              padding: const EdgeInsets.fromLTRB(16, 2, 6, 2),
              constraints: const BoxConstraints(minHeight: 48),
              decoration: BoxDecoration(
                color: context.tones.surfaceElevated,
                borderRadius: BorderRadius.circular(Tokens.radiusCard),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        text,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.tones.text,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ),
                  if (onUndo != null)
                    TextButton(
                      onPressed: onUndo,
                      child: Text(
                        'Undo',
                        style: TextStyle(
                          color: accent,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}

/// "Title — Artist" of the track the station is playing from, or "".
String anchorLabel(AutoPlay autoplay) {
  final path = autoplay.anchor;
  if (path.isEmpty) return '';
  for (final t in autoplay.player.queue.entries) {
    if (t.path == path) {
      final artist = t.data['artist_name']?.toString() ?? '';
      return artist.isNotEmpty ? '${t.title} — $artist' : t.title;
    }
  }
  final base = path.split('/').last;
  final dot = base.lastIndexOf('.');
  return dot > 0 ? base.substring(0, dot) : base;
}
