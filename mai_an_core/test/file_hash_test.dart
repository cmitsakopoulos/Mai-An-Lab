import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

/// 5.0 D.1: a content hash per file, made by the device that holds it.
void main() {
  late Dev a, b;
  setUp(() {
    a = Dev('a', seed: 1);
    b = Dev('b', seed: 2);
  });
  tearDown(() {
    a.close();
    b.close();
  });

  String? hashOn(Dev d, String path) =>
      d.db.select('SELECT sha256 FROM files WHERE path = ?', [
            path,
          ]).single['sha256']
          as String?;

  test('a hash made here arrives on the other device', () {
    a.addSong('/m/x.flac', {'title': 'X'});
    settle([a, b]);
    final todo = a.cat.filesToHash([a.loc]);
    expect(todo.map((f) => f.path), ['/m/x.flac']);
    a.setNow(2000);
    a.cat.setFileHash(todo.single.fileId, 'ab' * 32);
    expect(a.cat.filesToHash([a.loc]), isEmpty);
    settle([a, b]);
    expect(hashOn(b, '/m/x.flac'), 'ab' * 32);
    expect(dump(a), dump(b));
  });

  test('a mirrored file is never one to hash here', () {
    a.addSong('/m/x.flac', {'title': 'X'});
    settle([a, b]);
    final mirrorLoc =
        b.db.select("SELECT id FROM locations WHERE uid = 'loc-a'").single['id']
            as int;
    expect(b.cat.filesToHash([b.loc, mirrorLoc]), isEmpty);
  });

  test('new bytes clear the hash, and that travels too', () {
    a.addSong('/m/x.flac', {'title': 'X'});
    final f = a.cat.filesToHash([a.loc]).single;
    a.cat.setFileHash(f.fileId, 'cd' * 32);
    settle([a, b]);
    a.setNow(3000);
    a.cat.addFile(
      a.loc,
      '/m/x.flac',
      tags: {'title': 'X'},
      facts: const FileFacts(codec: 'flac', size: 999, mtime: 42),
    );
    expect(hashOn(a, '/m/x.flac'), isNull);
    settle([a, b]);
    expect(hashOn(b, '/m/x.flac'), isNull);
  });

  test('the same bytes held elsewhere are known, the own copy is not', () {
    final id = a.addSong('/m/x.flac', {'title': 'X'});
    a.cat.setFileHash(a.cat.filesToHash([a.loc]).single.fileId, 'ef' * 32);
    settle([a, b]);
    final onB = b.songId(a.uidOf(id))!;
    expect(b.cat.heldElsewhere(onB, 'ef' * 32, b.uid), isTrue);
    expect(a.cat.heldElsewhere(id, 'ef' * 32, a.uid), isFalse);
    expect(b.cat.heldElsewhere(onB, '00' * 32, b.uid), isFalse);
  });
}
