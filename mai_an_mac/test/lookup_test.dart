// Look things up (4.1, step 3.3) against a fake MusicBrainz and LRCLIB:
// choosing the recording, the facts beside the song's values, the
// one-a-second pace, lyrics, and using the picked facts (an edit on this
// Mac's song, suggestions on the phone's).
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/lookup.dart';

const _rid = '11111111-2222-3333-4444-555555555555';

final _search = {
  'recordings': [
    // Same length, out earlier, but a live take.
    {
      'id': 'live2',
      'score': 100,
      'title': 'Teardrop',
      'length': 330500,
      'first-release-date': '1997-01-01',
      'disambiguation': 'live, 1997: Somewhere',
      'artist-credit': [
        {'name': 'Massive Attack'},
      ],
    },
    // Same name, wrong length: a live take.
    {
      'id': 'live',
      'score': 100,
      'title': 'Teardrop',
      'length': 400000,
      'artist-credit': [
        {'name': 'Massive Attack'},
      ],
    },
    {
      'id': _rid,
      'score': 100,
      'title': 'Teardrop',
      'length': 330000,
      'first-release-date': '1998-04-27',
      'artist-credit': [
        {'name': 'Massive Attack'},
      ],
    },
    {
      'id': 'cover',
      'score': 92,
      'title': 'Teardrop',
      'length': 331000,
      'artist-credit': [
        {'name': 'Someone Else'},
      ],
    },
  ],
};

final _recording = {
  'id': _rid,
  'title': 'Teardrop',
  'length': 330000,
  'first-release-date': '1998-04-27',
  'artist-credit': [
    {'name': 'Massive Attack', 'joinphrase': ''},
  ],
  'isrcs': ['GBAAA9800123'],
  'genres': [
    {'name': 'downtempo', 'count': 2},
    {'name': 'trip hop', 'count': 9},
  ],
  'releases': [
    {
      'title': 'Teardrop',
      'status': 'Official',
      'date': '1998-04-27',
      'release-group': {'primary-type': 'Single', 'secondary-types': []},
    },
    {
      'title': 'Mezzanine',
      'status': 'Official',
      'date': '1998-04-20',
      'release-group': {'primary-type': 'Album', 'secondary-types': []},
      'media': [
        {
          'position': 1,
          'tracks': [
            {'position': 3, 'number': '3'},
          ],
        },
      ],
    },
    {
      'title': 'Collected',
      'status': 'Official',
      'date': '2006-03-27',
      'release-group': {
        'primary-type': 'Album',
        'secondary-types': ['Compilation'],
      },
    },
  ],
};

