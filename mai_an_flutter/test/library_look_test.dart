// 5.2 R4: the Library looks the same after its banner, expandable tile,
// chevron and track row became shared widgets. The goldens were made
// from the code before the change (c1be996 + R3) and must still match.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/scan/scan_report.dart';
import 'package:mai_an_lab/library/library_screen.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:sqlite3/sqlite3.dart';

import 'fixtures.dart';
import 'support/look.dart';

void main() {
  compareLooks();

  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mai_an_look');
    path = '${dir.path}/library.db';
    final db = sqlite3.open(path);
    createLibrarySchema(db);
    db.execute('''
      INSERT INTO artists (id, name, album_count, track_count) VALUES
        (1, 'Sine Ensemble', 1, 3);
      INSERT INTO albums (id, artist_id, title, genre_bucket, track_count) VALUES
        (1, 1, 'Tones', 'Electronic', 3);
      INSERT INTO tracks (id, album_id, title, track_num, path, added_date, duration) VALUES
        (1, 1, 'Blue Frequency', 1, '/m/1.flac', 100, 200),
        (2, 1, 'Red Shift', 2, '/m/2.mp3', 200, 61),
        (3, 1, 'Green Noise', 3, '/m/3.m4a', 300, 3605);
    ''');
    db.close();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<LibraryController> pumpLibrary(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360 * 2, 640 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final lib = LibraryController(() => LibraryRepository.open(path));
    final browse = BrowseController(lib, views: LibraryView.values);
    await tester.runAsync(lib.load);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: Tokens.theme(),
        home: LibraryScreen(
          controller: lib,
          browse: browse,
          player: ValueNotifier<PlayerController?>(null),
          haptics: Haptics(const HapticsConfig(enabled: false)),
        ),
      ),
    );
    await tester.pump();
    return lib;
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('tracks view', (tester) async {
    await pumpLibrary(tester);
    await expectLater(
      find.byType(LibraryScreen),
      matchesGoldenFile('goldens/library_tracks.png'),
    );
  });

  testWidgets('artists view with an artist and its album open', (tester) async {
    await pumpLibrary(tester);
    await tester.tap(find.byTooltip('Artists'));
    await settle(tester);
    await tester.tap(find.text('Sine Ensemble'));
    await settle(tester);
    await tester.tap(find.text('Tones'));
    await settle(tester);
    await expectLater(
      find.byType(LibraryScreen),
      matchesGoldenFile('goldens/library_artists_open.png'),
    );
  });

  testWidgets('scan banner', (tester) async {
    final lib = await pumpLibrary(tester);
    lib.scanState.value = const ScanReport(
      ScanStage.reading,
      done: 480,
      total: 1200,
      detail: '480 of 1,200 · Blue Frequency.flac',
      eta: Duration(minutes: 2),
    );
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: Tokens.theme(),
        home: LibraryScreen(
          key: const ValueKey('again'),
          controller: lib,
          browse: BrowseController(lib, views: LibraryView.values),
          player: ValueNotifier<PlayerController?>(null),
          haptics: Haptics(const HapticsConfig(enabled: false)),
        ),
      ),
    );
    await tester.pump();
    await expectLater(
      find.byType(LibraryScreen),
      matchesGoldenFile('goldens/library_scanning.png'),
    );
  });
}
