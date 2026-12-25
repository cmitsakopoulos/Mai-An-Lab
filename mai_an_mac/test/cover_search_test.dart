// The covers offered in the tag editor, and lyrics, against a fake MusicBrainz
// and LRCLIB.
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/cover_search.dart';
import '../src/lyrics_service.dart';

final _releases = {
  'releases': [
    {
      'id': 'r1',
      'title': 'Mezzanine',
      'date': '1998-04-20',
      'artist-credit': [
        {'name': 'Massive Attack'},
      ],
      'release-group': {'id': 'g1', 'primary-type': 'Album'},
    },
    // The same album again, and one the archive has no front of.
    {
      'id': 'r2',
      'title': 'Mezzanine',
      'release-group': {'id': 'g1', 'primary-type': 'Album'},
    },
    {
      'id': 'r3',
      'title': 'Mezzanine',
      'release-group': {'id': 'g3'},
      'cover-art-archive': {'front': false},
    },
  ],
};

void main() {
  late HttpServer fake;
  late List<(DateTime, HttpRequest)> seen;
  late Catalogue cat;
  late CoverSearch look;
  var busy = false;

  int song(Map<String, Object?> f) {
    cat.db.execute(
      'INSERT INTO songs (uid, title, artist, album, duration, lyrics, '
      'created, updated) VALUES (?, ?, ?, ?, ?, ?, 0, 0)',
      [
        'u${cat.db.select('SELECT COUNT(*) AS n FROM songs').first['n']}',
        f['title'],
        f['artist'],
        f['album'],
        f['duration'],
        f['lyrics'],
      ],
    );
    return cat.db.lastInsertRowId;
  }

  setUp(() async {
    seen = [];
    busy = false;
    fake = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    fake.listen((r) async {
      seen.add((DateTime.now(), r));
      final p = r.uri.path;
      Object? body;
      var code = 200;
      if (busy) {
        code = 503;
      } else if (p == '/ws/2/release') {
        body = _releases;
      } else if (p == '/api/get') {
        final q = r.uri.queryParameters;
        if (q['track_name'] == 'Teardrop' && q['album_name'] == 'Mezzanine') {
          body = {
            'id': 7,
            'plainLyrics': 'Love, love is a verb\nLove is a doing word',
            'syncedLyrics': '[00:01.00] Love, love is a verb',
          };
        } else {
          code = 404;
        }
      } else if (p == '/api/search') {
        body = [
          {
            'id': 8,
            'trackName': 'Angel',
            'artistName': 'Massive Attack',
            'duration': 380,
            'plainLyrics': 'You are my angel',
          },
        ];
      } else {
        code = 404;
      }
      r.response.statusCode = code;
      if (body != null) r.response.write(jsonEncode(body));
      await r.response.close();
    });
    cat = Catalogue(sqlite3.openInMemory());
    look = CoverSearch(
      version: '9.9',
      base: 'http://127.0.0.1:${fake.port}/ws/2',
      gap: const Duration(milliseconds: 300),
    );
  });
  tearDown(() async {
    look.close();
    await fake.close(force: true);
  });

  test(
    'covers: each album once, only with a front, one ask a second',
    () async {
      final got = await look.options(
        album: 'Mezzanine',
        artist: 'Massive Attack',
      );
      expect(got.map((o) => o['id']), ['r1']);
      expect(got.single['year'], '1998');
      expect(got.single['artist'], 'Massive Attack');
      final r = seen.single.$2;
      expect(r.headers.value('user-agent'), 'MaiAnCompanion/9.9');
      expect(r.uri.queryParameters['query'], contains('artist:'));
      await look.options(album: 'Mezzanine');
      expect(
        seen[1].$1.difference(seen[0].$1).inMilliseconds,
        greaterThanOrEqualTo(250),
      );
    },
  );

  test('covers: a busy server says so; other hosts are not fetched', () async {
    busy = true;
    await expectLater(
      look.options(album: 'Mezzanine'),
      throwsA(isA<CoverSearchError>()),
    );
    expect(await look.image('https://example.org/x.jpg'), isNull);
    expect(await look.image('http://coverartarchive.org/x.jpg'), isNull);
  });

  test(
    'lyrics: the exact match first, then a search; kept in the catalogue',
    () async {
      final base = 'http://127.0.0.1:${fake.port}/api';
      final svc = LyricsService(
        cat,
        version: '9.9',
        lib: LrcLib(userAgent: 'test', base: base),
      );
      addTearDown(svc.close);
      final a = song({
        'title': 'Teardrop',
        'artist': 'Massive Attack',
        'album': 'Mezzanine',
        'duration': 330.0,
      });
      final r = (await svc.forSong(a))!;
      expect(r.synced, isTrue);
      expect(r.lines.single.text, 'Love, love is a verb');
      expect(storedLyrics(cat.db, a)!.source, 'lrclib');
      expect(cat.song(a)!['lyrics'], isNull, reason: 'the song is untouched');

      final b = song({
        'title': 'Angel',
        'artist': 'Massive Attack',
        'duration': 379.0,
      });
      expect((await svc.forSong(b))!.text, 'You are my angel');

      final c = song({'title': 'Unknown', 'artist': 'Nobody'});
      expect((await svc.forSong(c))!.status, 'missing');
      expect(svc.set(c, '').source, 'manual');
      expect(songsWantingLyrics(cat.db), isEmpty);
    },
  );
}
