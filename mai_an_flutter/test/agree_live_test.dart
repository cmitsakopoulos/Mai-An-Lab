// Do the phone and the Companion agree on what plays? The phone's real
// player, handover and live link against the real Companion program and its
// page's real scripts (test/agree/page.mjs). Only the sound is fake.
//
// Every step presses one button on one of the two, then both must say the
// same. AGREE_SEEDS / AGREE_STEPS: how many random walks, and how long.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/song_fork.dart';
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/stations/station.dart';
import 'package:mai_an_lab/stations/alternatives.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/autoplay.dart';
import 'package:mai_an_lab/player/computer_remote.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/song_routes.dart';
import 'package:mai_an_lab/player/ui/player_transport.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/companion_library.dart';
import 'package:mai_an_lab/sync/library_sync.dart';
import 'package:mai_an_lab/sync/now_share.dart';
import 'package:mai_an_lab/sync/queue_share.dart';
import 'package:mai_an_lab/sync/routes_rpc.dart';
import 'package:mai_an_lab/sync/rpc.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';

import 'fake_backend.dart';
import 'sync_fakes.dart';

/// Which walks a file of its own starts at, to walk several at once.
var walkFrom = 0;

const _songs = 60;
String _path(int i) => '/m/s$i.flac';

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

/// Plays by the clock.
class _Clocked extends FakeBackend {
  final _run = Stopwatch();
  @override
  Duration? get duration => const Duration(seconds: 200);
  @override
  Duration get position => super.position + _run.elapsed;
  @override
  set position(Duration to) {
    super.position = to;
    _run.reset();
  }

  @override
  set playing(bool on) {
    super.playing = on;
    on ? _run.start() : _run.stop();
  }
}

class _Station implements StationHandle {
  _Station(this.used);
  final Set<String> used;
  @override
  String? get flavour => 'Rock';
  @override
  List<String> take(int n) {
    final out = [
      for (var i = 30; i < _songs; i++) _path(i),
    ].where((p) => !used.contains(p)).take(n).toList();
    used.addAll(out);
    return out;
  }

  @override
  void exclude(Iterable<String> paths) => used.addAll(paths);
  @override
  void accept(String path) {}
  @override
  void reject(Iterable<String> paths) => used.addAll(paths);
  @override
  void forgive(Iterable<String> paths) {}
}

class _Stations extends ChangeNotifier implements AutoPlayLibrary {
  _Stations(this.repo);
  final LibraryRepository repo;
  @override
  bool get stationsAvailable => true;
  @override
  Future<bool> hasCurrentFeatures(String path) async => true;
  @override
  Future<List<String>> recentPaths(int limit) async => const [];
  @override
  Future<Map<String, Track>> tracksBrief(List<String> paths) =>
      repo.tracksBrief(paths);
  @override
  Future<StationHandle?> openStation(
    String seed, {
    required Set<String> avoid,
    required bool focused,
    required int maxPerArtist,
    required int maxPerAlbum,
    required int window,
  }) async => _Station({...avoid, seed});
  @override
  Future<List<Alternative>> alternatives(
    String seed, {
    required Set<String> avoid,
  }) async => [
    (label: 'Jazz', paths: [for (var i = 10; i < 15; i++) _path(i)]),
    (label: 'Calmer', paths: [for (var i = 20; i < 25; i++) _path(i)]),
  ];
}

/// The page's scripts in Node.
class _Page {
  _Page(this._proc) {
    _proc.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(
      (line) {
        if (!line.startsWith('@')) return log.writeln(line);
        final m = jsonDecode(line.substring(1)) as Map<String, Object?>;
        final c = _asked.remove(m['id']);
        if (m['error'] case final e?) {
          c?.completeError(StateError('$e'));
        } else {
          c?.complete(m['ok']);
        }
      },
    );
    _proc.stderr.transform(utf8.decoder).listen(log.write);
    _asked[0] = ready;
  }
  final Process _proc;
  final log = StringBuffer();
  final ready = Completer<Object?>();
  final _asked = <int, Completer<Object?>>{};
  var _id = 0;

