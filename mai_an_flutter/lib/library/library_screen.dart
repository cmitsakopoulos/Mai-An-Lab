import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mai_an_core/song_match.dart' show EditKind;

import '../core/haptics.dart';
import '../core/notify.dart';
import '../data/browse_queries.dart';
import '../data/library_repository.dart';
import '../player/player_controller.dart';
import '../player/ui/mini_player.dart';
import '../settings/settings_search.dart';
import '../stream/stream_path.dart' show streamPath;
import '../sync/send.dart';
import '../sync/sync_manager.dart';
import '../ui/reveal.dart';
import '../ui/tokens.dart';
import 'browse_controller.dart';
import 'browse_view.dart';
import '../convert/transcoder.dart';
import 'convert_copies.dart';
import 'grey_actions.dart';
import 'library_controller.dart';
import 'live_track_row.dart';
import 'scan_banner.dart';
import 'library_dialogs.dart';
import 'playlist_actions.dart';
import 'selection.dart';
import 'song_cover.dart';
import 'edit_sheet.dart';
import 'track_menu.dart';
import '../settings/friend_cards_ui.dart' show cardFriends, sendToFriend;
import '../settings/friend_playlists_ui.dart' show addToShared, canAddShared;
import 'track_query.dart';
import 'track_row.dart';
import '../ui/anchored_menu.dart';
import '../ui/frost.dart';
import '../ui/selection_bar.dart';
import '../ui/page_header.dart';
import '../ui/glass_search_bar.dart';

