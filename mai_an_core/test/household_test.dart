import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

void main() {
  test('each device says who it is; every device holds every record', () {
    final a = Dev('a'), b = Dev('b'), c = Dev('c');
    addTearDown(() {
      for (final d in [a, b, c]) {
        d.close();
      }
    });
    final t = DateTime(2026, 12, 10, 12);
    expect(
      sayWhoIAm(
        b.cat,
        uid: b.uid,
        name: 'Box',
        kind: 'mac',
        role: DeviceRole.server,
        addrs: ['192.168.1.9:8945'],
        remote: 'node-b',
        now: t,
      ),
      isTrue,
    );
    sayWhoIAm(
      a.cat,
      uid: a.uid,
      name: 'Pixel',
      kind: 'phone',
      role: DeviceRole.phone,
      now: t,
    );
    // b → a → c: a record passes on through a device that is not its own.
    pull(a, b);
    pull(c, a);
    final box = deviceRecord(c.cat, b.uid)!;
    expect(box.name, 'Box');
    expect(box.role, DeviceRole.server);
    expect(box.addrs, ['192.168.1.9:8945']);
    expect(box.remote, 'node-b');
    expect(box.seen, t);
    expect(box.can, {DeviceCan.send, DeviceCan.analyse});
    expect(box.plays, isFalse);
    final pixel = deviceRecord(c.cat, a.uid)!;
    expect(pixel.role, DeviceRole.phone);
    expect(pixel.plays, isTrue);
    expect(
      householdDevices(c.cat).map((d) => d.uid),
      containsAll([a.uid, b.uid]),
    );
    expect(box.toJson(), isNot(contains('key')));
    expect(DeviceRecord.fromJson(box.toJson()).toJson(), box.toJson());
  });

  test('the same record again logs nothing; seen refreshes hourly', () {
    final a = Dev('a'), b = Dev('b');
    addTearDown(() {
      for (final d in [a, b]) {
        d.close();
      }
    });
    final t = DateTime(2026, 12, 10, 12);
    void say(DateTime now, {DeviceRole role = DeviceRole.companion}) =>
        sayWhoIAm(
          b.cat,
          uid: b.uid,
          name: 'Studio',
          kind: 'mac',
          role: role,
          addrs: ['10.0.0.2:8945'],
          now: now,
        );
    say(t);
    pull(a, b);
    final v = b.engine.vector()[b.uid];
    expect(
      sayWhoIAm(
        b.cat,
        uid: b.uid,
        name: 'Studio',
        kind: 'mac',
        role: DeviceRole.companion,
        addrs: ['10.0.0.2:8945'],
        now: t.add(const Duration(minutes: 5)),
      ),
      isFalse,
    );
    expect(b.engine.vector()[b.uid], v);
    say(t.add(const Duration(hours: 2)));
    expect(b.engine.vector()[b.uid], greaterThan(v!));
    // A new role reaches the others.
    say(t.add(const Duration(hours: 2, minutes: 1)), role: DeviceRole.server);
    pull(a, b);
    expect(deviceRecord(a.cat, b.uid)!.role, DeviceRole.server);
  });

  test('a record a 4.5 device made (name and kind only) reads plainly', () {
    final a = Dev('a'), b = Dev('b');
    addTearDown(() {
      for (final d in [a, b]) {
        d.close();
      }
    });
    pull(a, b);
    final r = deviceRecord(a.cat, b.uid)!;
    expect(r.name, 'Device b');
    expect(r.role, DeviceRole.companion);
    expect(r.addrs, isEmpty);
    expect(r.can, isEmpty);
    expect(r.plays, isFalse, reason: 'it never said it plays');
    expect(deviceRecord(a.cat, a.uid)!.role, DeviceRole.phone);
  });
}
