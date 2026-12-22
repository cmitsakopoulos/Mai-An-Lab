import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/link_cost.dart';

void main() {
  const relayed = LinkCost(relayed: true, metered: false);
  const mobile = LinkCost(relayed: false, metered: true);
  const direct = LinkCost(relayed: false, metered: false);

  test('what it says', () {
    expect(relayed.notice(52 << 20), 'About 52.0 MB, through a relay.');
    expect(mobile.notice(null), 'On mobile data.');
    expect(
      const LinkCost(relayed: true, metered: true).notice(0),
      'Through a relay, on mobile data.',
    );
    expect(direct.costly, isFalse);
  });

  test('one rule (5.3 C5): what runs by itself waits, what you start asks', () {
    for (final a in [true, false]) {
      expect(heavyVerdict(null, automatic: a), HeavyVerdict.go);
      expect(heavyVerdict(direct, automatic: a), HeavyVerdict.go);
    }
    for (final c in [relayed, mobile]) {
      expect(heavyVerdict(c, automatic: true), HeavyVerdict.wait);
      expect(heavyVerdict(c, automatic: false), HeavyVerdict.ask);
    }
  });

  test('sizes from the Mac', () {
    expect(
      transfersSize([
        {'size': 3},
        {'size': 4},
      ]),
      7,
    );
    expect(
      transfersSize([
        {'size': 3},
        {},
      ]),
      isNull,
    );
  });
}
