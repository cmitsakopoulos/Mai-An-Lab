import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../core/notify.dart';
import '../data/library_repository.dart';
import '../player/player_controller.dart';
import '../player/ui/mini_player.dart';
import '../settings/friend_playlists_ui.dart' show canShare;
import '../sync/friends_phone.dart';
import '../ui/frost.dart';
import '../ui/iphone_sides.dart';
import '../ui/page_header.dart';
import '../ui/reveal.dart';
import '../ui/tokens.dart';
import 'browse_controller.dart';
import 'browse_view.dart' show playlistAccent;
import 'grey_actions.dart';
import 'playlist_actions.dart';
import 'playlist_cover.dart';
import 'smart_playlists.dart';
import 'track_row.dart';

/// One playlist, as its own page: cover, Play and Shuffle, then its songs.
///
/// Editing (a plain playlist or a seed walk): long-press a song, or drag
/// its handle, to move it (the list scrolls itself near the edges); swipe
/// it left to remove it, with Undo; Select ticks several to move to the
/// top or bottom, or remove. A live smart playlist refills itself when the
/// page opens and offers none of that: its order is its rule's.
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
  int _walkCount = 10; // songs per walk in Add more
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
              if (_editable && _tracks.length > 1)
                HeaderAction(
                  icon: Icons.checklist_rounded,
                  tooltip: 'Select songs',
                  onPressed: () => setState(() => _selecting = true),
                ),
              HeaderAction(
                icon: Icons.more_horiz_rounded,
                tooltip: 'Playlist actions',
                onPressed: () => _menu(p),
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
      editable: _editable,
      canWrite: actions.canWrite,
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
          return ReorderableListView.builder(
            padding: EdgeInsets.only(top: top, bottom: 24),
            header: header,
            footer: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_grey.isNotEmpty)
                  _GreySection(
                    songs: _grey,
                    onKeep: _keepGrey,
                    onSong: (t) => showGreySheet(
                      context,
                      t,
                      kept: actions.sync?.keepHere.isKept(t.songUid) ?? false,
                      keep: switch (actions.sync) {
                        null => null,
                        final s when s.keepHere.isKept(t.songUid) =>
                          () => s.keepHere.mark([t.songUid!], on: false),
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
                    accent: accent,
                    walk: _rule != null && !_rule!.live,
                    seedLabel: _rule?.seedLabel,
                    last: _tracks.last,
                    count: _walkCount,
                    onCount: (n) => setState(() => _walkCount = n),
                    onSearch: () => _addSongs(p),
                    onContinue: () => _walkOn(p),
                    onFromLast: () => _walkOn(p, from: _tracks.last),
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
          );
        },
      ),
    );
  }

  /// Play the songs held here; say how many of the playlist are not.
  void _play(List<Track> tracks, {bool shuffle = false, Track? from}) {
    final say = PlaylistActions.sayer(context);
    actions.playTracks(say, tracks, shuffle: shuffle, from: from);
    if (_grey.isNotEmpty) say(PlaylistActions.notOnPhone(_grey.length));
  }

  Future<void> _keepGrey(List<Track> songs) =>
      keepGrey(actions.sync, songs, say: PlaylistActions.sayer(context));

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
        child: TrackRow(
          track: t,
          playing: t.path == playing,
          moves: moves,
          selected: _selected.contains(t.path),
          onTap: () => setState(() {
            if (!_selected.remove(t.path)) _selected.add(t.path);
          }),
        ),
      );
    }
    final row = TrackRow(
      track: t,
      playing: t.path == playing,
      moves: moves,
      onTap: () => _play(_tracks, from: t),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            icon: const Icon(Icons.more_vert_rounded, size: 18),
            color: context.tones.dim,
            tooltip: 'More',
            onPressed: () => _songMenu(t),
          ),
          if (_editable)
            ReorderableDragStartListener(
              index: i,
              child: Padding(
                padding: EdgeInsets.fromLTRB(4, 8, 0, 8),
                child: Icon(
                  Icons.drag_handle_rounded,
                  color: context.tones.dim,
                  size: 20,
                ),
              ),
            ),
        ],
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
      child: ReorderableDelayedDragStartListener(
        index: i,
        child: SizedBox(height: TrackRow.heightOf(context), child: row),
      ),
    );
  }

  // ── menus and sheets ─────────────────────────────────────────────────────

  Future<void> _songMenu(Track t) async {
    final player = actions.player.value;
    final i = _tracks.indexOf(t);
    final picked = await showFrostedSheet<String>(
      context: context,
      showDragHandle: true,
      // Taller than the default half-screen cap: let it grow, and scroll.
      isScrollControlled: true,
      builder: (sheet) {
        final accent = Theme.of(sheet).colorScheme.primary;
        Widget item(
          String id,
          IconData icon,
          String title, {
          bool on = true,
          Color? color,
        }) => ListTile(
          leading: Icon(icon, color: on ? (color ?? accent) : sheet.tones.dim),
          title: Text(title, style: TextStyle(color: color)),
          enabled: on,
          onTap: () => Navigator.pop(sheet, id),
        );
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  title: Text(
                    t.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    TrackRow.subtitle(t),
                    style: TextStyle(color: sheet.tones.dim, fontSize: 12),
                  ),
                ),
                Divider(height: 1, color: sheet.tones.borderSubtle),
                item(
                  'next',
                  Icons.queue_music_rounded,
                  'Play next',
                  on: player != null,
                ),
                item(
                  'queue',
                  Icons.playlist_add_check_rounded,
                  'Add to queue',
                  on: player != null,
                ),
                item(
                  'radio',
                  Icons.all_inclusive_rounded,
                  'Start radio',
                  on: player?.autoplay != null,
                ),
                item(
                  'walk',
                  Icons.auto_awesome_rounded,
                  'Seed walk playlist from this',
                  on: actions.canWrite,
                ),
                item(
                  'add',
                  Icons.playlist_add_rounded,
                  'Add to another playlist',
                  on: actions.canWrite,
                ),
                if (_editable) ...[
                  item(
                    'top',
                    Icons.vertical_align_top_rounded,
                    'Move to top',
                    on: i > 0,
                  ),
                  item(
                    'bottom',
                    Icons.vertical_align_bottom_rounded,
                    'Move to bottom',
                    on: i < _tracks.length - 1,
                  ),
                  item(
                    'remove',
                    Icons.remove_circle_outline_rounded,
                    'Remove from this playlist',
                    color: sheet.status(const Color(0xFFFF4444)),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
    if (picked == null || !mounted) return;
    switch (picked) {
      case 'next':
        player?.queueNext(t);
        actions.haptics?.trigger('swipe_queue');
      case 'queue':
        player?.queueLast(t);
        actions.haptics?.trigger('swipe_queue');
      case 'radio':
        player?.autoplay?.startRadio(t);
      case 'walk':
        await actions.createSmart(context, seed: t);
      case 'add':
        await actions.addPaths(context, [t.path]);
      case 'top':
        _moveOne(t, toTop: true);
      case 'bottom':
        _moveOne(t, toTop: false);
      case 'remove':
        _remove([t.path], what: 'Removed “${t.title}”.');
    }
  }

  Future<void> _menu(PlaylistRow p) async {
    final rule = _rule;
    final w = actions.canWrite;
    final picked = await showFrostedSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) {
        final accent = playlistAccent(sheet, p.color);
        Widget item(
          String id,
          IconData icon,
          String title, {
          String? sub,
          bool on = true,
          Color? color,
        }) => ListTile(
          leading: Icon(icon, color: on ? (color ?? accent) : sheet.tones.dim),
          title: Text(title, style: TextStyle(color: color)),
          subtitle: sub == null
              ? null
              : Text(
                  sub,
                  style: TextStyle(color: context.tones.dim, fontSize: 12),
                ),
          enabled: on,
          onTap: () => Navigator.pop(sheet, id),
        );
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                item('edit', Icons.edit_outlined, 'Edit', on: w),
                if (_editable) ...[
                  item('addsongs', Icons.playlist_add_rounded, 'Add songs…'),
                  if (rule != null && !rule.live)
                    item(
                      'extend',
                      Icons.east_rounded,
                      'Extend the walk',
                      sub: '$_walkCount more, no repeats',
                    ),
                  item(
                    'sort',
                    Icons.sort_rounded,
                    'Sort…',
                    on: _tracks.length > 1,
                  ),
                ],
                if (rule != null && w) ...[
                  item(
                    'size',
                    Icons.tune_rounded,
                    'Size',
                    sub: '${rule.size} songs',
                  ),
                  if (rule.live)
                    item('refresh', Icons.refresh_rounded, 'Refresh now')
                  else
                    item(
                      'rebuild',
                      Icons.refresh_rounded,
                      'Rebuild the walk',
                      sub: 'Walks again from ${rule.seedLabel ?? 'the seed'}',
                    ),
                  item(
                    'plain',
                    Icons.lock_open_rounded,
                    'Make it a plain playlist',
                    sub: rule.live
                        ? 'Keeps these songs and stops updating, so you can edit it'
                        : 'Forgets the seed; Continue the walk and Rebuild go away',
                  ),
                ],
                item(
                  'dup',
                  Icons.copy_rounded,
                  'Duplicate',
                  sub: rule != null ? 'As a plain playlist' : null,
                  on: w,
                ),
                if (canShare(PhoneFriends.active))
                  item(
                    'share',
                    Icons.group_rounded,
                    'Share with friends…',
                    sub: 'They see the song names, never the music',
                    on: w,
                  ),
                if (_missing.isNotEmpty)
                  item(
                    'missing',
                    Icons.cleaning_services_outlined,
                    'Remove missing songs',
                    sub: '${_missing.length} no longer in your library',
                    on: w,
                  ),
                item(
                  'export',
                  Icons.ios_share_rounded,
                  'Export as M3U',
                  sub: Platform.isIOS
                      ? 'Saved to Files → Playlists, then shared'
                      : 'Saved to Downloads',
                  on: _tracks.isNotEmpty,
                ),
                item(
                  'delete',
                  Icons.delete_outline_rounded,
                  'Delete playlist',
                  on: w,
                  color: sheet.status(const Color(0xFFFF4444)),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (picked == null || !mounted) return;
    switch (picked) {
      case 'edit':
        actions.edit(context, p);
      case 'addsongs':
        await _addSongs(p);
      case 'extend':
        await _walkOn(p);
      case 'rebuild':
        await _rebuild(p);
      case 'sort':
        await _sortMenu();
      case 'size':
        await _sizeMenu(p, rule!);
      case 'refresh':
        await _write(() => browse.refreshSmart(p.id, rule!));
        await _load();
      case 'plain':
        await _write(() => browse.makePlain(p.id));
        await _load();
      case 'dup':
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
      case 'share':
        await actions.share(context, p);
      case 'missing':
        await _write(() => browse.removeMissing(p.id));
        await _load();
      case 'export':
        await actions.export(context, p);
      case 'delete':
        _leaving = true;
        if (await actions.delete(context, p)) {
          if (mounted) Navigator.of(context).pop();
        } else {
          _leaving = false;
        }
    }
  }

  Future<void> _sortMenu() async {
    final by = await showFrostedSheet<PlaylistOrder>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Text(
                  'Sort once by…',
                  style: TextStyle(
                    color: sheet.tones.text,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  'The new order is saved; drag songs afterwards as you like.',
                  style: TextStyle(color: sheet.tones.dim, fontSize: 12),
                ),
              ),
              for (final o in PlaylistOrder.values)
                ListTile(
                  leading: Icon(switch (o) {
                    PlaylistOrder.title => Icons.title_rounded,
                    PlaylistOrder.artist => Icons.mic_none_rounded,
                    PlaylistOrder.album => Icons.album_outlined,
                    PlaylistOrder.added => Icons.schedule_rounded,
                    PlaylistOrder.duration => Icons.timer_outlined,
                    PlaylistOrder.reverse => Icons.swap_vert_rounded,
                  }),
                  title: Text(o.label),
                  onTap: () => Navigator.pop(sheet, o),
                ),
            ],
          ),
        ),
      ),
    );
    if (by == null) return;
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

  Future<void> _sizeMenu(PlaylistRow p, SmartRule rule) async {
    final n = await showFrostedSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final s in SmartRule.sizes)
              RadioListTile<int>(
                value: s,
                // ignore: deprecated_member_use
                groupValue: rule.size,
                // ignore: deprecated_member_use
                onChanged: (v) => Navigator.pop(sheet, v),
                title: Text('$s songs'),
              ),
            if (!rule.live)
              Padding(
                padding: EdgeInsets.fromLTRB(24, 0, 24, 16),
                child: Text(
                  'A walk is rebuilt at the new size: your edits to it go.',
                  style: TextStyle(color: sheet.tones.dim, fontSize: 12),
                ),
              ),
          ],
        ),
      ),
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

  /// Add more by walking: on from the walk's end, or with [from] a fresh
  /// walk from that song (the last one now).
  Future<void> _walkOn(PlaylistRow p, {Track? from}) async {
    final say = PlaylistActions.sayer(context);
    var added = 0;
    await _write(() async {
      final (n, err) = await browse.extendWalk(
        p.id,
        _rule,
        count: _walkCount,
        from: from?.path,
      );
      added = n;
      return err;
    });
    if (added > 0) {
      say(
        from == null
            ? 'Walked $added songs further.'
            : 'Walked $added songs on from “${from.title}”.',
      );
    }
    await _load();
  }

  Future<void> _rebuild(PlaylistRow p) async {
    final rule = _rule;
    if (rule == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: context.tones.surface,
        title: const Text('Rebuild the walk?'),
        content: Text(
          'Walks again from ${rule.seedLabel ?? 'the seed'} with your library '
          'as it is now. Songs you added, removed or moved are replaced.',
          style: TextStyle(color: context.tones.dim, fontSize: 13),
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
    );
    if (ok != true) return;
    await _write(() => browse.refreshSmart(p.id, rule));
    await _load();
  }
}