void main() {
  late HttpServer fake;
  late List<(DateTime, HttpRequest)> seen;
  late Catalogue cat;
  late Lookups look;
  var busy = false;

  int song(Map<String, Object?> f, {String? owner}) {
    cat.db.execute(
      'INSERT INTO songs (uid, title, artist, album, duration, lyrics, owner, '
      'created, updated) VALUES (?, ?, ?, ?, ?, ?, ?, 0, 0)',
      [
        'u${cat.db.select('SELECT COUNT(*) AS n FROM songs').first['n']}',
        f['title'],
        f['artist'],
        f['album'],
        f['duration'],
        f['lyrics'],
        owner,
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
      } else if (p == '/ws/2/recording') {
        body = _search;
      } else if (p.startsWith('/ws/2/recording/')) {
        body = {..._recording, 'id': p.split('/').last};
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
    final base = 'http://127.0.0.1:${fake.port}';
    cat = Catalogue(sqlite3.openInMemory());
    look = Lookups(
      cat,
      version: '9.9',
      mbBase: '$base/ws/2',
      lrcBase: '$base/api',
      gap: const Duration(milliseconds: 300),
    );
  });
  tearDown(() async {
    look.close();
    await fake.close(force: true);
  });

  test('finds the recording that fits, and lists what it adds', () async {
    final id = song({
      'title': 'Teardrop',
      'artist': 'massive attack',
      'duration': 331.0,
    });
    final r = await look.musicbrainz(id);
    final m = r['match']! as Map;
    expect(m['id'], _rid, reason: 'not the live take, not the cover');
    expect(m['year'], '1998');
    expect(m['score'], 100);
    expect((r['others']! as List).map((o) => (o as Map)['id']), ['live2']);
    final facts = {
      for (final f in (r['facts']! as List).cast<Map>()) f['field']: f,
    };
    // The artist differs only in case: not worth a change.
    expect(facts.keys, isNot(contains('artist')));
    expect(facts['mb_recording']!['value'], _rid);
    expect(facts['isrc']!['value'], 'GBAAA9800123');
    expect(facts['year']!['value'], '1998');
    expect(facts['genre']!['value'], 'Trip Hop');
    // No album yet: the earliest official album, not the single or the
    // compilation.
    expect(facts['album']!['value'], 'Mezzanine');
    expect(facts['track_no']!['value'], 3);
    expect(facts.values.every((f) => f['pick'] == true), isTrue);

    final ua = seen.first.$2.headers.value('user-agent');
    expect(ua, 'MaiAnCompanion/9.9');
    expect(seen.first.$2.uri.queryParameters['query'], contains('artist:'));
    // One a second (here, the test's gap).
    expect(
      seen[1].$1.difference(seen[0].$1).inMilliseconds,
      greaterThanOrEqualTo(250),
    );
  });

  test('a different value already there is shown, not picked', () async {
    cat.db.execute(
      "INSERT INTO songs (uid, title, artist, album, year, mb_recording, created, updated) "
      "VALUES ('x', 'Teardrop', 'Massive Attack', 'Mezzanine', '1999', '$_rid', 0, 0)",
    );
    final id = cat.db.lastInsertRowId;
    final r = await look.musicbrainz(id);
    expect(seen, hasLength(1), reason: 'known recording: no search');
    final facts = {
      for (final f in (r['facts']! as List).cast<Map>()) f['field']: f,
    };
    expect(facts['year']!['pick'], isFalse);
    expect(facts['year']!['current'], '1999');
    expect(facts['track_no']!['pick'], isTrue);
    expect(facts.keys, isNot(contains('mb_recording')));
  });

  test('nothing that fits, and a busy server', () async {
    // A length of 0 is unknown, not a mismatch.
    final z = song({
      'title': 'Teardrop',
      'artist': 'Massive Attack',
      'duration': 0.0,
    });
    final zr = await look.musicbrainz(z);
    expect(zr['match'], isNotNull);
    expect(zr['others'], isNotEmpty, reason: 'without a length, two fit');
    final id = song({'title': 'Teardrop', 'artist': 'Elizabeth Fraser'});
    final r = await look.musicbrainz(id);
    expect(r['match'], isNull);
    expect(r['why'], contains('nothing that fits'));
    busy = true;
    await expectLater(look.musicbrainz(id), throwsA(isA<LookupError>()));
  });

  test('lyrics: the exact match first, then a search', () async {
    final a = song({
      'title': 'Teardrop',
      'artist': 'Massive Attack',
      'album': 'Mezzanine',
      'duration': 330.0,
    });
    final r = await look.lyrics(a);
    expect(r['found'], isTrue);
    expect(r['synced'], isTrue);
    expect((r['facts']! as List).single['value'], startsWith('Love, love'));

    final b = song({
      'title': 'Angel',
      'artist': 'Massive Attack',
      'duration': 379.0,
    });
    expect((await look.lyrics(b))['lyrics'], 'You are my angel');

    final d = song({
      'title': 'Angel',
      'artist': 'Massive Attack',
      'duration': 379.0,
    }, owner: 'pixel');
    final f = ((await look.lyrics(d))['facts']! as List).single as Map;
    expect(f['cant'], isTrue);
    expect(f['pick'], isFalse);

    final c = song({'title': 'Unknown', 'artist': 'Nobody'});
    expect((await look.lyrics(c))['found'], isFalse);
  });

  test('used: an edit on this Mac\'s song, suggestions on the phone\'s', () {
    final mine = song({'title': 'Teardrop', 'artist': 'Massive Attack'});
    final r = look.use(mine, {'year': '1998', 'track_no': 3}, 'musicbrainz');
    expect(r['applied'], isA<int>());
    expect(cat.song(mine)!['year'], '1998');
    expect(cat.history(mine).first['author'], 'musicbrainz');

    final theirs = song({
      'title': 'Angel',
      'artist': 'Massive Attack',
    }, owner: 'pixel');
    // Its tag editor has no lyrics: not offered, and refused.
    expect(
      () => look.use(theirs, {'lyrics': 'You are my angel'}, 'lrclib'),
      throwsA(isA<ArgumentError>()),
    );
    final s = look.use(theirs, {'year': '1998'}, 'musicbrainz');
    expect(s['suggested'], 1);
    expect(cat.song(theirs)!['year'], isNull);
    final open = cat.db.select(
      "SELECT source, field FROM proposals WHERE song_id = ? AND state = 'open'",
      [theirs],
    );
    expect(open.single['source'], 'musicbrainz');
    expect(
      () => look.use(theirs, {'year': '1'}, 'somewhere'),
      throwsA(isA<ArgumentError>()),
    );
  });
}
