import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/search/search_refine.dart';
import 'package:mai_an_lab/search/search_result_adapter.dart';
import 'package:mai_an_lab/search/search_toolbar.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/ui/tokens.dart';

Map<String, Object?> _row(
  String title, {
  String artist = '',
  String? year,
  bool owned = false,
}) => {
  'media_type': 'track',
  'source': 'qobuz',
  'ui_title': title,
  'name': title,
  'artist': artist,
  'year': ?year,
  'is_in_library': owned,
};

void main() {
  group('SearchRefine', () {
    final rows = [
      _row('Bravo', artist: 'Zed', year: '2001'),
      _row('alpha', artist: 'Björk', year: '1997', owned: true),
      _row('Charlie', artist: 'Adele'),
    ];

    test('default leaves the list alone (same object)', () {
      expect(identical(SearchRefine.none.apply(rows), rows), isTrue);
    });

    test('title and artist sorts ignore case and accents', () {
      final byTitle = const SearchRefine(sort: SearchSort.title).apply(rows);
      expect(byTitle.map((r) => r['name']), ['alpha', 'Bravo', 'Charlie']);
      final byArtist = const SearchRefine(sort: SearchSort.artist).apply(rows);
      expect(byArtist.map((r) => r['artist']), ['Adele', 'Björk', 'Zed']);
    });

    test('year sorts put unknown years last both ways', () {
      final newest = const SearchRefine(sort: SearchSort.newest).apply(rows);
      expect(newest.map((r) => r['name']), ['Bravo', 'alpha', 'Charlie']);
      final oldest = const SearchRefine(sort: SearchSort.oldest).apply(rows);
      expect(oldest.map((r) => r['name']), ['alpha', 'Bravo', 'Charlie']);
    });

    test('text filter matches folded text; hide owned', () {
      expect(
        const SearchRefine(text: 'BJORK').apply(rows).single['name'],
        'alpha',
      );
      expect(
        const SearchRefine(hideOwned: true).apply(rows).map((r) => r['name']),
        ['Bravo', 'Charlie'],
      );
    });

    test('load-more rows survive the filters', () {
      final withMore = [
        ...rows,
        {'media_type': 'load_more_artist', 'id': 'a'},
      ];
      final out = const SearchRefine(text: 'zzz').apply(withMore);
      expect(out.single['media_type'], 'load_more_artist');
    });

    test('file filters: lossless passes the bitrate floor', () {
      Map<String, Object?> f(String name, {int? br}) => {
        'source': 'soulseek',
        'media_type': 'track',
        'quality': qualityOfFile(
          SoulseekFile(filename: name, size: 1, bitRate: br),
        ).toJson(),
      };
      const r = SearchRefine(minBitrate: 256);
      expect(r.fileMatches(f('a.flac')), isTrue);
      expect(r.fileMatches(f('a.mp3', br: 320)), isTrue);
      expect(r.fileMatches(f('a.mp3', br: 192)), isFalse);
      expect(r.fileMatches(f('a.mp3')), isFalse, reason: 'unknown bitrate');
      const fmt = SearchRefine(formats: {SoulseekFormat.aac});
      expect(fmt.fileMatches(f('a.m4a')), isTrue);
      expect(fmt.fileMatches(f('a.flac')), isFalse);
    });

    test('saved settings round-trip, minus the text; bad values dropped', () {
      const r = SearchRefine(
        sort: SearchSort.quality,
        text: 'one-off',
        losslessOnly: true,
        formats: {SoulseekFormat.flac},
        minBitrate: 320,
      );
      final back = SearchRefine.fromJson(r.toJson(), source: 'soulseek');
      expect(back.sort, SearchSort.quality);
      expect(back.text, isEmpty);
      expect(back.losslessOnly, isTrue);
      expect(back.formats, {SoulseekFormat.flac});
      expect(back.minBitrate, 320);
      // Quality means nothing on Qobuz; odd bitrates are refused.
      final q = SearchRefine.fromJson({
        'sort': 'quality',
        'min_bitrate': 999,
      }, source: 'qobuz');
      expect(q.sort, SearchSort.relevance);
      expect(q.minBitrate, 0);
      expect(SearchRefine.fromJson('junk', source: 'qobuz').isDefault, isTrue);
    });

    test('filter count badges each group once', () {
      const r = SearchRefine(
        text: 'x',
        formats: {SoulseekFormat.flac, SoulseekFormat.mp3},
        freeSlotOnly: true,
      );
      expect(r.filterCount, 3);
      expect(r.cleared().hasFilters, isFalse);
    });
  });

  testWidgets('source chip opens an animated menu and switches source', (
    tester,
  ) async {
    final ctrl = SearchTabController(repository: () => null);
    addTearDown(ctrl.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: ctrl,
            builder: (_, _) => SourcePickerChip(ctrl: ctrl),
          ),
        ),
      ),
    );
    expect(find.text('Qobuz'), findsOneWidget);
    expect(find.text('Deezer'), findsNothing, reason: 'no row of pills');

    await tester.tap(find.text('Qobuz'));
    await tester.pumpAndSettle();
    expect(find.text('Deezer'), findsOneWidget);
    expect(find.textContaining('Not set up'), findsNWidgets(2));

    await tester.tap(find.text('Deezer'));
    await tester.pumpAndSettle();
    expect(ctrl.selectedSource, 'deezer');
    expect(find.text('Qobuz'), findsNothing, reason: 'menu closed');
    expect(find.text('Deezer'), findsOneWidget);

    // Dismissing keeps the source.
    await tester.tap(find.text('Deezer'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 590));
    await tester.pumpAndSettle();
    expect(ctrl.selectedSource, 'deezer');
    expect(tester.takeException(), isNull);
  });
}