// ── pieces ──────────────────────────────────────────────────────────────────

class _Header extends StatelessWidget {
  const _Header({
    required this.playlist,
    required this.rule,
    required this.tracks,
    required this.accent,
    required this.editable,
    required this.canWrite,
    required this.onPlay,
    required this.onShuffle,
  });

  final PlaylistRow playlist;
  final SmartRule? rule;
  final List<Track> tracks;
  final Color accent;
  final bool editable;
  final bool canWrite;
  final VoidCallback? onPlay;
  final VoidCallback? onShuffle;

  @override
  Widget build(BuildContext context) {
    final r = rule;
    final primary = Theme.of(context).colorScheme.primary;
    final cover = _coverTracks(tracks);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        Tokens.pagePad(context),
        4,
        Tokens.pagePad(context),
        12,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Cover on the left, Play and Shuffle beside it: a big cover
          // without a tall stack of rows under it.
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              PlaylistCover(
                id: playlist.id,
                tracks: cover,
                accent: accent,
                size: 184,
                icon: r == null
                    ? CategoryIcons.playlist
                    : Icons.auto_awesome_rounded,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: primary,
                        foregroundColor: Tokens.onAccent(primary),
                        minimumSize: const Size.fromHeight(48),
                      ),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: const Text('Play'),
                      onPressed: onPlay,
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: primary,
                        minimumSize: const Size.fromHeight(48),
                        side: BorderSide(
                          color: context.tones.tintEdge(primary),
                        ),
                      ),
                      icon: const Icon(Icons.shuffle_rounded),
                      label: const Text('Shuffle'),
                      onPressed: onShuffle,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            playlist.displayName,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.tones.text,
              fontSize: 22,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            playlistSubtitle(playlist),
            style: TextStyle(color: context.tones.dim, fontSize: 13),
          ),
          if (r != null) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(Icons.auto_awesome_rounded, size: 14, color: accent),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    r.live ? '${r.describe} · updates itself' : r.describe,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: context.tones.dim, fontSize: 12),
                  ),
                ),
              ],
            ),
          ],
          if (editable && tracks.length > 1)
            Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                'Hold a song to move it · swipe left to remove',
                style: TextStyle(
                  color: context.tones.textTertiary,
                  fontSize: 11,
                ),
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

