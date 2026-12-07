import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

void main() {
  group('safePathAt', () {
    test('a plain relative path joins', () {
      expect(safePathAt('/m', 'A/B/01.flac'), '/m/A/B/01.flac');
      expect(safePathAt('/m/', 'x.flac'), '/m/x.flac');
      expect(safePathAt('/', 'x.flac'), '/x.flac');
      // Dots inside names are names.
      expect(safePathAt('/m', 'Vol. 2/..x.flac'), '/m/Vol. 2/..x.flac');
      expect(safePathAt('/m', 'a\\..\\b.flac'), '/m/a\\..\\b.flac');
    });

    test('anything reaching outside is refused', () {
      for (final rel in [
        '..',
        '../x.flac',
        'a/../../x.flac',
        'a/..',
        '/etc/passwd',
        '//etc/passwd',
        '',
        'a\u0000b',
      ]) {
        expect(safePathAt('/m', rel), isNull, reason: rel);
      }
      expect(safePathAt('', 'x'), isNull);
    });

    test('pathAt throws where safePathAt refuses', () {
      expect(pathAt('/m', 'a.flac'), '/m/a.flac');
      expect(() => pathAt('/m', '../a.flac'), throwsArgumentError);
    });
  });

  test('isInside resolves dots, never a sibling with the same prefix', () {
    expect(isInside('/a/b', '/a/b/c'), isTrue);
    expect(isInside('/a/b/', '/a/b/c/d'), isTrue);
    expect(isInside('/a/b', '/a/b'), isFalse);
    expect(isInside('/a/b', '/a/b', orSame: true), isTrue);
    expect(isInside('/a/b', '/a/bc/x'), isFalse);
    expect(isInside('/a/b', '/a/b/../c'), isFalse);
    expect(isInside('/a/b', '/a/b/./c'), isTrue);
    expect(isInside('/a/b', '/a/b/c/../../b2'), isFalse);
    expect(isInside('/a/b', 'a/b/c'), isFalse, reason: 'relative');
  });

  test('isPlainName', () {
    expect(isPlainName('01 Intro.flac'), isTrue);
    expect(isPlainName('...'), isTrue);
    for (final n in ['', '.', '..', 'a/b', '../x', 'a\u0000']) {
      expect(isPlainName(n), isFalse, reason: n);
    }
  });

  group('a received file row', () {
    late Dev a, b;
    setUp(() {
      a = Dev('a', seed: 1);
      b = Dev('b', seed: 2);
    });
    tearDown(() {
      a.close();
      b.close();
    });

    List<SyncRow> rename(List<SyncRow> rows, String to) => [
      for (final r in rows)
        r.entity == 'file'
            ? SyncRow(
                origin: r.origin,
                seq: r.seq,
                entity: r.entity,
                key: '${r.key.split('|').first}|$to',
                field: r.field,
                value: r.value,
                clock: r.clock,
              )
            : r,
    ];

    test('with a `..` part is never stored; the song still arrives', () {
      a.addSong('/m/x.flac', {'title': 'X'});
      final rows = a.engine.pull({}, limit: 1000);
      b.engine.apply(rename(rows, '../../etc/passwd'));
      expect(b.db.select('SELECT * FROM files'), isEmpty);
      expect((dump(b)['songs'] as Map).length, 1);
    });

    test('with a NUL is never stored', () {
      a.addSong('/m/x.flac', {'title': 'X'});
      b.engine.apply(rename(a.engine.pull({}, limit: 1000), 'a\u0000b.flac'));
      expect(b.db.select('SELECT * FROM files'), isEmpty);
    });

    test('with a plain path is stored as before', () {
      a.addSong('/m/x.flac', {'title': 'X'});
      b.engine.apply(rename(a.engine.pull({}, limit: 1000), 'A/..b/x.flac'));
      expect(
        b.db.select('SELECT path FROM files').single['path'],
        'A/..b/x.flac',
      );
    });
  });
}
