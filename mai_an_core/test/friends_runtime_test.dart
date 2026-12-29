// FriendsRuntime: the per-device glue the phone and the Companion share,
// over a loopback endpoint that enforces the gate like the Rust one.
import 'dart:async';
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
    net.dials[key] = (net.dials[key] ?? 0) + 1;
    if (net.stuck[key] case final c?) await c.future;
    final to = net.up[key];
    if (to == null || to.handler == null) throw StateError('unreachable');
    if (!to.allow.contains(id) && !to.open) throw StateError('refused');
    net.onDispatch?.call();
    return to.handler!(id, body);
  }

  /// How many times the runtime passed on a network change.
  int networkChanges = 0;

  @override
  Future<void> networkChanged() async {
    networkChanges++;
    // As maian_p2p: an unknown handle marks the endpoint stopped.
    if (gone) stopped = true;
  }

  Map<String, Object?> mockStatus = const {'online': true};

  @override
  Map<String, Object?> status() =>
      stopped ? const {'stopped': true} : mockStatus;

  @override
  Future<void> stop() async {
    stopped = true;
    if (net.up[id] == this) net.up.remove(id);
  }
}

class LoopNet2 {
  final up = <String, LoopEndpoint>{};
  int starts = 0;

  /// Dials per device key, answered or not.
  final dials = <String, int>{};

  /// Devices a dial hangs on until its completer completes, as one does
  /// for a phone that sleeps.
  final stuck = <String, Completer<void>>{};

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
    List<String> caps = const [FriendCap.songCard],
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
      caps: caps,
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
    // P1 (§7.1): household-wide invites prefer a capable always-on server/Companion
    // as `d` so even older clients (which dial only `d`) reach it while phones sleep.
    final link = await ap.rt.invite();
    expect(FriendInvite.parse(link)!.device, as.rt.deviceKey);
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

