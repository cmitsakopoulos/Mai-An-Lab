import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mai_an_core/song_match.dart' show EditKind;
import 'package:maian_native/maian_native.dart';
import 'package:path_provider/path_provider.dart';

import '../core/haptics.dart';
import '../core/notify.dart';
import '../data/library_repository.dart';
import '../player/player_controller.dart';
import '../settings/friend_playlists_ui.dart' show canShare, sharePlaylist;
import '../sync/friends_phone.dart';
import '../sync/sync_manager.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import 'browse_controller.dart';
import 'browse_view.dart' show playlistAccent;
import 'edit_sheet.dart';
import 'library_dialogs.dart';
import 'm3u.dart';
import 'playlist_cover.dart';
import 'playlist_page.dart';
import 'playlist_sheets.dart';
import 'smart_playlists.dart';

/// Everything you can do to playlists from anywhere in the app: the
/// Library's Playlists tab, a playlist's page, Now Playing and the queue.
/// The Library screen makes one and registers it as [current] so the
/// player's screens (which only hold the player) can reach it.
class PlaylistActions {
  PlaylistActions({
    required this.browse,
    required this.player,
    this.haptics,
    this.sync,
    Future<String?> Function()? documentsDir,
    Future<bool> Function(String path)? shareFile,
  }) : documentsDir = documentsDir ?? (Platform.isIOS ? _documents : null),
       shareFile = shareFile ?? (Platform.isIOS ? MaianNative.shareFile : null);

  /// iPhone: the app's Documents (Files → On My iPhone → Mai An), where
  /// exported playlists go in a Playlists folder. Null on Android.
  final Future<String?> Function()? documentsDir;

  /// iPhone: the share sheet for an exported playlist.
  final Future<bool> Function(String path)? shareFile;

  static Future<String?> _documents() async =>
      (await getApplicationDocumentsDirectory()).path;

  final BrowseController browse;
  final ValueListenable<PlayerController?> player;
  final Haptics? haptics;

  /// Asks the Mac for songs this phone lacks (4.5); null when not paired.
  final CompanionSyncManager? sync;

  static PlaylistActions? current;

  bool get canWrite => browse.library.canWrite;

  // ── playing ──────────────────────────────────────────────────────────────

  /// Play [p] from the top, or shuffled. A live smart playlist refills
  /// first.
  Future<void> play(
    BuildContext context,
    PlaylistRow p, {
    bool shuffle = false,
  }) async {
    final say = _sayer(context);
    await browse.refreshIfLive(p);
    final tracks = await browse.playlistTracks(p.id);
    final grey = await browse.playlistGrey(p.id);
    if (tracks.isEmpty) {
      say(
        grey.isEmpty
            ? '${p.displayName} is empty.'
            : 'None of ${p.displayName} is on this phone yet. '
                  'Open it to download its songs.',
      );
      return;
    }
    playTracks(say, tracks, shuffle: shuffle);
    if (grey.isNotEmpty) say(notOnPhone(grey.length));
  }

  /// "3 songs are not on this phone, so they are skipped."
  static String notOnPhone(int n) =>
      '$n ${n == 1 ? 'song is' : 'songs are'} not on this phone, '
      'so ${n == 1 ? 'it is' : 'they are'} skipped.';

  /// [tracks] as the queue, from [from] (else the first). Library shuffle
  /// (which would play the whole library) is turned off first: this plays
  /// the playlist, in its order or shuffled once here.
  void playTracks(
    void Function(String) say,
    List<Track> tracks, {
    bool shuffle = false,
    Track? from,
  }) {
    final p = player.value;
    if (p == null) {
      say('The player is still starting.');
      return;
    }
    final list = [...tracks];
    if (shuffle) list.shuffle(math.Random());
    if (p.shuffle) p.disableShuffleOrder();
    unawaited(
      p.playTrack(from ?? list.first, context: list, source: 'playlist'),
    );
    haptics?.trigger('swipe_queue');
  }

  // ── navigation ───────────────────────────────────────────────────────────

