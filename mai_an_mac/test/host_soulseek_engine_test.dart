import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/soulseek.dart';
import 'package:mai_an_core/sources/source_config.dart';
import 'package:mai_an_core/src/host_vpn.dart'
    show HostVpnGuard, testHostVpnGuard;
import 'package:test/test.dart';

import '../src/addressed_download_runner.dart' show DownloadFailure;
import '../src/host_engine_package.dart';
import '../src/host_soulseek_engine.dart';
import '../src/mac_soulseek.dart';
import '../src/mac_soulseek_rpc.dart';
import '../src/share_folder.dart';

/// The host engine's side of the socket, in memory: answers calls the way
/// LocalApi.cs does and lets a test push callbacks.
class FakeLink implements HostEngineLink {
  FakeLink({this.connectError, this.onDownload});
  final String? connectError;

  /// Called after a `download` call is answered, to push its transfers.
  final void Function(FakeLink link, Map<String, Object?> args)? onDownload;
  final _frames = StreamController<Map<String, Object?>>();
  final sent = <Map<String, Object?>>[];
  bool closed = false;

  Iterable<String> get methods => sent.map((f) => f['method'] as String);

  @override
  Stream<Map<String, Object?>> get frames => _frames.stream;

  void push(Map<String, Object?> frame) => _frames.add(frame);

  @override
  void send(Map<String, Object?> frame) {
    if (closed) return;
    sent.add(frame);
    final args = (frame['args'] as Map).cast<String, Object?>();
    final Map<String, Object?> result = switch (frame['method']) {
      'apiVersion' => {
        'apiVersion': 2,
        'network': 'guarded',
        'guardLeaseSeconds': 15,
      },
      'connect' when connectError != null => {'error': connectError},
      _ => {},
    };
    scheduleMicrotask(() {
      if (closed) return;
      push({'seq': frame['seq'], 'result': result});
      if (frame['method'] == 'search') {
        push({
          'cb': 'onSearchResponse',
          'id': args['id'],
          'json': {
            'username': 'peer',
            'files': [
              {'filename': r'@@music\A\B\01 - C.flac', 'size': 1000},
            ],
            'hasFreeUploadSlot': true,
            'uploadSpeed': 100,
            'queueLength': 0,
          },
        });
        push({'cb': 'onSearchDone', 'id': args['id'], 'error': null});
      }
      if (frame['method'] == 'folder') {
        if (args['folder'] == 'gone') {
          push({
            'cb': 'onEvent',
            'type': 'browseDone',
            'json': {'id': args['id'], 'error': 'No such folder'},
          });
          return;
        }
        push({
          'cb': 'onEvent',
          'type': 'browse',
          'json': {
            'id': args['id'],
            'username': args['username'],
            'files': [
              for (final name in ['01 - C', '02 - D', '03 - E'])
                {'filename': '${args['folder']}\\$name.flac', 'size': 1000},
            ],
          },
        });
        push({
          'cb': 'onEvent',
          'type': 'browseDone',
          'json': {'id': args['id']},
        });
      }
      if (frame['method'] == 'download') onDownload?.call(this, args);
    });
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    await _frames.close();
  }
}

