// What is known about artists (5.3): found through a proven song, kept in
// `artists` and nowhere else, a person's word first, and taken back for good.
// And what goes with it: which songs go first, and what a stop drops.
import 'dart:async';
import 'dart:convert';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

const _mbid = 'aaaaaaaa-2222-3333-4444-555555555555';

/// Answers for one song by Ann as the services do.
Object? _answer(Uri u) => switch ('${u.host}${u.path}') {
  'api.deezer.com/search' => {
    'data': [
      {
        'id': 2,
        'title': 'X',
        'duration': 200,
        'isrc': 'USABC1200001',
        'track_position': 4,
        'artist': {'name': 'Ann'},
        'album': {'id': 9, 'title': 'Days'},
      },
    ],
  },
  'api.deezer.com/album/9' => {
    'id': 9,
    'genres': {
      'data': [
        {'name': 'Pop'},
        {'name': 'Rap/Hip Hop'},
      ],
    },
  },
  'musicbrainz.org/ws/2/recording' => {
    'recordings': [
      {
        'id': 'r',
        'title': 'X',
        'length': 200000,
        'artist-credit': [
          {
            'name': 'Ann',
            'artist': {'id': _mbid},
          },
        ],
        'releases': [
          {
            'title': 'Days',
            'date': '2012',
            'release-group': {'id': 'g'},
          },
        ],
      },
    ],
  },
  'musicbrainz.org/ws/2/release-group/g' => {
    'genres': [
      {'name': 'boom bap', 'count': 1},
      {'name': 'alternative hip hop', 'count': 4},
    ],
  },
  'musicbrainz.org/ws/2/artist/$_mbid' => {
    'id': _mbid,
    'country': 'GR',
    'area': {'name': 'Greece'},
    'genres': [
      {'name': 'rock', 'count': 1},
      {'name': 'hip hop', 'count': 9},
    ],
  },
  _ => null,
};