  group('a phone out of sight, linked to its computer', () {
    const linger = FriendsRuntime.restAfterMs;
    void later(int ms) {
      a.now += ms;
      b.now += ms;
    }

    /// Ana's phone and Companion, friends with Ben.
    Future<(RtDev, RtDev, RtDev)> friends() async {
      final ap = a.add(
        'a',
        caps: const [FriendCap.songCard, FriendCap.message],
      );
      final ac = a.add(
        'c',
        role: DeviceRole.companion,
        caps: const [FriendCap.songCard, FriendCap.message],
      );
      final bp = b.add(
        'b',
        caps: const [FriendCap.songCard, FriendCap.message],
      );
      await a.settleAll();
      await b.settleAll();
      await ap.rt.add(await bp.rt.invite());
      await bp.rt.accept(bp.store.friends.single.identity);
      await bp.rt.closeInvite();
      await a.settleAll();
      await a.settleAll();
      expect(ap.rt.running, isTrue);
      expect(ac.rt.running, isTrue);
      return (ap, ac, bp);
    }

    test('its endpoint rests; the computer takes what friends send', () async {
      final (ap, ac, bp) = await friends();
      later(linger);
      ap.rt.standIn = ac.store.deviceUid;
      await ap.rt.tick();
      expect(ap.rt.running, isFalse);
      expect(ap.rt.error, isNull);

      final to = bp.store.friends.single.identity;
      expect(await bp.rt.sendText(to, 'Hello'), isTrue);
      a.sync();
      expect(
        ap.store.messages(outgoing: false).map((m) => m.type),
        contains(FriendType.message),
      );

      // Many rounds with nothing to send don't bring it up.
      final starts = net.starts;
      for (var i = 0; i < 30; i++) {
        later(60 * 1000);
        await ap.rt.tick();
        await ap.rt.networkChanged();
      }
      expect(net.starts, starts);

      // On screen again: up at once.
      ap.rt.standIn = null;
      await ap.rt.tick(deliverNow: true);
      expect(ap.rt.running, isTrue);
    });

    test('a message to send opens it, then it rests again', () async {
      final (ap, ac, bp) = await friends();
      later(linger);
      ap.rt.standIn = ac.store.deviceUid;
      await ap.rt.tick();
      expect(ap.rt.running, isFalse);

      final to = ap.store.friends.single.identity;
      expect(await ap.rt.sendText(to, 'Hi'), isTrue);
      expect(ap.rt.running, isTrue);
      later(linger ~/ 2);
      await ap.rt.tick();
      expect(ap.rt.running, isTrue);
      later(linger);
      await ap.rt.tick();
      expect(ap.rt.running, isFalse);

      // One that can't go is tried at its turn, not kept waiting for.
      net.up.clear();
      expect(await ap.rt.sendText(to, 'Later'), isFalse);
      later(linger);
      await ap.rt.tick();
      expect(ap.rt.running, isFalse);
      final starts = net.starts;
      later(5 * 60 * 1000);
      await ap.rt.tick();
      expect(net.starts, starts + 1);
    });

    test('it stays up when nothing else could answer, or friends see what '
        'it plays', () async {
      final (ap, ac, bp) = await friends();
      later(linger);
      // Not a computer that runs friends.
      ap.rt.standIn = 'unknown';
      await ap.rt.tick();
      expect(ap.rt.running, isTrue);

      final to = ap.store.friends.single.identity;
      ap.rt.setGrants(to, const FriendGrants(nowPlaying: true));
      final song = ap.dev.addSong('/a/1.flac', {'title': 'T', 'artist': 'X'});
      final uid =
          ap.dev.cat.db.select('SELECT uid FROM songs WHERE id = ?', [
                song,
              ]).single['uid']
              as String;
      ap.rt.listen.report(PlayerNow(songUid: uid, posMs: 0, playing: true));
      later(linger);
      ap.rt.standIn = ac.store.deviceUid;
      await ap.rt.tick();
      expect(ap.rt.running, isTrue);

      ap.rt.setGrants(to, const FriendGrants());
      later(linger);
      await ap.rt.tick();
      expect(ap.rt.running, isFalse);
      expect(bp.rt.running, isTrue);

      // The computer's friend link was last seen up long ago.
      later(25 * 60 * 60 * 1000);
      await ap.rt.tick();
      expect(ap.rt.running, isTrue);
    });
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

  group('shared playlists (F3)', () {
    const caps = [FriendCap.songCard, FriendCap.sharedPlaylist];

    Future<(RtDev, RtDev)> friends() async {
      // Real time: catalogue edits carry wall clocks.
      a.now = b.now = DateTime.now().millisecondsSinceEpoch;
      final ap = a.add('a', caps: caps);
      final bp = b.add('b', caps: caps);
      await a.settleAll();
      await b.settleAll();
      await ap.rt.add(await bp.rt.invite());
      await bp.rt.accept(bp.store.friends.single.identity);
      await bp.rt.closeInvite();
      return (ap, bp);
    }

    /// Both households' clocks to the wall clock, a moment later.
    Future<void> live() async {
      await Future<void>.delayed(const Duration(milliseconds: 3));
      a.now = b.now = DateTime.now().millisecondsSinceEpoch;
      for (final d in [...a.devs, ...b.devs]) {
        d.dev.setNow(a.now);
      }
    }

    String playlist(Dev d, String name, List<int> songs, {String? smart}) {
      final uid = d.cat.newUid();
      d.cat.db.execute(
        'INSERT INTO playlists (uid, name, color, smart, created) '
        'VALUES (?, ?, ?, ?, 1)',
        [uid, name, '#336699', smart],
      );
      final pid = d.cat.db.lastInsertRowId;
      var pos = 0.0;
      for (final s in songs) {
        d.cat.db.execute(
          'INSERT INTO playlist_entries (uid, playlist_id, song_id, position) '
          'VALUES (?, ?, ?, ?)',
          [d.cat.newUid(), pid, s, pos += 1],
        );
      }
      return uid;
    }

    List<String> titles(Dev d, String uid) => [
      for (final r in d.cat.db.select(
        'SELECT s.title FROM playlist_entries e '
        'JOIN playlists p ON p.id = e.playlist_id '
        'JOIN songs s ON s.id = e.song_id WHERE p.uid = ? '
        'ORDER BY e.position',
        [uid],
      ))
        r['title'] as String,
    ];

    test('read-only: they see it matched; unshared, they keep a copy', () async {
      final (ap, bp) = await friends();
      final s1 = ap.dev.addSong('/a/1.flac', {
        'title': 'Blue Train',
        'artist': 'John Coltrane',
        'isrc': 'USBN20100014',
      });
      final s2 = ap.dev.addSong('/a/2.flac', {
        'title': 'Unknown Tune',
        'artist': 'Nobody',
      });
      bp.dev.addSong('/b/x.flac', {
        'title': 'Blue Train',
        'artist': 'John Coltrane',
        'isrc': 'USBN20100014',
      });
      final uid = playlist(ap.dev, 'Sunday', [s1, s2]);
      final ben = ap.store.friends.single.identity;
      String? shared;
      bp.rt.onShared = (from, title) => shared = '$from: $title';
      await ap.rt.setShares(uid, {ben: true});
      expect(shared, 'Ana: Sunday');

      final copy = bp.rt.shares.incoming().single;
      expect(copy['state'], 'shared');
      expect(copy['count'], 2);
      expect(bp.rt.toJson()['shared_new'], 1);
      final open = bp.rt.shares.open(copy['key']! as String);
      expect(bp.rt.toJson()['shared_new'], 0);
      final rows = open['rows']! as List;
      expect((rows[0] as Map)['match'], containsPair('where', 'here'));
      expect((rows[1] as Map)['match'], containsPair('where', 'none'));
      expect('$open', isNot(contains('/a/')));
      expect('$open', isNot(contains('flac')));
      // Shared editable, the grant still says no for a read-only share:
      // only the owner's choice counts, and this one was editable.
      expect(open['editable'], isTrue);

      // A second push with no change sends nothing new.
      final before = bp.store.cells.clockOf(
        FriendEntity.copy,
        copy['key']! as String,
      );
      await ap.rt.tick(deliverNow: true);
      expect(
        bp.store.cells.clockOf(FriendEntity.copy, copy['key']! as String),
        before,
      );

      // Read-only now: their edits are refused here and there.
      await ap.rt.setShares(uid, {ben: false});
      expect(bp.rt.shares.open(copy['key']! as String)['editable'], isFalse);
      expect(
        () => bp.rt.shares.edit(copy['key']! as String, {
          'op': 'title',
          'title': 'Mine',
        }),
        throwsStateError,
      );

      // Unshared: the copy stays, ended, and can be saved.
      await ap.rt.setShares(uid, {});
      final ended = bp.rt.shares.incoming().single;
      expect(ended['state'], 'ended');
      final mine = bp.rt.shares.save(ended['key']! as String);
      expect(titles(bp.dev, mine), ['Blue Train', 'Unknown Tune']);
      // The unknown one is a song without files (grey, Nowhere).
      final grey = bp.dev.cat.db
          .select(
            'SELECT COUNT(*) AS n FROM files f JOIN songs s ON s.id = f.song_id '
            "WHERE s.title = 'Unknown Tune'",
          )
          .first['n'];
      expect(grey, 0);
      expect(bp.rt.shares.incoming(), isEmpty);
    });

    test(
      'editable: their changes land, guarded; everyone gets the result',
      () async {
        final (ap, bp) = await friends();
        final s1 = ap.dev.addSong('/a/1.flac', {'title': 'One', 'artist': 'X'});
        final s2 = ap.dev.addSong('/a/2.flac', {'title': 'Two', 'artist': 'X'});
        final s3 = ap.dev.addSong('/a/3.flac', {
          'title': 'Three',
          'artist': 'X',
        });
        final theirs = bp.dev.addSong('/b/4.flac', {
          'title': 'Four',
          'artist': 'Y',
        });
        final uid = playlist(ap.dev, 'Road trip', [s1, s2, s3]);
        final ben = ap.store.friends.single.identity;
        await ap.rt.setShares(uid, {ben: true});
        final key = bp.rt.shares.incoming().single['key']! as String;

        final fourUid =
            bp.dev.cat.db.select('SELECT uid FROM songs WHERE id = ?', [
                  theirs,
                ]).first['uid']
                as String;
        await live();
        await bp.rt.editShared(key, {'op': 'add', 'song_uid': fourUid});
        await ap.rt.tick(deliverNow: true);
        final rows = bp.rt.shares.open(key)['rows']! as List;
        final one = (rows.first as Map)['id'];
        await bp.rt.editShared(key, {'op': 'move', 'id': one, 'to': 3});
        await ap.rt.tick(deliverNow: true);
        final two = (bp.rt.shares.open(key)['rows']! as List).first as Map;
        await bp.rt.editShared(key, {'op': 'remove', 'id': two['id']});
        await ap.rt.tick(deliverNow: true);
        await bp.rt.editShared(key, {'op': 'title', 'title': 'Road trip!'});
        await ap.rt.tick(deliverNow: true);

        expect(titles(ap.dev, uid), ['Three', 'Four', 'One']);
        expect(
          ap.dev.cat.db.select('SELECT name FROM playlists WHERE uid = ?', [
            uid,
          ]).first['name'],
          'Road trip!',
        );
        // Four wasn't in Ana's library: it is now, without files.
        expect(
          ap.dev.cat.db.select("SELECT 1 FROM songs WHERE title = 'Four'"),
          hasLength(1),
        );
        // The owner's version came back.
        final back = bp.rt.shares.open(key);
        expect(back['title'], 'Road trip!');
        expect(
          [for (final r in back['rows']! as List) (r as Map)['title']],
          ['Three', 'Four', 'One'],
        );
      },
    );

    test('offers outside the share or the grant are dropped', () async {
      final (ap, bp) = await friends();
      final s1 = ap.dev.addSong('/a/1.flac', {'title': 'One', 'artist': 'X'});
      final s2 = ap.dev.addSong('/a/2.flac', {'title': 'Two', 'artist': 'X'});
      await live();
      final shared = playlist(ap.dev, 'Shared', [s1]);
      final other = playlist(ap.dev, 'Private', [s2]);
      final ben = ap.store.friends.single.identity;
      final ana = bp.store.friends.single.identity;
      await ap.rt.setShares(shared, {ben: false});
      final benRec = ap.store.friend(ben)!;
      final sh = ap.rt.shares;

      expect(
        () => sh.applyOffer(benRec, 'x1', {
          'playlist': other,
          'ops': [
            {'op': 'title', 'title': 'Hacked'},
          ],
        }),
        throwsA(
          isA<FriendProtocolError>().having((e) => e.reason, 'r', 'not_shared'),
        ),
      );
      expect(
        () => sh.applyOffer(benRec, 'x2', {
          'playlist': shared,
          'ops': [
            {'op': 'title', 'title': 'Hacked'},
          ],
        }),
        throwsA(
          isA<FriendProtocolError>().having((e) => e.reason, 'r', 'read_only'),
        ),
      );

      sh.setShares(shared, {ben: true});
      final otherEntry =
          ap.dev.cat.db.select(
                'SELECT e.uid FROM playlist_entries e JOIN playlists p '
                'ON p.id = e.playlist_id WHERE p.uid = ?',
                [other],
              ).first['uid']
              as String;
      // An entry of another playlist, an owner field, a bad op: dropped.
      await live();
      final r = sh.applyOffer(benRec, 'x3', {
        'playlist': shared,
        'at': a.now,
        'ops': [
          {'op': 'remove', 'id': otherEntry},
          {'op': 'owner', 'to': ana},
          {'op': 'share', 'friends': []},
        ],
      });
      expect(r, (applied: 0, dropped: 3));
      expect(titles(ap.dev, other), ['Two']);

      // An old change loses to a newer one here; a clock far ahead is
      // taken as now, so it can't win over what happens next.
      final r2 = sh.applyOffer(benRec, 'x4', {
        'playlist': shared,
        'at': a.now - 60000,
        'ops': [
          {'op': 'title', 'title': 'Stale'},
        ],
      });
      expect(r2.dropped, 1);
      final r3 = sh.applyOffer(benRec, 'x5', {
        'playlist': shared,
        'at': a.now + const Duration(days: 365).inMilliseconds,
        'ops': [
          {'op': 'title', 'title': 'Future'},
        ],
      });
      expect(r3.applied, 1);
      // A repeat of the same message does nothing.
      expect(
        sh.applyOffer(benRec, 'x5', {
          'playlist': shared,
          'ops': [
            {'op': 'title', 'title': 'Again'},
          ],
        }),
        (applied: 0, dropped: 0),
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      a.now = DateTime.now().millisecondsSinceEpoch;
      ap.dev.cat.db.execute(
        "UPDATE playlists SET name = 'Owner' WHERE uid = ?",
        [shared],
      );
      expect(
        ap.dev.cat.db.select('SELECT name FROM playlists WHERE uid = ?', [
          shared,
        ]).first['name'],
        'Owner',
      );
    });

    test('smart playlists share their rule, never a path', () async {
      final (ap, bp) = await friends();
      final s1 = ap.dev.addSong('/a/1.flac', {'title': 'One', 'artist': 'X'});
      final live = playlist(ap.dev, 'Most played', [
        s1,
      ], smart: '{"kind":"mostPlayed","size":25}');
      final walk = playlist(
        ap.dev,
        'Walk',
        [s1],
        smart:
            '{"kind":"walk","size":10,"seed":"/a/1.flac","seed_label":"One"}',
      );
      final ben = ap.store.friends.single.identity;
      await ap.rt.setShares(live, {ben: true});
      await ap.rt.setShares(walk, {ben: true});
      final copies = bp.rt.shares.incoming();
      final l = copies.firstWhere((c) => c['title'] == 'Most played');
      final w = copies.firstWhere((c) => c['title'] == 'Walk');
      expect(l['rule'], 'Most played · 25 songs');
      expect(l['editable'], isFalse);
      expect(w['rule'], isNull);
      expect(w['editable'], isTrue);
      expect(
        bp.store.cells.all(FriendEntity.copy).toString(),
        isNot(contains('/a/1.flac')),
      );
      final mine = bp.rt.shares.save(l['key']! as String, asRule: true);
      final row = bp.dev.cat.db.select(
        'SELECT smart FROM playlists WHERE uid = ?',
        [mine],
      ).first;
      expect(row['smart'], contains('mostPlayed'));
      expect(titles(bp.dev, mine), isEmpty);
    });

    test('deleting the playlist or the friend ends the copy', () async {
      final (ap, bp) = await friends();
      final s1 = ap.dev.addSong('/a/1.flac', {'title': 'One', 'artist': 'X'});
      final p1 = playlist(ap.dev, 'Gone soon', [s1]);
      final p2 = playlist(ap.dev, 'Kept', [s1]);
      final ben = ap.store.friends.single.identity;
      await ap.rt.setShares(p1, {ben: false});
      await ap.rt.setShares(p2, {ben: false});
      ap.dev.cat.db.execute('DELETE FROM playlists WHERE uid = ?', [p1]);
      await ap.rt.tick(deliverNow: true);
      expect(ap.store.shares(playlist: p1), isEmpty);
      final byTitle = {
        for (final c in bp.rt.shares.incoming()) c['title']: c['state'],
      };
      expect(byTitle, {'Gone soon': 'ended', 'Kept': 'shared'});

      // Ben deletes a copy still shared: hidden, and updates don't bring
      // it back.
      final kept = bp.rt.shares.incoming().firstWhere(
        (c) => c['title'] == 'Kept',
      );
      bp.rt.shares.delete(kept['key']! as String);
      ap.dev.cat.db.execute(
        "UPDATE playlists SET name = 'Kept 2' WHERE uid = ?",
        [p2],
      );
      await ap.rt.tick(deliverNow: true);
      expect(bp.rt.shares.incoming().map((c) => c['title']), ['Gone soon']);

      // Ben removes Ana: what she shared stays, ended.
      await bp.rt.remove(bp.store.friends.single.identity);
      expect(bp.rt.shares.incoming().single['state'], 'ended');
    });

    test('the page actions share, list, open and save', () async {
      final (ap, bp) = await friends();
      final s1 = ap.dev.addSong('/a/1.flac', {'title': 'One', 'artist': 'X'});
      final uid = playlist(ap.dev, 'Mix', [s1]);
      final pid =
          ap.dev.cat.db.select('SELECT id FROM playlists WHERE uid = ?', [
                uid,
              ]).first['id']
              as int;
      final ben = ap.store.friends.single.identity;
      final g = await friendAction(ap.rt, 'share/get', {'playlist': pid});
      expect((g['friends']! as List).single, containsPair('shared', false));
      await friendAction(ap.rt, 'share/set', {
        'playlist': pid,
        'friends': [
          {'identity': ben, 'editable': true},
        ],
      });
      final out = await friendAction(ap.rt, 'shared', {});
      expect((out['outgoing']! as List).single, containsPair('title', 'Mix'));
      final inc = await friendAction(bp.rt, 'shared', {});
      final key = ((inc['incoming']! as List).single as Map)['key'];
      final open = await friendAction(bp.rt, 'shared/open', {'key': key});
      expect(open['title'], 'Mix');
      final saved = await friendAction(bp.rt, 'shared/save', {'key': key});
      expect(titles(bp.dev, saved['playlist']! as String), ['One']);
      expect(
        () => friendAction(ap.rt, 'share/get', {'playlist': 99999}),
        throwsA(isA<FriendActionRefused>()),
      );
    });
  });

  group('now playing and listening along (F4)', () {
    const caps = [
      FriendCap.songCard,
      FriendCap.nowPlaying,
      FriendCap.listenAlong,
      FriendCap.message,
    ];

    Future<void> flush() async {
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    String uidOf(Dev d, int songId) =>
        d.cat.db.select('SELECT uid FROM songs WHERE id = ?', [
              songId,
            ]).first['uid']
            as String;

    /// Ana and Ben, Ben's clock 5 s ahead. Ana lets Ben see what plays and
    /// listen along; [back] lets Ana follow Ben too.
    Future<(RtDev, RtDev)> friends({bool back = false}) async {
      b.now = a.now + 5000;
      final ap = a.add('a', caps: caps);
      final bp = b.add('b', caps: caps);
      await a.settleAll();
      await b.settleAll();
      await ap.rt.add(await bp.rt.invite());
      await bp.rt.accept(bp.store.friends.single.identity);
      await bp.rt.closeInvite();
      ap.rt.setGrants(
        ap.store.friends.single.identity,
        const FriendGrants(nowPlaying: true, listenAlong: true),
      );
      if (back) {
        bp.rt.setGrants(
          bp.store.friends.single.identity,
          const FriendGrants(nowPlaying: true, listenAlong: true),
        );
      }
      await flush();
      return (ap, bp);
    }

    void later(int ms) {
      a.now += ms;
      b.now += ms;
    }

    (int, int) song(RtDev ap, RtDev bp, String title, {bool both = true}) {
      final x = ap.dev.addSong('/a/$title.flac', {
        'title': title,
        'artist': 'Someone',
        'isrc': 'USAAA${(title.hashCode % 9000000 + 1000000)}',
      });
      final y = both
          ? bp.dev.addSong('/b/$title.flac', {
              'title': title,
              'artist': 'Someone',
              'isrc': 'USAAA${(title.hashCode % 9000000 + 1000000)}',
            })
          : -1;
      return (x, y);
    }

    group('a phone out of sight on mobile data', () {
      const linger = FriendsRuntime.restAfterMs;
      const visit = FriendsRuntime.visitEveryMs;

      /// A round of the phone's upkeep, [ms] later.
      Future<void> round(RtDev d, int ms) async {
        later(ms);
        await d.rt.tick();
        await flush();
      }

      test('rests while music friends see plays; each song opens it', () async {
        final (ap, bp) = await friends();
        final (x, _) = song(ap, bp, 'Tune');
        final (y, _) = song(ap, bp, 'Next');
        ap.rt.sparing = true;
        ap.rt.listen.report(
          PlayerNow(songUid: uidOf(ap.dev, x), posMs: 0, playing: true),
        );
        await flush();
        expect(ap.rt.running, isTrue);
        await round(ap, linger);
        expect(ap.rt.running, isFalse);
        final starts = net.starts;
        for (var i = 0; i < 4; i++) {
          await round(ap, 60 * 1000);
        }
        expect(net.starts, starts);

        ap.rt.listen.report(
          PlayerNow(songUid: uidOf(ap.dev, y), posMs: 0, playing: true),
        );
        await flush();
        expect(ap.rt.running, isTrue);
        final now = (bp.rt.toJson()['now']! as List).single as Map;
        expect((now['song']! as Map)['title'], 'Next');
        await round(ap, linger);
        expect(ap.rt.running, isFalse);

        // On screen, or on Wi-Fi: up at once, and it stays.
        ap.rt.sparing = false;
        await round(ap, 0);
        expect(ap.rt.running, isTrue);
        await round(ap, 10 * linger);
        expect(ap.rt.running, isTrue);
      });

      test('looks in every 15 minutes, and gets what waited', () async {
        final (ap, bp) = await friends();
        ap.rt.sparing = true;
        await round(ap, linger);
        expect(ap.rt.running, isFalse);
        final to = bp.store.friends.single.identity;
        expect(await bp.rt.sendText(to, 'Hello'), isFalse);
        bool came() => ap.store
            .messages(outgoing: false)
            .any((m) => m.type == FriendType.message);
        for (var t = 60 * 1000; t < visit; t += 60 * 1000) {
          await round(ap, 60 * 1000);
          expect(ap.rt.running, isFalse);
        }
        expect(came(), isFalse);
        await round(ap, 60 * 1000);
        expect(ap.rt.running, isTrue);
        await flush();
        expect(came(), isTrue);
        await round(ap, linger);
        expect(ap.rt.running, isFalse);
      });

      test('a listen-along keeps it up', () async {
        final (ap, bp) = await friends();
        final (x, _) = song(ap, bp, 'Tune');
        ap.rt.sparing = true;
        ap.rt.listen.report(
          PlayerNow(songUid: uidOf(ap.dev, x), posMs: 0, playing: true),
        );
        await flush();
        final ana = bp.store.friends.single.identity;
        // Resting: Ben is told when to try again.
        await round(ap, linger);
        await expectLater(
          bp.rt.listen.join(ana),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('next song starts'),
            ),
          ),
        );
        await round(ap, visit);
        expect(ap.rt.running, isTrue);
        await bp.rt.listen.join(ana);
        expect(ap.rt.listen.leading, isTrue);
        await round(ap, linger + 5000);
        expect(ap.rt.running, isTrue);
        await bp.rt.listen.leave();
        await flush();
        await round(ap, linger);
        expect(ap.rt.running, isFalse);
      });

      test('a friend who is away is not dialled every round', () async {
        final (ap, bp) = await friends();
        final (x, _) = song(ap, bp, 'Tune');
        await round(ap, 0);
        net.up.remove(bp.rt.deviceKey);
        ap.rt.sparing = true;
        ap.rt.listen.report(
          PlayerNow(songUid: uidOf(ap.dev, x), posMs: 0, playing: true),
        );
        await flush();
        await round(ap, linger);
        expect(ap.rt.running, isFalse);
        final dials = net.dials[bp.rt.deviceKey];
        for (var i = 0; i < 10; i++) {
          await round(ap, 60 * 1000);
          expect(ap.rt.running, isFalse);
        }
        expect(net.dials[bp.rt.deviceKey], dials);
      });
    });

    test('now playing: only with the grant, matched, cleared', () async {
      final (ap, bp) = await friends();
      final (x, _) = song(ap, bp, 'Tune');
      ap.rt.listen.report(
        PlayerNow(songUid: uidOf(ap.dev, x), posMs: 1000, playing: true),
      );
      await flush();
      final now = (bp.rt.toJson()['now']! as List).single as Map;
      expect(now['name'], 'Ana');
      expect((now['song']! as Map)['title'], 'Tune');
      expect((now['match']! as Map)['where'], 'here');
      expect(now['can_listen'], true);
      expect('$now', isNot(contains('/a/')));
      // Ben's other devices see it too (it is a household cell).
      final b2 = b.add('b2', caps: caps);
      b.sync();
      expect((b2.rt.toJson()['now']! as List), hasLength(1));

      // Stale after 12 minutes without a heartbeat.
      later(13 * 60 * 1000);
      expect(bp.rt.toJson()['now'], isEmpty);

      // A heartbeat brings it back; turning the grant off clears it.
      ap.rt.listen.heartbeat();
      await flush();
      expect(bp.rt.toJson()['now'], hasLength(1));
      ap.rt.setGrants(
        ap.store.friends.single.identity,
        const FriendGrants(listenAlong: true),
      );
      await flush();
      expect(bp.rt.toJson()['now'], isEmpty);
      ap.rt.listen.report(
        PlayerNow(songUid: uidOf(ap.dev, x), posMs: 9000, playing: true),
      );
      await flush();
      expect(bp.rt.toJson()['now'], isEmpty);
    });

    test('listening along: load, drift, seek, pause, missing song', () async {
      final (ap, bp) = await friends();
      final (x, y) = song(ap, bp, 'One');
      final (z, _) = song(ap, bp, 'Only Ana', both: false);
      final (w, w2) = song(ap, bp, 'Three');
      var woke = 0;
      bp.rt.onListenWake = () => woke++;
      ap.rt.listen.report(
        PlayerNow(songUid: uidOf(ap.dev, x), posMs: 10000, playing: true),
      );
      await flush();
      expect(ap.rt.toJson()['listen'], containsPair('leading', isEmpty));

      await friendAction(bp.rt, 'listen/join', {
        'friend': bp.store.friends.single.identity,
      });
      await flush();
      expect(woke, greaterThan(0));
      final leading = (ap.rt.toJson()['listen']! as Map)['leading'] as List;
      expect((leading.single as Map)['name'], 'Ben');
      expect(
        ((bp.rt.toJson()['listen']! as Map)['following']! as Map)['name'],
        'Ana',
      );

      // Ben plays nothing: load Ben's copy where Ana is (her clock, not his).
      later(500);
      var step = bp.rt.listen.report(const PlayerNow());
      expect(step.order!.kind, ListenOrderKind.load);
      expect(step.order!.songUid, uidOf(bp.dev, y));
      expect(step.order!.posMs, closeTo(10500, 20));
      expect(step.order!.playing, true);
      expect(step.everyMs, 1000);

      // In step: nothing to do.
      later(1000);
      ap.rt.listen.report(
        PlayerNow(songUid: uidOf(ap.dev, x), posMs: 11500, playing: true),
      );
      step = bp.rt.listen.report(
        PlayerNow(songUid: uidOf(bp.dev, y), posMs: 11520, playing: true),
      );
      expect(step.order, isNull);

      // A little off is not worth a jump in the music.
      later(3000);
      step = bp.rt.listen.report(
        PlayerNow(songUid: uidOf(bp.dev, y), posMs: 14800, playing: true),
      );
      expect(step.order, isNull);

      // Drifted 700 ms: looked at once more, then a seek.
      step = bp.rt.listen.report(
        PlayerNow(songUid: uidOf(bp.dev, y), posMs: 15200, playing: true),
      );
      expect(step.order, isNull);
      expect(step.everyMs, 1000);
      step = bp.rt.listen.report(
        PlayerNow(songUid: uidOf(bp.dev, y), posMs: 15200, playing: true),
      );
      expect(step.order!.kind, ListenOrderKind.seek);
      expect(step.order!.posMs, closeTo(14500, 20));

      // Ana seeks: the new state reaches Ben.
      later(100);
      ap.rt.listen.report(
        PlayerNow(songUid: uidOf(ap.dev, x), posMs: 60000, playing: true),
      );
      await flush();
      later(4000);
      step = bp.rt.listen.report(
        PlayerNow(songUid: uidOf(bp.dev, y), posMs: 18600, playing: true),
      );
      expect(step.order!.kind, ListenOrderKind.seek);
      expect(step.order!.posMs, closeTo(64000, 20));

      // Ana pauses: Ben pauses.
      later(100);
      ap.rt.listen.report(
        PlayerNow(songUid: uidOf(ap.dev, x), posMs: 64100, playing: false),
      );
      await flush();
      step = bp.rt.listen.report(
        PlayerNow(songUid: uidOf(bp.dev, y), posMs: 64100, playing: true),
      );
      expect(step.order!.kind, ListenOrderKind.pause);

      // A song Ben doesn't have: pause, and a card once (Q7).
      later(100);
      ap.rt.listen.report(
        PlayerNow(songUid: uidOf(ap.dev, z), posMs: 0, playing: true),
      );
      await flush();
      bp.rt.listen.report(
        PlayerNow(songUid: uidOf(bp.dev, y), posMs: 64100, playing: false),
      );
      bp.rt.listen.report(
        PlayerNow(songUid: uidOf(bp.dev, y), posMs: 64100, playing: false),
      );
      final inbox = bp.rt.cards.inbox();
      expect(inbox, hasLength(1));
      expect(inbox.single['note'], kListenMissedNote);
      expect((inbox.single['song']! as Map)['title'], 'Only Ana');

      // The next song Ben has: load it.
      later(100);
      ap.rt.listen.report(
        PlayerNow(songUid: uidOf(ap.dev, w), posMs: 0, playing: true),
      );
      await flush();
      step = bp.rt.listen.report(
        PlayerNow(songUid: uidOf(bp.dev, y), posMs: 64100, playing: false),
      );
      expect(step.order!.kind, ListenOrderKind.load);
      expect(step.order!.songUid, uidOf(bp.dev, w2));

      // Ben picks something else a while later: he took over.
      later(1000);
      bp.rt.listen.report(
        PlayerNow(songUid: uidOf(bp.dev, w2), posMs: 1000, playing: true),
      );
      later(4000);
      step = bp.rt.listen.report(
        PlayerNow(songUid: uidOf(bp.dev, y), posMs: 0, playing: true),
      );
      expect(step.order, isNull);
      await flush();
      expect((bp.rt.toJson()['listen']! as Map)['following'], isNull);
      expect((ap.rt.toJson()['listen']! as Map)['leading'], isEmpty);
    });

    Map<Object?, Object?>? following(RtDev d) =>
        (d.rt.toJson()['listen']! as Map)['following'] as Map?;

    /// Ana plays 'One' from the start and Ben follows, in step.
    Future<(RtDev, RtDev, String, String)> together() async {
      final (ap, bp) = await friends();
      final (x, y) = song(ap, bp, 'One');
      ap.rt.listen.report(
        PlayerNow(songUid: uidOf(ap.dev, x), posMs: 0, playing: true),
      );
      await flush();
      await bp.rt.listen.join(bp.store.friends.single.identity);
      await flush();
      expect(
        bp.rt.listen.report(const PlayerNow()).order!.kind,
        ListenOrderKind.load,
      );
      expect(following(bp)!['status'], 'loading');
      return (ap, bp, uidOf(ap.dev, x), uidOf(bp.dev, y));
    }

    test('a report that waited its turn is not drift', () async {
      final (_, bp, _, y) = await together();
      later(10000);
      final read = b.now;
      // Something else kept the library busy for two seconds.
      later(2000);
      for (var i = 0; i < 3; i++) {
        final step = bp.rt.listen.report(
          PlayerNow(songUid: y, posMs: 10000, playing: true, at: read),
        );
        expect(step.order, isNull);
        expect(step.everyMs, 3000);
      }
      expect(following(bp)!['status'], 'on');
    });

    test('a player that is slow to seek: learned, not chased', () async {
      final (_, bp, _, y) = await together();
      // Its clock: it lands 600 ms behind wherever it is sent.
      var from = 0, at = b.now, seeks = 0;
      void land(ListenOrder o) {
        from = o.posMs - 600;
        at = b.now;
      }

      from = -2500;
      for (var s = 0; s < 60; s++) {
        later(1000);
        final step = bp.rt.listen.report(
          PlayerNow(songUid: y, posMs: from + b.now - at, playing: true),
        );
        if (step.order case final o?) {
          expect(o.kind, ListenOrderKind.seek);
          seeks++;
          land(o);
        }
      }
      expect(seeks, lessThanOrEqualTo(2));
    });

    test('a pause here stays one when their next song starts', () async {
      final (ap, bp, _, y) = await together();
      final (n, n2) = song(ap, bp, 'Next');
      later(3000);
      bp.rt.listen.report(PlayerNow(songUid: y, posMs: 3000, playing: true));
      later(3000);
      bp.rt.listen.report(PlayerNow(songUid: y, posMs: 4000));
      expect(following(bp)!['status'], 'held');
      ap.rt.listen.report(
        PlayerNow(songUid: uidOf(ap.dev, n), posMs: 0, playing: true),
      );
      await flush();
      var step = bp.rt.listen.report(PlayerNow(songUid: y, posMs: 4000));
      expect(step.order!.kind, ListenOrderKind.load);
      expect(step.order!.playing, false);
      later(4000);
      final next = uidOf(bp.dev, n2);
      step = bp.rt.listen.report(PlayerNow(songUid: next));
      expect(step.order, isNull);
      // Play again: straight to where she is.
      step = bp.rt.listen.report(PlayerNow(songUid: next, playing: true));
      expect(step.order!.kind, ListenOrderKind.seek);
      expect(step.order!.posMs, closeTo(4000, 50));
    });

    test('a song that never comes is given up, not asked forever', () async {
      final (_, bp, _, _) = await together();
      var loads = 1;
      for (var s = 0; s < 40; s++) {
        later(1000);
        final step = bp.rt.listen.report(const PlayerNow());
        if (step.order?.kind == ListenOrderKind.load) loads++;
      }
      expect(loads, 2);
      expect(following(bp)!['status'], 'waiting');
    });

    test('stopping the player leaves', () async {
      final (ap, bp, _, y) = await together();
      later(1000);
      bp.rt.listen.report(PlayerNow(songUid: y, posMs: 1000, playing: true));
      bp.rt.listen.report(const PlayerNow(stopped: true));
      await flush();
      expect(following(bp), isNull);
      expect((ap.rt.toJson()['listen']! as Map)['leading'], isEmpty);
    });

    test('a local pause holds; playing again catches up', () async {
      final (ap, bp) = await friends();
      final (x, y) = song(ap, bp, 'One');
      ap.rt.listen.report(
        PlayerNow(songUid: uidOf(ap.dev, x), posMs: 0, playing: true),
      );
      await flush();
      await bp.rt.listen.join(bp.store.friends.single.identity);
      await flush();
      bp.rt.listen.report(const PlayerNow());
      later(5000);
      var step = bp.rt.listen.report(
        PlayerNow(songUid: uidOf(bp.dev, y), posMs: 1000, playing: false),
      );
      expect(step.order, isNull);
      later(5000);
      step = bp.rt.listen.report(
        PlayerNow(songUid: uidOf(bp.dev, y), posMs: 1000, playing: false),
      );
      expect(step.order, isNull);
      step = bp.rt.listen.report(
        PlayerNow(songUid: uidOf(bp.dev, y), posMs: 1000, playing: true),
      );
      expect(step.order!.kind, ListenOrderKind.seek);
      expect(step.order!.posMs, closeTo(10000, 20));
    });

    test('no grant, no listening; revoking ends it; silence drops', () async {
      final (ap, bp) = await friends();
      final (x, _) = song(ap, bp, 'One');
      final ana = bp.store.friends.single.identity;
      // Ben never let Ana follow him: no handing over to him.
      ap.rt.listen.report(
        PlayerNow(songUid: uidOf(ap.dev, x), posMs: 0, playing: true),
      );
      await flush();
      await bp.rt.listen.join(ana);
      final ben0 =
          (((ap.rt.toJson()['listen']! as Map)['leading']! as List).single
              as Map);
      expect(ben0['can_hand_over'], false);
      expect(
        () => ap.rt.listen.handOver(ben0['device']! as String),
        throwsA(isA<StateError>()),
      );
      await bp.rt.listen.leave();
      await flush();
      final ben = ap.store.friends.single.identity;
      ap.rt.listen.report(
        PlayerNow(songUid: uidOf(ap.dev, x), posMs: 0, playing: true),
      );
      await flush();
      ap.rt.setGrants(ben, const FriendGrants(nowPlaying: true));
      await flush();
      final now = (bp.rt.toJson()['now']! as List).single as Map;
      expect(now['can_listen'], false);
      expect(
        () => friendAction(bp.rt, 'listen/join', {'friend': ana}),
        throwsA(isA<FriendActionRefused>()),
      );

      ap.rt.setGrants(
        ben,
        const FriendGrants(nowPlaying: true, listenAlong: true),
      );
      await flush();
      await bp.rt.listen.join(ana);
      expect(ap.rt.listen.leading, true);
      ap.rt.setGrants(ben, const FriendGrants(nowPlaying: true));
      await flush();
      expect(ap.rt.listen.leading, false);
      expect(bp.rt.listen.following, false);
      expect(
        ((bp.rt.toJson()['listen']! as Map)['note']! as Map)['text'],
        'Ana stopped the listen-along',
      );

      // A follower that goes quiet is dropped after 45 s.
      ap.rt.setGrants(
        ben,
        const FriendGrants(nowPlaying: true, listenAlong: true),
      );
      await flush();
      await bp.rt.listen.join(ana);
      await flush();
      later(46000);
      ap.rt.listen.heartbeat();
      expect(ap.rt.listen.leading, false);
    });

    test('handing over: the follower leads, the leader follows', () async {
      final (ap, bp) = await friends(back: true);
      final (x, y) = song(ap, bp, 'One');
      ap.rt.listen.report(
        PlayerNow(songUid: uidOf(ap.dev, x), posMs: 0, playing: true),
      );
      await flush();
      await bp.rt.listen.join(bp.store.friends.single.identity);
      await flush();
      bp.rt.listen.report(
        PlayerNow(songUid: uidOf(bp.dev, y), posMs: 0, playing: true),
      );
      final dev =
          (((ap.rt.toJson()['listen']! as Map)['leading']! as List).single
                  as Map)['device']
              as String;
      await friendAction(ap.rt, 'listen/handover', {'device': dev});
      await flush();
      expect(bp.rt.listen.following, false);
      expect(bp.rt.listen.leading, true);
      expect(ap.rt.listen.following, true);

      // Ana leaves: Ben leads nobody.
      await ap.rt.listen.leave();
      await flush();
      expect(bp.rt.listen.leading, false);
    });

    test('a household without the caps never gets now playing', () async {
      b.now = a.now;
      final ap = a.add('a', caps: caps);
      final bp = b.add('b');
      await a.settleAll();
      await b.settleAll();
      await ap.rt.add(await bp.rt.invite());
      await bp.rt.accept(bp.store.friends.single.identity);
      await bp.rt.closeInvite();
      ap.rt.setGrants(
        ap.store.friends.single.identity,
        const FriendGrants(nowPlaying: true, listenAlong: true),
      );
      final (x, _) = song(ap, bp, 'One');
      ap.rt.listen.report(
        PlayerNow(songUid: uidOf(ap.dev, x), posMs: 0, playing: true),
      );
      await flush();
      expect(bp.rt.toJson()['now'], isEmpty);
      expect(
        bp.rt.service.log.where((l) => l.what.contains('unsupported')),
        isEmpty,
      );
    });
  });

  group('taste (F6)', () {
    const caps = [FriendCap.songCard, FriendCap.taste];

    Future<(RtDev, RtDev)> friends({
      bool grant = true,
      bool library = false,
    }) async {
      b.now = a.now;
      final ap = a.add('a', caps: caps);
      final bp = b.add('b', caps: caps);
      await a.settleAll();
      await b.settleAll();
      await ap.rt.add(await bp.rt.invite());
      await bp.rt.accept(bp.store.friends.single.identity);
      await bp.rt.closeInvite();
      if (grant) {
        ap.rt.setGrants(
          ap.store.friends.single.identity,
          FriendGrants(taste: true, library: library),
        );
      }
      return (ap, bp);
    }

    /// [d] has [title] by [artist], played [n] times.
    void played(RtDev d, String title, String artist, int n) {
      final id = d.dev.addSong('/${d.dev.cat.hashCode}/$title.flac', {
        'title': title,
        'artist': artist,
      });
      for (var i = 0; i < n; i++) {
        d.dev.cat.recordPlay(
          id,
          at: a.now / 1000 - 3600 - i,
          event: 'completed',
        );
      }
    }

    test('overlap, circle and a walk, from counts and names only', () async {
      final (ap, bp) = await friends();
      played(ap, 'Glass', 'Nia', 9);
      played(ap, 'Stone', 'Nia', 4);
      played(ap, 'River', 'Odo', 3);
      played(ap, 'Quiet', 'Pell', 0);
      played(bp, 'Glass', 'Nia', 2);
      played(bp, 'River', 'Odo', 5);
      played(bp, 'Moss', 'Quin', 7);
      // A year-old play doesn't count.
      final old = ap.dev.addSong('/a/old.flac', {
        'title': 'Old',
        'artist': 'Zed',
      });
      ap.dev.cat.recordPlay(
        old,
        at: a.now / 1000 - 400 * 86400,
        event: 'completed',
      );

      final v = (await friendAction(bp.rt, 'taste', const {}))['taste']! as Map;
      final f = (v['friends']! as List).single as Map;
      expect(f['name'], 'Ana');
      expect(f['state'], 'ok');
      expect(f['match'], inInclusiveRange(1, 99));
      expect(f['artists'], ['Odo', 'Nia']); // by the smaller share
      // Without the whole-list grant only played songs count: 3 of them,
      // and Ben has 2.
      expect(f['of'], 3);
      expect(f['common'], 2);
      expect(f['whole_list'], false);
      final top = (f['top']! as List).cast<Map>();
      expect(top.map((t) => t['title']), ['Glass', 'Stone', 'River']);
      expect(top.map((t) => t['where']), ['here', 'none', 'here']);
      expect(v['circle'], isNotEmpty);
      expect(((v['circle']! as List).first as Map)['people'], 2);
      // Nothing about files crossed.
      expect('$v', isNot(contains('.flac')));

      final walk = await friendAction(bp.rt, 'taste/walk', {
        'identity': bp.store.friends.single.identity,
      });
      expect((walk['songs']! as List), hasLength(2));

      // The whole list: Quiet (never played) counts too.
      ap.rt.setGrants(
        ap.store.friends.single.identity,
        const FriendGrants(taste: true, library: true),
      );
      final w =
          (await friendAction(bp.rt, 'taste', const {
                'refresh': true,
              }))['taste']!
              as Map;
      final g = (w['friends']! as List).single as Map;
      expect(g['of'], 5);
      expect(g['songs'], 5);
      expect(g['whole_list'], true);
    });

    test('without the grant they get nothing', () async {
      final (ap, bp) = await friends(grant: false);
      played(ap, 'Glass', 'Nia', 3);
      final v = (await friendAction(bp.rt, 'taste', const {}))['taste']! as Map;
      final f = (v['friends']! as List).single as Map;
      expect(f['state'], 'not_shared');
      expect(f.containsKey('top'), false);
      await expectLater(
        friendAction(bp.rt, 'taste/walk', {
          'identity': bp.store.friends.single.identity,
        }),
        throwsA(isA<FriendActionRefused>()),
      );
    });

    test('a summary parses strictly and stays small', () {
      expect(TasteSummary.fromJson('x'), isNull);
      final s = TasteSummary.fromJson({
        'artists': [
          {'name': 'A', 'plays': 3},
          {'name': 7},
          {'name': '', 'plays': 1},
        ],
        'keys': ['short', 'AAAAAAAAAAA', 'BBBBBBBBBBB/'],
        'top': [
          {'title': 'T', 'artist': 'A', 'plays': -4},
        ],
      })!;
      expect(s.artists.map((x) => x.name), ['A']);
      expect(s.keys, {'AAAAAAAAAAA'});
      expect(s.top.single.plays, 0);
      expect(tasteKey('a\u0000b'), hasLength(11));
    });
  });

  group('presets (F7)', () {
    const caps = [FriendCap.songCard, FriendCap.presets];
    const eq = {
      'kind': 'eq',
      'name': '  Late night  ',
      'note': 'for headphones',
      'gains': [3, 2, 1, 0, 0, -1, -2, 0, 1, 99],
    };
    const punch = {
      'kind': 'punch',
      'name': 'Drums',
      'punch': {
        'crossovers_hz': [500, 120, 3000],
        'amounts': [0.6, 0.3, 0.1, 0.0],
        'attack_ms': 5,
        'release_ms': 60,
        'memory_ms': 400,
        'max_boost_db': 8,
        'floor_db': -50,
        'smooth_ms': 3,
        'output_db': -1,
        'ceiling_db': -0.3,
        'limiter_release_ms': 80,
        'path': '/secret/file.flac',
      },
    };

    Future<(RtDev, RtDev)> friends({List<String> bCaps = caps}) async {
      final ap = a.add('a', caps: caps);
      final bp = b.add('b', caps: bCaps);
      await a.settleAll();
      await b.settleAll();
      await ap.rt.add(await bp.rt.invite());
      await bp.rt.accept(bp.store.friends.single.identity);
      await bp.rt.closeInvite();
      return (ap, bp);
    }

    test('an EQ and a Punch preset arrive, checked and clamped', () async {
      final (ap, bp) = await friends();
      final to = ap.store.friends.single.identity;
      final r = await friendAction(ap.rt, 'presets/send', {
        'to': [to],
        'preset': eq,
      });
      expect(r, {'sent': 1, 'held': 0});
      await friendAction(ap.rt, 'presets/send', {'to': to, 'preset': punch});
      expect(bp.rt.toJson()['presets_new'], 2);
      final got =
          (await friendAction(bp.rt, 'presets', const {}))['inbox']! as List;
      expect(got, hasLength(2));
      final e = got.firstWhere((x) => (x as Map)['kind'] == 'eq') as Map;
      expect(e['name'], 'Late night');
      expect(e['note'], 'for headphones');
      expect(e['from'], 'Ana');
      expect((e['gains']! as List).last, 12.0);
      final p = got.firstWhere((x) => (x as Map)['kind'] == 'punch') as Map;
      expect((p['punch']! as Map)['crossovers_hz'], [120.0, 500.0, 3000.0]);
      expect('$got', isNot(contains('secret')));
      await friendAction(bp.rt, 'presets/read', const {});
      expect(bp.rt.toJson()['presets_new'], 0);
      await friendAction(bp.rt, 'presets/delete', {'key': e['key']});
      expect(bp.rt.presets.inbox(), hasLength(1));
      final sent =
          (await friendAction(ap.rt, 'presets', const {}))['sent']! as List;
      expect(sent.map((x) => (x as Map)['state']), everyElement('delivered'));
    });

    test('refused without the cards grant; bad presets never go', () async {
      final (ap, bp) = await friends();
      bp.rt.setGrants(
        bp.store.friends.single.identity,
        const FriendGrants(cards: false),
      );
      final to = ap.store.friends.single.identity;
      await ap.rt.sendPreset([to], eq);
      expect(bp.rt.presets.inbox(), isEmpty);
      expect(ap.rt.presets.sent().single['state'], 'refused');
      await expectLater(
        friendAction(ap.rt, 'presets/send', {
          'to': [to],
          'preset': {
            'kind': 'eq',
            'name': 'x',
            'gains': [1, 2],
          },
        }),
        throwsA(isA<FriendActionRefused>()),
      );
    });

    test(
      'a friend on an older Mai An gets nothing until they update',
      () async {
        final (ap, bp) = await friends(bCaps: const [FriendCap.songCard]);
        final to = ap.store.friends.single.identity;
        expect(await ap.rt.sendPreset([to], eq), 0);
        expect(ap.rt.presets.sent().single['state'], 'waiting');
        expect(bp.rt.presets.inbox(), isEmpty);
      },
    );

    test('strict parsing', () {
      expect(SoundPreset.fromJson({'kind': 'lyrics', 'name': 'x'}), isNull);
      expect(SoundPreset.fromJson({...eq, 'name': '  '}), isNull);
      expect(
        SoundPreset.fromJson({
          ...punch,
          'punch': {
            ...punch['punch']! as Map,
            'crossovers_hz': [100, 110],
            'amounts': [0, 0, 0],
          },
        }),
        isNull,
      );
      final long = SoundPreset.fromJson({...eq, 'name': 'n' * 300})!;
      expect(long.name, hasLength(kPresetNameMax));
    });

    test("what can be sent: own EQ presets, a moved EQ, the Punch", () {
      final out = sendablePresets({
        'eq': {
          'activePreset': 'Custom',
          'gains': List.filled(10, 1.0),
          'customPresets': {
            'Mine': List.filled(10, 2.0),
            'Broken': [1, 2],
          },
          'systemPresets': {'Rock': List.filled(10, 3.0)},
        },
        'punch': {
          ...punch['punch']! as Map,
          'preset': 'Heavy',
          'ranges': {'x': 1},
        },
      });
      expect(out.map((p) => p['name']), ['Mine', 'My EQ', 'Heavy']);
      expect('${out.last}', isNot(contains('ranges')));
    });

    test('own Punch presets can be sent; the newer numbers go along', () {
      final now = {...punch['punch']! as Map, 'ease': 0.5, 'headroom_db': 9};
      final out = sendablePresets({
        'punch': {
          ...now,
          'preset': 'Gym',
          'customPresets': {'Gym': punch['punch'], 'Car': punch['punch']},
        },
      });
      expect(out.map((p) => p['name']), ['Car', 'Gym']);
      expect((out.first['punch']! as Map).containsKey('ease'), isFalse);
      expect((out.last['punch']! as Map)['ease'], 0.5);
      expect((out.last['punch']! as Map)['headroom_db'], 6);
    });
  });

  group('messages and chats (Together T0)', () {
    const caps = [FriendCap.songCard, FriendCap.presets, FriendCap.message];

    Future<(RtDev, RtDev)> friends({List<String> bCaps = caps}) async {
      final ap = a.add('a', caps: caps);
      final bp = b.add('b', caps: bCaps);
      await a.settleAll();
      await b.settleAll();
      await ap.rt.add(await bp.rt.invite());
      await bp.rt.accept(bp.store.friends.single.identity);
      await bp.rt.closeInvite();
      return (ap, bp);
    }

    test('a message arrives in a thread, both ways, with read state', () async {
      final (ap, bp) = await friends();
      final toB = ap.store.friends.single.identity;
      final toA = bp.store.friends.single.identity;
      String? noticed;
      bp.rt.onText = (id, name, t) => noticed = '$name: ${t.text}';
      final r = await friendAction(ap.rt, 'chat/send', {
        'identity': toB,
        'text': '  hello there  ',
      });
      expect(r['sent'], true);
      expect(noticed, 'Ana: hello there');
      expect(bp.rt.toJson()['chat_unread'], 1);
      a.now += 1000;
      b.now += 1000;
      await bp.rt.sendText(toA, 'hi back');
      final thread =
          (await friendAction(ap.rt, 'chat', {'identity': toB}))['thread']!
              as List;
      expect(thread.map((x) => (x as Map)['text']), ['hello there', 'hi back']);
      expect((thread.first as Map).containsKey('spans'), isFalse);
      a.now += 1000;
      b.now += 1000;
      await bp.rt.sendText(toA, 'look https://example.com and magnet:?xt=1');
      final linked =
          ((await friendAction(ap.rt, 'chat', {'identity': toB}))['thread']!
                      as List)
                  .last
              as Map;
      expect(
        [
          for (final x in linked['spans']! as List)
            if ((x as Map)['url'] != null) x['url'],
        ],
        ['https://example.com'],
      );
      expect((thread.first as Map)['out'], true);
      expect((thread.first as Map)['state'], 'delivered');
      expect((thread.last as Map)['out'], false);
      final rows =
          (await friendAction(bp.rt, 'chats', const {}))['chats']! as List;
      expect((rows.single as Map)['unread'], 1);
      expect(
        (rows.single as Map)['last'],
        'look https://example.com and magnet:?xt=1',
      );
      expect((rows.single as Map)['last_type'], 'message');
      expect((rows.single as Map)['last_play'], isNull);
      await friendAction(bp.rt, 'chat/read', {'identity': toA});
      expect(bp.rt.toJson()['chat_unread'], 0);
      expect(
        (bp.rt.toJson()['friends']! as List).single,
        containsPair('messages', true),
      );
    });

    test('notice kinds and muted friends are kept for the household', () async {
      final (ap, _) = await friends();
      final toB = ap.store.friends.single.identity;
      await friendAction(ap.rt, 'notify/kind', {'kind': 'song', 'on': false});
      await friendAction(ap.rt, 'notify/mute', {'identity': toB});
      expect(ap.rt.toJson()['notify'], {
        'off': ['song'],
        'muted': [toB],
      });
      await friendAction(ap.rt, 'notify/kind', {'kind': 'song', 'on': true});
      await friendAction(ap.rt, 'notify/mute', {'identity': toB, 'on': false});
      expect(ap.rt.toJson()['notify'], {'off': [], 'muted': []});
      await expectLater(
        friendAction(ap.rt, 'notify/kind', {'kind': 'soulseek'}),
        throwsA(isA<FriendActionRefused>()),
      );
    });

    test('messages are plain, capped, and need the cards grant', () async {
      final (ap, bp) = await friends();
      final toB = ap.store.friends.single.identity;
      await expectLater(
        friendAction(ap.rt, 'chat/send', {'identity': toB, 'text': '   '}),
        throwsA(isA<FriendActionRefused>()),
      );
      await ap.rt.sendText(toB, 'x' * 5000);
      final got = bp.rt.chats.thread(bp.store.friends.single.identity);
      expect((got.single['text']! as String).length, kFriendTextMax);
      expect(FriendText.fromJson({'text': 'hi', 'file': '/a.flac'})!.toJson(), {
        'text': 'hi',
      });
      bp.rt.setGrants(
        bp.store.friends.single.identity,
        const FriendGrants(cards: false),
      );
      a.now += 1000;
      await ap.rt.sendText(toB, 'blocked');
      expect(ap.rt.chats.thread(toB).last['state'], 'refused');
    });

    test('an older Mai An without the cap: the message waits', () async {
      final (ap, bp) = await friends(bCaps: const [FriendCap.songCard]);
      final toB = ap.store.friends.single.identity;
      expect(await ap.rt.sendText(toB, 'later'), false);
      // Their caps are known: it waits for their update, and says so (C1).
      expect(ap.rt.chats.thread(toB).single['state'], 'needs_update');
      expect(bp.rt.chats.unread(), 0);
      expect(
        (ap.rt.toJson()['friends']! as List).single,
        containsPair('messages', false),
      );
    });

    test('5.3 fixes: states, writer time, paging, no-wait send', () async {
      final (ap, bp) = await friends();
      final toB = ap.store.friends.single.identity;
      final toA = bp.store.friends.single.identity;
      // Sent at a's time; b's clock is later: b shows a's time.
      b.now += 60000;
      await ap.rt.sendText(toB, 'one');
      final got = bp.rt.chats.thread(toA).single;
      expect(got['sent_at'], a.now);
      expect(got['at'] as int, greaterThanOrEqualTo(got['sent_at'] as int));
      // A writer clock ahead of ours is clamped to arrival.
      a.now += 3600000;
      b.now += 1000;
      await ap.rt.sendText(toB, 'two');
      final two = bp.rt.chats.thread(toA).last;
      expect(two['sent_at'], two['at']);
      // Paging.
      final p1 = await friendAction(bp.rt, 'chat', {
        'identity': toA,
        'limit': 1,
      });
      expect(p1['more'], false); // below the floor of 20: all shown
      expect((p1['thread']! as List).length, 2);
      final page = bp.rt.chats.page(toA, limit: 1);
      expect(page.more, true);
      expect(page.items.single['text'], 'two');
      // wait: false comes back at once, as sending, then goes.
      b.now += 1000;
      final r = await friendAction(ap.rt, 'chat/send', {
        'identity': toB,
        'text': 'three',
        'wait': false,
      });
      expect(r['sent'], false);
      // Shown at once; the in-memory link may already have carried it.
      expect(((r['thread']! as List).last as Map)['text'], 'three');
      expect(
        ((r['thread']! as List).last as Map)['state'],
        anyOf('sending', 'delivered'),
      );
      await ap.rt.tick(); // the background delivery is serialised before
      expect(ap.rt.chats.thread(toB).last['state'], 'delivered');
      expect(bp.rt.chats.thread(toA).last['text'], 'three');
      // Refused for good: the reason in words.
      bp.rt.setGrants(toA, const FriendGrants(cards: false));
      a.now += 1000;
      await ap.rt.sendText(toB, 'no');
      final no = ap.rt.chats.thread(toB).last;
      expect(no['state'], 'refused');
      expect(no['reason'], contains("aren't taking"));
      final rows =
          (await friendAction(ap.rt, 'chats', const {}))['chats']! as List;
      expect((rows.single as Map)['last_state'], 'refused');
    });

    test(
      'the friend device that answered goes first next time (C11)',
      () async {
        const caps = [FriendCap.songCard, FriendCap.message];
        final ap = a.add('a', caps: caps);
        final bp = b.add('b', caps: caps);
        final bm = b.add('m', role: DeviceRole.companion, caps: caps);
        await a.settleAll();
        await b.settleAll();
        await ap.rt.add(await bp.rt.invite());
        await bp.rt.accept(bp.store.friends.single.identity);
        await bp.rt.closeInvite();
        await b.settleAll();
        final toB = ap.store.friends.single.identity;
        final dialOrder = ap.store.friend(toB)!.roster.dialOrder;
        expect(dialOrder.first.key, bm.rt.deviceKey);
        // Their Companion is asleep: at most one message tries it first.
        net.up.remove(bm.rt.deviceKey);
        net.dials.clear();
        for (final t in ['one', 'two', 'three']) {
          a.now += 1000;
          await ap.rt.sendText(toB, t);
        }
        expect(net.dials[bm.rt.deviceKey] ?? 0, lessThanOrEqualTo(1));
        final got = bp.rt.chats.thread(bp.store.friends.single.identity);
        expect(got.map((m) => m['text']), containsAll(['one', 'two', 'three']));
      },
    );

    test('a full inbox makes room from read items, else says too_many', () {
      final store = b.add('x').store..inboxCap = 5;
      const who = 'friend-id';
      for (var i = 0; i < 5; i++) {
        store.receive(who, FriendType.message, 'm$i', {'text': '$i'});
      }
      expect(
        () => store.receive(who, FriendType.message, 'over', {'text': 'x'}),
        throwsA(isA<FriendInboxFull>()),
      );
      final oldest = store.messages(friend: who).last;
      store.markRead(oldest);
      expect(
        store.receive(who, FriendType.message, 'over', {'text': 'x'}),
        true,
      );
      expect(store.messages(friend: who).length, 5);
      expect(
        store.messages(friend: who).any((m) => m.key == oldest.key),
        false,
      );
    });

    test('download links stay plain text; ordinary links can be tapped', () {
      final s = chatSpans(
        'see https://example.com/a. or magnet:?xt=urn:btih:abc and '
        'slsk://user/Music/x.flac, http://t.org/f.torrent',
      );
      final links = [
        for (final x in s)
          if (x.url != null) x.url,
      ];
      expect(links, ['https://example.com/a']);
      expect(s.map((x) => x.text).join(), contains('magnet:?xt=urn:btih:abc'));
      expect(isDownloadLink('slsk://u/x'), true);
      expect(isDownloadLink('https://x.org/a.TORRENT?x=1'), true);
      expect(isDownloadLink('https://x.org/a'), false);
      expect(chatSpans('no links'), hasLength(1));
    });
  });

  group('invitation-only device', () {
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
      expect(
        friendErrorText(const FriendProtocolError('duplicate')),
        'Already listed in Friends.',
      );
      expect(ap.store.friends, hasLength(1));
      await bp.rt.accept(bp.store.friends.single.identity);
      expect(ap.store.friends.single.state, FriendState.friend);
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
      // P2 (§7.3): when the peer is unreachable (offline/closed), the request
      // is saved as pendingOut in the handshake outbox rather than discarded.
      final queued = await ap.rt.add(link);
      expect(queued.state, FriendState.pendingOut);
      expect(queued.ask?.delivered, isFalse);
      expect(queued.ask?.lastError, 'offline');
      expect(ap.store.messages(outgoing: true), hasLength(1));
    });

    test(
      'accepting queues add_accept in handshake-only outbox when offline (P2)',
      () async {
        final ap = a.add('a', invitationsOnly: true), bp = b.add('b');
        await a.settleAll();
        await b.settleAll();
        await bp.rt.add(await ap.rt.invite());
        final asked = ap.store.friends.single;
        expect(asked.state, FriendState.pendingIn);

        // P2 (§7.4, F13): accepting while requester is offline succeeds locally
        // and queues add_accept in the handshake-only outbox.
        final away = net.up.remove(bp.rt.deviceKey)!;
        await ap.rt.accept(asked.identity);
        expect(ap.store.friends.single.state, FriendState.friend);
        expect(ap.store.messages(outgoing: true).map((m) => m.type), [
          FriendType.addAccept,
        ]);
        // Once the requester comes back online, deliverNow completes it.
        net.up[bp.rt.deviceKey] = away;
        await ap.rt.tick(deliverNow: true);
        expect(bp.store.friends.single.state, FriendState.friend);
        await expectLater(
          ap.rt.accept(asked.identity),
          throwsA(isA<FriendProtocolError>()),
        );
      },
    );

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
        friendAction(ap.rt, 'accept', {'identity': asked.identity}),
        throwsA(
          isA<FriendActionRefused>().having(
            (e) => e.message,
            'message',
            'Not ready yet',
          ),
        ),
      );
      expect(ap.store.friends.single.state, FriendState.pendingIn);
    });

    test('off by default: accept still queues and delivers', () async {
      final ap = a.add('a'), bp = b.add('b');
      await a.settleAll();
      await b.settleAll();
      await bp.rt.add(await ap.rt.invite());
      final away = net.up.remove(bp.rt.deviceKey)!;
      // The full runtime accepts locally and retries in the background.
      await ap.rt.accept(ap.store.friends.single.identity);
      expect(ap.store.friends.single.state, FriendState.friend);
      expect(ap.store.messages(outgoing: true), isNotEmpty);
      net.up[bp.rt.deviceKey] = away;
      await ap.rt.tick(deliverNow: true);
      expect(bp.store.friends.single.state, FriendState.friend);
    });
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

    for (final only in [false, true]) {
      test('an unknown handle on set restarts; an invite is reachable'
          '${only ? ' (invitation-only)' : ''}', () async {
        final (ap, bp) = await friends(invitationsOnly: only);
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

      test('an unknown handle on a request restarts and sends once'
          '${only ? ' (invitation-only)' : ''}', () async {
        final (ap, bp) = await friends(invitationsOnly: only);
        net.up[ap.rt.deviceKey]!.dropUnderneath(observed: false);
        var dispatched = 0;
        net.onDispatch = () => dispatched++;
        final f = ap.store.friends.single;
        await ap.rt.service.hello(f);
        expect(dispatched, 1);
        expect(ap.rt.running, isTrue);
        expect(bp.rt.running, isTrue);
      });
    }

    test('an invite is refused when no endpoint can start', () async {
      final ap = a.add('a');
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

  group('network changes (P0)', () {
    String uidOf(Dev d, int songId) =>
        d.cat.db.select('SELECT uid FROM songs WHERE id = ?', [
              songId,
            ]).first['uid']
            as String;

    Future<(RtDev, RtDev)> friends() async {
      final ap = a.add('a'), bp = b.add('b');
      await a.settleAll();
      await b.settleAll();
      await ap.rt.add(await bp.rt.invite());
      await bp.rt.accept(bp.store.friends.single.identity);
      await bp.rt.closeInvite();
      expect(ap.store.friends.single.state, FriendState.friend);
      return (ap, bp);
    }

    test('nothing running: no endpoint is started for it', () async {
      final ap = a.add('a');
      await a.settleAll();
      await ap.rt.networkChanged();
      expect(ap.rt.running, isFalse);
      expect(net.starts, 0);
    });

    test('the endpoint is told, and the outbox goes at once', () async {
      final (ap, bp) = await friends();
      final ep = net.up[ap.rt.deviceKey]!;
      final song = ap.dev.addSong('/a/1.flac', {
        'title': 'Waiting',
        'artist': 'X',
      });
      // Ben's phone is away when the card is sent: it waits.
      final away = net.up.remove(bp.rt.deviceKey)!;
      final to = [ap.store.friends.single.identity];
      expect(await ap.rt.sendSong(to, uidOf(ap.dev, song)), 0);
      net.up[bp.rt.deviceKey] = away;

      // Offline: the endpoint is told, nothing is tried yet.
      await ap.rt.networkChanged(online: false);
      expect(ep.networkChanges, 1);
      expect(bp.rt.cards.inbox(), isEmpty);

      // Back online: no need to wait for the next five-minute round.
      await ap.rt.networkChanged();
      expect(ep.networkChanges, 2);
      expect(bp.rt.cards.inbox(), hasLength(1));
      expect(ap.rt.cards.sent().single['state'], 'delivered');
    });

    test('a handle the library dropped is replaced', () async {
      final (ap, bp) = await friends();
      final dead = net.up[ap.rt.deviceKey]!;
      final starts = net.starts;
      dead.dropUnderneath(observed: false);
      await ap.rt.networkChanged();
      expect(dead.networkChanges, 1);
      expect(ap.rt.running, isTrue);
      expect(net.starts, starts + 1);
      expect(identical(net.up[ap.rt.deviceKey], dead), isFalse);
      await ap.rt.service.hello(ap.store.friends.single);
      expect(bp.rt.running, isTrue);
    });
  });

  group('error words (P0)', () {
    test('each cause has its own words', () {
      final texts = {
        'unreachable': friendErrorText(
          FriendUnreachable('x', StateError('connect: timed out')),
        ),
        'closed (gate shut)': friendErrorText(
          FriendUnreachable(
            'x',
            StateError('open: closed by peer: not a friend (code 1)'),
          ),
        ),
        'closed (window over)': friendErrorText(
          FriendUnreachable('x', 'read: closed by peer: add window over'),
        ),
        'expired': friendErrorText(const FriendProtocolError('not_open')),
        'no key': friendErrorText(const FriendKeyNeeded()),
        'link down': friendErrorText(
          const FriendUnreachable(
            'x',
            FriendLinkDown('k', 'friend link not running'),
          ),
        ),
        'invalid': friendErrorText(const FriendProtocolError('not_an_invite')),
        'damaged': friendErrorText(const FriendProtocolError('bad_roster')),
        'own': friendErrorText(const FriendProtocolError('self')),
        'duplicate': friendErrorText(const FriendProtocolError('duplicate')),
        'no name': friendErrorText(const FriendNameNeeded()),
      };
      expect(texts['unreachable'], contains("Couldn't reach them"));
      expect(texts['closed (gate shut)'], contains('run out or was closed'));
      expect(texts['closed (window over)'], texts['closed (gate shut)']);
      expect(texts['expired'], contains('run out or was closed'));
      expect(texts['no key'], contains("household's key"));
      expect(texts['link down'], contains('on this device'));
      expect(texts['invalid'], contains("isn't a Mai An friend invite"));
      expect(texts['damaged'], contains('damaged'));
      expect(texts['own'], contains('your own household'));
      expect(texts['duplicate'], 'Already listed in Friends.');
      // Apart from the two ways of saying a window shut, all differ.
      final distinct = {...texts.values};
      expect(distinct, hasLength(texts.length - 1));
      // Nothing raw leaks into the words.
      for (final t in texts.values) {
        expect(t, isNot(contains('FriendUnreachable')));
        expect(t, isNot(contains('code 1')));
      }
    });

    Future<String> refusal(Future<Object?> f) async {
      try {
        await f;
      } on FriendActionRefused catch (e) {
        return e.message;
      }
      fail('not refused');
    }

    test('a phone without the household key is told so', () async {
      var keyed = false;
      final ap = a.add('a', hasKey: () => keyed);
      final bp = b.add('b');
      await a.settleAll();
      await b.settleAll();
      final link = await bp.rt.invite();
      expect(
        await refusal(friendAction(ap.rt, 'add', {'link': link})),
        friendErrorText(const FriendKeyNeeded()),
      );
      expect(ap.store.friends, isEmpty);
      expect(bp.store.friends, isEmpty);
      keyed = true;
      await a.settleAll();
      await friendAction(ap.rt, 'add', {'link': link});
      expect(bp.store.friends.single.state, FriendState.pendingIn);
    });

    test('this household\'s own invite, a bad link, nobody there', () async {
      final ap = a.add('a'), bp = b.add('b');
      await a.settleAll();
      await b.settleAll();
      final own = await ap.rt.invite();
      expect(
        await refusal(friendAction(ap.rt, 'add', {'link': own})),
        contains('your own household'),
      );
      expect(
        await refusal(
          friendAction(ap.rt, 'add', {'link': 'maian://friend?v=1&t=zz'}),
        ),
        contains("isn't a Mai An friend invite"),
      );
      // Ben's invite, then his phone goes away (Mai An closed there).
      // P2 (§7.3): request is saved as pendingOut (delivered: false) to retry
      // automatically instead of throwing away the invite.
      final link = await bp.rt.invite();
      net.up.remove(bp.rt.deviceKey);
      final res = await friendAction(ap.rt, 'add', {'link': link});
      expect(res['added'], 'Ben');
      expect(res['delivered'], isFalse);
      final saved = ap.store.friend(bp.store.identityPublic!)!;
      expect(saved.state, FriendState.pendingOut);
      expect(saved.ask?.lastError, 'offline');
    });

    test('this device\'s own link down is not blamed on them', () async {
      final ap = a.add('a'), bp = b.add('b');
      await a.settleAll();
      await b.settleAll();
      final link = await bp.rt.invite();
      net.failStart = StateError('no network');
      expect(
        await refusal(friendAction(ap.rt, 'add', {'link': link})),
        contains("friend link isn't running on this device"),
      );
    });
  });
}