  Future<void> open(BuildContext context, PlaylistRow p) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) =>
              PlaylistPage(actions: this, playlistId: p.id, initial: p),
        ),
      );

  Future<void> _openById(BuildContext context, int id) async {
    final p = await browse.playlist(id);
    if (p != null && context.mounted) await open(context, p);
  }

  // ── making playlists ─────────────────────────────────────────────────────

  /// The "+" button: new, smart, save the queue, import.
  Future<void> createMenu(BuildContext context) async {
    if (!_writable(context)) return;
    final choice = await showCreatePlaylistSheet(
      context,
      canSaveQueue: _queuePaths().isNotEmpty,
    );
    if (choice == null || !context.mounted) return;
    switch (choice) {
      case CreateChoice.plain:
        await createPlain(context);
      case CreateChoice.smart:
        await createSmart(context);
      case CreateChoice.saveQueue:
        await saveQueue(context);
      case CreateChoice.importM3u:
        await importM3u(context);
    }
  }

  /// Ask for a name, make the playlist with [paths], and open it (an empty
  /// one opens straight on Add songs).
  Future<void> createPlain(
    BuildContext context, {
    List<String> paths = const [],
    String initialName = '',
    bool openAfter = true,
  }) async {
    if (!_writable(context)) return;
    final say = _sayer(context);
    int? made;
    await showPlaylistNameDialog(
      context,
      initial: initialName,
      onSubmit: (name) async {
        final (id, err) = await browse.createPlaylist(name, paths: paths);
        if (err != null) return 'Could not create the playlist: $err';
        made = id;
        return null;
      },
    );
    if (made == null) return;
    if (paths.isNotEmpty) {
      say('Saved ${_songs(paths.length)}.');
    }
    if (openAfter && context.mounted) await _openById(context, made!);
  }

  /// The smart playlist builder; a walk starts from [seed] (else the
  /// playing song).
  Future<void> createSmart(
    BuildContext context, {
    SmartKind kind = SmartKind.walk,
    Track? seed,
  }) async {
    if (!_writable(context)) return;
    final say = _sayer(context);
    final picked = await showSmartPlaylistSheet(
      context,
      kind: kind,
      seed: seed,
      suggested: _playingTrack(),
      preview: (rule) async {
        final repo = browse.library.repository;
        if (repo == null) return const <Track>[];
        final paths = await resolveSmartRule(
          rule,
          repo,
          browse.library.stations,
        );
        final byPath = {for (final t in browse.library.allTracks) t.path: t};
        return [for (final p in paths) ?byPath[p]];
      },
      genres: () async {
        final repo = browse.library.repository;
        if (repo == null) return <String>[];
        return [for (final g in await repo.allGenres('name')) g.name];
      },
      pickSeed: (ctx) async => (await showTrackPicker(
        ctx,
        tracks: browse.library.allTracks,
        title: 'Start the walk from…',
        multi: false,
      ))?.first,
    );
    if (picked == null) return;
    final (name, rule) = picked;
    final free =
        await browse.library.repository?.freePlaylistName(name) ?? name;
    final (id, err) = await browse.createSmart(free, rule);
    if (err != null || id == null) {
      say(err ?? 'Could not make the playlist.');
      return;
    }
    haptics?.trigger('playlist_edit');
    if (context.mounted) await _openById(context, id);
  }

  /// The playing song and everything after it, as a new playlist.
  Future<void> saveQueue(BuildContext context, {bool openAfter = true}) async {
    final paths = _queuePaths();
    if (paths.isEmpty) {
      _sayer(context)('Nothing is queued.');
      return;
    }
    await createPlain(
      context,
      paths: paths,
      initialName: 'Queue ${_today()}',
      openAfter: openAfter,
    );
  }

  Future<void> importM3u(BuildContext context) async {
    if (!_writable(context)) return;
    final say = _sayer(context);
    final folder = await browse.library.libraryFolderPath();
    final docs = await documentsDir?.call();
    final files = await findM3uFiles(libraryFolder: folder, documentsDir: docs);
    if (!context.mounted) return;
    if (files.isEmpty) {
      say(
        docs != null
            ? 'No .m3u or .m3u8 files found. Put one in Files → On My '
                  'iPhone → ${await MaianNative.appName() ?? 'Mai An'} → '
                  '$kIosPlaylistsFolder and try again.'
            : 'No .m3u or .m3u8 files found. Put one in your Downloads '
                  'folder and try again.',
      );
      return;
    }
    final f = await showM3uPicker(context, files);
    if (f == null) return;
    final (id, matched, missed, err) = await browse.importM3u(f.path);
    if (err != null || id == null) {
      say(err ?? 'Could not import it.');
      return;
    }
    say(
      'Imported ${_songs(matched)}'
      '${missed > 0 ? ', $missed not in your library' : ''}.',
    );
    if (context.mounted) await _openById(context, id);
  }

  // ── adding songs ─────────────────────────────────────────────────────────

  /// The Add to Playlist sheet for [paths]. [onDone] runs after they went
  /// in (a selection ends).
  Future<void> addPaths(
    BuildContext context,
    List<String> paths, {
    VoidCallback? onDone,
  }) async {
    if (paths.isEmpty || !_writable(context)) return;
    final say = _sayer(context);
    final playlists = await browse.playlistsByName();
    if (!context.mounted) return;
    final picked = await showAddToPlaylistSheet(context, playlists);
    if (!context.mounted || picked == null) return;
    switch (picked) {
      case (null, true):
        await createPlain(context, paths: paths, openAfter: false);
        onDone?.call();
      case (final PlaylistRow p, _):
        final err = await browse.addToPlaylist(p.id, paths);
        if (err != null) {
          say('Could not add: $err');
          return;
        }
        haptics?.trigger('playlist_edit');
        say(
          paths.length == 1
              ? 'Added to ${p.displayName}.'
              : 'Added ${_songs(paths.length)} to ${p.displayName}.',
        );
        onDone?.call();
      default:
    }
  }

  /// Now Playing's button: the playing song into a playlist.
  Future<void> addPlaying(BuildContext context) async {
    final t = _playingTrack();
    if (t == null) {
      _sayer(context)('Only songs in your library can go in a playlist.');
      return;
    }
    await addPaths(context, [t.path]);
  }

  /// Whether the queue has anything [saveQueue] would keep.
  bool get canSaveQueue => canWrite && _queuePaths().isNotEmpty;

  /// Pick songs from the library into [p].
  Future<int> addSongs(BuildContext context, PlaylistRow p) async {
    final say = _sayer(context);
    final have = {for (final t in await browse.playlistTracks(p.id)) t.path};
    if (!context.mounted) return 0;
    final picked = await showTrackPicker(
      context,
      tracks: browse.library.allTracks,
      title: 'Add to ${p.displayName}',
      already: have,
    );
    if (picked == null || picked.isEmpty) return 0;
    final err = await browse.addToPlaylist(p.id, [
      for (final t in picked) t.path,
    ]);
    if (err != null) {
      say('Could not add: $err');
      return 0;
    }
    haptics?.trigger('playlist_edit');
    say('Added ${_songs(picked.length)}.');
    return picked.length;
  }

  // ── one playlist ─────────────────────────────────────────────────────────

  /// A playlist row's long-press menu.
  Future<void> rowMenu(BuildContext context, PlaylistRow p) async {
    haptics?.trigger('long_press');
    final writable = canWrite;
    final picked = await showFrostedSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) {
        final accent = playlistAccent(sheet, p.color);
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
        final danger = sheet.status(const Color(0xFFFF4444));
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  title: Text(
                    p.displayName,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    playlistSubtitle(p),
                    style: TextStyle(color: sheet.tones.dim, fontSize: 12),
                  ),
                ),
                Divider(height: 1, color: sheet.tones.borderSubtle),
                item(
                  'play',
                  Icons.play_arrow_rounded,
                  'Play',
                  on: p.present > 0,
                ),
                item(
                  'shuffle',
                  Icons.shuffle_rounded,
                  'Shuffle',
                  on: p.present > 0,
                ),
                item('edit', Icons.edit_outlined, 'Edit', on: writable),
                item('dup', Icons.copy_rounded, 'Duplicate', on: writable),
                if (canShare(PhoneFriends.active))
                  item(
                    'share',
                    Icons.group_rounded,
                    'Share with friends…',
                    on: writable,
                  ),
                item(
                  'export',
                  Icons.ios_share_rounded,
                  'Export as M3U',
                  on: p.present > 0,
                ),
                item(
                  'delete',
                  Icons.delete_outline_rounded,
                  'Delete',
                  on: writable,
                  color: danger,
                ),
              ],
            ),
          ),
        );
      },
    );
    if (picked == null || !context.mounted) return;
    switch (picked) {
      case 'play':
        await play(context, p);
      case 'shuffle':
        await play(context, p, shuffle: true);
      case 'edit':
        await edit(context, p);
      case 'dup':
        await duplicate(context, p);
      case 'share':
        await share(context, p);
      case 'export':
        await export(context, p);
      case 'delete':
        await delete(context, p);
    }
  }

  /// Share with friends… (PLAN_FRIENDS F3).
  Future<void> share(BuildContext context, PlaylistRow p) async {
    final f = PhoneFriends.active;
    if (f == null) return;
    await sharePlaylist(context, f, p.id, p.displayName);
  }

  Future<void> edit(BuildContext context, PlaylistRow p) async {
    final smart = SmartRule.decode(p.rule);
    final saved = await editItem(
      context,
      browse.library,
      EditKind.playlist,
      id: p.id,
      cover: (double size) => PlaylistCover(
        tracks: browse.covers[p.id] ?? const [],
        accent: playlistAccent(context, p.color),
        size: size,
        icon: smart == null
            ? CategoryIcons.playlist
            : Icons.auto_awesome_rounded,
      ),
      say: _sayer(context),
    );
    if (saved) await browse.playlistEdited();
  }

  /// Returns the copy's id.
  Future<int?> duplicate(BuildContext context, PlaylistRow p) async {
    final say = _sayer(context);
    final (id, name, err) = await browse.duplicatePlaylist(p);
    if (err != null) {
      say('Could not duplicate: $err');
      return null;
    }
    say('Made “$name”.');
    return id;
  }

  Future<void> export(BuildContext context, PlaylistRow p) async {
    final say = _sayer(context);
    final docs = await documentsDir?.call();
    final dir = await m3uExportFolder(
      libraryFolder: await browse.library.libraryFolderPath(),
      documentsDir: docs,
    );
    if (dir == null) {
      say('No Downloads folder to save it in.');
      return;
    }
    final (path, err) = await browse.exportM3u(p, dir);
    if (err != null || path == null) {
      say('Could not export: $err');
      return;
    }
    if (docs == null) {
      say('Saved to $path');
      return;
    }
    // iPhone: where to find it in Files, then the share sheet (AirDrop,
    // Messages, Save to Files…).
    final name = path.split(Platform.pathSeparator).last;
    final app = await MaianNative.appName() ?? 'Mai An';
    say(
      dir.endsWith('${Platform.pathSeparator}$kIosPlaylistsFolder')
          ? 'Saved “$name” in Files → On My iPhone → $app → '
                '$kIosPlaylistsFolder.'
          : 'Saved to $path',
    );
    await shareFile?.call(path);
  }

  /// Returns whether it was deleted.
  Future<bool> delete(BuildContext context, PlaylistRow p) async {
    final say = _sayer(context);
    final ok = await confirmDelete(
      context,
      title: 'Delete Playlist?',
      message:
          "Permanently delete playlist '${p.displayName}'? Tracks will "
          'remain in your library.',
    );
    if (!ok) return false;
    final err = await browse.deletePlaylist(p.id);
    say(err == null ? 'Playlist deleted.' : 'Could not delete playlist: $err');
    return err == null;
  }

  // ── helpers ──────────────────────────────────────────────────────────────

  bool _writable(BuildContext context) {
    if (canWrite) return true;
    _sayer(context)('Playlists can\'t be changed: the library is read-only.');
    return false;
  }

  Track? _playingTrack() {
    final row = player.value?.nowPlaying;
    if (row == null || row.path.isEmpty) return null;
    for (final t in browse.library.allTracks) {
      if (t.path == row.path) return t;
    }
    return null;
  }

  /// The playing row and the ones after it that are library tracks.
  List<String> _queuePaths() {
    final p = player.value;
    if (p == null || p.queue.isEmpty) return const [];
    final known = {for (final t in browse.library.allTracks) t.path};
    final q = p.queue;
    final seen = <String>{};
    return [
      for (final r in q.entries.skip(math.max(0, q.currentIndex)))
        if (known.contains(r.path) && seen.add(r.path)) r.path,
    ];
  }

  /// A notification, safe after the page that asked is gone.
  static void Function(String) _sayer(BuildContext context) =>
      (text) => notifyText('Playlists', text);

  static void Function(String) sayer(BuildContext context) => _sayer(context);
}

String _songs(int n) => '$n ${n == 1 ? 'song' : 'songs'}';

String _today() {
  final d = DateTime.now();
  const m = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  return '${d.day} ${m[d.month - 1]}';
}

/// "12 songs · 48 min", plus "· 2 missing" and the smart rule's kind.
String playlistSubtitle(PlaylistRow p) {
  final parts = <String>[
    _songs(p.present),
    if (p.seconds > 0) formatLength(p.seconds),
    if (p.missing > 0) '${p.missing} missing',
  ];
  return parts.join('  ·  ');
}

/// "48 min", "2 h 5 min".
String formatLength(double seconds) {
  final m = (seconds / 60).round();
  if (m < 60) return '$m min';
  final h = m ~/ 60;
  final r = m % 60;
  return r == 0 ? '$h h' : '$h h $r min';
}
