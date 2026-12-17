import 'dart:convert';
import 'dart:math';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/friends.dart';
import 'package:test/test.dart';

import 'friends_harness.dart';

void main() {
  late LoopNet net;
  late House a, b;

  setUp(() {
    net = LoopNet();
    a = House('Ana', net, seed: 1);
    b = House('Ben', net, seed: 2);
  });
  tearDown(() {
    a.close();
    b.close();
  });

  /// Ana's phone adds Ben through Ben's invite; Ben accepts.
  Future<(FriendDev, FriendDev)> befriend() async {
    final ap = a.add('a'), bp = b.add('b', role: DeviceRole.companion);
    await a.ready(ap);
    await b.ready(bp);
    final invite = bp.service.openAddWindow();
    final parsed = FriendInvite.parse(invite.toUri())!;
    final pending = await ap.service.addFromInvite(parsed);
    expect(pending.state, FriendState.pendingOut);
    final asked = bp.store.friend(ap.store.identityPublic!)!;
    expect(asked.state, FriendState.pendingIn);
    await bp.service.accept(asked.identity);
    expect(
      ap.store.friend(bp.store.identityPublic!)!.state,
      FriendState.friend,
    );
    return (ap, bp);
  }

  group('identity and roster', () {
    test('identity is sealed; the server sees only the public key', () async {
      final phone = a.add('a');
      final server = a.add('c', role: DeviceRole.server);
      final r = await a.ready(phone);
      expect(r.devices.map((d) => d.key), containsAll([phone.key, server.key]));
      expect(await r.verify(), isTrue);
      // The server can't open it and has no household key.
      expect(await server.store.identity(null), isNull);
      expect(server.store.identityPublic, r.identity);
      final raw =
          server.dev.db
                  .select(
                    "SELECT value FROM sync_log WHERE entity = 'friend_identity'",
                  )
                  .first['value']
              as String;
      expect(raw, isNot(contains('seed')));
      // Another phone with the key reads the same identity.
      final mac = a.add('b', role: DeviceRole.companion);
      a.sync();
      expect((await mac.store.identity(a.hk))!.publicHex, r.identity);
    });

    test('a roster is re-signed only when devices or name change', () async {
      final phone = a.add('a');
      final r1 = await a.ready(phone);
      final id = (await phone.store.identity(a.hk))!;
      expect(await phone.store.refreshRoster(id, 'Ana'), isNull);
      a.now += 1000;
      final mac = a.add('b', role: DeviceRole.companion);
      a.sync();
      final r2 = await phone.store.refreshRoster(id, 'Ana');
      expect(r2!.version, greaterThan(r1.version));
      expect(r2.dialOrder.first.key, mac.key);
      expect(await Roster.accept(r1, r2), same(r2));
      expect(await Roster.accept(r2, r1), isNull);
      // Removing a device drops it.
      phone.store.removeDevice(mac.dev.uid);
      a.now += 1000;
      final r3 = await phone.store.refreshRoster(id, 'Ana');
      expect(r3!.hasDevice(mac.key), isFalse);
    });

    test('a tampered roster fails to verify', () async {
      final phone = a.add('a');
      final r = await a.ready(phone);
      final j = r.toJson()..['name'] = 'Mallory';
      expect(await Roster.fromJson(j)!.verify(), isFalse);
      final other = await FriendIdentity.generate(random: Random(9));
      final forged = await Roster.sign(
        other,
        name: 'Ana',
        version: r.version + 1,
        devices: r.devices,
      );
      expect(await Roster.accept(r, forged), isNull);
    });
  });

  group('adding', () {
    test('add by invite, accept, then hello both ways', () async {
      final (ap, bp) = await befriend();
      final ben = ap.store.friend(bp.store.identityPublic!)!;
      expect(ap.store.relayOnly, isTrue);
      ap.store.relayOnly = false;
      a.sync();
      expect(ap.store.relayOnly, isFalse);
      expect(ben.grants.library, isFalse);
      expect(ben.grants.nowPlaying, isFalse);
      final after = await ap.service.hello(ben);
      expect(after.caps, contains(FriendCap.songCard));
      // The friend record syncs to the rest of Ana's household.
      final mac = a.add('m', role: DeviceRole.companion);
      a.sync();
      expect(mac.store.friend(ben.identity)!.isFriend, isTrue);
    });

    test('the add request goes to the device that showed the invite', () async {
      // Ben has an always-on server, dialed first for everything else; the
      // add window is open only on Ben's phone.
      final ap = a.add('a');
      final bs = b.add('s', role: DeviceRole.server);
      final bp = b.add('p');
      await a.ready(ap);
      await b.ready(bp);
      final invite = bp.service.openAddWindow(device: bp.key);
      final parsed = FriendInvite.parse(invite.toUri())!;
      expect(parsed.device, bp.key);
      expect(parsed.roster.dialOrder.first.key, bs.key);
      net.sent.clear();
      await ap.service.addFromInvite(parsed);
      expect(net.sent.map((e) => e.$2), [bp.key]);
      b.sync();
      expect(
        bs.store.friend(ap.store.identityPublic!)!.state,
        FriendState.pendingIn,
      );
      // A device key the roster doesn't list makes the invite invalid.
      final forged = invite.toUri().replaceFirst(bp.key, ap.key);
      expect(FriendInvite.parse(forged), isNull);
    });

    test('add requests are refused when the window is closed', () async {
      final ap = a.add('a'), bp = b.add('b');
      await a.ready(ap);
      await b.ready(bp);
      final invite = bp.service.openAddWindow();
      bp.service.closeAddWindow();
      await expectLater(
        ap.service.addFromInvite(invite),
        throwsA(isA<FriendProtocolError>()),
      );
      expect(ap.store.friend(bp.store.identityPublic!), isNull);
      // Expired windows too.
      final again = bp.service.openAddWindow(ttl: const Duration(minutes: 1));
      b.now += 120000;
      await expectLater(
        ap.service.addFromInvite(again),
        throwsA(isA<FriendProtocolError>()),
      );
    });

    test('a stranger is refused for everything but an add request', () async {
      final (_, bp) = await befriend();
      final stranger = randomKey(Random(77));
      final reply = FriendMessage.decode(
        await bp.service.handle(
          stranger,
          FriendMessage(FriendType.hello, body: {'caps': []}).encode(),
        ),
      );
      expect(reply.body['reason'], 'unknown_peer');
    });

    test('removing deletes everything held; their messages stop', () async {
      final (ap, bp) = await befriend();
      final ana = bp.store.friend(ap.store.identityPublic!)!;
      bp.store.removeFriend(ana.identity);
      expect(bp.store.friend(ana.identity), isNull);
      expect(bp.store.messages(friend: ana.identity), isEmpty);
      final ben = ap.store.friend(bp.store.identityPublic!)!;
      await expectLater(
        ap.service.hello(ben),
        throwsA(isA<FriendProtocolError>()),
      );
    });

    test('a new device of a friend is let in with a newer roster', () async {
      final (ap, bp) = await befriend();
      final ben = ap.store.friend(bp.store.identityPublic!)!;
      final bMac = b.add('n', role: DeviceRole.companion);
      b.sync();
      b.now += 1000;
      final id = (await bp.store.identity(b.hk))!;
      final r = (await bp.store.refreshRoster(id, 'Ben'))!;
      b.sync();
      // bMac says hello with the new roster before anyone pushed it.
      final reply = FriendMessage.decode(
        await ap.service.handle(
          bMac.key,
          FriendMessage(
            FriendType.hello,
            body: {'caps': FriendCap.all, 'roster': r.toJson()},
          ).encode(),
        ),
      );
      expect(reply.type, FriendType.ok);
      expect(ap.store.friend(ben.identity)!.roster.hasDevice(bMac.key), isTrue);
    });

    test('identity rotation moves the friend to the new key', () async {
      final (ap, bp) = await befriend();
      final old = bp.store.identityPublic!;
      b.now += 1000;
      final rot = (await bp.store.rotate(b.hk, 'Ben'))!;
      await bp.service.pushRotation(rot);
      expect(ap.store.friend(old), isNull);
      final moved = ap.store.friend(rot.to)!;
      expect(moved.isFriend, isTrue);
      // A forged rotation is refused.
      final evil = await FriendIdentity.generate(random: Random(5));
      final forgedRoster = await Roster.sign(
        evil,
        name: 'Ben',
        version: 1,
        devices: rot.roster.devices,
      );
      final forged = await IdentityRotation.make(evil, evil, forgedRoster);
      final j = forged.toJson()..['from'] = rot.to;
      final reply = FriendMessage.decode(
        await ap.service.handle(
          bp.key,
          FriendMessage(FriendType.rotate, body: {'rotation': j}).encode(),
        ),
      );
      expect(reply.body['reason'], 'bad_rotation');
    });
  });

  group('the line between households', () {
    test('file, stream, login and Soulseek requests are refused', () async {
      final (ap, bp) = await befriend();
      for (final type in [
        'file',
        'stream',
        'download',
        'get_file',
        'http',
        'api',
        'credentials',
        'household_login',
        'household_key',
        'soulseek',
        'soulseek_search',
        'search',
        'sync',
        'tunnel',
        'ok',
        'error',
      ]) {
        final reply = FriendMessage.decode(
          await bp.service.handle(
            ap.key,
            utf8.encode(
              jsonEncode({
                'v': 1,
                'type': type,
                'body': {'path': '/api/v1/files/x', 'song': 'abc'},
              }),
            ),
          ),
        );
        expect(reply.type, FriendType.error, reason: type);
        expect(
          reply.body['reason'],
          anyOf('unknown_type', 'not_a_request'),
          reason: type,
        );
      }
    });

    test('the allowlist names nothing that moves files or logins', () {
      for (final t in FriendType.requests) {
        expect(
          t,
          isNot(
            matches(
              RegExp(
                r'file|stream|download|login|key|soulseek|search|sync|http',
              ),
            ),
          ),
        );
      }
    });

    test(
      'malformed and oversized messages are refused, never thrown',
      () async {
        final (ap, bp) = await befriend();
        for (final bytes in <List<int>>[
          [0xff, 0xfe],
          utf8.encode('[]'),
          utf8.encode('{"type":"hello"}'),
          utf8.encode('{"v":1,"type":"hello","body":[]}'),
          utf8.encode('{"v":1,"type":"hello","id":"../x"}'),
          List.filled(kFriendMaxMessage + 1, 0x20),
        ]) {
          final reply = FriendMessage.decode(
            await bp.service.handle(ap.key, bytes),
          );
          expect(reply.type, FriendType.error);
        }
        // A small fuzz: random bytes never throw out of handle.
        final r = Random(3);
        for (var i = 0; i < 300; i++) {
          final bytes = List<int>.generate(
            r.nextInt(200),
            (_) => r.nextInt(256),
          );
          final reply = FriendMessage.decode(
            await bp.service.handle(ap.key, bytes),
          );
          expect(reply.type, FriendType.error);
        }
      },
    );

    test('a flood is rate limited per device', () async {
      final (ap, bp) = await befriend();
      var limited = 0;
      for (var i = 0; i < 200; i++) {
        final reply = FriendMessage.decode(
          await bp.service.handle(
            ap.key,
            FriendMessage(FriendType.ping).encode(),
          ),
        );
        if (reply.body['reason'] == 'rate_limited') limited++;
      }
      expect(limited, greaterThan(0));
    });

    test('friend cells never cross the friend link', () async {
      final (ap, bp) = await befriend();
      final ben = ap.store.friend(bp.store.identityPublic!)!;
      await ap.service.hello(ben);
      for (final (_, _, body) in net.sent) {
        final text = utf8.decode(body);
        expect(text, isNot(contains('friend_identity')));
        expect(text, isNot(contains('"seed"')));
      }
    });

    test('gate lists only friend roster keys', () async {
      final (ap, bp) = await befriend();
      final gate = ap.service.gate;
      expect(gate['allow'], [bp.key]);
      expect(gate['open'], isFalse);
    });
  });

  group('delivery', () {
    test('held messages wait for an offline friend and go once', () async {
      final (ap, bp) = await befriend();
      final ben = bp.store.identityPublic!;
      ap.store.queue(ben, FriendType.ping, {});
      net.down.add(bp.key);
      expect(await ap.service.deliver(), 0);
      expect(ap.store.messages(outgoing: true).first.tries, 1);
      net.down.remove(bp.key);
      expect(await ap.service.deliver(), 1);
      expect(await ap.service.deliver(), 0);
    });

    test('always-on devices are dialed first', () async {
      final (ap, bp) = await befriend();
      final server = b.add('s', role: DeviceRole.server);
      b.sync();
      b.now += 1000;
      final r = (await bp.store.refreshRoster(
        (await bp.store.identity(b.hk))!,
        'Ben',
      ))!;
      await bp.service.pushRoster(r);
      b.sync();
      net.sent.clear();
      final ben = ap.store.friend(bp.store.identityPublic!)!;
      expect(ben.roster.dialOrder.first.key, server.key);
      // The server's service has no identity but still answers hello for
      // the household, from the synced friend list.
      await ap.service.hello(ben);
      expect(net.sent.first.$2, server.key);
    });

    test('repeats are dropped by id', () async {
      final (ap, bp) = await befriend();
      final ana = ap.store.identityPublic!;
      expect(bp.store.receive(ana, 'song_card', 'm1', {}), isTrue);
      expect(bp.store.receive(ana, 'song_card', 'm1', {}), isFalse);
    });
  });

  group('matching a friend\'s song', () {
    late FriendDev me;
    setUp(() {
      me = a.add('a');
    });

    int song(Map<String, Object?> tags, {double seconds = 200}) =>
        me.dev.addSong('/m/${tags['title']}.flac', tags, seconds: seconds);

    test('ISRC, then MusicBrainz are exact', () {
      song({'title': 'One', 'artist': 'X', 'isrc': 'USRC17607839'});
      final m = matchForeign(
        me.dev.cat,
        ForeignSong.fromJson({
          'title': 'Other name',
          'artist': 'Y',
          'isrc': 'us-rc1-76-07839',
        })!,
      );
      expect(m.where, MatchWhere.here);
      expect(m.confidence, MatchConfidence.exact);
      expect(m.by, 'isrc');
    });

    test('artist and title with a close duration are probable', () {
      song({'title': 'Blue (feat. Z)', 'artist': 'The Band'}, seconds: 241);
      final close = matchForeign(
        me.dev.cat,
        const ForeignSong(title: 'blue', artist: 'the band', duration: 240),
      );
      expect(close.confidence, MatchConfidence.probable);
      final far = matchForeign(
        me.dev.cat,
        const ForeignSong(title: 'Blue', artist: 'The Band', duration: 300),
      );
      expect(far.found, isFalse);
    });

    test('a song only on another device is household, not here', () {
      final id = song({'title': 'Far', 'artist': 'A'});
      me.dev.db.execute(
        "UPDATE files SET origin = 'mirror' WHERE song_id = ?",
        [id],
      );
      final m = matchForeign(
        me.dev.cat,
        const ForeignSong(title: 'Far', artist: 'A'),
      );
      expect(m.where, MatchWhere.household);
    });

    test('no match is none; bad ids are dropped on parse', () {
      final s = ForeignSong.fromJson({
        'title': 'Nope',
        'artist': 'Nobody',
        'isrc': 'not an isrc',
        'mb_recording': 'x',
        'path': '/etc/passwd',
      })!;
      expect(s.isrc, isNull);
      expect(s.mbRecording, isNull);
      expect(s.toJson().containsKey('path'), isFalse);
      expect(matchForeign(me.dev.cat, s).found, isFalse);
    });
  });
}
