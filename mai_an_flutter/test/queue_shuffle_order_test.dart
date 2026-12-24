import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/player/audio_handler.dart';

void main() {
  test('a source swapped in takes the old one\'s place in the shuffle '
      'order (5.0 D2.7)', () {
    final o = QueueShuffleOrder()..indices.addAll([2, 0, 3, 1]);
    // swapSource(0): the new source goes in at 0, beside the old one...
    o.beside = 0;
    o.insert(0, 1);
    expect(o.indices, [3, 0, 1, 4, 2]);
    expect(o.beside, isNull, reason: 'for one insert');
    // ...and the old one, now at 1, goes.
    o.removeRange(1, 2);
    expect(o.indices, [2, 0, 3, 1]);
  });

  test('swapping the last row keeps the order too', () {
    final o = QueueShuffleOrder()..indices.addAll([1, 3, 0, 2]);
    o.beside = 3;
    o.insert(3, 1);
    o.removeRange(4, 5);
    expect(o.indices, [1, 3, 0, 2]);
  });

  test('an insert behind a row plays right after it', () {
    final o = QueueShuffleOrder()..indices.addAll([2, 0, 3, 1]);
    o
      ..behind = 0
      ..insert(4, 1);
    expect(o.indices, [2, 0, 4, 3, 1]);
    expect(o.behind, isNull, reason: 'for one insert');
  });

  test('other inserts still go in at random', () {
    final o = QueueShuffleOrder()..indices.addAll([0, 1, 2]);
    o.insert(3, 2);
    expect(o.indices.toSet(), {0, 1, 2, 3, 4});
  });
}
