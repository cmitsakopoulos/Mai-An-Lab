import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/party.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

const _g1 = 'guest-one-aaaaaaaaaa';
const _g2 = 'guest-two-bbbbbbbbbb';
const _g3 = 'guest-three-cccccccc';

void main() {
  late Dev dev;
  late int t;
  late PartyHost host;
  late Map<String, String> uid; // title -> uid

  setUp(() {
    dev = Dev('a');
    t = 1000000;
    uid = {};
    for (final (title, artist, album) in [
      ('Blue Monday', 'New Order', 'Power'),
      ('Ceremony', 'New Order', 'Substance'),
      ('Atmosphere', 'Joy Division', 'Closer'),
      ('100% Fun', 'Odd_Band', 'Odd'),
      ('Far Away', 'Mirror', 'Elsewhere'),
    ]) {
      final id = dev.addSong('/m/$title.flac', {
        'title': title,
        'artist': artist,
        'album': album,
      });
      uid[title] = dev.uidOf(id);
    }
    // Another device's copy: not here to play, so not offered.
    dev.db.execute("UPDATE files SET origin = 'mirror' WHERE path = ?", [
      '/m/Far Away.flac',
    ]);
    host = PartyHost(
      CataloguePartyLibrary(() => dev.cat),
      name: 'Ana\'s phone',
      nowMs: () => t,
    );
  });

  group('library', () {
    test('every word, local files only, LIKE escaped', () {
      List<String?> titles(String q) =>
          partySearch(dev.cat, q).map((s) => s.title).toList();
      expect(titles('new order'), ['Blue Monday', 'Ceremony']);
      expect(titles('order power'), ['Blue Monday']);
      expect(titles('far'), isEmpty);
      expect(titles('100%'), ['100% Fun']);
      expect(titles('w_o'), isEmpty);
      expect(titles('odd_'), ['100% Fun']);
      expect(titles(''), hasLength(4));
      final s = partySongs(dev.cat, [uid['Ceremony']!, 'nope']);
      expect(s.keys, [uid['Ceremony']]);
      expect(s.values.first.durMs, 200000);
    });
  });

  group('room', () {
    late PartyRoom room;
    setUp(() {
      room = host.start(hours: 2);
    });

    Future<String> find(String g, String q) async {
      t += 400;
      final r = await room.search(g, q);
      return ((r['songs']! as List).first as Map)['id']! as String;
    }

    test('guests add; the host gets each once; it shows as queued', () async {
      expect(room.hello(_g1, ' Ben\n')['name'], 'Ben');
      final id = await find(_g1, 'ceremony');
      // Guests never see a uid or a path.
      expect(id, isNot(uid['Ceremony']));
      t += 400;
      expect(
        jsonEncode(await room.search(_g1, 'ceremony')),
        isNot(contains('/m/')),
      );
      await room.add(_g1, id);
      final s = room.report(
        PartyNow(songUid: uid['Atmosphere'], playing: true),
      );
      expect(s.add.map((a) => (a.songUid, a.guest)), [
        (uid['Ceremony'], 'Ben'),
      ]);
      expect(room.report(const PartyNow()).add, isEmpty);
      room.report(
        PartyNow(
          songUid: uid['Atmosphere'],
          playing: true,
          upcoming: [uid['Ceremony']!],
        ),
      );
      final st = await room.state(_g1);
      expect((st['now']! as Map)['title'], 'Atmosphere');
      expect((st['next']! as List).single, containsPair('by', 'Ben'));
      expect((st['mine']! as List).single, containsPair('state', 'sent'));
      // It plays, then it's played.
      room.report(PartyNow(songUid: uid['Ceremony'], playing: true));
      expect(
        ((await room.state(_g1))['mine']! as List).single,
        containsPair('state', 'played'),
      );
    });

    test('limits: duplicates, one at a time, per guest, no adds', () async {
      final a = await find(_g1, 'blue');
      await room.add(_g1, a);
      t += 400;
      await expectLater(room.add(_g2, a), throwsA(isA<PartyRefused>()));
      t += 400;
      final b = await find(_g1, 'ceremony');
      await expectLater(
        room.add(_g1, b),
        throwsA(predicate((e) => '$e'.contains('moment'))),
      );
      room.setRules(const PartyRules(perGuest: 1));
      t += kPartyAddGapMs;
      await expectLater(
        room.add(_g1, b),
        throwsA(predicate((e) => '$e'.contains('waiting'))),
      );
      room.setRules(const PartyRules(add: false));
      await expectLater(room.add(_g2, b), throwsA(isA<PartyRefused>()));
      await expectLater(room.add(_g2, 'made-up'), throwsA(isA<PartyRefused>()));
      expect(() => room.hello('short', 'x'), throwsA(isA<PartyRefused>()));
    });

    test('the host taking a song out drops it from the guest list', () async {
      await room.add(_g1, await find(_g1, 'blue'));
      room.report(PartyNow(songUid: uid['Atmosphere'], playing: true));
      // Not queued yet: the host has a moment.
      room.report(PartyNow(songUid: uid['Atmosphere'], playing: true));
      expect((await room.state(_g1))['mine'], hasLength(1));
      t += kPartyQueueGraceMs + 1;
      room.report(PartyNow(songUid: uid['Atmosphere'], playing: true));
      expect((await room.state(_g1))['mine'], isEmpty);
    });

    test('skip votes: half the guests, at least two, once', () async {
      for (final g in [_g1, _g2, _g3]) {
        room.hello(g, g);
      }
      room.report(PartyNow(songUid: uid['Atmosphere'], playing: true));
      expect(room.votesNeeded, 2);
      room.vote(_g1);
      room.vote(_g1);
      expect(
        room.report(PartyNow(songUid: uid['Atmosphere'], playing: true)).skip,
        isFalse,
      );
      room.vote(_g2);
      expect(
        room.report(PartyNow(songUid: uid['Atmosphere'], playing: true)).skip,
        isTrue,
      );
      expect(
        room.report(PartyNow(songUid: uid['Atmosphere'], playing: true)).skip,
        isFalse,
      );
      // A new song starts afresh.
      room.report(PartyNow(songUid: uid['Ceremony'], playing: true));
      expect((await room.state(_g1))['votes'], 0);
      room.setRules(const PartyRules(skip: false));
      expect(() => room.vote(_g1), throwsA(isA<PartyRefused>()));
    });

    test('a removed guest is refused; the party runs out', () async {
      room.hello(_g1, 'Ben');
      await room.add(_g1, await find(_g1, 'blue'));
      room.remove(_g1);
      expect(room.report(const PartyNow()).add, isEmpty);
      await expectLater(
        room.state(_g1),
        throwsA(predicate((e) => e is PartyRefused && e.status == 403)),
      );
      expect(host.on, isTrue);
      t += 2 * 3600 * 1000;
      expect(host.on, isFalse);
      expect(host.expired(), isTrue);
      expect(host.expired(), isFalse);
      expect(host.toJson(), {'on': false});
    });

    test('host actions', () {
      final j = host.action('rules', {'add': false, 'skip': true});
      expect(j['rules'], {'add': false, 'skip': true, 'per_guest': 3});
      final ends = j['ends_at']! as int;
      expect(host.action('longer', {'hours': 1})['ends_at'], ends + 3600000);
      expect(host.action('stop', {}), {'on': false});
      expect(() => host.action('rules', {}), throwsA(isA<PartyRefused>()));
    });
  });

  group('web', () {
    late HttpServer server;
    late HttpClient client;
    late String base;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) {
        if (PartyWeb.claims(req.uri.path)) {
          host.web.handle(req);
        } else {
          req.response
            ..statusCode = 404
            ..close();
        }
      });
      client = HttpClient();
      final room = host.start();
      base = 'http://127.0.0.1:${server.port}/party/${room.token}';
    });
    tearDown(() async {
      client.close(force: true);
      await server.close(force: true);
    });

    Future<(int, String, HttpHeaders)> get(String url) async {
      final r = await (await client.getUrl(Uri.parse(url))).close();
      return (r.statusCode, await utf8.decodeStream(r), r.headers);
    }

    Future<(int, Map)> post(String url, Object body) async {
      final q = await client.postUrl(Uri.parse(url));
      q.headers.contentType = ContentType.json;
      q.write(jsonEncode(body));
      final r = await q.close();
      return (r.statusCode, jsonDecode(await utf8.decodeStream(r)) as Map);
    }

    test('page, API, and nothing for a wrong token', () async {
      final (code, page, h) = await get(base);
      expect(code, 200);
      expect(page, contains('<title>Party</title>'));
      expect(
        h.value('content-security-policy'),
        contains("connect-src 'self'"),
      );
      expect(h.value('cache-control'), 'no-store');
      expect((await get('$base/api/state?g=$_g1')).$1, 200);
      final (_, found, _) = await get('$base/api/search?g=$_g1&q=blue');
      final id =
          (((jsonDecode(found) as Map)['songs'] as List).single as Map)['id'];
      expect(
        (await post('$base/api/hello', {'g': _g1, 'name': 'Ben'})).$1,
        200,
      );
      expect((await post('$base/api/add', {'g': _g1, 'id': id})).$1, 200);
      final (c2, e2) = await post('$base/api/add', {'g': _g1, 'id': id});
      expect(c2, 409);
      expect(e2['error'], contains('already'));
      final wrong = base.replaceRange(base.length - 3, null, 'xyz');
      expect((await get(wrong)).$1, 404);
      expect((await get('$wrong/api/state?g=$_g1')).$1, 404);
      expect((await get('http://127.0.0.1:${server.port}/party')).$1, 404);
      final big = await post('$base/api/hello', {'g': _g1, 'name': 'x' * 5000});
      expect(big.$1, 413);
      host.stop();
      expect((await get(base)).$1, 404);
    });

    test('an expired party says so', () async {
      t += 5 * 3600 * 1000;
      final (code, page, _) = await get(base);
      expect(code, 410);
      expect(page, contains('The party is over'));
      expect((await get('$base/api/state?g=$_g1')).$1, 410);
    });
  });
}
