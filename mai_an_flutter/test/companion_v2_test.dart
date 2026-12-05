// Companion v2: what the phone shares with the Mac (health, playlists) and
// the playlist edits made on the Mac, applied here. The second group runs
// the real Mac program (../mai_an_mac) against the phone's real client.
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

    test('the snapshot: playlists in order, the catalogue', () async {
      final s = await lib.snapshot();
      expect(s['rev'], await lib.rev());
      final pls = s['playlists'] as List;
      expect([for (final p in pls) p['name']], ['Calm', 'Road trip']);
      expect(pls[1]['paths'], ['/m/a.flac', '/m/b.flac']);
      expect(pls[1]['color'], '#FF8800');
      final tracks = s['tracks'] as List;
      expect(tracks, hasLength(3));
      expect(tracks.first, {
        'p': '/m/a.flac',
        't': 'Alpha',
        'a': 'Ana',
        'al': 'One',
        'd': 200,
        'f': 'flac',
        // The date it was added and its song's id: every track carries them.
        'ad': isA<num>(),
        'u': isA<String>(),
      });
    });

    test('the revision follows every playlist change', () async {
      final revs = <String>{await lib.rev()};
      Future<void> changed() async => expect(revs.add(await lib.rev()), isTrue);
      await repo.addTracksToPlaylist(2, ['/m/c.mp3']);
      await changed();
      await repo.movePlaylistTrack(1, 0, 1);
      await changed();
      await repo.updatePlaylist(2, name: 'Calmer');
      await changed();
      await repo.updatePlaylist(2, color: '#00FF00');
      await changed();
      await repo.removeTrackFromPlaylist(1, '/m/a.flac');
      await changed();
      expect(await lib.rev(), await lib.rev());
    });

    test('smart playlists, sorts and copies from the Mac', () async {
      final r = await lib.apply([
        {
          'id': 's1',
          'op': 'smart',
          'name': 'Fresh',
          'rule': {'kind': 'recentlyAdded', 'size': 2},
        },
        {'id': 's2', 'op': 'sort', 'playlist': 1, 'by': 'title'},
        {'id': 's3', 'op': 'sort', 'playlist': 1, 'by': 'reverse'},
        {'id': 's4', 'op': 'duplicate', 'playlist': 1},
        {
          'id': 's5',
          'op': 'smart',
          'name': 'Walk',
          'rule': {'kind': 'walk', 'seed': '/m/a.flac'},
        },
      ]);
      expect([for (final x in r) x['ok']], [true, true, true, true, false]);
      final byName = {
        for (final p in await repo.allPlaylists('name')) p.displayName: p,
      };
      expect(byName.keys, containsAll(['Fresh', 'Road trip copy']));
      expect(byName['Fresh']!.rule, contains('recentlyAdded'));
      expect(
        [for (final t in await repo.tracksInPlaylist(1)) t.path],
        ['/m/b.flac', '/m/a.flac'], // Alpha, Beta reversed
      );
      // A live smart playlist refuses hand edits until made plain.
      final fresh = byName['Fresh']!.id;
      final r2 = await lib.apply([
        {
          'id': 'x1',
          'op': 'add',
          'playlist': fresh,
          'paths': ['/m/c.mp3'],
        },
        {'id': 'x2', 'op': 'refresh', 'playlist': fresh, 'size': 3},
        {'id': 'x3', 'op': 'plain', 'playlist': fresh},
        {'id': 'x4', 'op': 'remove', 'playlist': fresh, 'path': '/m/a.flac'},
      ]);
      expect([for (final x in r2) x['ok']], [false, true, true, true]);
      expect(r2.first['error'], contains('smart playlist'));
      expect((await repo.tracksInPlaylist(fresh)).length, 2);
      // The rule travels to the Mac with the playlist.
      final snap = await lib.snapshot();
      final wire = (snap['playlists'] as List).cast<Map<String, Object?>>();
      expect(wire.any((p) => p.containsKey('smart')), isFalse); // made plain
    });

    test('the Mac\'s edits apply in order; bad ones are refused', () async {
      final r = await lib.apply([
        {'id': 'e1', 'op': 'rename', 'playlist': 2, 'name': 'Calmer'},
        {
          'id': 'e2',
          'op': 'add',
          'playlist': 2,
          'paths': ['/m/c.mp3', '/x'],
        },
        {
          'id': 'e3',
          'op': 'order',
          'playlist': 1,
          'paths': ['/m/b.flac', '/gone', '/m/a.flac'],
        },
        {
          'id': 'e4',
          'op': 'create',
          'name': 'Fresh',
          'color': '#00FF00',
          'paths': ['/m/b.flac'],
        },
        {'id': 'e5', 'op': 'create', 'name': 'fresh'},
        {'id': 'e6', 'op': 'delete', 'playlist': 2, 'name': 'Calm'},
        {'id': 'e7', 'op': 'color', 'playlist': 99, 'color': '#000000'},
        {'id': 'e8', 'op': 'explode'},
        {'id': 'e9', 'op': 'remove', 'playlist': 1, 'path': '/m/a.flac'},
      ]);
      expect(
        [for (final x in r) x['ok']],
        [true, true, true, true, false, false, false, false, true],
      );
      expect(r[5]['error'], contains('renamed on the phone'));
      expect(reloads, 1);
      final s = await lib.snapshot();
      final pls = {for (final p in s['playlists'] as List) p['name']: p};
      expect(pls.keys, ['Calmer', 'Fresh', 'Road trip']);
      expect(pls['Calmer']!['paths'], ['/m/c.mp3']);
      expect(pls['Fresh']!['paths'], ['/m/b.flac']);
      expect(pls['Fresh']!['color'], '#00FF00');
      expect(pls['Road trip']!['paths'], ['/m/b.flac']);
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
        'cli/maian.dart',
        'serve',
        '--no-open',
        '--no-notify',
        '--no-announce',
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
      'health and playlists reach the page; an edit made there comes back',
      () async {
        final c = CompanionClient(
          '127.0.0.1',
          port: port,
          deviceName: 'Pixel 8',
        );
        await c.pair('4821');
        var ping = await c.ping();
        // The v2 path (an old phone: snapshots by revision); the delta
        // keys are for phones with a change log.
        expect(ping['library'], {
          'rev': '',
          'ops': 0,
          'delta': 1,
          'epoch': '',
          'seq': 0,
        });
        expect(ping['health_every'], 300);

        await c.postHealth(await lib.health());
        await c.postLibrarySnapshot(await lib.snapshot());
        var state = await _state(uiPort);
        final health = (state['health'] as Map)['latest'] as Map;
        expect((health['battery'] as Map)['level'], 64);
        expect(((health['library'] as Map)['formats'] as Map)['mp3'], 1);
        var mac = state['library'] as Map;
        expect(mac['tracks'], 3);
        ping = await c.ping();
        expect((ping['library'] as Map)['rev'], await lib.rev());

        // On the Mac's page: rename Calm, add a track to it.
        await _op(uiPort, {'op': 'rename', 'playlist': 2, 'name': 'Evening'});
        await _op(uiPort, {
          'op': 'add',
          'playlist': 2,
          'paths': ['/m/c.mp3'],
        });
        ping = await c.ping();
        expect((ping['library'] as Map)['ops'], 2);

        // The phone's heartbeat: pull, apply, ack, resend.
        final ops = await c.libraryOps();
        final results = await lib.apply(ops);
        await c.ackLibraryOps(results);
        await c.postLibrarySnapshot(await lib.snapshot());

        final pls = await repo.allPlaylists('name');
        expect([for (final p in pls) p.name], ['Evening', 'Road trip']);
        state = await _state(uiPort);
        mac = state['library'] as Map;
        expect(mac['pending'], 0);
        final evening = (mac['playlists'] as List).firstWhere(
          (p) => p['name'] == 'Evening',
        );
        expect(evening['count'], 1);
        expect(evening['waiting'], 0);
        ping = await c.ping();
        expect(ping['library'], {
          'rev': await lib.rev(),
          'ops': 0,
          'delta': 1,
          'epoch': '',
          'seq': 0,
        });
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
