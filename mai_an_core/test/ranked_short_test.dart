import 'dart:convert';

import 'package:mai_an_core/search_refine.dart';
import 'package:mai_an_core/soulseek.dart';
import 'package:test/test.dart';

void main() {
  const folder = r'@@abc\Music\Some Artist\1975 - A Fairly Long Album Name';
  SoulseekFile song(String album, int n, {String ext = 'flac'}) => SoulseekFile(
    filename: '$folder $album\\${'$n'.padLeft(2, '0')} - $album Song number $n.$ext',
    size: 30000000 + album.hashCode % 9000000 + n,
    bitDepth: ext == 'flac' ? 16 : null,
    sampleRate: 44100,
    lengthSeconds: 200 + n,
  );
  SoulseekResponse from(String user, List<SoulseekFile> files) =>
      SoulseekResponse(
        username: user,
        files: files,
        hasFreeUploadSlot: true,
        uploadSpeed: 1000,
        queueLength: 0,
      );

  test('a common search stays small, and says how much there is', () {
    final ranked = RankedSearches();
    final set = ranked.putSoulseek('s');
    for (var p = 0; p < 60; p++) {
      set.add(
        from('person$p', [
          for (var a = 0; a < 10; a++)
            for (var n = 1; n < 13; n++) song('$p-$a', n),
        ]),
      );
    }
    for (final view in ['folders', 'files']) {
      final all = ranked.rows('s', SearchRefine.none, view: view)!;
      final few = ranked.rows('s', SearchRefine.none, view: view, most: 200)!;
      expect(few['shown'], all['shown']);
      expect(few['total'], all['total']);
      expect((few['rows']! as List), hasLength(200));
      expect(
        [for (final r in few['rows']! as List) r['id']],
        [for (final r in (all['rows']! as List).take(200)) r['id']],
      );
      expect(jsonEncode(few).length, lessThan(1500000), reason: view);
    }
  });

  test('a short folder has every song of every source, under its filters', () {
    final ranked = RankedSearches();
    final set = ranked.putSoulseek('s');
    final files = [song('x', 1), song('x', 2), song('x', 3, ext: 'mp3')];
    set
      ..add(from('ann', files))
      ..add(from('ben', files));
    List<String> names(Map<Object?, Object?> from, String key) => [
      for (final f in from[key]! as List) '${f['filename']}',
    ];
    for (final refine in [
      SearchRefine.none,
      const SearchRefine(losslessOnly: true),
    ]) {
      final full =
          (ranked.rows('s', refine, view: 'folders')!['rows']! as List).single
              as Map;
      final short =
          (ranked.rows('s', refine, view: 'folders', most: 9)!['rows']! as List)
                  .single
              as Map;
      expect(names(short, 'songs'), names(full, 'files'));
      expect(short.containsKey('files'), isFalse);
      final fullSources = full['sources'] as List;
      final shortSources = short['sources'] as List;
      expect(shortSources, hasLength(2));
      for (final (i, s) in shortSources.indexed) {
        if (s['username'] == short['username']) {
          expect((s as Map).containsKey('songs'), isFalse);
        } else {
          expect(
            names(s as Map, 'songs'),
            names(fullSources[i] as Map, 'files'),
          );
        }
      }
    }
    expect(mostFromWire(null), isNull);
    expect(mostFromWire(0), 1);
  });
}
