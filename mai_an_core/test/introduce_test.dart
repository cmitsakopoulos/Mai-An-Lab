import 'dart:convert';

import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

/// Joining once (5.3 H2): a device writes the hash of a key for each computer
/// it isn't paired with, and it reaches them through the others.
void main() {
  late Dev phone, laptop, server;
  setUp(() {
    phone = Dev('phone', seed: 1);
    laptop = Dev('laptop', seed: 2);
    server = Dev('server', seed: 3);
    for (final d in [laptop, server]) {
      sayWhoIAm(
        d.cat,
        uid: d.uid,
        name: d.name,
        kind: 'mac',
        role: DeviceRole.companion,
        can: {...canFor(DeviceRole.companion), DeviceCan.joins},
      );
    }
  });
  tearDown(() {
    for (final d in [phone, laptop, server]) {
      d.close();
    }
  });

  WaitingKeys keysIn(Map<String, Object?> store) => WaitingKeys(
    // As settings give it back: through JSON.
    () => store['k'] == null ? null : jsonDecode(store['k']! as String),
    (v) => store['k'] = jsonEncode(v),
  );

  test('a computer hears of a phone through another computer', () {
    settle([laptop, server]);
    pull(phone, laptop); // the phone was paired with the laptop only
    final store = <String, Object?>{}, keys = keysIn(store);
    final at = keys.knockAt(
      householdDevices(phone.cat),
      self: phone.uid,
      have: {laptop.uid},
    );
    expect(at.keys, [server.uid]);
    expect(phone.engine.knock(server.uid, at[server.uid]), isTrue);
    expect(phone.engine.knock(server.uid, at[server.uid]), isFalse);

    pull(laptop, phone);
    expect(laptop.engine.knocks(), isEmpty, reason: 'not for the laptop');
    pull(server, laptop);
    final k = server.engine.knocks().single;
    expect((k.uid, k.name), (phone.uid, 'Device phone'));
    expect(k.hash, deviceKeyHash(keys.all[server.uid]!));

    // The key itself is in no database.
    for (final d in [phone, laptop, server]) {
      expect(
        d.db.select('SELECT 1 FROM sync_log WHERE instr(value, ?) > 0', [
          keys.all[server.uid],
        ]),
        isEmpty,
      );
    }
    // Asked again it is the same key, until the computer let it in.
    expect(
      keys.knockAt(
        householdDevices(phone.cat),
        self: phone.uid,
        have: {laptop.uid},
      ),
      at,
    );
    keys.drop(server.uid);
    expect(keys.all, isEmpty);
    phone.engine.knock(server.uid, null);
    settle([phone, laptop, server]);
    expect(server.engine.knocks(), isEmpty);
  });

  test('only at computers that let devices in, and not the unpaired', () {
    sayWhoIAm(
      server.cat,
      uid: server.uid,
      name: 'server',
      kind: 'mac',
      role: DeviceRole.server,
      can: canFor(DeviceRole.server), // an older version
    );
    settle([phone, laptop, server]);
    final all = householdDevices(phone.cat);
    expect(keysIn({}).knockAt(all, self: phone.uid).keys, [laptop.uid]);
    final store = <String, Object?>{}, keys = keysIn(store);
    keys.knockAt(all, self: phone.uid);
    expect(keys.knockAt(all, self: phone.uid, not: {laptop.uid}), isEmpty);
    expect(keys.all, isEmpty, reason: 'its key is dropped');
    // A computer never knocks at a phone, or at itself.
    expect(
      keysIn({}).knockAt(householdDevices(laptop.cat), self: laptop.uid),
      isEmpty,
    );
  });

  test('a forgotten device is not listened to, until it is paired again', () {
    settle([phone, laptop, server]);
    laptop.setNow(5000);
    laptop.engine.setDeviceGone(phone.uid, gone: true);
    pull(server, laptop);
    phone.setNow(9000);
    phone.engine.knock(server.uid, deviceKeyHash('k'));
    settle([phone, laptop, server]);
    expect(server.engine.knocks(), isEmpty);
    laptop.setNow(10000);
    laptop.engine.setDeviceGone(phone.uid, gone: false);
    settle([phone, laptop, server]);
    expect(server.engine.knocks().single.uid, phone.uid);
  });

  test('a device can ask for itself only, and with a hash', () {
    settle([phone, laptop, server]);
    phone.engine.knock(server.uid, 'not a hash');
    settle([phone, laptop, server]);
    expect(server.engine.knocks(), isEmpty);
    final hash = deviceKeyHash('k');
    phone.engine.knock(server.uid, hash);
    final row = phone.engine
        .pull(laptop.engine.vector(), limit: 100)
        .singleWhere((r) => r.field == 'knock:${server.uid}');
    server.engine.apply([
      SyncRow(
        origin: phone.uid,
        seq: row.seq,
        entity: 'device',
        key: laptop.uid, // says it is the laptop
        field: row.field,
        value: row.value,
        clock: row.clock,
      ),
    ]);
    expect(server.engine.knocks(), isEmpty);
  });
}
