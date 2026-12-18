// PLAN_FRIENDS P2: async pending add outbox, backoff & triggers, mutual-link
// rendezvous, add_cancel withdrawal, invitationsOnly handshake-only filter,
// and final vs retryable classification + expiry cleanup.
import 'dart:math';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/friends.dart';
import 'package:mai_an_core/household_logins.dart';
import 'package:test/test.dart';

import 'friends_harness.dart';
import 'friends_runtime_test.dart' show LoopEndpoint, LoopNet2;
import 'sync_harness.dart';

class _CountingEndpoint extends LoopEndpoint {
  _CountingEndpoint(super.net, super.id, super.relayOnly, super.g);
  int dialCount = 0;

  @override
  Future<List<int>> request(String key, List<int> body, {String? relay}) {
    dialCount++;
    return super.request(key, body, relay: relay);
  }
}

class _Dev {
  _Dev(this.dev, this.rt);
  final Dev dev;
  final FriendsRuntime rt;
  _CountingEndpoint? lastEp;
  FriendStore get store => rt.store;
}

class _House {
  _House(this.name, this.net, {required int seed}) : _r = Random(seed);
  final String name;
  final LoopNet2 net;
  final Random _r;
  final hk = HouseholdKey.generate();
  final devs = <_Dev>[];
  int now = 1700000000000;

  Future<_Dev> add(
    String devName, {
    DeviceRole role = DeviceRole.phone,
    bool invitationsOnly = false,
  }) async {
    final dev = Dev(devName, seed: devName.codeUnitAt(0) + devs.length * 19);
    final key = randomKey(_r);
    final store = FriendStore(
      dev.cat,
      now: () => DateTime.fromMillisecondsSinceEpoch(now),
      random: _r,
    );
    late _Dev d;
    final rt = FriendsRuntime(
      store: store,
      deviceKey: key,
      role: role,
      householdKey: () => role == DeviceRole.server ? null : hk,
      invitationsOnly: invitationsOnly,
      caps: invitationsOnly ? const [] : FriendCap.all,
      start: ({required allow, required open, required relayOnly}) async {
        if (net.failStart case final err?) throw err;
        final ep = _CountingEndpoint(net, key, relayOnly, {
          'allow': allow,
          'open': open,
        });
        d.lastEp = ep;
        return ep;
      },
    );
    d = _Dev(dev, rt);
    devs.add(d);
    if (role != DeviceRole.server && store.householdName == null) {
      store.householdName = name;
    }
    await rt.tick();
    return d;
  }

