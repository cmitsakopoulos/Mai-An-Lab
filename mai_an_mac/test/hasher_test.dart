import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/hasher.dart';

void main() {
  late Directory dir;
  late Catalogue cat;
  late int loc;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('hasher');
    cat = Catalogue(sqlite3.openInMemory());
    loc = cat.ensureLocation(
      uid: 'music',
      kind: 'folder',
      name: 'Music',
      root: dir.path,
    );
  });
  tearDown(() {
    cat.db.close();
    dir.deleteSync(recursive: true);
  });

  String? hashOf(String path) =>
      cat.db.select('SELECT sha256 FROM files WHERE path = ?', [
            path,
          ]).single['sha256']
          as String?;

  test('own files are hashed a batch at a time; a missing one waits', () async {
    for (final n in ['a', 'b', 'c']) {
      File('${dir.path}/$n.flac').writeAsStringSync('bytes of $n');
      cat.addFile(loc, '$n.flac', tags: {'title': n});
    }
    cat.addFile(loc, 'gone.flac', tags: {'title': 'gone'});
    final h = FileHasher(cat, batch: 2);
    expect(await h.tick(), isTrue);
    expect(await h.tick(), isTrue);
    expect(hashOf('b.flac'), sha256.convert('bytes of b'.codeUnits).toString());
    expect(hashOf('a.flac'), isNotNull);
    expect(hashOf('c.flac'), isNotNull);
    expect(hashOf('gone.flac'), isNull);
    // Only the missing one is left: it is tried, not hashed, again and again.
    expect(await h.tick(), isFalse);
    expect(await h.tick(), isFalse);
    expect(h.hashed, 3);
  });

  test('no batch while paused', () async {
    File('${dir.path}/a.flac').writeAsStringSync('x');
    cat.addFile(loc, 'a.flac', tags: {'title': 'a'});
    var busy = true;
    final h = FileHasher(cat, paused: () => busy);
    expect(await h.tick(), isFalse);
    busy = false;
    expect(await h.tick(), isTrue);
  });
}
