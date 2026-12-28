// A playlist's page: what its menu holds for each kind of playlist, a held
// song's menu, the handle that moves a song, and more songs like these.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/playlist_actions.dart';
import 'package:mai_an_lab/library/playlist_page.dart';
import 'package:mai_an_lab/library/smart_playlists.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'notice_log.dart';

const _songs = 20;

/// Songs 0 to 17 have coordinates, next to each other on a circle; the last
/// two are not analysed.
Uint8List _coords(int i) =>
    Float32List.fromList([1, i / 20, (i * i) / 400, 0.1]).buffer.asUint8List();

void main() {
  late LibraryRepository repo;
  late LibraryController lib;
  late BrowseController browse;
  late NoticeLog notices;

  Future<void> wait(WidgetTester t, bool Function() until) async {
    for (var i = 0; i < 80 && !until(); i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await t.pump(const Duration(milliseconds: 50));
    }
    await t.pumpAndSettle();
    expect(until(), isTrue);
  }

  Future<T> run<T>(WidgetTester t, Future<T> Function() body) async =>
      (await t.runAsync(body)) as T;

  Future<List<int>> order(WidgetTester t, int id) => run(
    t,
    () async => [
      for (final s in await browse.playlistTracks(id))
        int.parse(s.title.split(' ').last),
    ],
  );

  /// The library open; [make] makes the playlist, which is then shown.
  Future<int> open(WidgetTester t, Future<int> Function() make) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(400, 1600);
    addTearDown(t.view.reset);
    final dir = Directory.systemTemp.createTempSync('playlist_page');
    notices = NoticeLog.start();
    final id = await run(t, () async {
      repo = await LibraryRepository.open(
        '${dir.path}/library.db',
        writable: true,
        fletSeed: [
          for (var a = 0; a < 10; a++) ...[
            (
              "INSERT INTO artists (id, name) VALUES ($a, 'Artist $a')",
              const [],
            ),
            (
              'INSERT INTO albums (id, artist_id, title) '
                  "VALUES ($a, $a, 'Album $a')",
              const [],
            ),
          ],
          for (var i = 0; i < _songs; i++) ...[
            (
              'INSERT INTO tracks (album_id, title, track_num, path, '
                  "added_date, duration) VALUES (${i % 10}, 'Song $i', 1, "
                  "'/m/$i.flac', $i, 200)",
              const [],
            ),
            if (i < 18)
              (
                'INSERT INTO play_counts (track_path, pca_coords) '
                    'VALUES (?, ?)',
                ['/m/$i.flac', _coords(i)],
              ),
          ],
        ],
      );
      lib = LibraryController(() async => repo);
      browse = BrowseController(lib, views: LibraryView.values);
      await lib.load();
      return make();
    });
    final player = ValueNotifier<PlayerController?>(null);
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      browse.dispose();
      lib.dispose();
      player.dispose();
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      dir.deleteSync(recursive: true);
    });
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: PlaylistPage(
          actions: PlaylistActions(browse: browse, player: player),
          playlistId: id,
        ),
      ),
    );
    await wait(t, () => find.byTooltip('Shuffle').evaluate().isNotEmpty);
    return id;
  }

  Future<int> plain(List<int> songs) async {
    final id = await repo.createPlaylist('Calm');
    await repo.addTracksToPlaylist(id, [for (final i in songs) '/m/$i.flac']);
    return id;
  }

  Future<void> menu(WidgetTester t) async {
    await t.tap(find.byTooltip('Playlist actions'));
    await t.pumpAndSettle();
  }

  List<String> shown(List<String> labels) => [
    for (final l in labels)
      if (find.text(l).evaluate().isNotEmpty) l,
  ];

  const all = [
    'Add songs…',
    'Select songs',
    'Sort…',
    'Length: 10 songs…',
    'Edit it by hand…',
    'Rebuild…',
    'Name and cover…',
    'Duplicate',
    'Export as M3U',
    'Delete…',
  ];

  testWidgets('a playlist made by hand: its songs, itself, Delete', (t) async {
    await open(t, () => plain([0, 1, 2]));
    expect(find.text('3 songs  ·  10 min'), findsOneWidget);
    await menu(t);
    expect(shown(all), [
      'Add songs…',
      'Select songs',
      'Sort…',
      'Name and cover…',
      'Duplicate',
      'Export as M3U',
      'Delete…',
    ]);
  });

  testWidgets('one that fills itself: how long, and by hand after a question', (
    t,
  ) async {
    final id = await open(t, () async {
      final (id, _) = await browse.createSmart(
        'Recently added',
        const SmartRule(kind: SmartKind.recentlyAdded, size: 10),
      );
      return id!;
    });
    expect(find.text('Updates itself'), findsOneWidget);
    expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
    expect(find.text('Add songs'), findsNothing);
    await menu(t);
    expect(shown(all), [
      'Length: 10 songs…',
      'Edit it by hand…',
      'Name and cover…',
      'Duplicate',
      'Export as M3U',
      'Delete…',
    ]);
    await t.tap(find.text('Edit it by hand…'));
    await t.pumpAndSettle();
    await t.tap(find.text('Edit it'));
    await wait(t, () => find.text('Add songs').evaluate().isNotEmpty);
    expect(find.text('Updates itself'), findsNothing);
    expect((await order(t, id)).length, 10);
  });

  testWidgets('holding a song opens its menu, with its place here', (t) async {
    final id = await open(t, () => plain([0, 1, 2, 3]));
    await t.longPress(find.text('Song 2'));
    await t.pumpAndSettle();
    expect(find.text('New playlist from this song'), findsOneWidget);
    expect(find.text('Remove from this playlist'), findsOneWidget);
    expect(find.text('Delete from library'), findsNothing);
    await t.tap(find.text('Move'));
    await t.pumpAndSettle();
    await t.tap(find.text('To the top'));
    await t.pumpAndSettle();
    expect(await order(t, id), [2, 0, 1, 3]);

    await t.longPress(find.text('Song 0'));
    await t.pumpAndSettle();
    await t.tap(find.text('Remove from this playlist'));
    await wait(t, () => notices.posted.isNotEmpty);
    expect(await order(t, id), [2, 1, 3]);
    expect(notices.posted.single.body, 'Removed “Song 0”.');
    expect(notices.hasButton('Undo'), isTrue);
  });

  testWidgets('the handle moves a song', (t) async {
    final id = await open(t, () => plain([0, 1, 2, 3]));
    final step =
        t.getCenter(find.text('Song 1')).dy -
        t.getCenter(find.text('Song 0')).dy;
    final g = await t.startGesture(
      t.getCenter(find.byIcon(Icons.drag_handle_rounded).first),
    );
    await t.pump(const Duration(milliseconds: 50));
    for (var i = 0; i < 11; i++) {
      await g.moveBy(Offset(0, step / 5));
      await t.pump(const Duration(milliseconds: 50));
    }
    await g.up();
    await t.pumpAndSettle();
    expect(await order(t, id), [1, 2, 0, 3]);
  });

  testWidgets('ten more like these go on from the last song, with Undo', (
    t,
  ) async {
    final id = await open(t, () => plain([0, 1, 2]));
    await t.tap(find.text('10 more like these'));
    await wait(t, () => notices.posted.isNotEmpty);
    expect(notices.posted.single.body, 'Added 10 songs after “Song 2”.');
    final now = await order(t, id);
    expect(now.take(3), [0, 1, 2]);
    expect(now.toSet().length, 13);
    // None that isn't analysed: there is no telling what they are like.
    expect(now.any((i) => i >= 18), isFalse);

    notices.press('Undo');
    await wait(t, () => find.text('3 songs  ·  10 min').evaluate().isNotEmpty);
    expect(await order(t, id), [0, 1, 2]);
  });

  testWidgets('a last song that is not analysed does not stop more', (t) async {
    final id = await open(t, () => plain([0, 1, 19]));
    await t.tap(find.text('10 more like these'));
    await wait(t, () => notices.posted.isNotEmpty);
    expect(notices.posted.single.body, 'Added 10 songs after “Song 19”.');
    expect((await order(t, id)).length, 13);
  });

  testWidgets('one made from a song is rebuilt at the size asked for', (
    t,
  ) async {
    final id = await open(t, () async {
      final (id, err) = await browse.createSmart(
        'Evening',
        const SmartRule(
          kind: SmartKind.walk,
          size: 5,
          seed: '/m/0.flac',
          seedLabel: 'Song 0 · Artist 0',
        ),
      );
      expect(err, isNull);
      return id!;
    });
    expect((await order(t, id)).length, 5);
    expect(find.text('From Song 0 · Artist 0'), findsOneWidget);
    await menu(t);
    await t.tap(find.text('Rebuild…'));
    await t.pumpAndSettle();
    await t.tap(find.text('10'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'Rebuild'));
    await wait(t, () => find.textContaining('10 songs').evaluate().isNotEmpty);
    final now = await order(t, id);
    expect(now.first, 0);
    expect(now.length, 10);
  });

  test('the line under a playlist leaves out what its name says', () {
    const walk = SmartRule(
      kind: SmartKind.walk,
      seed: '/m/1',
      seedLabel: 'Teardrop · Massive Attack',
    );
    expect(walk.describe('Walk from Teardrop'), isNull);
    expect(walk.describe('Night'), 'From Teardrop · Massive Attack');
    const most = SmartRule(kind: SmartKind.mostPlayed);
    expect(most.describe('Most played'), 'Updates itself');
    expect(most.describe('Loved'), 'Most played · Updates itself');
    const jazz = SmartRule(kind: SmartKind.genre, genre: 'Jazz');
    expect(jazz.describe('Jazz'), 'Newest of Jazz · Updates itself');
  });
}
