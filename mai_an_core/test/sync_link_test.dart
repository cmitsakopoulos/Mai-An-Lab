import 'dart:convert';
import 'dart:math';

import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

/// [from] asks [to] across a link that carries only JSON text. [dropAfter]
/// calls get through, then the link fails (once, if [once]).
class Wire {
  Wire(this.to, {this.dropAfter, this.name = 'Mac', this.kind = 'mac'});

  final Dev to;
  final String name, kind;
  int? dropAfter;
  int calls = 0;
  final ops = <String>[];

  late final _answer = SyncResponder(
    EngineStore(to.engine, name: name, kind: kind),
  );

  RemoteStore get store => RemoteStore((op, body) async {
    calls++;
    if (dropAfter != null && calls > dropAfter!) {
      dropAfter = null;
      throw StateError('link dropped');
    }
    ops.add(op);
    final sent = jsonDecode(jsonEncode(body)) as Map<String, Object?>;
    final back = await _answer.handle(op, sent);
    return jsonDecode(jsonEncode(back)) as Map<String, Object?>;
  });
}

Future<SyncReport> round(
  Dev phone,
  Dev mac, {
  int page = 500,
  Wire? wire,
  void Function(SyncStep)? onStep,
}) => syncWith(
  EngineStore(phone.engine, name: 'Phone', kind: 'phone'),
  (wire ?? Wire(mac)).store,
  page: page,
  onStep: onStep,
);

void expectSame(List<Dev> devs, {String? why}) {
  final d0 = dump(devs[0]);
  for (final d in devs.skip(1)) {
    final dd = dump(d);
    for (final k in d0.keys) {
      expect(dd[k], d0[k], reason: '$k differs on ${d.name} ${why ?? ''}');
    }
  }
}

