import 'dart:io';

import 'package:test/test.dart';

import '../src/home.dart';
import '../src/library_link.dart';
import 'seed_library.dart';

/// Listening stats (3.3 step 1c/1d), from the plays in the catalogue.
void main() {
  late Directory tmp;
  late LibraryLink lib;
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('maian_stats_');
    final home = MaiAnHome('${tmp.path}/home');
    seedPhone(home, {
      'tracks': [
        {
          'p': '/m/a.flac',
          't': 'Alpha',
          'a': 'Ana',
          'al': 'One',
          'd': 200,
          'f': 'flac',
          'g': 'Jazz; Soul',
          'br': 900,
          'ad': now - 86400,
        },
        {
          'p': '/m/b.mp3',
          't': 'Beta',
          'a': 'Ben',
          'al': 'Two',
          'd': 100,
          'f': 'mp3',
          'br': 320,
          'ad': now - 86400 * 40,
        },
      ],
      'playlists': [],
      'plays': [
        {'id': 1, 'p': '/m/a.flac', 'at': now - 3600, 'e': 'completed'},
        {
          'id': 2,
          'p': '/m/a.flac',
          'at': now - 7200,
          'e': 'completed',
          's': 150,
        },
        {
          'id': 3,
          'p': '/m/b.mp3',
          'at': now - 600,
          'e': 'skipped_early',
          's': 20,
        },
        {'id': 4, 'p': '/m/b.mp3', 'at': now - 86400 * 20, 'e': 'completed'},
      ],
    });
    lib = LibraryLink(home);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('a week: time, listens, skips, tops', () {
    final s = lib.stats(days: 7);
    expect(s['plays'], 3);
    expect(s['listens'], 2);
    expect(s['skips'], 1);
    // 200 (length, no seconds) + 150 + 20 (the skip's own seconds).
    expect(s['seconds'], 370);
    final artists = s['topArtists'] as List;
    expect((artists.first as Map)['name'], 'Ana');
    expect((artists.first as Map)['n'], 2);
    final genres = [for (final g in s['topGenres'] as List) (g as Map)['name']];
    expect(genres, containsAll(['Jazz', 'Soul']));
    expect((s['topAlbums'] as List).first, containsPair('p', '/m/a.flac'));
    expect((s['hours'] as List).fold<int>(0, (a, b) => a + (b as int)), 2);
    expect(s['tracksPlayed'], 2);
    expect(s['artistsPlayed'], 2);
  });

  test('the period before, for comparison', () {
    // 30 days: the 20-day-old play is in; nothing in the 30 before.
    expect(lib.stats(days: 30)['prev'], {'seconds': 0, 'listens': 0});
    // 14 days: the 20-day-old completed play (100 s, its length) is before.
    expect(lib.stats(days: 14)['prev'], {'seconds': 100, 'listens': 1});
    expect(lib.stats(days: 0)['prev'], isNull);
    expect(lib.stats(days: 0)['first'], now - 86400 * 20);
  });

  test('all time, and the library make-up', () {
    final s = lib.stats(days: 0);
    expect(s['listens'], 3);
    final l = s['library'] as Map;
    expect(l['lossless'], 1);
    expect(l['formats'], {'flac': 1, 'mp3': 1});
    expect(l['bitrates'], {'lossless': 1, '256+': 1});
    expect((l['added'] as List).length, inInclusiveRange(1, 2));
  });
}
