import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show Entities;
import 'package:mai_an_core/song_match.dart' show EditKind;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/metadata/metadata_audit.dart';

/// What the library knows of artists: the audit, the reads behind the
/// workbench and the writes, against outputs recorded from the Flet app on
/// the same synthetic library. Until 5.3 the phone kept these facts in a
/// table of its own; the fixture fills that one, so every test here also
/// goes through its move into `artists` (metadata_queries.dart).

final Map<String, Object?> g =
    jsonDecode(File('test/goldens/phase7a.json').readAsStringSync())
        as Map<String, Object?>;

List<Object?> _l(Object? v) => v! as List<Object?>;
Map<String, Object?> _m(Object? v) => v! as Map<String, Object?>;

/// JSON round-trip, so Dart records/sets compare like Python's lists.
Object? _j(Object? v) => jsonDecode(jsonEncode(v));

// ── fixture ─────────────────────────────────────────────────────────────────

Future<LibraryRepository> fixtureRepo(Directory dir, String name) async {
  final path = '${dir.path}/$name.db';
  final fx = _m(g['fixture']);
  final stmts = <(String, List<Object?>)>[
    for (final a in _l(fx['artists']).cast<List<Object?>>())
      ('INSERT INTO artists (id, name) VALUES (?, ?)', a),
    for (final a in _l(fx['albums']).cast<List<Object?>>())
      (
        'INSERT INTO albums (id, artist_id, title, year, genre) '
            'VALUES (?, ?, ?, ?, ?)',
        a,
      ),
    for (final t in _l(fx['tracks']).cast<List<Object?>>())
      (
        'INSERT INTO tracks (id, album_id, title, path, duration, format, '
            'added_date) VALUES (?, ?, ?, ?, ?, ?, ?)',
        [
          t[0],
          t[1],
          t[2],
          '/m/${t[0]}.flac',
          100.0,
          'flac',
          1000.0 + (t[0]! as int),
        ],
      ),
    for (final e in _l(fx['enrichment']).cast<List<Object?>>())
      (
        'INSERT INTO artist_enrichment (artist_name, mbid, country, area, '
            'genres, source, score, status, provenance, fetched_at, attempts) '
            'VALUES (?,?,?,?,?,?,?,?,?,?,?)',
        e,
      ),
    for (final r in _l(fx['dismissed']).cast<List<Object?>>())
      (
        'INSERT INTO metadata_audit_dismissed (artist_name, rule, value) '
            'VALUES (?, ?, ?)',
        r,
      ),
    for (final r in _l(fx['rejections']).cast<List<Object?>>())
      ('INSERT INTO artist_alias_rejections (a, b) VALUES (?, ?)', r),
  ];
  return LibraryRepository.open(path, writable: true, fletSeed: stmts);
}

Future<Map<String, Object?>> dump(LibraryRepository repo) async {
  final out = <String, Object?>{};
  for (final (table, sql) in const [
    (
      'artists',
      'SELECT id, name, album_count, track_count FROM artists ORDER BY id',
    ),
    (
      'albums',
      'SELECT id, artist_id, title, year, genre, genre_bucket, track_count '
          'FROM albums ORDER BY id',
    ),
    ('tracks', 'SELECT id, album_id, artist_tag FROM tracks ORDER BY id'),
    (
      'enrichment',
      'SELECT artist_name, country, genres FROM artist_enrichment '
          'ORDER BY artist_name',
    ),
    (
      'aliases',
      'SELECT l.alias, a.name AS canonical FROM artist_aliases l '
          'JOIN artists a ON a.id = l.artist_id ORDER BY l.alias',
    ),
    ('rejections', 'SELECT a, b FROM artist_alias_rejections ORDER BY a, b'),
    (
      'dismissed',
      'SELECT artist_name, rule, value FROM metadata_audit_dismissed '
          'ORDER BY artist_name, rule',
    ),
  ]) {
    out[table] = await repo.debugSelect(sql);
  }
  for (final r in out['enrichment']! as List<List<Object?>>) {
    if (r[2] case final String genres) r[2] = jsonDecode(genres);
  }
  return out;
}

/// 5.3: the acts that joint names of the fixture came apart into and that have
/// no album of their own. Python knew only the joint names.
const _apart = {'Toquel', 'Λευτέρης', 'Fly Lo'};

