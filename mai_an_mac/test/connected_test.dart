import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/download_history.dart';
import 'package:test/test.dart';

import '../src/health.dart';
import '../src/home.dart';
import '../src/library_link.dart';
import '../src/server.dart';
import '../src/ui_server.dart';
import 'seed_library.dart';

/// Companion v2: the phone's health reports, its playlists edited from the
/// Mac, and the live progress of what moves between them.

late Directory tmp;
late CompanionServer srv;
late UiServer ui;
late String base, ubase;

Future<(int, Map<String, Object?>)> call(
  String method,
  String url, {
  Object? json,
  List<int>? body,
  String? token,
  Map<String, String> headers = const {},
}) async {
  final c = HttpClient();
  try {
    final r = await c.openUrl(method, Uri.parse(url));
    if (token != null) r.headers.set('authorization', 'Bearer $token');
    headers.forEach(r.headers.set);
    final data = body ?? (json == null ? null : utf8.encode(jsonEncode(json)));
    if (json != null) r.headers.contentType = ContentType.json;
    if (data != null) {
      r.contentLength = data.length;
      r.add(data);
    }
    final resp = await r.close();
    final text = await utf8.decodeStream(resp);
    final j = text.startsWith('{') ? jsonDecode(text) as Map : {};
    return (resp.statusCode, Map<String, Object?>.from(j));
  } finally {
    c.close(force: true);
  }
}

Future<String> pair() async {
  final (s, j) = await call(
    'POST',
    '$base/api/v1/pair',
    json: {'pin': srv.pin, 'device_name': 'Pixel 8'},
  );
  expect(s, 200);
  return j['token']! as String;
}

const phone = {'x-device-name': 'Pixel%208', 'x-link-protocol': '3'};
const page = {'x-maian': '1'};

Map<String, Object?> snapshotBody({String rev = 'r1'}) => {
  'rev': rev,
  'playlists': [
    {
      'id': 1,
      'name': 'Road trip',
      'color': '#ff8800',
      'created': 1700000000,
      'paths': ['/m/a.flac', '/m/b.flac'],
    },
    {'id': 2, 'name': 'Calm', 'paths': <String>[]},
  ],
  'tracks': [
    {
      'p': '/m/a.flac',
      't': 'Alpha',
      'a': 'Ana',
      'al': 'One',
      'd': 200,
      'f': 'flac',
    },
    {
      'p': '/m/b.flac',
      't': 'Beta',
      'a': 'Ben',
      'al': 'Two',
      'd': 100,
      'f': 'flac',
    },
    {
      'p': '/m/c.mp3',
      't': 'Gamma Ray',
      'a': 'Ana',
      'al': 'One',
      'd': 300,
      'f': 'mp3',
    },
  ],
};

