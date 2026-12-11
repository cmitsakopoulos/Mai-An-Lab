import 'dart:io';

import 'package:test/test.dart';

import '../src/covers.dart';
import '../src/rpc.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('maian_covers_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('asks the phone once, remembers keys and "no cover"', () async {
    final asked = <List<String>>[];
    final store = <String>{'k1'};
    var offline = false;
    CoverIndex make() => CoverIndex(
      File('${tmp.path}/covers.json'),
      hasArt: store.contains,
      ask: (paths) async {
        asked.add(paths);
        if (offline) return const RpcResult.err('offline', 'away');
        return RpcResult.ok({
          'covers': {for (final p in paths) p: p == '/a' ? 'k1' : null},
        });
      },
    );
    final idx = make();
    expect(await idx.lookup(['/a', '/b', '/a']), {'/a': 'k1', '/b': null});
    expect(await idx.lookup(['/a', '/b']), {'/a': 'k1', '/b': null});
    expect(asked, [
      ['/a', '/b'],
    ]);

    // Kept on disk, and a pruned cover is asked for again.
    idx.flush();
    final again = make();
    expect(again.known('/a'), 'k1');
    store.clear();
    offline = true;
    expect(await again.lookup(['/a', '/c']), {'/a': null, '/c': null});
    expect(asked.last, ['/a', '/c']);
    // Offline answers aren't remembered.
    offline = false;
    store.add('k1');
    asked.clear();
    expect(await again.lookup(['/c']), {'/c': null});
    expect(asked, [
      ['/c'],
    ]);
  });

  test('asks in batches the phone accepts', () async {
    final sizes = <int>[];
    final idx = CoverIndex(
      File('${tmp.path}/covers.json'),
      hasArt: (_) => true,
      ask: (paths) async {
        sizes.add(paths.length);
        return RpcResult.ok({
          'covers': {for (final p in paths) p: 'k'},
        });
      },
    );
    final r = await idx.lookup([for (var i = 0; i < 130; i++) '/$i']);
    expect(r.length, 130);
    expect(sizes, [60, 60, 10]);
  });

  test('an edited cover is asked for again', () async {
    var key = 'old';
    final asked = <List<String>>[];
    final idx = CoverIndex(
      File('${tmp.path}/covers.json'),
      hasArt: (_) => true,
      ask: (paths) async {
        asked.add(paths);
        return RpcResult.ok({
          'covers': {for (final p in paths) p: key},
        });
      },
    );
    expect(await idx.lookup(['/a', '/b']), {'/a': 'old', '/b': 'old'});
    key = 'new';
    idx.forget(['/a']);
    expect(await idx.lookup(['/a', '/b']), {'/a': 'new', '/b': 'old'});
    expect(asked.last, ['/a']);
    idx.flush();
  });

  test('names the phone left out stay unknown (artist pictures)', () async {
    final asked = <List<String>>[];
    var round = 0;
    final idx = CoverIndex(
      File('${tmp.path}/artists.json'),
      hasArt: (_) => true,
      batch: 2,
      ask: (names) async {
        asked.add(names);
        round++;
        // First time the phone only gets to the first name of each batch.
        return RpcResult.ok({
          'covers': {
            for (final n in names)
              if (round > 2 || n == names.first) n: n == 'A' ? 'ka' : null,
          },
        });
      },
    );
    expect(await idx.lookup(['A', 'B', 'C']), {
      'A': 'ka',
      'B': null,
      'C': null,
    });
    expect(asked, [
      ['A', 'B'],
      ['C'],
    ]);
    asked.clear();
    expect(await idx.lookup(['A', 'B', 'C']), {
      'A': 'ka',
      'B': null,
      'C': null,
    });
    // A and C were answered; only B is asked again.
    expect(asked, [
      ['B'],
    ]);
    idx.flush();
  });
}
