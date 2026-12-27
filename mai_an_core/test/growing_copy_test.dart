import 'dart:io';

import 'package:mai_an_core/catalogue.dart' show GrowingCopy;
import 'package:test/test.dart';

void main() {
  test('a part is waited for until it is there', () async {
    final c = GrowingCopy(File('song'), 100);
    final said = <int>[];
    for (final end in [10, 60, 100]) {
      c.upTo(end).then((_) => said.add(end)).ignore();
    }
    expect(c.wanted, isTrue);
    c.reached(60);
    await pumpEventQueue();
    expect(said, [10, 60]);
    await c.upTo(30);
    c.finish();
    await c.done;
    await pumpEventQueue();
    expect(said, [10, 60, 100]);
    expect(c.wanted, isFalse);
  });

  test(
    'those who wait hear why it never comes, and so do later ones',
    () async {
      final c = GrowingCopy(File('song'), 100)..reached(10);
      final waits = expectLater(c.upTo(50), throwsStateError);
      c.fail(StateError('no'));
      c.fail(StateError('again'));
      await waits;
      await expectLater(c.upTo(5), throwsStateError);
    },
  );
}
