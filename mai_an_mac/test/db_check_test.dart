import 'dart:io';

import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/db_check.dart';

void main() {
  late Directory dir;
  late Map<String, Object?> kept;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('db-check');
    addTearDown(() => dir.deleteSync(recursive: true));
    kept = {};
  });

  DbCheck on(String path) =>
      DbCheck(() => path, (k) => kept[k], (k, v) => kept[k] = v);

  test('a sound database, then one with its pages overwritten', () async {
    final path = '${dir.path}/a.db';
    final db = sqlite3.open(path)
      ..execute('CREATE TABLE t (a TEXT)')
      ..execute('CREATE INDEX i ON t (a)');
    for (var i = 0; i < 2000; i++) {
      db.execute('INSERT INTO t VALUES (?)', ['song number $i']);
    }
    db.close();
    final check = on(path);
    await check.check();
    expect(check.last!['ok'], isTrue);

    final f = File(path).openSync(mode: FileMode.append)
      ..setPositionSync(4096 * 3)
      ..writeFromSync(List.filled(4096 * 3, 0x5a));
    f.closeSync();
    await check.check();
    expect(check.last!['ok'], isFalse);
    expect(check.last!['said'], isNotEmpty);
  });

  test('a file that cannot be read says nothing about the library', () async {
    final check = on('${dir.path}/none/a.db');
    await check.check();
    expect(check.last, isNull);
    expect(check.running, isFalse);
  });
}
