import 'dart:io';

import 'package:mai_an_core/link_journal.dart';
import 'package:test/test.dart';

import '../src/link_watch.dart';

void main() {
  test('records path changes, network changes and sleep', () async {
    final j = LinkJournal();
    var status = <String, Object?>{};
    var addrs = ['en0 192.168.1.5'];
    final w = LinkWatch(
      j,
      tunnelStatus: () => status,
      interfaces: () async => [
        for (final a in addrs) _Iface(a.split(' ')[0], a.split(' ')[1]),
      ],
    );
    var t = DateTime(2026, 12, 10, 12);
    await w.tick(t);
    expect(j.events.map((e) => e.kind), ['net']);
    status = {
      'connected': true,
      'path': {
        'selected': {'kind': 'relay', 'rtt_ms': 88.0},
      },
    };
    t = t.add(const Duration(seconds: 2));
    await w.tick(t);
    expect(j.events.last.kind, 'path');
    expect(j.events.last.data['kind'], 'relay');
    expect(j.events.last.data['was'], 'none');
    // Same path again: nothing new.
    t = t.add(const Duration(seconds: 2));
    await w.tick(t);
    expect(j.events.length, 2);
    // The computer slept for a minute, and woke on another network.
    status = {
      'connected': true,
      'path': {
        'selected': {'kind': 'ip', 'rtt_ms': 4.0},
      },
    };
    addrs = ['en0 10.0.0.7'];
    for (var i = 0; i < 3; i++) {
      t = t.add(Duration(seconds: i == 0 ? 60 : 2));
      await w.tick(t);
    }
    final kinds = j.events.map((e) => e.kind).toList();
    expect(kinds, containsAllInOrder(['sleep', 'path']));
    expect(j.events.firstWhere((e) => e.kind == 'sleep').data['gap_ms'], 60000);
    expect(j.events.lastWhere((e) => e.kind == 'path').data['kind'], 'direct');
    expect(j.events.last.kind, 'net');
    expect(j.events.last.data['ifaces'], ['en0 10.0.0.7']);
  });

  test('live links are journalled with how they came and ended', () {
    final j = LinkJournal();
    final w = LinkWatch(j, tunnelStatus: () => const {});
    w.liveUp('Pixel', 'remote');
    w.liveUp('Pixel', '127.0.0.1', replaced: true);
    w.liveDown('Pixel', '192.168.1.9', 1000, 'screen off');
    w.liveDown('Pixel', '192.168.1.9', null, null);
    expect(j.events.map((e) => e.data['via']), [
      'remote',
      'cable',
      'wifi',
      'wifi',
    ]);
    expect(j.events[1].data['replaced'], true);
    expect(j.events[2].data['reason'], 'screen off');
    expect(j.events[3].data.containsKey('code'), isFalse);
  });

  test('a network change or a wake tells the friend endpoint', () async {
    final j = LinkJournal();
    var addrs = ['en0 192.168.1.5'];
    final calls = <bool>[];
    final w = LinkWatch(
      j,
      tunnelStatus: () => const {},
      interfaces: () async => [
        for (final a in addrs) _Iface(a.split(' ')[0], a.split(' ')[1]),
      ],
    )..onNetwork = ({required online}) => calls.add(online);
    var t = DateTime(2026, 12, 10, 12);
    Future<void> look([Duration d = const Duration(seconds: 2)]) async {
      t = t.add(d);
      await w.tick(t);
    }

    // The first look is where things start, not a change.
    await w.tick(t);
    expect(calls, isEmpty);
    // Five looks later the list is read again: the same, nothing to say.
    for (var i = 0; i < 5; i++) {
      await look();
    }
    expect(calls, isEmpty);
    // Off the Wi-Fi: told, offline.
    addrs = [];
    for (var i = 0; i < 5; i++) {
      await look();
    }
    expect(calls, [false]);
    // On another network: told, online.
    addrs = ['en0 10.0.0.7'];
    for (var i = 0; i < 5; i++) {
      await look();
    }
    expect(calls, [false, true]);
    // The computer slept a minute (same network): told once.
    await look(const Duration(minutes: 1));
    expect(calls, [false, true, true]);
  });

  test('5.1 N1: tunnel events replace looking at its status', () async {
    final j = LinkJournal();
    var looked = 0;
    final w = LinkWatch(
      j,
      tunnelStatus: () {
        looked++;
        return const {};
      },
      interfaces: () async => const [],
    );
    final t = DateTime(2026, 12, 10, 12);
    await w.tick(t);
    expect(looked, 1);
    w.tunnelEvent({
      'kind': 'path.selected',
      'peer': 'a' * 64,
      'path': 'direct',
      'addr': '192.168.1.9:51820',
      'rtt_ms': 3.2,
      'seq': 4,
      'at': 1,
    });
    await w.tick(t.add(const Duration(seconds: 2)));
    expect(looked, 1, reason: 'events now');
    final e = j.events.last;
    expect(e.kind, 'p2p.path.selected');
    expect(e.data, {
      'peer': 'aaaaaaaaaa',
      'path': 'direct',
      'addr': '192.168.1.9:51820',
      'rtt_ms': 3.2,
    });
  });
}

class _Iface implements NetworkInterface {
  _Iface(this.name, String ip) : addresses = [InternetAddress(ip)];
  @override
  final String name;
  @override
  final List<InternetAddress> addresses;
  @override
  int get index => 0;
}