void main() {
  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('maian_v2_');
    final home = MaiAnHome('${tmp.path}/home');
    final settings = Settings.load(home)
      ..set('receive_dir', '${tmp.path}/recv');
    srv = CompanionServer(
      home: home,
      settings: settings,
      port: 0,
      pin: '4821',
      deviceName: 'Mac',
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
    );
    srv.notifier = (_, _) {};
    await srv.start();
    ui = UiServer(srv, port: 0);
    await ui.start();
    base = 'http://127.0.0.1:${srv.port}';
    ubase = 'http://127.0.0.1:${ui.port}';
  });

  tearDown(() async {
    await ui.stop();
    await srv.stop();
    tmp.deleteSync(recursive: true);
  });

  group('health', () {
    test('needs the token; a report shows on the page', () async {
      var (s, _) = await call(
        'POST',
        '$base/api/v1/phone/health',
        headers: phone,
        json: {
          'battery': {'level': 80},
        },
      );
      expect(s, 401);
      final token = await pair();
      (s, _) = await call(
        'POST',
        '$base/api/v1/phone/health',
        token: token,
        headers: phone,
        json: {
          'battery': {'level': 80, 'charging': true},
          'storage': {'free': 1000, 'total': 4000},
          'library': {
            'tracks': 3,
            'formats': {'flac': 2, 'mp3': 1},
          },
          'device': {'model': '<b>Pixel</b>'},
          'junk': {'x': 1},
        },
      );
      expect(s, 200);
      final h = (await srv.snapshot())['health'] as Map;
      final latest = h['latest'] as Map;
      expect((latest['battery'] as Map)['level'], 80);
      expect((latest['library'] as Map)['formats'], {'flac': 2, 'mp3': 1});
      expect(latest.containsKey('junk'), isFalse);
      expect(latest['name'], 'Pixel 8');
      expect(h['samples'], 1);
      expect((h['sessions'] as List).first['device'], 'Pixel 8');
      final (_, hist) = await call('GET', '$ubase/api/health/history');
      expect((hist['samples'] as List).single['free'], 1000);
    });

    test('one sample per ten minutes; history survives a restart', () {
      var now = DateTime(2026, 12, 1, 10);
      final home = MaiAnHome('${tmp.path}/h2');
      final h = PhoneHealth(home, now: () => now);
      h.record({
        'battery': {'level': 50},
      }, 'P');
      now = now.add(const Duration(minutes: 3));
      h.record({
        'battery': {'level': 49},
      }, 'P');
      expect(h.history, hasLength(1));
      expect((h.latest!['battery'] as Map)['level'], 49);
      now = now.add(const Duration(minutes: 8));
      h.record({
        'battery': {'level': 47},
      }, 'P');
      expect(h.history, hasLength(2));
      final again = PhoneHealth(home, now: () => now);
      expect(again.history, hasLength(2));
      expect((again.latest!['battery'] as Map)['level'], 47);
    });

    test('a session ends when the phone goes quiet', () {
      var now = DateTime(2026, 12, 1, 10);
      final h = PhoneHealth(MaiAnHome('${tmp.path}/h3'), now: () => now);
      h.seen('P');
      now = now.add(const Duration(seconds: 30));
      h.seen('P');
      expect(h.sessions, hasLength(1));
      now = now.add(const Duration(minutes: 5));
      expect(h.tick(), isTrue);
      expect(h.sessions.single['end'], isNotNull);
      h.seen('P');
      expect(h.sessions, hasLength(2));
      expect(h.toJson()['connected_7d_ms'], 30000);
    });
  });

  group('playlists', () {
    Future<Map<String, Object?>> op(Map<String, Object?> body) async {
      final (s, j) = await call(
        'POST',
        '$ubase/api/library/op',
        headers: page,
        json: body,
      );
      return {'status': s, ...j};
    }

    Map<String, Object?> withSmart() => {
      ...snapshotBody(),
      'playlists': [
        ...(snapshotBody()['playlists']! as List),
        {
          'id': 4,
          'name': 'Hot',
          'smart': {'kind': 'mostPlayed', 'size': 25},
          'paths': <String>[],
        },
      ],
    };

    test('the page edits a playlist here, and it shows at once', () async {
      seedPhone(srv.home, withSmart());
      expect(
        (await op({'op': 'rename', 'playlist': 1, 'name': 'calm'}))['status'],
        400,
        reason: 'the name is taken',
      );
      expect(
        (await op({'op': 'rename', 'playlist': 9, 'name': 'X'}))['status'],
        400,
      );
      expect(
        (await op({
          'op': 'add',
          'playlist': 2,
          'paths': ['/not/there'],
        }))['status'],
        400,
      );
      expect(
        (await op({
          'op': 'rename',
          'playlist': 1,
          'name': 'Long drive',
        }))['status'],
        200,
      );
      expect(
        (await op({
          'op': 'add',
          'playlist': 2,
          'paths': ['/m/c.mp3', '/m/a.flac'],
        }))['status'],
        200,
      );
      expect(
        (await op({
          'op': 'order',
          'playlist': 1,
          'paths': ['/m/b.flac', '/m/a.flac'],
        }))['status'],
        200,
      );
      expect(
        (await op({
          'op': 'create',
          'name': 'Fresh',
          'color': '#00ff00',
          'paths': ['/m/b.flac'],
        }))['status'],
        200,
      );
      expect(
        (await op({
          'op': 'add',
          'playlist': 4,
          'paths': ['/m/b.flac'],
        }))['status'],
        400,
        reason: 'a live playlist is filled by its rule',
      );
      expect((await op({'op': 'delete', 'playlist': 2}))['status'], 200);
      expect(
        (await op({
          'op': 'add',
          'playlist': 2,
          'paths': ['/m/b.flac'],
        }))['status'],
        400,
        reason: 'it is gone',
      );

      // Nothing waits for the phone: its copy gets the changes by sync.
      final lib = (await srv.snapshot())['library'] as Map;
      expect(lib['pending'], 0);
      final pls = {for (final p in lib['playlists'] as List) '${p['name']}': p};
      expect(pls.keys, unorderedEquals(['Long drive', 'Fresh', 'Hot']));
      expect(pls['Long drive']!['seconds'], 300);
      final (_, one) = await call('GET', '$ubase/api/library/playlist?id=1');
      expect(
        [for (final t in one['tracks'] as List) t['p']],
        ['/m/b.flac', '/m/a.flac'],
      );
    });

    test('what only the phone can do is asked of it, and answered', () async {
      seedPhone(srv.home, withSmart());
      final token = await pair();
      expect(
        (await op({'op': 'refresh', 'playlist': 4, 'size': 40}))['status'],
        200,
      );
      expect(
        (await op({'op': 'refresh', 'playlist': 1}))['status'],
        400,
        reason: 'a plain playlist has no rule to refill',
      );
      var (_, ping) = await call(
        'GET',
        '$base/api/v1/ping',
        token: token,
        headers: phone,
      );
      expect((ping['library'] as Map)['ops'], 1);
      final (_, pulled) = await call(
        'GET',
        '$base/api/v1/library/ops',
        token: token,
        headers: phone,
      );
      final ops = pulled['ops'] as List;
      expect([for (final o in ops) o['op']], ['refresh']);
      expect(ops.first['size'], 40);
      expect(
        ops.first['uid'],
        isA<String>(),
        reason: 'the phone knows the uid',
      );
      expect(ops.first.containsKey('at'), isFalse);

      await call(
        'POST',
        '$base/api/v1/library/ops/ack',
        token: token,
        headers: phone,
        json: {
          'results': [
            {'id': ops.single['id'], 'ok': false, 'error': 'Not a live list'},
          ],
        },
      );
      (_, ping) = await call(
        'GET',
        '$base/api/v1/ping',
        token: token,
        headers: phone,
      );
      expect((ping['library'] as Map)['ops'], 0);
      final after = (await srv.snapshot())['library'] as Map;
      expect((after['failures'] as List).single['error'], 'Not a live list');
    });

    test('search finds every word; what waits survives a restart', () {
      final home = MaiAnHome('${tmp.path}/l2');
      seedPhone(home, withSmart());
      final l = LibraryLink(home);
      expect([for (final t in l.search('ana gam')) t['t']], ['Gamma Ray']);
      expect(l.search('  '), isEmpty);
      l.enqueue({'op': 'color', 'playlist': 2, 'color': '#123456'});
      l.enqueue({'op': 'refresh', 'playlist': 4});
      final again = LibraryLink(home);
      expect(again.playlists, hasLength(3));
      expect(
        again.playlists.firstWhere((p) => p['id'] == 2)['color'],
        '#123456',
      );
      expect(again.pending.single['op'], 'refresh');
      expect(again.cancel(again.pending.single['id'] as String), isTrue);
      expect(LibraryLink(home).pending, isEmpty);
    });
  });

  group('transfers', () {
    test('a download shows progress, the ack moves it to history', () async {
      final token = await pair();
      final f = File('${tmp.path}/song.flac')
        ..writeAsBytesSync(List.filled(300000, 7));
      await srv.queueTracks(
        [
          {'path': f.path, 'title': 'Song', 'artist': 'Art'},
        ],
        quality: 'original',
        precomputeDsp: false,
      );
      final (_, pend) = await call(
        'GET',
        '$base/api/v1/transfers/pending',
        token: token,
        headers: phone,
      );
      final t = (pend['transfers'] as List).single as Map;
      final c = HttpClient();
      final rq = await c.getUrl(Uri.parse('$base${t['stream_path']}'));
      rq.headers.set('authorization', 'Bearer $token');
      rq.headers.set('x-link-protocol', '3');
      final rs = await rq.close();
      expect(await rs.fold<int>(0, (n, b) => n + b.length), 300000);
      c.close();
      final live = srv.streaming[t['id']]!;
      expect(live['sent'], 300000);
      expect(live['done'], true);
      await call(
        'POST',
        '$base/api/v1/transfers/ack',
        token: token,
        headers: phone,
        json: {
          'ids': [t['id']],
        },
      );
      final s = await srv.snapshot();
      expect(s['pending'], isEmpty);
      expect(s['streaming'], isEmpty);
      final sent = (s['sent'] as List).single as Map;
      expect(sent['title'], 'Song');
      expect(sent['to'], 'Pixel 8');
      expect(sent['size'], 300000);

      // A record says "This phone" on the phone that wrote it, not here.
      DownloadHistory(srv.home.catalogue).record(
        DownloadRecord(
          id: 'r1',
          title: 'Song',
          artist: 'Art',
          kind: 'track',
          source: 'soulseek',
          deviceUid: 'nobody-known',
          deviceName: 'This phone',
          startedAt: 1,
          finishedAt: 2,
          outcome: DownloadOutcome.done,
        ),
      );
      final records = (await srv.snapshot())['download_history'] as List;
      expect((records.single as Map)['device_name'], 'A phone');

      // The Downloads page's Clear history takes these lists along, and
      // deletes no file.
      srv.clearDownloadHistory();
      final after = await srv.snapshot();
      expect(after['download_history'], isEmpty);
      expect(after['sent'], isEmpty);
      expect(after['received'], isEmpty);
      expect(srv.home.store.list('sent'), isEmpty);
      expect(f.existsSync(), isTrue);
    });
  });
}
