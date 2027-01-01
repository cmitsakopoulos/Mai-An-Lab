// 5.3: Soulseek's results as music: names, covers, numbers.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:mai_an_lab/library/library_pictures.dart';
import 'package:mai_an_lab/search/result_cover.dart';
import 'package:mai_an_lab/search/search_cards.dart';
import 'package:mai_an_lab/search/search_result_menu.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_results.dart';
import 'package:mai_an_lab/ui/arrive.dart';
import 'package:mai_an_lab/ui/format_badge.dart';
import 'package:mai_an_lab/ui/tokens.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGA'
  'WjR9awAAAABJRU5ErkJggg==',
);
const _hash = 'aabbccddeeff0011';

SoulseekResultSet _shared(String folder) => SoulseekResultSet()
  ..add(
    SoulseekResponse(
      username: 'peer',
      files: [
        for (final (n, title, ext) in [
          ('01', 'Pigs on the Wing', 'flac'),
          ('02', 'Dogs', 'mp3'),
        ])
          SoulseekFile(
            filename: '$folder\\$n - $title.$ext',
            size: 1 << 20,
            lengthSeconds: 65,
          ),
      ],
      hasFreeUploadSlot: true,
      uploadSpeed: 1,
      queueLength: 0,
    ),
  );

const _folder = r'music\Pink Floyd\1977 - Animals [FLAC 24-96]';

void main() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('result_cover');
    File('${dir.path}/lib_$_hash.jpg').writeAsBytesSync(_png);
    LibraryPictures.setUp(repository: () => null, folder: () async => dir.path);
  });
  tearDown(() {
    ResultCovers.reset();
    LibraryPictures.reset();
    dir.deleteSync(recursive: true);
  });

  Widget page(List<Widget> rows, {bool still = false}) => MaterialApp(
    theme: Tokens.theme(),
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: still),
        child: Scaffold(body: ListView(children: rows)),
      ),
    ),
  );

  SearchResultRow row(
    Map<String, Object?> item, {
    Map<String, Object?>? parent,
  }) => SearchResultRow(
    item: item,
    parent: parent,
    depth: parent == null ? 0 : 1,
    selectionMode: false,
    selected: false,
    expanded: false,
    loadingChildren: false,
    onTap: () {},
    onLongPress: () {},
    onDownload: () {},
  );

  test('a folder reads as its album, a file as its song', () {
    final set = _shared(_folder);
    final album = set.albums.single;
    expect(resultTitle(album), 'Animals');
    expect(resultSubtitle(album, format: false), 'Pink Floyd · 1977 · 2 files');
    final song = set.tracks.firstWhere(
      (t) => '${t['filename']}'.contains('02'),
    );
    expect(resultTitle(song), 'Dogs');
    expect(
      resultSubtitle(song, format: false),
      startsWith('Pink Floyd · Animals'),
    );
    expect(resultTrackNo(song), '2');
    expect(SearchResultCard.details(song), contains(('File', '02 - Dogs.mp3')));
    expect(
      resultTitle(_shared('$_folder\\CD2').albums.single),
      'Animals\u00a0· CD\u00a02',
    );
    // One that says nothing about it shows what it is called.
    expect(resultTitle({'media_type': 'track', 'ui_title': 'Tone'}), 'Tone');
  });

  testWidgets('a result has its cover, with the tick on it; a song in an open '
      'album its number, and its format only where that differs', (
    tester,
  ) async {
    ResultCovers.setUp(
      AlbumCovers(
        own: () => const [(title: 'Animals', by: 'Pink Floyd', art: _hash)],
        mayAsk: () => false,
        source: () => throw StateError('asked'),
      ),
    );
    final set = _shared(_folder);
    final album = {
      ...set.albums.single,
      'quality': {'ext': 'flac', 'lossless': true},
    };
    await tester.pumpWidget(
      page([
        row({...set.tracks.first, 'is_in_library': true}),
        for (final t in set.tracks) row(t, parent: album),
      ]),
    );
    for (var i = 0; i < 20 && find.byType(Image).evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(find.byType(ResultCover), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ResultCover),
        matching: find.byType(Image),
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('In your library'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    final formats = tester
        .widgetList<FormatBadge>(find.byType(FormatBadge))
        .map((b) => b.label);
    expect(formats.last, 'MP3');
    expect(formats, hasLength(2), reason: 'the FLAC song says it once');
    await tester.pumpAndSettle();
  });

  testWidgets('rows arrive one after the other, or at once with less motion', (
    tester,
  ) async {
    double shown() => tester
        .widgetList<FadeTransition>(
          find.ancestor(
            of: find.text('b'),
            matching: find.byType(FadeTransition),
          ),
        )
        .fold(1, (a, f) => a * f.opacity.value);
    Widget rows(bool moves) => page([
      Arrive(moves: moves, child: const Text('a')),
      Arrive(
        moves: moves,
        delay: const Duration(milliseconds: 100),
        child: const Text('b'),
      ),
    ]);
    await tester.pumpWidget(rows(true));
    await tester.pumpAndSettle(const Duration(milliseconds: 1));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(rows(true));
    final page0 = shown();
    await tester.pump(const Duration(milliseconds: 90));
    expect(shown(), page0, reason: 'its turn has not come');
    await tester.pumpAndSettle();
    expect(shown(), 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      page([const Arrive(moves: false, child: Text('b'))]),
    );
    expect(shown(), 1);
  });

  testWidgets('the waiting rows hold still with less motion', (tester) async {
    await tester.pumpWidget(page(const [SearchSkeleton()], still: true));
    await tester.pumpAndSettle();
    expect(tester.hasRunningAnimations, isFalse);
  });
}
