// 4.5 D3: the Library lists every song; the ones this phone has no file of
// are grey, say where they are, and can be kept on this phone (5.3 H4).
import 'dart:io';

import 'notice_log.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/library_screen.dart';
import 'package:mai_an_lab/library/playlist_actions.dart';
import 'package:mai_an_lab/library/playlist_page.dart';
import 'package:mai_an_lab/library/track_query.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'sync_fakes.dart';

class _Host implements SyncHost {
  @override
  Object? pref(String key) => null;
  @override
  Future<void> savePref(String key, Object? value) async {}
  @override
  bool inBackground = false;
  @override
  void snack(String text, {SyncIcon? icon, bool red = false}) {}
  @override
  void showPinPrompt(PinPrompt prompt) {}
  @override
  void dismissPinPrompt(PinPrompt prompt) {}
  @override
  void showTransferPrompt(TransferPrompt prompt) {}
  @override
  void dismissTransferPrompt(TransferPrompt prompt) {}
  @override
  TransferQueue? get queue => null;
}

/// A manager that records what the Library asks of the Mac.
class _Spy extends CompanionSyncManager {
  _Spy() : super(_Host(), listenerFactory: (f) => FakeListener(f, []));
  final asked = <({List<String> uids})>[];

  @override
  Future<KeepWhen> keepSongs(List<String> uids) async {
    asked.add((uids: uids));
    return KeepWhen.freePath;
  }
}

