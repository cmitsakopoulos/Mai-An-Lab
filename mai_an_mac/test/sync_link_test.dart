import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/home.dart';
import '../src/server.dart';
import 'helpers/memory_vault.dart';

/// Link protocol 3 from the Mac's side: a phone's catalogue syncs with this
/// Mac's over the real endpoints.

late Directory tmp;
late MaiAnHome home;
late CompanionServer srv;
late String base, token;

Future<(int, Map<String, Object?>)> call(
  String method,
  String path, {
  Object? json,
  String? auth,
}) async {
  final c = HttpClient();
  try {
    final r = await c.openUrl(method, Uri.parse('$base$path'));
    if (auth != null) r.headers.set('authorization', 'Bearer $auth');
    r.headers.set('x-device-name', 'Pixel%209');
    r.headers.set('x-link-protocol', '3');
    final data = json == null ? null : utf8.encode(jsonEncode(json));
    if (data != null) {
      r.headers.contentType = ContentType.json;
      r.contentLength = data.length;
      r.add(data);
    }
    final resp = await r.close();
    final text = await utf8.decodeStream(resp);
    return (
      resp.statusCode,
      text.startsWith('{')
          ? Map<String, Object?>.from(jsonDecode(text) as Map)
          : <String, Object?>{},
    );
  } finally {
    c.close(force: true);
  }
}

/// The phone: its own catalogue and engine, and the link to the Mac.
class Phone {
  Phone() {
    db = sqlite3.openInMemory();
    cat = Catalogue(db, random: Random(7));
    loc = cat.ensureLocation(uid: 'loc-pixel', kind: 'folder', name: 'Phone');
    engine = SyncEngine.attach(
      cat,
      deviceUid: 'dev-pixel',
      deviceName: 'Pixel 9',
      deviceKind: 'phone',
    );
  }

  late final Database db;
  late final Catalogue cat;
  late final int loc;
  late final SyncEngine engine;

  int add(String path, Map<String, Object?> tags) => cat
      .addFile(
        loc,
        path,
        tags: tags,
        facts: const FileFacts(codec: 'mp3', bitrate: 256, duration: 200),
      )
      .songId;

  late final remote = RemoteStore((op, body) async {
    final (s, j) = await call(
      'POST',
      '/api/v1/sync/$op',
      json: body,
      auth: token,
    );
    if (s != 200) throw StateError('HTTP $s: ${j['error']}');
    return j;
  });

  Future<SyncReport> sync({int page = 500}) => syncWith(
    EngineStore(engine, name: 'Pixel 9', kind: 'phone'),
    remote,
    page: page,
  );
}

