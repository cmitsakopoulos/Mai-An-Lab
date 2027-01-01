// The Library lists every song; the ones this phone has no file of stream:
// rows like any other with a cloud for their format, the same menu, and
// Download to keep them on this phone (4.5 D3, 5.3 H4 and T22).
import 'dart:io';

import 'notice_log.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/browse_view.dart' show ViewBar;
import 'package:mai_an_lab/library/grey_actions.dart' show bringHere;
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/library_screen.dart';
import 'package:mai_an_lab/library/playlist_actions.dart';
import 'package:mai_an_lab/library/playlist_page.dart';
import 'package:mai_an_lab/library/track_menu.dart' show BringHere;
import 'package:mai_an_lab/library/track_query.dart';
import 'package:mai_an_lab/library/track_row.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/sync/keep_here.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'sync_fakes.dart';

class _Host implements SyncHost {
  @override
  Object? pref(String key) =>
      // Picked, so no download stops to ask.
      key == KeepHere.qualityPref ? 'original' : null;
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
  FormatProfile? as;

  @override
  Future<KeepWhen> keepSongs(List<String> uids, {FormatProfile? as}) async {
    asked.add((uids: uids));
    this.as = as;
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
    final browse = BrowseController(
      lib,
      views: const [LibraryView.albums, LibraryView.tracks],
    )..setView(LibraryView.tracks);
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
    expect(find.byIcon(Icons.cloud_rounded), findsNWidgets(2));
    expect(find.byIcon(Icons.cloud_off_rounded), findsOneWidget);
    expect(find.textContaining('On Studio computer · Music'), findsNothing);
    expect(
      find.textContaining('On Studio computer · Archive drive (not connected)'),
      findsOneWidget,
    );
    // What a play can use is only what is here.
    expect(lib.visible.map((t) => t.title), ['Here']);

    // The Tracks icon holds the choice of songs: On this phone lists only
    // what is here, and stays whatever the sort.
    final tracks = find
        .descendant(of: find.byType(ViewBar), matching: find.byType(Tooltip))
        .last;
    Finder icon(IconData i) =>
        find.descendant(of: find.byType(ViewBar), matching: find.byIcon(i));
    Future<void> chip(LibraryScope scope) async {
      await tester.tap(tracks);
      await settle();
      await tester.tap(find.text(scope.label));
      await settle();
    }

    expect(find.text('On this phone'), findsNothing);
    expect(icon(Icons.music_note_outlined), findsOneWidget);

    await chip(LibraryScope.here);
    expect(lib.scope, LibraryScope.here);
    expect(find.text('Here'), findsOneWidget);
    expect(find.text('On the computer'), findsNothing);
    expect(find.text('1 of 4 tracks'), findsOneWidget);
    expect(icon(Icons.smartphone_rounded), findsOneWidget);
    expect(icon(Icons.music_note_outlined), findsNothing);
    // On another view the icon is the note again; one tap goes back, and
    // opens nothing.
    await tester.tap(icon(Icons.album_outlined));
    await settle();
    expect(icon(Icons.music_note_outlined), findsOneWidget);
    expect(icon(Icons.smartphone_rounded), findsNothing);
    await tester.tap(tracks);
    await settle();
    expect(find.text('Not on this phone'), findsNothing);
    expect(icon(Icons.smartphone_rounded), findsOneWidget);
    // Held from another view, it goes to Tracks and opens the choice; put
    // away, nothing changes.
    await tester.tap(icon(Icons.album_outlined));
    await settle();
    await tester.longPress(tracks);
    await settle();
    expect(find.text('Not on this phone'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await settle();
    expect(find.text('Not on this phone'), findsNothing);
    expect(lib.scope, LibraryScope.here);
    await tester.tap(find.byTooltip('Sort'));
    await settle();
    await tester.tap(find.text(LibrarySort.values.last.label));
    await settle();
    expect(lib.scope, LibraryScope.here);
    expect(find.text('1 of 4 tracks'), findsOneWidget);

    // Not on this phone: what is missing, and one button for all of it that
    // can come.
    await chip(LibraryScope.away);
    expect(find.text('Here'), findsNothing);
    expect(find.text('Only Mac'), findsOneWidget);
    expect(find.text('3 of 4 tracks'), findsOneWidget);
    expect(icon(Icons.cloud_outlined), findsOneWidget);
    expect(find.text('Download the rest'), findsOneWidget);
    expect(find.text('2 songs · 41.0 MB'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Download'));
    await settle();
    expect(spy.asked.single.uids, unorderedEquals(['u-flac', 'u-bea']));
    spy.asked.clear();
    await chip(LibraryScope.all);
    expect(lib.scope, LibraryScope.all);
    expect(find.text('On the computer'), findsOneWidget);
    expect(find.text('4 tracks'), findsOneWidget);

    // One row of the menu is about having the song here: what it weighs, or
    // why it can't come.
    BringHere? bring(String title) => bringHere(
      spy,
      lib.rows.firstWhere((t) => t.title == title),
      download: ([as]) {},
    );
    expect(bring('Here'), isNull);
    expect(bring('On the computer')!.line, '29.6 MB');
    expect(bring('On the computer')!.run, isNotNull);
    final as = bring('On the computer')!.as;
    if (as != null) {
      expect(as.offers.first, FormatProfile.original);
      expect(as.says(FormatProfile.original), contains('29.6 MB'));
      expect(as.usual, FormatProfile.opus192);
    }
    expect(bring('Drive')!.line, 'Archive drive (not connected)');
    expect(bring('Drive')!.run, isNull);
    spy.coming.choose(marked: const {}, all: true);
    expect(bring('Here'), isNull);
    expect(bring('On the computer')!.line, contains('keeps every song'));
    expect(bring('On the computer')!.run, isNull);
    spy.coming.choose(marked: const {}, all: false);

    // Held: the menu of any song, with Download.
    await tester.longPress(find.text('On the computer'));
    await settle();
    expect(find.text('29.6 MB'), findsOneWidget);
    await tester.tap(find.text('Download to this phone'));
    await settle();
    expect(spy.asked, hasLength(1));
    expect(spy.asked.single.uids, ['u-flac']);
    expect(
      notices,
      noticed(
        "Downloading 'On the computer' · Comes on Wi-Fi or the "
        'cable, streams until then',
      ),
    );

    // A song on a drive that is not connected says why, and can't be asked.
    await tester.longPress(find.text('Drive'));
    await settle();
    expect(find.text('Archive drive (not connected)'), findsOneWidget);
    await tester.tap(find.text('Download to this phone'), warnIfMissed: false);
    await settle();
    expect(spy.asked, hasLength(1));
    await tester.tapAt(const Offset(10, 20)); // out of the sheet
    await settle();

    // Select, then keep the ticked ones.
    await tester.longPress(find.text('On the computer'));
    await settle();
    await tester.tap(find.text('Select'));
    await settle();
    expect(find.text('1 selected'), findsOneWidget);
    await tester.tap(find.text('Drive'));
    await tester.pump();
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(find.byTooltip('Download 2 to this phone'));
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

    await tester.longPress(find.text('On the computer'));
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
    expect(lib.rows.map((t) => t.title), ['Here']);
    lib.setScope(LibraryScope.all);
    lib.setScope(LibraryScope.all);
    expect(told, [LibraryScope.all]);
    expect(lib.rows, hasLength(4));
    // The songs that are missing are for now: the app opens without them.
    lib.setScope(LibraryScope.away);
    expect(lib.rows, hasLength(3));
    expect(lib.visible, isEmpty);
    expect(told, [LibraryScope.all]);
    lib.setQuery('only mac');
    expect(lib.rows.map((t) => t.title), ['Only Mac']);
    lib.setQuery('');
    lib.setScope(LibraryScope.all);
    // A saved 'away', from the bar of 4.5, reads as All.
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
    expect(find.text('Ana  ·  3 tracks'), findsOneWidget);
    expect(find.text('Bea  ·  1 tracks'), findsOneWidget);

    // Opened, its songs here and not here are in order, and what plays
    // from a tap is all of them.
    await tester.tap(find.text('One'));
    await settle();
    expect(find.text('Here'), findsOneWidget);
    expect(find.text('On the computer'), findsOneWidget);
    final one = [
      for (final n in browse.rows)
        if (n is TrackNode) n,
    ];
    expect(one, hasLength(3));
    expect(one.first.context, [for (final n in one) n.track]);

    // Keep the whole album: only what a Mac can send is marked.
    await tester.longPress(find.text('One'));
    await settle();
    expect(find.text('Download 1 song, 29.6 MB'), findsOneWidget);
    await tester.tap(find.text('Download 1 song, 29.6 MB'));
    await settle();
    expect(spy.asked.single.uids, ['u-flac']);

    // An artist with songs only on the Mac is in the Artists tab.
    await tester.tap(find.byTooltip('Artists'));
    await settle();
    expect(find.text('1 albums  ·  1 tracks'), findsOneWidget);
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

  testWidgets('a playlist lists all its songs in its order, moves and '
      'removes them, and downloads those that stream', (tester) async {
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
    // One list, in the playlist's order.
    List<String> listed() => [
      for (final r in tester.widgetList<TrackRow>(find.byType(TrackRow)))
        r.track.title,
    ];
    expect(listed(), ['Here', 'Drive', 'On the computer', 'Only Mac']);
    final row = await tester.runAsync(() => browse.playlist(id));
    expect((row!.present, row.missing), (4, 0));
    expect(row.seconds, 200 + 180 + 180 + 150);

    // Keep all: marked in playlist order, what a computer can send.
    expect(find.text('Download this playlist'), findsOneWidget);
    expect(find.text('2 songs · 41.0 MB'), findsOneWidget);
    await tester.ensureVisible(find.widgetWithText(FilledButton, 'Download'));
    await tester.tap(find.widgetWithText(FilledButton, 'Download'));
    await settle();
    expect(spy.asked, hasLength(1));
    expect(spy.asked.single.uids, ['u-flac', 'u-bea']);
    expect(notices, noticed('Downloading 2 songs, 41.0 MB', containing: true));

    // A song that streams is moved and taken out like any other.
    Future<void> held(String title) async {
      await tester.ensureVisible(find.text(title));
      await tester.longPress(find.text(title));
      await settle();
    }

    await held('Only Mac');
    expect(find.text('Download to this phone'), findsOneWidget);
    await tester.tap(find.text('Move'));
    await settle();
    await tester.tap(find.text('To the top'));
    await settle();
    expect(listed(), ['Only Mac', 'Here', 'Drive', 'On the computer']);
    await held('Drive');
    await tester.tap(find.text('Remove from this playlist'));
    await settle();
    expect(listed(), ['Only Mac', 'Here', 'On the computer']);
    final kept = await tester.runAsync(() => browse.playlistTracks(id));
    expect(kept!.map((t) => t.title), ['Only Mac', 'Here', 'On the computer']);

    // And added again, by its song.
    final drive = lib.grey.singleWhere((t) => t.title == 'Drive');
    await tester.runAsync(() => browse.addToPlaylist(id, [drive.playPath]));
    await settle();
    expect(listed().last, 'Drive');

    browse.dispose();
    lib.dispose();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  });
}
