import 'dart:io';

import 'package:test/test.dart';

import '../src/home.dart';
import '../src/library_link.dart';

/// Smart playlists and M3U on the Mac side: the rule arrives with the
/// playlist, live ones refuse hand edits, the new edits queue, and an M3U
/// file becomes a create edit.
void main() {
  late Directory tmp;
  late LibraryLink lib;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('maian_smart_');
    lib = LibraryLink(MaiAnHome('${tmp.path}/home'));
    lib.ingest({
      'rev': 'r1',
      'tracks': [
        {'p': '/m/a.flac', 't': 'Alpha', 'a': 'Ana', 'al': 'One', 'd': 200},
        {'p': '/m/b.flac', 't': 'Beta', 'a': 'Ben', 'al': 'Two', 'd': 100},
        {'p': '/m/c.mp3', 't': 'Gamma', 'a': 'Ana', 'al': 'One', 'd': 300},
      ],
      'playlists': [
        {
          'id': 1,
          'name': 'Hot',
          'smart': '{"kind":"mostPlayed","size":25}',
          'paths': ['/m/a.flac'],
        },
        {
          'id': 2,
          'name': 'Walk',
          'smart': '{"kind":"walk","size":10,"seed":"/m/a.flac"}',
          'missing': 2,
          'paths': ['/m/a.flac', '/m/c.mp3', '/m/b.flac'],
        },
        {
          'id': 3,
          'name': 'Plain',
          'paths': ['/m/b.flac', '/m/a.flac'],
        },
      ],
    }, device: 'Pixel');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('rules and missing counts survive a restart', () {
    final again = LibraryLink(MaiAnHome('${tmp.path}/home'));
    final byId = {for (final p in again.playlists) p['id']: p};
    expect((byId[1]!['smart'] as Map)['kind'], 'mostPlayed');
    expect(byId[2]!['missing'], 2);
    expect(byId[3]!['smart'], isNull);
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
    lib.enqueue({'op': 'remove', 'playlist': 2, 'path': '/m/b.flac'});
    lib.enqueue({'op': 'refresh', 'playlist': 1, 'size': 50});
    lib.enqueue({'op': 'extend', 'playlist': 2});
    expect(
      () => lib.enqueue({'op': 'extend', 'playlist': 1}),
      throwsA(isA<FormatException>()),
    );
    lib.enqueue({'op': 'sort', 'playlist': 3, 'by': 'title'});
    expect(lib.playlist(3)!['tracks'], [
      for (final p in ['/m/a.flac', '/m/b.flac']) containsPair('p', p),
    ]);
    lib.enqueue({'op': 'plain', 'playlist': 1});
    expect(lib.playlist(1)!['smart'], isNull);
  });

  test('a smart playlist made here, with the walk seed labelled', () {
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
  });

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
    expect(op['name'], 'Trip');
    expect(op['paths'], ['/m/a.flac', '/m/b.flac', '/m/c.mp3']);
    // A second import of the same name gets a free one.
    final r2 = lib.importM3u('Trip.m3u', '/m/a.flac\n');
    expect((r2['op'] as Map)['name'], 'Trip 2');
    expect(
      () => lib.importM3u('None.m3u', '/x/y.mp3\n'),
      throwsA(isA<FormatException>()),
    );
  });
}
