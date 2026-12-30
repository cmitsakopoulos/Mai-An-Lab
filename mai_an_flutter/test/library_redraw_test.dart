// The Library redraws what changed and nothing else: the row that opens, the
// song that starts or stops playing, the song that is ticked.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/library_screen.dart';
import 'package:mai_an_lab/library/selection.dart';
import 'package:mai_an_lab/library/track_row.dart';
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/ui/expandable_tile.dart';
import 'package:mai_an_lab/ui/page_header.dart';
import 'package:mai_an_lab/ui/tokens.dart';

/// Says what is playing, and nothing more.
class _Player extends ChangeNotifier implements PlayerController {
  @override
  bool stopped = true;
  @override
  bool playing = false;
  @override
  QueueEntry? nowPlaying;
  @override
  Stream<String> get messages => const Stream.empty();

  void now(String? path, {bool paused = false}) {
    stopped = path == null;
    playing = path != null && !paused;
    nowPlaying = path == null ? null : QueueEntry({'path': path});
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late Directory dir;
  late LibraryRepository repo;
  late LibraryController library;
  late BrowseController browse;
  final selection = SelectionController();

  Future<void> show(
    WidgetTester tester,
    ValueNotifier<PlayerController?> player,
  ) async {
    tester.view.physicalSize = const Size(400 * 2, 860 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      dir = Directory.systemTemp.createTempSync('redraw');
      repo = await LibraryRepository.open(
        '${dir.path}/l.db',
        writable: true,
        fletSeed: [
          for (var i = 1; i <= 5; i++) ...[
            ("INSERT INTO artists (id, name) VALUES ($i, 'Artist $i')", []),
            (
              'INSERT INTO albums (id, artist_id, title) VALUES '
                  "($i, $i, 'Album $i')",
              [],
            ),
            for (var j = 1; j <= 2; j++)
              (
                'INSERT INTO tracks (id, album_id, title, track_num, path, '
                    "duration, format, added_date) VALUES (${i * 10 + j}, $i, "
                    "'Song $i.$j', $j, '/m/$i.$j.flac', 200, 'flac', 100)",
                [],
              ),
          ],
        ],
      );
      library = LibraryController(() async => repo);
      browse = BrowseController(library, views: LibraryView.values);
      await library.load();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: LibraryScreen(
          controller: library,
          browse: browse,
          player: player,
          selection: selection,
          haptics: Haptics(const HapticsConfig(enabled: false)),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    selection.exit();
    browse.dispose();
    library.dispose();
    await tester.runAsync(() async {
      await repo.close();
      dir.deleteSync(recursive: true);
    });
  }

  /// The rows as drawn, by title. A row drawn again is another widget.
  Map<String, Widget> drawn() => {
    for (final e in find.byType(ExpandableTile).evaluate())
      (e.widget as ExpandableTile).title: e.widget,
    for (final e in find.byType(TrackRow).evaluate())
      (e.widget as TrackRow).track.title: e.widget,
  };

  /// Those drawn again since [before], among the rows there then.
  Set<String> redrawn(Map<String, Widget> before) => {
    for (final MapEntry(key: title, value: row) in drawn().entries)
      if (before[title] case final was? when !identical(was, row)) title,
  };

  testWidgets('the artists, opened, played and ticked', (tester) async {
    final p = _Player();
    final player = ValueNotifier<PlayerController?>(null);
    await show(tester, player);
    await tester.tap(find.byTooltip('Artists'));
    await settle(tester);

    var before = drawn();
    expect(before, hasLength(5));
    await tester.tap(find.text('Artist 2'));
    await settle(tester);
    expect(redrawn(before), {'Artist 2'});

    before = drawn();
    await tester.tap(find.text('Album 2'));
    await settle(tester);
    expect(redrawn(before), {'Album 2'});
    expect(find.text('Song 2.1'), findsOneWidget);

    // The player comes later than the list, then plays one song after
    // another; a pause changes its own row only.
    before = drawn();
    player.value = p;
    await tester.pumpAndSettle();
    expect(redrawn(before), isEmpty);
    p.now('/m/2.1.flac');
    await tester.pumpAndSettle();
    expect(redrawn(before), {'Song 2.1'});
    before = drawn();
    p.now('/m/2.1.flac');
    await tester.pumpAndSettle();
    expect(redrawn(before), isEmpty);
    p.now('/m/2.1.flac', paused: true);
    await tester.pumpAndSettle();
    expect(redrawn(before), {'Song 2.1'});
    expect((drawn()['Song 2.1']! as TrackRow).playing, isTrue);
    expect((drawn()['Song 2.1']! as TrackRow).moves, isFalse);
    before = drawn();
    p.now('/m/2.2.flac');
    await tester.pumpAndSettle();
    expect(redrawn(before), {'Song 2.1', 'Song 2.2'});
    expect((drawn()['Song 2.1']! as TrackRow).playing, isFalse);
    expect((drawn()['Song 2.2']! as TrackRow).playing, isTrue);

    // Selecting shows a box on each song, a tick only its own.
    before = drawn();
    selection.enable();
    await tester.pumpAndSettle();
    expect(redrawn(before), {'Song 2.1', 'Song 2.2'});
    before = drawn();
    final header = tester.widget(find.byType(PageHeader));
    await tester.tap(find.text('Song 2.1'));
    await tester.pumpAndSettle();
    expect(redrawn(before), {'Song 2.1'});
    expect((drawn()['Song 2.1']! as TrackRow).selected, isTrue);
    expect(find.text('1 selected'), findsOneWidget);
    expect(tester.widget(find.byType(PageHeader)), same(header));

    // A change of the library reaches the rows that are already there.
    selection.exit();
    await tester.tap(find.text('Artist 2').first);
    await settle(tester);
    expect(find.textContaining('1 albums  ·  2 tracks'), findsNWidgets(5));
    await tester.runAsync(() async {
      await repo.deleteTracksByPaths(['/m/3.1.flac']);
      await library.reload();
    });
    await settle(tester);
    await tester.tap(find.text('Artist 3'));
    await settle(tester);
    await tester.tap(find.text('Album 3'));
    await settle(tester);
    final rows = drawn();
    expect((rows['Song 3.1']! as TrackRow).track.onPhone, isFalse);
    expect((rows['Song 3.2']! as TrackRow).track.onPhone, isTrue);
    await close(tester);
  });

  testWidgets('the songs, played and ticked', (tester) async {
    final p = _Player();
    await show(tester, ValueNotifier(p));
    var before = drawn();
    expect(before, hasLength(10));
    p.now('/m/4.1.flac');
    await tester.pumpAndSettle();
    expect(redrawn(before), {'Song 4.1'});
    selection.enable();
    await tester.pumpAndSettle();
    before = drawn();
    await tester.tap(find.text('Song 1.2'));
    await tester.pumpAndSettle();
    expect(redrawn(before), {'Song 1.2'});
    expect((drawn()['Song 1.2']! as TrackRow).selected, isTrue);
    await close(tester);
  });
}