  Future<Object?> run(String js) {
    final c = _asked[++_id] = Completer();
    _proc.stdin.writeln(jsonEncode({'id': _id, 'js': js}));
    return c.future.timeout(
      const Duration(seconds: 20),
      onTimeout: () => throw StateError('The page never finished: $js\n$log'),
    );
  }

  Future<Map<String, Object?>> shows() async =>
      (await run('return shows()'))! as Map<String, Object?>;
}

void main() {
  final canRun =
      Directory('../mai_an_mac').existsSync() &&
      Process.runSync('which', ['node']).exitCode == 0;
  final seeds = int.parse(Platform.environment['AGREE_SEEDS'] ?? '2');
  final steps = int.parse(Platform.environment['AGREE_STEPS'] ?? '25');
  final first =
      walkFrom + int.parse(Platform.environment['AGREE_FIRST'] ?? '1');

  late Directory dir;
  late LibraryRepository repo;
  late Process proc, node;
  late CompanionSyncManager m;
  late PlayerController p;
  late ComputerRemote remote;
  late _Clocked backend;
  late _Page page;
  final out = StringBuffer();
  String? paired;
  late int port;
  // The network is gone, for the phone.
  var dropped = false;
  final done = <String>[];
  var slowest = Duration.zero;
  var slowestAt = '';

  void trace(String what) => page.log.writeln(
    '${DateTime.now().millisecondsSinceEpoch % 1000000} phone $what',
  );

  Future<void> until(
    FutureOr<bool> Function() ok,
    String what, [
    Duration within = const Duration(seconds: 10),
  ]) async {
    final sw = Stopwatch()..start();
    while (!await ok()) {
      if (sw.elapsed > within) fail('$what\n$out\n${page.log}');
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  /// The app starts on the phone: for the first time, or again.
  Future<void> phoneStarts(int port) async {
    p = PlayerController(
      backend: backend = _Clocked(),
      store: QueueStore(dir.path),
      prefs: Prefs(dir.path),
      libraryTracks: repo.allTracks,
    );
    p.autoplay = AutoPlay(player: p, library: _Stations(repo));
    await p.init();
    final token = paired ??= await CompanionClient(
      '127.0.0.1',
      port: port,
      deviceName: 'Pixel 8',
    ).pair('4821');
    final host = _Host()
      ..prefs['companion_sync_enabled'] = true
      ..prefs['companion_paired_token'] = token;
    m = host.manager = CompanionSyncManager(
      host,
      listenerFactory: (f) => FakeListener(f, []),
      deviceName: () async => 'Pixel 8',
      usbPort: port,
      liveBackoff: const [Duration(milliseconds: 50)],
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
    // As main.dart joins them.
    p.computer = remote = ComputerRemote(
      p,
      phoneName: 'Pixel 8',
      prefs: p.prefs,
      every: const Duration(milliseconds: 400),
      allowReturnStream: (_, _) async => true,
      songsAt: repo.tracksBrief,
      songOf: repo.trackOfSong,
      link: () {
        final c = m.isConnected && !dropped ? m.client : null;
        return c == null
            ? null
            : (
                uid: 'studio',
                name: 'Studio',
                state: () async {
                  final s = await c.getPlayer(queue: remote.queueRev);
                  final n = s['now'] as Map?;
                  trace(
                    'reads open ${s['open']} ${n?['title']} '
                    'playing ${n?['playing']} pos ${n?['pos']} ${n?['q']} '
                    'queue ${(s['queue'] as Map?)?['rev']}',
                  );
                  return s;
                },
                choices: c.getPlayerChoices,
                send: (cmd) {
                  trace('sends ${cmd['op']} ${cmd['nr'] ?? cmd['edit'] ?? ''}');
                  return c.sendPlayer(cmd);
                },
              );
      },
    );
    RoutesRpc(() => p).registerRpc(m.rpc);
    // Its songs can be streamed; page.mjs never asks for the sound itself.
    m.rpc.register(
      RpcMethod(name: 'file.range', version: 1, handler: (_, _) => const {}),
    );
    m.nowShare = NowShare(PlayerRemote(p));
    m.queueShare = QueueShare(
      PlayerQueue(p, repo.tracksBrief, byUid: repo.trackOfSong),
    );
    await m.start();
    await until(() => m.isLive, 'no live link');
    await until(
      () async =>
          await page.run('return app.S.library && app.S.library.tracks') ==
          _songs,
      'the library did not arrive',
      const Duration(seconds: 20),
    );
  }

  setUp(() async {
    if (!canRun) return;
    NotificationBridge.instance = RecordingBridge();
    done.clear();
    paired = null;
    dropped = false;
    out.clear();
    slowest = Duration.zero;
    dir = Directory.systemTemp.createTempSync('agree');
    repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
      fletSeed: [
        ("INSERT INTO artists (id, name) VALUES (1, 'Ana')", const []),
        (
          "INSERT INTO albums (id, artist_id, title) VALUES (1, 1, 'One')",
          const [],
        ),
        for (var i = 0; i < _songs; i++)
          (
            'INSERT INTO tracks (id, album_id, title, track_num, path, '
                "duration, format) VALUES (?, 1, ?, ?, ?, 200, 'flac')",
            [i + 1, 's$i', i + 1, _path(i)],
          ),
      ],
    );
    proc = await Process.start('dart', [
      'run',
      'cli/maian.dart',
      'serve',
      for (final no in ['open', 'notify', 'announce', 'usb', 'trust-loopback'])
        '--no-$no',
      for (final o in ['port', 'ui-port', 'udp-port']) ...['--$o', '0'],
      ...['--pin', '4821', '--home', '${dir.path}/mac'],
      ...['--receive-dir', '${dir.path}/recv'],
    ], workingDirectory: '../mai_an_mac');
    proc.stdout.transform(utf8.decoder).listen(out.write);
    proc.stderr.transform(utf8.decoder).listen(out.write);
    final sw = Stopwatch()..start();
    while (!out.toString().contains('Waiting for the phone')) {
      if (sw.elapsed.inSeconds > 60) fail('maian did not start:\n$out');
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final ui = File('${dir.path}/mac/ui.port').readAsStringSync().trim();
    Directory('${dir.path}/page').createSync();
    node = await Process.start('node', [
      'test/agree/page.mjs',
      ui,
      '${dir.path}/page',
    ]);
    page = _Page(node);
    await page.ready.future.timeout(
      const Duration(seconds: 20),
      onTimeout: () => fail('The page did not start:\n${page.log}'),
    );
    await until(
      () async => await page.run('return !!app.S') == true,
      'the page has no state',
    );
    port = (await page.run('return app.S.port'))! as int;

    await phoneStarts(port);
  });

  Future<void> phoneCloses() async {
    await m.stop();
    m.dispose();
    remote.dispose();
    await p.flush();
    p.dispose();
  }

  tearDown(() async {
    if (!canRun) return;
    node.kill();
    await phoneCloses();
    proc.kill(ProcessSignal.sigint);
    await proc.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        proc.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
    await repo.close();
    dir.deleteSync(recursive: true);
  });

  Future<QueueEntry> row(int i) async =>
      QueueEntry.fromTrack((await repo.tracksBrief([_path(i)]))[_path(i)]!);

  /// What the phone's screens say.
  Map<String, Object?> phone() {
    final t = PlayerTransport(p);
    final fork = RoutesRpc(() => p).fork();
    return {
      'here': !remote.active,
      'title': t.title,
      'playing': t.playing,
      'pos':
          (remote.active ? remote.livePosition : p.livePosition).inMilliseconds,
      'next': [
        for (final (i, r) in t.upcoming)
          if (i != t.currentIndex) r.title,
      ],
      'on': fork['on'],
      'home': [
        for (final s in (fork['home'] as List?) ?? const [])
          (s as Map)['title'],
      ],
      'left': (fork['left'] as Map?)?['label'],
    };
  }

  /// What the two say differently, or null.
  Future<String?> differ() async {
    final at = phone(), on = await page.shows();
    if (at['here'] == on['here']) {
      return 'the phone says it plays ${at['here'] == true ? 'here' : 'on the '
                'computer'}, the page says ${on['here'] == true ? 'here' : 'on the phone'}';
    }
    // The computer isn't told of a way back to the shuffled library: only
    // the phone can shuffle it again.
    final alone = remote.active && p.autoplay!.back?.shuffled == true;
    for (final k in [
      ...['title', 'playing', 'next'],
      if (!alone) ...['on', 'home', 'left'],
    ]) {
      if ('${at[k]}' != '${on[k]}') {
        return '$k: the phone says ${at[k]}, the page ${on[k]}';
      }
    }
    final off = (at['pos']! as num) - (on['pos']! as num);
    if (off.abs() > 1200) {
      return 'place in the song: the phone says ${at['pos']}, the page '
          '${(on['pos']! as num).round()}';
    }
    if (on['here'] == true && p.playing) return 'both play';
    return null;
  }

  /// [what] happens; within [within] both say the same again.
  Future<String?> agree(
    String what, [
    Duration within = const Duration(seconds: 5),
  ]) async {
    done.add(what);
    final sw = Stopwatch()..start();
    String? why;
    // Twice in a row: they may only cross for a moment.
    for (var same = 0; sw.elapsed < within;) {
      why = await differ();
      if (why != null) {
        same = 0;
      } else if (++same == 2) {
        if (sw.elapsed > slowest) (slowest, slowestAt) = (sw.elapsed, what);
        return null;
      }
      await Future<void>.delayed(const Duration(milliseconds: 60));
    }
    return why ?? 'never still';
  }

  Future<void> must(String what) async {
    final why = await agree(what);
    if (why != null) {
      fail(
        '$why\nafter: ${done.join(' → ')}\nphone: ${phone()}\n'
        'page: ${await page.shows()}\n'
        'log: ${page.log}\n'
        'said: ${await page.run('return said.slice(-3)')}',
      );
    }
  }

  Future<void> start() async {
    p.setQueueEntries([for (var i = 0; i < 8; i++) await row(i)]);
    await p.settled;
    if (!p.playing) p.play();
    await must('phone plays 8 songs');
  }

  Future<void> pageTurns(int k) async {
    final from = await page.run('return app.NP.path');
    final songs = [for (var i = 0; i < 5; i++) _path(10 + k * 10 + i)];
    await page.run(
      'const from = ${jsonEncode(from)}, paths = ${jsonEncode(songs)}, '
      "label = '${k == 0 ? 'Jazz' : 'Calmer'}';"
      'if (player.isMac()) return mac.macRoute(paths, from, label);'
      "return rpc.rpcCall('player.take_route', {from, paths, label});",
    );
  }

  Future<void> pageHome() => page.run(
    'if (player.isMac()) return mac.macRouteBack();'
    "return rpc.rpcCall('player.route_back');",
  );

  final skip = canRun ? false : 'needs ../mai_an_mac and node';
  const long = Timeout(Duration(minutes: 5));

  test(
    'the buttons of a day',
    () async {
      await start();
      final t = PlayerTransport(p);
      p.next();
      await must('phone: next');
      await page.run("return player.nowCmd('pause')");
      await must('page: pause');
      await page.run("return player.nowCmd('seek', {ms: 90000})");
      await must('page: seek');
      await page.run("return player.nowCmd('play')");
      await must('page: play');
      SongRoutes.goOn(
        p,
        SongRoute(
          label: 'Jazz',
          songs: [for (var i = 10; i < 15; i++) await row(i)],
        ),
      );
      await must('phone: takes Jazz');
      await page.run("return player.switchOutput('mac')");
      await must('page: play here');
      final on = await page.shows();
      expect(on['on'], 'Jazz', reason: 'the way back came along');
      expect(on['home'], ['s2', 's3', 's4']);
      t.next();
      await must('phone: next, on the computer');
      await page.run('finish()');
      await must('the song ends on the computer');
      t.toggle();
      await must('phone: pause, on the computer');
      await remote.bringBack();
      await must('phone: play here');
    },
    skip: skip,
    timeout: long,
  );

  test(
    'a seek while paused arrives',
    () async {
      await start();
      await page.run("return player.nowCmd('seek', {ms: 40000})");
      await must('page: seek 40');
      backend.advance();
      await must('the song ends on the phone');
      p.pause();
      await must('phone: pause');
      PlayerTransport(p).seek(const Duration(seconds: 40));
      await must('phone: seek 40');
    },
    skip: skip,
    timeout: long,
  );

  List<String> next() => [
    for (final (i, r) in PlayerTransport(p).upcoming)
      if (i != PlayerTransport(p).currentIndex) r.title,
  ];

  test(
    'a shuffled library goes there and back in its order',
    () async {
      p.setQueueEntries([for (var i = 0; i < 30; i++) await row(i)]);
      p.setShuffleOrder(true);
      await p.settled;
      await until(() => p.playing, 'does not play');
      final order = next();
      expect(order.toSet(), hasLength(29));
      expect(order, isNot(orderedEquals([...order]..sort())));
      expect(await remote.handOver(), isNull);
      await must('phone: play on the computer, shuffled');
      expect(next(), order);
      PlayerTransport(p).next();
      await must('phone: remote next');
      await remote.bringBack();
      await must('phone: play here');
      expect(p.shuffle, isTrue);
      expect(next(), order.skip(1));
    },
    skip: skip,
    timeout: long,
  );

  test(
    'songs the computer can not play come back with the rest',
    () async {
      p.setQueueEntries([
        await row(0),
        QueueEntry({'path': '/m/gone.flac', 'track_title': 'gone'}),
        await row(1),
        QueueEntry({'path': '/m/lost.flac', 'track_title': 'lost'}),
      ]);
      await p.settled;
      await until(() => p.playing, 'does not play');
      expect(await remote.handOver(), isNull);
      await until(() => remote.mirrors, 'the queue did not come');
      expect(next(), ['gone', 's1', 'lost']);
      p.queueNextEntry(await row(5));
      await until(
        () async => '${(await page.shows())['next']}' == '[s5, s1]',
        'the edit did not arrive',
      );
      await remote.bringBack();
      await until(() => !remote.active && p.playing, 'did not come back');
      expect(next(), ['s5', 'gone', 's1', 'lost']);
    },
    skip: skip,
    timeout: long,
  );

  test(
    'with nothing it can play, the phone plays on',
    () async {
      p.setQueueEntries([
        QueueEntry({'path': '/m/gone.flac', 'track_title': 'gone'}),
      ]);
      await p.settled;
      await until(() => p.playing, 'does not play');
      expect(await remote.handOver(), isNull);
      await until(
        () => !remote.active && p.playing,
        'silence',
        const Duration(seconds: 4),
      );
    },
    skip: skip,
    timeout: long,
  );

  test(
    'a queue longer than a handover comes back whole',
    () async {
      final songs = [for (var i = 0; i < _songs; i++) await row(i)];
      p.setQueueEntries([
        for (var i = 0; i < 700; i++) QueueEntry(songs[i % _songs].data),
      ]);
      await p.settled;
      await until(() => p.playing, 'does not play');
      expect(await remote.handOver(), isNull);
      await until(() => remote.mirrors, 'the queue did not come');
      PlayerTransport(p).next();
      await until(() => PlayerTransport(p).title == 's1', 'no next');
      await remote.bringBack();
      await until(() => !remote.active && p.playing, 'did not come back');
      expect(p.queue.length, 700);
      expect(p.queue.currentIndex, 1);
    },
    skip: skip,
    timeout: long,
  );

  test(
    'what the computer did while the network was gone',
    () async {
      await start();
      expect(await remote.handOver(), isNull);
      await must('phone: play on the computer');
      dropped = true;
      await pageTurns(0);
      await page.run("return player.nowCmd('next')");
      p.queueNextEntry(await row(55));
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(remote.active, isTrue, reason: 'it only waits');
      dropped = false;
      await must('the network is back');
      expect(PlayerTransport(p).title, 's10');
      await remote.bringBack();
      await must('phone: play here');
      expect(p.autoplay!.back?.label, 'Jazz');
      expect(p.autoplay!.back?.rows.map((r) => r.title), contains('s3'));
    },
    skip: skip,
    timeout: long,
  );

  test(
    'the phone\'s app closes and opens again',
    () async {
      await start();
      expect(await remote.handOver(), isNull);
      await must('phone: play on the computer');
      await pageTurns(1);
      await phoneCloses();
      await page.run("return player.nowCmd('next')");
      await phoneStarts(port);
      await remote.resume();
      await must('the app is open again');
      expect(PlayerTransport(p).title, 's20');
      expect(p.playing, isFalse);
      await remote.bringBack();
      await must('phone: play here');
      expect(p.autoplay!.back?.rows.map((r) => r.title).take(3), [
        's1',
        's2',
        's3',
      ]);
    },
    skip: skip,
    timeout: long,
  );

  /// One button, picked by [r]. Null when it can't be pressed now.
  Future<String?> pressed(Random r) async {
    final t = PlayerTransport(p);
    final here = !remote.active;
    final n = r.nextInt(9);
    switch (r.nextInt(26)) {
      case 0:
        t.toggle();
        return 'phone: ${here ? '' : 'remote '}play/pause';
      case 1:
        t.next();
        return 'phone: ${here ? '' : 'remote '}next';
      case 2:
        t.previous();
        return 'phone: ${here ? '' : 'remote '}previous';
      case 3:
        t.seek(Duration(seconds: 10 * n));
        return 'phone: ${here ? '' : 'remote '}seek ${10 * n}';
      case 4:
        await page.run("return player.nowCmd('toggle')");
        return 'page: play/pause';
      case 5:
        await page.run("return player.nowCmd('next')");
        return 'page: next';
      case 6:
        await page.run("return player.nowCmd('previous')");
        return 'page: previous';
      case 7:
        await page.run("return player.nowCmd('seek', {ms: ${n * 10000}})");
        return 'page: seek ${10 * n}';
      case 8:
        if (!here) return null;
        final k = r.nextInt(2);
        final songs = [for (var i = 0; i < 5; i++) await row(10 + k * 10 + i)];
        final label = k == 0 ? 'Jazz' : 'Calmer';
        if (SongRoutes.goOn(p, SongRoute(label: label, songs: songs)) == null) {
          return null;
        }
        return 'phone: takes $label';
      case 9:
        if (!here || p.autoplay!.back == null) return null;
        SongRoutes.goOn(
          p,
          const SongRoute(label: '', songs: [], kind: WayKind.home),
        );
        return 'phone: my queue';
      case 10:
        final k = r.nextInt(2);
        await pageTurns(k);
        return 'page: takes ${k == 0 ? 'Jazz' : 'Calmer'}';
      case 11:
        if ((await page.shows())['on'] == null) return null;
        await pageHome();
        return 'page: my queue';
      case 12:
        await page.run(
          "return player.enqueue('queue_next', ['${_path(40 + n)}'], 'It')",
        );
        return 'page: s${40 + n} next';
      case 13:
        await page.run(
          "return player.enqueue('queue_last', ['${_path(40 + n)}'], 'It')",
        );
        return 'page: s${40 + n} last';
      case 14:
        p.queueNextEntry(await row(50 + n));
        return 'phone: ${here ? '' : 'remote '}s${50 + n} next';
      case 15:
        if (!here) return null;
        backend.advance();
        return 'the song ends on the phone';
      case 16:
        if (here) return null;
        await page.run('finish()');
        return 'the song ends on the computer';
      case 17:
        await page.run(
          "return player.switchOutput('${here ? 'mac' : 'phone'}')",
        );
        return 'page: play ${here ? 'here' : 'on the phone'}';
      case 18:
        if (here) {
          final why = await remote.handOver();
          return 'phone: play on the computer${why == null ? '' : ' ($why)'}';
        }
        await remote.bringBack();
        return 'phone: play here';
      case 19:
        p.queueLastEntry(await row(50 + n));
        return 'phone: ${here ? '' : 'remote '}s${50 + n} last';
      case 20 || 21 || 22:
        final next = [
          for (final (i, r) in t.upcoming)
            if (i != t.currentIndex) (i, r),
        ];
        if (next.length < 3) return null;
        final (i, row) = next[n % next.length];
        final to = next[1].$1;
        final where = here ? '' : 'remote ';
        switch (r.nextInt(8)) {
          case 0:
            p.clearNext();
            return 'phone: ${where}clear';
          case 1 || 2:
            await p.selectQueueRow(i);
            return 'phone: ${where}taps ${row.title}';
          case 3 || 4:
            if (i == to) return null;
            p.moveRow(i, to, pick: true);
            return 'phone: ${where}moves ${row.title} up';
          default:
            p.removeRow(row);
            return 'phone: ${where}removes ${row.title}';
        }
      case 24:
        await p.toggleShuffle();
        return 'phone: ${here ? '' : 'remote '}shuffle '
            '${p.shuffle ? 'on' : 'off'}';
      case 23:
        p.autoplay!.setMode(!p.autoplay!.enabled);
        return 'phone: ${here ? '' : 'remote '}Auto-Play '
            '${p.autoplay!.enabled ? 'on' : 'off'}';
      default:
        await page.run(
          'return player.playPaths(${jsonEncode([for (var i = 0; i < 4; i++) _path(n + i)])}, 0, "It")',
        );
        return 'page: plays s$n…';
    }
  }

  Future<String?> press(Random r) async {
    try {
      return await pressed(r);
    } on StateError catch (e) {
      // Said on the page: it was pressed for a song that has gone by.
      if (!e.message.contains('has moved on')) rethrow;
      return 'page: too late';
    }
  }

  for (var s = first; s < first + seeds; s++) {
    test(
      'hasty $s: $steps buttons, three at a time',
      () async {
        final r = Random(s);
        await start();
        for (var i = 0; i < steps; i += 3) {
          for (var k = 0; k < 3;) {
            final what = await press(r);
            if (what == null) continue;
            k++;
            done.add(what);
            trace('and page: $what');
          }
          await must('…');
        }
        debugPrint('hasty $s: agreed; slowest ${slowest.inMilliseconds} ms');
      },
      skip: skip,
      timeout: long,
    );
    test(
      'walk $s: $steps buttons on either',
      () async {
        final r = Random(s);
        await start();
        for (var i = 0; i < steps; i++) {
          final what = await press(r);
          if (what == null) {
            i--;
            continue;
          }
          await must(what);
        }
        debugPrint(
          'walk $s: agreed after every button; slowest '
          '${slowest.inMilliseconds} ms ($slowestAt)',
        );
      },
      skip: skip,
      timeout: long,
    );
  }
}
