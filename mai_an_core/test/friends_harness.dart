import 'dart:math';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/friends.dart';
import 'package:mai_an_core/household_logins.dart';

import 'sync_harness.dart';

/// Device keys by service: the loopback "network".
class LoopNet {
  final services = <String, FriendService>{};
  final down = <String>{};

  /// What crossed, for tests that check nothing else did.
  final sent = <(String from, String to, List<int> body)>[];
}

class LoopTransport implements FriendTransport {
  LoopTransport(this.net, this.self);
  final LoopNet net;
  final String self;

  @override
  Future<List<int>> request(
    String key,
    List<int> body, {
    String? relay,
  }) async {
    final s = net.services[key];
    if (s == null || net.down.contains(key)) {
      throw StateError('unreachable $key');
    }
    net.sent.add((self, key, body));
    return s.handle(self, body);
  }
}

String randomKey(Random r) =>
    hex(List<int>.generate(32, (_) => r.nextInt(256)));

/// One device of a household on the loopback network.
class FriendDev {
  FriendDev(this.dev, this.key, this.service);
  final Dev dev;
  final String key;
  final FriendService service;
  FriendStore get store => service.store;
}

/// A household: devices sharing a household key, synced with [sync].
class House {
  House(this.name, this.net, {required int seed}) : _r = Random(seed);
  final String name;
  final LoopNet net;
  final Random _r;
  final hk = HouseholdKey.generate();
  final devs = <FriendDev>[];
  int now = 1700000000000;

  FriendDev add(String devName, {DeviceRole role = DeviceRole.phone}) {
    final dev = Dev(devName, seed: devName.codeUnitAt(0));
    final key = randomKey(_r);
    final store = FriendStore(
      dev.cat,
      now: () => DateTime.fromMillisecondsSinceEpoch(now),
      random: _r,
    );
    final s = FriendService(store, transport: LoopTransport(net, key));
    net.services[key] = s;
    final d = FriendDev(dev, key, s);
    devs.add(d);
    store.registerDevice(dev.uid, key: key, role: role);
    return d;
  }

  void sync() => settle([for (final d in devs) d.dev]);

  /// Makes the identity on [d] (needs the household key) and a roster.
  Future<Roster> ready(FriendDev d) async {
    sync();
    final id = await d.store.ensureIdentity(hk);
    final r = await d.store.refreshRoster(id!, name);
    sync();
    return r ?? d.store.roster!;
  }

  void close() {
    for (final d in devs) {
      d.dev.close();
    }
  }
}
