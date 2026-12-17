// FriendsRuntime: the per-device glue the phone and the Companion share,
// over a loopback endpoint that enforces the gate like the Rust one.
import 'dart:math';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/friends.dart';
import 'package:mai_an_core/household_logins.dart';
import 'package:test/test.dart';

import 'friends_harness.dart';
import 'sync_harness.dart';

/// The loopback stand-in for maian_p2p's friend endpoint.
class LoopEndpoint implements FriendEndpointPort {
  LoopEndpoint(this.net, this.id, this.relayOnly, Map<String, Object?> g) {
    set(g);
  }

  final LoopNet2 net;
  @override
  final String id;
  final bool relayOnly;
  Set<String> allow = {};
  bool open = false;
  Future<List<int>> Function(String, List<int>)? handler;

  @override
  bool stopped = false;

  /// The library dropped the handle (maian_p2p_stop_all, say) and nobody
  /// has noticed yet: calls throw [FriendEndpointGone].
  bool gone = false;

  /// Takes the endpoint down underneath the runtime; [observed] as when
  /// the serve loop has already seen `{"stopped": true}`.
  void dropUnderneath({required bool observed}) {
    gone = true;
    stopped = observed;
    if (net.up[id] == this) net.up.remove(id);
  }

  @override
  void set(Map<String, Object?> gate) {
    if (gone) throw const FriendEndpointGone();
    allow = {for (final k in gate['allow']! as List) k as String};
    open = gate['open']! as bool;
  }

  @override
  void serve(Future<List<int>> Function(String, List<int>) h) {
    handler = h;
    net.up[id] = this;
  }

  @override
  Future<List<int>> request(String key, List<int> body, {String? relay}) async {
    if (gone) throw const FriendEndpointGone();
    final to = net.up[key];
    if (to == null || to.handler == null) throw StateError('unreachable');
    if (!to.allow.contains(id) && !to.open) throw StateError('refused');
    final reply = to.handler!(id, body);
    net.onDispatch?.call();
    return reply;
  }

  @override
  Future<void> stop() async {
    stopped = true;
    if (net.up[id] == this) net.up.remove(id);
  }
}

class LoopNet2 {
  final up = <String, LoopEndpoint>{};
  int starts = 0;

  /// When set, starting an endpoint fails with it.
  Object? failStart;

  /// Runs once a request reached the far handler, before it answers.
  void Function()? onDispatch;
}

class RtDev {
  RtDev(this.dev, this.rt);
  final Dev dev;
  final FriendsRuntime rt;
  FriendStore get store => rt.store;
}

class RtHouse {
  RtHouse(this.name, this.net, int seed) : _r = Random(seed);
  final String name;
  final LoopNet2 net;
  final Random _r;
  final hk = HouseholdKey.generate();
  final devs = <RtDev>[];
  int now = 1700000000000;

  RtDev add(
    String devName, {
    DeviceRole role = DeviceRole.phone,
    bool invitationsOnly = false,
    bool Function()? hasKey,
  }) {
    final dev = Dev(devName, seed: devName.codeUnitAt(0) + _r.nextInt(1000));
    final key = randomKey(_r);
    final store = FriendStore(
      dev.cat,
      now: () => DateTime.fromMillisecondsSinceEpoch(now),
      random: _r,
    );
    final rt = FriendsRuntime(
      store: store,
      deviceKey: key,
      role: role,
      householdKey: () =>
          role == DeviceRole.server || hasKey?.call() == false ? null : hk,
      invitationsOnly: invitationsOnly,
      start: ({required allow, required open, required relayOnly}) async {
        if (net.failStart case final e?) throw e;
        net.starts++;
        return LoopEndpoint(net, key, relayOnly, {
          'allow': allow,
          'open': open,
        });
      },
    );
    store.householdName = name;
    final d = RtDev(dev, rt);
    devs.add(d);
    return d;
  }

  void sync() => settle([for (final d in devs) d.dev]);

  /// Every device ticks, then the household syncs, twice (so a roster
  /// signed on one device reaches the rest).
  Future<void> settleAll() async {
    for (var i = 0; i < 2; i++) {
      for (final d in devs) {
        await d.rt.tick();
      }
      sync();
    }
  }

