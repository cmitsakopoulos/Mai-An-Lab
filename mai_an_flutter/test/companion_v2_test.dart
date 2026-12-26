// What the phone gives the Mac besides the library (which travels by the
// library sync): health, and the playlist asks only this phone can do
// (smart, refresh, extend), applied here by playlist uid. The second group
// runs the real Mac program (../mai_an_mac) against the phone's real client.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/companion_library.dart';

Future<LibraryRepository> _seeded(String path) async {
  final repo = await LibraryRepository.open(
    path,
    writable: true,
    fletSeed: [
      (
        "INSERT INTO artists (id, name) VALUES (1, 'Ana'), (2, 'Ben')",
        const [],
      ),
      (
        "INSERT INTO albums (id, artist_id, title) VALUES (1, 1, 'One'), "
            "(2, 2, 'Two')",
        const [],
      ),
      (
        'INSERT INTO tracks (id, album_id, title, track_num, path, duration, '
            'format) VALUES '
            "(1, 1, 'Alpha', 1, '/m/a.flac', 200.4, 'flac'), "
            "(2, 2, 'Beta', 1, '/m/b.flac', 100, 'FLAC'), "
            "(3, 1, 'Gamma', 2, '/m/c.mp3', 300, 'mp3')",
        const [],
      ),
      (
        'INSERT INTO play_counts (track_path, features_version) VALUES '
            "('/m/a.flac', 5)",
        const [],
      ),
    ],
  );
  final road = await repo.createPlaylist('Road trip');
  await repo.updatePlaylist(road, color: '#FF8800');
  await repo.addTracksToPlaylist(road, ['/m/a.flac', '/m/b.flac']);
  await repo.createPlaylist('Calm');
  return repo;
}

