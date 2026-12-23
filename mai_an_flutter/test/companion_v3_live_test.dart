// Companion v3: the live link. The phone opens one WebSocket to the Mac and
// the Mac pokes it when something waits, so a transfer or a playlist edit
// made on the Mac reaches the phone in about a second, not at the next
// heartbeat. The second group runs the real Mac program (../mai_an_mac).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/companion_library.dart';
import 'package:flutter/foundation.dart';
import 'package:mai_an_lab/player/playback_backend.dart' show Repeat;
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/sync/library_sync.dart';
import 'package:mai_an_lab/sync/live_link.dart';
import 'package:mai_an_lab/sync/now_share.dart';
import 'package:mai_an_lab/sync/queue_share.dart';
import 'package:mai_an_lab/sync/rpc.dart';
import 'package:mai_an_lab/player/play_queue.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';

import 'sync_fakes.dart';

class _Host implements SyncHost {
  final prefs = <String, Object?>{};
  final q = FakeTransferQueue();
  late CompanionSyncManager manager;

  @override
  Object? pref(String key) => prefs[key];
  @override
  Future<void> savePref(String key, Object? value) async => prefs[key] = value;
  @override
  bool inBackground = false;
  @override
  void snack(String text, {SyncIcon? icon, bool red = false}) {}
  @override
  void showPinPrompt(PinPrompt prompt) {}
  @override
  void dismissPinPrompt(PinPrompt prompt) => manager.pinPromptClosed(prompt);
  @override
  void showTransferPrompt(TransferPrompt prompt) {}
  @override
  void dismissTransferPrompt(TransferPrompt prompt) =>
      manager.transferPromptClosed(prompt);
  @override
  TransferQueue? get queue => q;
}

class _Player extends ChangeNotifier implements RemotePlayer {
  @override
  QueueEntry? nowPlaying = QueueEntry({
    'path': '/m/a.flac',
    'track_title': 'Alpha',
    'artist_name': 'Ana',
    'album_title': 'One',
  });
  @override
  bool playing = true;
  @override
  bool get shuffle => false;
  @override
  Repeat get repeat => Repeat.none;
  @override
  Duration get position => const Duration(seconds: 30);
  @override
  Duration get duration => const Duration(seconds: 200);
  @override
  String? get art => null;
  @override
  final ValueNotifier<Duration> positionTicks = ValueNotifier(Duration.zero);
  @override
  void play() {}
  @override
  void pause() {}
  @override
  void toggle() {
    playing = !playing;
    notifyListeners();
  }

  @override
  void next() {}
  @override
  void previous() {}
  @override
  void seek(Duration to) {}
  @override
  void toggleShuffle() {}
  @override
  bool get autoplay => false;
  @override
  String? get autoplayGenre => null;
  @override
  bool get onRoute => false;
  @override
  double get loudnessBoost => 0.0;
  @override
  void setAutoplay(bool on) {}
  @override
  Future<bool> startRadio(String path) async => true;
  @override
  void cycleRepeat() {}
}

/// A play queue for the Mac's queue drawer (only what the test uses).
class _Queue extends ChangeNotifier implements RemoteQueue {
  _Queue() {
    q.set([
      for (final t in ['Alpha', 'Beta', 'Gamma'])
        QueueEntry({'path': '/m/$t.flac', 'track_title': t}),
    ]);
  }
  final q = PlayQueue();
  @override
  List<QueueEntry> get rows => q.entries;
  @override
  int get current => q.currentIndex;
  @override
  bool get shuffle => false;
  @override
  int get orderHash => 0;
  @override
  List<(int, QueueEntry)> upcoming() => q.upcoming(const []);
  @override
  void removeAt(int index) {
    q.removeAt(index);
    notifyListeners();
  }

  @override
  void playAt(int index) {}
  @override
  void move(int from, int to) {}
  @override
  void insertNext(List<QueueEntry> rows) {}
  @override
  void addLast(List<QueueEntry> rows) {}
  @override
  void removeIndices(List<int> indices) {}
  @override
  void replaceWith(List<QueueEntry> rows, int start) {}
  @override
  Future<Map<String, QueueEntry>> lookup(List<String> paths) async => {};
}

