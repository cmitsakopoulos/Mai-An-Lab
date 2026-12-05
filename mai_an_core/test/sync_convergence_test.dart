import 'package:test/test.dart';

import 'sync_harness.dart';

void main() {
  // The gate for 4.5: devices that edit, play, merge, delete and reorder
  // apart, in any order and with any delivery, end with the same catalogue.
  for (var seed = 1; seed <= 40; seed++) {
    test('three devices, seed $seed', () {
      final devs = [
        for (final (i, n) in ['a', 'b', 'c'].indexed)
          Dev(n, seed: seed * 10 + i),
      ];
      addTearDown(() {
        for (final d in devs) {
          d.close();
        }
      });
      final chaos = Chaos(devs, seed);
      for (var i = 0; i < 260; i++) {
        chaos.step();
      }
      chaos.finish();
      for (final d in devs) {
        expect(
          d.db.select('PRAGMA foreign_key_check'),
          isEmpty,
          reason: 'keys on ${d.name} (seed $seed)',
        );
        expect(
          d.db.select('SELECT * FROM sync_pending'),
          isEmpty,
          reason: 'something still waits on ${d.name} (seed $seed)',
        );
      }
      // Nothing is left to say.
      var moved = 0;
      for (final a in devs) {
        for (final b in devs) {
          if (a != b) moved += pull(a, b);
        }
      }
      expect(moved, 0, reason: 'seed $seed');
      final d0 = dump(devs[0]);
      for (final d in devs.skip(1)) {
        final dd = dump(d);
        for (final k in d0.keys) {
          expect(dd[k], d0[k], reason: '$k differs on ${d.name} (seed $seed)');
        }
      }
    });
  }
}