const _appChannel = MethodChannel('mai_an/app');

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({
    super.key,
    required this.controller,
    required this.browse,
    required this.player,
    required this.haptics,
    this.selection,
    this.onOpenSettings,
    this.sync,
    this.onRedownloadTrack,
  });

  final LibraryController controller;

  /// The Genres, Artists and Albums views, and which view is open.
  final BrowseController browse;
  final Haptics haptics;

  /// Null until the player has started (after the permission prompts).
  final ValueListenable<PlayerController?> player;

  /// The shell's (AppShell owns back, and with it leaving selection mode).
  /// Null when the screen stands alone (tests): then it owns both, and the
  /// mini player.
  final SelectionController? selection;

  /// The header's settings button and the empty library's ENTER PATHS
  /// (main.py `switch_to_settings`); null leaves them out.
  final void Function([SettingsPage?])? onOpenSettings;

  /// The Companion manager: Keep on the computer in the menus and the selection
  /// bar. Null leaves them out.
  final CompanionSyncManager? sync;

  /// Long-press → Redownload (Different Quality): opens Search tab on Tracks
  /// with `"<title> <artist>"`.
  final ValueChanged<Track>? onRedownloadTrack;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  LibraryController get controller => widget.controller;
  BrowseController get browse => widget.browse;
  late final _conversion = ConvertCopies(controller, (message) {
    if (mounted) _snack(message);
  });

  bool get _canConvert =>
      controller.canWrite &&
      (isLocalPhoneTranscoderSupported || widget.sync?.isConnected == true);

  void _convert(List<Track> tracks) {
    final sync = widget.sync;
    unawaited(
      _conversion.show(
        context,
        tracks,
        host: sync?.isConnected == true ? sync?.client : null,
        hostName: sync?.macName('Connected computer'),
      ),
    );
  }

  StreamSubscription<String>? _messages;
  StreamSubscription<String>? _libraryMessages;

  /// library.py's multi-select, shared by every view.
  late final SelectionController selection =
      widget.selection ?? SelectionController();
  bool get _standalone => widget.selection == null;

  /// The search box. `show_filtered` (the Search landing) sets the query
  /// from outside, so the box follows the controller.
  late final _search = TextEditingController(text: controller.query);

  /// Playlists, from here and from the player's screens.
  late final playlists = PlaylistActions(
    browse: browse,
    player: widget.player,
    haptics: widget.haptics,
    sync: widget.sync,
  );

  @override
  void initState() {
    super.initState();
    PlaylistActions.current = playlists;
    widget.player.addListener(_bindMessages);
    _bindMessages();
    _libraryMessages = controller.messages.listen(_snack);
    controller.addListener(_syncSearch);
    selection.addListener(_onSelection);
  }

  /// Selecting began or ended: the list makes room for the bar. What is
  /// ticked is for the rows and the bar to show.
  late bool _picking = selection.active;
  void _onSelection() {
    if (selection.active != _picking) {
      setState(() => _picking = selection.active);
    }
  }

  void _syncSearch() {
    if (_search.text != controller.query) _search.text = controller.query;
  }

  void _bindMessages() {
    _messages?.cancel();
    _messages = widget.player.value?.messages.listen(_snack);
  }

  void _snack(String text) => notifyText('Library', text);

  @override
  void dispose() {
    widget.player.removeListener(_bindMessages);
    _messages?.cancel();
    _libraryMessages?.cancel();
    controller.removeListener(_syncSearch);
    selection.removeListener(_onSelection);
    if (identical(PlaylistActions.current, playlists)) {
      PlaylistActions.current = null;
    }
    _search.dispose();
    if (_standalone) selection.dispose();
    super.dispose();
  }

  PlayerController? _playerOrSnack() {
    final player = widget.player.value;
    if (player == null) _snack('The player is still starting.');
    return player;
  }

  void _play(Track t) {
    _playerOrSnack()?.playTrack(
      t,
      context: controller.visible,
      generalView: controller.isGeneralView && !controller.closestMatch,
    );
  }

  /// A track under an album or playlist row plays that album or playlist
  /// from it (`source=("album", artist, album)` / `("playlist", id)`).
  void _playInContext(Track t, List<Track> context) {
    _playerOrSnack()?.playTrack(t, context: context);
  }

  /// The genre row's play button: its tracks, newest first, from the top.
  Future<void> _playGenre(GenreRow g) async {
    final player = _playerOrSnack();
    if (player == null) return;
    final tracks = await browse.genreTracks(g.name);
    if (tracks.isEmpty) {
      _snack('No tracks found for ${g.name}');
      return;
    }
    await player.playTrack(tracks.first, context: tracks);
  }

  @override
  Widget build(BuildContext context) {
    final screen = _screen();
    if (!_standalone) return screen;
    // Standalone, the screen is the root: back leaves selection mode, then
    // sends the app to the background (AppShell does this in the app).
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (selection.active) {
          selection.exit();
          return;
        }
        _appChannel.invokeMethod('moveTaskToBack').ignore();
      },
      child: screen,
    );
  }

  Widget _screen() {
    return Scaffold(
      body: ListenableBuilder(
        listenable: Listenable.merge([controller, browse]),
        builder: (context, _) {
          final hPad = Tokens.pagePad(context);
          final showViewBar = browse.views.length >= 2;
          // On a short, wide phone the two bars stacked above the selection
          // and player can leave less than a song between them.
          final size = MediaQuery.sizeOf(context);
          final beside = _picking && size.width >= 640 && size.height < 480;
          final search = GlassSearchBar(
            controller: _search,
            hintText: 'Search artists, albums, tracks…',
            grouped: true,
            margin: beside
                ? const EdgeInsets.symmetric(horizontal: 8)
                : EdgeInsets.fromLTRB(hPad, 0, hPad, 8),
            onChanged: controller.setQuery,
            onClear: () {
              _search.clear();
              controller.setQuery('');
            },
          );
          final views = Padding(
            padding: beside
                ? EdgeInsets.zero
                : EdgeInsets.fromLTRB(hPad, 0, hPad, 8),
            child: ViewBar(
              views: browse.views,
              selected: browse.view,
              onSelect: browse.setView,
              grouped: true,
            ),
          );
          return PageHeader(
            title: 'Library',
            caption: _caption(),
            actions: [
              if (beside) ...[
                Expanded(flex: 2, child: search),
                if (showViewBar)
                  SizedBox(width: 48.0 * browse.views.length, child: views),
              ],
              if (browse.view == LibraryView.playlists && controller.canWrite)
                HeaderAction(
                  icon: Icons.add_rounded,
                  tooltip: 'New playlist',
                  accent: true,
                  onPressed: () => playlists.createMenu(context),
                ),
              _sortMenu(),
              if (controller.canScan)
                HeaderAction(
                  icon: controller.cancelScan == null
                      ? Icons.refresh_rounded
                      : Icons.stop_rounded,
                  tooltip: controller.cancelScan == null
                      ? 'Scan library'
                      : 'Cancel library scan',
                  accent: true,
                  onPressed: controller.scanning
                      ? controller.cancelScan
                      : controller.scan,
                ),
              if (widget.onOpenSettings case final open?)
                HeaderAction(
                  icon: Icons.settings_outlined,
                  tooltip: 'Settings',
                  onPressed: () => open(),
                ),
            ],
            bottom: [
              if (!beside) ...[search, if (showViewBar) views],
              // Always there, folded to nothing between scans: a scan
              // redraws the banner only (PLAN_SCAN_UI.md S1).
              ScanBanner(state: controller.scanState),
            ],
            child: Builder(builder: _body),
          );
        },
      ),
    );
  }

  /// The header caption: how many items the current view shows.
  String? _caption() {
    final c = controller;
    final b = browse;
    if (c.state != LoadState.ready) return null;
    if (b.view == LibraryView.tracks) {
      final filtered = c.rows.length != c.everything;
      return filtered
          ? '${c.rows.length} of ${c.everything} tracks${c.closestMatch ? ' · closest' : ''}'
          : '${c.everything} track${c.everything == 1 ? '' : 's'}';
    }
    if (b.loading && b.rows.isEmpty) return null;
    final unit = b.view.label.toLowerCase();
    final filtered = b.shown != b.total;
    return filtered
        ? '${b.shown} of ${b.total} $unit${b.closestMatch ? ' · closest' : ''}'
        : '${b.total} $unit';
  }

  Widget _body(BuildContext context) {
    final shellBottom = ShellInsets.bottomOf(context);
    final topChromeHeight = HeaderInsets.topOf(context);
    var listBottomPad = shellBottom + (_picking ? 72.0 : 0.0) + 16.0;
    if (_picking && MediaQuery.sizeOf(context).height < 480) {
      // At the largest text size even one row can be taller than the gap.
      // Keep its title and centre tappable between the two fixed bars.
      final half = TrackRow.heightOf(context) / 2;
      final space = MediaQuery.sizeOf(context).height - topChromeHeight;
      listBottomPad = math.min(
        listBottomPad,
        math.max(0.0, space - half - math.min(half, kMinInteractiveDimension)),
      );
    }

    final content = switch (controller.state) {
      LoadState.loading => const Center(child: CircularProgressIndicator()),
      LoadState.error => _ErrorView(message: controller.error ?? ''),
      LoadState.ready => Stack(
        fit: StackFit.expand,
        children: [
          if (controller.everything == 0 && !controller.scanning)
            _emptyRoom(
              context,
              EdgeInsets.only(top: topChromeHeight, bottom: shellBottom),
              _EmptyLibrary(
                onEnterPaths: widget.onOpenSettings == null
                    ? null
                    : () => widget.onOpenSettings!(SettingsPage.storage),
              ),
            )
          else
            FadeOnChange(
              of: browse.view,
              child: browse.view == LibraryView.tracks
                  ? _tracksList(
                      topPadding: topChromeHeight,
                      bottomPadding: listBottomPad,
                    )
                  : BrowseList(
                      controller: browse,
                      player: widget.player,
                      onPlayTrack: _playInContext,
                      onTrackMenu: _trackMenu,
                      onAlbumMenu: _albumMenu,
                      onArtistMenu: _artistMenu,
                      onGreyTrack: _greySheet,
                      onPlayGenre: _playGenre,
                      selection: selection,
                      playlists: playlists,
                      topPadding: topChromeHeight,
                      bottomPadding: listBottomPad,
                    ),
            ),
        ],
      ),
    };

    return Stack(
      fit: StackFit.expand,
      children: [
        content,
        // It rises from behind the bars at the bottom, and goes back there.
        Positioned(
          left: 0,
          right: 0,
          bottom: shellBottom,
          child: ListenableBuilder(
            listenable: selection,
            builder: (context, _) => Reveal(
              child: !selection.active
                  ? null
                  : Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _SelectionBar(
                        selection: selection,
                        onPlay: () => _selectionPlay(replace: true),
                        onQueue: () => _selectionPlay(replace: false),
                        onAddToPlaylist: () => _addToPlaylist(
                          selection.tracks,
                          fromSelection: true,
                        ),
                        canWritePlaylists: controller.canWrite,
                        sendTarget: _keepTarget,
                        onSend: () => _send(selection.tracks),
                        onConvert: _canConvert
                            ? () => _convert([
                                ...selection.tracks,
                                ...selection.grey,
                              ])
                            : null,
                        greyCount: selection.grey.length,
                        onKeep: () {
                          final songs = selection.grey;
                          selection.exit();
                          unawaited(_keepGrey(songs));
                        },
                      ),
                    ),
            ),
          ),
        ),
        if (_standalone)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: ValueListenableBuilder(
              valueListenable: widget.player,
              builder: (context, player, _) => player == null
                  ? const SizedBox.shrink()
                  : SafeArea(top: false, child: MiniPlayer(player: player)),
            ),
          ),
      ],
    );
  }

  /// [empty] in the middle of the page, clear of the [chrome] over it. An
  /// iPhone on its side, or with its largest text, has no room for it all:
  /// there it scrolls under the header and the dock, as the lists do.
  Widget _emptyRoom(BuildContext context, EdgeInsets chrome, Widget empty) {
    if (Theme.of(context).platform != TargetPlatform.iOS) {
      return Padding(padding: chrome, child: empty);
    }
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        padding: chrome,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: math.max(0, box.maxHeight - chrome.vertical),
          ),
          child: empty,
        ),
      ),
    );
  }

  Widget _tracksList({
    required double topPadding,
    required double bottomPadding,
  }) => ListView.builder(
    key: PageStorageKey('library-tracks-${browse.listing}'),
    padding: EdgeInsets.only(top: topPadding, bottom: bottomPadding),
    // A fixed extent lets Flutter lay out only the visible rows and
    // jump-scroll without measuring the rest.
    itemExtent: TrackRow.heightOf(context),
    itemCount: controller.rows.length,
    itemBuilder: (context, i) {
      final t = controller.rows[i];
      return LiveTrackRow(
        track: t,
        player: widget.player,
        selection: selection,
        onPlay: () => _play(t),
        onMenu: () => _trackMenu(t),
        onGrey: () => _greySheet(t),
      );
    },
  );

  /// library.py `_open_sort_menu`: the options depend on the view. Tracks
  /// and Albums share one sort, as in Flet. Tracks also has the tick for
  /// songs not on this phone (4.5), kept whatever the sort.
  static const _showAllItem = #showAll;

  Widget _sortMenu() {
    Widget menu<T extends Object>(
      List<T> values,
      T current,
      String Function(T) label,
      ValueChanged<T> onSelected, {
      bool showAllTick = false,
    }) => Builder(
      // The menu grows out of the button, so it needs the button's context.
      builder: (anchor) => HeaderAction(
        icon: Icons.sort_rounded,
        tooltip: 'Sort',
        onPressed: () async {
          final picked = await showAnchoredMenu<Object>(
            anchor,
            selected: current,
            items: [
              for (final v in values)
                AnchoredMenuItem<Object>(value: v, label: label(v)),
              if (showAllTick)
                AnchoredMenuItem<Object>(
                  value: _showAllItem,
                  label: 'Show tracks not on this phone',
                  checked: controller.showAll,
                  dividerBefore: true,
                ),
            ],
          );
          if (!mounted || picked == null) return;
          if (picked is T) {
            onSelected(picked);
          } else {
            controller.setShowAll(!controller.showAll);
          }
        },
      ),
    );
    return switch (browse.view) {
      LibraryView.tracks => menu(
        LibrarySort.values,
        controller.sort,
        (s) => s.label,
        controller.setSort,
        showAllTick: controller.greyCount > 0 || !controller.showAll,
      ),
      LibraryView.albums => menu(
        LibrarySort.values,
        controller.sort,
        (s) => s.label,
        controller.setSort,
      ),
      LibraryView.artists => menu(
        ArtistSort.values,
        browse.artistSort,
        (s) => s.label,
        browse.setArtistSort,
      ),
      LibraryView.genres => menu(
        GenreSort.values,
        browse.genreSort,
        (s) => s.label,
        browse.setGenreSort,
      ),
      LibraryView.playlists => menu(
        PlaylistSort.values,
        browse.playlistSort,
        (s) => s.label,
        browse.setPlaylistSort,
      ),
    };
  }

  /// Keep on (computer) (5.3 H4): offered unless the computer keeps every
  /// song already.
  CompanionTarget? get _keepTarget => switch (widget.sync) {
    final s? when !s.computerKeepsAll => companionTarget(s),
    _ => null,
  };

  /// library.py `_open_album_context_menu`: Play Album, Add Album to
  /// Queue, Keep Album on the computer.
  void _albumMenu(AlbumRow a) {
    widget.haptics.trigger('long_press');
    final player = widget.player.value;
    final sync = widget.sync;
    final target = _keepTarget;
    final grey = controller.greyOfAlbum(a);
    showFrostedSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                a.displayTitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                '${a.displayArtist}  ·  ${(a.trackCount ?? 0) + grey.length} tracks'
                '${grey.isEmpty ? '' : '  ·  ${grey.length} not on this phone'}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: sheet.tones.dim, fontSize: 12),
              ),
            ),
            Divider(height: 1, color: sheet.tones.borderSubtle),
            ListTile(
              leading: const Icon(Icons.play_arrow_rounded),
              title: const Text('Play Album'),
              enabled: player != null,
              onTap: () async {
                Navigator.pop(sheet);
                final tracks = await browse.albumTracks(a);
                if (grey.isNotEmpty) {
                  _snack('${grey.length} not on this phone, skipped.');
                }
                if (tracks.isNotEmpty) {
                  await player!.playTrack(tracks.first, context: tracks);
                }
              },
            ),
            if (grey.any((t) => t.canGet))
              ListTile(
                leading: const Icon(Icons.download_rounded),
                title: Text(
                  'Keep ${songsLabel([for (final t in grey)
                    if (t.canGet) t])} on this phone',
                ),
                onTap: () {
                  Navigator.pop(sheet);
                  unawaited(_keepGrey(grey));
                },
              ),
            ListTile(
              leading: const Icon(Icons.playlist_add_rounded),
              title: const Text('Add Album to Queue'),
              enabled: player != null,
              onTap: () async {
                Navigator.pop(sheet);
                final tracks = await browse.albumTracks(a);
                for (final t in tracks) {
                  player!.queueLast(t);
                }
                widget.haptics.trigger('swipe_queue');
                _snack('Added ${tracks.length} tracks to queue.');
              },
            ),
            if (target != null)
              ListTile(
                leading: Icon(target.icon, color: sheet.success),
                title: Text('Keep Album on ${target.name}'),
                onTap: () async {
                  Navigator.pop(sheet);
                  final tracks = await browse.albumTracks(a);
                  if (tracks.isEmpty) {
                    _snack('No tracks found for this album.');
                  } else {
                    await keepOnComputer(sync!, tracks);
                  }
                },
              ),
            if (_canConvert)
              ListTile(
                leading: const Icon(Icons.autorenew_rounded),
                title: const Text('Convert…'),
                onTap: () async {
                  Navigator.pop(sheet);
                  final tracks = await browse.albumTracks(a);
                  if (mounted) _convert([...tracks, ...grey]);
                },
              ),
            if (controller.canWrite)
              ListTile(
                leading: const Icon(Icons.edit_rounded),
                title: const Text('Edit'),
                onTap: () async {
                  Navigator.pop(sheet);
                  final like =
                      (await browse.albumTracks(a)).firstOrNull ??
                      grey.firstOrNull;
                  if (!mounted) return;
                  await _edit(EditKind.album, id: a.id, like: like);
                },
              ),
          ],
        ),
      ),
    );
  }

  /// An artist: Edit, and Keep on this phone for the songs it lacks.
  void _artistMenu(ArtistRow a) {
    widget.haptics.trigger('long_press');
    final grey = controller.greyOfArtist(a.id);
    showGreyGroupSheet(
      context,
      title: a.displayName,
      songs: grey,
      keep: () => _keepGrey(grey),
      convert: _canConvert
          ? () => _convert([...controller.localOfArtist(a.id), ...grey])
          : null,
      edit: controller.canWrite && a.name != null
          ? () => _edit(EditKind.artist, id: a.id)
          : null,
    );
  }

  /// A song this phone lacks: where it is, what it weighs, Keep.
  void _greySheet(Track t) {
    widget.haptics.trigger('long_press');
    final sync = widget.sync;
    final kept = sync?.keepHere.isKept(t.songUid) ?? false;
    showGreySheet(
      context,
      t,
      select: () => selection.enable(t),
      delete: controller.canWrite && t.songUid != null
          ? () => _deleteGrey(t)
          : null,
      kept: kept,
      keep: sync == null || t.songUid == null
          ? null
          : kept
          ? _keepAction(t)
          : () => _keepGrey([t]),
      keepWhen: sync == null ? null : keepWhenLabel(sync.keepWhen),
      playsOn: widget.player.value?.computer?.on,
      play: _streamAction(t),
      playNext: _streamAction(t, next: true),
      convert: _canConvert && widget.sync?.isConnected == true
          ? () => _convert([t])
          : null,
      edit: controller.canWrite && t.songUid != null
          ? () => _edit(EditKind.song, uid: t.songUid, like: t)
          : null,
    );
  }

  /// Play or Play next on a grey song: it streams (5.0 D2.5).
  VoidCallback? _streamAction(Track t, {bool next = false}) {
    if (t.songUid == null) return null;
    final onMac = widget.player.value?.computer?.active == true;
    if ((next || !onMac) && widget.sync?.streamer == null) return null;
    return () => streamGrey(
      widget.sync,
      widget.player.value,
      t,
      next: next,
      say: _snack,
    );
  }

  /// "Keep on this phone" (5.0 D.3): marks the song, or unmarks it; a
  /// marked song comes on its own when this phone keeps what is marked.
  VoidCallback? _keepAction(Track t) {
    final sync = widget.sync, uid = t.songUid;
    if (sync == null || uid == null) return null;
    final on = !sync.keepHere.isKept(uid);
    return () async {
      await sync.keepHere.mark([uid], on: on);
      _snack(on ? 'Kept on this phone' : 'No longer kept on this phone');
      if (on) unawaited(sync.fillKeep());
    };
  }

  /// The Edit of a row, which looks like the song [like] where the library
  /// itself has no picture of it.
  Future<void> _edit(EditKind kind, {int? id, String? uid, Track? like}) =>
      editItem(
        context,
        controller,
        kind,
        id: id,
        uid: uid,
        cover: like == null
            ? null
            : (size) => SongCover(
                path: like.path.isEmpty
                    ? streamPath(like.songUid ?? '')
                    : like.path,
                artist: like.artist,
                album: like.album,
                size: size,
              ),
        say: _snack,
      );

  Future<void> _editSong(Track t) async {
    final uid = t.songUid ?? await controller.repository?.songUidAt(t.path);
    if (uid != null && mounted) await _edit(EditKind.song, uid: uid, like: t);
  }

  /// Delete from library for a song this phone has no file of.
  Future<void> _deleteGrey(Track t) async {
    final nowhere = (t.place ?? 'Nowhere') == 'Nowhere';
    final ok = await confirmDelete(
      context,
      title: 'Delete from library?',
      message:
          "'${t.title}' is deleted from your library on every device you "
          'have linked, with its play history and its place in playlists.'
          '${nowhere ? '' : '\n\nFiles of it on other devices stay on disk, '
                    'but those devices stop listing them, so the song does '
                    'not come back.'}',
    );
    if (!ok || !mounted) return;
    _snack(await controller.deleteGreyFromLibrary(t.songUid!));
  }

  Future<void> _keepGrey(List<Track> songs) =>
      keepGrey(widget.sync, songs, say: _snack);

  void _trackMenu(Track t) {
    widget.haptics.trigger('long_press');
    final player = widget.player.value;
    final writable = controller.canWrite;
    showTrackMenu(
      context,
      t,
      (
        select: () => selection.enable(t),
        playNext: player == null
            ? null
            : () {
                player.queueNext(t);
                widget.haptics.trigger('swipe_queue');
              },
        addToQueue: player == null
            ? null
            : () {
                player.queueLast(t);
                widget.haptics.trigger('swipe_queue');
              },
        startRadio: player?.autoplay == null
            ? null
            : () {
                player!.autoplay!.startRadio(t);
                widget.haptics.trigger('swipe_queue');
              },
        addToPlaylist: writable ? () => _addToPlaylist([t]) : null,
        removeFromDevice: writable && t.path.isNotEmpty
            ? () => _removeTrack(t)
            : null,
        deleteFromLibrary: writable && t.path.isNotEmpty
            ? () => _deleteTrack(t)
            : null,
      ),
      redownload: widget.onRedownloadTrack == null
          ? null
          : () => widget.onRedownloadTrack!(t),
      sendLabel: _keepTarget?.label,
      send: _keepTarget == null ? null : () => _send([t]),
      kept: widget.sync?.keepHere.isKept(t.songUid) ?? false,
      keep: _keepAction(t),
      convert: _canConvert ? () => _convert([t]) : null,
      edit: writable ? () => _editSong(t) : null,
      sendToFriend: switch (widget.sync?.friends) {
        final f? when cardFriends(f).isNotEmpty => () => sendToFriend(
          context,
          f,
          path: t.path,
          songUid: t.songUid,
          what: '“${t.title}”',
        ),
        _ => null,
      },
      addToShared: switch (widget.sync?.friends) {
        final f? when canAddShared(f) => () => addToShared(
          context,
          f,
          path: t.path,
          songUid: t.songUid,
          what: '“${t.title}”',
        ),
        _ => null,
      },
    );
  }

  /// Keep on (computer) (5.3 H4): no dialog, the result is a snackbar; a
  /// selection ends.
  void _send(List<Track> tracks) {
    final sync = widget.sync;
    if (sync == null) return;
    // The button is off with nothing selected.
    if (tracks.isEmpty) return;
    unawaited(keepOnComputer(sync, tracks));
    if (selection.active) selection.exit();
  }

  /// library.py `_selection_play`: the selection, in the order it was
  /// picked, played now or added to the queue; selection mode ends.
  void _selectionPlay({required bool replace}) {
    final player = _playerOrSnack();
    if (player == null) return;
    final n = player.playBlock(selection.tracks, replace: replace);
    if (n > 0) widget.haptics.trigger('swipe_queue');
    final skipped = selection.grey.length;
    selection.exit();
    if (skipped > 0) _snack('$skipped not on this phone, skipped.');
  }

  /// The Add to Playlist sheet, for one track (the track menu) or the
  /// selection (which then ends).
  Future<void> _addToPlaylist(
    List<Track> tracks, {
    bool fromSelection = false,
  }) => playlists.addPaths(context, [
    for (final t in tracks)
      if (t.path.isNotEmpty) t.path,
  ], onDone: fromSelection ? selection.exit : null);

  /// Remove from this device: the file goes, the song stays. Under the
  /// last-copy rule (5.0 D.4) only when another device holds the very same
  /// file; otherwise it says why, and offers Delete from library instead.
  Future<void> _removeTrack(Track t) async {
    final c = await controller.lastCopy(t.path);
    if (!mounted) return;
    if (c == null) {
      _snack(
        'Couldn’t check whether another device holds this file, so it '
        'stays.',
      );
      return;
    }
    if (!c.safe) {
      final del = await confirmDelete(
        context,
        title: 'It can’t be removed from this phone',
        message:
            "${LibraryController.whyKept(c)}\n\nRemoving '${t.title}' here "
            'would lose it. To be rid of it, delete it from your library.',
        confirmLabel: 'Delete from library…',
        cancelLabel: 'Keep',
      );
      if (del && mounted) await _deleteTrack(t);
      return;
    }
    final ok = await confirmDelete(
      context,
      title: 'Remove from this device?',
      message:
          "The file of '${t.title}' is deleted from this phone to free "
          'space; ${c.same.join(' and ')} '
          '${c.same.length == 1 ? 'holds' : 'hold'} the very same file. The '
          'song stays in your library, and you can download it again.',
      confirmLabel: 'Remove',
    );
    if (!ok || !mounted) return;
    widget.player.value?.removePath(t.path);
    _snack(await controller.removeFromDevice(t.path));
  }

  /// Delete from library: the song goes on every linked device, the file on
  /// this phone with it.
  Future<void> _deleteTrack(Track t) async {
    final elsewhere = await controller.otherCopies(t.path);
    if (!mounted) return;
    final ok = await confirmDelete(
      context,
      title: 'Delete from library?',
      message:
          "'${t.title}' is deleted from your library on every device you "
          'have linked, with its play history and its place in playlists. '
          'The file on this phone is deleted too.'
          '${elsewhere.isEmpty ? '' : '\n\nThe files on ${elsewhere.join(' and ')} '
                    'stay on disk, but those devices stop listing them, so '
                    'the song does not come back.'}',
    );
    if (!ok || !mounted) return;
    widget.player.value?.removePath(t.path);
    _snack(await controller.deleteFromLibrary(t.path));
  }
}