Future<void> _until(
  bool Function() cond, {
  Duration within = const Duration(seconds: 5),
  String? reason,
}) async {
  final sw = Stopwatch()..start();
  while (!cond()) {
    if (sw.elapsed > within) fail(reason ?? 'timed out after $within');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

const _fast = [Duration(milliseconds: 50), Duration(milliseconds: 100)];

void main() {
  setUp(() => NotificationBridge.instance = RecordingBridge());

  group('LiveLink', () {
    late HttpServer server;
    late List<WebSocket> sockets;
    late List<Map<String, Object?>> got;

    Future<void> serve() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        if (req.headers.value('authorization') != 'Bearer tok') {
          req.response.statusCode = 401;
          await req.response.close();
          return;
        }
        final ws = await WebSocketTransformer.upgrade(req);
        sockets.add(ws);
        ws.add(jsonEncode({'t': 'hello', 'v': 1}));
        ws.listen((d) {
          if (d is String) got.add(jsonDecode(d) as Map<String, Object?>);
        });
      });
    }

    setUp(() async {
      sockets = [];
      got = [];
      await serve();
    });
    tearDown(() => server.close(force: true));

    test('a goodbye with its reason; stopping there ends it', () async {
      final whys = <String>[];
      final states = <bool>[];
      late final LiveLink l;
      l = LiveLink(
        url: 'ws://127.0.0.1:${server.port}/api/v1/live',
        headers: {'Authorization': 'Bearer tok'},
        onFrame: (_) {},
        onState: (up, {required reconnected}) => states.add(up),
        onGoodbye: (why) {
          whys.add(why);
          if (why == 'sleep') l.stop();
        },
        backoff: _fast,
      )..start();
      await _until(() => l.up);
      await sockets.last.close(1000, 'quit');
      await _until(() => whys.length == 1 && sockets.length == 2 && l.up);
      await sockets.last.close(1000, 'sleep');
      await _until(() => whys.length == 2);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(whys, ['quit', 'sleep']);
      expect(sockets, hasLength(2), reason: 'not dialled again');
      expect(l.retryPending, isFalse);
      expect(states, [true, false, true, false]);
    });

    test('hello, a poke, a drop, a reconnect, then stop', () async {
      final frames = <Map<String, Object?>>[];
      final states = <String>[];
      final l = LiveLink(
        url: 'ws://127.0.0.1:${server.port}/api/v1/live',
        headers: {'Authorization': 'Bearer tok'},
        onFrame: frames.add,
        onState: (up, {required reconnected}) =>
            states.add('${up ? 'up' : 'down'}${reconnected ? '+' : ''}'),
        backoff: _fast,
      )..start();
      await _until(() => states.isNotEmpty);
      expect(states, ['up']);
      expect(l.up, isTrue);
      sockets.single.add(jsonEncode({'t': 'poke', 'what': 'library'}));
      await _until(() => frames.isNotEmpty);
      expect(frames.single, {'t': 'poke', 'what': 'library'});

      // The Mac drops the socket: down, then back with "reconnected".
      await sockets.single.close();
      await _until(() => states.length == 3);
      expect(states, ['up', 'down', 'up+']);

      await l.stop();
      expect(l.up, isFalse);
      expect(l.retryPending, isFalse);
      expect(states.last, 'down');
    });

    test('says whether the network is metered: in its hello, then on '
        'change (5.3)', () async {
      var metered = true;
      final l = LiveLink(
        url: 'ws://127.0.0.1:${server.port}/api/v1/live',
        headers: {'Authorization': 'Bearer tok'},
        metered: () => metered,
        reach: () => const {'v4': true, 'strict': false},
        onFrame: (_) {},
        backoff: _fast,
      )..start();
      await _until(() => got.any((f) => f['t'] == 'hello'));
      final hello = got.firstWhere((f) => f['t'] == 'hello');
      expect(hello['metered'], isTrue);
      // What the network lets through, for the computer's status line
      // (5.3 direct first): facts, no address.
      expect(hello['reach'], {'v4': true, 'strict': false});
      metered = false;
      l.sendNet(metered: false);
      await _until(() => got.any((f) => f['t'] == 'net'));
      expect(got.lastWhere((f) => f['t'] == 'net'), {
        't': 'net',
        'metered': false,
        'reach': {'v4': true, 'strict': false},
      });
      await l.stop();
    });

    test('stop tells the Mac why, in the close frame (A7)', () async {
      final l = LiveLink(
        url: 'ws://127.0.0.1:${server.port}/api/v1/live',
        headers: {'Authorization': 'Bearer tok'},
        onFrame: (_) {},
        backoff: _fast,
      )..start();
      await _until(() => l.up);
      await l.stop('reachable-off:timer');
      final ws = sockets.single;
      await ws.done.timeout(const Duration(seconds: 2));
      expect(ws.closeCode, 1000);
      expect(ws.closeReason, 'reachable-off:timer');
    });

    test('a Mac that is gone: backoff, and stop leaves no timer', () async {
      final port = server.port;
      await server.close(force: true);
      var attempts = 0;
      final l = LiveLink(
        url: 'ws://127.0.0.1:$port/api/v1/live',
        headers: const {},
        onFrame: (_) {},
        connect: (url, h) {
          attempts++;
          return WebSocket.connect(url, headers: h);
        },
        backoff: _fast,
      )..start();
      await _until(() => attempts >= 3);
      expect(l.retryPending || attempts >= 3, isTrue);
      await l.stop();
      final n = attempts;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(attempts, n, reason: 'no retry after stop');
      expect(l.retryPending, isFalse);
    });

    test('a refused token keeps retrying quietly, never "up"', () async {
      var states = 0;
      final l = LiveLink(
        url: 'ws://127.0.0.1:${server.port}/api/v1/live',
        headers: {'Authorization': 'Bearer wrong'},
        onFrame: (_) {},
        onState: (_, {required reconnected}) => states++,
        backoff: _fast,
      )..start();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(states, 0);
      expect(l.up, isFalse);
      await l.stop();
    });
  });

  group('the manager', () {
    test('a Mac without `live` (older) gets no socket', () async {
      final mac = FakeMac()..host = '127.0.0.1';
      final host = _Host()
        ..prefs['companion_sync_enabled'] = true
        ..prefs['companion_paired_token'] = 'tok';
      final m = host.manager = CompanionSyncManager(
        host,
        clientFactory: (h, p, t, n) => FakeCompanionClient(mac, h, p, t),
        listenerFactory: (f) => FakeListener(f, []),
        usbPort: mac.port,
      );
      await m.start();
      await _until(() => m.isConnected);
      expect(m.liveLink, isNull);
      await m.stop();
      m.dispose();
    });
  });

  group('with the real Mac program', () {
    final canRun = Directory('../mai_an_mac').existsSync();
    late Directory dir;
    late LibraryRepository repo;
    Process? proc;
    late int port, uiPort;
    final out = StringBuffer();

    setUp(() async {
      if (!canRun) return;
      dir = Directory.systemTemp.createTempSync('companion_v3');
      repo = await LibraryRepository.open(
        '${dir.path}/library.db',
        writable: true,
        fletSeed: [
          ("INSERT INTO artists (id, name) VALUES (1, 'Ana')", const []),
          (
            "INSERT INTO albums (id, artist_id, title) VALUES (1, 1, 'One')",
            const [],
          ),
          (
            'INSERT INTO tracks (id, album_id, title, track_num, path, '
                "duration, format) VALUES (1, 1, 'Alpha', 1, '/m/a.flac', 200, "
                "'flac')",
            const [],
          ),
        ],
      );
      await repo.createPlaylist('Calm');
      out.clear();
      proc = await Process.start('dart', [
        'run',
        'cli/maian.dart',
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
        '${dir.path}/mac',
        '--receive-dir',
        '${dir.path}/recv',
      ], workingDirectory: '../mai_an_mac');
      proc!.stdout.transform(utf8.decoder).listen(out.write);
      proc!.stderr.transform(utf8.decoder).listen(out.write);
      await _until(
        () => out.toString().contains('Waiting for the phone'),
        within: const Duration(seconds: 60),
        reason: 'maian did not start:\n$out',
      );
      uiPort = int.parse(File('${dir.path}/mac/ui.port').readAsStringSync());
      port = (await _state(uiPort))['port']! as int;
    });

    tearDown(() async {
      if (!canRun) return;
      proc?.kill(ProcessSignal.sigint);
      await proc?.exitCode.timeout(
        const Duration(seconds: 10),
        onTimeout: () {
          proc?.kill(ProcessSignal.sigkill);
          return -1;
        },
      );
      await repo.close();
      dir.deleteSync(recursive: true);
    });

    test(
      'a track and a playlist edit from the Mac arrive within a second; '
      'a Mac that quits leaves no zombie link',
      () async {
        final token = await CompanionClient(
          '127.0.0.1',
          port: port,
          deviceName: 'Pixel 8',
        ).pair('4821');
        final host = _Host()
          ..prefs['companion_sync_enabled'] = true
          ..prefs['companion_paired_token'] = token;
        final m = host.manager = CompanionSyncManager(
          host,
          listenerFactory: (f) => FakeListener(f, []),
          deviceName: () async => 'Pixel 8',
          usbPort: port,
          liveBackoff: _fast,
        );
        m.librarySync = LibrarySyncer(
          repository: () => repo,
          deviceName: () async => 'Pixel 8',
          onChanged: () async {},
        );
        m.companionLibrary = RepoCompanionLibrary(
          repository: () => repo,
          onPlaylistsChanged: () {},
          device: () async => {'model': 'Pixel 8'},
        );
        final player = _Player();
        m.nowShare = NowShare(player);
        final queue = _Queue();
        m.queueShare = QueueShare(queue);
        await m.start();
        await _until(() => m.isLive, reason: 'no live link:\n$out');
        // The first share: the Mac learns the playlists.
        for (var i = 0; i < 100; i++) {
          final lib = (await _state(uiPort))['library'] as Map;
          if (lib['tracks'] == 1) break;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(((await _state(uiPort))['live'] as Map)['up'], isTrue);

        // Low power switched on the page: the phone's switch follows at once;
        // the phone turns it off again.
        expect(m.computerLowPower, isFalse);
        await _post(uiPort, '/api/service', {'name': 'low_power', 'on': true});
        await _until(
          () => m.computerLowPower == true,
          within: const Duration(seconds: 3),
          reason: 'low power was not followed',
        );
        expect(await m.setComputerLowPower(false), isNull);
        expect(
          ((await _state(uiPort))['services'] as Map)['low_power'],
          isFalse,
        );

        // A track dropped on the Mac: the phone starts on it at once.
        final f = File('${dir.path}/song.flac')..writeAsBytesSync([1, 2, 3]);
        var sw = Stopwatch()..start();
        await _post(uiPort, '/api/send', {
          'paths': [f.path],
          'quality': 'original',
          'dsp': false,
          'wait': true,
        });
        await _until(
          () => host.q.items.isNotEmpty,
          within: const Duration(seconds: 3),
          reason: 'the transfer was not picked up',
        );
        expect(sw.elapsedMilliseconds, lessThan(1500));
        expect(host.q.items.single['title'], 'song');

        // A rename on the Mac's page: the Mac's own edit, which the poke
        // sends over at once.
        final macCalm =
            (((await _state(uiPort))['library'] as Map)['playlists'] as List)
                .cast<Map<String, Object?>>()
                .firstWhere((p) => p['name'] == 'Calm');
        sw = Stopwatch()..start();
        await _post(uiPort, '/api/library/op', {
          'op': 'rename',
          'playlist': macCalm['id'],
          'name': 'Evening',
        });
        String? name;
        while (sw.elapsed < const Duration(seconds: 3)) {
          name = (await repo.allPlaylists('name')).single.name;
          if (name == 'Evening') break;
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        expect(name, 'Evening');
        expect(sw.elapsedMilliseconds, lessThan(1500));

        // Now playing reaches the Mac; its pause button reaches the player.
        Map<String, Object?>? now;
        for (var i = 0; i < 100 && now == null; i++) {
          now = (await _state(uiPort))['now'] as Map<String, Object?>?;
          if (now == null) {
            await Future<void>.delayed(const Duration(milliseconds: 30));
          }
        }
        expect(now?['title'], 'Alpha');
        expect(now?['playing'], isTrue);
        await _post(uiPort, '/api/now/cmd', {'op': 'toggle'});
        expect(player.playing, isFalse);
        sw = Stopwatch()..start();
        while (sw.elapsed < const Duration(seconds: 2)) {
          now = (await _state(uiPort))['now'] as Map<String, Object?>?;
          if (now?['playing'] == false) break;
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        expect(now?['playing'], isFalse);

        // The queue reaches the Mac; a Remove in its drawer reaches it back.
        Map<String, Object?>? qs;
        for (var i = 0; i < 100 && qs == null; i++) {
          qs = (await _state(uiPort))['queue'] as Map<String, Object?>?;
          if (qs == null) {
            await Future<void>.delayed(const Duration(milliseconds: 30));
          }
        }
        expect(qs?['total'], 3);
        await _post(uiPort, '/api/now/cmd', {
          'op': 'remove',
          'index': 2,
          'path': '/m/Gamma.flac',
          'rev': qs?['rev'],
        });
        expect([for (final r in queue.rows) r.title], ['Alpha', 'Beta']);
        sw = Stopwatch()..start();
        while (sw.elapsed < const Duration(seconds: 2)) {
          qs = (await _state(uiPort))['queue'] as Map<String, Object?>?;
          if (qs?['total'] == 2) break;
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        expect(qs?['total'], 2);

        // The Mac quits: the link drops and retries with backoff, the
        // heartbeat stays in charge of the connection, and stopping the
        // manager leaves nothing running.
        final link = m.liveLink!;
        proc!.kill(ProcessSignal.sigkill);
        await proc!.exitCode;
        proc = null;
        await _until(() => !m.isLive);
        expect(link.running, isTrue);
        expect(m.isConnected, isTrue, reason: 'only the heartbeat decides');
        await m.stop();
        expect(m.liveLink, isNull);
        expect(link.running, isFalse);
        expect(link.retryPending, isFalse);
        m.dispose();
      },
      skip: canRun ? false : 'needs ../mai_an_mac',
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'moving to another path: the new link comes up before the old one '
      'goes, so the Mac never sees the phone leave',
      () async {
        final token = await CompanionClient(
          '127.0.0.1',
          port: port,
          deviceName: 'Pixel 8',
        ).pair('4821');
        final host = _Host()
          ..prefs['companion_sync_enabled'] = true
          ..prefs['companion_paired_token'] = token;
        final m = host.manager = CompanionSyncManager(
          host,
          listenerFactory: (f) => FakeListener(f, []),
          deviceName: () async => 'Pixel 8',
          usbPort: port,
          liveBackoff: _fast,
        );
        await m.start();
        await _until(() => m.isLive, reason: 'no live link:\n$out');
        final first = m.liveLink!;
        // Another way to the same Mac (as the cable, Wi-Fi or the relay
        // would be): the session moves.
        var sampling = true, downs = 0;
        final watch = () async {
          while (sampling) {
            final live = (await _state(uiPort))['live'] as Map;
            if (live['up'] != true) downs++;
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        }();
        await m.handleDiscoveredServer({
          'ip': 'localhost',
          'port': port,
        }, wait: true);
        expect(m.client!.host, 'localhost');
        await _until(() => !first.running && m.isLive);
        expect(identical(m.liveLink, first), isFalse);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        sampling = false;
        await watch;
        expect(downs, 0, reason: 'the Mac saw no live link');
        expect(out.toString(), isNot(contains('Live link down')));
        await m.stop();
        m.dispose();
      },
      skip: canRun ? false : 'needs ../mai_an_mac',
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      '6c: an artist rename on the phone reaches the Mac in under a second; '
      'a Mac that was down catches up; a wipe resyncs',
      () async {
        final token = await CompanionClient(
          '127.0.0.1',
          port: port,
          deviceName: 'Pixel 8',
        ).pair('4821');
        final host = _Host()
          ..prefs['companion_sync_enabled'] = true
          ..prefs['companion_paired_token'] = token;
        final m = host.manager = CompanionSyncManager(
          host,
          listenerFactory: (f) => FakeListener(f, []),
          deviceName: () async => 'Pixel 8',
          usbPort: port,
          liveBackoff: _fast,
        );
        m.librarySync = LibrarySyncer(
          repository: () => repo,
          deviceName: () async => 'Pixel 8',
          onChanged: () async {},
        );
        m.companionLibrary = RepoCompanionLibrary(
          repository: () => repo,
          onPlaylistsChanged: () {},
          device: () async => {'model': 'Pixel 8'},
        );
        await m.start();
        Future<Map<String, Object?>> lib() async =>
            (await _state(uiPort))['library'] as Map<String, Object?>;
        Future<void> untilLib(
          bool Function(Map<String, Object?>) ok, {
          Duration within = const Duration(seconds: 5),
        }) async {
          final sw = Stopwatch()..start();
          while (sw.elapsed < within) {
            if (ok(await lib())) return;
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          fail('the Mac never got there: ${await lib()}\n$out');
        }

        // The first round brings the Mac the phone's songs.
        await untilLib((l) => l['tracks'] == 1);

        // Same length as before, so the old fingerprint missed it.
        final sw = Stopwatch()..start();
        await repo.debugExecute([
          ("UPDATE songs SET artist = 'Anx'", const []),
        ]);
        while (sw.elapsed < const Duration(seconds: 3)) {
          final r = await _get(uiPort, '/api/library/search?q=anx');
          if ((r['tracks'] as List).isNotEmpty) break;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(sw.elapsedMilliseconds, lessThan(1000));
        final row =
            ((await _get(uiPort, '/api/library/search?q=anx'))['tracks']
                        as List)
                    .single
                as Map;
        expect(row['a'], 'Anx');

        // A play is copied too.
        await repo.debugExecute([
          (
            'INSERT INTO plays (song_id, at, event) SELECT song_id, 1000, '
                "'completed' FROM files WHERE path = '/m/a.flac'",
            const [],
          ),
        ]);
        await untilLib((l) => l['plays'] == 1);

        // The Mac goes away; edits pile up here; it comes back on the same
        // port and home, and the heartbeat brings it up to date.
        proc!.kill(ProcessSignal.sigkill);
        await proc!.exitCode;
        await _until(() => !m.isConnected, within: const Duration(seconds: 30));
        final pid = await repo.createPlaylist('Later');
        await repo.addTracksToPlaylist(pid, ['/m/a.flac']);
        await repo.debugExecute([
          (
            "UPDATE songs SET title = 'Alpha 2' WHERE id = "
                '(SELECT song_id FROM files WHERE id = 1)',
            const [],
          ),
        ]);
        out.clear();
        proc = await Process.start('dart', [
          'run',
          'cli/maian.dart',
          'serve',
          '--no-open',
          '--no-notify',
          '--no-announce',
          '--no-usb',
          '--no-trust-loopback',
          '--port',
          '$port',
          '--ui-port',
          '0',
          '--udp-port',
          '0',
          '--pin',
          '4821',
          '--home',
          '${dir.path}/mac',
          '--receive-dir',
          '${dir.path}/recv',
        ], workingDirectory: '../mai_an_mac');
        proc!.stdout.transform(utf8.decoder).listen(out.write);
        proc!.stderr.transform(utf8.decoder).listen(out.write);
        await _until(
          () => out.toString().contains('Waiting for the phone'),
          within: const Duration(seconds: 60),
          reason: 'maian did not restart:\n$out',
        );
        uiPort = int.parse(File('${dir.path}/mac/ui.port').readAsStringSync());
        await m.stop();
        await m.start();
        await untilLib(
          (l) => (l['playlists'] as List).any((p) => p['name'] == 'Later'),
          within: const Duration(seconds: 20),
        );
        final later = await _get(uiPort, '/api/library/search?q=alpha');
        expect((later['tracks'] as List).single['t'], 'Alpha 2');
        expect((await lib())['plays'], 1);

        // A wipe deletes every song, and a delete anywhere is a delete
        // everywhere (Stage D decides what the Settings button should say
        // about that): the Mac's copy empties too, plays with it.
        await repo.wipeDatabase();
        await untilLib((l) => l['tracks'] == 0 && l['plays'] == 0);

        await m.stop();
        m.dispose();
      },
      skip: canRun ? false : 'needs ../mai_an_mac',
      timeout: const Timeout(Duration(minutes: 3)),
    );

    test(
      'B1: RPC calls, capabilities, audit log and blob handles round-trip with the real Mac',
      () async {
        final token = await CompanionClient(
          '127.0.0.1',
          port: port,
          deviceName: 'Pixel 8',
        ).pair('4821');
        final host = _Host()
          ..prefs['companion_sync_enabled'] = true
          ..prefs['companion_paired_token'] = token;
        final m = host.manager = CompanionSyncManager(
          host,
          listenerFactory: (f) => FakeListener(f, []),
          deviceName: () async => 'Pixel 8',
          usbPort: port,
          liveBackoff: _fast,
        );
        m.rpc.register(
          RpcMethod(
            name: 'demo.write',
            mutates: true,
            summarize: (p) => 'v=${p['v']}',
            handler: (p, _) => {'echo': p['v']},
          ),
        );
        await m.start();
        await _until(() => m.isLive, reason: 'no live link:\n$out');

        // Mac snapshot advertises phone's RPC methods.
        Map<Object?, Object?>? can;
        for (var i = 0; i < 60; i++) {
          final live = (await _state(uiPort))['live'] as Map<Object?, Object?>;
          can = live['can'] as Map<Object?, Object?>?;
          if (can != null && can['demo.write'] == 1) break;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(can?['demo.write'], 1);

        // UI calls RPC method on the real phone manager.
        final res = await _postJson(uiPort, '/api/rpc/call', {
          'method': 'demo.write',
          'params': {'v': 'hello'},
        });
        expect(res, {
          'ok': true,
          'data': {'echo': 'hello'},
        });

        // Audit log recorded the mutating call and exposes it via audit.list.
        final audit = await _postJson(uiPort, '/api/rpc/call', {
          'method': 'audit.list',
          'params': {'limit': 5},
        });
        final entries = ((audit['data'] as Map)['entries'] as List);
        expect(entries.length, 1);
        expect((entries.single as Map)['m'], 'demo.write');
        expect((entries.single as Map)['summary'], 'v=hello');

        // Blob handle round-trip over REST.
        final up = await m.client!.uploadRpcBlob(
          utf8.encode('big payload'),
          contentType: 'text/plain',
        );
        final handle = up['handle'] as String;
        final got = await m.client!.downloadRpcBlob(handle);
        expect(utf8.decode(got), 'big payload');

        await m.stop();
        m.dispose();
      },
      skip: canRun ? false : 'needs ../mai_an_mac',
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}

Future<Map<String, Object?>> _get(int uiPort, String path) async {
  final http = HttpClient();
  try {
    final req = await http.getUrl(Uri.parse('http://127.0.0.1:$uiPort$path'));
    return jsonDecode(await utf8.decodeStream(await req.close()))
        as Map<String, Object?>;
  } finally {
    http.close();
  }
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

Future<void> _post(int uiPort, String path, Map<String, Object?> body) async {
  await _postJson(uiPort, path, body);
}

Future<Map<String, Object?>> _postJson(
  int uiPort,
  String path,
  Map<String, Object?> body,
) async {
  final http = HttpClient();
  try {
    final req = await http.postUrl(Uri.parse('http://127.0.0.1:$uiPort$path'));
    req.headers.set('x-maian', '1');
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(body));
    final r = await req.close();
    final text = await utf8.decodeStream(r);
    expect(r.statusCode, 200, reason: text);
    return jsonDecode(text) as Map<String, Object?>;
  } finally {
    http.close();
  }
}
