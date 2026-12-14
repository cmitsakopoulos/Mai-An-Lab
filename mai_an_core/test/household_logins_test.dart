import 'package:mai_an_core/household_logins.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

const qobuz = {
  'use_auth_token': false,
  'email_or_userid': 'me@example.com',
  'password_or_token': 'secret',
  'app_id': '',
  'secrets': <String>[],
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
    expect(HouseholdLogins(phone.cat).write('qobuz', qobuz, key), isTrue);
    settle([phone, server, mac]);
    expect(
      HouseholdLogins(mac.cat).read('qobuz', key)?['password_or_token'],
      'secret',
    );
    // The server relays it but holds no key: only sealed text.
    final cell = HouseholdLogins(server.cat).cell('qobuz')!;
    expect(cell.removed, isFalse);
    expect(cell.origin, phone.uid);
    expect(cell.sealed, isNot(contains('secret')));
    expect(HouseholdLogins(server.cat).read('qobuz', null), isNull);
    expect(
      HouseholdLogins(server.cat).read('qobuz', HouseholdKey.generate()),
      isNull,
    );
  });

  test('the same login again writes nothing; a removal reaches everyone', () {
    final phone = device('a'), mac = device('b');
    final key = HouseholdKey.generate();
    final here = HouseholdLogins(phone.cat);
    expect(here.write('deezer', {'arl': 'x'}, key), isTrue);
    expect(here.write('deezer', {'arl': 'x'}, key), isFalse);
    settle([phone, mac]);
    expect(HouseholdLogins(mac.cat).write('deezer', null, key), isTrue);
    settle([phone, mac]);
    expect(here.cell('deezer')!.removed, isTrue);
    expect(here.read('deezer', key), isNull);
    expect(here.write('deezer', null, key), isFalse);
  });

  test('newest change wins', () {
    final phone = device('a'), mac = device('b');
    final key = HouseholdKey.generate();
    HouseholdLogins(phone.cat).write('deezer', {'arl': 'old'}, key);
    settle([phone, mac]);
    HouseholdLogins(mac.cat).write('deezer', {'arl': 'new'}, key);
    settle([phone, mac]);
    expect(HouseholdLogins(phone.cat).read('deezer', key)?['arl'], 'new');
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
    logins.write('deezer', {'arl': 'x'}, b);
    expect(logins.reseal(b, a), 1);
    expect(logins.read('deezer', a)?['arl'], 'x');
    expect(logins.read('deezer', b), isNull);
  });

  test('an invalid login is refused', () {
    final dev = device('a');
    expect(
      () => HouseholdLogins(
        dev.cat,
      ).write('qobuz', {'email_or_userid': 1}, HouseholdKey.generate()),
      throwsFormatException,
    );
  });

  group('a phone\'s own copy (LoginMark, householdLoginStep)', () {
    HouseholdLoginCell cell(String clock, {bool removed = false}) =>
        HouseholdLoginCell(
          source: 'deezer',
          clock: clock,
          origin: 'dev-b',
          keyId: removed ? null : 'k',
          sealed: removed ? null : 'x',
        );
    final a = loginHash('deezer', const {'arl': 'one'});
    final b = loginHash('deezer', const {'arl': 'two'});

    test('soulseek port and slots stay the phone\'s own', () {
      Map<String, Object?> sk(int port) => {
        'username': 'u',
        'password': 'p',
        'listen_port': port,
        'upload_slots_wifi': 2,
        'upload_slots_cellular': 1,
      };
      expect(
        loginHash('soulseek', sk(50300)),
        loginHash('soulseek', sk(50400)),
      );
      expect(loginHash('deezer', null), isNull);
      expect(loginHash('deezer', const {'arl': ''}), isNull);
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