/// The library's artists, albums and tracks without their ids and stored
/// counts: since 4.5 those are derived from the songs, so two libraries
/// agree when they hold the same artists, albums and tags, not the same
/// numbers. [artists] and [albums] are the dump's rows.
Map<String, Object?> _byName(
  List<Object?> artists,
  List<Object?> albums,
  List<Object?> tracks, {
  Map<String, String> genreOf = const {},
}) {
  // Artists that differ by case or accents are one artist now.
  final artistName = {
    for (final a in artists.cast<List<Object?>>())
      a[0]: Entities.keyOf('${a[1]}'),
  };
  final albumKey = {
    for (final a in albums.cast<List<Object?>>())
      a[0]: '${artistName[a[1]]} / ${a[2]}',
  };
  String blank(Object? v) => v == null ? '' : '$v';
  return {
    'artists': {
      for (final a in artists.cast<List<Object?>>())
        if (!_apart.contains(a[1])) artistName[a[0]],
    }.toList()..sort((a, b) => '$a'.compareTo('$b')),
    'albums': {
      for (final a in albums.cast<List<Object?>>())
        '${albumKey[a[0]]} | ${blank(a[3])} | ${genreOf[albumKey[a[0]]] ?? blank(a[4])} | ${blank(a[5])}',
    }.toList()..sort(),
    'tracks': [
      for (final t in tracks.cast<List<Object?>>())
        '${albumKey[t[1]]} | ${t[2]}',
    ]..sort(),
  };
}

/// Artists, albums and tracks compare [_byName].
///
/// [albumGenre]: albums that two artists' albums became by a merge; their
/// genre is what most songs say (the earliest on a tie), where Python kept
/// the genre of whichever row it kept. Maps the album's key to that genre
/// in the expected state.
void expectState(
  Map<String, Object?> actual,
  Object? expected, {
  Map<String, String> albumGenre = const {},
}) {
  final e = _m(expected);
  for (final k in actual.keys) {
    if (k == 'artists' || k == 'albums' || k == 'tracks') continue;
    expect(_j(actual[k]), e[k], reason: 'table $k');
  }
  expect(
    _j(
      _byName(
        actual['artists']! as List<Object?>,
        actual['albums']! as List<Object?>,
        actual['tracks']! as List<Object?>,
      ),
    ),
    _j(
      _byName(
        e['artists']! as List<Object?>,
        e['albums']! as List<Object?>,
        e['tracks']! as List<Object?>,
        genreOf: albumGenre,
      ),
    ),
    reason: 'artists, albums and tracks by name',
  );
}

/// A workbench row as recorded: without where its facts came from, which the
/// Flet app told apart in more ways than the library does now.
Object? _row(Map<String, Object?>? item) => item == null
    ? null
    : _j(
        Map.of(item)..removeWhere(
          (k, _) =>
              const {'source', 'status', 'provenance', 'score'}.contains(k),
        ),
      );

String _uid(String artist) => Entities.artistUid(Entities.keyOf(artist));

/// What the Edit of an artist in the Library saves.
Future<bool> byHand(
  LibraryRepository repo,
  String name, {
  String country = '',
  List<String> genres = const [],
}) => repo.applyEdit(EditKind.artist, _uid(name), {
  'country': country,
  'genres': genres,
});

Future<Object?> aliasesOf(LibraryRepository repo, String name) async =>
    (await repo.readEdit(EditKind.artist, uid: _uid(name)))!['aliases'];

