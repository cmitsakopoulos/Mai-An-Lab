// How a message travels (Friends, 5.3 rework): every step is told to the
// pages as it happens, one friend's sleeping phone holds up nobody else,
// and nothing that arrived or was deleted ever comes back.
import 'dart:async';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/friends.dart';
import 'package:test/test.dart';

import 'friends_runtime_test.dart' show LoopNet2, RtDev, RtHouse;

const _caps = [
  FriendCap.songCard,
  FriendCap.presets,
  FriendCap.message,
  FriendCap.sharedPlaylist,
];

void main() {
  late LoopNet2 net;
  late RtHouse a, b, c;

  setUp(() {
    net = LoopNet2();
    a = RtHouse('Ana', net, 1);
    b = RtHouse('Ben', net, 2);
    c = RtHouse('Cleo', net, 3);
  });
  tearDown(() async {
    for (final x in net.stuck.values) {
      if (!x.isCompleted) x.complete();
    }
    for (final h in [a, b, c]) {
      await h.close();
    }
  });

  Future<void> befriend(RtDev x, RtDev y) async {
    await x.rt.add(await y.rt.invite());
    await y.rt.accept(
      y.store.friends
          .firstWhere((f) => f.state == FriendState.pendingIn)
          .identity,
    );
    await y.rt.closeInvite();
    await x.rt.tick(deliverNow: true);
  }

  Future<(RtDev, RtDev)> two() async {
    final ap = a.add('a', caps: _caps), bp = b.add('b', caps: _caps);
    await a.settleAll();
    await b.settleAll();
    await befriend(ap, bp);
    // Each knows what the other can do.
    await ap.rt.service.hello(ap.store.friends.single);
    await bp.rt.service.hello(bp.store.friends.single);
    return (ap, bp);
  }

  String idOf(RtDev from, String name) =>
      from.store.friends.firstWhere((f) => f.name == name).identity;
  Map friendIn(RtDev d, String id) => (d.rt.toJson()['friends']! as List)
      .cast<Map>()
      .firstWhere((f) => f['identity'] == id);
  Object? stateOf(RtDev d, String id) => d.rt.chats.thread(id).last['state'];

  /// Waits for [ok], as a page does: only looking when told of a change.
  Future<void> told(RtDev d, bool Function() ok) async {
    if (ok()) return;
    await d.rt.changes
        .firstWhere((_) => ok())
        .timeout(const Duration(seconds: 5));
  }

  test('an open chat is told of sending, then delivered', () async {
    final (ap, _) = await two();
    final ben = idOf(ap, 'Ben');
    final before = friendIn(ap, ben)['chat'];
    final r = await friendAction(ap.rt, 'chat/send', {
      'identity': ben,
      'text': 'hi',
      'wait': false,
      'id': 'ab' * 12,
    });
    expect(((r['thread']! as List).single as Map)['state'], 'sending');
    expect(((r['thread']! as List).single as Map)['key'], 'out:${'ab' * 12}');
    final sending = friendIn(ap, ben);
    expect(sending['chat'], isNot(before));
    expect(sending['waiting'], 1);
    await told(ap, () => stateOf(ap, ben) == 'delivered');
    // The count is back where it was before the send: only the thread's
    // stamp says that something happened. (The bug: pages went by counts.)
    final after = friendIn(ap, ben);
    expect(after['waiting'], 0);
    expect(after['chat'], isNot(sending['chat']));
    expect(after['chat'], isNot(before));
  });

  test(
    'the same message id twice is one message; a bad id is refused',
    () async {
      final (ap, bp) = await two();
      final ben = idOf(ap, 'Ben');
      await ap.rt.sendText(ben, 'once', id: 'cd' * 12);
      await ap.rt.sendText(ben, 'once', id: 'cd' * 12);
      expect(ap.rt.chats.thread(ben), hasLength(1));
      expect(bp.rt.chats.thread(idOf(bp, 'Ana')), hasLength(1));
      await expectLater(
        ap.rt.sendText(ben, 'x', id: '../x'),
        throwsArgumentError,
      );
    },
  );

  /// Ana asks Ben, whose device doesn't answer yet: the dial hangs.
  Future<(RtDev, RtDev, Completer<void>, Future<void>)> asking() async {
    final ap = a.add('a', caps: _caps), bp = b.add('b', caps: _caps);
    await a.settleAll();
    await b.settleAll();
    final link = await bp.rt.invite();
    final hung = net.stuck[bp.rt.deviceKey] = Completer();
    final adding = ap.rt.add(link).then((_) {});
    while (ap.store.friends.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
    return (ap, bp, hung, adding);
  }

  test('a request that got through is not undone by an older try', () async {
    final (ap, bp, hung, adding) = await asking();
    // The first dial still hangs; the second one arrives.
    net.stuck.remove(bp.rt.deviceKey);
    await ap.rt.retryPending(ap.store.friends.single.identity);
    expect(ap.store.friends.single.ask!.delivered, isTrue);
    // Now the first gives up.
    final away = net.up.remove(bp.rt.deviceKey)!;
    hung.complete();
    await adding;
    net.up[bp.rt.deviceKey] = away;
    final ask = ap.store.friends.single.ask!;
    expect(ask.delivered, isTrue);
    expect(ask.lastError, isNull);
    expect(bp.store.friends.single.state, FriendState.pendingIn);
  });

  test(
    'a request cancelled on its way stays cancelled, on both sides',
    () async {
      for (final arrives in [false, true]) {
        final (ap, bp, hung, adding) = await asking();
        await ap.rt.cancelRequest(ap.store.friends.single.identity);
        expect(ap.store.friends, isEmpty);
        net.stuck.remove(bp.rt.deviceKey);
        final away = net.up[bp.rt.deviceKey]!;
        if (!arrives) net.up.remove(bp.rt.deviceKey);
        hung.complete();
        await adding.catchError((_) {});
        net.up[bp.rt.deviceKey] = away;
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(ap.store.friends, isEmpty);
        expect(bp.store.friends, isEmpty);
        await a.close();
        await b.close();
        a = RtHouse('Ana', net, 1);
        b = RtHouse('Ben', net, 2);
      }
    },
  );

  test("a friend whose phone sleeps holds up nobody's messages", () async {
    final (ap, bp) = await two();
    final cp = c.add('c', caps: _caps);
    await c.settleAll();
    await befriend(ap, cp);
    final ben = idOf(ap, 'Ben'), cleo = idOf(ap, 'Cleo');
    net.stuck[cp.rt.deviceKey] = Completer();
    await ap.rt.sendText(cleo, 'asleep?', wait: false);
    // Everything a page asks for answers at once meanwhile.
    await ap.rt.tick().timeout(const Duration(seconds: 1));
    await ap.rt.sendText(ben, 'awake!').timeout(const Duration(seconds: 1));
    expect(stateOf(ap, ben), 'delivered');
    expect(bp.rt.chats.unread(), 1);
    expect(stateOf(ap, cleo), 'sending');
    // The dial ends without an answer: said at once too.
    net.up.remove(cp.rt.deviceKey);
    net.stuck.remove(cp.rt.deviceKey)!.complete();
    await told(ap, () => stateOf(ap, cleo) == 'waiting');
  });

  test('a dial that hangs says pending soon, and still delivers', () async {
    final (ap, bp) = await two();
    final ben = idOf(ap, 'Ben');
    ap.rt.patience = const Duration(milliseconds: 60);
    final hung = net.stuck[bp.rt.deviceKey] = Completer();
    await ap.rt.sendText(ben, 'slow', wait: false);
    expect(stateOf(ap, ben), 'sending');
    await told(ap, () => stateOf(ap, ben) == 'waiting');
    net.stuck.remove(bp.rt.deviceKey);
    hung.complete();
    await told(ap, () => stateOf(ap, ben) == 'delivered');
    expect(bp.rt.chats.unread(), 1);
  });

  test('one that arrived stays delivered when the next one fails', () async {
    final (ap, bp) = await two();
    final ben = idOf(ap, 'Ben');
    final away = net.up.remove(bp.rt.deviceKey)!;
    await ap.rt.sendText(ben, 'one');
    a.now += 1000;
    await ap.rt.sendText(ben, 'two');
    net.up[bp.rt.deviceKey] = away;
    // Ben drops off right after the first of the two.
    var n = 0;
    net.onDispatch = () {
      if (++n == 1) net.up.remove(bp.rt.deviceKey);
    };
    await ap.rt.tick(deliverNow: true);
    net.onDispatch = null;
    expect(ap.rt.chats.thread(ben).map((m) => m['state']), [
      'delivered',
      'waiting',
    ]);
  });

  test('deleted while it was on its way: it stays deleted', () async {
    final (ap, bp) = await two();
    final ben = idOf(ap, 'Ben');
    final gate = net.stuck[bp.rt.deviceKey] = Completer();
    await ap.rt.sendText(ben, 'oops', wait: false);
    await pumpEventQueue();
    await friendAction(ap.rt, 'chat/delete', {
      'key': ap.rt.chats.thread(ben).single['key'],
    });
    net.up.remove(bp.rt.deviceKey);
    net.stuck.clear();
    gate.complete();
    await ap.rt.tick(deliverNow: true);
    await pumpEventQueue();
    expect(ap.rt.chats.thread(ben), isEmpty);
  });

  test('removed or renamed while a hello was on its way', () async {
    final (ap, bp) = await two();
    final ben = idOf(ap, 'Ben');
    final gate = net.stuck[bp.rt.deviceKey] = Completer();
    final hello = ap.rt.service.hello(ap.store.friend(ben)!);
    await pumpEventQueue();
    ap.rt.rename(ben, 'Benny');
    gate.complete();
    net.stuck.clear();
    await hello;
    expect(ap.store.friend(ben)!.name, 'Benny');

    final again = net.stuck[bp.rt.deviceKey] = Completer();
    final second = ap.rt.service.hello(ap.store.friend(ben)!);
    await pumpEventQueue();
    ap.store.removeFriend(ben);
    again.complete();
    net.stuck.clear();
    await expectLater(second, throwsA(isA<FriendUnreachable>()));
    expect(ap.store.friend(ben), isNull);
  });

  test('a refused hello: the message waits, and others still go', () async {
    final (ap, bp) = await two();
    final cp = c.add('c', caps: _caps);
    await c.settleAll();
    await befriend(ap, cp);
    final ben = idOf(ap, 'Ben'), cleo = idOf(ap, 'Cleo');
    // Ben no longer knows Ana; Ana doesn't know what Ben can do.
    bp.store.removeFriend(idOf(bp, 'Ana'));
    ap.store.putFriend(ap.store.friend(ben)!.copyWith(caps: const []));
    net.up[bp.rt.deviceKey]!.open = true;
    ap.store.queue(ben, FriendType.message, {'text': 'hm'});
    a.now += 1;
    ap.store.queue(cleo, FriendType.message, {'text': 'hey'});
    await ap.rt.tick(deliverNow: true);
    expect(stateOf(ap, ben), 'waiting');
    expect(stateOf(ap, cleo), 'delivered');
  });

  test(
    'waiting for someone who is away writes nothing and dials rarely',
    () async {
      final (ap, bp) = await two();
      final am = a.add('m', role: DeviceRole.companion, caps: _caps);
      a.sync(); // it joins with the household's catalogue
      await a.settleAll();
      await b.settleAll();
      final ben = idOf(ap, 'Ben');
      net.up.remove(bp.rt.deviceKey);
      await ap.rt.sendText(ben, 'later');
      a.sync();
      await am.rt.syncArrived();
      a.sync();
      String cells() => '${ap.store.cells.all(FriendEntity.message)}';
      final before = cells();
      net.dials.clear();
      // The household keeps syncing (music, playlists): Ben is left alone.
      for (var i = 0; i < 5; i++) {
        a.now += 1000;
        await ap.rt.syncArrived();
        await am.rt.syncArrived();
        a.sync();
      }
      expect(net.dials[bp.rt.deviceKey] ?? 0, 0);
      // Its turn comes: tried again, and nothing new to sync for that.
      a.now += const Duration(minutes: 6).inMilliseconds;
      await ap.rt.tick();
      expect(net.dials[bp.rt.deviceKey], 1);
      expect(cells(), before);
      expect(stateOf(ap, ben), 'waiting');
    },
  );

  test(
    'their app opening brings what waited, without our next round',
    () async {
      final (ap, bp) = await two();
      final ben = idOf(ap, 'Ben');
      final away = net.up.remove(bp.rt.deviceKey)!;
      await ap.rt.sendText(ben, 'for later');
      expect(stateOf(ap, ben), 'waiting');
      net.up[bp.rt.deviceKey] = away;
      b.now += const Duration(minutes: 10).inMilliseconds;
      final heard = told(ap, () => stateOf(ap, ben) == 'delivered');
      await bp.rt.arrived();
      await heard;
      expect(bp.rt.chats.thread(idOf(bp, 'Ana')).single['text'], 'for later');
      // Opening it again and again doesn't call everyone each time.
      net.dials.clear();
      await bp.rt.arrived();
      expect(net.dials[ap.rt.deviceKey] ?? 0, 0);
    },
  );

  test('a message the other device got shows with the sync', () async {
    final (ap, bp) = await two();
    final am = a.add('m', role: DeviceRole.companion, caps: _caps);
    a.sync(); // it joins with the household's catalogue
    await a.settleAll();
    await b.settleAll();
    final ben = idOf(ap, 'Ben');
    // Ben hears of Ana's new computer from the phone he knows.
    await ap.rt.tick();
    expect(bp.store.friends.single.roster.devices, hasLength(2));
    net.up.remove(ap.rt.deviceKey);
    await bp.rt.sendText(idOf(bp, 'Ana'), 'to your computer');
    expect(am.rt.chats.unread(), 1);
    final before = friendIn(ap, ben)['chat'];
    a.sync();
    final heard = ap.rt.changes.first;
    await ap.rt.syncArrived();
    await heard;
    expect(friendIn(ap, ben)['chat'], isNot(before));
  });

  test("their computer asleep: their phone has it in a moment", () async {
    final ap = a.add('a', caps: _caps), bp = b.add('b', caps: _caps);
    final bm = b.add('m', role: DeviceRole.companion, caps: _caps);
    await a.settleAll();
    await b.settleAll();
    await befriend(ap, bp);
    await b.settleAll();
    final ben = idOf(ap, 'Ben');
    expect(ap.store.friend(ben)!.roster.dialOrder.first.key, bm.rt.deviceKey);
    net.stuck[bm.rt.deviceKey] = Completer();
    final w = Stopwatch()..start();
    await ap.rt.sendText(ben, 'quick');
    expect(stateOf(ap, ben), 'delivered');
    expect(w.elapsed, lessThan(const Duration(seconds: 3)));
  });

  test('in touch follows every message, without a change to sync', () async {
    final (ap, bp) = await two();
    final ana = idOf(bp, 'Ana');
    b.now += const Duration(hours: 3).inMilliseconds;
    final cell = '${bp.store.friend(ana)!.toJson()}';
    await ap.rt.sendText(idOf(ap, 'Ben'), 'hi');
    expect(friendIn(bp, ana)['last_seen'], b.now);
    expect('${bp.store.friend(ana)!.toJson()}', cell);
  });
}
