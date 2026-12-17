// PLAN_FRIENDS P1: persistent household-synced invites, whole-roster dial,
// revocations, request cap + idempotency, legacy _addToken interop, safety
// code, and multi-device sync property testing.
import 'dart:math';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/friends.dart';
import 'package:mai_an_core/household_logins.dart';
import 'package:test/test.dart';

import 'friends_harness.dart';
import 'friends_runtime_test.dart' show LoopEndpoint, LoopNet2;
import 'sync_harness.dart';

/// A runtime device in a household for P1 integration tests.
class _RtDev {
  _RtDev(this.dev, this.rt);
  final Dev dev;
  final FriendsRuntime rt;
  FriendStore get store => rt.store;
}

class _RtHouse {
  _RtHouse(this.name, this.net, {required int seed}) : _r = Random(seed);
  final String name;
  final LoopNet2 net;
  final Random _r;
  final hk = HouseholdKey.generate();
  final devs = <_RtDev>[];
  int now = 1700000000000;

  Future<_RtDev> add(
    String devName, {
    DeviceRole role = DeviceRole.phone,
    bool hasKey = true,
  }) async {
    final dev = Dev(devName, seed: devName.codeUnitAt(0) + devs.length * 17);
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
      householdKey: () => (role == DeviceRole.server || !hasKey) ? null : hk,
      start: ({required allow, required open, required relayOnly}) async =>
          LoopEndpoint(net, key, relayOnly, {'allow': allow, 'open': open}),
    );
    final d = _RtDev(dev, rt);
    devs.add(d);
    if (role != DeviceRole.server && hasKey && store.householdName == null) {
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
  group('P1 persistent invites & whole-roster dial', () {
    late LoopNet2 net;
    late _RtHouse chris;
    late _RtHouse raul;

    setUp(() {
      net = LoopNet2();
      chris = _RtHouse('Chris', net, seed: 101);
      raul = _RtHouse('Raul', net, seed: 202);
    });

    tearDown(() async {
      await chris.close();
      await raul.close();
    });

    test('Companion answers while inviting phone sleeps; 4-field link prefers Companion', () async {
      final chrisPhone = await chris.add('chris-phone');
      final chrisMac = await chris.add('chris-mac', role: DeviceRole.companion);
      await chris.syncAll();

      final raulPhone = await raul.add('raul-phone');
      await raul.syncAll();

      // Chris creates a default 7-day invite on his phone with a label.
      final res = await friendAction(chrisPhone.rt, 'invite', {
        'label': 'For Raul',
      });
      final link = res['link']! as String;
      final parsed = FriendInvite.parse(link)!;
      // 4-field v=1 wire format, 32-hex token, prefers capable always-on Companion.
      expect(parsed.token.length, 32);
      expect(parsed.device, chrisMac.rt.deviceKey);
      expect(Uri.parse(link).queryParameters.keys.toSet(), {'v', 't', 'd', 'r'});

      // Sync invite cell to Companion, then put Chris's phone completely offline.
      await chris.syncAll();
      expect(chrisMac.rt.running, isTrue, reason: 'Companion opens endpoint for synced invite');
      await chrisPhone.rt.close();
      net.up.remove(chrisPhone.rt.deviceKey);

      // Even if a link pinned Chris's sleeping phone as `d`, Raul dials the
      // signed roster and reaches Chris's Companion!
      final phonePinnedLink = FriendInvite(
        roster: parsed.roster,
        token: parsed.token,
        device: chrisPhone.rt.deviceKey,
      ).toUri();
      final added = await raulPhone.rt.add(phonePinnedLink);
      expect(added.state, FriendState.pendingOut);

      final pending = chrisMac.store.friend(raulPhone.store.identityPublic!)!;
      expect(pending.state, FriendState.pendingIn);
      expect(pending.via, isNotNull);

      // Companion's state reports via_label and safety code on both sides.
      final macState = chrisMac.rt.toJson();
      final macFriend = (macState['friends']! as List).single as Map;
      expect(macFriend['via_label'], 'For Raul');
      expect(macFriend['safety_code'], isNotNull);
      final raulFriend =
          (raulPhone.rt.toJson()['friends']! as List).single as Map;
      expect(raulFriend['safety_code'], macFriend['safety_code']);

      // Accepting marks the invite done (one person per link).
      await chrisMac.rt.accept(pending.identity);
      final inv = chrisMac.store.invite(pending.via!)!;
      expect(inv.state, FriendInviteState.done);
    });

    test('server without household key verifies invite by hash', () async {
      final chrisPhone = await chris.add('chris-phone');
      final chrisServer = await chris.add('chris-srv', role: DeviceRole.server);
      await chris.syncAll();
      final raulPhone = await raul.add('raul-phone');
      await raul.syncAll();

      final link = await chrisPhone.rt.invite(label: 'Server test');
      await chris.syncAll();

      // Server has no household key, so it cannot unseal the raw token...
      final inv = chrisServer.store.activeInvites.single;
      expect(chrisServer.store.unsealInviteToken(inv, null), isNull);

      // ...but it opens its gate and verifies the incoming request by SHA-256!
      net.up.remove(chrisPhone.rt.deviceKey);
      await raulPhone.rt.add(link);
      expect(
        chrisServer.store.friend(raulPhone.store.identityPublic!)!.state,
        FriendState.pendingIn,
      );
    });

    test('revoke on device B syncs to device A and rejects with revoked', () async {
      final chrisPhone = await chris.add('chris-phone');
      final chrisMac = await chris.add('chris-mac', role: DeviceRole.companion);
      await chris.syncAll();
      final raulPhone = await raul.add('raul-phone');
      await raul.syncAll();

      final created = await chrisPhone.rt.createInvite(label: 'Temp');
      await chris.syncAll();

      // Revoke from Companion and sync back to phone.
      await friendAction(chrisMac.rt, 'invite/revoke', {
        'id': created.invite.id,
      });
      await chris.syncAll();
      expect(chrisPhone.store.activeInvites, isEmpty);
      expect(chrisMac.store.activeInvites, isEmpty);

      // Re-open phone gate briefly to test explicit protocol refusal reason.
      chrisPhone.rt.service.openAddWindow(device: chrisPhone.rt.deviceKey);
      await chrisPhone.rt.tick();
      await expectLater(
        raulPhone.rt.add(created.link),
        throwsA(
          isA<FriendProtocolError>().having((e) => e.reason, 'reason', 'revoked'),
        ),
      );
    });

    test('expiry (1d / 7d / until turned off) and regenerate', () async {
      final chrisPhone = await chris.add('chris-phone');
      await chris.syncAll();
      final raulPhone = await raul.add('raul-phone');
      await raul.syncAll();

      // 1-day invite expires after 24h.
      final oneDay = await friendAction(chrisPhone.rt, 'invite', {
        'ttl_days': 1,
        'label': 'Quick',
      });
      final oneDayId = (oneDay['invite']! as Map)['id']! as String;
      // Until-turned-off invite never expires even after 100 days.
      final forever = await friendAction(chrisPhone.rt, 'invite', {
        'ttl_days': 0,
        'label': 'Forever',
      });
      final foreverId = (forever['invite']! as Map)['id']! as String;

      // Advance clock 2 days: 1-day invite expired, forever still active.
      chris.now += const Duration(days: 2).inMilliseconds;
      await chrisPhone.rt.tick();
      expect(chrisPhone.store.activeInvites.map((i) => i.id), [foreverId]);

      await expectLater(
        raulPhone.rt.add(oneDay['link']! as String),
        throwsA(
          isA<FriendProtocolError>().having((e) => e.reason, 'reason', 'expired'),
        ),
      );

      // Regenerate revokes old and creates a fresh link with same label & lifetime.
      final regen = await friendAction(chrisPhone.rt, 'invite/regenerate', {
        'id': foreverId,
      });
      final newId = (regen['invite']! as Map)['id']! as String;
      expect(newId, isNot(foreverId));
      expect(chrisPhone.store.invite(foreverId)!.state, FriendInviteState.revoked);
      expect(chrisPhone.store.invite(newId)!.label, 'Forever');
      expect(chrisPhone.store.invite(newId)!.neverExpires, isTrue);

      // invite/list returns active first.
      final listRes = await friendAction(chrisPhone.rt, 'invite/list', const {});
      final list = listRes['invites']! as List;
      expect((list.first as Map)['id'], newId);
      expect((list.first as Map)['active'], isTrue);
      expect((list.first as Map)['link'], isNotNull);
      // oneDayId is still in history as expired.
      final oldEntry = list.cast<Map>().firstWhere((m) => m['id'] == oneDayId);
      expect(oldEntry['state'], 'expired');
    });

    test('request cap of 3 distinct households; idempotent retries do not consume cap', () async {
      final chrisPhone = await chris.add('chris-phone');
      await chris.syncAll();

      final created = await chrisPhone.rt.createInvite(cap: 3);
      final link = created.link;

      final guests = <_RtHouse>[];
      try {
        for (var i = 0; i < 4; i++) {
          final h = _RtHouse('Guest $i', net, seed: 300 + i);
          await h.add('g$i');
          await h.syncAll();
          guests.add(h);
        }
        // Guest 0 sends twice (retry): still counts as 1 use.
        await guests[0].devs.first.rt.add(link);
        await guests[0].devs.first.rt.add(link);
        expect(chrisPhone.store.inviteUses(created.invite.id).length, 1);

        // Guests 1 and 2 succeed (reaches cap of 3).
        await guests[1].devs.first.rt.add(link);
        await guests[2].devs.first.rt.add(link);
        expect(chrisPhone.store.inviteUses(created.invite.id).length, 3);

        // Guest 0 retrying again is still idempotently accepted!
        await guests[0].devs.first.rt.add(link);
        expect(chrisPhone.store.inviteUses(created.invite.id).length, 3);

        // Guest 3 (4th distinct household) is refused with `used`.
        await expectLater(
          guests[3].devs.first.rt.add(link),
          throwsA(
            isA<FriendProtocolError>().having((e) => e.reason, 'reason', 'used'),
          ),
        );
      } finally {
        for (final g in guests) {
          await g.close();
        }
      }
    });

    test('unknown_token before sync, then ok after household sync', () async {
      final chrisPhone = await chris.add('chris-phone');
      final chrisMac = await chris.add('chris-mac', role: DeviceRole.companion);
      await chris.syncAll();
      final raulPhone = await raul.add('raul-phone');
      await raul.syncAll();

      // Make invite on phone WITHOUT syncing to Companion yet.
      final created = await chrisPhone.rt.createInvite();
      // Open Companion's gate (e.g. from another active invite) while phone sleeps.
      final other = await chrisMac.rt.createInvite(label: 'Other');
      expect(other.invite.id, isNot(created.invite.id));
      net.up.remove(chrisPhone.rt.deviceKey);

      // Companion doesn't have the invite cell yet -> unknown_token (retryable:
      // saved as pendingOut in the P2 outbox with lastError == 'unknown_token').
      final pending = await raulPhone.rt.add(created.link);
      expect(pending.state, FriendState.pendingOut);
      expect(pending.ask?.delivered, isFalse);
      expect(pending.ask?.lastError, 'unknown_token');

      // After household sync, Companion verifies and accepts the queued retry.
      await chris.syncAll();
      await raulPhone.rt.retryPending();
      expect(
        raulPhone.store.friend(chrisMac.store.identityPublic!)!.ask?.delivered,
        isTrue,
      );
      expect(
        chrisMac.store.friend(raulPhone.store.identityPublic!)!.state,
        FriendState.pendingIn,
      );
    });

    test('legacy 5.3 _addToken 24-hex invite still works', () async {
      final chrisPhone = await chris.add('chris-phone');
      await chris.syncAll();
      final raulPhone = await raul.add('raul-phone');
      await raul.syncAll();

      final legacy = chrisPhone.rt.service.openAddWindow(
        device: chrisPhone.rt.deviceKey,
      );
      await chrisPhone.rt.tick();
      expect(legacy.token.length, 24);

      final added = await raulPhone.rt.add(legacy.toUri());
      expect(added.state, FriendState.pendingOut);
      expect(
        chrisPhone.store.friend(raulPhone.store.identityPublic!)!.state,
        FriendState.pendingIn,
      );
    });

    test('safety code is deterministic, symmetric, and distinct per pair', () {
      final a = 'a' * 64;
      final b = 'b' * 64;
      final c = 'c' * 64;
      expect(friendSafetyCode(a, b), friendSafetyCode(b, a));
      expect(friendSafetyCode(a, b), isNot(friendSafetyCode(a, c)));
      expect(friendSafetyCode(a, b).split(' · '), hasLength(2));
      expect(friendSafetyCodeOrNull(a, 'short'), isNull);
    });

    test('error taxonomy covers P1 refusal reasons cleanly', () {
      expect(
        friendErrorText(const FriendProtocolError('expired')),
        contains('expired'),
      );
      expect(
        friendErrorText(const FriendProtocolError('revoked')),
        contains('turned this invitation off'),
      );
      expect(
        friendErrorText(const FriendProtocolError('used')),
        contains('already been used'),
      );
      expect(
        friendErrorText(const FriendProtocolError('unknown_token')),
        contains('catching up'),
      );
      expect(
        friendErrorText(const FriendProtocolError('busy')),
        contains('busy'),
      );
    });

    test('property: random interleavings of create/revoke/use across 3 devices converge', () async {
      final rng = Random(4242);
      const cap = 3;
      for (var trial = 0; trial < 12; trial++) {
        final house = House('Tri$trial', LoopNet(), seed: 500 + trial);
        final d0 = house.add('d0', role: DeviceRole.phone);
        final d1 = house.add('d1', role: DeviceRole.companion);
        final d2 = house.add('d2', role: DeviceRole.server);
        await house.ready(d0);
        final devs = [d0, d1, d2];

        // Create invite on d0 and sync so all 3 devices know it.
        final created = d0.store.createInvite(key: house.hk, cap: cap);
        house.sync();

        var revoked = false;
        // Random concurrent uses and optional revokes across devices before sync.
        for (var step = 0; step < 15; step++) {
          final d = devs[rng.nextInt(devs.length)];
          final op = rng.nextInt(4);
          if (op == 0 && !revoked) {
            house.now += 1000;
            d.store.revokeInvite(created.record.id);
            revoked = true;
          } else {
            final reqId = hex(List<int>.filled(32, rng.nextInt(8)));
            final inv = d.store.invite(created.record.id)!;
            if (inv.state == FriendInviteState.active &&
                (d.store.hasInviteUse(inv.id, reqId) ||
                    d.store.inviteUses(inv.id).length < cap)) {
              house.now += 10;
              d.store.recordUse(inv.id, requester: reqId, name: 'R$step');
            }
          }
          if (rng.nextBool()) {
            // Pairwise partial sync.
            final a = devs[rng.nextInt(devs.length)].dev;
            final b = devs[rng.nextInt(devs.length)].dev;
            if (a != b) settle([a, b]);
          }
        }

        // Full convergence across all 3 devices.
        house.sync();
        final s0 = d0.store.invite(created.record.id)!.state;
        final s1 = d1.store.invite(created.record.id)!.state;
        final s2 = d2.store.invite(created.record.id)!.state;
        expect(s0, s1);
        expect(s1, s2);
        if (revoked) expect(s0, FriendInviteState.revoked);

        final u0 = d0.store.inviteUses(created.record.id).map((u) => u.requester).toSet();
        final u1 = d1.store.inviteUses(created.record.id).map((u) => u.requester).toSet();
        final u2 = d2.store.inviteUses(created.record.id).map((u) => u.requester).toSet();
        expect(u0, u1);
        expect(u1, u2);
        // Overshoot across racing devices is strictly bounded by cap * devices.
        expect(u0.length, lessThanOrEqualTo(cap * devs.length));
        house.close();
      }
    });
  });
}