  Future<void> close() async {
    for (final d in devs) {
      await d.rt.close();
      d.dev.close();
    }
  }
}

void main() {
  late LoopNet2 net;
  late RtHouse a, b;

  setUp(() {
    net = LoopNet2();
    a = RtHouse('Ana', net, 1);
    b = RtHouse('Ben', net, 2);
  });
  tearDown(() async {
    await a.close();
    await b.close();
  });

  test('the endpoint runs only with friends or an invite showing', () async {
    final ap = a.add('a'), bp = b.add('b');
    await a.settleAll();
    await b.settleAll();
    expect(ap.rt.running, isFalse);
    expect(net.starts, 0);

    final link = await bp.rt.invite();
    expect(bp.rt.running, isTrue);
    final f = await ap.rt.add(link);
    expect(f.state, FriendState.pendingOut);
    expect(ap.rt.running, isTrue);

    final asked = bp.store.friends.single;
    expect(asked.state, FriendState.pendingIn);
    await bp.rt.accept(asked.identity);
    expect(ap.store.friends.single.state, FriendState.friend);

    // The invite closes; friends keep the endpoint up.
    await bp.rt.closeInvite();
    expect(bp.rt.running, isTrue);

    await bp.rt.remove(asked.identity);
    expect(bp.rt.running, isFalse);
    // Ana's side is now refused at the gate.
    await expectLater(
      ap.rt.service.hello(ap.store.friends.single),
      throwsA(isA<FriendUnreachable>()),
    );
  });

  test('the server joins the roster but cannot invite or sign', () async {
    final as = a.add('s', role: DeviceRole.server);
    final ap = a.add('a');
    await a.settleAll();
    expect(as.rt.canSign, isFalse);
    expect(as.store.roster!.hasDevice(as.rt.deviceKey), isTrue);
    expect(as.store.roster!.hasDevice(ap.rt.deviceKey), isTrue);
    await expectLater(as.rt.invite(), throwsA(isA<StateError>()));
    // The phone's invite names the phone, not the server dialed first.
    final link = await ap.rt.invite();
    expect(FriendInvite.parse(link)!.device, ap.rt.deviceKey);
  });

  test('a device leaving suggests rotation; rotating moves friends', () async {
    final ap = a.add('a'), ac = a.add('c', role: DeviceRole.companion);
    final bp = b.add('b');
    await a.settleAll();
    await b.settleAll();
    await ap.rt.add(await bp.rt.invite());
    await bp.rt.accept(bp.store.friends.single.identity);
    b.sync();
    a.sync();
    final oldId = ap.store.identityPublic!;

    ap.store.removeDevice(ac.dev.uid);
    await ac.rt.close();
    a.devs.remove(ac);
    ac.dev.close();
    a.now += 1000;
    await a.settleAll();
    expect(ap.rt.toJson()['rotate_suggested'], isTrue);
    expect(ap.store.roster!.hasDevice(ac.rt.deviceKey), isFalse);

    await ap.rt.rotate();
    expect(ap.rt.toJson()['rotate_suggested'], isFalse);
    expect(ap.store.identityPublic, isNot(oldId));
    final ana = bp.store.friends.single;
    expect(ana.identity, ap.store.identityPublic);
    expect(ana.roster.hasDevice(ac.rt.deviceKey), isFalse);
  });

  test('the tunnel deny list holds every friend key', () async {
    final ap = a.add('a'), bp = b.add('b');
    await a.settleAll();
    await b.settleAll();
    await ap.rt.add(await bp.rt.invite());
    expect(
      ap.rt.deniedTunnelKeys,
      containsAll([bp.rt.deviceKey, ap.rt.deviceKey]),
    );
  });

  test('switching relay only restarts the endpoint', () async {
    final ap = a.add('a'), bp = b.add('b');
    await a.settleAll();
    await b.settleAll();
    await ap.rt.add(await bp.rt.invite());
    final before = net.up[ap.rt.deviceKey]!;
    expect(before.relayOnly, isTrue);
    await ap.rt.setRelayOnly(false);
    expect(net.up[ap.rt.deviceKey]!.relayOnly, isFalse);
    expect(identical(net.up[ap.rt.deviceKey], before), isFalse);
  });

  test('grants and names change only locally and sync', () async {
    final ap = a.add('a'), ac = a.add('c', role: DeviceRole.companion);
    final bp = b.add('b');
    await a.settleAll();
    await b.settleAll();
    final f = await ap.rt.add(await bp.rt.invite());
    ap.rt.rename(f.identity, '  Ben & co  ');
    ap.rt.setGrants(f.identity, const FriendGrants(cards: true, library: true));
    a.sync();
    final seen = ac.store.friend(f.identity)!;
    expect(seen.name, 'Ben & co');
    expect(seen.grants.library, isTrue);
    expect(seen.grants.nowPlaying, isFalse);
  });

  group('an endpoint stopped underneath (maian_p2p_stop_all)', () {
    Future<(RtDev, RtDev)> friends({bool invitationsOnly = false}) async {
      final ap = a.add('a', invitationsOnly: invitationsOnly), bp = b.add('b');
      await a.settleAll();
      await b.settleAll();
      await ap.rt.add(await bp.rt.invite());
      await bp.rt.accept(bp.store.friends.single.identity);
      await bp.rt.closeInvite();
      expect(ap.store.friends.single.state, FriendState.friend);
      return (ap, bp);
    }

    test('the next tick starts a new endpoint once the loop saw it', () async {
      final (ap, bp) = await friends();
      final dead = net.up[bp.rt.deviceKey]!;
      final starts = net.starts;
      dead.dropUnderneath(observed: true);
      expect(bp.rt.running, isFalse);

      await bp.rt.tick();
      expect(bp.rt.running, isTrue);
      expect(net.starts, starts + 1);
      final fresh = net.up[bp.rt.deviceKey]!;
      expect(identical(fresh, dead), isFalse);
      // Friends reach it again, through the same gate.
      expect(fresh.allow, contains(ap.rt.deviceKey));
      await ap.rt.service.hello(ap.store.friends.single);
    });

    test('an unknown handle on set restarts; an invite is reachable', () async {
      final (ap, bp) = await friends(invitationsOnly: true);
      final dead = net.up[ap.rt.deviceKey]!;
      dead.dropUnderneath(observed: false);
      expect(ap.rt.running, isTrue, reason: 'nobody has noticed yet');

      // Opening an invite re-gates the endpoint: the dead handle refuses,
      // so a new endpoint is started and the invite works.
      final c = RtHouse('Cy', net, 3);
      final cp = c.add('c');
      await c.settleAll();
      final link = await ap.rt.invite();
      expect(ap.rt.running, isTrue);
      expect(identical(net.up[ap.rt.deviceKey], dead), isFalse);
      await cp.rt.add(link);
      expect(
        ap.store.friend(cp.store.identityPublic!)?.state,
        FriendState.pendingIn,
      );
      expect(bp.rt.running, isTrue);
      await c.close();
    });

    test('an unknown handle on a request restarts and sends once', () async {
      final (ap, bp) = await friends(invitationsOnly: true);
      net.up[ap.rt.deviceKey]!.dropUnderneath(observed: false);
      var dispatched = 0;
      net.onDispatch = () => dispatched++;
      final f = ap.store.friends.single;
      await ap.rt.service.hello(f);
      expect(dispatched, 1);
      expect(ap.rt.running, isTrue);
      expect(bp.rt.running, isTrue);
    });

    test('an invite is refused when no endpoint can start', () async {
      final ap = a.add('a', invitationsOnly: true);
      await a.settleAll();
      net.failStart = StateError('no network');
      await expectLater(
        friendAction(ap.rt, 'invite', const {}),
        throwsA(isA<FriendActionRefused>()),
      );
      expect(ap.rt.service.addWindowOpen, isFalse);
      expect(ap.rt.running, isFalse);

      net.failStart = null;
      expect(await ap.rt.invite(), startsWith('maian://friend'));
      expect(ap.rt.running, isTrue);
    });
  });

  group('invitation-only phone', () {
    test('asks once; a second add of the same household is refused', () async {
      final ap = a.add('a', invitationsOnly: true), bp = b.add('b');
      await a.settleAll();
      await b.settleAll();
      final link = await bp.rt.invite();
      final f = await ap.rt.add(link);
      expect(f.state, FriendState.pendingOut);
      expect(bp.store.friends.single.state, FriendState.pendingIn);
      await expectLater(
        ap.rt.add(link),
        throwsA(
          isA<FriendProtocolError>().having((e) => e.reason, 'r', 'duplicate'),
        ),
      );
      expect(ap.store.friends, hasLength(1));
      await bp.rt.accept(bp.store.friends.single.identity);
      expect(ap.store.friends.single.state, FriendState.friend);
      // Default grants: song cards only.
      final g = ap.store.friends.single.grants.toJson();
      expect(g.entries.every((e) => e.value == (e.key == 'cards')), isTrue);
    });

    test('a refused or unreachable request leaves no friend behind', () async {
      final ap = a.add('a', invitationsOnly: true), bp = b.add('b');
      await a.settleAll();
      await b.settleAll();
      await bp.rt.invite();
      // An expired window: the endpoint still runs, the token is closed.
      final expired = bp.rt.service
          .openAddWindow(ttl: Duration.zero, device: bp.rt.deviceKey)
          .toUri();
      await expectLater(
        ap.rt.add(expired),
        throwsA(
          isA<FriendProtocolError>().having((e) => e.reason, 'r', 'not_open'),
        ),
      );
      expect(ap.store.friends, isEmpty);
      expect(bp.store.friends, isEmpty);
      expect(ap.rt.running, isFalse);

      final link = await bp.rt.invite();
      await bp.rt.closeInvite();
      await expectLater(ap.rt.add(link), throwsA(isA<FriendUnreachable>()));
      expect(ap.store.friends, isEmpty);
      expect(ap.store.messages(outgoing: true), isEmpty);
    });

    test('accepting answers directly and is never queued to retry', () async {
      final ap = a.add('a', invitationsOnly: true), bp = b.add('b');
      await a.settleAll();
      await b.settleAll();
      await bp.rt.add(await ap.rt.invite());
      final asked = ap.store.friends.single;
      expect(asked.state, FriendState.pendingIn);

      // The inviter is offline: the accept fails visibly and stays pending.
      final away = net.up.remove(bp.rt.deviceKey)!;
      await expectLater(ap.rt.accept(asked.identity), throwsA(anything));
      expect(ap.store.friends.single.state, FriendState.pendingIn);
      expect(ap.store.messages(outgoing: true), isEmpty);
      net.up[bp.rt.deviceKey] = away;
      await ap.rt.tick(deliverNow: true);
      expect(bp.store.friends.single.state, FriendState.pendingOut);

      // An explicit second tap goes through.
      await ap.rt.accept(asked.identity);
      expect(ap.store.friends.single.state, FriendState.friend);
      expect(bp.store.friends.single.state, FriendState.friend);
      expect(ap.store.messages(outgoing: true), isEmpty);
      await expectLater(
        ap.rt.accept(asked.identity),
        throwsA(isA<FriendProtocolError>()),
      );
    });

    test('accepting before the roster has synced refuses cleanly', () async {
      var keyed = true;
      final ap = a.add('a', invitationsOnly: true, hasKey: () => keyed);
      final bp = b.add('b');
      await a.settleAll();
      await b.settleAll();
      await bp.rt.add(await ap.rt.invite());
      final asked = ap.store.friends.single;
      // The friend record synced in, the roster cell did not (yet).
      keyed = false;
      ap.store.cells.write(FriendEntity.roster, 'self', null);
      expect(ap.store.roster, isNull);
      await expectLater(
        ap.rt.accept(asked.identity),
        throwsA(isA<FriendActionRefused>()),
      );
      expect(ap.store.friends.single.state, FriendState.pendingIn);
    });

    test('a window closed while the roster is checked refuses', () async {
      final ap = a.add('a'), bp = b.add('b', invitationsOnly: true);
      await a.settleAll();
      await b.settleAll();
      final link = await bp.rt.invite();
      net.onDispatch = () {
        net.onDispatch = null;
        bp.rt.service.closeAddWindow();
      };
      await expectLater(
        ap.rt.add(link),
        throwsA(
          isA<FriendProtocolError>().having((e) => e.reason, 'r', 'not_open'),
        ),
      );
      expect(bp.store.friends, isEmpty);
    });
  });
}