void main() {
  late Directory tmp;
  setUpAll(() => tmp = Directory.systemTemp.createTempSync('phase7a_'));
  tearDownAll(() => tmp.deleteSync(recursive: true));

  test('skeleton', () {
    for (final c in _l(g['skeleton']).cast<List<Object?>>()) {
      expect(skeleton(c[0]! as String), c[1], reason: '${c[0]}');
    }
  });

  test('reads, audit and duplicates on the fixture', () async {
    final repo = await fixtureRepo(tmp, 'base');
    final b = _m(g['base']);
    final words = await repo.editWords();
    expect(words.genres.take(3), [
      for (final v in _l(b['vocabulary_3'])) _m(v)['name'],
    ]);
    expect(words.countries.first, 'US');
    expect(words.countries.toSet(), {
      for (final v in _l(b['countries'])) '${_m(v)['code']}'.toUpperCase(),
    });
    // Moose has the songs of "Toquel, Moose" and "Moose x Λευτέρης" too, and
    // those names are nobody now; nor is "Toquel, Fly Lo".
    final gaps = {
      for (final r in await repo.metadataGapArtists(
        limit: 1000,
        everything: true,
      ))
        '${r['artist_name']}': _row(r),
    };
    final had = [
      for (final r in _l(b['gaps_everything']))
        if (!const {
          'Toquel, Moose',
          'Moose x Λευτέρης',
          'Toquel, Fly Lo',
        }.contains(_m(r)['artist_name']))
          r,
    ];
    final moose = {
      'track_count': 3,
      'source_genres': ['Hip-Hop', 'Trap'],
    };
    expect(
      {
        for (final MapEntry(:key, :value) in gaps.entries)
          if (!_apart.contains(key)) key: value,
      },
      {
        for (final r in had)
          _m(r)['artist_name']: {
            ..._m(r),
            if (_m(r)['artist_name'] == 'Moose') ...moose,
          },
      },
    );
    expect(
      {for (final n in _apart) n: _m(gaps[n])['track_count']},
      {'Toquel': 2, 'Λευτέρης': 1, 'Fly Lo': 1},
    );
    final items = _m(b['workbench_items']);
    items['Moose'] = {..._m(items['Moose']), ...moose};
    for (final n in items.keys) {
      expect(_row(await repo.artistWorkbenchItem(n)), items[n], reason: n);
    }
    // With all their songs, more titles say Moose is Greek.
    final flags = _m(_j(await repo.auditFlags()));
    final script = (flags['Moose']! as List).removeLast();
    expect(_m(script)['rule'], 'script');
    expect(flags, b['audit_flags']);
    expect(_j(await repo.duplicateArtists()), b['duplicates']);
    expect(await aliasesOf(repo, 'Haris Alexiou'), b['aliases_none']);
    await repo.close();
  });

  test('album genre normalisation', () async {
    final repo = await fixtureRepo(tmp, 'fix');
    final f = _m(g['fix']);
    final first = await repo.refreshWalkModels();
    // The albums of joint names go by whom they are by first.
    expect(_j(first['genre_fix']), {..._m(f['summary']), 'bucket_updated': 27});
    // An album's year is NULL where Python left an empty string: the
    // catalogue keeps no empty year.
    expect(_j((await dump(repo))['albums']), [
      for (final r in (f['after'] as List).cast<List<dynamic>>())
        [
          ...r.take(3),
          if (r[3] == '') null else r[3],
          ...switch (r[2]) {
            'Νύχτα' => ['Indie Rock', 'Alt,Hip-Hop,Rock'],
            'Collab' => [null, 'Hip-Hop'],
            _ => r.skip(4).take(2),
          },
          r[6],
        ],
    ]);
    expect(_j((await repo.refreshWalkModels())['genre_fix']), {
      ..._m(f['second']),
      'bucket_updated': 4,
      'consensus_repaired': 1,
    });
    await repo.close();
  });

  test('a person’s own word, and what is only added to', () async {
    final repo = await fixtureRepo(tmp, 'writes');
    Future<List<Object?>> of(String name) async {
      final r = (await repo.artistEnrichment(name))!;
      return [
        r['country'],
        [for (final x in r['genres']! as List) (x as Map)['name']],
        r['provenance'],
      ];
    }

    const mine = 'manual', found = 'auto';
    // Whatever was there is replaced; an artist the library lacks isn't made.
    await byHand(
      repo,
      'Light',
      country: 'nl',
      genres: ['dutch rock', ' ', 'x'],
    );
    expect(await of('Light'), [
      'NL',
      ['dutch rock', 'x'],
      {'genres': mine, 'country': mine},
    ]);
    expect(await byHand(repo, 'Nobody Here', country: 'GR'), isFalse);
    expect(await repo.artistEnrichment('Nobody Here'), isNull);

    // Tagging many adds to what each has, and leaves the country alone.
    expect(
      await repo.bulkTagArtists([
        'Moose',
        'Sigur Rós',
        'Haris Alexiou',
      ], genre: 'Hip Hop, indie rock,, Trap'),
      3,
    );
    expect(await of('Moose'), [
      'US',
      ['indie rock', 'hip hop', 'trap'],
      {'genres': mine, 'country': found},
    ]);
    expect(await repo.bulkTagArtists(['Moose'], genre: ' ', country: ''), 0);
    expect(await repo.bulkTagArtists(['Slipknot'], country: 'GB'), 1);
    expect(await of('Slipknot'), [
      'GB',
      ['nu metal', 'metal'],
      {'genres': found, 'country': mine},
    ]);

    // Setting many replaces the genres; each keeps its country unless told.
    expect(
      await repo.setArtistsGenres(
        ['Slipknot', 'Laiko Band', 'Nobody Here'],
        ['Metal ', 'metal', 'NU METAL', ''],
      ),
      2,
    );
    expect(await of('Laiko Band'), [
      'FR',
      ['metal', 'nu metal'],
      {'genres': mine, 'country': found},
    ]);

    // Emptied by hand is known too: nothing.
    await byHand(repo, 'Laiko Band');
    expect(await repo.artistEnrichment('Laiko Band'), isNull);
    await repo.close();
  });

  test('the phone’s own table moves into the library, once', () async {
    final path = '${tmp.path}/moved.db';
    Future<LibraryRepository> open([List<(String, List<Object?>)>? seed]) =>
        LibraryRepository.open(path, writable: true, fletSeed: seed);
    var repo = await open([
      for (final (i, name) in ['Ann', 'Bob', 'Cat', 'Dan'].indexed) ...[
        ('INSERT INTO artists (id, name) VALUES (?, ?)', [i + 1, name]),
        (
          'INSERT INTO albums (id, artist_id, title) VALUES (?, ?, ?)',
          [i + 1, i + 1, 'Album'],
        ),
        (
          'INSERT INTO tracks (id, album_id, title, path, duration, format, '
              'added_date) VALUES (?, ?, ?, ?, 100.0, ?, 1.0)',
          [i + 1, i + 1, 'Song', '/m/$i.flac', 'flac'],
        ),
      ],
      for (final (name, source, status) in [
        ('Ann', 'musicbrainz', 'ok'),
        ('Bob', 'manual', 'ok'),
        // Never confirmed by anyone: a guess stays a guess.
        ('Cat', 'musicbrainz', 'lowconfidence'),
        ('Gone', 'manual', 'ok'),
      ])
        (
          'INSERT INTO artist_enrichment (artist_name, mbid, country, area, '
              'genres, source, score, status) '
              "VALUES (?, 'm', 'GR', 'Greece', ?, ?, 100, ?)",
          [name, '[{"name": "rock", "count": 2}]', source, status],
        ),
    ]);
    Future<List<List<Object?>>> facts() => repo.debugSelect(
      'SELECT name, country, area, genres, found FROM artists ORDER BY name',
    );
    const rock = '[{"name": "rock", "count": 2}]';
    final moved = [
      ['Ann', 'GR', 'Greece', rock, 'mbid,country,area,genres'],
      ['Bob', 'GR', 'Greece', rock, 'mbid,area'],
      ['Cat', null, null, null, null],
      ['Dan', null, null, null, null],
    ];
    expect(await facts(), moved);
    Future<List<List<Object?>>> kinds() => repo.debugSelect(
      "SELECT name, type FROM sqlite_master WHERE name LIKE "
      "'artist_enrichment%' AND type IN ('table', 'view') ORDER BY name",
    );
    // The old names read the library; the old table is kept aside.
    const names = [
      ['artist_enrichment', 'view'],
      ['artist_enrichment_before_5_3', 'table'],
    ];
    expect(await kinds(), names);
    expect((await repo.artistEnrichment('Bob'))?['source'], 'manual');

    // Opened again, what was changed since stays changed.
    await byHand(repo, 'Ann', genres: ['jazz']);
    final after = await facts();
    await repo.close();
    repo = await open();
    expect(await facts(), after);
    expect(await kinds(), names);
    await repo.close();
  });

  test('merge and separate', () async {
    final repo = await fixtureRepo(tmp, 'merge');
    final m = _m(g['merge']);
    await repo.applyEdit(EditKind.artist, _uid('Χάρις Αλεξίου'), {
      'name': 'Haris Alexiou',
    });
    await repo.applyEdit(EditKind.artist, _uid('Weeknd'), {
      'name': 'The Weeknd',
    });
    final merged = await dump(repo);
    expectState(
      merged,
      m['merged'],
      albumGenre: {'${Entities.keyOf('Χάρις Αλεξίου')} / Best Of': 'Entechno'},
    );
    expect(
      await aliasesOf(repo, 'Haris Alexiou'),
      _m(m['merged'])['aliases_of'],
    );
    expect(
      await repo.applyEdit(EditKind.artist, _uid('Nobody'), {'name': 'Moose'}),
      isFalse,
    );
    await repo.applyEdit(EditKind.artist, _uid('Haris Alexiou'), {
      'part': ['Χάρις Αλεξίου'],
    });
    expectState(
      await dump(repo),
      m['separated'],
      albumGenre: {'${Entities.keyOf('Χάρις Αλεξίου')} / Best Of': 'Entechno'},
    );
    await repo.close();
  });
}
