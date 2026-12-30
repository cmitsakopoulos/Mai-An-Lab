import 'dart:async';

import 'package:flutter/material.dart';

import '../core/notify.dart';
import '../data/library_repository.dart';
import '../player/player_controller.dart';
import '../player/ui/mini_player.dart';
import '../settings/friend_playlists_ui.dart' show canShare;
import '../sync/coming.dart';
import '../sync/friends_phone.dart';
import '../sync/sync_manager.dart' show CompanionSyncManager;
import '../ui/anchored_menu.dart';
import '../ui/frost.dart';
import '../ui/iphone_sides.dart';
import '../ui/page_header.dart';
import '../ui/reveal.dart';
import '../ui/selection_bar.dart';
import '../ui/sweep_select.dart';
import '../ui/tokens.dart';
import 'browse_controller.dart';
import 'browse_view.dart' show playlistAccent;
import 'coming_ui.dart';
import 'grey_actions.dart';
import 'playlist_actions.dart';
import 'playlist_cover.dart';
import 'playlist_sheets.dart';
import 'smart_playlists.dart';
import 'track_menu.dart';
import 'track_row.dart';

/// One playlist, as its own page: cover, Play and Shuffle, then its songs.
///
/// Holding a song opens the Library's own menu for it. Editing: drag a song's
/// handle to move it (the list scrolls itself near the edges); swipe it left
/// to remove it, with Undo; Select ticks several to move to the top or bottom,
/// or remove; the buttons at the end add more. A live smart playlist refills
/// itself when the page opens and offers none of that: its order is its
/// rule's.
class PlaylistPage extends StatefulWidget {
  const PlaylistPage({
    super.key,
    required this.actions,
    required this.playlistId,
    this.initial,
  });

  final PlaylistActions actions;
  final int playlistId;
  final PlaylistRow? initial;

  @override
  State<PlaylistPage> createState() => _PlaylistPageState();
}

class _PlaylistPageState extends State<PlaylistPage> {
  PlaylistActions get actions => widget.actions;
  BrowseController get browse => actions.browse;

  late PlaylistRow? _p = widget.initial;
  List<Track> _tracks = const [];
  List<String> _missing = const [];

  /// Songs of the playlist held on another device but not on this phone.
  List<Track> _grey = const [];
  bool _loaded = false;
  int _seenRevision = -1;

  /// Writes of ours in flight: reloads wait until they're done, so an older
  /// state can't flash over the list as it is now.
  int _writing = 0;
  bool _reloadAfter = false;

  /// Popping already (deleted here, or found gone): pop once only, or a
  /// second pop would reach the shell and send the app to the background.
  bool _leaving = false;

  bool _selecting = false;
  bool _addingMore = false;
  final Set<String> _selected = {};

  SmartRule? get _rule => SmartRule.decode(_p?.rule);
  bool get _live => _rule?.live ?? false;
  bool get _editable => actions.canWrite && !_live;

  @override
  void initState() {
    super.initState();
    browse.addListener(_onBrowse);
    unawaited(_load(refresh: true));
  }

  @override
  void dispose() {
    browse.removeListener(_onBrowse);
    super.dispose();
  }

  void _onBrowse() {
    if (browse.playlistRevision == _seenRevision) return;
    if (_writing > 0) {
      _reloadAfter = true;
      return;
    }
    unawaited(_load());
  }

  Future<void> _load({bool refresh = false}) async {
    _seenRevision = browse.playlistRevision;
    var p = await browse.playlist(widget.playlistId);
    if (!mounted) return;
    if (p == null) {
      if (_leaving) return;
      _leaving = true;
      PlaylistActions.sayer(context)('That playlist is gone.');
      Navigator.of(context).pop();
      return;
    }
    if (refresh && SmartRule.decode(p.rule)?.live == true) {
      await browse.refreshIfLive(p);
      p = await browse.playlist(widget.playlistId) ?? p;
    }
    final (tracks, missing, grey) = await (
      browse.playlistTracks(widget.playlistId),
      browse.missingPaths(widget.playlistId),
      browse.playlistGrey(widget.playlistId),
    ).wait;
    if (!mounted) return;
    _seenRevision = browse.playlistRevision;
    setState(() {
      _p = p;
      _tracks = tracks;
      _missing = missing;
      _grey = grey;
      _loaded = true;
      _selected.removeWhere((s) => !tracks.any((t) => t.path == s));
    });
  }

