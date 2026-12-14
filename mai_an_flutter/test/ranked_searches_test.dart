import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/search/ranked_searches.dart';
import 'package:mai_an_lab/search/search_refine.dart';
import 'package:mai_an_lab/search/result_list.dart';
import 'package:mai_an_lab/search/local_search.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';

SoulseekResponse peer(
  String user,
  List<SoulseekFile> files, {
  bool free = true,
  int queue = 0,
}) => SoulseekResponse(
  username: user,
  hasFreeUploadSlot: free,
  uploadSpeed: 1000,
  queueLength: queue,
  files: files,
);

void main() {
  test('Soulseek rows: shared ranking, folder files thinned, JSON-safe', () {
    final ranked = RankedSearches();
    ranked.putSoulseek('s1')
      ..add(
        peer('a', const [
          SoulseekFile(filename: r'm\Art\Alb\01 x.mp3', size: 5, bitRate: 320),
          SoulseekFile(filename: r'm\Art\Alb\02 y.flac', size: 20),
          SoulseekFile(filename: r'm\Art\Alb\cover.jpg', size: 1),
        ]),
      )
      ..add(
        peer(
          'b',
          const [
            SoulseekFile(
              filename: r'm\Art\Alb\01 x.mp3',
              size: 4,
              bitRate: 192,
            ),
          ],
          free: false,
          queue: 3,
        ),
      );

    final files = ranked.rows(
      's1',
      const SearchRefine(sort: SearchSort.quality),
      view: 'files',
    )!;
    expect(files['total'], 3, reason: 'the cover is not audio');
    expect(
      [for (final r in files['rows']! as List) (r as Map)['size']],
      [20, 5, 4],
    );

    final folders = ranked.rows(
      's1',
      const SearchRefine(losslessOnly: true),
      view: 'folders',
    )!;
    expect(folders['total'], 2);
    expect(folders['shown'], 1, reason: "b's folder has no lossless file");
    final f = (folders['rows']! as List).single as Map;
    expect(f['username'], 'a');
    expect([for (final x in f['files']! as List) (x as Map)['size']], [20]);
    expect(((f['best']! as Map)['file']! as Map)['extension'], 'flac');
    expect(() => jsonEncode(folders), returnsNormally);
  });

  test(
    'phone and wire keep exact peer paths and reject filtered near-misses',
    () {
      final ranked = RankedSearches();
      final answers = ranked.putSoulseek('tone');
      final list = ResultList(
        source: () => 'soulseek',
        soulseekResults: () => answers,
        soulseekTier: () => 'cd',
      );
      addTearDown(list.dispose);
      void publish() {
        list.put('soulseek', {
          'track': answers.ungrouped(folders: false),
          'album': answers.ungrouped(folders: true),
          'artist': [],
        });
      }

      const a = SoulseekFile(filename: r'one\Tone\01 - Sine.flac', size: 10000);
      const b = SoulseekFile(filename: r'two\Tone\1. Sine.flac', size: 10100);
      answers.add(peer('queued', [a], free: false, queue: 3));
      publish();
      final first = list.tracks.single['id'];
      answers
        ..add(peer('free', [b]))
        ..add(
          peer(
            'bonus',
            const [
              SoulseekFile(filename: r'other\Tone\Sine.flac', size: 10200),
              SoulseekFile(filename: r'other\Tone\Bonus.mp3', size: 3000),
            ],
            free: false,
            queue: 7,
          ),
        );
      publish();
      list.setRefine(const SearchRefine(losslessOnly: true));
      expect(list.tracks.single['id'], first);
      expect(list.tracks.single['username'], 'free');
      final tracks = ranked.rows(
        'tone',
        list.refine,
        view: 'files',
        tier: 'cd',
      )!;
      final wire = (tracks['rows']! as List).single as Map;
      expect(wire['id'], first);
      expect(wire['source_count'], 3);
      expect(
        ((wire['sources'] as List)[1]['file'] as Map)['filename'],
        a.filename,
      );
      list.chooseSource(list.tracks.single, 1);
      expect(list.tracks.single['slsk_file'], same(a));
      expect(list.tracks.single['username'], 'queued');

      list.setViewMode(SearchViewMode.albums);
      expect(list.counts, (shown: 2, total: 2));
      final album = list.albums.first;
      expect(album['source_count'], 2);
      final folders = ranked.rows(
        'tone',
        list.refine,
        view: 'folders',
        tier: 'cd',
      )!;
      final wireFolder = (folders['rows']! as List).first as Map;
      expect(wireFolder['id'], album['id']);
      expect(wireFolder['source_count'], 2);
      expect(() => jsonEncode(folders), returnsNormally);
      final alternate = (wireFolder['sources'] as List)[1] as Map;
      expect(
        (alternate['files'] as List).single['file']['filename'],
        a.filename,
      );
      list.expand(ResultList.nodeId(album));
      expect(list.visibleRows()[1].item['slsk_file'], same(b));
      list.chooseSource(album, 1);
      expect(list.visibleRows()[1].item['slsk_file'], same(a));
      expect(
        list.soulseekFolderFiles(list.albums.first).single['slsk_file'],
        same(a),
      );
    },
  );

  test('online rows: view, refine, and Load more rows left out', () {
    final ranked = RankedSearches()
      ..putOnline('q', 'deezer', [
        {'media_type': 'track', 'id': '1', 'ui_title': 'b', 'year': '2001'},
        {'media_type': 'track', 'id': '2', 'ui_title': 'a', 'year': '1999'},
        {'media_type': 'album', 'id': '3', 'ui_title': 'c'},
        {'media_type': 'load_more_artist', 'id': 'm'},
      ]);
    final t = ranked.rows(
      'q',
      const SearchRefine(sort: SearchSort.oldest),
      view: 'track',
    )!;
    expect([for (final r in t['rows']! as List) (r as Map)['id']], ['2', '1']);
    expect(ranked.rows('q', SearchRefine.none)!['total'], 3);
  });

  test('keeps the last searches only', () {
    final ranked = RankedSearches(keep: 2)
      ..putOnline('1', 'qobuz', const [])
      ..putOnline('2', 'qobuz', const [])
      ..putOnline('3', 'qobuz', const []);
    expect(ranked.has('1'), isFalse);
    expect(ranked.has('3'), isTrue);
    expect(ranked.rows('1', SearchRefine.none), isNull);
  });

  test('the wire refine carries the one-off text', () {
    final r = refineFromWire({
      'sort': 'size',
      'text': 'abc',
      'min_bitrate': 256,
    }, source: 'soulseek');
    expect(r.sort, SearchSort.size);
    expect(r.text, 'abc');
    expect(r.minBitrate, 256);
    expect(refineFromWire(null, source: 'qobuz').isDefault, isTrue);
  });

  test('the next online page joins its search, skipping repeats', () {
    final ranked = RankedSearches()
      ..putOnline('q', 'qobuz', [
        {'media_type': 'track', 'id': '1'},
      ]);
    expect(
      ranked.appendOnline('q', [
        {'media_type': 'track', 'id': '1'},
        {'media_type': 'track', 'id': '2'},
        {'media_type': 'album', 'id': '1'},
      ]),
      2,
    );
    expect(ranked.rows('q', SearchRefine.none)!['total'], 3);
    expect(ranked.appendOnline('gone', const []), -1);
  });
}