void main() {
  late Dev phone, mac;
  setUp(() {
    phone = Dev('a', seed: 1);
    mac = Dev('b', seed: 2);
  });
  tearDown(() {
    phone.close();
    mac.close();
  });

  test(
    'a round brings both to the same catalogue, and the next moves nothing',
    () async {
      phone.addSong('/p/one.mp3', {
        'title': 'One',
        'artist': 'Ann',
        'album': 'X',
      });
      phone.addSong('/p/two.mp3', {
        'title': 'Two',
        'artist': 'Ann',
        'album': 'X',
      });
      mac.addSong('/m/three.flac', {
        'title': 'Three',
        'artist': 'Bob',
        'album': 'Y',
      });
      final r = await round(phone, mac, page: 4);
      expect(r.complete, isTrue);
      expect(r.pulled, greaterThan(0));
      expect(r.pushed, greaterThan(0));
      expect(r.peerName, 'Mac');
      expect(phone.db.select('SELECT COUNT(*) n FROM songs').first['n'], 3);
      expect(mac.db.select('SELECT COUNT(*) n FROM songs').first['n'], 3);
      expectSame([phone, mac]);
      final again = await round(phone, mac, page: 4);
      expect((again.pulled, again.pushed), (0, 0));
    },
  );

  test('which way the changes go is told as they go', () async {
    phone.addSong('/p/one.mp3', {'title': 'One', 'artist': 'Ann'});
    mac.addSong('/m/two.flac', {'title': 'Two', 'artist': 'Bob'});
    final steps = <SyncStep>[];
    final r = await round(phone, mac, onStep: steps.add);
    expect(steps.map((s) => '$s'), [
      'comparing',
      'getting ${r.pulled}',
      'sending ${r.pushed}',
    ]);
    steps.clear();
    await round(phone, mac, onStep: steps.add);
    expect(steps.map((s) => '$s'), ['comparing']);
  });

  test('only what there is to say is asked for', () async {
    phone.addSong('/p/one.mp3', {'title': 'One', 'artist': 'Ann'});
    mac.addSong('/m/two.flac', {'title': 'Two', 'artist': 'Bob'});
    Future<List<String>> ops() async {
      final w = Wire(mac);
      await round(phone, mac, wire: w);
      return w.ops;
    }

    expect(await ops(), ['hello', 'pull', 'accept']);
    expect(await ops(), ['hello'], reason: 'nothing new');
    mac.setNow(5000);
    mac.cat.editSong(1, {'title': 'Uno'}, author: 'mac');
    expect(await ops(), ['hello', 'pull']);
    phone.setNow(6000);
    phone.cat.editSong(1, {'year': '1999'}, author: 'me');
    expect(await ops(), ['hello', 'accept']);
    expectSame([phone, mac]);
  });

  test('an edit made on the Mac while the phone was away reaches it', () async {
    final id = phone.addSong('/p/one.mp3', {'title': 'One', 'artist': 'Ann'});
    await round(phone, mac);
    final uid = phone.uidOf(id);
    mac.setNow(5000);
    mac.cat.editSong(mac.songId(uid)!, {'title': 'Uno'}, author: 'mac');
    // The phone is away: nothing moves until it comes back.
    expect(phone.cat.song(id)!['title'], 'One');
    await round(phone, mac);
    expect(phone.cat.song(id)!['title'], 'Uno');
  });

  test('both edit the same field: the newer wins, on both', () async {
    final id = phone.addSong('/p/one.mp3', {'title': 'One', 'artist': 'Ann'});
    await round(phone, mac);
    final uid = phone.uidOf(id);
    phone.setNow(7000);
    phone.cat.editSong(id, {'title': 'Phone later'}, author: 'me');
    mac.setNow(6000);
    mac.cat.editSong(mac.songId(uid)!, {'title': 'Mac earlier'}, author: 'me');
    await round(phone, mac);
    expect(phone.cat.song(id)!['title'], 'Phone later');
    expect(mac.cat.song(mac.songId(uid)!)!['title'], 'Phone later');
  });

  test(
    'a link that drops part way keeps what came, and the next round finishes',
    () async {
      var cuts = 0;
      for (var cut = 1; cut < 40; cut++) {
        final p = Dev('a', seed: cut + 100), m = Dev('b', seed: cut + 200);
        for (var i = 0; i < 12; i++) {
          p.addSong('/p/$i.mp3', {
            'title': 'T$i',
            'artist': 'Ann',
            'album': 'X',
          });
          m.addSong('/m/$i.flac', {
            'title': 'M$i',
            'artist': 'Bob',
            'album': 'Y',
          });
        }
        try {
          await round(p, m, page: 5, wire: Wire(m, dropAfter: cut));
        } on StateError {
          cuts++;
        }
        final r = await round(p, m, page: 5);
        expect(r.complete, isTrue, reason: 'cut $cut');
        expectSame([p, m], why: 'cut $cut');
        expect(p.db.select('SELECT * FROM sync_pending'), isEmpty);
        p.close();
        m.close();
      }
      expect(cuts, greaterThan(10)); // most of them did cut a round short
    },
  );

  test('another protocol is refused before anything moves', () async {
    phone.addSong('/p/one.mp3', {'title': 'One', 'artist': 'Ann'});
    final old = RemoteStore((op, body) async {
      if (op == 'hello') {
        return {...(await Wire(mac).store.hello()).toJson(), 'protocol': 2};
      }
      fail('nothing but hello may be said');
    });
    await expectLater(
      syncWith(EngineStore(phone.engine), old),
      throwsA(isA<SyncProtocolMismatch>()),
    );
    expect(mac.db.select('SELECT COUNT(*) n FROM songs').first['n'], 0);
  });

  test('a device does not sync with itself', () async {
    await expectLater(
      syncWith(EngineStore(phone.engine), EngineStore(phone.engine)),
      throwsStateError,
    );
  });

  test(
    'an interrupted zero-row round cannot say the catalogues match',
    () async {
      mac.addSong('/m/one.mp3', {'title': 'One', 'artist': 'Ann'});
      final r = await syncWith(
        EngineStore(phone.engine),
        Wire(mac).store,
        stop: () => true,
      );
      expect((r.pulled, r.pushed, r.complete), (0, 0, false));
      expect(r.said, 'Sync incomplete');
      expect(phone.db.select('SELECT 1 FROM songs'), isEmpty);
      expect((await round(phone, mac)).complete, isTrue);
      expect(phone.db.select('SELECT 1 FROM songs'), hasLength(1));
    },
  );

  test(
    'stop between pages leaves the round unfinished, and nothing lost',
    () async {
      for (var i = 0; i < 10; i++) {
        mac.addSong('/m/$i.flac', {'title': 'M$i', 'artist': 'Bob'});
      }
      var asked = 0;
      final r = await syncWith(
        EngineStore(phone.engine),
        Wire(mac).store,
        page: 6,
        stop: () => ++asked > 2,
      );
      expect(r.complete, isFalse);
      expect(r.said, contains('Sync incomplete'));
      final done = await round(phone, mac, page: 6);
      expect(done.complete, isTrue);
      expectSame([phone, mac]);
    },
  );

  test('a page that moves nothing does not repeat for ever', () async {
    // A peer that says there is more and sends only what is already known.
    mac.addSong('/m/one.flac', {'title': 'One', 'artist': 'Bob'});
    await round(phone, mac);
    final known = mac.engine.pull({}, limit: 3);
    mac.addSong('/m/two.flac', {'title': 'Two', 'artist': 'Bob'});
    var pulls = 0;
    final liar = RemoteStore((op, body) async {
      if (op == 'pull') {
        pulls++;
        final rows = known;
        return SyncPage(rows, mac.engine.vector(), more: true).toJson();
      }
      return Wire(mac).store.send(op, body);
    });
    final r = await syncWith(EngineStore(phone.engine), liar, page: 3);
    expect((r.complete, pulls), (false, 1));
  });

  test('through the Mac, one phone\'s song reaches another', () async {
    final phone2 = Dev('c', seed: 3);
    addTearDown(phone2.close);
    phone.addSong('/p/one.mp3', {
      'title': 'One',
      'artist': 'Ann',
      'album': 'X',
    });
    phone2.addSong('/q/two.mp3', {
      'title': 'Two',
      'artist': 'Cy',
      'album': 'Z',
    });
    await round(phone, mac);
    await round(phone2, mac);
    await round(phone, mac);
    expectSame([phone, phone2, mac]);
    expect(phone.db.select('SELECT COUNT(*) n FROM songs').first['n'], 2);
  });

  test('page JSON survives the trip', () {
    phone.addSong('/p/one.mp3', {'title': 'One', 'artist': 'Ann'});
    final rows = phone.engine.pull({});
    final page = SyncPage(rows, phone.engine.vector(), more: true);
    final back = SyncPage.fromJson(
      jsonDecode(jsonEncode(page.toJson())) as Map<String, Object?>,
    );
    expect([for (final r in back.rows) '$r'], [for (final r in rows) '$r']);
    expect(back.vector, page.vector);
    expect(back.more, isTrue);
  });

  // The convergence gate again, with every exchange going through the whole
  // link (JSON, pages, cut-off connections) and the phones never talking to
  // each other, only to the Mac.
  for (var seed = 1; seed <= 25; seed++) {
    test('two phones and a Mac through the link, seed $seed', () async {
      final devs = [
        for (final (i, n) in ['a', 'b', 'c'].indexed)
          Dev(n, seed: seed * 10 + i),
      ];
      addTearDown(() {
        for (final d in devs) {
          d.close();
        }
      });
      final hub = devs[1];
      final pending = <Future<void>>[];
      void link(Dev a, Dev b, Random r) {
        // Phones only reach the Mac: pick the spoke, whichever was drawn.
        final spoke = a == hub ? b : a;
        final cut = r.nextInt(4) == 0 ? 1 + r.nextInt(6) : null;
        pending.add(
          syncWith(
            EngineStore(spoke.engine, name: spoke.name),
            Wire(hub, dropAfter: cut).store,
            page: 1 + r.nextInt(12),
          ).then((_) {}, onError: (_) {}),
        );
      }

      final chaos = Chaos(devs, seed, link: link);
      for (var i = 0; i < 200; i++) {
        chaos.step();
        // The link is asynchronous, but nothing else runs: let it finish
        // before the next thing happens on either end.
        await Future.wait(pending);
        pending.clear();
      }
      for (var k = 0; k < 3; k++) {
        for (final s in [devs[0], devs[2], devs[0]]) {
          await round(s, hub, page: 1 + (seed + k) % 9);
        }
      }
      for (final d in devs) {
        expect(d.db.select('PRAGMA foreign_key_check'), isEmpty);
        expect(
          d.db.select('SELECT * FROM sync_pending'),
          isEmpty,
          reason: 'seed $seed ${d.name}',
        );
      }
      final moved = [
        for (final s in [devs[0], devs[2]]) await round(s, hub),
      ];
      expect([for (final m in moved) m.pulled + m.pushed], [0, 0]);
      expectSame(devs, why: 'seed $seed');
    });
  }
}
