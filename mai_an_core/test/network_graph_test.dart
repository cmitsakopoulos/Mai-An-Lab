// 5.1 N4: the household as a graph, from the device looking.
import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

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

  test('music: songs per device, only here, shared by pairs', () {
    // One catalogue holds every device's file rows.
    final cat = a.cat;
    int locOf(String dev) {
      final l = cat.ensureLocation(uid: 'loc-$dev', kind: 'folder', name: dev);
      a.db.execute('UPDATE locations SET device = ? WHERE id = ?', [dev, l]);
      return l;
    }

    final x = locOf('x'), y = locOf('y'), z = locOf('z');
    int file(int loc, String path, String t) =>
        cat.addFile(loc, path, tags: tags(t)).songId;
    void sameSong(int keep, int other) {
      a.db.execute('UPDATE files SET song_id = ? WHERE song_id = ?', [
        keep,
        other,
      ]);
      a.db.execute('DELETE FROM songs WHERE id = ?', [other]);
    }

    file(x, '/x/1.flac', 'One');
    final two = file(x, '/x/2.flac', 'Two');
    sameSong(two, file(y, '/y/2.flac', 'Two b'));
    sameSong(two, file(z, '/z/2.flac', 'Two c'));
    file(y, '/y/3.flac', 'Three');
    final m = musicSpread(cat);
    expect(m.songs, {'x': 2, 'y': 2, 'z': 1});
    expect(m.onlyHere, {'x': 1, 'y': 1});
    expect(m.shared[MusicSpread.pairKey('x', 'y')], 1);
    expect(m.shared[MusicSpread.pairKey('z', 'y')], 1);
    expect(m.shared[MusicSpread.pairKey('x', 'z')], 1);
  });

  test('sync: changes a device had not seen when it last said', () {
    final before = a.engine.vector();
    expect(changesNotSeen(a.cat, a.engine.vector()), 0);
    a.addSong('/a/1.flac', tags('One'));
    final n = changesNotSeen(a.cat, before);
    expect(n, greaterThan(0));
    pull(b, a);
    expect(changesNotSeen(a.cat, b.engine.vector()), 0);

    // A device's note that it is there is no change of anybody's.
    final seen = a.engine.vector();
    a.cat.db.execute(
      "UPDATE sync_log SET seq = seq + 1, entity = 'friend_device' "
      'WHERE id = (SELECT id FROM sync_log ORDER BY seq DESC LIMIT 1)',
    );
    expect(changesNotSeen(a.cat, seen), 0);
  });

  test('nodes and edges from the device looking, with lens data', () {
    a.addSong('/a/1.flac', tags('One'));
    settle([a, b, c]);
    DeviceRecord rec(String uid, String name, DeviceRole role) => DeviceRecord(
      uid: uid,
      name: name,
      kind: role == DeviceRole.phone ? 'phone' : 'mac',
      role: role,
    );
    final g = buildGraph(
      here: b.uid,
      devices: [
        rec(a.uid, 'Pixel', DeviceRole.phone),
        rec(b.uid, 'MacBook', DeviceRole.companion),
        rec(c.uid, 'Server', DeviceRole.server),
      ],
      extra: [rec('dev-x', 'Old phone', DeviceRole.phone)],
      links: [
        LinkFact(a.uid, path: LinkPath.relay, rttMs: 41, relay: 'euc1'),
        LinkFact(c.uid, path: LinkPath.lan, rttMs: 2),
      ],
      flows: [
        Flow(a.uid, what: 'transfer', toThem: true, bytesPerSecond: 1e6),
        Flow(a.uid, what: 'stream', toThem: false, bytesPerSecond: 5e5),
        Flow(c.uid, what: 'sync', toThem: true, rows: 12),
      ],
      wakeable: {'dev-x'},
      music: musicSpread(b.cat),
      sync: {a.uid: (behind: 3, at: DateTime(2026))},
    ).toJson();
    final nodes = g['nodes'] as List;
    expect(
      [for (final n in nodes) (n as Map)['state']],
      ['here', 'asleep', 'up', 'up'],
    );
    expect((nodes[0] as Map)['uid'], b.uid);
    expect((nodes[1] as Map)['name'], 'Old phone');
    final pixel = nodes[2] as Map;
    expect(pixel['songs'], 1);
    expect(pixel['only_here'], 1);
    expect(pixel['behind'], 3);
    final edges = g['edges'] as List;
    expect(edges, hasLength(3));
    final toPixel = edges.firstWhere((e) => (e as Map)['b'] == a.uid) as Map;
    expect(toPixel['path'], 'relay');
    expect(toPixel['relay'], 'euc1');
    expect(toPixel['rate'], 1.5e6);
    expect((toPixel['flows'] as List), hasLength(2));
    final toServer = edges.firstWhere((e) => (e as Map)['b'] == c.uid) as Map;
    expect(toServer['flows'], [
      {'what': 'sync', 'to_them': true, 'rows': 12},
    ]);
    final toOld = edges.firstWhere((e) => (e as Map)['b'] == 'dev-x') as Map;
    expect(toOld['path'], 'asleep');
    expect(toOld.containsKey('rtt_ms'), isFalse);
  });
}