  /// Run a write of ours; reload once it (and any other) is done.
  Future<String?> _write(Future<String?> Function() body) async {
    _writing++;
    String? err;
    try {
      err = await body();
    } finally {
      _writing--;
    }
    if (!mounted) return err;
    if (err != null) {
      PlaylistActions.sayer(context)(err);
      _reloadAfter = true;
    }
    if (_writing == 0 && (_reloadAfter || err != null)) {
      _reloadAfter = false;
      await _load();
    } else if (_writing == 0) {
      _seenRevision = browse.playlistRevision;
    }
    return err;
  }

  List<String> get _order => [for (final t in _tracks) t.path];

  // ── edits ────────────────────────────────────────────────────────────────

  void _reorder(int from, int to) {
    if (to > from) to--;
    if (from == to) return;
    setState(() {
      final list = [..._tracks];
      list.insert(to, list.removeAt(from));
      _tracks = list;
    });
    final order = _order;
    unawaited(_write(() => browse.reorderPlaylist(widget.playlistId, order)));
  }

  void _remove(List<String> paths, {String? what}) {
    if (paths.isEmpty) return;
    final before = _order;
    final gone = paths.toSet();
    setState(() {
      _tracks = [
        for (final t in _tracks)
          if (!gone.contains(t.path)) t,
      ];
      _selected.removeAll(gone);
    });
    actions.haptics?.trigger('playlist_edit');
    final controller = browse;
    final id = widget.playlistId;
    unawaited(
      _write(() => controller.removeManyFromPlaylist(id, paths)).then((
        error,
      ) async {
        if (error != null) return;
        final target = await controller.playlistUndo?.remember(
          id,
          paths,
          before,
        );
        notify(
          'Playlists',
          what ?? 'Removed ${paths.length} songs.',
          action: target == null ? null : ('Undo', target),
          undo: target != null
              ? null
              : () => controller.restoreToPlaylist(id, paths, before),
        );
      }),
    );
  }

  void _moveSelected({required bool toTop}) {
    final picked = [
      for (final t in _tracks)
        if (_selected.contains(t.path)) t,
    ];
    final rest = [
      for (final t in _tracks)
        if (!_selected.contains(t.path)) t,
    ];
    setState(() {
      _tracks = toTop ? [...picked, ...rest] : [...rest, ...picked];
      _selecting = false;
      _selected.clear();
    });
    final order = _order;
    unawaited(_write(() => browse.reorderPlaylist(widget.playlistId, order)));
  }

  void _moveOne(Track t, {required bool toTop}) {
    setState(() {
      final list = [..._tracks]..remove(t);
      toTop ? list.insert(0, t) : list.add(t);
      _tracks = list;
    });
    final order = _order;
    unawaited(_write(() => browse.reorderPlaylist(widget.playlistId, order)));
  }

  // ── build ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) => IPhoneSides(child: _page(context));

