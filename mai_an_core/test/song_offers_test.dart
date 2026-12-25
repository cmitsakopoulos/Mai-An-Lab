// What the matcher isn't sure of (5.3): kept and shown with who says so, and
// used, or left blank for good, only when a person says so; and what a page
// can follow while songs are looked up.
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

/// Knows every song, with its own genre, year and album.
class _Says implements SongSource {
  _Says(this.name, this.witness, {this.genre, this.year, this.album});
  @override
  final String name;
  @override
  final Witness witness;
  final String? genre, year, album;
  var away = false;
  final asked = <String>[];
  @override
  Future<List<Candidate>> find(SongQuery q) async {
    asked.add(q.title);
    if (away) throw const SourceUnavailable('away');
    if (q.title == 'Nobody knows') return const [];
    return [
      Candidate(
        source: name,
        witness: witness,
        id: '$name-${q.id}',
        title: q.title,
        artist: q.artist,
        album: album ?? q.album,
        seconds: q.seconds,
        genres: [?genre],
        albumDate: year,
        firstDate: year,
      ),
    ];
  }

  @override
  Future<Candidate> complete(Candidate c, SongQuery q) async => c;
  @override
  void close() {}
}

void main() {
  late Dev a;
  late int id;
  late String uid;
  late List<SongSource> sources;
  setUp(() {
    a = Dev('a', seed: 1);
    id = a.addSong('/m/x.flac', {
      'title': 'X Song',
      'artist': 'Ann',
      'album': 'Days',
    });
    uid = '${a.cat.song(id)!['uid']}';
    sources = [
      _Says('deezer', Witness.label, genre: 'Pop', year: '1997'),
      _Says('musicbrainz', Witness.community, genre: 'rock', year: '1997'),
    ];
  });
  tearDown(() => a.close());

  FactFiller filler({void Function(FactFiller f)? onLive}) {
    late final FactFiller f;
    f = FactFiller(
      next: (n) async => songsToFill(a.db, art: false, limit: n),
      apply: (p) async => applyFill(a.cat, p),
      matcher: () => SongMatcher(first: sources),
      allowed: () async => true,
      onLive: () => onLive?.call(f),
    );
    addTearDown(f.close);
    return f;
  }

  Object? fact(String f) => a.cat.song(id)![f];

  test('what sources disagree on stays blank, and is offered', () async {
    await filler().run();
    expect((fact('year'), fact('genre')), ('1997', null));
    final o = factOffers(a.db).single;
    expect((o['uid'], o['title'], o['verdict']), (uid, 'X Song', 'sure'));
    expect(o['fields'], {
      'genre': [
        {
          'value': 'Pop',
          'from': ['deezer'],
        },
        {
          'value': 'rock',
          'from': ['musicbrainz'],
        },
      ],
    });
    expect(fillCounts(a.db)['unsure'], 1);
  });

  test('used, it is found and picked: one Undo, not Undo all', () async {
    await filler().run();
    expect(takeOffer(a.cat, uid, 'genre', 'Jazz'), isFalse, reason: 'nobody');
    expect(takeOffer(a.cat, uid, 'isrc', 'Pop'), isFalse);
    expect(takeOffer(a.cat, uid, 'genre', 'rock'), isTrue);
    expect(fact('genre'), 'rock');
    expect(factOffers(a.db), isEmpty);
    expect(
      Catalogue.leavesTag(a.cat.song(id)!, 'genre'),
      isTrue,
      reason: 'found online: no music file gets it',
    );
    final r = recentFills(a.db).single;
    expect(r['picked'], isTrue);
    expect((r['fields'] as Map)['genre'], 'rock');
    undoFills(a.cat);
    expect((fact('year'), fact('genre')), (null, 'rock'));
    undoFills(a.cat, uid: uid);
    expect(fact('genre'), isNull);
    expect(factOffers(a.db), isEmpty, reason: 'undone stays empty');
  });

  test('left blank, it isn\'t offered or filled in again', () async {
    await filler().run();
    expect(leaveOffer(a.db, uid, 'genre'), isTrue);
    expect(leaveOffer(a.db, 'nobody', 'genre'), isFalse);
    expect(factOffers(a.db), isEmpty);
    // Asked again much later, now that they agree.
    sources = [
      _Says('deezer', Witness.label, genre: 'Rock', year: '1997'),
      _Says('musicbrainz', Witness.community, genre: 'rock', year: '1997'),
    ];
    a.db.execute('UPDATE song_lookups SET at = 0');
    await filler().run();
    expect(songsLooked(a.db), 1);
    expect(fact('genre'), isNull);
    expect(factOffers(a.db), isEmpty);
  });

  test('only one source knows it: offered, not filled', () async {
    sources = [_Says('deezer', Witness.label, genre: 'Pop', year: '1997')];
    await filler().run();
    expect((fact('year'), fact('genre')), (null, null));
    final o = factOffers(a.db).single;
    expect(o['verdict'], 'oneWitness');
    expect((o['fields'] as Map).keys, {'genre', 'year'});
  });

  test('a shop\'s year of another album is not offered', () async {
    sources = [_Says('deezer', Witness.label, year: '2011', album: 'Best of')];
    await filler().run();
    expect(factOffers(a.db), isEmpty);
  });

  test('a song that changed, or was filled in by hand, goes', () async {
    await filler().run();
    a.cat.editSong(id, {'genre': 'Soul'}, author: 'mac');
    expect(factOffers(a.db), isEmpty);
    a.cat.editSong(id, {'genre': 'Pop', 'title': 'Y Song'}, author: 'mac');
    expect(factOffers(a.db), isEmpty);
  });

  test('looked up before offers were kept: once more, for them', () async {
    await filler().run();
    a.db.execute('UPDATE song_lookups SET offers = NULL');
    expect(songsToFill(a.db, art: false), hasLength(1));
    await filler().run();
    expect(songsToFill(a.db, art: false), isEmpty);
    expect(factOffers(a.db), hasLength(1));
  });

  test('an older table gets its new columns', () {
    final b = Dev('b', seed: 2);
    addTearDown(b.close);
    b.db.execute('DROP TABLE IF EXISTS song_lookups');
    b.db.execute(
      'CREATE TABLE song_lookups (uid TEXT PRIMARY KEY, key TEXT NOT NULL, '
      'verdict TEXT NOT NULL, at REAL NOT NULL) WITHOUT ROWID',
    );
    b.db.execute("INSERT INTO song_lookups VALUES ('u', '', 'sure', 1)");
    expect(songsLooked(b.db), 1);
    expect(factOffers(b.db), isEmpty);
  });

  test('a page can follow each source, and what came of a song', () async {
    a.addSong('/m/n.flac', {
      'title': 'Nobody knows',
      'artist': 'Ann',
      'album': 'Nights',
    });
    final steps = <String>{};
    final f = filler(
      onLive: (f) {
        for (final l in f.looking) {
          for (final e in l.steps.entries) {
            steps.add('${l.song.title}: ${e.key} ${e.value}');
          }
        }
      },
    );
    await f.run();
    expect(
      steps,
      containsAll([
        'X Song: deezer asking',
        'X Song: deezer found',
        'X Song: musicbrainz found',
        'Nobody knows: deezer none',
      ]),
    );
    expect(f.looking, isEmpty);
    final live = f.live();
    expect(live['done'], 2);
    final by = {
      for (final l in (live['last'] as List).cast<Map<String, Object?>>())
        l['title']: l,
    };
    expect(by['X Song']!['result'], 'found');
    expect(by['X Song']!['got'], {'year': '1997'});
    expect(by['X Song']!['unsure'], ['genre']);
    expect(by['Nobody knows']!['result'], 'unknown');
  });

  test('a source that is away is said, and nothing is offered yet', () async {
    (sources.last as _Says).away = true;
    final f = filler();
    await f.run();
    final l = f.last.single;
    expect((l.result, l.steps['musicbrainz']), ('later', 'away'));
    expect(factOffers(a.db), isEmpty);
  });
}
