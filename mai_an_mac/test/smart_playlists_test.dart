import 'dart:io';

import 'package:test/test.dart';

import '../src/home.dart';
import '../src/library_link.dart';
import 'seed_library.dart';

/// Playlists on the Mac side (4.5): the rule is the catalogue's, live ones
/// refuse hand edits, plain edits are made here, the ones only the phone can
/// do are asked of it, and an M3U file becomes a playlist.
void main() {
  late Directory tmp;
  late MaiAnHome home;
  late LibraryLink lib;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('maian_smart_');
    home = MaiAnHome('${tmp.path}/home');
    seedPhone(home, {
      'tracks': [
        {'p': '/m/a.flac', 't': 'Alpha', 'a': 'Ana', 'al': 'One', 'd': 200},
        {'p': '/m/b.flac', 't': 'Beta', 'a': 'Ben', 'al': 'Two', 'd': 100},
        {'p': '/m/c.mp3', 't': 'Gamma', 'a': 'Ana', 'al': 'One', 'd': 300},
      ],
      'playlists': [
        {
          'id': 1,
          'name': 'Hot',
          'smart': {'kind': 'mostPlayed', 'size': 25},
          'paths': ['/m/a.flac'],
        },
        {
          'id': 2,
          'name': 'Walk',
          'smart': {'kind': 'walk', 'size': 10, 'seed': '/m/a.flac'},
          'paths': ['/m/a.flac', '/m/c.mp3', '/m/b.flac'],
        },
        {
          'id': 3,
          'name': 'Plain',
          'paths': ['/m/b.flac', '/m/a.flac'],
        },
      ],
    });
    lib = LibraryLink(home);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  List<String> tracks(Object id) => [
    for (final t in lib.playlist(id)!['tracks'] as List) '${(t as Map)['p']}',
  ];

  test('rules are the catalogue\'s, and a song with no file is missing', () {
    home.catalogue.db.execute("DELETE FROM files WHERE path = '/m/c.mp3'");
    final byId = {for (final p in lib.playlists) p['id']: p};
    expect((byId[1]!['smart'] as Map)['kind'], 'mostPlayed');
    expect(byId[2]!['missing'], 1);
    expect(byId[3]!['smart'], isNull);
    final t = lib.playlist(2)!['tracks'] as List;
    expect(t.where((x) => (x as Map)['missing'] == true), hasLength(1));
  });

  test('a live smart playlist refuses hand edits; a walk takes them', () {
    expect(
      () => lib.enqueue({
        'op': 'add',
        'playlist': 1,
        'paths': ['/m/b.flac'],
      }),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => lib.enqueue({'op': 'sort', 'playlist': 1, 'by': 'title'}),
      throwsA(isA<FormatException>()),
    );
    // A walk is a snapshot you may edit: made here, at once.
    final r = lib.enqueue({'op': 'remove', 'playlist': 2, 'path': '/m/b.flac'});
    expect(r['applied'], isTrue);
    expect(tracks(2), ['/m/a.flac', '/m/c.mp3']);
    lib.enqueue({'op': 'sort', 'playlist': 3, 'by': 'title'});
    expect(tracks(3), ['/m/a.flac', '/m/b.flac']);
    lib.enqueue({'op': 'plain', 'playlist': 1});
    expect(lib.playlist(1)!['smart'], isNull);
    expect(lib.pending, isEmpty, reason: 'none of these waits for the phone');
  });

  test('any playlist the user edits can walk on from one of its songs', () {
    final plain = lib.enqueue({
      'op': 'extend',
      'playlist': 3,
      'count': 5,
      'from': '/m/b.flac',
    });
    expect(plain['from'], '/m/b.flac');
    expect(plain['count'], 5);
    expect(
      () => lib.enqueue({'op': 'extend', 'playlist': 3}),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => lib.enqueue({'op': 'extend', 'playlist': 1, 'from': '/m/b.flac'}),
      throwsA(isA<FormatException>()),
    );
    expect(
      () =>
          lib.enqueue({'op': 'extend', 'playlist': 2, 'from': '/m/nope.flac'}),
      throwsA(isA<FormatException>()),
    );
  });

  test('a refresh and an extended walk are asked of the phone', () {
    final refresh = lib.enqueue({'op': 'refresh', 'playlist': 1, 'size': 50});
    final extend = lib.enqueue({'op': 'extend', 'playlist': 2});
    expect(
      () => lib.enqueue({'op': 'extend', 'playlist': 1}),
      throwsA(isA<FormatException>()),
    );
    expect(lib.pending.map((o) => o['id']), [refresh['id'], extend['id']]);
    // The phone knows the playlist by its uid, not by this Mac's row number.
    final wire = lib.wire;
    expect(wire.first['uid'], lib.playlists.first['uid']);
    expect(wire.first['op'], 'refresh');
    expect(wire.first['size'], 50);
    final listed = (lib.toJson()['playlists'] as List).cast<Map>();
    expect(listed.firstWhere((p) => p['id'] == 2)['waiting'], 1);
    lib.ack([
      {'id': refresh['id'], 'ok': true},
      {'id': extend['id'], 'ok': false, 'error': 'The walk has nowhere to go'},
    ]);
    expect(lib.pending, isEmpty);
    expect(lib.failures.single['error'], contains('nowhere'));
    // What waits survives a restart; an edit from before 4.5 does not.
    lib.enqueue({'op': 'refresh', 'playlist': 1});
    home.store.saveList('library_ops', [
      ...home.store.list('library_ops'),
      {'id': 'old', 'op': 'add', 'playlist': 3, 'paths': <String>[], 'at': 1},
    ]);
    final again = LibraryLink(home);
    expect(again.pending.map((o) => o['op']), ['refresh']);
  });

  test(
    'a smart playlist made here waits for the phone, with the seed labelled',
    () {
      final op = lib.enqueue({
        'op': 'smart',
        'name': 'From Alpha',
        'rule': {'kind': 'walk', 'seed': '/m/a.flac', 'size': 25},
      });
      expect(op['rule'], {
        'kind': 'walk',
        'size': 25,
        'seed': '/m/a.flac',
        'seed_label': 'Alpha · Ana',
      });
      expect(
        () => lib.enqueue({
          'op': 'smart',
          'name': 'X',
          'rule': {'kind': 'walk', 'seed': '/nope'},
        }),
        throwsA(isA<FormatException>()),
      );
      final listed = lib.toJson()['playlists'] as List;
      expect(
        listed.any((p) => p['name'] == 'From Alpha' && p['new'] == true),
        isTrue,
      );
      expect(lib.cancel(op['id'] as String), isTrue);
      expect(lib.pending, isEmpty);
    },
  );

  test('M3U: matched by path, file name, then artist and title', () {
    final r = lib.importM3u('Trip.m3u8', '''
#EXTM3U
#EXTINF:200,Ana - Alpha
/somewhere/else/Alpha.flac
/elsewhere/b.flac
file:///m/c.mp3
#EXTINF:1,Nobody - Nothing
/x/y.mp3
''');
    expect(r['matched'], 3);
    expect(r['missed'], 1);
    final op = r['op'] as Map;
    expect(lib.playlist(op['id'])!['name'], 'Trip');
    expect(tracks(op['id']!), ['/m/a.flac', '/m/b.flac', '/m/c.mp3']);
    // A second import of the same name gets a free one.
    final r2 = lib.importM3u('Trip.m3u', '/m/a.flac\n');
    expect(lib.playlist((r2['op'] as Map)['id'])!['name'], 'Trip 2');
    expect(
      () => lib.importM3u('None.m3u', '/x/y.mp3\n'),
      throwsA(isA<FormatException>()),
    );
  });
}