/// library.py `_selection_bar`: cancel, the count, Play, Add to Queue, Add
/// to Playlist and Keep on the computer (when [sendTarget] is set). The actions are
/// disabled while nothing is ticked.
class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.selection,
    required this.onPlay,
    required this.onQueue,
    required this.onAddToPlaylist,
    required this.canWritePlaylists,
    required this.onSend,
    required this.greyCount,
    required this.onKeep,
    this.onConvert,
    this.sendTarget,
  });

  final SelectionController selection;
  final VoidCallback onPlay;
  final VoidCallback onQueue;
  final VoidCallback onAddToPlaylist;
  final bool canWritePlaylists;
  final VoidCallback onSend;

  /// Songs ticked that this phone has no file of; they can only be kept
  /// here.
  final int greyCount;
  final VoidCallback onKeep;
  final VoidCallback? onConvert;
  final CompanionTarget? sendTarget;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final some = selection.tracks.isNotEmpty;
    final compact = MediaQuery.sizeOf(context).width < 400 && onConvert != null;
    return SelectionBar(
      count: selection.count,
      onExit: selection.exit,
      actions: [
        IconButton(
          icon: const Icon(Icons.play_arrow_rounded),
          color: accent,
          tooltip: 'Play',
          onPressed: some ? onPlay : null,
        ),
        IconButton(
          icon: const Icon(Icons.playlist_add_check_rounded),
          color: accent,
          tooltip: 'Add to Queue',
          onPressed: some ? onQueue : null,
        ),
        IconButton(
          icon: const Icon(Icons.playlist_add_rounded),
          color: CategoryPalette.of(context).playlist,
          tooltip: 'Add to Playlist',
          onPressed: some && canWritePlaylists ? onAddToPlaylist : null,
        ),
        if (!compact && sendTarget != null)
          IconButton(
            icon: Icon(sendTarget!.icon),
            color: context.success,
            tooltip: sendTarget!.label,
            onPressed: some ? onSend : null,
          ),
        if (!compact && greyCount > 0)
          IconButton(
            icon: const Icon(Icons.download_rounded),
            color: accent,
            tooltip: 'Keep $greyCount on this phone',
            onPressed: onKeep,
          ),
        if (compact)
          PopupMenuButton<VoidCallback>(
            tooltip: 'More selection actions',
            onSelected: (run) => run(),
            itemBuilder: (_) => [
              if (sendTarget case final target?)
                PopupMenuItem(
                  value: onSend,
                  enabled: some,
                  child: Text(target.label),
                ),
              if (greyCount > 0)
                PopupMenuItem(
                  value: onKeep,
                  child: Text('Keep $greyCount on this phone'),
                ),
              PopupMenuItem(
                value: onConvert,
                enabled: selection.count > 0,
                child: const Text('Convert…'),
              ),
            ],
          )
        else if (onConvert != null)
          IconButton(
            icon: const Icon(Icons.autorenew_rounded),
            tooltip: 'Convert…',
            onPressed: selection.count > 0 ? onConvert : null,
          ),
      ],
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          'Could not open the library.\n\n$message\n\n'
          'Android: run tool/push_db.sh from the computer, then restart.\n'
          'Desktop: --dart-define=LIBRARY_DB=/path/to/library.db',
          textAlign: TextAlign.center,
          style: TextStyle(color: context.tones.dim),
        ),
      ),
    );
  }
}

/// library.py `_empty_label`, with ENTER PATHS (Settings → Storage).
class _EmptyLibrary extends StatelessWidget {
  const _EmptyLibrary({this.onEnterPaths});

  final VoidCallback? onEnterPaths;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.library_music_outlined,
            color: accent.withValues(alpha: 0.3),
            size: 80,
          ),
          const SizedBox(height: 12),
          Text(
            "It's empty in here.",
            style: TextStyle(
              color: context.tones.text,
              fontSize: 20,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'Your music library is currently empty.\nIndex your folders to start listening.',
            textAlign: TextAlign.center,
            style: TextStyle(color: context.tones.dim, fontSize: 14),
          ),
          if (onEnterPaths != null) ...[
            const SizedBox(height: 20),
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: accent),
              icon: const Icon(Icons.settings_rounded, size: 16),
              label: const Text('ENTER PATHS', style: TextStyle(fontSize: 13)),
              onPressed: onEnterPaths,
            ),
          ],
        ],
      ),
    );
  }
}