void main() {
  late Directory tmp;
  late Process monitor;
  late List<FakeLink> links;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('host-slsk-');
    links = [];
  });
  tearDown(() async {
    await tmp.delete(recursive: true);
  });

  /// A VPN guard over a fixture monitor: writing a line to [monitor]
  /// makes it report the network changed.
  HostVpnGuard guard() => testHostVpnGuard(
    () async => (
      name: 'utun9',
      index: 9,
      address: '10.8.0.2',
      dns: '',
      verifiedDns: '',
      endpoint: '',
    ),
    helper: '/usr/bin/true',
    interval: const Duration(hours: 1),
    startMonitor: () async => monitor = await Process.start('/bin/sh', [
      '-c',
      'echo READY; read line; echo CHANGED; read keep',
    ]),
  );

  HostSoulseekPlatform platform() => HostSoulseekPlatform(
    identity: () async => const EngineIdentity(installed: true, trusted: true),
    newGuard: guard,
  );

  (SoulseekSession, HostSoulseekPlatform) session({String? connectError}) {
    final plat = platform();
    final s = SoulseekSession(
      platform: plat,
      config: () => const SoulseekConfig(
        enabled: true,
        username: 'me',
        password: 'pw',
        listenPort: 50000,
      ),
      engineFor: (_) => HostSoulseekEngine(
        launch: () async {
          final link = FakeLink(connectError: connectError);
          links.add(link);
          return link;
        },
        guard: () => plat.guard,
        serverHost: null,
      ),
      store: SoulseekStore('${tmp.path}/store.json'),
      reconnectFloor: Duration.zero,
    );
    return (s, plat);
  }

  test('the shared session goes online, searches and goes offline over '
      'the host socket (5.2 F8)', () async {
    final (s, _) = session();
    await s.goOnline();
    expect(s.phase, SoulseekPhase.online);
    final link = links.single;
    expect(
      link.methods,
      containsAllInOrder([
        'apiVersion',
        'vpnGuard',
        'setClientVersion',
        'setUploadLimits',
        'connect',
      ]),
    );
    final connect = link.sent.firstWhere((f) => f['method'] == 'connect');
    expect((connect['args'] as Map)['networkId'], 'utun9/10.8.0.2');
    expect((connect['args'] as Map).containsKey('serverAddress'), isFalse);

    final answers = await (await s.search('B')).toList();
    expect(answers.single.username, 'peer');
    expect(answers.single.files.single.basename, '01 - C.flac');

    await s.goOffline(OfflineReason.user);
    expect(link.methods.last, 'disconnect');
    expect(link.closed, isTrue);
    s.dispose();
  });

  test('a login the engine refuses leaves nothing running', () async {
    final (s, _) = session(connectError: 'Wrong password.');
    await expectLater(
      s.goOnline(),
      throwsA(
        isA<SoulseekBlockedException>().having(
          (e) => e.message,
          'message',
          contains('Wrong password.'),
        ),
      ),
    );
    expect(s.phase, SoulseekPhase.offline);
    expect(links.single.closed, isTrue);
    s.dispose();
  });

  test('a DNS timeout is named, sends no login and is not retried', () async {
    // Answers the guard's probe; a lookup waits, then fails as maian-vpn does.
    final helper = File('${tmp.path}/helper');
    await helper.writeAsString(
      '#!/bin/sh\n[ "\$1" = resolve ] || exit 0\necho x >>${tmp.path}/lookups\n'
      'sleep 1\necho "The VPN\'s DNS didn\'t answer in time." >&2\nexit 1\n',
    );
    await Process.run('chmod', ['+x', helper.path]);
    final plat = HostSoulseekPlatform(
      identity: () async =>
          const EngineIdentity(installed: true, trusted: true),
      newGuard: () => testHostVpnGuard(
        () async => (
          name: 'utun9',
          index: 9,
          address: '10.8.0.2',
          dns: '',
          verifiedDns: '',
          endpoint: '',
        ),
        helper: helper.path,
        interval: const Duration(hours: 1),
        startMonitor: () =>
            Process.start('/bin/sh', ['-c', 'echo READY; read line']),
      ),
    );
    final s = SoulseekSession(
      platform: plat,
      config: () => const SoulseekConfig(
        enabled: true,
        username: 'me',
        password: 'pw',
        listenPort: 50000,
      ),
      engineFor: (_) => HostSoulseekEngine(
        launch: () async {
          final link = FakeLink();
          links.add(link);
          return link;
        },
        guard: () => plat.guard,
        serverHost: 'server.invalid',
        renewEvery: const Duration(milliseconds: 100),
      ),
      store: SoulseekStore('${tmp.path}/store.json'),
      reconnectFloor: Duration.zero,
    );
    await expectLater(
      s.goOnline(),
      throwsA(
        isA<SoulseekBlockedException>().having(
          (e) => e.message,
          'message',
          "Could not log in: The VPN's DNS didn't answer in time.",
        ),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(s.phase, SoulseekPhase.offline);
    final link = links.single;
    expect(link.closed, isTrue);
    expect(link.methods, isNot(contains('connect')));
    expect(
      link.methods.where((m) => m == 'vpnGuard').length,
      greaterThan(2),
      reason: 'the lease is renewed while the lookup waits',
    );
    expect(File('${tmp.path}/lookups').readAsLinesSync(), hasLength(1));
    s.dispose();
  });

  test(
    'the engine ending the login ends the session and the process',
    () async {
      final (s, _) = session();
      await s.goOnline();
      links.single.push({
        'cb': 'onEnded',
        'reason': 'kicked',
        'message': 'Logged in from another place.',
      });
      await pumpUntil(() => s.phase == SoulseekPhase.offline);
      expect(s.note, contains('Logged in from another place.'));
      await pumpUntil(() => links.single.closed);
      s.dispose();
    },
  );

  test('unclassified disconnects never lock the login as kicked', () async {
    final (s, _) = session();
    await s.goOnline();
    links.single.push({'cb': 'onEnded'});
    await pumpUntil(() => links.single.closed);
    expect(s.kicked, isFalse);
    expect(s.lastOffline, OfflineReason.engine);
    s.dispose();
  });

  test('a legacy desktop disconnect does not lock the login', () async {
    final (s, _) = session();
    await s.goOnline();
    links.single.push({
      'cb': 'onEnded',
      'reason': 'kicked',
      'message': 'The Soulseek server disconnected: timeout',
    });
    await pumpUntil(() => links.single.closed);
    expect(s.kicked, isFalse);
    expect(s.lastOffline, OfflineReason.error);
    s.dispose();
  });

  test('a host completion needs a path and the requested bytes', () async {
    final (s, _) = session();
    await s.goOnline();
    final link = links.single;
    for (final (name, bytes, path) in [
      ('missing.flac', 5, null),
      ('empty.flac', 5, '  '),
      ('short.flac', 4, '/fixture/short.flac'),
    ]) {
      await s.download('peer', SoulseekFile(filename: name, size: 5));
      await pumpUntil(
        () => link.sent.any(
          (f) =>
              f['method'] == 'download' &&
              (f['args'] as Map)['filename'] == name,
        ),
      );
      final request = link.sent.lastWhere((f) => f['method'] == 'download');
      link.push({
        'cb': 'onTransfer',
        'id': (request['args'] as Map)['id'],
        'json': {'state': 'completed', 'bytes': bytes, 'localPath': path},
      });
      final row = s.transfers.singleWhere((t) => t.file.filename == name);
      await pumpUntil(() => row.state.isFinished);
      expect(row.state, TransferState.failed);
      expect(row.localPath, isNull);
    }
    await s.goOffline(OfflineReason.user);
    s.dispose();
  });

  test('the VPN changing ends the session and revokes the lease', () async {
    final (s, _) = session();
    await s.goOnline();
    monitor.stdin.writeln('go');
    await pumpUntil(() => s.phase == SoulseekPhase.offline);
    final link = links.single;
    await pumpUntil(() => link.closed);
    final revoke = link.sent.lastWhere((f) => f['method'] == 'vpnGuard');
    expect((revoke['args'] as Map)['ok'], isFalse);

    // The next session gets a fresh guard, not the failed one.
    await s.goOnline();
    expect(s.phase, SoulseekPhase.online);
    expect(links, hasLength(2));
    await s.goOffline(OfflineReason.user);
    s.dispose();
  });

  test('the engine process vanishing ends the session', () async {
    final (s, _) = session();
    await s.goOnline();
    await links.single.close();
    await pumpUntil(() => s.phase == SoulseekPhase.offline);
    s.dispose();
  });

  test('the chosen folder is shared, and nothing hidden in it', () async {
    final music = Directory('${tmp.path}/Music')..createSync();
    String? chosen;
    final mac = MacSoulseek(
      package: HostEnginePackage(Directory('${tmp.path}/none')),
      minimumVersion: () => 1,
      rememberVersion: (_) {},
      musicRoot: () => music.path,
      sharedFolder: () => chosen,
      storePath: '${tmp.path}/store.json',
    );
    expect(mac.shareFolder, '${music.path}/Soulseek Share');
    expect(await mac.shareFiles(), isEmpty);

    // The music folder itself: a download under way there is not shared.
    chosen = music.path;
    for (final f in ['A/one.flac', '.maian-peer-x/half.flac', 'notes.txt']) {
      File('${music.path}/$f')
        ..createSync(recursive: true)
        ..writeAsStringSync('audio');
    }
    expect(
      [for (final f in await mac.shareFiles()) f.path],
      ['${music.path}/A/one.flac'],
    );
    expect(await mac.shareFolderChanged(), isTrue);
    await mac.close();
  });

  test('what is shared is kept over a restart, and only changed songs are '
      'read again', () async {
    final music = Directory('${tmp.path}/Shared')..createSync();
    final one = File('${music.path}/one.flac')..writeAsStringSync('audio');
    final store = '${tmp.path}/share.json';
    expect(await SharedFolder(store).read(music.path), hasLength(1));

    final again = SharedFolder(store);
    expect(again.last(music.path)!.files.single.path, one.path);
    expect(again.last('${tmp.path}/Other'), isNull);

    // A song that has not changed is taken as it was known.
    final stat = one.statSync();
    final known = [stat.size, stat.modified.millisecondsSinceEpoch];
    final (files, _) = scanShare(music.path, {
      one.path: [...known, 200, 900, 44100, 16],
    });
    expect(files.single.length, 200);
    expect(files.single.bitDepth, 16);
    final (changed, _) = scanShare(music.path, {
      one.path: [stat.size + 1, known[1], 200, 900, 44100, 16],
    });
    expect(changed.single.length, isNot(200));

    // Its drive unplugged: nothing shared, nothing forgotten.
    music.renameSync('${tmp.path}/Away');
    expect(await again.read(music.path), isEmpty);
    expect(SharedFolder(store).last(music.path)!.files, hasLength(1));
  });

  test('a job logs in, gets its file into a private folder, then logs out '
      'and the folder goes (5.2 F8, D21)', () async {
    final music = Directory('${tmp.path}/Music')..createSync();
    late String landed;
    final mac = MacSoulseek(
      package: HostEnginePackage(Directory('${tmp.path}/none')),
      minimumVersion: () => 1,
      rememberVersion: (_) {},
      musicRoot: () => music.path,
      storePath: '${tmp.path}/store.json',
      serverHost: null,
      reconnectFloor: Duration.zero,
      identity: () async =>
          const EngineIdentity(installed: true, trusted: true),
      newGuard: guard,
      launch: (dir) async {
        final link = FakeLink(
          onDownload: (link, args) {
            landed = '${dir.path}/01 - C.flac';
            File(landed).writeAsStringSync('audio');
            link.push({
              'cb': 'onTransfer',
              'id': args['id'],
              'json': {'state': 'transferring', 'bytes': 2},
            });
            link.push({
              'cb': 'onTransfer',
              'id': args['id'],
              'json': {'state': 'completed', 'bytes': 5, 'localPath': landed},
            });
          },
        );
        links.add(link);
        return link;
      },
    );
    await mac.useLogin({
      'username': 'me',
      'password': 'pw',
      'listen_port': 50000,
    });
    final seen = <int>[];
    final path = await mac.fetch(
      'peer',
      const SoulseekFile(filename: r'@@music\A\B\01 - C.flac', size: 5),
      progress: seen.add,
      stopped: Completer<void>().future,
    );
    expect(path, landed);
    expect(await mac.wrote(path), isTrue);
    expect(await mac.wrote('${music.path}/elsewhere.flac'), isFalse);
    expect(mac.session.phase, SoulseekPhase.online);

    await mac.jobDone();
    expect(mac.session.phase, SoulseekPhase.offline);
    expect(File(landed).existsSync(), isFalse);
    expect(music.listSync(), isEmpty);
    await mac.close();
  });

  group('online only while working, check, kick (5.2 F10)', () {
    late List<String> alerts;
    MacSoulseek mac({
      Duration idle = const Duration(minutes: 5),
      bool moves = false,
      void Function(Directory)? onScratch,
    }) {
      alerts = [];
      final m = MacSoulseek(
        package: HostEnginePackage(Directory('${tmp.path}/none')),
        minimumVersion: () => 1,
        rememberVersion: (_) {},
        musicRoot: () => tmp.path,
        storePath: '${tmp.path}/store.json',
        serverHost: null,
        reconnectFloor: Duration.zero,
        idle: idle,
        // The routine "online" notice isn't an alert about an ending.
        onAlert: (title, _) {
          if (title != 'Soulseek is online') alerts.add(title);
        },
        identity: () async =>
            const EngineIdentity(installed: true, trusted: true),
        newGuard: guard,
        launch: (scratch) async {
          onScratch?.call(scratch);
          final link = FakeLink(
            onDownload: (link, args) {
              if (!moves) return;
              link.push({
                'cb': 'onTransfer',
                'id': args['id'],
                'json': {'state': 'transferring', 'bytes': 1},
              });
            },
          );
          links.add(link);
          return link;
        },
      );
      addTearDown(m.close);
      return m;
    }

    Future<void> login(MacSoulseek m) =>
        m.useLogin({'username': 'me', 'password': 'pw', 'listen_port': 50000});

    Future<Object?> fetchError(MacSoulseek m, String name) async {
      try {
        await m.fetch(
          'peer',
          SoulseekFile(filename: '@@music\\A\\B\\$name', size: 5),
          progress: (_) {},
          stopped: Completer<void>().future,
        );
        return null;
      } catch (e) {
        return e;
      }
    }

    test('a kick fails the job as a kick, and its next file logs in no '
        'more (D24)', () async {
      final m = mac(moves: true);
      await login(m);
      m.jobStarted();
      final first = fetchError(m, '01 - C.flac');
      await pumpUntil(() => m.session.activeCount == 1);
      expect(links, hasLength(1));
      links.single.push({
        'cb': 'onEnded',
        'reason': 'kicked',
        'message': 'Logged in from another place.',
      });
      final e = await first;
      expect(e, isA<DownloadFailure>().having((f) => f.code, 'code', 'kicked'));
      expect((e as DownloadFailure).message, contains('somewhere else'));
      expect(m.session.lastOffline, OfflineReason.kicked);
      expect(alerts, contains('Soulseek signed in somewhere else'));

      // The job goes on to its next file: refused, no second login.
      final next = await fetchError(m, '02 - D.flac');
      expect(
        next,
        isA<DownloadFailure>().having((f) => f.code, 'code', 'kicked'),
      );
      expect(links, hasLength(1), reason: 'nothing logs in after a kick');
      await m.jobDone();
      expect(m.session.phase, SoulseekPhase.offline);
      expect(links, hasLength(1));

      // Resume is the user's: through the page's Go online it logs in.
      final rpc = MacSoulseekRpc(
        soulseek: m,
        blocked: () => null,
        login: () => {'username': 'me', 'password': 'pw', 'listen_port': 50000},
        addressSelf: (_, _) => 'job',
        defaultTier: () => 'cd',
        emit: (_, _) {},
        requeue: (id) => id == 'old' ? 'old-r' : null,
      );
      // With nothing shared no login is tried, and it says where to choose.
      final none = await rpc.call('soulseek.resume_job', {'jobId': 'old'});
      expect(none.error, contains('Settings → Soulseek'));
      expect(links, hasLength(1));
      File('${tmp.path}/Soulseek Share/mine.flac')
        ..createSync(recursive: true)
        ..writeAsStringSync('audio');
      final r = await rpc.call('soulseek.resume_job', {'jobId': 'old'});
      expect(r.ok, isTrue, reason: '${r.error}');
      expect((r.data as Map)['jobId'], 'old-r');
      expect(m.session.isConnected, isTrue);
      expect(m.session.kicked, isFalse);
      expect(links, hasLength(2));
    });

    test('idle: logged out with its own quiet reason', () async {
      late Directory scratch;
      final m = mac(
        idle: const Duration(milliseconds: 30),
        onScratch: (dir) => scratch = dir,
      );
      await login(m);
      await m.session.goOnline(resume: true);
      m.touch();
      await pumpUntil(() => m.session.phase == SoulseekPhase.offline);
      // The session goes offline before the idle callback deletes its folder.
      // Let that deletion finish before tearDown removes the temporary root.
      await pumpUntil(() => !scratch.existsSync());
      expect(m.session.lastOffline, OfflineReason.idle);
      expect(alerts, isEmpty);
      expect(links.single.closed, isTrue);
    });

    test('window closed: out when no job runs, kept while one does', () async {
      final m = mac();
      await login(m);
      await m.session.goOnline(resume: true);
      m.jobStarted();
      await m.windowClosed();
      expect(m.session.isConnected, isTrue, reason: 'a job is running');
      m.session.setStayOnline(false);
      // The job ends; with the window gone, the session goes too.
      await m.jobDone();
      expect(m.session.phase, SoulseekPhase.offline);

      await m.session.goOnline(resume: true);
      await m.windowClosed();
      expect(m.session.phase, SoulseekPhase.offline);
      expect(m.session.lastOffline, OfflineReason.windowClosed);
      expect(alerts, isEmpty);
    });

    test(
      'sleep, lock and user switch log out and pause the job loudly',
      () async {
        final m = mac(moves: true);
        await login(m);
        final got = fetchError(m, '01 - C.flac');
        await pumpUntil(() => m.session.activeCount == 1);
        await m.computerAway(sleeping: false);
        expect(
          await got,
          isA<DownloadFailure>().having((f) => f.code, 'code', 'computerAway'),
        );
        expect(m.session.lastOffline, OfflineReason.computerAway);
        expect(alerts, isNotEmpty);

        // Stay online keeps it through a lock, never through sleep.
        await m.session.goOnline(resume: true);
        m.session.setStayOnline(true);
        await m.computerAway(sleeping: false);
        expect(m.session.isConnected, isTrue);
        await m.computerAway(sleeping: true);
        expect(m.session.phase, SoulseekPhase.offline);
      },
    );

    test(
      'the computer took over from the phone: release logs out quietly',
      () async {
        final m = mac();
        await login(m);
        await m.session.goOnline(resume: true);
        final rpc = MacSoulseekRpc(
          soulseek: m,
          blocked: () => null,
          login: () => null,
          addressSelf: (_, _) => 'job',
          defaultTier: () => 'cd',
          emit: (_, _) {},
        );
        final r = await rpc.callForPhone('release', {'by': 'Pixel'});
        expect(r.ok, isTrue);
        expect((r.data as Map)['connected'], isFalse);
        expect(m.session.lastOffline, OfflineReason.tookOver);
        expect(m.session.note, contains('Pixel took over Soulseek'));
        expect(alerts, isEmpty);
      },
    );
  });

  test('the Search page searches and queues downloads on this Mac '
      '(5.2 F9, D20)', () async {
    final mac = MacSoulseek(
      package: HostEnginePackage(Directory('${tmp.path}/none')),
      minimumVersion: () => 1,
      rememberVersion: (_) {},
      musicRoot: () => tmp.path,
      storePath: '${tmp.path}/store.json',
      serverHost: null,
      reconnectFloor: Duration.zero,
      identity: () async =>
          const EngineIdentity(installed: true, trusted: true),
      newGuard: guard,
      launch: (_) async {
        final link = FakeLink();
        links.add(link);
        return link;
      },
    );
    String? why = 'Turn on the VPN check first.';
    var vpn = false;
    Map<String, Object?>? login;
    final queued = <(List<SearchResult>, String)>[];
    final events = <(String, Object?)>[];
    final rpc = MacSoulseekRpc(
      soulseek: mac,
      blocked: () => why,
      vpnUp: () async => vpn,
      login: () => login,
      addressSelf: (items, tier) {
        queued.add((items, tier));
        return 'job-1';
      },
      defaultTier: () => 'cd',
      emit: (sub, data) => events.add((sub, data)),
      ownedTracks: () async => {('d', 'b')},
    );

    File('${tmp.path}/Soulseek Share/mine.flac')
      ..createSync(recursive: true)
      ..writeAsStringSync('audio');
    // Blocked: the state still answers, nothing else runs.
    var r = await rpc.call('soulseek.state', {});
    expect((r.data as Map)['available'], isFalse);
    expect((r.data as Map)['here'], isTrue);
    // The page offers no button this computer has no answer to.
    expect(
      (r.data as Map)['can'],
      allOf(
        contains('soulseek.download'),
        isNot(contains('soulseek.try_else')),
      ),
    );
    // The page asks each device for its VPN, to search on the one that has it.
    expect((await rpc.call('soulseek.vpn', {})).data, {'vpnUp': false});
    vpn = true;
    expect((await rpc.call('soulseek.vpn', {})).data, {'vpnUp': true});
    expect(links, isEmpty);
    r = await rpc.call('soulseek.connect', {});
    expect(r.code, 'unavailable');
    expect(r.error, why);
    expect(links, isEmpty);

    // No login for the household yet: set one here, no phone needed.
    why = null;
    r = await rpc.call('soulseek.connect', {});
    expect(r.code, 'unavailable');
    expect(r.error, contains('Settings → Soulseek'));
    expect(links, isEmpty);

    login = {'username': 'me', 'password': 'pw', 'listen_port': 50000};
    r = await rpc.call('soulseek.folder', {
      'username': 'peer',
      'folder': r'@@music\A\B',
    });
    expect(r.code, 'offline', reason: 'opening a folder never logs in');
    expect(links, isEmpty);
    r = await rpc.call('soulseek.search', {'query': 'c'}, id: 's1');
    expect(r.ok, isTrue, reason: r.error);
    final found = r.data as Map;
    expect(found['responses'], 1);
    expect(found['files'], 1);
    expect(found['searchId'], 's1');
    expect(events.last.$1, 's1');
    expect((events.last.$2 as Map)['kind'], 'rows');
    expect(rpc.owns('s1'), isTrue);
    expect(rpc.owns('other'), isFalse);
    expect(mac.session.phase, SoulseekPhase.online);

    r = await rpc.call('search.rows', {'searchId': 's1', 'view': 'files'});
    expect(r.ok, isTrue, reason: r.error);

    // The search matched one song; its folder holds three.
    r = await rpc.call('soulseek.folder', {
      'username': 'peer',
      'folder': r'@@music\A\B',
    });
    expect(r.ok, isTrue, reason: r.error);
    final whole = (r.data as Map)['files'] as List;
    expect(whole, hasLength(3));
    expect([
      for (final f in whole) ((f as Map)['file'] as Map)['filename'],
    ], contains(r'@@music\A\B\03 - E.flac'));
    r = await rpc.call('soulseek.folder', {
      'username': 'peer',
      'folder': 'gone',
    });
    expect(r.ok, isFalse);

    r = await rpc.call('soulseek.download', {
      'username': 'peer',
      'searchId': 's1',
      'files': [
        {'filename': r'@@music\A\B\01 - C.flac', 'size': 1000},
      ],
    });
    expect(r.ok, isTrue, reason: r.error);
    expect((r.data as Map)['jobId'], 'job-1');
    final (items, tier) = queued.single;
    expect(tier, 'cd');
    expect(items.single.peer?.username, 'peer');
    expect(items.single.size, 1000);

    r = await rpc.call('soulseek.download', {
      'username': 'peer',
      'files': [
        {'filename': 'x.flac'},
      ],
    });
    expect(r.code, 'bad_args');

    // The phone through this Mac (D23): only while it is online.
    r = await rpc.callForPhone('state', {});
    expect((r.data as Map)['connected'], isTrue);
    r = await rpc.callForPhone('search', {'query': 'c'});
    final phoneId = (r.data as Map)['searchId'] as String;
    for (var i = 0; i < 100; i++) {
      r = await rpc.callForPhone('poll', {'searchId': phoneId, 'from': 0});
      if ((r.data as Map)['done'] == true) break;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect((r.data as Map)['done'], isTrue);
    r = await rpc.callForPhone('poll', {'searchId': phoneId, 'from': 0});
    final answers = (r.data as Map)['responses'] as List;
    expect(answers, hasLength(1));
    final parsed = parseSoulseekResponse(answers.single)!;
    expect(parsed.username, 'peer');
    expect(parsed.files.single.size, 1000);
    r = await rpc.callForPhone('poll', {'searchId': phoneId, 'from': 1});
    expect((r.data as Map)['responses'], isEmpty);
    r = await rpc.callForPhone('download', {
      'username': 'peer',
      'searchId': phoneId,
      'files': [
        {'filename': parsed.files.single.filename, 'size': 1000},
      ],
    });
    expect(r.ok, isTrue, reason: r.error);
    expect(queued, hasLength(2));

    r = await rpc.call('soulseek.disconnect', {});
    expect((r.data as Map)['connected'], isFalse);
    r = await rpc.callForPhone('search', {'query': 'c'});
    expect(r.code, 'offline', reason: 'the phone never logs this Mac in');
    await mac.close();
  });
}

Future<void> pumpUntil(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue);
}
