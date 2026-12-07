import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/known_computers.dart';

void main() {
  late Object? stored;
  late KnownComputers known;
  setUp(() {
    stored = null;
    known = KnownComputers(() => stored, (v) async => stored = v);
  });

  test('remembers, last used first; the same computer is replaced', () async {
    await known.remember(KnownComputer(token: 'a', name: 'Mac', last: 1));
    await known.remember(
      KnownComputer(
        token: 'b',
        name: 'Box',
        uid: 'u2',
        host: '10.0.0.2',
        last: 5,
      ),
    );
    expect([for (final k in known.all) k.name], ['Box', 'Mac']);

    // Connected again: what it doesn't say is kept.
    await known.remember(
      KnownComputer(
        token: 'b',
        name: 'Box',
        p2pMac: 'node',
        p2pRelay: 'r',
        last: 9,
      ),
    );
    final b = known.byToken('b')!;
    expect(
      (b.uid, b.host, b.p2pMac, b.p2pRelay, b.last),
      ('u2', '10.0.0.2', 'node', 'r', 9),
    );

    // Paired again (a new key, the same catalogue id): one entry.
    await known.remember(KnownComputer(token: 'c', name: 'Box', uid: 'u2'));
    expect([for (final k in known.all) k.token]..sort(), ['a', 'c']);
    expect(known.byToken('c')!.host, '10.0.0.2');
    expect(known.byToken('c')!.p2pMac, 'node');

    expect([for (final k in known.others('a')) k.token], ['c']);
    expect(await known.forget('a'), isTrue);
    expect(await known.forget('a'), isFalse);
    expect(known.all.single.token, 'c');
  });

  test('a broken pref is an empty list', () {
    stored = '{nope';
    expect(known.all, isEmpty);
    stored = 42;
    expect(known.all, isEmpty);
  });
}
