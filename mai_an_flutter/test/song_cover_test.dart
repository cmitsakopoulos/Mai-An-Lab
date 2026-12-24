import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/library/song_cover.dart';

void main() {
  late List<String> asked;
  late Map<String, Completer<String?>> answers;

  setUp(() {
    SongCovers.reset();
    asked = [];
    answers = {};
    SongCovers.resolver = (path) {
      asked.add(path);
      return (answers[path] = Completer()).future;
    };
  });
  tearDown(() => SongCovers.resolver = null);

  Widget list(int count, {ScrollController? scroll}) => MaterialApp(
    home: Scaffold(
      body: ListView.builder(
        controller: scroll,
        scrollCacheExtent: const ScrollCacheExtent.pixels(0),
        itemExtent: 100,
        itemCount: count,
        itemBuilder: (_, i) => Align(
          child: SongCover(
            path: '/m/$i.flac',
            artist: 'A',
            album: 'Album $i',
            size: 44,
          ),
        ),
      ),
    ),
  );

  testWidgets('only rows on screen ask, two at a time', (t) async {
    await t.pumpWidget(list(10000));
    expect(asked, hasLength(2));
    for (var k = 0; k < 20; k++) {
      for (final a in [...answers.values]) {
        if (!a.isCompleted) a.complete(null);
      }
      await t.pump();
    }
    expect(asked, hasLength(6)); // 600 px of rows of 100
    expect(find.byIcon(Icons.music_note_rounded), findsNWidgets(6));
  });

  testWidgets('rows scrolled past are dropped, not worked through', (t) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await t.pumpWidget(list(10000, scroll: scroll));
    for (final at in [20000.0, 50000.0, 90000.0]) {
      scroll.jumpTo(at);
      await t.pump();
    }
    for (final a in [...answers.values]) {
      a.complete(null);
    }
    await t.pump();
    // The two under way finish; then it is the rows now on screen.
    expect(asked.skip(2), everyElement(startsWith('/m/90')));
  });

  testWidgets('one look for all songs of an album; an unknown album is not '
      'one album', (t) async {
    await t.pumpWidget(
      MaterialApp(
        home: Column(
          children: [
            for (final path in ['/m/1', '/m/2'])
              SongCover(path: path, artist: 'A', album: 'X', size: 44),
          ],
        ),
      ),
    );
    answers['/m/2']?.complete(null);
    answers['/m/1']?.complete(null);
    await t.pump();
    expect(asked, hasLength(1));
    expect(
      SongCovers.keyOf('/m/1', 'A', 'Unknown Album'),
      isNot(SongCovers.keyOf('/m/2', 'A', 'Unknown Album')),
    );
  });

  testWidgets('decoded near the size shown, and looked up again when covers '
      'change', (t) async {
    await t.pumpWidget(list(1));
    answers['/m/0.flac']!.complete('/covers/0.jpg');
    await t.pump();
    await t.pump();
    final image = t.widget<Image>(find.byType(Image)).image as ResizeImage;
    // A row's 44 is decoded as a stop's 52: one picture for both.
    expect(image.width, 52 * t.view.devicePixelRatio.round());

    SongCovers.forget();
    await t.pump();
    expect(asked, hasLength(2));
    expect(find.byType(Image), findsOneWidget, reason: 'until the answer');
    // The same file with another picture in it is read anew.
    final before = t.state(find.byType(Image));
    answers['/m/0.flac']!.complete('/covers/0.jpg');
    await t.pump();
    await t.pump();
    expect(t.state(find.byType(Image)), isNot(same(before)));

    SongCovers.forget();
    await t.pump();
    answers['/m/0.flac']!.complete(null);
    await t.pump();
    await t.pump();
    expect(find.byType(Image), findsNothing);
  });
}