/// The one place to grow a playlist: search the library, carry a walk on,
/// or walk on from the song that is last now (any playlist you edit).
class _AddMore extends StatelessWidget {
  const _AddMore({
    required this.accent,
    required this.walk,
    required this.seedLabel,
    required this.last,
    required this.count,
    required this.onCount,
    required this.onSearch,
    required this.onContinue,
    required this.onFromLast,
  });

  final Color accent;
  final bool walk;
  final String? seedLabel;
  final Track last;
  final int count;
  final ValueChanged<int> onCount;
  final VoidCallback onSearch;
  final VoidCallback onContinue;
  final VoidCallback onFromLast;

  @override
  Widget build(BuildContext context) {
    final pad = Tokens.pagePad(context);
    Widget tile(IconData icon, String title, String sub, VoidCallback onTap) =>
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Material(
            color: context.tones.surface2,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(Tokens.radiusCard),
              side: BorderSide(color: context.tones.edge),
            ),
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              leading: Icon(icon, color: accent),
              title: Text(
                title,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                sub,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: context.tones.dim, fontSize: 12),
              ),
              onTap: onTap,
            ),
          ),
        );
    return Padding(
      padding: EdgeInsets.fromLTRB(pad, 20, pad, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'ADD MORE',
            style: TextStyle(
              color: context.tones.dim,
              fontSize: 12,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(height: 10),
          tile(
            Icons.search_rounded,
            'Search for songs',
            'Pick songs from your library',
            onSearch,
          ),
          if (walk)
            tile(
              Icons.east_rounded,
              'Continue the walk',
              'On from where the walk from ${seedLabel ?? 'its seed'} '
                  'stopped, no repeats',
              onContinue,
            ),
          tile(
            Icons.auto_awesome_rounded,
            'Walk from the last song',
            'A fresh walk from “${last.title}”. Add a song by search '
                'first to steer it',
            onFromLast,
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Songs per walk',
                  style: TextStyle(color: context.tones.dim, fontSize: 12),
                ),
              ),
              SegmentedButton<int>(
                segments: [
                  for (final n in const [5, 10, 25])
                    ButtonSegment(value: n, label: Text('$n')),
                ],
                selected: {count},
                showSelectedIcon: false,
                style: const ButtonStyle(visualDensity: VisualDensity.compact),
                onSelectionChanged: (s) => onCount(s.first),
              ),
            ],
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
    required this.onKeep,
    required this.onSong,
  });
  final List<Track> songs;
  final Future<void> Function(List<Track>) onKeep;
  final void Function(Track) onSong;

  @override
  Widget build(BuildContext context) {
    final can = [
      for (final t in songs)
        if (t.canGet) t,
    ];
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
          if (can.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 8),
                child: TextButton.icon(
                  onPressed: () => onKeep(can),
                  icon: const Icon(Icons.download_rounded, size: 18),
                  label: Text('Keep ${songsLabel(can)} on this phone'),
                ),
              ),
            ),
          for (final t in songs)
            SizedBox(
              height: TrackRow.heightOf(context),
              child: TrackRow(track: t, onTap: () => onSong(t)),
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
    final some = count > 0;
    final accent = Theme.of(context).colorScheme.primary;
    final danger = context.status(const Color(0xFFFF4444));
    Widget b(IconData icon, String label, VoidCallback f, {Color? color}) =>
        Expanded(
          child: TextButton(
            style: TextButton.styleFrom(foregroundColor: color ?? accent),
            onPressed: some ? f : null,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 22),
                const SizedBox(height: 2),
                Text(label, style: const TextStyle(fontSize: 11)),
              ],
            ),
          ),
        );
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
