import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

/// Forgetting a device: it leaves every device's catalogue, with the copies
/// it held, and is back as it was once it is paired again.
void main() {
  late Dev a, b, c;
  setUp(() {
    a = Dev('a', seed: 1);
    b = Dev('b', seed: 2);
    c = Dev('c', seed: 3);
  });
  tearDown(() {
    for (final d in [a, b, c]) {
      d.close();
    }
  });

  Map<String, Object?> tags(String t) => {
    'title': t,
    'artist': 'Y',
    'album': 'Z',
  };
  List<String> devices(Dev d) => [
    for (final r in householdDevices(d.cat)) r.uid,
  ];
  int filesOf(Dev d, String loc) =>
      d.db.select(
            'SELECT COUNT(*) AS n FROM files f '
            'JOIN locations l ON l.id = f.location_id WHERE l.uid = ?',
            [loc],
          ).first['n']
          as int;

  test('it goes everywhere, its songs and plays stay, and it can return', () {
    final only = a.addSong('/a/only.flac', tags('Only there'));
    a.cat.recordPlay(only, at: 500, event: 'completed');
    b.addSong('/b/1.flac', tags('Here too'));
    settle([a, b, c]);
    final before = dump(b);
    final uid = a.uidOf(only);

    b.setNow(5000);
    expect(b.engine.setDeviceGone(a.uid, gone: true), isTrue);
    expect(b.engine.setDeviceGone(a.uid, gone: true), isFalse);
    pull(c, b);
    for (final d in [b, c]) {
      expect(devices(d), unorderedEquals([b.uid, c.uid]));
      expect(filesOf(d, 'loc-a'), 0);
      expect(d.songId(uid), isNotNull, reason: 'the song stays listed');
      expect(d.db.select('SELECT 1 FROM plays'), isNotEmpty);
      final g = d.engine.goneDevices().single;
      expect(
        (g.uid, g.name, g.kind, g.at.millisecondsSinceEpoch),
        (a.uid, 'Device a', 'phone', 5000),
      );
    }

    // What it does meanwhile, passed on by someone, doesn't bring it back.
    a.setNow(6000);
    a.addSong('/a/later.flac', tags('Later'));
    sayWhoIAm(
      a.cat,
      uid: a.uid,
      name: 'Device a',
      kind: 'phone',
      role: DeviceRole.phone,
    );
    settle([a, b, c]);
    expect(devices(b), isNot(contains(a.uid)));
    expect(filesOf(b, 'loc-a'), 0);
    // To itself it is still there.
    expect(devices(a), contains(a.uid));
    expect(filesOf(a, 'loc-a'), 2);

    // Paired again: back with all it holds.
    b.setNow(7000);
    expect(b.engine.setDeviceGone(a.uid, gone: false), isTrue);
    settle([a, b, c]);
    for (final d in [b, c]) {
      expect(devices(d), contains(a.uid));
      expect(filesOf(d, 'loc-a'), 2);
      expect(d.engine.goneDevices(), isEmpty);
      expect(dump(d), dump(a));
    }
    expect(
      (dump(b)['songs'] as Map).keys,
      containsAll((before['songs'] as Map).keys),
    );
  });

  test('a copy it held no longer counts for Free up space', () {
    a.addSong('/a/1.flac', tags('One'));
    settle([a, b]);
    b.addSong('/b/1.flac', tags('One'));
    settle([a, b]);
    expect(freeUpOrder(b.cat, device: b.uid), hasLength(1));
    b.engine.setDeviceGone(a.uid, gone: true);
    expect(freeUpOrder(b.cat, device: b.uid), isEmpty);
  });

  test('a build that only relayed the word acts on it once it can', () {
    a.addSong('/a/1.flac', tags('One'));
    settle([a, b, c]);
    b.engine.setDeviceGone(a.uid, gone: true);
    // As an older build: the word is in the log, and nothing was done.
    final rows = b.engine.pull(c.engine.vector(), limit: 1000);
    for (final r in rows) {
      c.db.execute(
        'INSERT OR REPLACE INTO sync_log '
        '(origin, seq, entity, key, field, value, clock) '
        'VALUES (?, ?, ?, ?, ?, ?, ?)',
        [r.origin, r.seq, r.entity, r.key, r.field, r.value, r.clock],
      );
    }
    c.db.execute("DELETE FROM sync_state WHERE k = 'device_gone_read'");
    expect(devices(c), contains(a.uid));
    SyncEngine.attach(c.cat);
    expect(devices(c), isNot(contains(a.uid)));
    expect(filesOf(c, 'loc-a'), 0);
  });

  test('never itself, and never one it has not heard of', () {
    expect(b.engine.setDeviceGone(b.uid, gone: true), isFalse);
    expect(b.engine.setDeviceGone('nobody', gone: true), isFalse);
    settle([a, b]);
    b.engine.setDeviceGone(a.uid, gone: true);
    settle([a, b]);
    expect(devices(a), contains(a.uid));
    expect(a.engine.isDeviceGone(a.uid), isFalse);
    expect(a.engine.goneDevices(), isEmpty);
  });
}
