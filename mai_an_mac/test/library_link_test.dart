import 'dart:io';

import 'package:test/test.dart';

import '../src/home.dart';
import '../src/library_link.dart';
import 'seed_library.dart';

/// The Mac's view of the library (4.5): the model is `catalogue.db` itself,
/// plain playlist edits are made there (and logged for sync), and what is
/// heard on any device counts.
void main() {
  late Directory tmp;
  late MaiAnHome home;
  late LibraryLink lib;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('maian_lib_');
    home = MaiAnHome('${tmp.path}/home');
    seedPhone(home, {
      'tracks': [
        {'p': '/m/a.flac', 't': 'Alpha', 'a': 'Ana', 'al': 'One', 'd': 200},
        {'p': '/m/b.flac', 't': 'Beta', 'a': 'Ben', 'al': 'Two', 'd': 100},
      ],
      'playlists': [
        {
          'id': 1,
          'name': 'Road',
          'paths': ['/m/b.flac', '/m/a.flac'],
        },
      ],
      'plays': [
        {'p': '/m/a.flac', 'at': 1000, 'e': 'completed', 's': 190},
      ],
    });
    lib = LibraryLink(home);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  int logged(String like) =>
      home.catalogue.db.select(
            'SELECT COUNT(*) AS n FROM sync_log WHERE entity LIKE ?',
            [like],
          ).first['n']
          as int;

  List<String> tracks(Object id) => [
    for (final t in lib.playlist(id)!['tracks'] as List) '${(t as Map)['p']}',
  ];

  test('the model is the catalogue: a change there shows at once', () {
    expect(lib.known, isTrue);
    expect(lib.search('alpha').single['p'], '/m/a.flac');
    expect(lib.toJson()['tracks'], 2);
    expect(lib.toJson()['plays'], 1);
    // The sync engine (or anything else) writes the catalogue: no copy to
    // refresh, no restart.
    seedPhone(home, {
      'tracks': [
        {'p': '/m/c.flac', 't': 'Gamma', 'a': 'Ana', 'al': 'One', 'd': 300},
      ],
    });
    expect(lib.search('gamma').single['p'], '/m/c.flac');
    expect(lib.toJson()['tracks'], 3);
    expect(
      [
        for (final g in lib.groups('album')) [g['name'], g['count']],
      ],
      [
        ['One', 2],
        ['Two', 1],
      ],
    );
  });

  test('a song is everyone’s who is on it', () {
    seedPhone(home, {
      'tracks': [
        {'p': '/m/d.flac', 't': 'Duo (feat. Cy)', 'a': 'Ana & Ben', 'al': 'X'},
      ],
    });
    final cat = home.catalogue;
    final id = cat.db
        .select("SELECT id FROM songs WHERE title LIKE 'Duo%'")
        .first['id'];
    cat.db.execute("UPDATE songs SET album_artist = 'Various' WHERE id = ?", [
      id,
    ]);
    cat.entities.linkAll();
    final row = lib.search('duo').single;
    expect(
      [row['a'], row['by'], row['ft'], row['aa']],
      [
        'Ana & Ben',
        ['Ana', 'Ben'],
        ['Cy'],
        'Various',
      ],
    );
    List<Object?> of(String artist) => [
      for (final t in lib.browse(artist: artist)['rows'] as List)
        (t as Map)['t'],
    ];
    expect(of('Ana'), ['Alpha', 'Duo (feat. Cy)']);
    expect(of('Cy'), ['Duo (feat. Cy)']);
    // Who is only a guest has no tile, a joint name neither.
    expect(
      [
        for (final g in lib.groups('artist')) [g['name'], g['count']],
      ],
      [
        ['Ana', 2],
        ['Ben', 2],
      ],
    );
    expect(
      lib.groups('album').firstWhere((g) => g['name'] == 'X')['artist'],
      'Various',
    );
  });

  test('plain playlist edits are made in the catalogue and logged', () {
    final before = logged('playlist%');
    final made = lib.enqueue({
      'op': 'create',
      'name': 'Fresh',
      'paths': ['/m/a.flac'],
    });
    expect(made['applied'], isTrue);
    final id = made['id']!;
    lib.enqueue({
      'op': 'add',
      'playlist': id,
      'paths': ['/m/b.flac', '/m/a.flac'],
    });
    lib.enqueue({
      'op': 'order',
      'playlist': id,
      'paths': ['/m/b.flac', '/m/a.flac'],
    });
    expect(tracks(id), ['/m/b.flac', '/m/a.flac'], reason: 'once each');
    // From the queue of a phone that streams them, songs go by their uid.
    final uid = home.catalogue.db
        .select(
          "SELECT s.uid FROM songs s JOIN files f ON f.song_id = s.id "
          "WHERE f.path = '/m/b.flac'",
        )
        .single['uid'];
    final streamed = lib.enqueue({
      'op': 'create',
      'name': 'Streamed',
      'paths': ['song:$uid'],
    })['id']!;
    expect(tracks(streamed), ['/m/b.flac']);
    lib.enqueue({'op': 'delete', 'playlist': streamed});
    lib.enqueue({'op': 'rename', 'playlist': id, 'name': 'Fresher'});
    lib.enqueue({'op': 'color', 'playlist': id, 'color': '#00ff00'});
    final row = home.catalogue.db.select(
      'SELECT name, color FROM playlists WHERE id = ?',
      [id],
    ).single;
    expect(row['name'], 'Fresher');
    expect('${row['color']}'.toLowerCase(), '#00ff00');
    expect(
      logged('playlist%'),
      greaterThan(before),
      reason: 'what sync carries to the phone',
    );
    expect(
      () => lib.enqueue({'op': 'rename', 'playlist': id, 'name': 'road'}),
      throwsA(isA<FormatException>()),
      reason: 'a name is taken whatever its case',
    );
    lib.enqueue({'op': 'delete', 'playlist': id});
    expect(lib.playlist(id), isNull);
    expect(lib.pending, isEmpty, reason: 'nothing waits for the phone');
  });

  test('a song two devices hold is one song; every device\'s plays count', () {
    seedPhone(
      home,
      {
        'tracks': [
          {'p': '/t/a.flac', 't': 'Alpha', 'a': 'Ana', 'al': 'One', 'd': 200},
        ],
        'plays': [
          {'p': '/t/a.flac', 'at': 2000, 'e': 'completed', 's': 200},
        ],
      },
      device: 'Tablet',
      location: 'tablet',
    );
    expect(lib.toJson()['tracks'], 2, reason: 'still two songs');
    expect(lib.search('alpha'), hasLength(1));
    expect(lib.toJson()['plays'], 2);
    final top = lib.history(top: true, days: 0)['rows'] as List;
    expect((top.first as Map)['n'], 2);
  });

  test('groups return their stats and sample covers', () {
    final albs = lib.groups('album');
    expect(albs.every((g) => g['added'] is int), isTrue);
    expect(albs, hasLength(2));
    expect(albs.first['name'], 'One');
    expect(albs.first['artist'], 'Ana');
    expect(albs.first['count'], 1);
    expect(albs.first['seconds'], 200);
    expect(albs.first['plays'], 1);
    expect(albs.first['covers'], ['/m/a.flac']);
  });
}