void main() {
  late NoticeLog notices;
  setUp(() => notices = NoticeLog.start());

  late Directory dir;
  late LibraryRepository repo;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('grey_library');
    repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
      fletSeed: [
        ("INSERT INTO artists (id, name) VALUES (1, 'Ana')", const []),
        (
          "INSERT INTO albums (id, artist_id, title) VALUES (1, 1, 'One')",
          const [],
        ),
        (
          'INSERT INTO tracks (id, album_id, title, track_num, path, '
              "duration, format, added_date) VALUES (1, 1, 'Here', 1, "
              "'/m/here.flac', 200, 'flac', 100)",
          const [],
        ),
      ],
    );
    final album =
        (await repo.debugSelect('SELECT id FROM albums')).first.first! as int;
    await repo.debugExecute([
      (
        "INSERT INTO devices (uid, name, kind, created) VALUES "
            "('mac1', 'Studio computer', 'mac', 1)",
        const [],
      ),
      (
        'INSERT INTO locations (uid, kind, name, root, online, device) '
            "VALUES ('l-music', 'folder', 'Music', '/Users/x/Music', 1, 'mac1'),"
            "('l-arch', 'drive', 'Archive drive', '/Volumes/A', 0, 'mac1')",
        const [],
      ),
      for (final (uid, title) in [
        ('u-flac', 'On the computer'),
        ('u-arch', 'Drive'),
      ])
        (
          'INSERT INTO songs (uid, title, album_id, duration, created, updated) '
              "VALUES ('$uid', '$title', $album, 180, 50, 50)",
          const [],
        ),
      // An artist and an album that exist only on the Mac.
      (
        "INSERT INTO artists (uid, name, fold) VALUES ('a-bea', 'Bea', 'bea')",
        const [],
      ),
      (
        'INSERT INTO albums (uid, artist_id, title, fold) SELECT '
            "'al-two', id, 'Two', 'two' FROM artists WHERE uid = 'a-bea'",
        const [],
      ),
      (
        'INSERT INTO songs (uid, title, album_id, track_no, duration, created, '
            "updated) SELECT 'u-bea', 'Only Mac', al.id, 1, 150, 60, 60 "
            "FROM albums al WHERE al.uid = 'al-two'",
        const [],
      ),
      (
        'INSERT INTO song_artists (song_id, artist_id, role) SELECT s.id, '
            "al.artist_id, 'main' FROM songs s JOIN albums al "
            "ON al.id = s.album_id WHERE s.uid IN ('u-flac', 'u-arch', 'u-bea')",
        const [],
      ),
      for (final (uid, loc, size) in [
        ('u-flac', 'l-music', 31000000),
        ('u-arch', 'l-arch', 20000000),
        ('u-bea', 'l-music', 12000000),
      ])
        (
          'INSERT INTO files (song_id, location_id, path, codec, size, '
              "duration, origin, added) SELECT s.id, l.id, '/x/$uid.flac', "
              "'flac', $size, 180, 'mirror', 50 FROM songs s, locations l "
              "WHERE s.uid = '$uid' AND l.uid = '$loc'",
          const [],
        ),
    ]);
  });

  tearDown(() async {
    await repo.close();
    dir.deleteSync(recursive: true);
  });

  testWidgets('grey songs: listed, filtered, and kept on this phone', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360 * 3, 760 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final lib = LibraryController(() async => repo);
    final browse = BrowseController(lib, views: const [LibraryView.tracks]);
    final spy = _Spy();
    addTearDown(spy.dispose);
    final player = ValueNotifier<PlayerController?>(null);
    await tester.runAsync(lib.load);
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: LibraryScreen(
          controller: lib,
          browse: browse,
          player: player,
          sync: spy,
          haptics: Haptics(const HapticsConfig(enabled: false)),
        ),
      ),
    );
    await tester.pump();

    Future<void> settle() async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
    }

    // Every song of the library, here or not.
    expect(find.text('Here'), findsOneWidget);
    expect(find.text('On the computer'), findsOneWidget);
    expect(find.text('Drive'), findsOneWidget);
    expect(find.text('Only Mac'), findsOneWidget);
    expect(find.text('4 tracks'), findsOneWidget);
    expect(find.textContaining('On Studio computer · Music'), findsNWidgets(2));
    expect(
      find.textContaining('On Studio computer · Archive drive (not connected)'),
      findsOneWidget,
    );
    // What a play can use is only what is here.
    expect(lib.visible.map((t) => t.title), ['Here']);

    // The tick in the Sort menu: off lists only what is here, and it stays
    // off whatever the sort.
    Future<void> tick() async {
      await tester.tap(find.byTooltip('Sort'));
      await settle();
      await tester.tap(find.text('Show tracks not on this phone'));
      await settle();
    }

    await tick();
    expect(lib.showAll, isFalse);
    expect(find.text('Here'), findsOneWidget);
    expect(find.text('On the computer'), findsNothing);
    expect(find.text('1 of 4 tracks'), findsOneWidget);
    await tester.tap(find.byTooltip('Sort'));
    await settle();
    await tester.tap(find.text(LibrarySort.values.last.label));
    await settle();
    expect(lib.showAll, isFalse);
    expect(find.text('1 of 4 tracks'), findsOneWidget);
    await tick();
    expect(lib.showAll, isTrue);
    expect(find.text('On the computer'), findsOneWidget);
    expect(find.text('4 tracks'), findsOneWidget);

    // A tap on a grey row: where it is, what it costs, Keep.
    await tester.tap(find.text('On the computer'));
    await settle();
    expect(find.text('On Studio computer · Music'), findsOneWidget);
    expect(find.textContaining('FLAC · 29.6 MB'), findsOneWidget);
    expect(
      find.textContaining('Comes when the computer is in reach'),
      findsOneWidget,
    );
    await tester.tap(find.text('Keep on this phone'));
    await settle();
    expect(spy.asked, hasLength(1));
    expect(spy.asked.single.uids, ['u-flac']);
    expect(
      notices,
      noticed(
        "Keeping 'On the computer' on this phone · Comes on Wi-Fi or the "
        'cable, streams until then',
      ),
    );

    // A song on a drive that is not connected says why, and can't be asked.
    await tester.tap(find.text('Drive'));
    await settle();
    expect(find.textContaining('not connected'), findsWidgets);
    expect(find.textContaining('Connect it to the computer'), findsOneWidget);
    await tester.tap(find.text('Keep on this phone'), warnIfMissed: false);
    await settle();
    expect(spy.asked, hasLength(1));
    await tester.tapAt(const Offset(10, 20)); // out of the sheet
    await settle();

    // Select, then keep the ticked ones.
    await tester.longPress(find.text('On the computer'));
    await settle();
    await tester.tap(find.text('Select…'));
    await settle();
    expect(find.text('1 selected'), findsOneWidget);
    await tester.tap(find.text('Drive'));
    await tester.pump();
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(find.byTooltip('Keep 2 on this phone'));
    await settle();
    expect(spy.asked, hasLength(2));
    // The drive is offline: only the song the Mac can send is asked for.
    expect(spy.asked.last.uids, ['u-flac']);
    expect(notices, noticed('1 can not come now', containing: true));

    browse.dispose();
    lib.dispose();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  });

  testWidgets('a grey song can be deleted from the library', (tester) async {
    tester.view.physicalSize = const Size(360 * 3, 760 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final lib = LibraryController(() async => repo);
    final browse = BrowseController(lib, views: const [LibraryView.tracks]);
    final player = ValueNotifier<PlayerController?>(null);
    await tester.runAsync(lib.load);
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: LibraryScreen(
          controller: lib,
          browse: browse,
          player: player,
          haptics: Haptics(const HapticsConfig(enabled: false)),
        ),
      ),
    );
    await tester.pump();
    Future<void> settle() async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
    }

    await tester.tap(find.text('On the computer'));
    await settle();
    await tester.tap(find.text('Delete from library'));
    await settle();
    expect(find.text('Delete from library?'), findsOneWidget);
    expect(find.textContaining('Files of it on other devices'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    for (
      var i = 0;
      i < 20 && find.text('On the computer').evaluate().isNotEmpty;
      i++
    ) {
      await settle();
    }
    expect(find.text('On the computer'), findsNothing);
    expect(notices, noticed('Deleted from your library.'));
    expect(find.text('3 tracks'), findsOneWidget);
    final left = await tester.runAsync(
      () => repo.debugSelect("SELECT 1 FROM songs WHERE uid = 'u-flac'"),
    );
    expect(left, isEmpty);

    browse.dispose();
    lib.dispose();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  });

  test('the scope starts as it was left, and each change is told', () async {
    final told = <LibraryScope>[];
    final lib = LibraryController(
      () async => repo,
      scope: LibraryScope.parse('here\n'),
      onScope: told.add,
    );
    await lib.load();
    expect(lib.scope, LibraryScope.here);
    expect(lib.showAll, isFalse);
    expect(lib.rows.map((t) => t.title), ['Here']);
    lib.setShowAll(true);
    lib.setShowAll(true);
    expect(told, [LibraryScope.all]);
    expect(lib.rows, hasLength(4));
    // The old three-way bar's 'away' reads as All.
    expect(LibraryScope.parse('away'), LibraryScope.all);
    expect(LibraryScope.parse('nonsense'), LibraryScope.all);
    expect(LibraryScope.parse(null), LibraryScope.all);

    // An album and an artist only on the Mac are found by their songs.
    final two = (await repo.debugSelect(
      "SELECT id, artist_id FROM albums WHERE uid = 'al-two'",
    )).single;
    expect(lib.idsWithMatchingTracks(['only', 'mac']), {two[0]});
    expect(lib.idsWithMatchingTracks(['only', 'mac'], byArtist: true), {
      two[1],
    });
    lib.dispose();
  });

  testWidgets(
    'a local guest with a lead song elsewhere counts both albums and songs',
    (tester) async {
      // Bea leads Only Mac. Two credits on Here still mean one guest song.
      await tester.runAsync(
        () => repo.debugExecute([
          for (final position in [0, 1])
            (
              'INSERT INTO song_artists (song_id, artist_id, role, position) '
                  "SELECT s.id, a.id, 'featured', $position FROM songs s, artists a "
                  "WHERE s.title = 'Here' AND a.uid = 'a-bea'",
              const [],
            ),
        ]),
      );
      final lib = LibraryController(() async => repo);
      final browse = BrowseController(lib, views: const [LibraryView.artists]);
      addTearDown(lib.dispose);
      addTearDown(browse.dispose);
      await tester.runAsync(() async {
        await lib.load();
        // Wait behind the Artists query on the database isolate.
        await repo.debugSelect('SELECT 1');
        final bea = browse.rows.whereType<ArtistNode>().singleWhere(
          (n) => n.artist.name == 'Bea',
        );
        await browse.toggle(bea);
        final albums = browse.rows.whereType<AlbumNode>().toList();
        expect(albums.map((n) => n.album.title), ['One', 'Two']);
        for (final album in albums) {
          await browse.toggle(album);
        }
        expect(browse.rows.whereType<TrackNode>().map((n) => n.track.title), [
          'Here',
          'Only Mac',
        ]);
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(),
          home: LibraryScreen(
            controller: lib,
            browse: browse,
            player: ValueNotifier<PlayerController?>(null),
            haptics: Haptics(const HapticsConfig(enabled: false)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Here'), findsOneWidget);
      expect(find.text('Only Mac'), findsOneWidget);
      expect(
        find.text('2 albums  ·  2 tracks  ·  1 not on this phone'),
        findsOneWidget,
      );
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  testWidgets('albums and artists count the songs that are not here, list '
      'them grey, and keep them', (tester) async {
    tester.view.physicalSize = const Size(360 * 3, 760 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final lib = LibraryController(() async => repo);
    final browse = BrowseController(lib, views: LibraryView.values);
    final spy = _Spy();
    addTearDown(spy.dispose);
    final player = ValueNotifier<PlayerController?>(null);
    await tester.runAsync(lib.load);
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: LibraryScreen(
          controller: lib,
          browse: browse,
          player: player,
          sync: spy,
          haptics: Haptics(const HapticsConfig(enabled: false)),
        ),
      ),
    );
    await tester.pump();
    Future<void> settle() async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pumpAndSettle();
    }

    await tester.tap(find.byTooltip('Albums'));
    await settle();
    // One file here, two songs elsewhere; and an album with nothing here.
    expect(
      find.text('Ana  ·  3 tracks  ·  2 not on this phone'),
      findsOneWidget,
    );
    expect(find.text('Bea  ·  1 tracks  ·  not on this phone'), findsOneWidget);

    // Opened, its songs here and not here are in order, the grey ones dimmed
    // and tappable.
    await tester.tap(find.text('One'));
    await settle();
    expect(find.text('Here'), findsOneWidget);
    expect(find.text('On the computer'), findsOneWidget);
    await tester.tap(find.text('On the computer'));
    await settle();
    expect(find.text('On Studio computer · Music'), findsOneWidget);
    await tester.tapAt(const Offset(10, 20));
    await settle();

    // Keep the whole album: only what a Mac can send is marked.
    await tester.longPress(find.text('One'));
    await settle();
    expect(find.text('Keep 1 song, 29.6 MB on this phone'), findsOneWidget);
    await tester.tap(find.text('Keep 1 song, 29.6 MB on this phone'));
    await settle();
    expect(spy.asked.single.uids, ['u-flac']);

    // An artist with songs only on the Mac is in the Artists tab.
    await tester.tap(find.byTooltip('Artists'));
    await settle();
    expect(
      find.text('1 albums  ·  1 tracks  ·  not on this phone'),
      findsOneWidget,
    );
    await tester.longPress(find.text('Bea'));
    await settle();
    expect(find.text('1 not on this phone'), findsOneWidget);
    await tester.tap(find.text('Keep 1 song, 11.4 MB on this phone'));
    await settle();
    expect(spy.asked.last.uids, ['u-bea']);

    browse.dispose();
    lib.dispose();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  });

  testWidgets('a playlist keeps its songs from elsewhere in their own '
      'section, and keeps them', (tester) async {
    tester.view.physicalSize = const Size(360 * 3, 760 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    // Mix: a song here, two the Mac can send, one on the offline drive.
    // (The database runs on its own isolate, so its futures only progress
    // inside runAsync.)
    await tester.runAsync(
      () => repo.debugExecute([
        (
          'INSERT INTO playlists (uid, name, created) '
              "VALUES ('p-mix', 'Mix', 100)",
          const [],
        ),
        for (final (i, title) in [
          'Here',
          'Drive',
          'On the computer',
          'Only Mac',
        ].indexed)
          (
            'INSERT INTO playlist_entries (uid, playlist_id, song_id, position) '
                "SELECT 'pe$i', p.id, s.id, $i FROM playlists p, songs s "
                "WHERE p.uid = 'p-mix' AND s.title = '$title'",
            const [],
          ),
      ]),
    );
    final id =
        (await tester.runAsync(
              () => repo.debugSelect('SELECT id FROM playlists'),
            ))!.first.first!
            as int;

    final lib = LibraryController(() async => repo);
    final browse = BrowseController(lib, views: const [LibraryView.tracks]);
    final spy = _Spy();
    addTearDown(spy.dispose);
    final player = ValueNotifier<PlayerController?>(null);
    await tester.runAsync(lib.load);
    final actions = PlaylistActions(browse: browse, player: player, sync: spy);
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: PlaylistPage(actions: actions, playlistId: id),
      ),
    );
    Future<void> settle() async {
      // The page reads the playlist in several steps, each an isolate round
      // trip that needs real time and then a pump.
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
      }
    }

    await settle();
    // The song here is the list; the others wait below it, grey.
    expect(find.text('Here'), findsOneWidget);
    expect(find.text('Not on this phone (3)'), findsOneWidget);
    expect(find.text('On the computer'), findsOneWidget);
    expect(find.text('Only Mac'), findsOneWidget);
    expect(find.text('Drive'), findsOneWidget);

    // Keep all: marked in playlist order, what a computer can send.
    await tester.ensureVisible(
      find.text('Keep 2 songs, 41.0 MB on this phone'),
    );
    await tester.tap(find.text('Keep 2 songs, 41.0 MB on this phone'));
    await settle();
    expect(spy.asked, hasLength(1));
    expect(spy.asked.single.uids, ['u-flac', 'u-bea']);
    expect(
      notices,
      noticed('Keeping 2 songs, 41.0 MB on this phone', containing: true),
    );

    // One song of the section: where it is.
    await tester.ensureVisible(find.text('Only Mac'));
    await tester.tap(find.text('Only Mac'));
    await settle();
    expect(find.text('On Studio computer · Music'), findsWidgets);
    expect(find.text('Keep on this phone'), findsOneWidget);

    browse.dispose();
    lib.dispose();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  });
}
