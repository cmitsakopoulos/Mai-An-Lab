// The Library screen lays out every view on a phone-sized screen without
// overflow, and the view bar, sort menu and tree rows respond.
import 'dart:io';

import 'notice_log.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/library_screen.dart';
import 'package:mai_an_lab/library/track_query.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:sqlite3/sqlite3.dart';

import 'fixtures.dart';

void main() {
  late NoticeLog notices;
  setUp(() => notices = NoticeLog.start());

  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mai_an_screen');
    path = '${dir.path}/library.db';
    final db = sqlite3.open(path);
    createLibrarySchema(db);
    db.execute('''
      INSERT INTO artists (id, name, album_count, track_count) VALUES
        (1, 'An Artist Whose Name Is Long Enough To Wrap Onto Another Line', 1, 2);
      INSERT INTO albums (id, artist_id, title, genre_bucket, track_count) VALUES
        (1, 1, 'A Very Long Album Title That Goes On And On And On', 'Electronic', 2);
      INSERT INTO tracks (id, album_id, title, track_num, path, added_date, duration) VALUES
        (1, 1, 'First', 1, '/m/1.flac', 100, 200),
        (2, 1, 'Second', 2, '/m/2.mp3', 200, 61);
    ''');
    db.close();
  });

  tearDown(() => dir.deleteSync(recursive: true));

  testWidgets('every view lays out; rows open onto their children', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360 * 3, 760 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final lib = LibraryController(() => LibraryRepository.open(path));
    final browse = BrowseController(lib, views: LibraryView.values);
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
    expect(find.text('First'), findsOneWidget);
    expect(find.text('2 tracks'), findsOneWidget);

    Future<void> settle() async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
    }

    await tester.tap(find.byTooltip('Genres'));
    await settle();
    expect(find.text('Electronic'), findsOneWidget);
    expect(find.text('1 genres'), findsOneWidget);
    await tester.tap(find.text('Electronic'));
    await settle();
    await tester.tap(find.textContaining('An Artist Whose'));
    await settle();
    await tester.tap(find.textContaining('A Very Long Album'));
    await settle();
    expect(find.text('Second'), findsOneWidget);

    await tester.tap(find.byTooltip('Albums'));
    await settle();
    expect(find.textContaining('A Very Long Album'), findsOneWidget);
    expect(find.text('First'), findsNothing); // expansions don't carry over

    await tester.tap(find.byIcon(Icons.sort_rounded));
    await settle();
    expect(find.text('Date Added'), findsOneWidget);
    await tester.tap(find.text('Album (A–Z)'), warnIfMissed: false);
    await settle();
    expect(lib.sort, LibrarySort.album);

    await tester.tap(find.byTooltip('Artists'));
    await settle();
    await tester.tap(find.byIcon(Icons.sort_rounded));
    await settle();
    expect(find.text('Most Albums'), findsOneWidget);
    await tester.tapAt(const Offset(10, 700));
    await settle();

    await tester.enterText(find.byType(TextField), 'second');
    await settle();
    expect(find.textContaining('An Artist Whose'), findsOneWidget);

    browse.dispose();
    lib.dispose();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  });

  testWidgets('each view comes back where it was left', (tester) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = sqlite3.open(path);
    for (var i = 2; i < 60; i++) {
      final n = '$i'.padLeft(2, '0');
      db.execute(
        "INSERT INTO artists (id, name, album_count, track_count) "
        "VALUES ($i, 'Artist $n', 1, 1)",
      );
      db.execute(
        "INSERT INTO albums (id, artist_id, title, track_count) "
        "VALUES ($i, $i, 'Album $n', 1)",
      );
      db.execute(
        "INSERT INTO tracks (album_id, title, path) "
        "VALUES ($i, 'Song $n', '/m/x$n.mp3')",
      );
    }
    db.close();
    final lib = LibraryController(() => LibraryRepository.open(path));
    await tester.runAsync(lib.load);
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: LibraryScreen(
          controller: lib,
          browse: BrowseController(lib, views: LibraryView.values),
          player: ValueNotifier<PlayerController?>(null),
          haptics: Haptics(const HapticsConfig(enabled: false)),
        ),
      ),
    );
    Future<void> view(String name) async {
      await tester.tap(find.byTooltip(name));
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pumpAndSettle();
      }
    }

    await view('Artists');
    await tester.drag(find.text('Artist 08'), const Offset(0, -500));
    await tester.pumpAndSettle();
    final y = tester.getTopLeft(find.text('Artist 14')).dy;
    await view('Albums');
    expect(find.text('Album 02'), findsOneWidget);
    await view('Artists');
    expect(tester.getTopLeft(find.text('Artist 14')).dy, y);
  });

  testWidgets('track menu, selection, playlists and delete', (tester) async {
    tester.view.physicalSize = const Size(360 * 3, 760 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    // Real files, so Delete Track has something to delete.
    final music = Directory('${dir.path}/music')..createSync();
    final first = File('${music.path}/1.flac')..writeAsStringSync('x');
    final second = File('${music.path}/2.mp3')..writeAsStringSync('x');
    final db = sqlite3.open(path);
    db.execute('UPDATE tracks SET path = ? WHERE id = 1', [first.path]);
    db.execute('UPDATE tracks SET path = ? WHERE id = 2', [second.path]);
    db.close();

    final lib = LibraryController(
      () => LibraryRepository.open(path, writable: true),
    );
    final browse = BrowseController(
      lib,
      views: const [LibraryView.playlists, LibraryView.tracks],
    );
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
    Future<void> settle() async {
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pumpAndSettle();
      }
    }

    await settle();

    // The full menu; queue actions wait for the player.
    await tester.longPress(find.text('First'));
    await settle();
    // Quick buttons, then the groups (one entry shows as a plain row),
    // then Delete from library on its own.
    for (final item in [
      'Select',
      'Play Next',
      'Queue',
      'Radio',
      'Playlist',
      'Remove from this device',
      'Delete from library',
    ]) {
      expect(find.text(item), findsOneWidget, reason: item);
    }
    expect(find.text('Share'), findsNothing); // nothing to share to here
    // Queue actions wait for the player.
    final next = find.ancestor(
      of: find.text('Play Next'),
      matching: find.byType(InkWell),
    );
    expect(tester.widget<InkWell>(next.first).onTap, isNull);

    // Add to Playlist → New Playlist.
    await tester.tap(find.text('Playlist'));
    await settle();
    await tester.tap(find.text('New Playlist'));
    await settle();
    await tester.enterText(find.byType(TextField).last, 'Mix');
    await tester.tap(find.widgetWithText(FilledButton, 'Create'));
    await settle();
    expect(find.text('Customize Playlist'), findsNothing);

    // Select… → the bar; tapping rows ticks them.
    await tester.longPress(find.text('Second'));
    await settle();
    await tester.tap(find.text('Select'));
    await settle();
    expect(find.text('1 selected'), findsOneWidget);
    await tester.tap(find.text('First'));
    await tester.pump();
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(find.byTooltip('Add to Playlist'));
    await settle();
    await tester.tap(find.text('Mix'));
    await settle();
    expect(notices, noticed('Added 2 songs to Mix.'));
    expect(find.textContaining('selected'), findsNothing);

    // The playlist: a row in its tab, its own page on a tap.
    await tester.tap(find.byTooltip('Playlists'));
    await settle();
    expect(find.text('2 songs  ·  4 min'), findsOneWidget);
    expect(find.byTooltip('Play Mix'), findsOneWidget);
    expect(find.text('Create New Playlist'), findsNothing); // one + only
    await tester.tap(find.text('Mix'));
    await settle();
    expect(find.text('Shuffle'), findsOneWidget);
    expect(find.byIcon(Icons.drag_handle_rounded), findsNWidgets(2));

    // Swipe a song away; Undo brings it back.
    await tester.drag(find.text('First'), const Offset(-600, 0));
    await settle();
    await settle(); // the write, the listing, then the page reload
    expect(find.text('First'), findsNothing);
    expect(find.textContaining('1 song  ·'), findsOneWidget);
    expect(notices.hasButton('Undo'), isTrue);
    notices.press('Undo');
    await settle();
    await settle();
    expect(find.text('First'), findsOneWidget);
    expect(find.textContaining('2 songs'), findsWidgets);

    await tester.tap(find.byTooltip('Back'));
    await settle();

    // Remove from this device, under the last-copy rule (5.0 D.4): the
    // only copy anywhere stays, and Delete from library is offered.
    await tester.tap(find.byTooltip('Tracks'));
    await settle();
    await tester.longPress(find.text('Second'));
    await settle();
    await tester.tap(find.text('Remove from this device'));
    await settle();
    expect(find.text('It can’t be removed from this phone'), findsOneWidget);
    expect(find.textContaining('only copy'), findsOneWidget);
    expect(find.text('Delete from library…'), findsOneWidget);
    await tester.tap(find.text('Keep'));
    await settle();
    expect(second.existsSync(), isTrue);

    // Another device holds the very same bytes: now it may go, and the
    // song stays in the library, grey here.
    await tester.runAsync(() async {
      final db = sqlite3.open(path);
      final song =
          db.select('SELECT song_id FROM files WHERE path = ?', [
                second.path,
              ]).single['song_id']
              as int;
      db.execute(
        "INSERT INTO locations (uid, kind, name, device) "
        "VALUES ('box-loc', 'folder', 'The Box', 'dev-box')",
      );
      db.execute(
        'INSERT INTO files (song_id, location_id, path, added, sha256) '
        "VALUES (?, last_insert_rowid(), '/box/2.mp3', 0, ?)",
        [song, (await LibraryController.hashOf(second.path))!],
      );
      db.close();
    });
    await tester.longPress(find.text('Second'));
    await settle();
    await tester.tap(find.text('Remove from this device'));
    await settle();
    expect(find.text('Remove from this device?'), findsOneWidget);
    expect(
      find.textContaining('The Box holds the very same file'),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await settle();
    await settle(); // the delete, then the two reads of the library
    expect(second.existsSync(), isFalse);
    expect(find.text('Second'), findsOneWidget);
    expect(notices, noticed(LibraryController.removedFromPhone));

    // Delete from library takes the song away, on every device.
    await tester.longPress(find.text('First'));
    await settle();
    await tester.tap(find.text('Delete from library'));
    await settle();
    expect(find.text('Delete from library?'), findsOneWidget);
    expect(find.textContaining('every device'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await settle();
    await settle();
    expect(first.existsSync(), isFalse);
    expect(find.text('First'), findsNothing);
    expect(notices, noticed('Deleted from your library.'));

    browse.dispose();
    lib.dispose();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  });

  testWidgets('workbench entry points: edit artist, curate genre', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360 * 3, 760 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final lib = LibraryController(() => LibraryRepository.open(path));
    final browse = BrowseController(lib, views: LibraryView.values);
    final player = ValueNotifier<PlayerController?>(null);
    await tester.runAsync(lib.load);
    final opened = <String>[];
    Widget screen({bool workbench = true}) => MaterialApp(
      theme: Tokens.theme(),
      home: LibraryScreen(
        controller: lib,
        browse: browse,
        player: player,
        haptics: Haptics(const HapticsConfig(enabled: false)),
        onEditArtist: workbench ? (n) => opened.add('artist:$n') : null,
        onCurateGenre: workbench ? (n) => opened.add('genre:$n') : null,
      ),
    );
    Future<void> settle() async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(screen(workbench: false));
    await tester.tap(find.byTooltip('Artists'));
    await settle();
    expect(find.byTooltip('Fix artist info'), findsNothing);

    await tester.pumpWidget(screen());
    await settle();
    await tester.tap(find.byTooltip('Fix artist info'));
    await tester.tap(find.byTooltip('Genres'));
    await settle();
    await tester.tap(find.byTooltip('Curate Electronic in Workbench'));
    expect(opened, [
      'artist:An Artist Whose Name Is Long Enough To Wrap Onto Another Line',
      'genre:Electronic',
    ]);
  });
}
