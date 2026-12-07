import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

/// 5.0 D.3: what a device keeps of the shared library.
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

  test('own wants nothing; all wants what is elsewhere; picked its marks', () {
    final one = a.addSong('/m/1.flac', {'title': 'One'});
    a.setNow(1100);
    final two = a.addSong('/m/2.flac', {'title': 'Two'});
    b.addSong('/b/3.flac', {'title': 'Three'});
    settle([a, b]);
    final u1 = a.uidOf(one), u2 = a.uidOf(two);

    expect(wantedHere(b.cat, device: b.uid, mode: KeepMode.own), isEmpty);
    expect(
      wantedHere(b.cat, device: b.uid, mode: KeepMode.all),
      unorderedEquals([u1, u2]),
      reason: 'not Three: b has it',
    );
    expect(
      wantedHere(b.cat, device: b.uid, mode: KeepMode.all, limit: 1),
      hasLength(1),
    );
    expect(
      wantedHere(b.cat, device: b.uid, mode: KeepMode.picked, keep: {u2}),
      [u2],
    );
    expect(wantedHere(b.cat, device: b.uid, mode: KeepMode.picked), isEmpty);
    // A device holds what it holds: a has One and Two, wants Three.
    expect(wantedHere(a.cat, device: a.uid, mode: KeepMode.all), hasLength(1));
  });

  test('a song nobody holds is not wanted: it cannot come', () {
    final id = a.addSong('/m/1.flac', {'title': 'One'});
    settle([a, b]);
    a.setNow(3000);
    a.cat.removePath(a.loc, '/m/1.flac');
    settle([a, b]);
    expect(b.songId(a.uidOf(id)), isNotNull);
    expect(wantedHere(b.cat, device: b.uid, mode: KeepMode.all), isEmpty);
  });

  test('parse', () {
    expect(KeepMode.parse('all'), KeepMode.all);
    expect(KeepMode.parse('picked'), KeepMode.picked);
    expect(KeepMode.parse(null), KeepMode.own);
    expect(KeepMode.parse('nonsense'), KeepMode.own);
  });
}
