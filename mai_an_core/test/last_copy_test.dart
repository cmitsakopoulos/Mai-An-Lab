import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

/// 5.0 D.4: a file here may go only when another device holds its bytes.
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

  int fileOf(Dev d, String path) =>
      d.db.select('SELECT id FROM files WHERE path = ?', [path]).single['id']
          as int;

  const tags = {'title': 'X', 'artist': 'Y', 'album': 'Z'};

  test('the only copy, then unchecked, other bytes, the same bytes', () {
    final id = a.addSong('/m/x.flac', tags);
    a.cat.setFileHash(fileOf(a, '/m/x.flac'), 'ab' * 32);
    expect(copiesElsewhere(a.cat, id, 'ab' * 32, device: a.uid).only, isTrue);

    settle([a, b]);
    final onB = b.addSong('/b/x.flac', tags);
    expect(onB, b.songId(a.uidOf(id)), reason: 'the same song on b');
    settle([a, b]);
    var c = copiesElsewhere(a.cat, id, 'ab' * 32, device: a.uid);
    expect(c.unchecked, ['Device b']);
    expect(c.safe, isFalse);
    expect(c.only, isFalse);
    expect(
      copiesElsewhere(
        a.cat,
        id,
        'ab' * 32,
        device: a.uid,
        known: {
          b.uid: {'ab' * 32},
        },
      ).safe,
      isTrue,
      reason: 'a hash learnt just now counts',
    );

    b.setNow(2000);
    b.cat.setFileHash(fileOf(b, '/b/x.flac'), 'cd' * 32);
    settle([a, b]);
    c = copiesElsewhere(a.cat, id, 'ab' * 32, device: a.uid);
    expect(c.other, ['Device b']);
    expect(c.safe, isFalse);

    b.setNow(3000);
    b.cat.setFileHash(fileOf(b, '/b/x.flac'), 'ab' * 32);
    settle([a, b]);
    c = copiesElsewhere(a.cat, id, 'ab' * 32, device: a.uid);
    expect(c.same, ['Device b']);
    expect(c.safe, isTrue);
    expect(
      copiesElsewhere(a.cat, id, null, device: a.uid).safe,
      isFalse,
      reason: 'a file here that could not be read matches nothing',
    );
    expect(copiesElsewhere(b.cat, onB, 'ab' * 32, device: b.uid).same, [
      'Device a',
    ]);
  });
}
