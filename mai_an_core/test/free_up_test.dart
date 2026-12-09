import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

/// 5.0 D.5: what Free up space would take, and in what order.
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

  Map<String, Object?> tags(String t) => {
    'title': t,
    'artist': 'Y',
    'album': 'Z',
  };

  void sized(Dev d, String path, int size) =>
      d.db.execute('UPDATE files SET size = ? WHERE path = ?', [size, path]);

  test('only songs held elsewhere, longest unplayed first, marks kept', () {
    final one = a.addSong('/m/1.flac', tags('One'));
    a.setNow(1100);
    final two = a.addSong('/m/2.flac', tags('Two'));
    a.setNow(1200);
    a.addSong('/m/3.flac', tags('Three')); // only here
    for (final (p, n) in [
      ('/m/1.flac', 10),
      ('/m/2.flac', 20),
      ('/m/3.flac', 30),
    ]) {
      sized(a, p, n);
    }
    settle([a, b]);
    b.addSong('/b/1.flac', tags('One'));
    b.addSong('/b/2.flac', tags('Two'));
    settle([a, b]);

    expect(musicHere(a.cat, device: a.uid), (bytes: 60, files: 3));
    var order = freeUpOrder(a.cat, device: a.uid);
    expect(
      [for (final f in order) f.path],
      ['/m/1.flac', '/m/2.flac'],
      reason: 'Three is only here; the rest by when they came',
    );
    expect(order.first.size, 10);

    // One was played (on any device): now Two has waited longest.
    a.cat.recordPlay(
      one,
      at: Catalogue.now() + 60,
      event: 'completed',
      device: b.uid,
    );
    order = freeUpOrder(a.cat, device: a.uid);
    expect([for (final f in order) f.path], ['/m/2.flac', '/m/1.flac']);

    // A song marked to keep here is passed over.
    order = freeUpOrder(a.cat, device: a.uid, keep: {a.uidOf(two)});
    expect([for (final f in order) f.path], ['/m/1.flac']);
    expect(freeUpOrder(a.cat, device: a.uid, limit: 1), hasLength(1));
  });
}
