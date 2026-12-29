// Computers in one household (5.0 C.2–C.3): two `maian serve`s pair with
// each other's PIN and keep one catalogue between them.
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import '../src/ffmpeg.dart';
import '../src/home.dart';
import '../src/peers.dart';
import '../src/server.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('peers'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<CompanionServer> computer(
    String name, {
    bool headless = false,
    Ffmpeg? ffmpeg,
  }) async {
    final home = MaiAnHome('${tmp.path}/$name');
    final settings = Settings.load(home)
      ..set('receive_dir', '${tmp.path}/$name-in');
    final s = CompanionServer(
      home: home,
      settings: settings,
      port: 0,
      pin: name == 'mac' ? '1111' : '2222',
      deviceName: name,
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
      headless: headless,
      ffmpeg: ffmpeg,
    )..notifier = (_, _) {};
    await s.start();
    addTearDown(s.stop);
    return s;
  }

  void addSong(CompanionServer s, String title) {
    final cat = s.home.catalogue;
    final loc = cat.ensureLocation(
      uid: '${s.deviceName}-music',
      kind: 'folder',
      name: 'Music',
    );
    cat.addFile(
      loc,
      '/music/${s.deviceName}/$title.flac',
      tags: {'title': title, 'artist': 'Björk'},
      facts: const FileFacts(codec: 'flac', duration: 200),
    );
  }

  /// A phone's key, issued as pairing would.
  String phoneKey(CompanionServer s) => s.keys.issue(name: 'Pixel');

  Future<Map<String, Object?>> http(
    CompanionServer s,
    String method,
    String path, {
    String? token,
  }) async {
    final c = HttpClient();
    try {
      final req = await c.openUrl(
        method,
        Uri.parse('http://127.0.0.1:${s.port}$path'),
      );
      req.headers.set('x-link-protocol', '$linkProtocol');
      if (token != null) req.headers.set('authorization', 'Bearer $token');
      final resp = await req.close();
      return (jsonDecode(await utf8.decodeStream(resp)) as Map)
          .cast<String, Object?>();
    } finally {
      c.close(force: true);
    }
  }

  List<String> titles(CompanionServer s) => [
    for (final r in s.home.catalogue.db.select(
      'SELECT title FROM songs ORDER BY title',
    ))
      r['title'] as String,
  ];

  test('addresses', () {
    expect(parseAddress('192.168.1.5'), ('192.168.1.5', 8945));
    expect(parseAddress(' http://nas.local:9000/ '), ('nas.local', 9000));
    expect(parseAddress('[fe80::1]:8945'), ('fe80::1', 8945));
    expect(() => parseAddress('box:port'), throwsA(isA<PeerError>()));
    expect(() => parseAddress(''), throwsA(isA<PeerError>()));
  });

  test('sync now: with every computer, both ways, in words', () async {
    final mac = await computer('mac');
    final box = await computer('box');
    final p = await mac.peers.add('127.0.0.1:${box.port}', box.pin);
    while (p.running || p.lastSync == null) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await mac.peers.syncAll();
    addSong(mac, 'Hyperballad');
    addSong(box, 'Jóga');
    // Asked twice at once, it is one round, and both hear how it went.
    final said = await Future.wait([
      mac.syncEverything(),
      mac.syncEverything(),
    ]);
    expect(said.first, matches(r'^Sent \d+ changes?, got \d+$'));
    expect(said.last, said.first);
    expect(titles(mac), ['Hyperballad', 'Jóga']);
    expect(titles(box), titles(mac));
    await box.stop();
    expect(await mac.syncEverything(), 'Couldn’t reach box');
  });

  test('pair with a PIN, both ways; one catalogue; remove', () async {
    final mac = await computer('mac');
    final box = await computer('box');
    addSong(mac, 'Hyperballad');
    addSong(box, 'Jóga');
    final part = await box.playback.streamCache.open('partial', total: 10);
    await part.write(2, [1, 2, 3]);
    await box.playback.streamCache.usage();

    await expectLater(
      mac.peers.add('127.0.0.1:${box.port}', '0000'),
      throwsA(
        isA<PeerError>().having((e) => e.message, 'message', 'Wrong PIN'),
      ),
    );
    while (!box.pinGuard.wrong()) {}
    await expectLater(
      mac.peers.add('127.0.0.1:${box.port}', box.pin),
      throwsA(
        isA<PeerError>().having(
          (e) => e.message,
          'message',
          startsWith('Too many'),
        ),
      ),
    );
    box.rotatePin();
    final p = await mac.peers.add('127.0.0.1:${box.port}', box.pin);
    expect(p.uid, box.home.sync.deviceUid);
    expect(p.name, 'box');

    // Each knows the other, with a key of its own.
    final back = box.peers.byUid(mac.home.sync.deviceUid)!;
    expect(back.name, 'mac');
    expect(back.port, mac.port);
    expect(
      box.keys.list().single,
      allOf(containsPair('kind', 'computer'), containsPair('name', 'mac')),
    );
    expect(mac.keys.list().single['uid'], box.home.sync.deviceUid);

    // The round pairing starts: both songs on both.
    while (p.running || p.lastSync == null) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(p.lastError, isNull);
    // Its ping, timed (5.0 C2.1): how much music, how much room.
    expect(p.rtt, isNotNull);
    expect(p.songs, 1); // pinged before the round
    expect(p.free, isNotNull);
    expect(p.toPage(), isNot(contains('key')));
    expect(titles(mac), ['Hyperballad', 'Jóga']);
    expect(titles(box), ['Hyperballad', 'Jóga']);

    // The household a phone of mac's sees (5.0 C2.3): box, online.
    final net = await http(mac, 'GET', '/api/v1/network', token: phoneKey(mac));
    expect((net['me'] as Map)['name'], 'mac');
    final other = (net['computers'] as List).single as Map;
    expect(other['name'], 'box');
    expect(other['online'], isTrue);
    expect(other['songs'], 1);
    expect(other['cache'], 3);
    expect(p.toPage()['cache'], 3);

    // A change on the other side, started from there.
    addSong(box, 'Isobel');
    final r = await box.peers.syncOne(back);
    expect(r!.pushed, greaterThan(0));
    expect(titles(mac), contains('Isobel'));
    // A computer is not a phone on the page.
    expect(mac.clients, isEmpty);
    expect(box.clients, isEmpty);

    // Removed on one: its key ends there, and the other's rounds say so.
    expect(box.peers.remove(mac.home.sync.deviceUid), isTrue);
    expect(box.keys.list(), isEmpty);
    expect(await mac.peers.syncOne(p), isNull);
    expect(p.lastError, 'Not paired any more: pair again');
  });

  test('roles travel with the household (5.0 D2.1)', () async {
    final mac = await computer('mac');
    final box = await computer('box', headless: true);
    // A headless install starts as the server; a computer with a screen as
    // a Companion.
    expect(mac.role, DeviceRole.companion);
    expect(box.role, DeviceRole.server);
    final p = await mac.peers.add('127.0.0.1:${box.port}', box.pin);
    // Said at pairing, both ways.
    expect(p.role, DeviceRole.server);
    expect(
      box.peers.byUid(mac.home.sync.deviceUid)!.role,
      DeviceRole.companion,
    );
    while (p.running || p.lastSync == null) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    // A phone of mac's learns both roles.
    var net = await http(mac, 'GET', '/api/v1/network', token: phoneKey(mac));
    expect((net['me'] as Map)['role'], 'companion');
    expect(((net['computers'] as List).single as Map)['role'], 'server');
    expect(p.toPage()['role'], 'server');

    // mac becomes a server too: box learns it at mac's next round, and
    // keeps it.
    mac.role = DeviceRole.server;
    final back = box.peers.byUid(mac.home.sync.deviceUid)!;
    await box.peers.syncOne(back);
    expect(back.role, DeviceRole.server);
    expect(
      ((box.settings.get('peers') as List).single as Map)['role'],
      'server',
    );
    net = await http(box, 'GET', '/api/v1/network', token: phoneKey(box));
    expect((net['me'] as Map)['role'], 'server');
  });

  test(
    'every device keeps the household; addresses, roles (5.0 D2.2)',
    () async {
      final mac = await computer('mac');
      final box = await computer('box', headless: true);
      // Each wrote its own record when it started.
      await mac.sayRecord(force: true);
      await box.sayRecord(force: true);
      final mine = deviceRecord(box.home.catalogue, box.home.sync.deviceUid)!;
      expect(mine.role, DeviceRole.server);
      expect(mine.can, isNot(contains(DeviceCan.play)));
      expect(mine.addrs.every((a) => a.endsWith(':${box.port}')), isTrue);

      final p = await mac.peers.add('127.0.0.1:${box.port}', box.pin);
      while (p.running || p.lastSync == null) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      // Both records on both, through the catalogue.
      for (final s in [mac, box]) {
        final all = {
          for (final d in householdDevices(s.home.catalogue)) d.uid: d,
        };
        expect(all[box.home.sync.deviceUid]!.role, DeviceRole.server);
        expect(all[mac.home.sync.deviceUid]!.role, DeviceRole.companion);
      }
      // A phone of mac's gets them too, and never a key.
      final net = await http(
        mac,
        'GET',
        '/api/v1/network',
        token: phoneKey(mac),
      );
      final devices = (net['devices'] as List).cast<Map>();
      expect(
        devices.map((d) => d['role']),
        containsAll(['server', 'companion']),
      );
      expect(jsonEncode(net), isNot(contains(p.key)));

      // Its last address stops answering: the record's addresses are tried.
      final dead = await ServerSocket.bind('127.0.0.1', 0);
      final deadPort = dead.port;
      await dead.close();
      p.port = deadPort;
      mac.home.catalogue.db.execute(
        'UPDATE devices SET addrs = ? WHERE uid = ?',
        [
          jsonEncode(['127.0.0.1:$deadPort', '127.0.0.1:${box.port}']),
          box.home.sync.deviceUid,
        ],
      );
      expect(await mac.peers.syncOne(p), isNotNull);
      expect(p.port, box.port);
      expect(p.lastError, isNull);

      // mac makes box a Companion, from its Network page.
      await mac.peers.setRole(p, DeviceRole.companion);
      expect(box.role, DeviceRole.companion);
      expect(p.role, DeviceRole.companion);
      // A phone's key may not.
      final c = HttpClient();
      addTearDown(() => c.close(force: true));
      final req = await c.postUrl(
        Uri.parse('http://127.0.0.1:${box.port}/api/v1/role'),
      );
      req.headers
        ..contentType = ContentType.json
        ..set('authorization', 'Bearer ${phoneKey(box)}')
        ..set('x-link-protocol', '$linkProtocol');
      req.write('{"role":"server"}');
      expect((await req.close()).statusCode, 403);
      expect(box.role, DeviceRole.companion);
    },
  );

  test(
    'Keep between computers applies the receiver format with either encoder',
    skip: Ffmpeg.which('ffprobe') == null || Ffmpeg.which('ffmpeg') == null,
    () async {
      final ffmpeg = (await Ffmpeg.find())!;
      final mac = await computer('mac', ffmpeg: ffmpeg);
      final box = await computer('box');
      // Mirror at lower res (5.3 H2): the format applies with every song kept.
      mac.settings.set('keep_format', FormatProfile.aac192.wire);
      box.settings.set('keep_format', FormatProfile.cd.wire);
      mac.settings.set('layout', KeepMode.all.name);
      box.settings.set('layout', KeepMode.all.name);

      Future<String> seed(CompanionServer host, String title) async {
        final music = Directory('${tmp.path}/${host.deviceName}-music')
          ..createSync();
        final name = '$title.flac';
        final audio = await Process.run(ffmpeg.path, [
          '-v',
          'error',
          '-f',
          'lavfi',
          '-i',
          'sine=frequency=440:sample_rate=96000:duration=1',
          '-sample_fmt',
          's32',
          '${music.path}/$name',
        ]);
        expect(audio.exitCode, 0, reason: '${audio.stderr}');
        final cat = host.home.catalogue;
        final loc = cat.ensureLocation(
          uid: '${host.deviceName}-music',
          kind: 'folder',
          name: 'Music',
          root: music.path,
        );
        cat.addFile(
          loc,
          name,
          tags: {'title': title, 'artist': 'Transfer test', 'album': 'Sources'},
          facts: FileFacts(
            codec: 'flac',
            duration: 1,
            size: File('${music.path}/$name').lengthSync(),
          ),
        );
        return '${music.path}/$name';
      }

      final fromMac = await seed(mac, 'Mac master');
      final fromBox = await seed(box, 'Box master');
      final macOriginal = File(fromMac).readAsBytesSync();
      final boxOriginal = File(fromBox).readAsBytesSync();
      final peer = await mac.peers.add('127.0.0.1:${box.port}', box.pin);
      while (peer.running || peer.lastSync == null) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(peer.lastError, isNull);
      // Each streams from the other (5.3 H3): both have reached the other.

      Future<File> keep(CompanionServer receiver, String title) async {
        final uid =
            receiver.home.catalogue.db.select(
                  'SELECT uid FROM songs WHERE title = ?',
                  [title],
                ).single['uid']
                as String;
        // A Mirror may have asked for it already on its own, before the
        // other computer was reached (that waits quietly, 5.3 H3).
        final until = DateTime.now().add(const Duration(seconds: 30));
        while (receiver.fetches.done < 1 ||
            receiver.fetches.toPage()['left'] != 0) {
          receiver.fetches.add([uid]);
          expect(DateTime.now().isBefore(until), isTrue);
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(receiver.fetches.failed, isEmpty);
        expect(receiver.fetches.done, 1);
        return Directory(
          '${tmp.path}/${receiver.deviceName}-in',
        ).listSync(recursive: true).whereType<File>().single;
      }

      final cd = await keep(box, 'Mac master');
      final aac = await keep(mac, 'Box master');
      expect(cd.path, endsWith('Mac master.flac'));
      final cdAudio = await ffmpeg.probeAudio(cd.path);
      expect(
        (cdAudio?.codec, cdAudio?.sampleRate, cdAudio?.bitDepth),
        ('flac', 44100, 16),
      );
      expect(aac.path, endsWith('Box master.m4a'));
      expect((await ffmpeg.probeAudio(aac.path))?.codec, 'aac');
      expect(File(fromMac).readAsBytesSync(), macOriginal);
      expect(File(fromBox).readAsBytesSync(), boxOriginal);
    },
  );

  test('a song only another computer holds is got here, checked', () async {
    final mac = await computer('mac');
    final box = await computer('box');
    // A real file in a folder of box.
    final music = Directory('${tmp.path}/box-music')..createSync();
    File('${music.path}/Joga.flac').writeAsStringSync('the bytes of Jóga');
    final cat = box.home.catalogue;
    final loc = cat.ensureLocation(
      uid: 'box-music',
      kind: 'folder',
      name: 'Music',
      root: music.path,
    );
    cat.addFile(
      loc,
      'Joga.flac',
      tags: {'title': 'Jóga', 'artist': 'Björk', 'album': 'Homogenic'},
      facts: const FileFacts(codec: 'flac', duration: 200, size: 18),
    );
    expect(await box.hasher.tick(), isTrue);
    final p = await mac.peers.add('127.0.0.1:${box.port}', box.pin);
    while (p.running || p.lastSync == null) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final id =
        mac.home.catalogue.db
                .select("SELECT id FROM songs WHERE title = 'Jóga'")
                .single['id']
            as int;
    final uid = mac.home.catalogue.song(id)!['uid'] as String;

    // The Library says where it is: on box, reachable.
    expect(
      mac.where.column('song:$id').single,
      allOf(
        containsPair('k', 'computer'),
        containsPair('n', 'box'),
        containsPair('on', true),
      ),
    );
    expect(mac.fetches.holders(uid).single.uid, p.uid);

    // Only a paired device may read it.
    final anon = await HttpClient()
        .getUrl(
          Uri.parse('http://127.0.0.1:${box.port}/api/v1/song/file?uid=$uid'),
        )
        .then((r) {
          r.headers.set('x-link-protocol', '$linkProtocol');
          return r.close();
        });
    expect(anon.statusCode, 401);
    await anon.drain<void>();

    // Any part of it, by its hash or by location and path (5.0 D2.4).
    final sha = cat.db.select('SELECT sha256 FROM files').single['sha256'];
    final part = await mac.peers.fetchRange(p, sha: '$sha', start: 4, end: 8);
    expect(String.fromCharCodes(part.bytes), 'bytes');
    expect((part.total, part.sha), (18, sha));
    final tail = await mac.peers.fetchRange(
      p,
      loc: 'box-music',
      path: 'Joga.flac',
      start: 13,
      end: 99,
    );
    expect(utf8.decode(tail.bytes), 'Jóga');
    // A phone that reaches only the Mac gets box's file through it (5.3
    // R6); other askers don't.
    Future<(int, String, String?)> via(String token) async {
      final c = HttpClient();
      try {
        final req = await c.getUrl(
          Uri.parse(
            'http://127.0.0.1:${mac.port}/api/v1/file?sha=$sha&for=${p.uid}',
          ),
        );
        req.headers
          ..set('x-link-protocol', '$linkProtocol')
          ..set('authorization', 'Bearer $token')
          ..set('range', 'bytes=4-8');
        final r = await req.close();
        final body = await utf8.decodeStream(r);
        return (r.statusCode, body, r.headers.value('content-range'));
      } finally {
        c.close(force: true);
      }
    }

    final phone = mac.keys.issue(name: 'Pixel', kind: 'phone');
    expect(await via(phone), (206, 'bytes', 'bytes 4-8/18'));
    final other = mac.keys.issue(name: 'Studio', kind: 'computer');
    expect((await via(other)).$1, 404);
    await expectLater(
      mac.peers.fetchRange(p, sha: '$sha', start: 99, end: 120),
      throwsA(isA<PeerError>()),
    );
    // Only its own locations' files, inside their folder.
    for (final q in [
      {'loc': 'box-music', 'path': '../peers.json'},
      {'loc': 'nope', 'path': 'Joga.flac'},
      {'sha': 'ab' * 32},
    ]) {
      await expectLater(
        mac.peers.fetchRange(
          p,
          sha: q['sha'],
          loc: q['loc'],
          path: q['path'],
          start: 0,
          end: 1,
        ),
        throwsA(
          isA<PeerError>().having((e) => e.message, 'm', contains('no such')),
        ),
      );
    }
    final anonRange = await HttpClient()
        .getUrl(Uri.parse('http://127.0.0.1:${box.port}/api/v1/file?sha=$sha'))
        .then((r) {
          r.headers.set('x-link-protocol', '$linkProtocol');
          return r.close();
        });
    expect(anonRange.statusCode, 401);
    await anonRange.drain<void>();

    // The page plays it from here, streamed from box (5.0 D2.6).
    final it = mac.playback.resolve(['song:$id'], {'flac'}).single;
    expect(
      it,
      allOf(containsPair('from', 'computer'), containsPair('stream', true)),
    );
    expect(it['device'], 'box');
    final open = await mac.playback.prepare('song:$id', can: {'flac'});
    expect(open['url'], '/api/play/stream?k=$sha');
    final player = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    player.listen((r) => mac.playback.serveStream(r, '$sha'));
    final heard = await HttpClient()
        .get('127.0.0.1', player.port, '/')
        .then((r) => r.close());
    expect(heard.statusCode, 200);
    expect(
      utf8.decode(await heard.expand((c) => c).toList()),
      'the bytes of Jóga',
    );
    await player.close(force: true);
    expect((await mac.playback.streamCache.find('$sha'))!.done, isTrue);

    // Both ends report the same transfer. The whole file is cached only
    // on the computer that received it.
    for (final s in [box, mac]) {
      final net = await http(s, 'GET', '/api/v1/network', token: phoneKey(s));
      final stream = (net['streams'] as List).single as Map;
      expect(
        stream['id'],
        StreamActivity.idFor('$sha', 'uid:${mac.home.sync.deviceUid}'),
      );
      expect(
        [stream['song'], stream['from'], stream['to']],
        ['Jóga', 'box', 'mac'],
      );
      expect(stream['rate'], greaterThan(0));
      expect((net['me'] as Map)['cache'], s == mac ? 18 : 0);
    }

    final f = await mac.peers.fetchSong(p, uid, '${tmp.path}/got');
    expect(f.readAsStringSync(), 'the bytes of Jóga');
    expect(f.path, endsWith('/Joga.flac'));
    // A second lands beside it, never over it.
    final g = await mac.peers.fetchSong(p, uid, '${tmp.path}/got');
    expect(g.path, endsWith('/Joga (2).flac'));

    // Bytes that are not what box said are refused, and nothing stays.
    cat.setFileHash(
      cat.db.select('SELECT id FROM files').single['id'] as int,
      '00' * 32,
    );
    await expectLater(
      mac.peers.fetchSong(p, uid, '${tmp.path}/bad'),
      throwsA(isA<PeerError>()),
    );
    expect(Directory('${tmp.path}/bad').listSync(), isEmpty);

    // A song nobody has: 404, said plainly; a "no", not a lost link.
    await expectLater(
      mac.peers.fetchSong(p, 'no-such-song', '${tmp.path}/bad'),
      throwsA(
        isA<PeerError>()
            .having((e) => e.message, 'm', contains('no file'))
            .having((e) => e.linkLost, 'linkLost', isFalse),
      ),
    );

    // The queue: lands in the receive folder, under artist and album.
    // Streamed whole already, it is kept from the cache, with box away
    // (5.0 D2.8).
    expect(mac.playback.cachedSong(uid), isTrue);
    await box.stop();
    // 5.1 N2: box gone is a lost link, which the queue asks again about.
    await expectLater(
      mac.peers.fetchSong(p, uid, '${tmp.path}/bad'),
      throwsA(isA<PeerError>().having((e) => e.linkLost, 'linkLost', isTrue)),
    );
    expect(mac.fetches.add([uid]), 1);
    expect(mac.fetches.add([uid]), 0, reason: 'queued already');
    while (mac.fetches.toPage()['left'] != 0) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(mac.fetches.done, 1);
    expect(mac.fetches.failed, isEmpty);
    final kept = File('${tmp.path}/mac-in/Björk/Homogenic/Joga.flac');
    expect(kept.readAsStringSync(), 'the bytes of Jóga');
    // Its stream is still one of the last opened, so it was copied, and
    // the cache lets it go in time.
    expect(mac.playback.streamCache.busy, contains('$sha'));
    expect((await mac.playback.streamCache.find('$sha'))!.done, isTrue);
    // Joined to its song at once, with the hash the cache checked: it
    // counts as a copy here before any scan.
    final row = mac.home.catalogue.db
        .select(
          'SELECT f.song_id, f.sha256 FROM files f JOIN locations l '
          'ON l.id = f.location_id WHERE l.root IS NOT NULL',
        )
        .single;
    expect((row['song_id'], row['sha256']), (id, sha));
    expect(mac.fetches.hasHere(uid), isTrue);
  });

  test('what a computer keeps comes on its own (5.0 D.3)', () async {
    final mac = await computer('mac');
    final box = await computer('box');
    final music = Directory('${tmp.path}/box-music')..createSync();
    final cat = box.home.catalogue;
    final loc = cat.ensureLocation(
      uid: 'box-music',
      kind: 'folder',
      name: 'Music',
      root: music.path,
    );
    for (final t in ['One', 'Two']) {
      File('${music.path}/$t.flac').writeAsStringSync('bytes of $t');
      cat.addFile(loc, '$t.flac', tags: {'title': t, 'artist': 'Ann'});
    }
    final p = await mac.peers.add('127.0.0.1:${box.port}', box.pin);
    while (p.running || p.lastSync == null) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    String uidOf(String title) =>
        mac.home.catalogue.db.select('SELECT uid FROM songs WHERE title = ?', [
              title,
            ]).single['uid']
            as String;
    Future<void> settled() async {
      while (mac.fetches.toPage()['left'] != 0) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    // Independent (What I mark, the default) with nothing marked: nothing
    // comes; the old Only what I add folds into it (5.3 H2).
    expect(mac.layout.mode, KeepMode.picked);
    expect(await mac.layout.fill(), 0);
    mac.layout.mode = KeepMode.own;
    expect(await mac.layout.fill(), 0);

    // What I mark: Two is marked, Two comes.
    expect(mac.layout.mark([uidOf('Two')], on: true), 1);
    mac.layout.mode = KeepMode.picked;
    await mac.layout.fill();
    await settled();
    expect(mac.fetches.done, 1);
    expect(File('${tmp.path}/mac-in/Two.flac').existsSync(), isTrue);
    expect(File('${tmp.path}/mac-in/One.flac').existsSync(), isFalse);
    expect(mac.layout.toPage(), containsPair('kept', 1));

    // Everything: One comes too. Two is not fetched twice, though its
    // scan may not have joined it yet.
    mac.layout.mode = KeepMode.all;
    await mac.layout.fill();
    await settled();
    expect(File('${tmp.path}/mac-in/One.flac').existsSync(), isTrue);
    expect(mac.settings.get('layout'), 'all');
    expect(File('${tmp.path}/mac-in/Two (2).flac').existsSync(), isFalse);
    expect(mac.fetches.done, 2);
  });

  test('a computer key cannot add itself as a peer of another', () async {
    final mac = await computer('mac');
    final box = await computer('box');
    await expectLater(
      mac.peers.add('127.0.0.1:${box.port}', box.pin),
      completes,
    );
    // A phone's key may not pose as a computer.
    final c = HttpClient();
    addTearDown(() => c.close(force: true));
    final pairReq = await c.postUrl(
      Uri.parse('http://127.0.0.1:${box.port}/api/v1/pair'),
    );
    pairReq.headers
      ..contentType = ContentType.json
      ..set('x-link-protocol', '$linkProtocol');
    pairReq.write('{"pin":"${box.pin}","device_name":"Pixel"}');
    final pairResp = await pairReq.close();
    final token = RegExp(r'"token":"([^"]+)"')
        .firstMatch(
          await pairResp.transform(const SystemEncoding().decoder).join(),
        )!
        .group(1)!;
    final add = await c.postUrl(
      Uri.parse('http://127.0.0.1:${box.port}/api/v1/peer/add'),
    );
    add.headers
      ..contentType = ContentType.json
      ..set('authorization', 'Bearer $token')
      ..set('x-link-protocol', '$linkProtocol');
    add.write('{"key":"x","device":"y","port":1}');
    expect((await add.close()).statusCode, 403);
    expect(box.peers.all, hasLength(1));
  });
}
