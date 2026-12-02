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

  test('the verdicts', () {
    for (final a in [true, false]) {
      expect(
        heavyVerdict(null, HeavyAway.homeOnly, automatic: a),
        HeavyVerdict.go,
      );
      expect(
        heavyVerdict(direct, HeavyAway.ask, automatic: a),
        HeavyVerdict.go,
      );
      expect(
        heavyVerdict(relayed, HeavyAway.always, automatic: a),
        HeavyVerdict.go,
      );
      expect(
        heavyVerdict(relayed, HeavyAway.ask, automatic: a),
        HeavyVerdict.ask,
      );
    }
    expect(
      heavyVerdict(mobile, HeavyAway.homeOnly, automatic: true),
      HeavyVerdict.wait,
    );
    expect(
      heavyVerdict(mobile, HeavyAway.homeOnly, automatic: false),
      HeavyVerdict.ask,
    );
  });

  test('the setting, and sizes from the Mac', () {
    expect(HeavyAway.parse(null), HeavyAway.ask);
    expect(HeavyAway.parse('home'), HeavyAway.homeOnly);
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
