import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/household_logins.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

Map<String, Object?> sk(String user, [String password = 'secret']) => {
  'username': user,
  'password': password,
  'listen_port': 50300,
  'upload_slots_wifi': 2,
  'upload_slots_cellular': 1,
};

void main() {
  Dev device(String name) {
    final dev = Dev(name, seed: name.codeUnitAt(0));
    addTearDown(dev.close);
    return dev;
  }

  test('a login set once reads the same on every device holding the key', () {
    final phone = device('a'), mac = device('b'), server = device('c');
    final key = HouseholdKey.generate();
    expect(HouseholdLogins(phone.cat).write('soulseek', sk('me'), key), isTrue);
    settle([phone, server, mac]);
    expect(
      HouseholdLogins(mac.cat).read('soulseek', key)?['password'],
      'secret',
    );
    // The server relays it but holds no key: only sealed text.
    final cell = HouseholdLogins(server.cat).cell('soulseek')!;
    expect(cell.removed, isFalse);
    expect(cell.origin, phone.uid);
    expect(cell.sealed, isNot(contains('secret')));
    expect(HouseholdLogins(server.cat).read('soulseek', null), isNull);
    expect(
      HouseholdLogins(server.cat).read('soulseek', HouseholdKey.generate()),
      isNull,
    );
  });

  test('the same login again writes nothing; a removal reaches everyone', () {
    final phone = device('a'), mac = device('b');
    final key = HouseholdKey.generate();
    final here = HouseholdLogins(phone.cat);
    expect(here.write('soulseek', sk('x'), key), isTrue);
    expect(here.write('soulseek', sk('x'), key), isFalse);
    settle([phone, mac]);
    expect(HouseholdLogins(mac.cat).write('soulseek', null, key), isTrue);
    settle([phone, mac]);
    expect(here.cell('soulseek')!.removed, isTrue);
    expect(here.read('soulseek', key), isNull);
    expect(here.write('soulseek', null, key), isFalse);
  });

  test('newest change wins', () {
    final phone = device('a'), mac = device('b');
    final key = HouseholdKey.generate();
    HouseholdLogins(phone.cat).write('soulseek', sk('old'), key);
    settle([phone, mac]);
    HouseholdLogins(mac.cat).write('soulseek', sk('new'), key);
    settle([phone, mac]);
    expect(
      HouseholdLogins(phone.cat).read('soulseek', key)?['username'],
      'new',
    );
  });

  test('keys wrap for one token, and two keys settle on the older', () {
    final a = HouseholdKey.generate(now: DateTime(2026, 1, 1));
    final b = HouseholdKey.generate(now: DateTime(2026, 6, 1));
    final wrapped = a.wrapFor('token-1');
    expect(wrapped, isNot(contains(a.encode())));
    expect(HouseholdKey.unwrap(wrapped, 'token-1')?.id, a.id);
    expect(HouseholdKey.unwrap(wrapped, 'token-2'), isNull);
    expect(HouseholdKey.decode(a.encode())?.id, a.id);
    expect(HouseholdKey.decode('{"id":"x"}'), isNull);
    expect(HouseholdKey.keep(a, b), same(a));
    expect(HouseholdKey.keep(b, a), same(a));

    final dev = device('a');
    final logins = HouseholdLogins(dev.cat);
    logins.write('soulseek', sk('x'), b);
    expect(logins.reseal(b, a), 1);
    expect(logins.read('soulseek', a)?['username'], 'x');
    expect(logins.read('soulseek', b), isNull);
  });

  test('logins of services removed in 5.3 are cleared for everyone', () {
    final phone = device('a'), mac = device('b');
    // A Qobuz login sealed by a version before 5.3.
    final engine = phone.cat.sync! as SyncEngine;
    phone.cat.db.execute("UPDATE sync_state SET v = v + 1 WHERE k = 'seq'");
    phone.cat.db.execute(
      'INSERT INTO sync_log (origin,seq,entity,key,field,value,clock) '
      "SELECT ?,v,?,'qobuz','',?,? FROM sync_state WHERE k = 'seq'",
      [
        phone.uid,
        HouseholdLogins.entity,
        '{"k":"old","b":"sealed"}',
        engine.clock(),
      ],
    );
    settle([phone, mac]);
    expect(HouseholdLogins(mac.cat).cell('qobuz')!.removed, isFalse);
    expect(HouseholdLogins(mac.cat).dropRemoved(), 1);
    expect(HouseholdLogins(mac.cat).dropRemoved(), 0);
    settle([phone, mac]);
    expect(HouseholdLogins(phone.cat).cell('qobuz')!.removed, isTrue);
    expect(
      () => HouseholdLogins(
        phone.cat,
      ).write('qobuz', {}, HouseholdKey.generate()),
      throwsArgumentError,
    );
  });

  test('an invalid login is refused', () {
    final dev = device('a');
    expect(
      () => HouseholdLogins(
        dev.cat,
      ).write('soulseek', {'username': 1}, HouseholdKey.generate()),
      throwsFormatException,
    );
  });

  group('a phone\'s own copy (LoginMark, householdLoginStep)', () {
    HouseholdLoginCell cell(String clock, {bool removed = false}) =>
        HouseholdLoginCell(
          source: 'soulseek',
          clock: clock,
          origin: 'dev-b',
          keyId: removed ? null : 'k',
          sealed: removed ? null : 'x',
        );
    final a = loginHash('soulseek', sk('one'));
    final b = loginHash('soulseek', sk('two'));

    test('soulseek port and slots stay the phone\'s own', () {
      Map<String, Object?> skPort(int port) => {
        'username': 'u',
        'password': 'p',
        'listen_port': port,
        'upload_slots_wifi': 2,
        'upload_slots_cellular': 1,
      };
      expect(
        loginHash('soulseek', skPort(50300)),
        loginHash('soulseek', skPort(50400)),
      );
      expect(loginHash('soulseek', null), isNull);
      expect(loginHash('soulseek', sk('')), isNull);
      final m = LoginMark.fromJson(
        const LoginMark(hash: 'h', clock: 'c').toJson(),
      )!;
      expect([m.hash, m.clock], ['h', 'c']);
    });

    test('first time: the household\'s wins, else a login here goes out', () {
      expect(
        householdLoginStep(
          localHash: a,
          last: null,
          cell: null,
          cellHash: null,
        ),
        LoginStep.publish,
      );
      expect(
        householdLoginStep(
          localHash: null,
          last: null,
          cell: null,
          cellHash: null,
        ),
        LoginStep.nothing,
      );
      expect(
        householdLoginStep(
          localHash: a,
          last: null,
          cell: cell('1', removed: true),
          cellHash: null,
        ),
        LoginStep.publish,
      );
      expect(
        householdLoginStep(
          localHash: a,
          last: null,
          cell: cell('1'),
          cellHash: b,
        ),
        LoginStep.apply,
      );
      expect(
        householdLoginStep(
          localHash: a,
          last: null,
          cell: cell('1'),
          cellHash: a,
        ),
        LoginStep.nothing,
      );
      expect(
        householdLoginStep(
          localHash: a,
          last: null,
          cell: cell('1'),
          cellHash: null,
        ),
        LoginStep.wait,
      );
    });

    test('later: a change here goes out, a newer one comes in', () {
      final last = LoginMark(hash: a, clock: '1');
      expect(
        householdLoginStep(
          localHash: b,
          last: last,
          cell: cell('1'),
          cellHash: a,
        ),
        LoginStep.publish,
      );
      expect(
        householdLoginStep(
          localHash: null,
          last: last,
          cell: cell('1'),
          cellHash: a,
        ),
        LoginStep.publish,
      );
      expect(
        householdLoginStep(
          localHash: a,
          last: last,
          cell: cell('1'),
          cellHash: a,
        ),
        LoginStep.nothing,
      );
      expect(
        householdLoginStep(
          localHash: a,
          last: last,
          cell: cell('2'),
          cellHash: b,
        ),
        LoginStep.apply,
      );
      expect(
        householdLoginStep(
          localHash: a,
          last: last,
          cell: cell('2', removed: true),
          cellHash: null,
        ),
        LoginStep.remove,
      );
      expect(
        householdLoginStep(
          localHash: a,
          last: last,
          cell: cell('2'),
          cellHash: null,
        ),
        LoginStep.wait,
      );
      expect(
        householdLoginStep(
          localHash: null,
          last: const LoginMark(),
          cell: cell('2', removed: true),
          cellHash: null,
        ),
        LoginStep.nothing,
      );
    });
  });
}