void main() {
  late Dev a, b;
  setUp(() {
    a = Dev('a', seed: 1);
    b = Dev('b', seed: 2);
  });
  tearDown(() {
    a.close();
    b.close();
  });

  int add(String title, {String artist = 'Ann', Map<String, Object?>? more}) {
    final id = a.addSong('/m/$artist $title.flac', {
      'title': title,
      'artist': artist,
      'album': 'Days',
      ...?more,
    });
    a.db.execute('UPDATE songs SET duration = 200 WHERE id = ?', [id]);
    return id;
  }

  Row ann(Dev d) =>
      d.db.select("SELECT * FROM artists WHERE name = 'Ann'").first;
  String uid() => ann(a)['uid'] as String;
  const facts = ArtistFacts(
    id: _mbid,
    country: 'GR',
    area: 'Greece',
    genres: [(name: 'hip hop', count: 9)],
  );

  test('a shop’s genre counts when people say so too', () {
    expect(genreAgrees('Rap/Hip Hop', ['alternative hip-hop']), isTrue);
    expect(genreAgrees('Electro', ['electronic']), isTrue);
    expect(genreAgrees('R&B', ['contemporary R&B']), isTrue);
    expect(genreAgrees('Films/Games', ['soundtrack']), isTrue);
    expect(genreAgrees('Pop', ['popular music', 'hip hop']), isFalse);
    expect(genreAgrees('Rock', const []), isFalse);
  });

  test(
    'one pass brings the song’s genre and the artist, by the song',
    () async {
      add('X');
      final asked = <String>[];
      final f = FactFiller(
        next: (n) async => songsToFill(a.db, limit: n),
        apply: (p) async => applyFill(a.cat, p),
        matcher: () => SongMatcher(
          first: [
            for (final s in <SongSource Function(WebFetch)>[
              (w) => DeezerSource(userAgent: 't', fetch: w, gap: Duration.zero),
              (w) => MusicBrainzSource(
                userAgent: 't',
                fetch: w,
                gap: Duration.zero,
              ),
            ])
              s((u, _) async {
                asked.add(u.path);
                final r = _answer(u);
                return (status: r == null ? 404 : 200, body: jsonEncode(r));
              }),
          ],
        ),
        allowed: () async => true,
      );
      addTearDown(f.close);
      await f.run();
      expect(a.cat.song(1)!['genre'], 'Rap/Hip Hop');
      expect((ann(a)['country'], ann(a)['area']), ('GR', 'Greece'));
      expect(ann(a)['mbid'], _mbid);
      expect(ann(a)['found'], 'mbid,country,area,genres');
      expect(foundArtists(a.db).single, {
        'uid': uid(),
        'artist': 'Ann',
        'genres': ['hip hop', 'rock'],
        'country': 'GR',
      });
      expect(asked.where((p) => p.contains('/artist/')), hasLength(1));
      expect(songsToFill(a.db).where((q) => q.factsFor != null), isEmpty);
      settle([a, b]);
      expect(ann(b)['genres'], ann(a)['genres']);
      expect(ann(b)['found'], ann(a)['found']);
    },
  );

  test('what a person said stays, and only the rest is filled', () {
    add('X');
    expect(setArtist(a.db, 'ann', genres: ['Rebetiko'], country: ''), isTrue);
    expect(ann(a)['found'], isNull);
    expect(fillArtist(a.db, uid(), facts), isTrue);
    expect(ann(a)['genres'], contains('Rebetiko'));
    expect((ann(a)['country'], ann(a)['found']), ('GR', 'mbid,country,area'));
    // Only the genres were said again: the country is still a found one.
    setArtist(a.db, 'Ann', genres: ['Rebetiko', 'Laiko']);
    expect((ann(a)['country'], ann(a)['found']), ('GR', 'mbid,country,area'));
    // Said by hand now, so an undo leaves it.
    setArtist(a.db, 'Ann', country: 'gr');
    expect(ann(a)['genres'], contains('Laiko'));
    undoFills(a.cat);
    expect((ann(a)['country'], ann(a)['area']), ('GR', null));
    expect(setArtist(a.db, 'Nobody', genres: ['Pop']), isFalse);
  });

  test('undone, or emptied by hand, it stays empty everywhere', () {
    add('X');
    fillArtist(a.db, uid(), facts);
    settle([a, b]);
    expect(undoFills(b.cat, uid: uid()), 1);
    settle([a, b]);
    for (final d in [a, b]) {
      expect((ann(d)['genres'], ann(d)['country']), (null, null));
      expect(ann(d)['found'], isNull);
      expect(fillArtist(d.db, uid(), facts), isFalse);
      expect(songsToFill(d.db).where((q) => q.factsFor != null), isEmpty);
    }
  });

  test('an artist nobody knows is left alone after a few songs', () {
    for (var i = 0; i < 6; i++) {
      add('S$i');
    }
    var asked = 0;
    while (true) {
      final q = songsToFill(a.db).where((q) => q.factsFor != null).firstOrNull;
      if (q == null || asked > 9) break;
      asked++;
      applyFill(
        a.cat,
        FillPlan(
          id: q.id,
          key: lookupKey(q),
          verdict: Verdict.unknown,
          artist: ArtistAnswer(q.factsFor!, null),
        ),
      );
    }
    // Their songs are wanted for other gaps still; the artist is not.
    final wants = artWants(a.db);
    expect(wants.values.where((w) => w.facts != null), isEmpty);
    expect(asked, lessThan(9));
  });

  test('songs that only lack an id go last', () {
    final id = {'year': '2001', 'genre': 'Pop', 'track_no': 1};
    add('Gap');
    add('Whole', more: id);
    add('Whole 2', more: id);
    expect(
      [for (final q in songsToFill(a.db, art: false)) q.title],
      ['Gap', 'Whole 2', 'Whole'],
    );
    expect(songsToFill(a.db, art: false, limit: 1).single.title, 'Gap');
  });

  test('ids are counted apart from what people see', () {
    for (final (i, f) in [
      {'isrc': 'USABC1200001'},
      {'isrc': 'USABC1200002', 'year': '2001'},
    ].indexed) {
      final q = songsToMatch(a.db, all: true, id: add('S$i', artist: 'B$i'));
      applyFill(
        a.cat,
        FillPlan(
          id: q.single.id,
          key: lookupKey(q.single),
          verdict: Verdict.sure,
          fills: f,
        ),
      );
    }
    final n = fillCounts(a.db);
    expect((n['filled'], n['ids']), (1, 1));
  });

  test('covers left to another device are counted, with its name', () {
    add('X');
    sayWhoIAm(
      a.cat,
      uid: a.uid,
      name: 'Pocket',
      kind: 'phone',
      role: DeviceRole.phone,
    );
    settle([a, b]);
    songsToFill(b.db);
    final n = fillCounts(b.db);
    expect(n['left'], 1);
    expect(n['leftTo'], ['Pocket']);
    // Its owner opened the app there: it read its files, and has none.
    for (final c in coversToCheck(a.db)) {
      keepFileCover(a.cat, c, null);
    }
    allCoversChecked(a.db);
    sayWhoIAm(
      a.cat,
      uid: a.uid,
      name: 'Pocket',
      kind: 'phone',
      role: DeviceRole.phone,
    );
    settle([a, b]);
    expect(fillCounts(b.db)['left'], 0);
  });

  test('switched off, answers on their way change nothing', () async {
    for (var i = 0; i < 5; i++) {
      add('S$i');
    }
    final gate = Completer<void>(), asked = Completer<void>();
    var on = true;
    final f = FactFiller(
      next: (n) async => songsToFill(a.db, limit: n),
      apply: (p) async => applyFill(a.cat, p),
      matcher: () => SongMatcher(
        first: [
          DeezerSource(
            userAgent: 't',
            gap: Duration.zero,
            fetch: (u, _) async {
              if (!asked.isCompleted) asked.complete();
              await gate.future;
              return (status: 200, body: jsonEncode(_answer(u) ?? {}));
            },
          ),
        ],
      ),
      allowed: () async => on,
    );
    addTearDown(f.close);
    final run = f.run();
    await asked.future;
    on = false;
    f.stop();
    gate.complete();
    await run;
    expect((f.state, f.done), ('idle', 0));
    expect(songsLooked(a.db), 0);
  });
}
