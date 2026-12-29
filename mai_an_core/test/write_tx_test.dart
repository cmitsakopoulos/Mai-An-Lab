import 'dart:io';

import 'package:mai_an_core/src/write_tx.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

/// A folder's scan and the app write to one catalogue at the same time.
void main() {
  late Directory tmp;
  late Database a, b;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('write_tx');
    Database open() =>
        sqlite3.open('${tmp.path}/c.db')..execute('PRAGMA journal_mode = WAL');
    a = open()..execute('CREATE TABLE t (n INTEGER)');
    b = open();
  });
  tearDown(() {
    a.close();
    b.close();
    tmp.deleteSync(recursive: true);
  });
  int count(Database d) => d.select('SELECT count(*) AS n FROM t').first['n'];

  test('one that reads first can still write: nobody gets in between', () {
    writeTx(a, () {
      expect(count(a), 0);
      expect(
        () => b.execute('INSERT INTO t VALUES (2)'),
        throwsA(isA<SqliteException>()),
        reason: 'it waits its turn instead',
      );
      a.execute('INSERT INTO t VALUES (1)');
    });
    b.execute('INSERT INTO t VALUES (2)');
    expect(count(a), 2);
  });

  test('what it throws undoes it, inside another only its own part', () {
    writeTx(a, () {
      a.execute('INSERT INTO t VALUES (1)');
      expect(
        () => writeTx(a, () {
          a.execute('INSERT INTO t VALUES (2)');
          throw StateError('no');
        }),
        throwsStateError,
      );
      expect(count(a), 1);
    });
    expect(
      () => writeTx(a, () {
        a.execute('INSERT INTO t VALUES (3)');
        throw StateError('no');
      }),
      throwsStateError,
    );
    expect(a.autocommit, isTrue);
    expect(count(b), 1);
  });
}