void main() {
  late Directory dir;
  late LibraryRepository repo;
  late RepoCompanionLibrary lib;
  var reloads = 0;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('companion_v2');
    repo = await _seeded('${dir.path}/library.db');
    reloads = 0;
    lib = RepoCompanionLibrary(
      repository: () => repo,
      onPlaylistsChanged: () => reloads++,
      device: () async => {
        'battery_level': 64,
        'charging': false,
        'storage_free': 1000,
        'storage_total': 4000,
        'model': 'Pixel 8',
      },
    );
  });
  tearDown(() => dir.deleteSync(recursive: true));

  group('the phone side', () {
    test('health: the device and the library numbers', () async {
      final h = await lib.health();
      expect(h['battery'], {'level': 64, 'charging': false});
      expect(h['storage'], {'free': 1000, 'total': 4000});
      expect((h['device'] as Map)['model'], 'Pixel 8');
      final l = h['library'] as Map;
      expect(l['tracks'], 3);
      expect(l['albums'], 2);
      expect(l['artists'], 2);
      expect(l['playlists'], 2);
      expect(l['seconds'], 600);
      expect(l['formats'], {'flac': 2, 'mp3': 1});
      expect(l['analysed'], 1);
    });

    test('health from an iPhone: what DeviceHealth.swift reads, in the '
        "Android shape, with no keys iOS can't fill", () async {
      final iphone = RepoCompanionLibrary(
        repository: () => repo,
        device: () async => {
          'battery_level': 81,
          'charging': true,
          'storage_free': 2000,
          'storage_total': 8000,
          'mem_total': 8000000000,
          'mem_free': 3000000000,
          'power_save': false,
          'thermal': 1,
          'model': 'iPhone 16 Pro Max',
          'manufacturer': 'Apple',
        },
      );
      final h = await iphone.health();
      expect(h['battery'], {'level': 81, 'charging': true});
      expect(h['storage'], {'free': 2000, 'total': 8000});
      expect(h['device'], {
        'model': 'iPhone 16 Pro Max',
        'manufacturer': 'Apple',
        'mem_total': 8000000000,
        'mem_free': 3000000000,
        'power_save': false,
        'thermal': 1,
      });
    });

    test('smart playlists and refreshes, by uid', () async {
      final uids = await repo.read(playlistUidsJob);
      final road = (await repo.allPlaylists(
        'name',
      )).firstWhere((p) => p.name == 'Road trip');
      final roadUid = uids.entries.firstWhere((e) => e.value == road.id).key;
      final r = await lib.apply([
        {
          'id': 's1',
          'op': 'smart',
          'name': 'Fresh',
          'rule': {'kind': 'recentlyAdded', 'size': 2},
        },
        {
          'id': 's2',
          'op': 'smart',
          'name': 'Walk',
          'rule': {'kind': 'walk', 'seed': '/m/a.flac'},
        },
        {
          'id': 's3',
          'op': 'smart',
          'name': 'road trip',
          'rule': {'kind': 'recentlyAdded', 'size': 2},
        },
        {'id': 's4', 'op': 'refresh', 'uid': roadUid},
        {'id': 's5', 'op': 'refresh', 'uid': 'gone'},
        {'id': 's6', 'op': 'sort', 'uid': roadUid, 'by': 'title'},
      ]);
      expect(
        [for (final x in r) x['ok']],
        [true, false, false, false, false, false],
      );
      expect(r[2]['error'], contains('already a playlist'));
      expect(r[3]['error'], contains('not a smart playlist'));
      expect(r[4]['error'], contains('no longer on the phone'));
      expect(r[5]['error'], contains('doesn\'t know'));
      final byName = {
        for (final p in await repo.allPlaylists('name')) p.displayName: p,
      };
      expect(byName['Fresh']!.rule, contains('recentlyAdded'));
      expect((await repo.tracksInPlaylist(byName['Fresh']!.id)).length, 2);

      // A live rule, refilled and resized by the uid the Mac names it by.
      final freshUid = (await repo.read(
        playlistUidsJob,
      )).entries.firstWhere((e) => e.value == byName['Fresh']!.id).key;
      final r2 = await lib.apply([
        {'id': 'x1', 'op': 'refresh', 'uid': freshUid, 'size': 3},
        {'id': 'x2', 'op': 'extend', 'uid': freshUid},
      ]);
      expect([for (final x in r2) x['ok']], [true, false]);
      expect(r2[1]['error'], contains('Only a walk'));
      expect((await repo.tracksInPlaylist(byName['Fresh']!.id)).length, 3);
      expect(reloads, 2);
    });
  });

  group('with the real Mac program', () {
    final canRun = Directory('../mai_an_mac').existsSync();
    Process? proc;
    late String home;
    late int port, uiPort;
    final out = StringBuffer();

    setUp(() async {
      if (!canRun) return;
      home = '${dir.path}/mac';
      proc = await Process.start('dart', [
        'run',
        'test/maian_without_keychain.dart',
        'serve',
        '--no-open',
        '--no-notify',
        '--no-announce',
        '--no-usb',
        '--no-trust-loopback',
        '--port',
        '0',
        '--ui-port',
        '0',
        '--udp-port',
        '0',
        '--pin',
        '4821',
        '--home',
        home,
        '--receive-dir',
        '${dir.path}/recv',
        // Not this checkout's app: the state reads android/key.properties.
        '--flutter-project',
        '${dir.path}/app',
      ], workingDirectory: '../mai_an_mac');
      proc!.stdout.transform(utf8.decoder).listen(out.write);
      proc!.stderr.transform(utf8.decoder).listen(out.write);
      final sw = Stopwatch()..start();
      while (!out.toString().contains('Waiting for the phone')) {
        if (sw.elapsed > const Duration(seconds: 60)) {
          fail('maian did not start:\n$out');
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      expect('$out', contains('Phone app from  ${dir.path}/app\n'));
      uiPort = int.parse(File('$home/ui.port').readAsStringSync());
      port = (await _state(uiPort))['port']! as int;
    });

    tearDown(() async {
      proc?.kill(ProcessSignal.sigint);
      await proc?.exitCode.timeout(
        const Duration(seconds: 10),
        onTimeout: () {
          proc?.kill(ProcessSignal.sigkill);
          return -1;
        },
      );
    });

    test(
      'health reaches the page; a smart playlist asked for there is made here',
      () async {
        final c = CompanionClient(
          '127.0.0.1',
          port: port,
          deviceName: 'Pixel 8',
        );
        await c.pair('4821');
        var ping = await c.ping();
        expect((ping['library'] as Map)['ops'], 0);
        expect(ping['health_every'], 300);

        await c.postHealth(await lib.health());
        var state = await _state(uiPort);
        final health = (state['health'] as Map)['latest'] as Map;
        expect((health['battery'] as Map)['level'], 64);
        expect(((health['library'] as Map)['formats'] as Map)['mp3'], 1);

        // On the Mac's page: a smart playlist, which only the phone can fill.
        await _op(uiPort, {
          'op': 'smart',
          'name': 'Evening mix',
          'rule': {'kind': 'recentlyAdded', 'size': 2},
        });
        ping = await c.ping();
        expect((ping['library'] as Map)['ops'], 1);

        // The phone's heartbeat: pull, apply, ack.
        final ops = await c.libraryOps();
        final results = await lib.apply(ops);
        expect(results.single['ok'], isTrue, reason: '${results.single}');
        await c.ackLibraryOps(results);

        final pls = await repo.allPlaylists('name');
        expect([for (final p in pls) p.name], contains('Evening mix'));
        state = await _state(uiPort);
        expect((state['library'] as Map)['pending'], 0);
        ping = await c.ping();
        expect((ping['library'] as Map)['ops'], 0);
      },
      skip: canRun ? false : 'needs ../mai_an_mac',
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}

Future<Map<String, Object?>> _state(int uiPort) async {
  final http = HttpClient();
  try {
    final req = await http.getUrl(
      Uri.parse('http://127.0.0.1:$uiPort/api/state'),
    );
    return jsonDecode(await utf8.decodeStream(await req.close()))
        as Map<String, Object?>;
  } finally {
    http.close();
  }
}

Future<void> _op(int uiPort, Map<String, Object?> body) async {
  final http = HttpClient();
  try {
    final req = await http.postUrl(
      Uri.parse('http://127.0.0.1:$uiPort/api/library/op'),
    );
    req.headers.set('x-maian', '1');
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(body));
    final r = await req.close();
    expect(r.statusCode, 200, reason: await utf8.decodeStream(r));
  } finally {
    http.close();
  }
}
