// 4.5 D3: the Library lists every song; the ones this phone has no file of
// are grey, say where they are, and can be downloaded from the Mac.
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
  @override
  Future<Map<String, Object?>?> storedFeatures(String path) async => null;
}

/// A manager that records what the Library asks of the Mac.
class _Spy extends CompanionSyncManager {
  _Spy() : super(_Host(), listenerFactory: (f) => FakeListener(f, []));
  final asked = <({List<String> uids, int? bytes, String? what})>[];

  @override
  Future<SongRequestResult> requestSongs(
    List<String> uids, {
    int? bytes,
    String? what,
  }) async {
    asked.add((uids: uids, bytes: bytes, what: what));
    return SongRequestResult(queued: uids.length);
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

  testWidgets(
    'grey songs: listed, filtered, and downloaded from the computer',
    (tester) async {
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
      expect(
        find.textContaining('On Studio computer · Music'),
        findsNWidgets(2),
      );
      expect(
        find.textContaining(
          'On Studio computer · Archive drive (not connected)',
        ),
        findsOneWidget,
      );
      // What a play can use is only what is here.
      expect(lib.visible.map((t) => t.title), ['Here']);

      // The tick in the Sort menu: off lists only what is here, and it stays
      // off whatever the sort.
      Future<void> tick() async {
        await tester.tap(find.byTooltip('Sort'));
        await settle();
        await tester.tap(
          find.widgetWithText(
            CheckedPopupMenuItem<Object>,
            'Show tracks not on this phone',
          ),
        );
        await settle();
      }

      await tick();
      expect(lib.showAll, isFalse);
      expect(find.text('Here'), findsOneWidget);
      expect(find.text('On the computer'), findsNothing);
      expect(find.text('1 of 4 tracks'), findsOneWidget);
      await tester.tap(find.byTooltip('Sort'));
      await settle();
      await tester.tap(
        find.widgetWithText(
          CheckedPopupMenuItem<Object>,
          LibrarySort.values.last.label,
        ),
      );
      await settle();
      expect(lib.showAll, isFalse);
      expect(find.text('1 of 4 tracks'), findsOneWidget);
      await tick();
      expect(lib.showAll, isTrue);
      expect(find.text('On the computer'), findsOneWidget);
      expect(find.text('4 tracks'), findsOneWidget);

      // A tap on a grey row: where it is, what it costs, Download.
      await tester.tap(find.text('On the computer'));
      await settle();
      expect(find.text('On Studio computer · Music'), findsOneWidget);
      expect(find.textContaining('FLAC · 29.6 MB'), findsOneWidget);
      await tester.tap(find.text('Download'));
      await settle();
      expect(spy.asked, hasLength(1));
      expect(spy.asked.single.uids, ['u-flac']);
      expect(spy.asked.single.bytes, 31000000);
      expect(spy.asked.single.what, '1 song, 29.6 MB');
      expect(notices, noticed('Downloading 1 song', containing: true));

      // A song on a drive that is not connected says why, and can't be asked.
      await tester.tap(find.text('Drive'));
      await settle();
      expect(find.textContaining('not connected'), findsWidgets);
      expect(find.textContaining('Connect it to the computer'), findsOneWidget);
      await tester.tap(find.text('Download'), warnIfMissed: false);
      await settle();
      expect(spy.asked, hasLength(1));
      await tester.tapAt(const Offset(10, 20)); // out of the sheet
      await settle();

      // Select, then download the ticked ones.
      await tester.longPress(find.text('On the computer'));
      await settle();
      await tester.tap(find.text('Select…'));
      await settle();
      expect(find.text('1 selected'), findsOneWidget);
      await tester.tap(find.text('Drive'));
      await tester.pump();
      expect(find.text('2 selected'), findsOneWidget);
      await tester.tap(find.byTooltip('Download 2 not on this phone'));
      await settle();
      expect(spy.asked, hasLength(2));
      // The drive is offline: only the song the Mac can send is asked for.
      expect(spy.asked.last.uids, ['u-flac']);
      expect(notices, noticed('1 can not be downloaded now', containing: true));

      browse.dispose();
      lib.dispose();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    },
  );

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

  testWidgets('albums and artists count the songs that are not here, list '
      'them grey, and download them', (tester) async {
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

    // Download the whole album: only what a Mac can send is asked.
    await tester.longPress(find.text('One'));
    await settle();
    expect(find.text('Download 1 song, 29.6 MB'), findsOneWidget);
    await tester.tap(find.text('Download 1 song, 29.6 MB'));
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
    await tester.tap(find.text('Download 1 song, 11.4 MB'));
    await settle();
    expect(spy.asked.last.uids, ['u-bea']);

    browse.dispose();
    lib.dispose();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  });

  testWidgets('a playlist keeps its songs from elsewhere in their own '
      'section, and downloads them', (tester) async {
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

    // Download all: the Mac is asked, in playlist order, for what it can send.
    await tester.ensureVisible(find.text('Download 2 songs, 41.0 MB'));
    await tester.tap(find.text('Download 2 songs, 41.0 MB'));
    await settle();
    expect(spy.asked, hasLength(1));
    expect(spy.asked.single.uids, ['u-flac', 'u-bea']);
    expect(spy.asked.single.what, '2 songs, 41.0 MB of Mix');

    // One song of the section: where it is.
    await tester.ensureVisible(find.text('Only Mac'));
    await tester.tap(find.text('Only Mac'));
    await settle();
    expect(find.text('On Studio computer · Music'), findsWidgets);
    expect(find.text('Download'), findsOneWidget);

    browse.dispose();
    lib.dispose();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  });
}