  Future<void> syncAll() async {
    settle([for (final d in devs) d.dev]);
    for (final d in devs) {
      await d.rt.tick();
    }
    settle([for (final d in devs) d.dev]);
    for (final d in devs) {
      await d.rt.tick();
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
  group('P2 async pending outbox, mutual rendezvous, cancel & invitationsOnly', () {
    late LoopNet2 net;
    late _House chris;
    late _House raul;

    setUp(() {
      net = LoopNet2();
      chris = _House('Chris', net, seed: 701);
      raul = _House('Raul', net, seed: 802);
    });

    tearDown(() async {
      await chris.close();
      await raul.close();
    });

    test('inviter offline -> queued pendingOut -> backoff retry delivers when online', () async {
      final cp = await chris.add('chris-phone');
      final rp = await raul.add('raul-phone');
      final link = await cp.rt.invite(label: 'For Raul');

      // Chris closes Mai An right after sharing the link.
      final chrisEp = net.up.remove(cp.rt.deviceKey)!;

      // Raul taps Send: saved locally as waiting_peer, never dropped.
      final addRes = await friendAction(rp.rt, 'add', {'link': link});
      expect(addRes['added'], 'Chris');
      expect(addRes['delivered'], isFalse);
      expect(addRes['mutual'], isFalse);

      var rState = (rp.rt.toJson()['friends']! as List).single as Map;
      expect(rState['state'], 'pendingOut');
      expect(rState['pending_status'], 'waiting_peer');
      expect((rState['ask'] as Map)['last_error'], 'offline');
      expect((rState['ask'] as Map)['tries'], 1);

      // Chris opens Mai An again 35 seconds later; Raul's foreground backoff
      // tick delivers add_request automatically (without waiting 5 minutes!).
      net.up[cp.rt.deviceKey] = chrisEp;
      raul.now += 35000;
      await rp.rt.tick();

      rState = (rp.rt.toJson()['friends']! as List).single as Map;
      expect(rState['pending_status'], 'waiting_accept');
      expect((rState['ask'] as Map)['delivered'], isTrue);
      expect(
        cp.store.friend(rp.store.identityPublic!)!.state,
        FriendState.pendingIn,
      );
    });

    test('requester Companion delivers phone-queued add_request after household sync', () async {
      final cp = await chris.add('chris-phone');
      final rp = await raul.add('raul-phone');
      final rm = await raul.add('raul-mac', role: DeviceRole.companion);
      await raul.syncAll();

      final link = await cp.rt.invite();
      final chrisEp = net.up.remove(cp.rt.deviceKey)!;

      // Raul asks on his phone while Chris is offline, then syncs to Companion
      // and closes his phone.
      await rp.rt.add(link);
      await raul.syncAll();
      net.up.remove(rp.rt.deviceKey);

      // Chris comes back online; Raul's Companion syncArrived/deliver delivers it!
      net.up[cp.rt.deviceKey] = chrisEp;
      await rm.rt.syncArrived();

      expect(
        cp.store.friend(rp.store.identityPublic!)!.state,
        FriendState.pendingIn,
      );
      expect(
        rm.store.friend(cp.store.identityPublic!)!.ask?.delivered,
        isTrue,
      );
    });

    test('mutual links: A->B then B opens A invite promotes immediately', () async {
      final cp = await chris.add('chris-phone');
      final rp = await raul.add('raul-phone');
      final chrisLink = await cp.rt.invite(label: 'For Raul');
      final raulLink = await rp.rt.invite(label: 'For Chris');

      // Raul asks Chris -> Chris has pendingIn.
      await rp.rt.add(chrisLink);
      expect(
        cp.store.friend(rp.store.identityPublic!)!.state,
        FriendState.pendingIn,
      );

      // Chris opens Raul's invite -> promotes directly to friend and accepts!
      final res = await friendAction(cp.rt, 'add', {'link': raulLink});
      expect(res['mutual'], isTrue);
      expect(
        cp.store.friend(rp.store.identityPublic!)!.state,
        FriendState.friend,
      );
      expect(
        rp.store.friend(cp.store.identityPublic!)!.state,
        FriendState.friend,
      );
    });

    test('mutual links: simultaneous offline adds converge when both come online', () async {
      final cp = await chris.add('chris-phone');
      final rp = await raul.add('raul-phone');
      final chrisLink = await cp.rt.invite();
      final raulLink = await rp.rt.invite();

      // Both go offline before each opens the other's link.
      final chrisEp = net.up.remove(cp.rt.deviceKey)!;
      final raulEp = net.up.remove(rp.rt.deviceKey)!;
      await rp.rt.add(chrisLink);
      await cp.rt.add(raulLink);
      expect(rp.store.friends.single.state, FriendState.pendingOut);
      expect(cp.store.friends.single.state, FriendState.pendingOut);

      // Both come online; Raul's first retry lands -> Chris sees pendingOut,
      // promotes to friend, replies ok{mutual: true} + queues add_accept!
      net.up[cp.rt.deviceKey] = chrisEp;
      net.up[rp.rt.deviceKey] = raulEp;
      await rp.rt.tick(deliverNow: true);

      expect(rp.store.friends.single.state, FriendState.friend);
      expect(cp.store.friends.single.state, FriendState.friend);
    });

    test('add_accept delivered through outbox when requester returns online', () async {
      final cp = await chris.add('chris-phone');
      final rp = await raul.add('raul-phone');
      await rp.rt.add(await cp.rt.invite());

      // Raul goes offline before Chris taps Accept.
      final raulEp = net.up.remove(rp.rt.deviceKey)!;
      final acc = await friendAction(cp.rt, 'accept', {
        'identity': rp.store.identityPublic!,
      });
      expect(acc['accepted'], isTrue);
      expect(acc['delivered'], isFalse);
      expect(cp.store.friends.single.state, FriendState.friend);
      expect(rp.store.friends.single.state, FriendState.pendingOut);

      // Raul comes back online; Chris's foreground resume delivers add_accept.
      net.up[rp.rt.deviceKey] = raulEp;
      await cp.rt.retryPending();
      expect(rp.store.friends.single.state, FriendState.friend);
    });

    test('add_cancel withdraws pending request on both sides (online and offline)', () async {
      final cp = await chris.add('chris-phone');
      final rp = await raul.add('raul-phone');
      await rp.rt.add(await cp.rt.invite());
      expect(cp.store.friends.single.state, FriendState.pendingIn);

      // Online cancel: sends add_cancel and clears Chris's pendingIn too.
      await friendAction(rp.rt, 'cancel', {
        'identity': cp.store.identityPublic!,
      });
      expect(rp.store.friends, isEmpty);
      expect(cp.store.friends, isEmpty);

      // Offline cancel: clears local pendingOut and queued add_request cleanly.
      final link2 = await cp.rt.invite();
      net.up.remove(cp.rt.deviceKey);
      await rp.rt.add(link2);
      expect(rp.store.friends, hasLength(1));
      await friendAction(rp.rt, 'cancel', {
        'identity': cp.store.identityPublic!,
      });
      expect(rp.store.friends, isEmpty);
      expect(rp.store.messages(outgoing: true), isEmpty);
    });

    test('invitationsOnly delivers handshake types only, blocking feature traffic', () async {
      final cp = await chris.add('chris-phone');
      final rIphone = await raul.add('raul-iphone', invitationsOnly: true);
      final rMac = await raul.add('raul-mac', role: DeviceRole.companion);
      await raul.syncAll();

      // Befriend Chris via iPhone, with Chris offline during accept.
      await cp.rt.add(await rIphone.rt.invite());
      final chrisEp = net.up.remove(cp.rt.deviceKey)!;
      await rIphone.rt.accept(cp.store.identityPublic!);
      expect(rIphone.store.friends.single.state, FriendState.friend);

      // Sync to Mac; Mac queues a feature message (chat text) while Chris is offline.
      await raul.syncAll();
      rMac.rt.chats.queue(cp.store.identityPublic!, 'Hello from Mac');
      await raul.syncAll();
      net.up.remove(rMac.rt.deviceKey);

      // Chris comes back online; iPhone ticks deliverNow:
      // add_accept IS delivered, but Mac's chat message stays waiting!
      net.up[cp.rt.deviceKey] = chrisEp;
      await rIphone.rt.tick(deliverNow: true);

      expect(
        cp.store.friend(rIphone.store.identityPublic!)!.state,
        FriendState.friend,
      );
      expect(
        cp.store.messages(outgoing: false).where((m) => m.type == FriendType.message),
        isEmpty,
        reason: 'invitationsOnly must never deliver synced feature traffic',
      );
      expect(
        rIphone.store
            .messages(outgoing: true)
            .where((m) => m.type == FriendType.message && m.waiting),
        hasLength(1),
      );
    });

    test('background final refusal (revoked) stops retries; 30d expiry cleans up', () async {
      final cp = await chris.add('chris-phone');
      final rp = await raul.add('raul-phone');
      final created = await cp.rt.createInvite();

      // Chris goes offline while Raul sends -> saved as waiting_peer.
      final chrisEp = net.up.remove(cp.rt.deviceKey)!;
      await rp.rt.add(created.link);

      // Chris revokes the invite, keeps endpoint up with another invite, comes online.
      await cp.rt.revokeInvite(created.invite.id);
      await cp.rt.createInvite(label: 'Another');
      net.up[cp.rt.deviceKey] = chrisEp;

      // Raul retries -> receives final `revoked`, stops retrying, sets failed!
      await rp.rt.retryPending();
      final f = rp.store.friend(cp.store.identityPublic!)!;
      expect(f.ask?.failed, 'revoked');
      expect(
        rp.store.messages(friend: f.identity, outgoing: true).where((m) => m.waiting),
        isEmpty,
      );
      expect((rp.rt.toJson()['friends']! as List).single['pending_status'], 'failed');

      // Test 30-day expiry cleanup on a fresh pending add.
      await rp.rt.cancelRequest(f.identity);
      final link2 = await cp.rt.invite();
      net.up.remove(cp.rt.deviceKey);
      await rp.rt.add(link2);
      raul.now += const Duration(days: 31).inMilliseconds;
      await rp.rt.tick();
      final expired = rp.store.friend(cp.store.identityPublic!)!;
      expect(expired.ask?.failed, 'expired');
      expect(
        rp.store.messages(friend: expired.identity, outgoing: true).where((m) => m.waiting),
        isEmpty,
      );
    });

    test('not_open from a non-d device stays retryable while d is offline', () async {
      final cp = await chris.add('chris-phone');
      final cm = await chris.add('chris-mac', role: DeviceRole.companion);
      await chris.syncAll();
      final rp = await raul.add('raul-phone');

      // Companion creates a legacy 24-hex link pinned to d=cm.key; phone has
      // no legacy window (answers not_open). Put Companion offline.
      final link = cm.rt.service
          .openAddWindow(device: cm.rt.deviceKey)
          .toUri();
      await cm.rt.tick();
      await cp.rt.createInvite(label: 'Keep phone gate open');
      final macEp = net.up.remove(cm.rt.deviceKey)!;

      // Raul sends -> dials d (offline), races to phone (answers not_open from
      // non-d) -> treated as retryable unknown_token, NOT final failure!
      final res = await friendAction(rp.rt, 'add', {'link': link});
      expect(res['delivered'], isFalse);
      final pending = rp.store.friend(chris.devs.first.store.identityPublic!)!;
      expect(pending.state, FriendState.pendingOut);
      expect(pending.ask?.failed, isNull);
      expect(pending.ask?.lastError, 'unknown_token');

      // Companion comes back online -> retry succeeds cleanly!
      net.up[cm.rt.deviceKey] = macEp;
      await rp.rt.retryPending();
      expect(
        rp.store.friend(chris.devs.first.store.identityPublic!)!.ask?.delivered,
        isTrue,
      );
      expect(
        cm.store.friend(rp.store.identityPublic!)!.state,
        FriendState.pendingIn,
      );
    });

    test('mutual rendezvous clears ask state and pending add_request; invitationsOnly replaces failed pendingOut', () async {
      final cp = await chris.add('chris-phone');
      final rIphone = await raul.add('raul-iphone', invitationsOnly: true);
      final created = await cp.rt.createInvite();

      // Chris offline -> Raul's iPhone queues pendingOut, then Chris revokes.
      final chrisEp = net.up.remove(cp.rt.deviceKey)!;
      await rIphone.rt.add(created.link);
      await cp.rt.revokeInvite(created.invite.id);
      await cp.rt.createInvite(label: 'Keep gate open');
      net.up[cp.rt.deviceKey] = chrisEp;
      await rIphone.rt.retryPending();
      expect(rIphone.store.friends.single.ask?.failed, 'revoked');

      // Fresh invite from Chris replaces the failed pendingOut cleanly on invitationsOnly.
      final fresh = await cp.rt.invite(label: 'Fresh');
      final added = await rIphone.rt.add(fresh);
      expect(added.state, FriendState.pendingOut);
      expect(added.ask?.delivered, isTrue);
      expect(added.ask?.failed, isNull);

      // Simultaneous mutual rendezvous clears ask and pending add_request on both sides.
      final rLink = await rIphone.rt.invite();
      final chrisEp2 = net.up.remove(cp.rt.deviceKey)!;
      await cp.rt.decline(rIphone.store.identityPublic!);
      await rIphone.rt.cancelRequest(cp.store.identityPublic!);
      net.up[cp.rt.deviceKey] = chrisEp2;

      final cLink = await cp.rt.invite();
      final rEp = net.up.remove(rIphone.rt.deviceKey)!;
      final cEp = net.up.remove(cp.rt.deviceKey)!;
      await rIphone.rt.add(cLink);
      await cp.rt.add(rLink);
      net.up[rIphone.rt.deviceKey] = rEp;
      net.up[cp.rt.deviceKey] = cEp;

      await rIphone.rt.retryPending();
      final cf = cp.store.friend(rIphone.store.identityPublic!)!;
      final rf = rIphone.store.friend(cp.store.identityPublic!)!;
      expect(cf.state, FriendState.friend);
      expect(cf.ask, isNull);
      expect(
        cp.store.messages(friend: cf.identity, outgoing: true).where(
          (m) => m.type == FriendType.addRequest && m.waiting,
        ),
        isEmpty,
      );
      expect(rf.state, FriendState.friend);
      expect(rf.ask, isNull);
    });

    test('B1a: replacing an expired pendingOut while peer is offline stays alive and queued across ticks', () async {
      final cp = await chris.add('chris-phone');
      final rp = await raul.add('raul-phone');
      final oldLink = await cp.rt.invite(label: 'Old');

      // Peer offline -> queue -> expire after 31 days.
      final chrisEp = net.up.remove(cp.rt.deviceKey)!;
      await rp.rt.add(oldLink);
      raul.now += const Duration(days: 31).inMilliseconds;
      await rp.rt.tick();
      expect(rp.store.friend(cp.store.identityPublic!)!.ask?.failed, 'expired');

      // Peer creates a brand-new link, then goes offline again.
      net.up[cp.rt.deviceKey] = chrisEp;
      chris.now = raul.now;
      final freshLink = await cp.rt.invite(label: 'Fresh');
      net.up.remove(cp.rt.deviceKey);

      // Replacing the expired pendingOut while peer is offline must start a fresh
      // FriendAskState (fresh firstAt, no stale expiresAt/failed) and survive ticks.
      final replaced = await rp.rt.add(freshLink);
      expect(replaced.state, FriendState.pendingOut);
      expect(replaced.ask?.failed, isNull);
      expect(replaced.ask?.delivered, isFalse);
      expect(replaced.ask?.firstAt, raul.now);
      expect(replaced.ask?.tries, 1);

      // Advance 15 seconds and tick: must NOT immediately re-expire!
      raul.now += 15000;
      await rp.rt.tick();
      final afterTick = rp.store.friend(cp.store.identityPublic!)!;
      expect(afterTick.ask?.failed, isNull);
      expect(afterTick.ask?.delivered, isFalse);
      expect(
        rp.store
            .messages(friend: afterTick.identity, outgoing: true)
            .where((m) => m.type == FriendType.addRequest && m.waiting),
        hasLength(1),
      );

      // When Chris comes back online, the queued replacement delivers cleanly.
      net.up[cp.rt.deviceKey] = chrisEp;
      await rp.rt.retryPending();
      expect(rp.store.friend(cp.store.identityPublic!)!.ask?.delivered, isTrue);
    });

    test('B1b: failed replacement (revoked or FriendLinkDown) rolls back cleanly without wedging', () async {
      final cp = await chris.add('chris-phone');
      final rp = await raul.add('raul-phone', invitationsOnly: true);

      // Create an expired pendingOut first.
      final inv1 = await cp.rt.createInvite(label: 'First');
      final chrisEp = net.up.remove(cp.rt.deviceKey)!;
      await rp.rt.add(inv1.link);
      raul.now += const Duration(days: 31).inMilliseconds;
      await rp.rt.tick();
      expect(rp.store.friend(cp.store.identityPublic!)!.ask?.failed, 'expired');

      // Chris revokes a second invite while keeping the gate open.
      net.up[cp.rt.deviceKey] = chrisEp;
      final revoked = await cp.rt.createInvite(label: 'Revoked');
      await cp.rt.revokeInvite(revoked.invite.id);
      await cp.rt.createInvite(label: 'Keep open');

      // Replacing the failed pendingOut with a revoked link throws and keeps
      // failed state (never wedged waiting_peer with empty outbox).
      await expectLater(
        rp.rt.add(revoked.link),
        throwsA(isA<FriendProtocolError>().having((e) => e.reason, 'reason', 'revoked')),
      );
      var f = rp.store.friend(cp.store.identityPublic!)!;
      expect(f.ask?.failed, 'expired');
      expect(
        (rp.rt.toJson()['friends']! as List).single['pending_status'],
        'failed',
      );

      // Replacing when local endpoint is down (FriendLinkDown) also rolls back
      // cleanly instead of wedging.
      final fresh = await cp.rt.invite(label: 'Good');
      rp.lastEp!.dropUnderneath(observed: true);
      net.failStart = StateError('link down');
      await expectLater(rp.rt.add(fresh), throwsA(isA<FriendUnreachable>()));
      net.failStart = null;
      f = rp.store.friend(cp.store.identityPublic!)!;
      expect(f.ask?.failed, 'expired');
      expect(
        (rp.rt.toJson()['friends']! as List).single['pending_status'],
        'failed',
      );

      // Because it was never wedged, a subsequent valid replacement succeeds on invitationsOnly!
      final ok = await rp.rt.add(fresh);
      expect(ok.ask?.delivered, isTrue);
      expect(ok.ask?.failed, isNull);

      // Also verify replacing a healthy waiting_peer with a revoked link preserves
      // its prior waiting add_request in the outbox (non-invitationsOnly).
      final rp2 = await raul.add('raul-mac', role: DeviceRole.companion);
      await rp2.rt.cancelRequest(cp.store.identityPublic!);
      final goodLink = await cp.rt.invite(label: 'Good2');
      final chrisEp2 = net.up.remove(cp.rt.deviceKey)!;
      await rp2.rt.add(goodLink);
      final waitingBefore = rp2.store
          .messages(friend: cp.store.identityPublic!, outgoing: true)
          .where((m) => m.type == FriendType.addRequest && m.waiting)
          .single;
      net.up[cp.rt.deviceKey] = chrisEp2;
      await expectLater(
        rp2.rt.add(revoked.link),
        throwsA(isA<FriendProtocolError>().having((e) => e.reason, 'reason', 'revoked')),
      );
      final waitingAfter = rp2.store
          .messages(friend: cp.store.identityPublic!, outgoing: true)
          .where((m) => m.type == FriendType.addRequest && m.waiting)
          .single;
      expect(waitingAfter.id, waitingBefore.id);
    });

    test('B3: background add_request final refusal emits rt.changes', () async {
      final cp = await chris.add('chris-phone');
      final rp = await raul.add('raul-phone');
      final created = await cp.rt.createInvite();

      // Queue while Chris is offline.
      final chrisEp = net.up.remove(cp.rt.deviceKey)!;
      await rp.rt.add(created.link);

      // Chris revokes the invite and comes back online.
      await cp.rt.revokeInvite(created.invite.id);
      await cp.rt.createInvite(label: 'Keep gate open');
      net.up[cp.rt.deviceKey] = chrisEp;

      var changeEvents = 0;
      final sub = rp.rt.changes.listen((_) => changeEvents++);
      addTearDown(sub.cancel);

      // Background tick (NOT retryPending/interactive) retries and gets final `revoked`.
      raul.now += 60000;
      await rp.rt.tick();
      await Future<void>.delayed(Duration.zero);

      expect(rp.store.friend(cp.store.identityPublic!)!.ask?.failed, 'revoked');
      expect(
        changeEvents,
        greaterThan(0),
        reason: 'rt.changes must fire on background final refusal so UI updates',
      );
    });

    test('M1: offline accept() dials requester once (not twice) and closes invite gate', () async {
      final cp = await chris.add('chris-phone');
      final rp = await raul.add('raul-phone');
      await rp.rt.add(await cp.rt.invite());
      expect(cp.store.friends.single.state, FriendState.pendingIn);
      expect(cp.lastEp!.open, isTrue);

      // Raul goes offline before Chris taps Accept.
      net.up.remove(rp.rt.deviceKey);
      final dialsBefore = cp.lastEp!.dialCount;
      await cp.rt.accept(rp.store.identityPublic!);
      final dialsAfter = cp.lastEp!.dialCount;

      expect(
        dialsAfter - dialsBefore,
        1,
        reason: 'offline accept() must dial once, not twice back-to-back',
      );
      expect(cp.lastEp!.open, isFalse, reason: 'gate must close after markInviteDone');
      final waitingAccept = cp.store
          .messages(friend: rp.store.identityPublic!, outgoing: true)
          .where((m) => m.type == FriendType.addAccept && m.waiting)
          .single;
      expect(waitingAccept.tries, 1);
    });

    test('single-device race demotes non-d not_open to retryable unknown_token', () async {
      final cp = await chris.add('chris-phone');
      final cm = await chris.add('chris-mac', role: DeviceRole.companion);
      await chris.syncAll();
      final rp = await raul.add('raul-phone');

      // Companion makes a legacy link pinned to d=cm.key; phone has no legacy
      // window and answers not_open.
      final link = cm.rt.service
          .openAddWindow(device: cm.rt.deviceKey)
          .toUri();
      await cp.rt.createInvite(label: 'Keep phone open');

      // Remove Companion from Chris's roster so only 1 non-d device remains
      // on the friend record when dialing.
      final parsed = FriendInvite.parse(link)!;
      final chrisId = (await cp.store.identity(chris.hk))!;
      final singleDevRoster = await Roster.sign(
        chrisId,
        name: parsed.roster.name,
        version: parsed.roster.version + 1,
        devices: [
          parsed.roster.devices.firstWhere((d) => d.key == cp.rt.deviceKey),
        ],
      );
      final f = FriendRecord(
        identity: parsed.roster.identity,
        name: parsed.roster.name,
        roster: singleDevRoster,
        state: FriendState.pendingOut,
        addedAt: raul.now,
      );
      rp.store.putFriend(f);
      await rp.rt.tick();
      final reply = await rp.rt.service.send(
        f,
        FriendMessage(
          FriendType.addRequest,
          body: {'token': parsed.token, 'roster': rp.store.roster!.toJson()},
        ),
        prefer: cm.rt.deviceKey,
        race: true,
      );
      expect(reply.type, FriendType.error);
      expect(reply.body['reason'], 'unknown_token');
    });

    test('FriendInvite.parse extracts embedded maian://friend URI from share text', () async {
      final cp = await chris.add('chris-phone');
      final link = await cp.rt.invite(label: 'Chat share');

      final shared = 'Add me as a friend on Mai An (for 7 days): $link';
      final parsed = FriendInvite.parse(shared);
      expect(parsed, isNotNull);
      expect(parsed!.roster.identity, cp.store.identityPublic);
      expect(FriendInvite.extractUri(shared), link);

      final wrapped = 'Hey! Tap ($link). Thanks!';
      expect(FriendInvite.extractUri(wrapped), link);
      expect(FriendInvite.parse(wrapped)?.roster.identity, cp.store.identityPublic);

      expect(FriendInvite.extractUri('https://example.com/?next=$link'), isNull);
      expect(FriendInvite.parse('https://example.com/?next=$link'), isNull);
      expect(
        FriendInvite.parse('Add me: maian://pair?v=1&id=${'b' * 64}&s=${'c' * 32}&n=Mac'),
        isNull,
      );
    });
  });
}
