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
  void set(Map<String, Object?> gate) {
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
    final to = net.up[key];
    if (to == null || to.handler == null) throw StateError('unreachable');
    if (!to.allow.contains(id) && !to.open) throw StateError('refused');
    return to.handler!(id, body);
  }

  @override
  Future<void> stop() async {
    if (net.up[id] == this) net.up.remove(id);
  }
}

class LoopNet2 {
  final up = <String, LoopEndpoint>{};
  int starts = 0;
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
    List<String> caps = const [FriendCap.songCard],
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
      caps: caps,
      householdKey: () => role == DeviceRole.server ? null : hk,
      start: ({required allow, required open, required relayOnly}) async {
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

  group('song cards (F2)', () {
    String uidOf(Dev d, int songId) =>
        d.cat.db.select('SELECT uid FROM songs WHERE id = ?', [
              songId,
            ]).first['uid']
            as String;

    Future<(RtDev, RtDev)> friends({List<String>? bCaps}) async {
      final ap = a.add('a');
      final bp = bCaps == null ? b.add('b') : b.add('b', caps: bCaps);
      await a.settleAll();
      await b.settleAll();
      await ap.rt.add(await bp.rt.invite());
      await bp.rt.accept(bp.store.friends.single.identity);
      await bp.rt.closeInvite();
      return (ap, bp);
    }

    test(
      'a card arrives, matched, with note and start; no file data',
      () async {
        final (ap, bp) = await friends();
        final sent = ap.dev.addSong('/a/one.flac', {
          'title': 'Blue Train',
          'artist': 'John Coltrane',
          'isrc': 'USBN20100014',
        }, seconds: 643);
        bp.dev.addSong('/b/x.flac', {
          'title': 'Blue Train',
          'artist': 'John Coltrane',
          'isrc': 'US-BN2-01-00014',
        }, seconds: 642);
        final bIdentity = ap.store.friends.single.identity;
        final n = await ap.rt.sendSong(
          [bIdentity],
          uidOf(ap.dev, sent),
          note: '  this one  ',
          startMs: 102000,
        );
        expect(n, 1);
        expect(bp.rt.toJson()['unread'], 1);
        final card = bp.rt.cards.inbox().single;
        expect(card['from'], 'Ana');
        expect(card['note'], 'this one');
        expect(card['start_ms'], 102000);
        expect((card['match']! as Map)['where'], 'here');
        expect((card['match']! as Map)['confidence'], 'exact');
        // Identity only: no path, no file facts.
        expect('$card', isNot(contains('/a/one.flac')));
        expect('$card', isNot(contains('flac')));
        expect(ap.rt.cards.sent().single['state'], 'delivered');

        bp.rt.cards.markRead(card['key']! as String);
        expect(bp.rt.toJson()['unread'], 0);
      },
    );

    test('not in their library: grey, and "not this one" unmatches', () async {
      final (ap, bp) = await friends();
      final s1 = ap.dev.addSong('/a/1.flac', {
        'title': 'Unknown Tune',
        'artist': 'Nobody',
      });
      final s2 = ap.dev.addSong('/a/2.flac', {
        'title': 'Same Name',
        'artist': 'Someone',
      });
      bp.dev.addSong('/b/2.flac', {'title': 'Same Name', 'artist': 'Someone'});
      final to = [ap.store.friends.single.identity];
      await ap.rt.sendSong(to, uidOf(ap.dev, s1));
      a.now += 10;
      await ap.rt.sendSong(to, uidOf(ap.dev, s2));
      final inbox = bp.rt.cards.inbox();
      expect(inbox, hasLength(2));
      final grey = inbox.firstWhere(
        (c) => (c['song']! as Map)['title'] == 'Unknown Tune',
      );
      expect((grey['match']! as Map)['where'], 'none');
      final probable = inbox.firstWhere(
        (c) => (c['song']! as Map)['title'] == 'Same Name',
      );
      expect((probable['match']! as Map)['confidence'], 'probable');
      bp.rt.cards.notThis(probable['key']! as String);
      final after = bp.rt.cards.inbox().firstWhere(
        (c) => (c['song']! as Map)['title'] == 'Same Name',
      );
      expect((after['match']! as Map)['where'], 'none');
    });

    test('held while they are away, delivered by another device', () async {
      final ap = a.add('a'), ac = a.add('c', role: DeviceRole.companion);
      final bp = b.add('b');
      await a.settleAll();
      await b.settleAll();
      await ap.rt.add(await bp.rt.invite());
      await bp.rt.accept(bp.store.friends.single.identity);
      await bp.rt.closeInvite();
      a.sync();
      await a.settleAll();
      final song = ap.dev.addSong('/a/1.flac', {
        'title': 'Held',
        'artist': 'X',
      });
      // Ben's phone is away.
      final away = net.up.remove(bp.rt.deviceKey)!;
      final n = await ap.rt.sendSong([
        ap.store.friends.single.identity,
      ], uidOf(ap.dev, song));
      expect(n, 0);
      expect(ap.rt.cards.sent().single['state'], 'waiting');
      expect(ap.rt.toJson()['friends'], [
        isA<Map>().having((f) => f['waiting'], 'waiting', 1),
      ]);
      // The Companion has the outbox after a sync, and delivers once Ben
      // is back.
      a.sync();
      net.up[bp.rt.deviceKey] = away;
      await ac.rt.tick(deliverNow: true);
      expect(bp.rt.cards.inbox(), hasLength(1));
      a.sync();
      expect(ap.rt.cards.sent().single['state'], 'delivered');
      // A second device retrying the same card isn't a second card.
      await ap.rt.tick(deliverNow: true);
      expect(bp.rt.cards.inbox(), hasLength(1));
    });

    test('a friend whose cards are off: refused for good', () async {
      final (ap, bp) = await friends();
      final ana = bp.store.friends.single.identity;
      bp.rt.setGrants(ana, const FriendGrants(cards: false));
      final song = ap.dev.addSong('/a/1.flac', {'title': 'No', 'artist': 'X'});
      final n = await ap.rt.sendSong([
        ap.store.friends.single.identity,
      ], uidOf(ap.dev, song));
      expect(n, 0);
      expect(bp.rt.cards.inbox(), isEmpty);
      final s = ap.rt.cards.sent().single;
      expect(s['state'], 'refused');
      expect(s['refused'], 'not_allowed');
      expect(ap.rt.toJson()['friends'], [
        isA<Map>().having((f) => f['waiting'], 'waiting', 0),
      ]);
    });

    test('a household without the cap: the card waits', () async {
      final (ap, bp) = await friends(bCaps: const []);
      final song = ap.dev.addSong('/a/1.flac', {'title': 'Old', 'artist': 'X'});
      final n = await ap.rt.sendSong([
        ap.store.friends.single.identity,
      ], uidOf(ap.dev, song));
      expect(n, 0);
      expect(ap.rt.cards.sent().single['state'], 'waiting');
      expect(bp.rt.cards.inbox(), isEmpty);
    });

    test('cards are strict about what they carry', () {
      final c = SongCard.fromJson({
        'song': {
          'title': 'T',
          'artist': 'A',
          'duration': 100,
          'path': '/secret/file.flac',
          'url': 'http://x',
        },
        'note': 'x' * 900,
        'start_ms': 200000,
        'file': 'nope',
      })!;
      final j = '${c.toJson()}';
      expect(j, isNot(contains('secret')));
      expect(j, isNot(contains('http')));
      expect(j, isNot(contains('nope')));
      expect(c.note!.length, kSongCardNoteMax);
      expect(c.startMs, isNull, reason: 'past the end of the song');
      expect(
        SongCard.fromJson({
          'song': {'artist': 'no title'},
        }),
        isNull,
      );
    });

    test('the page actions send and list', () async {
      final (ap, bp) = await friends();
      final song = ap.dev.addSong('/a/1.flac', {'title': 'Act', 'artist': 'X'});
      final r = await friendAction(ap.rt, 'send', {
        'to': [ap.store.friends.single.identity],
        'song_uid': uidOf(ap.dev, song),
        'note': 'hi',
      });
      expect(r, {'sent': 1, 'held': 0});
      final box = await friendAction(bp.rt, 'inbox', {});
      expect((box['inbox']! as List).single['note'], 'hi');
      await friendAction(bp.rt, 'inbox/read', {});
      expect(bp.rt.cards.unread, 0);
      await expectLater(
        friendAction(ap.rt, 'send', {'to': [], 'song_uid': 'x'}),
        throwsA(isA<FriendActionRefused>()),
      );
      await expectLater(
        friendAction(ap.rt, 'send', {
          'to': [ap.store.friends.single.identity],
          'song_uid': 'gone',
        }),
        throwsA(isA<FriendActionRefused>()),
      );
    });
  });
}
