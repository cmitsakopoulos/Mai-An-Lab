import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/search/stable_order.dart';

List<Map<String, Object?>> rows(List<String> ids) => [
  for (final id in ids) {'id': id},
];
List<String> ids(List<Map<String, Object?>> rows) => [
  for (final r in rows) '${r['id']}',
];

void main() {
  test('first answer: the plain ranking', () {
    final s = StableOrder();
    expect(ids(s.arrange(rows(['b', 'a']), hold: true)), ['b', 'a']);
    expect(s.pending, 0);
  });

  test('while holding, shown rows stay put; worse rows join at the end; '
      'better ones wait', () {
    final s = StableOrder()..arrange(rows(['c', 'e']), hold: true);
    // New ranking: a and d beat e; f is last.
    final out = s.arrange(rows(['a', 'c', 'd', 'e', 'f']), hold: true);
    expect(ids(out), ['c', 'e', 'f']);
    expect(s.pending, 2, reason: 'a and d rank above e');
    // Same input again: nothing moves (idempotent redraws).
    expect(ids(s.arrange(rows(['a', 'c', 'd', 'e', 'f']), hold: true)), [
      'c',
      'e',
      'f',
    ]);
  });

  test('show (release) or the end of the search re-sorts once', () {
    final s = StableOrder()..arrange(rows(['c', 'e']), hold: true);
    s.arrange(rows(['a', 'c', 'e']), hold: true);
    expect(s.pending, 1);
    s.release();
    expect(ids(s.arrange(rows(['a', 'c', 'e']), hold: true)), ['a', 'c', 'e']);
    expect(s.pending, 0);
    expect(ids(s.arrange(rows(['e', 'a', 'c']), hold: false)), ['e', 'a', 'c']);
  });

  test('a shown row filtered out just goes', () {
    final s = StableOrder()..arrange(rows(['a', 'b', 'c']), hold: true);
    expect(ids(s.arrange(rows(['a', 'c']), hold: true)), ['a', 'c']);
  });

  test('2,000 rows streaming in 50 answers: shown rows never move', () {
    final s = StableOrder();
    final all = [for (var i = 0; i < 2000; i++) 'r$i'];
    var shown = <String>[];
    for (var k = 1; k <= 50; k++) {
      // Each answer adds 40 rows spread through the ranking.
      final have = [
        for (var i = 0; i < 2000; i++)
          if (i % 50 < k) all[i],
      ];
      final out = ids(s.arrange(rows(have), hold: true));
      expect(out.take(shown.length), shown);
      shown = out;
    }
    expect(s.pending + shown.length, 2000);
  });
}
