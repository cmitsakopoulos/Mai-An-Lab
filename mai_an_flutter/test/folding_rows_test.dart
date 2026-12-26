import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/browse_view.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/library_pictures.dart';
import 'package:mai_an_lab/library/playlist_actions.dart';
import 'package:mai_an_lab/library/selection.dart';
import 'package:mai_an_lab/ui/tokens.dart';

String _hash(int i) => i.toRadixString(16).padLeft(16, '0');

void main() {
  testWidgets('opening an artist keeps the other rows and their pictures', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400 * 2, 860 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    late Directory dir;
    late LibraryRepository repo;
    await tester.runAsync(() async {
      dir = Directory.systemTemp.createTempSync('folding');
      Directory('${dir.path}/covers').createSync();
      final rec = ui.PictureRecorder();
      Canvas(rec).drawColor(const Color(0xffff0000), BlendMode.src);
      final img = await rec.endRecording().toImage(80, 80);
      final png = (await img.toByteData(
        format: ui.ImageByteFormat.png,
      ))!.buffer.asUint8List();
      for (var i = 1; i <= 40; i++) {
        File('${dir.path}/covers/lib_${_hash(i)}.jpg').writeAsBytesSync(png);
      }
      repo = await LibraryRepository.open(
        '${dir.path}/l.db',
        writable: true,
        fletSeed: [
          for (var i = 1; i <= 40; i++) ...[
            (
              'INSERT INTO artists (id, name) VALUES '
                  "($i, 'Artist ${'$i'.padLeft(2, '0')}')",
              const [],
            ),
            for (var j = 0; j < 3; j++) ...[
              (
                'INSERT INTO albums (id, artist_id, title) VALUES '
                    "(${i * 10 + j}, $i, 'Al $i $j')",
                const [],
              ),
              (
                'INSERT INTO tracks (id, album_id, title, track_num, path, '
                    'duration, format, added_date) VALUES (${i * 10 + j}, '
                    "${i * 10 + j}, 'S', 1, '${dir.path}/$i-$j.flac', 200, "
                    "'flac', 100)",
                const [],
              ),
            ],
          ],
        ],
      );
    });
    LibraryPictures.setUp(
      repository: () => repo,
      folder: () async => '${dir.path}/covers',
    );
    LibraryPictures.artists.value = {for (var i = 1; i <= 40; i++) i: _hash(i)};
    final library = LibraryController(() async => repo);
    final browse = BrowseController(library, views: LibraryView.values);
    await tester.runAsync(() async {
      await library.load();
      browse.setView(LibraryView.artists);
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: BrowseList(
            controller: browse,
            player: ValueNotifier(null),
            selection: SelectionController(),
            playlists: PlaylistActions(
              browse: browse,
              player: ValueNotifier(null),
            ),
            onPlayTrack: (_, _) {},
            onTrackMenu: (_) {},
            onAlbumMenu: (_) {},
            onArtistMenu: (_) {},
            onGreyTrack: (_) {},
            onPlayGenre: (_) {},
          ),
        ),
      ),
    );
    Future<void> frame() async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }

    Map<String?, State> pictures() => {
      for (final e in find.byType(LibraryPicture).evaluate())
        (e.widget as LibraryPicture).hash: (e as StatefulElement).state,
    };
    // Those that show the grey icon.
    Set<String?> blank() => {
      for (final e in find.byType(LibraryPicture).evaluate())
        if (find
                .descendant(
                  of: find.byWidget(e.widget),
                  matching: find.byType(RawImage),
                )
                .evaluate()
                .firstOrNull
            case final r when (r?.widget as RawImage?)?.image == null)
          (e.widget as LibraryPicture).hash,
    };
    for (var i = 0; i < 40; i++) {
      await frame();
    }
    expect(blank(), isEmpty);
    final seen = pictures().keys.toSet();
    expect(seen.length, greaterThan(6));

    for (final what in ['open', 'close', 'open again']) {
      var before = pictures();
      await tester.tap(find.text('Artist 03'));
      for (var i = 0; i < 40; i++) {
        await frame();
        final now = pictures();
        for (final MapEntry(:key, :value) in now.entries) {
          if (before[key] case final was?) {
            expect(value, same(was), reason: '$what, frame $i: $key kept');
          }
        }
        expect(
          blank().intersection(seen),
          isEmpty,
          reason: '$what, frame $i: no picture seen before goes blank',
        );
        before = now;
        seen.addAll(now.keys.toSet().difference(blank()));
      }
      expect(
        find.text('Al 3 0'),
        what == 'close' ? findsNothing : findsOneWidget,
      );
    }

    // A file the system cleared away is made again, not shown as gone.
    final first = _hash(1), file = File('${dir.path}/covers/lib_$first.jpg');
    expect(LibraryPictures.known(first), file.path);
    file.deleteSync();
    expect(LibraryPictures.known(first), isNull);

    await tester.pumpWidget(const SizedBox());
    browse.dispose();
    library.dispose();
    LibraryPictures.reset();
    await tester.runAsync(() async {
      await repo.close();
      dir.deleteSync(recursive: true);
    });
  });
}