void main() {
  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('maian_sync_');
    home = MaiAnHome('${tmp.path}/home', deviceName: 'Studio Mac');
    srv = CompanionServer(
      home: home,
      settings: Settings.load(home)..set('receive_dir', '${tmp.path}/recv'),
      port: 0,
      pin: '4821',
      deviceName: 'Studio Mac',
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
      downloadCredentialVault: MemoryVault(),
    );
    srv.notifier = (_, _) {};
    await srv.start();
    base = 'http://127.0.0.1:${srv.port}';
    final (s, j) = await call(
      'POST',
      '/api/v1/pair',
      json: {'pin': srv.pin, 'device_name': 'Pixel 9'},
    );
    expect(s, 200);
    token = j['token']! as String;
  });

  tearDown(() async {
    await srv.stop();
    tmp.deleteSync(recursive: true);
  });

  test('only a paired phone may sync', () async {
    for (final op in ['hello', 'pull', 'accept']) {
      final (s, _) = await call('POST', '/api/v1/sync/$op', json: {});
      expect(s, 401, reason: op);
    }
  });

  test('the ping says the Mac syncs, and as which device', () async {
    final (_, ping) = await call('GET', '/api/v1/ping', auth: token);
    final sync = ping['sync'] as Map;
    expect(sync['protocol'], kSyncProtocol);
    expect(sync['device'], home.sync.deviceUid);
    // A stranger is told nothing of it.
    final (_, open) = await call('GET', '/api/v1/ping');
    expect(open.containsKey('sync'), isFalse);
  });

  test(
    'a long answer is packed for who can read that, a short one not',
    () async {
      for (var i = 0; i < 40; i++) {
        home.catalogue.addFile(
          home.catalogue.ensureLocation(uid: 'm', kind: 'folder', name: 'M'),
          '$i.flac',
          tags: {'title': 'Song $i', 'artist': 'Ann'},
          facts: FileFacts(codec: 'flac', duration: 100.0 + i),
        );
      }
      Future<(String?, List<int>)> raw(String op, {bool zip = true}) async {
        final c = HttpClient()..autoUncompress = false;
        try {
          final r = await c.postUrl(Uri.parse('$base/api/v1/sync/$op'));
          r.headers
            ..set('accept-encoding', zip ? 'gzip' : 'identity')
            ..set('authorization', 'Bearer $token')
            ..set('x-link-protocol', '3')
            ..contentType = ContentType.json;
          r.write('{"vector": {}, "limit": 500}');
          final a = await r.close();
          final b = [for (final x in await a.toList()) ...x];
          expect((a.statusCode, a.contentLength), (200, b.length));
          return (a.headers.value('content-encoding'), b);
        } finally {
          c.close(force: true);
        }
      }

      final (how, packed) = await raw('pull');
      final (not, plain) = await raw('pull', zip: false);
      expect((how, not), ('gzip', null));
      expect(packed.length * 3, lessThan(plain.length));
      expect(utf8.decode(gzip.decode(packed)), utf8.decode(plain));
      expect((await raw('hello')).$1, isNull);
    },
  );

  test('a phone and the Mac come to the same catalogue, in pages', () async {
    final phone = Phone();
    addTearDown(phone.db.close);
    final id = phone.add('/sdcard/one.mp3', {
      'title': 'One',
      'artist': 'Ann',
      'album': 'X',
    });
    phone.add('/sdcard/two.mp3', {
      'title': 'Two',
      'artist': 'Ann',
      'album': 'X',
    });
    phone.cat.recordPlay(id, at: 1700000000, event: 'completed', seconds: 180);
    // The Mac has a song of its own, in a folder.
    final macLoc = home.catalogue.ensureLocation(
      uid: 'loc-mac',
      kind: 'folder',
      name: 'Music',
      root: '/Users/me/Music',
    );
    home.catalogue.addFile(
      macLoc,
      'Bob/three.flac',
      tags: {'title': 'Three', 'artist': 'Bob', 'album': 'Y'},
      facts: const FileFacts(codec: 'flac', duration: 240),
    );

    final r = await phone.sync(page: 6);
    expect(r.complete, isTrue);
    expect(r.peerName, 'Studio Mac');
    // The phone sent rows and took some in: the Mac's page pumps both ways.
    expect(srv.fillingNow()['Pixel 9']!['to_phone'], greaterThan(0));
    expect(srv.fillingNow()['Pixel 9']!['to_mac'], greaterThan(0));
    String titles(Database db) => [
      for (final s in db.select('SELECT title FROM songs ORDER BY title'))
        s['title'],
    ].join(',');
    expect(titles(home.catalogue.db), 'One,Three,Two');
    expect(titles(phone.db), 'One,Three,Two');
    // The phone's play is on the Mac, under the phone's device; the Mac's
    // song is on the phone with no file there (grey).
    final play = home.catalogue.db.select('SELECT * FROM plays').single;
    expect(play['device'], 'dev-pixel');
    final grey = phone.db.select(
      "SELECT COUNT(*) n FROM songs s WHERE s.title = 'Three' AND NOT EXISTS "
      '(SELECT 1 FROM files f JOIN locations l ON l.id = f.location_id '
      "WHERE f.song_id = s.id AND l.uid = 'loc-pixel')",
    );
    expect(grey.first['n'], 1);
    expect((await phone.sync()).pulled + (await phone.sync()).pushed, 0);
  });

  test(
    'a sync asked for here brings the phone, and says how it went',
    () async {
      expect(await srv.syncEverything(), 'No other device is connected');
      final phone = Phone();
      addTearDown(phone.db.close);
      phone.add('/sdcard/one.mp3', {'title': 'One', 'artist': 'Ann'});
      final ws = await WebSocket.connect(
        '${base.replaceFirst('http', 'ws')}/api/v1/live',
        headers: {
          'authorization': 'Bearer $token',
          'x-device-name': 'Pixel%209',
          'x-link-protocol': '3',
        },
      );
      addTearDown(ws.close);
      var pokes = 0;
      ws.listen((d) {
        final f = jsonDecode('$d') as Map;
        if (f['t'] != 'poke') return;
        pokes++;
        phone.sync();
      });
      while (!srv.live.up) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final ways = <String>{};
      final sub = srv.changes.stream.listen((_) {
        for (final f in srv.rounds.flows()) {
          ways.add(f.rows == null ? 'compare' : '${f.toThem}');
        }
      });
      addTearDown(sub.cancel);
      final said = await srv.syncEverything();
      expect(said, matches(r'^(Got|Sent \d+ changes?, got) \d+'));
      expect(pokes, greaterThan(0));
      expect(ways, contains('false'));
      expect(home.catalogue.db.select('SELECT title FROM songs'), hasLength(1));
      // What came may bring the phone once more for the records it made.
      await Future<void>.delayed(const Duration(seconds: 2));
      await srv.syncEverything();
      expect(await srv.syncEverything(), 'Already in sync');
      expect(ways, contains('compare'));
    },
  );

  test('the same recording on both is found once the phone sends it', () async {
    final phone = Phone();
    addTearDown(phone.db.close);
    phone.add('/sdcard/three.mp3', {
      'title': 'Three',
      'artist': 'Bob',
      'album': 'Y',
    });
    final macLoc = home.catalogue.ensureLocation(
      uid: 'loc-mac',
      kind: 'folder',
      name: 'Music',
      root: '/Users/me/Music',
    );
    home.catalogue.addFile(
      macLoc,
      'Bob/three.flac',
      tags: {'title': 'Three', 'artist': 'Bob', 'album': 'Y'},
      facts: const FileFacts(codec: 'flac', duration: 201),
    );
    await phone.sync();
    int n(Database db, String t) =>
        db.select('SELECT COUNT(*) n FROM $t').first['n'] as int;
    expect(n(home.catalogue.db, 'songs'), 1, reason: 'the Mac joined them');
    expect(n(home.catalogue.db, 'files'), 2);
    await phone.sync(); // the join comes back to the phone
    expect(n(phone.db, 'songs'), 1);
    expect(n(phone.db, 'files'), 2);
    expect((await phone.sync()).pulled, 0);
  });

  test('an edit made on the Mac while the phone is away reaches it', () async {
    final phone = Phone();
    addTearDown(phone.db.close);
    final id = phone.add('/sdcard/one.mp3', {'title': 'One', 'artist': 'Ann'});
    await phone.sync();
    final onMac = home.catalogue.songIdByUid(
      phone.cat.song(id)!['uid'] as String,
    )!;
    home.catalogue.editSong(onMac, {
      'title': 'Uno',
      'genre': 'Pop',
    }, author: 'mac');
    expect(phone.cat.song(id)!['title'], 'One');
    await phone.sync();
    expect(phone.cat.song(id)!['title'], 'Uno');
    expect(phone.cat.song(id)!['genre'], 'Pop');
  });

  test('a bad request is told so, not crashed on', () async {
    final (s, j) = await call(
      'POST',
      '/api/v1/sync/accept',
      json: {'rows': 'not a list'},
      auth: token,
    );
    expect(s, anyOf(400, 500));
    expect(j['error'], isNotNull);
    // The Mac is still answering.
    final (s2, _) = await call(
      'POST',
      '/api/v1/sync/hello',
      json: {},
      auth: token,
    );
    expect(s2, 200);
  });

  group('the first start on 4.5', () {
    test(
      'both databases are copied first, and the old link\'s plays go',
      () async {
        final root = '${tmp.path}/old';
        Directory(root).createSync();
        // What 4.4 left: a catalogue with the Mac's own play and a copy of the
        // phone's, and the companion database.
        final db = sqlite3.open('$root/catalogue.db');
        final cat = Catalogue(db);
        final loc = cat.ensureLocation(
          uid: 'loc-mac',
          kind: 'folder',
          name: 'M',
          root: '/m',
        );
        final song = cat
            .addFile(loc, 'a.flac', tags: {'title': 'A', 'artist': 'Ann'})
            .songId;
        cat.recordPlay(song, at: 100, event: 'completed', device: 'mac');
        cat.recordPlay(song, at: 200, event: 'completed', device: 'loc-pixel');
        db.close();

        final h = MaiAnHome(root, deviceName: 'Old Mac');
        final c = h.catalogue;
        final snaps = Directory('$root/db_snapshots/catalogue').listSync();
        expect(snaps, hasLength(1));
        expect(snaps.single.path, contains('catalogue_before_4.5_'));
        // The copy is the database as it was: both plays.
        final old = sqlite3.open(snaps.single.path);
        expect(old.select('SELECT COUNT(*) n FROM plays').first['n'], 2);
        old.close();
        expect(
          Directory('$root/db_snapshots').listSync().whereType<File>().any(
            (f) => f.path.contains('before_4.5'),
          ),
          isTrue,
          reason: 'companion.db copied too',
        );
        // Only what this Mac heard is left, and it is logged under its name.
        expect(
          [for (final p in c.db.select('SELECT at FROM plays')) p['at']],
          [100],
        );
        expect(h.sync.deviceUid, isNotEmpty);
        expect(
          c.db
              .select("SELECT COUNT(*) n FROM sync_log WHERE entity = 'play'")
              .first['n'],
          greaterThan(0),
        );

        // The next start does not copy it again.
        c.db.close();
        final again = MaiAnHome(root, deviceName: 'Old Mac').catalogue;
        expect(
          Directory('$root/db_snapshots/catalogue').listSync(),
          hasLength(1),
        );
        again.db.close();
      },
    );

    test('a Mac with nothing yet makes no copy', () {
      final h = MaiAnHome('${tmp.path}/new', deviceName: 'New Mac');
      h.catalogue;
      expect(
        Directory('${tmp.path}/new/db_snapshots/catalogue').existsSync(),
        isFalse,
      );
      h.catalogue.db.close();
    });
  });
}