  Widget _page(BuildContext context) {
    final p = _p;
    final accent = playlistAccent(context, p?.color);
    return PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selecting) {
          setState(() {
            _selecting = false;
            _selected.clear();
          });
        }
      },
      child: Scaffold(
        backgroundColor: context.tones.bg,
        // Loading takes a few milliseconds: nothing beats a flashing spinner.
        body: PageHeader(
          title: _selecting
              ? '${_selected.length} selected'
              : (p?.displayName ?? ''),
          leading: _selecting
              ? HeaderAction(
                  icon: Icons.close_rounded,
                  tooltip: 'Done',
                  onPressed: () => setState(() {
                    _selecting = false;
                    _selected.clear();
                  }),
                )
              : HeaderBackButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
          actions: [
            if (_selecting)
              TextButton(
                onPressed: () => setState(() {
                  if (_selected.length == _tracks.length) {
                    _selected.clear();
                  } else {
                    _selected.addAll(_order);
                  }
                }),
                child: Text(
                  _selected.length == _tracks.length ? 'None' : 'All',
                ),
              )
            else if (p != null) ...[
              Builder(
                builder: (button) => HeaderAction(
                  icon: Icons.more_horiz_rounded,
                  tooltip: 'Playlist actions',
                  onPressed: () => _menu(p, button),
                ),
              ),
            ],
          ],
          child: !_loaded || p == null
              ? const SizedBox.expand()
              : Builder(builder: (context) => _body(context, p, accent)),
        ),
        // One goes back behind the other as that rises.
        bottomNavigationBar: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Reveal(
                child: _selecting
                    ? null
                    : ValueListenableBuilder<PlayerController?>(
                        valueListenable: actions.player,
                        builder: (context, player, _) => player == null
                            ? const SizedBox.shrink()
                            : MiniPlayer(player: player),
                      ),
              ),
              Reveal(
                child: !_selecting
                    ? null
                    : _SelectionBar(
                        count: _selected.length,
                        onTop: () => _moveSelected(toTop: true),
                        onBottom: () => _moveSelected(toTop: false),
                        onAdd: () => actions.addPaths(
                          context,
                          [
                            for (final t in _tracks)
                              if (_selected.contains(t.path)) t.path,
                          ],
                          onDone: () => setState(() {
                            _selecting = false;
                            _selected.clear();
                          }),
                        ),
                        onRemove: () {
                          final n = _selected.length;
                          _remove([
                            for (final t in _tracks)
                              if (_selected.contains(t.path)) t.path,
                          ], what: 'Removed $n ${n == 1 ? 'song' : 'songs'}.');
                          setState(() => _selecting = false);
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, PlaylistRow p, Color accent) {
    final top = HeaderInsets.topOf(context);
    final header = _Header(
      playlist: p,
      rule: _rule,
      tracks: _tracks,
      accent: accent,
      onPlay: _tracks.isEmpty ? null : () => _play(_tracks),
      onShuffle: _tracks.isEmpty ? null : () => _play(_tracks, shuffle: true),
    );
    if (_tracks.isEmpty && _missing.isEmpty && _grey.isEmpty) {
      return ListView(
        padding: EdgeInsets.only(top: top),
        children: [
          header,
          _EmptyPlaylist(
            accent: accent,
            live: _live,
            onAddSongs: _editable ? () => _addSongs(p) : null,
          ),
        ],
      );
    }
    return ValueListenableBuilder<PlayerController?>(
      valueListenable: actions.player,
      builder: (context, player, _) => ListenableBuilder(
        listenable: player ?? browse,
        builder: (context, _) {
          final playing = player?.stopped == false
              ? player?.nowPlaying?.path
              : null;
          return SweepSelect<Track>(
            // Picking songs here is for moving and removing them.
            enabled: _editable && _tracks.length > 1,
            rows: () => [for (final t in _tracks) (t.path, t)],
            picking: () => _selecting,
            onStart: _startSweep,
            onSweep: _sweep,
            onEnd: () => _before = null,
            onHeld: () => actions.haptics?.trigger('long_press'),
            onStep: () => actions.haptics?.trigger('select'),
            insets: EdgeInsets.only(top: top),
            child: ReorderableListView.builder(
              padding: EdgeInsets.only(top: top, bottom: 24),
              header: header,
              footer: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_grey.isNotEmpty)
                    _GreySection(
                      songs: _grey,
                      sync: actions.sync,
                      onSong: (t) => showGreySheet(
                        context,
                        t,
                        kept: actions.sync?.keepHere.isKept(t.songUid) ?? false,
                        keep: switch (actions.sync) {
                          null => null,
                          final s when s.keepHere.isKept(t.songUid) =>
                            () => s.stopComing([t.songUid!]),
                          _ => () => _keepGrey([t]),
                        },
                        keepWhen: actions.sync == null
                            ? null
                            : keepWhenLabel(actions.sync!.keepWhen),
                        select: null,
                        playsOn: actions.player.value?.computer?.on,
                        play: _streamAction(t),
                        playNext: _streamAction(t, next: true),
                      ),
                    ),
                  if (_missing.isNotEmpty)
                    _MissingSection(
                      paths: _missing,
                      onRemove: actions.canWrite
                          ? () => _write(
                              () => browse.removeMissing(widget.playlistId),
                            ).then((_) => _load())
                          : null,
                    ),
                  if (_editable && _tracks.isNotEmpty)
                    _AddMore(
                      onSongs: () => _addSongs(p),
                      onMore: _addingMore ? null : () => _moreLikeThese(p),
                    ),
                ],
              ),
              buildDefaultDragHandles: false,
              itemCount: _tracks.length,
              onReorder: _reorder,
              onReorderStart: (_) => actions.haptics?.trigger('long_press'),
              proxyDecorator: (child, _, anim) => Material(
                color: context.tones.surface2,
                elevation: 6,
                shadowColor: Colors.black,
                borderRadius: BorderRadius.circular(Tokens.radiusControl),
                child: child,
              ),
              itemBuilder: (context, i) =>
                  _row(i, playing, moves: player?.playing ?? false),
            ),
          );
        },
      ),
    );
  }

  /// What was ticked before the sweep under way, and whether it ticks.
  Set<String>? _before;
  bool _ticks = true;

  void _startSweep(Track first) => setState(() {
    _selecting = true;
    _before = {..._selected};
    _ticks = !_selected.contains(first.path);
  });

  void _sweep(List<Track> covered) {
    final before = _before, paths = [for (final t in covered) t.path];
    if (before == null || !_selecting) return;
    setState(() {
      _selected
        ..clear()
        ..addAll(before);
      _ticks ? _selected.addAll(paths) : _selected.removeAll(paths);
    });
  }

  /// Play the songs held here; say how many of the playlist are not.
  void _play(List<Track> tracks, {bool shuffle = false, Track? from}) {
    final say = PlaylistActions.sayer(context);
    actions.playTracks(say, tracks, shuffle: shuffle, from: from);
    if (_grey.isNotEmpty) say(PlaylistActions.notOnPhone(_grey.length));
  }

  Future<void> _keepGrey(List<Track> songs) => keepGrey(
    actions.sync,
    songs,
    say: PlaylistActions.sayer(context),
    ask: context,
  );

  /// Play or Play next on a grey song: it streams (5.0 D2.5).
  VoidCallback? _streamAction(Track t, {bool next = false}) {
    if (t.songUid == null) return null;
    final onMac = actions.player.value?.computer?.active == true;
    if ((next || !onMac) && actions.sync?.streamer == null) return null;
    return () => streamGrey(
      actions.sync,
      actions.player.value,
      t,
      next: next,
      say: PlaylistActions.sayer(context),
    );
  }

  Widget _row(int i, String? playing, {required bool moves}) {
    final t = _tracks[i];
    final key = ValueKey(t.path);
    if (_selecting) {
      return SizedBox(
        key: key,
        height: TrackRow.heightOf(context),
        child: SweepRow(
          id: t.path,
          onHold: null,
          picked: _selected.contains(t.path),
          builder: (context, _) => TrackRow(
            track: t,
            playing: t.path == playing,
            moves: moves,
            selected: _selected.contains(t.path),
            onTap: () => setState(() {
              if (!_selected.remove(t.path)) _selected.add(t.path);
            }),
          ),
        ),
      );
    }
    final row = SweepRow(
      id: t.path,
      onHold: () => _songMenu(t),
      picked: false,
      builder: (context, onLongPress) => TrackRow(
        track: t,
        playing: t.path == playing,
        moves: moves,
        onTap: () => _play(_tracks, from: t),
        onLongPress: onLongPress,
        trailing: !_editable
            ? null
            : ReorderableDragStartListener(
                index: i,
                child: SizedBox(
                  width: 44,
                  height: double.infinity,
                  child: Icon(
                    Icons.drag_handle_rounded,
                    color: context.tones.dim,
                    size: 20,
                    semanticLabel: 'Move',
                  ),
                ),
              ),
      ),
    );
    if (!_editable) {
      return SizedBox(key: key, height: TrackRow.heightOf(context), child: row);
    }
    final danger = context.status(const Color(0xFFFF4444));
    return Dismissible(
      key: key,
      direction: DismissDirection.endToStart,
      background: Container(
        color: danger.withValues(alpha: 0.18),
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 24),
        child: Icon(Icons.remove_circle_outline_rounded, color: danger),
      ),
      onDismissed: (_) => _remove([t.path], what: 'Removed “${t.title}”.'),
      child: SizedBox(height: TrackRow.heightOf(context), child: row),
    );
  }

  // ── menus and sheets ─────────────────────────────────────────────────────

  /// The Library's menu for a song, with its place in this playlist.
  void _songMenu(Track t) {
    // In a list that sweeps, holding it has said so already.
    if (!_editable || _tracks.length < 2) {
      actions.haptics?.trigger('long_press');
    }
    final player = actions.player.value;
    final i = _tracks.indexOf(t);
    showTrackMenu(
      context,
      t,
      (
        select: _editable && _tracks.length > 1
            ? () => setState(() {
                _selecting = true;
                _selected.add(t.path);
              })
            : null,
        playNext: player == null
            ? null
            : () {
                player.queueNext(t);
                actions.haptics?.trigger('swipe_queue');
              },
        addToQueue: player == null
            ? null
            : () {
                player.queueLast(t);
                actions.haptics?.trigger('swipe_queue');
              },
        startRadio: player?.autoplay == null
            ? null
            : () => player!.autoplay!.startRadio(t),
        addToPlaylist: actions.canWrite
            ? () => actions.addPaths(context, [t.path])
            : null,
        removeFromDevice: null,
        deleteFromLibrary: null,
      ),
      playlistFrom: actions.canWrite
          ? () => actions.createSmart(context, kind: SmartKind.walk, seed: t)
          : null,
      inPlaylist: (
        top: _editable && i > 0 ? () => _moveOne(t, toTop: true) : null,
        bottom: _editable && i < _tracks.length - 1
            ? () => _moveOne(t, toTop: false)
            : null,
        remove: _editable
            ? () => _remove([t.path], what: 'Removed “${t.title}”.')
            : null,
      ),
    );
  }

  Future<void> _menu(PlaylistRow p, BuildContext button) async {
    final rule = _rule;
    final picked = await showPlaylistMenu(
      button,
      rule: rule,
      songs: _tracks.length,
      canWrite: actions.canWrite,
      canShare: canShare(PhoneFriends.active),
      onPage: true,
    );
    if (picked == null || !mounted) return;
    switch (picked) {
      case PlaylistDo.edit:
        await actions.edit(context, p);
      case PlaylistDo.addSongs:
        await _addSongs(p);
      case PlaylistDo.select:
        setState(() => _selecting = true);
      case PlaylistDo.rebuild:
        await _rebuild(p);
      case PlaylistDo.sort:
        if (button.mounted) await _sortMenu(button);
      case PlaylistDo.size:
        if (button.mounted) await _sizeMenu(button, p, rule!);
      case PlaylistDo.stopFilling:
        await _byHand(p);
      case PlaylistDo.duplicate:
        final id = await actions.duplicate(context, p);
        if (id != null && mounted) {
          final copy = await browse.playlist(id);
          if (copy != null && mounted) {
            unawaited(
              Navigator.of(context).pushReplacement(
                MaterialPageRoute<void>(
                  builder: (_) => PlaylistPage(
                    actions: actions,
                    playlistId: id,
                    initial: copy,
                  ),
                ),
              ),
            );
          }
        }
      case PlaylistDo.share:
        await actions.share(context, p);
      case PlaylistDo.export:
        await actions.export(context, p);
      case PlaylistDo.delete:
        _leaving = true;
        if (await actions.delete(context, p)) {
          if (mounted) Navigator.of(context).pop();
        } else {
          _leaving = false;
        }
    }
  }

  /// Sorts once: the new order is kept, and can be changed by hand after.
  Future<void> _sortMenu(BuildContext button) async {
    final by = await showAnchoredMenu<PlaylistOrder>(
      button,
      width: 230,
      items: [
        for (final o in PlaylistOrder.values)
          AnchoredMenuItem(
            value: o,
            label: o.label,
            dividerBefore: o == PlaylistOrder.reverse,
          ),
      ],
    );
    if (by == null || !mounted) return;
    setState(() {
      final list = [..._tracks];
      if (by == PlaylistOrder.reverse) {
        _tracks = list.reversed.toList();
      } else {
        _tracks = list..sort(by.compare);
      }
    });
    final order = _order;
    await _write(() => browse.reorderPlaylist(widget.playlistId, order));
  }

  Future<void> _sizeMenu(
    BuildContext button,
    PlaylistRow p,
    SmartRule rule,
  ) async {
    final n = await showAnchoredMenu<int>(
      button,
      width: 160,
      selected: rule.size,
      items: [
        for (final s in SmartRule.sizes)
          AnchoredMenuItem(value: s, label: '$s songs'),
      ],
    );
    if (n == null || n == rule.size) return;
    await _write(
      () => browse.refreshSmart(p.id, rule.copyWith(size: n), save: true),
    );
    await _load();
  }

  Future<void> _addSongs(PlaylistRow p) async {
    final n = await actions.addSongs(context, p);
    if (n > 0) await _load();
  }

  /// [_more] songs that go on from the last one by their sound, as autoplay
  /// would, with Undo. A song added by hand steers what comes next.
  Future<void> _moreLikeThese(PlaylistRow p) async {
    final last = _tracks.last;
    final before = _order.toSet();
    setState(() => _addingMore = true);
    try {
      await _write(() async {
        final (n, err) = await browse.extendWalk(
          p.id,
          _rule,
          count: _more,
          from: last.path,
        );
        // Nowhere to go from there: on from where the playlist began.
        if (n > 0 || _rule?.seed == null) return err;
        return (await browse.extendWalk(p.id, _rule, count: _more)).$2;
      });
      await _load();
    } finally {
      if (mounted) setState(() => _addingMore = false);
    }
    final added = [
      for (final path in _order)
        if (!before.contains(path)) path,
    ];
    if (added.isEmpty) return;
    final controller = browse;
    notify(
      'Playlists',
      'Added ${added.length} ${added.length == 1 ? 'song' : 'songs'} after '
          '“${last.title}”.',
      undo: () => controller.removeManyFromPlaylist(p.id, added),
    );
  }

  /// A playlist that fills itself becomes one to edit.
  Future<void> _byHand(PlaylistRow p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: context.tones.surface,
        title: const Text('Edit it by hand?'),
        content: Text(
          'It keeps these songs and no longer fills itself.',
          style: TextStyle(color: context.tones.dim, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, true),
            child: const Text('Edit it'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _write(() => browse.makePlain(p.id));
    await _load();
  }

  /// Made again from its first song, at a size to choose.
  Future<void> _rebuild(PlaylistRow p) async {
    final rule = _rule;
    if (rule == null) return;
    var size = rule.size;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setLocal) => AlertDialog(
          backgroundColor: context.tones.surface,
          title: const Text('Rebuild the playlist?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Made again from ${rule.seedLabel ?? 'its first song'}. What '
                'you added, removed or moved is lost.',
                style: TextStyle(color: context.tones.dim, fontSize: 13),
              ),
              const SizedBox(height: 16),
              SegmentedButton<int>(
                segments: [
                  for (final n in SmartRule.sizes)
                    ButtonSegment(value: n, label: Text('$n')),
                ],
                selected: {size},
                // One from elsewhere may have another size.
                emptySelectionAllowed: true,
                showSelectedIcon: false,
                onSelectionChanged: (s) =>
                    setLocal(() => size = s.firstOrNull ?? size),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: const Text('Rebuild'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    await _write(
      () => browse.refreshSmart(
        p.id,
        rule.copyWith(size: size),
        save: size != rule.size,
      ),
    );
    await _load();
  }
}

/// How many songs "more like these" brings.
const _more = 10;

// ── pieces ──────────────────────────────────────────────────────────────────

/// The cover, and beside it how much there is and Play. Its name is the page's
/// title.
class _Header extends StatelessWidget {
  const _Header({
    required this.playlist,
    required this.rule,
    required this.tracks,
    required this.accent,
    required this.onPlay,
    required this.onShuffle,
  });

  final PlaylistRow playlist;
  final SmartRule? rule;
  final List<Track> tracks;
  final Color accent;
  final VoidCallback? onPlay;
  final VoidCallback? onShuffle;

  @override
  Widget build(BuildContext context) {
    final r = rule;
    final primary = Theme.of(context).colorScheme.primary;
    final pad = Tokens.pagePad(context);
    final fills = r?.describe(playlist.displayName);
    final width = MediaQuery.sizeOf(context).width;
    return Padding(
      padding: EdgeInsets.fromLTRB(pad, 8, pad, 20),
      child: Row(
        children: [
          PlaylistCover(
            id: playlist.id,
            tracks: _coverTracks(tracks),
            accent: accent,
            size: width < 350 ? 104 : 128,
            icon: r == null ? CategoryIcons.playlist : smartIcon(r.kind),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  playlistSubtitle(playlist),
                  style: TextStyle(color: context.tones.text, fontSize: 14),
                ),
                if (fills != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    fills,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: context.tones.dim, fontSize: 12),
                  ),
                ],
                const SizedBox(height: 14),
                Row(
                  children: [
                    Flexible(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 280),
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: primary,
                            foregroundColor: Tokens.onAccent(primary),
                            minimumSize: const Size.fromHeight(46),
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          icon: const Icon(Icons.play_arrow_rounded),
                          label: const Text(
                            'Play',
                            maxLines: 1,
                            softWrap: false,
                          ),
                          onPressed: onPlay,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    IconButton.outlined(
                      style: IconButton.styleFrom(
                        foregroundColor: primary,
                        fixedSize: const Size.square(46),
                        side: BorderSide(
                          color: context.tones.tintEdge(primary),
                        ),
                      ),
                      icon: const Icon(Icons.shuffle_rounded, size: 20),
                      tooltip: 'Shuffle',
                      onPressed: onShuffle,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One track per album, the first dozen albums: the cover mosaic takes the
/// first four that have art, so albums without any don't leave it bare.
List<Track> _coverTracks(List<Track> tracks) {
  final seen = <String>{};
  return [
    for (final t in tracks)
      if (seen.add('${t.artist}\u0000${t.album}')) t,
  ].take(12).toList();
}

/// The end of a playlist you edit: songs picked by hand, or more of the same.
class _AddMore extends StatelessWidget {
  const _AddMore({required this.onSongs, required this.onMore});

  final VoidCallback onSongs;

  /// Null while it looks for them.
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final pad = Tokens.pagePad(context);
    final style = OutlinedButton.styleFrom(
      foregroundColor: context.tones.text,
      side: BorderSide(color: context.tones.edge),
      minimumSize: const Size(0, 44),
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(pad, 20, pad, 8),
      child: Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          OutlinedButton.icon(
            style: style,
            icon: const Icon(Icons.add_rounded, size: 20),
            label: const Text('Add songs'),
            onPressed: onSongs,
          ),
          OutlinedButton.icon(
            style: style,
            icon: const Icon(Icons.auto_awesome_rounded, size: 18),
            label: const Text('$_more more like these'),
            onPressed: onMore,
          ),
        ],
      ),
    );
  }
}

class _EmptyPlaylist extends StatelessWidget {
  const _EmptyPlaylist({
    required this.accent,
    required this.live,
    required this.onAddSongs,
  });
  final Color accent;
  final bool live;
  final VoidCallback? onAddSongs;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(32, 24, 32, 32),
    child: Column(
      children: [
        Text(
          live ? 'Nothing matches this rule yet.' : 'This playlist is empty.',
          style: TextStyle(
            color: context.tones.text,
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          live
              ? 'It fills itself as you listen and add music.'
              : 'Find songs in your library to add.',
          textAlign: TextAlign.center,
          style: TextStyle(color: context.tones.dim, fontSize: 13),
        ),
        if (onAddSongs != null) ...[
          const SizedBox(height: 18),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              foregroundColor: Tokens.onAccent(accent),
              minimumSize: const Size(200, 46),
            ),
            icon: const Icon(Icons.add_rounded),
            label: const Text('Add songs'),
            onPressed: onAddSongs,
          ),
        ],
      ],
    ),
  );
}

/// The playlist's songs this phone has no file of: they stay on the
/// playlist (every device has it whole) and wait here, grey, until
/// downloaded.
class _GreySection extends StatelessWidget {
  const _GreySection({
    required this.songs,
    required this.sync,
    required this.onSong,
  });
  final List<Track> songs;
  final CompanionSyncManager? sync;
  final void Function(Track) onSong;

  @override
  Widget build(BuildContext context) {
    final sync = this.sync;
    final say = PlaylistActions.sayer(context);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
            child: Text(
              'Not on this phone (${songs.length})',
              style: TextStyle(
                color: context.tones.dim,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (sync != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: ComingCard(
                sync: sync,
                songs: songs,
                offer: true,
                title: 'Download this playlist',
                say: say,
                margin: EdgeInsets.fromLTRB(
                  Tokens.pagePad(context),
                  0,
                  Tokens.pagePad(context),
                  8,
                ),
              ),
            ),
          for (final t in songs)
            SizedBox(
              height: TrackRow.heightOf(context),
              child: sync == null
                  ? TrackRow(track: t, onTap: () => onSong(t))
                  : ListenableBuilder(
                      listenable: sync.coming,
                      builder: (context, _) {
                        final state = sync.coming.of(t.songUid);
                        return TrackRow(
                          track: t,
                          bright: state != null,
                          trailing: state == null && !t.canGet
                              ? null
                              : ComingButton(
                                  state: state,
                                  part: state == ComingState.now
                                      ? sync.coming.part
                                      : null,
                                  onTap: comingTap(
                                    sync,
                                    t,
                                    say: say,
                                    ask: context,
                                  ),
                                ),
                          onTap: () => onSong(t),
                        );
                      },
                    ),
            ),
        ],
      ),
    );
  }
}

class _MissingSection extends StatelessWidget {
  const _MissingSection({required this.paths, required this.onRemove});
  final List<String> paths;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${paths.length} ${paths.length == 1 ? 'song is' : 'songs are'} '
                  'no longer in your library',
                  style: TextStyle(
                    color: context.tones.dim,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (onRemove != null)
                TextButton(
                  onPressed: onRemove,
                  child: const Text('Remove them'),
                ),
            ],
          ),
        ),
        for (final p in paths)
          Opacity(
            opacity: 0.45,
            child: ListTile(
              dense: true,
              leading: const Icon(Icons.music_off_outlined, size: 20),
              title: Text(
                p.split('/').last,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                p,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11),
              ),
            ),
          ),
      ],
    ),
  );
}

class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.count,
    required this.onTop,
    required this.onBottom,
    required this.onAdd,
    required this.onRemove,
  });
  final int count;
  final VoidCallback onTop;
  final VoidCallback onBottom;
  final VoidCallback onAdd;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    Widget b(IconData icon, String label, VoidCallback f, {Color? color}) =>
        SelectionAction(
          icon: icon,
          label: label,
          color: color,
          onPressed: count > 0 ? f : null,
        );
    final danger = context.status(const Color(0xFFFF4444));
    return GlassSurface(
      radius: Tokens.radiusPill,
      margin: EdgeInsets.fromLTRB(
        Tokens.dockPad(context),
        4,
        Tokens.dockPad(context),
        8,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Row(
        children: [
          b(Icons.vertical_align_top_rounded, 'To top', onTop),
          b(Icons.vertical_align_bottom_rounded, 'To bottom', onBottom),
          b(Icons.playlist_add_rounded, 'Add to…', onAdd),
          b(
            Icons.remove_circle_outline_rounded,
            'Remove',
            onRemove,
            color: danger,
          ),
        ],
      ),
    );
  }
}
