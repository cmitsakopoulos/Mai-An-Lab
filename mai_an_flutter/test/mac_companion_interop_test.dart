// The phone's own Companion code (CompanionClient, the download pipeline,
// BeaconListener) against the Mac program in mai_an_mac, running as the real
// `maian serve` process: the contract between the two halves.
//
// Needs `dart` and the mai_an_mac folder. The media tests also need ffmpeg.
// For updates, MAIAN_TEST_APK or a local Flutter release build takes
// precedence over building a temporary, signed test fixture.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart';
import 'package:mai_an_lab/downloads/companion_download.dart';
import 'package:mai_an_lab/sync/app_update.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/discovery.dart';
import 'package:mai_an_lab/sync/problem_reports.dart';

bool get _hasFfmpeg => [
  '/opt/homebrew/bin/ffmpeg',
  '/usr/local/bin/ffmpeg',
  '/usr/bin/ffmpeg',
].any((p) => File(p).existsSync());

/// A mono 22.05 kHz WAV: a tone with a click every half second.
Uint8List _wav(int secs, {double hz = 220}) {
  const sr = 22050;
  final n = sr * secs;
  final b = ByteData(44 + n * 2);
  void tag(int o, String s) {
    for (var i = 0; i < s.length; i++) {
      b.setUint8(o + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  b.setUint32(4, 36 + n * 2, Endian.little);
  tag(8, 'WAVEfmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little);
  b.setUint16(22, 1, Endian.little);
  b.setUint32(24, sr, Endian.little);
  b.setUint32(28, sr * 2, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  b.setUint32(40, n * 2, Endian.little);
  for (var i = 0; i < n; i++) {
    var v = 0.3 * math.sin(2 * math.pi * hz * i / sr);
    if (i % (sr ~/ 2) < 200) v += 0.6 * (1 - (i % (sr ~/ 2)) / 200);
    b.setInt16(44 + i * 2, (v.clamp(-1.0, 1.0) * 32000).round(), Endian.little);
  }
  return b.buffer.asUint8List();
}

class _Mac {
  _Mac(
    this.proc,
    this.home,
    this.recv,
    this.port,
    this.uiPort,
    this.udp,
    this.out,
  );
  final Process proc;
  final StringBuffer out;
  final String home, recv;
  final int port, uiPort, udp;

  static Future<_Mac> start(String root) async {
    final home = '$root/home', recv = '$root/recv';
    final proc = await Process.start('dart', [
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
      recv,
      // Not this checkout's app: the state reads android/key.properties.
      '--flutter-project',
      '$root/app',
    ], workingDirectory: '../mai_an_mac');
    final out = StringBuffer();
    proc.stdout.transform(utf8.decoder).listen(out.write);
    proc.stderr.transform(utf8.decoder).listen(out.write);
    final started = Completer<void>();
    final sw = Stopwatch()..start();
    unawaited(() async {
      while (sw.elapsed < const Duration(seconds: 60)) {
        if (out.toString().contains('Waiting for the phone')) {
          started.complete();
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      started.completeError(StateError('maian did not start:\n$out'));
    }());
    try {
      await started.future;
      expect('$out', contains('Phone app from  $root/app\n'));
    } catch (_) {
      proc.kill(ProcessSignal.sigkill); // nobody else holds it yet
      rethrow;
    }
    final uiPort = int.parse(File('$home/ui.port').readAsStringSync());
    final http = HttpClient();
    final req = await http.getUrl(
      Uri.parse('http://127.0.0.1:$uiPort/api/state'),
    );
    final state =
        jsonDecode(await utf8.decodeStream(await req.close()))
            as Map<String, Object?>;
    http.close();
    final udp = RegExp(r'UDP (\d+)').firstMatch(out.toString());
    return _Mac(
      proc,
      home,
      recv,
      state['port']! as int,
      uiPort,
      int.parse(udp?.group(1) ?? '0'),
      out,
    );
  }

  /// `maian send ...` as a user would type it.
  Future<ProcessResult> send(List<String> files) => Process.run('dart', [
    'run',
    'cli/maian.dart',
    'send',
    '--home',
    home,
    '--no-dsp',
    '--quality',
    'original',
    ...files,
  ], workingDirectory: '../mai_an_mac');

  Future<void> stop() async {
    proc.kill(ProcessSignal.sigint);
    await proc.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        proc.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
  }
}

Future<AppBuild> _apkBuild(String path) async {
  final r = await Process.run('dart', [
    'test/read_apk_build.dart',
    path,
  ], workingDirectory: '../mai_an_mac');
  if (r.exitCode != 0) throw StateError('Cannot read APK: ${r.stderr}');
  return AppBuild.fromMap(
    jsonDecode(r.stdout as String) as Map<String, Object?>,
  )!;
}

/// Read the archive and record the installer handoff without a device.
class _Platform implements AppUpdatePlatform {
  _Platform(this.dir, this.mine);
  final Directory dir;
  final AppBuild mine;
  final installs = <String>[];
  @override
  Stream<InstallResult> get results => const Stream.empty();
  @override
  Future<AppBuild?> info() async => mine;
  @override
  Future<AppBuild?> packageInfo(String package) async => null;
  @override
  Future<AppBuild?> archiveInfo(String path) => _apkBuild(path);
  @override
  Future<String> sha256Of(String path) async =>
      '${await sha256.bind(File(path).openRead()).first}';
  @override
  Future<bool> canInstall() async => true;
  @override
  Future<void> openInstallSettings() async {}
  @override
  Future<void> install(String path, {String? package}) async =>
      installs.add(path);
  @override
  Future<Directory> downloadDir() async =>
      Directory('${dir.path}/apk_dl')..createSync(recursive: true);
}

File _updateApk(Directory tmp) {
  final supplied = Platform.environment['MAIAN_TEST_APK'];
  if (supplied != null) return File(supplied).absolute;
  final build = File('build/app/outputs/flutter-apk/app-release.apk');
  if (build.existsSync()) return build.absolute;

  final fixture = File('${tmp.path}/interop-fixture.apk');
  final result = Process.runSync('sh', [
    'test/fixtures/build_update_apk.sh',
    fixture.path,
  ]);
  if (result.exitCode != 0) {
    throw StateError('Building the signed test fixture: ${result.stderr}');
  }
  return fixture;
}

/// As the Companion decides it (os_linux.dart).
bool get _hasScreen =>
    Platform.isMacOS ||
    [
      'DISPLAY',
      'WAYLAND_DISPLAY',
    ].any((k) => (Platform.environment[k] ?? '').isNotEmpty);

void main() {
  late Directory tmp;
  late _Mac mac;
  late final apk = _updateApk(tmp);
  final hasMac = Directory('../mai_an_mac').existsSync();

  setUpAll(() async {
    if (!hasMac) return;
    tmp = Directory.systemTemp.createTempSync('maian_interop_');
    mac = await _Mac.start(tmp.path);
  });

  tearDownAll(() async {
    if (!hasMac) return;
    await mac.stop();
    if (Platform.environment['MAIAN_DEBUG'] != null) {
      // ignore: avoid_print
      print(mac.out);
    }
    tmp.deleteSync(recursive: true);
  });

  final skipMac = hasMac ? null : 'needs ../mai_an_mac';
  final skip = skipMac ?? (_hasFfmpeg ? null : 'needs ffmpeg');
  final sdk = Platform.environment['ANDROID_HOME'];
  final hasApk =
      Platform.environment.containsKey('MAIAN_TEST_APK') ||
      File('build/app/outputs/flutter-apk/app-release.apk').existsSync();
  final skipUpdate =
      skipMac ??
      (!hasApk && sdk == null
          ? 'supply MAIAN_TEST_APK or set ANDROID_HOME for the signed fixture'
          : null);

  test(
    'pairing: wrong PIN, right PIN, then the token works',
    skip: skip,
    () async {
      final c = CompanionClient(
        '127.0.0.1',
        port: mac.port,
        deviceName: 'Pixel 8',
      );
      final info = await c.ping();
      expect(info['status'], 'ok');
      expect(info['device'], Platform.isMacOS ? 'macOS' : 'Linux');
      expect(info['authorized'], false);
      expect(c.streamDestination, isNull);
      await expectLater(c.pair('0000'), throwsA(isA<CompanionAuthError>()));
      final token = await c.pair('4821');
      expect(token, isNotEmpty);
      expect((await c.ping())['authorized'], true);
      expect(c.streamDestination, startsWith('pair:'));
      // A fresh client with only the saved token is accepted too.
      final c2 = CompanionClient('127.0.0.1', port: mac.port, authToken: token);
      expect((await c2.ping())['authorized'], true);
      expect(c2.streamDestination, c.streamDestination);
    },
  );

  test(
    'discovery: a phone query is answered with the computer\'s address',
    skip: skip,
    () async {
      final l = BeaconListener(
        port: 0,
        queryPort: mac.udp,
        targets: ['127.0.0.1'],
        localIp: () async => '127.0.0.1',
        holdMulticastLock: false,
      );
      await l.start();
      final sw = Stopwatch()..start();
      while (l.discovered.isEmpty && sw.elapsed < const Duration(seconds: 6)) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      l.stop();
      expect(l.discovered, isNotEmpty);
      final s = l.discovered.values.single;
      expect(s['port'], mac.port);
      expect(s['ip'], '127.0.0.1');
    },
  );

  test(
    'offload switched off on the computer: the run stops with its message',
    skip: skip,
    () async {
      Future<void> setOffload(bool on) async {
        final h = HttpClient();
        try {
          final r = await h.postUrl(
            Uri.parse('http://127.0.0.1:${mac.uiPort}/api/service'),
          );
          r.headers.set('x-maian', '1');
          r.headers.contentType = ContentType.json;
          r.write(jsonEncode({'name': 'offload', 'on': on}));
          expect((await r.close()).statusCode, 200);
        } finally {
          h.close(force: true);
        }
      }

      final c = CompanionClient('127.0.0.1', port: mac.port);
      await c.pair('4821');
      final f = File('${tmp.path}/off.wav')..writeAsBytesSync(_wav(5));
      await setOffload(false);
      try {
        await expectLater(
          c.offloadDsp([f.path], persist: (_) async {}),
          throwsA(
            isA<CompanionHttpError>()
                .having((e) => e.status, 'status', 503)
                .having((e) => e.message, 'message', contains('turned off')),
          ),
        );
      } finally {
        await setOffload(true);
      }
    },
  );

  Future<Map<String, Object?>> uiPost(String path, [Object? body]) async {
    final h = HttpClient();
    try {
      final r = await h.postUrl(
        Uri.parse('http://127.0.0.1:${mac.uiPort}$path'),
      );
      r.headers.set('x-maian', '1');
      r.headers.contentType = ContentType.json;
      r.write(jsonEncode(body ?? {}));
      final resp = await r.close();
      return jsonDecode(await utf8.decodeStream(resp)) as Map<String, Object?>;
    } finally {
      h.close(force: true);
    }
  }

  test(
    'problem reports: queued while away, sent with the log on connecting',
    skip: skip,
    () async {
      final reporter = ProblemReporter(maxLog: 5);
      reporter.log('player: skip');
      reporter.log('queue: reset to 0');
      reporter.recordError(
        StateError('queue index out of range'),
        StackTrace.current,
      );
      reporter.recordError(
        StateError('queue index out of range'),
        StackTrace.current,
      );
      expect(reporter.pending, hasLength(2), reason: 'two frames differ');
      expect(await reporter.report('Queue jumped to the start'), isFalse);
      expect(reporter.pending, hasLength(3));

      final c = CompanionClient(
        '127.0.0.1',
        port: mac.port,
        deviceName: 'Pixel 8',
      );
      await c.pair('4821');
      reporter.connected = () => c;
      await reporter.flush(c);
      expect(reporter.pending, isEmpty);
      expect(await reporter.report('Art missing on the lock screen'), isTrue);

      final h = HttpClient();
      final req = await h.getUrl(
        Uri.parse('http://127.0.0.1:${mac.uiPort}/api/state'),
      );
      final state =
          jsonDecode(await utf8.decodeStream(await req.close()))
              as Map<String, Object?>;
      h.close();
      final reports = state['reports'] as Map;
      expect(reports['total'], 4);
      final items = (reports['items'] as List).cast<Map<String, Object?>>();
      expect(items.first['title'], 'Art missing on the lock screen');
      expect(items.first['device'], 'Pixel 8');
      final bug = items.firstWhere(
        (r) => r['title'] == 'Queue jumped to the start',
      );
      final text = await uiPost('/api/report/text', {'id': bug['id']});
      expect(
        text['text'],
        allOf(contains('queue: reset to 0'), contains('player: skip')),
      );
      await uiPost('/api/report/clear');
    },
  );

  test(
    'release notes: in the offer, and edits reach the phone',
    skip: skipUpdate,
    () async {
      addTearDown(() => uiPost('/api/update/withdraw'));
      final c = CompanionClient('127.0.0.1', port: mac.port);
      await c.pair('4821');
      await uiPost('/api/update/draft-notes', {'text': '- Faster scans'});
      final refused = await uiPost('/api/update/notes', {'text': 'x'});
      expect(refused['error'], 'No app update on offer');
      final h = HttpClient();
      addTearDown(() => h.close(force: true));
      final r = await h.postUrl(
        Uri.parse(
          'http://127.0.0.1:${mac.uiPort}/api/update/upload?name=notes.apk',
        ),
      );
      r.headers.set('x-maian', '1');
      await r.addStream(apk.openRead());
      final uploaded = await r.close();
      expect(
        uploaded.statusCode,
        200,
        reason: await utf8.decodeStream(uploaded),
      );

      var offer = (await c.ping())['app_update'] as Map;
      expect(offer['notes'], '- Faster scans');
      await uiPost('/api/update/notes', {
        'text': '- Faster scans\n- Fixed the queue',
      });
      offer = (await c.ping())['app_update'] as Map;
      expect(offer['notes'], '- Faster scans\n- Fixed the queue');
    },
  );

  test(
    'offload: analyse on the computer, then answered from its cache',
    skip: skip,
    () async {
      final c = CompanionClient('127.0.0.1', port: mac.port);
      await c.pair('4821');
      final a = File('${tmp.path}/Ωmega - one.wav')..writeAsBytesSync(_wav(25));
      final b = File('${tmp.path}/two.wav')
        ..writeAsBytesSync(_wav(25, hz: 330));
      final rows = <FeatureRow>[];
      final progress = <String>[];
      final r = await c.offloadDsp(
        [a.path, b.path],
        persist: (batch) async => rows.addAll(batch),
        progress: (d, t, cur, rate) => progress.add('$d/$t $cur'),
      );
      expect(
        (analysed: r.analysed, failed: r.failed, total: r.total),
        (analysed: 2, failed: 0, total: 2),
      );
      expect(rows.map((x) => x.path), [a.path, b.path]);
      for (final x in rows) {
        expect(x.timbre.length, 272);
        expect(x.featuresVersion, 5);
        expect(x.keyIndex, inInclusiveRange(0, 23));
      }
      expect(
        rows[0].timbre,
        isNot(rows[1].timbre),
        reason: 'different audio, different features',
      );

      // Same tracks again: nothing is uploaded, the Mac cache answers.
      final again = <FeatureRow>[];
      final progress2 = <String>[];
      final r2 = await c.offloadDsp(
        [a.path, b.path],
        persist: (batch) async => again.addAll(batch),
        progress: (d, t, cur, rate) => progress2.add(cur),
      );
      expect(r2.analysed, 2);
      expect(progress2, contains("Loaded from the computer's cache"));
      expect(again.map((x) => x.bpm), rows.map((x) => x.bpm));
      expect(again[0].timbre, rows[0].timbre);
    },
  );

  test(
    'send to the computer files the track under Artist/Album and a state bundle is kept',
    skip: skip,
    () async {
      final c = CompanionClient(
        '127.0.0.1',
        port: mac.port,
        deviceName: 'Pixel 8',
      );
      await c.pair('4821');
      final t = File('${tmp.path}/Ο Δρόμος.flac')
        ..writeAsBytesSync(List.generate(4000, (i) => i % 251));
      final res = await c.pushTrack(t.path, {
        'artist': 'Σωκράτης',
        'album': 'Άλμπουμ',
        'remaining': 0,
      });
      expect(res['duplicate'], false);
      final dest = File('${mac.recv}/Σωκράτης/Άλμπουμ/Ο Δρόμος.flac');
      expect(dest.existsSync(), true);
      expect(dest.readAsBytesSync(), t.readAsBytesSync());
      expect(
        (await c.pushTrack(t.path, {
          'artist': 'Σωκράτης',
          'album': 'Άλμπουμ',
        }))['duplicate'],
        true,
      );

      final zip = File('${tmp.path}/mai_an_lab_state_latest.zip')
        ..writeAsBytesSync([80, 75, 3, 4, 1, 2, 3]);
      final up = await c.uploadStateBundle(zip.path);
      expect(
        File(up['saved_path']! as String).readAsBytesSync(),
        zip.readAsBytesSync(),
      );
    },
  );

  test(
    'The computer to phone: `maian send`, pending list, the phone\'s own downloader, ack',
    skip: skip,
    () async {
      final c = CompanionClient('127.0.0.1', port: mac.port);
      await c.pair('4821');
      final src = File('${tmp.path}/Άλφα - Song.flac')
        ..writeAsBytesSync(List.generate(6000, (i) => (i * 7) % 256));
      final r = await mac.send([src.path]);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      expect('${r.stdout}', contains('Queued 1'));

      final pending = await c.getPendingTransfers();
      expect(pending, hasLength(1));
      final t = pending.single;
      expect(t['title'], 'Άλφα - Song');
      expect(t['extension'], 'flac');

      final dir = Directory('${tmp.path}/phone_downloads')..createSync();
      final saved = await companionDownload(c.streamUrl(t), dir.path);
      expect(saved, hasLength(1));
      expect(File(saved.single).readAsBytesSync(), src.readAsBytesSync());
      expect(saved.single, endsWith('Άλφα - Song.flac'));

      expect(await c.ackTransfers(['${t['id']}']), true);
      expect(await c.getPendingTransfers(), isEmpty);
    },
  );

  test(
    'app update: maian publish, then the phone downloads, verifies, installs',
    skip: skipUpdate,
    () async {
      addTearDown(() => uiPost('/api/update/withdraw'));
      final src = await _apkBuild(apk.path);
      expect(src.package, 'com.mitsakopoulos.maianlab.mai_an_lab');
      expect(src.versionCode, greaterThan(0));
      expect(src.versionName, isNotEmpty);
      expect(src.signers.single, matches(RegExp(r'^[0-9a-f]{64}$')));
      final sha = '${await sha256.bind(apk.openRead()).first}';
      final size = apk.lengthSync();
      final pub = await Process.run('dart', [
        'run',
        'cli/maian.dart',
        'publish',
        '--home',
        mac.home,
        apk.path,
      ], workingDirectory: '../mai_an_mac');
      expect(pub.exitCode, 0, reason: '${pub.stdout}${pub.stderr}');
      expect('${pub.stdout}', contains('Offering Mai An'));

      final c = CompanionClient(
        '127.0.0.1',
        port: mac.port,
        deviceName: 'Pixel 8',
      );
      await c.pair('4821');
      final offer = (await c.ping())['app_update']! as Map<String, Object?>;
      final code = src.versionCode;
      expect(offer['package'], src.package);
      expect(offer['version_code'], code);
      expect(offer['version_name'], src.versionName);
      expect(offer['debuggable'], false);
      expect(offer['signer'], src.signers.single);
      expect(offer['sha256'], sha);
      expect(offer['size'], size);

      // A phone one build behind, on the same package.
      final platform = _Platform(
        tmp,
        AppBuild(
          package: src.package,
          versionCode: code - 1,
          versionName: 'old',
          apkPath: '/nonexistent',
          signers: src.signers,
        ),
      );
      final u = AppUpdater(
        pref: (_) => null,
        savePref: (_, _) async {},
        platform: platform,
      );
      addTearDown(u.dispose);
      addTearDown(() => CompanionClient.appHeaders = const {});
      await u.init();
      await u.handleOffer(c, offer);
      expect(u.state, AppUpdateState.available);
      // A download that dropped at 1 MB last time: only the rest comes (A5).
      const resumeAt = 1 << 20;
      expect(size, greaterThan(resumeAt));
      final dl = await platform.downloadDir();
      final part = File(
        '${dl.path}/mai_an_${code}_${sha.substring(0, 8)}.apk.part',
      );
      await apk.openRead(0, resumeAt).pipe(part.openWrite());
      final initialProgress = <int>[];
      u.addListener(() {
        final p = u.progress;
        if (u.state == AppUpdateState.downloading &&
            p != null &&
            initialProgress.length < 2) {
          initialProgress.add((p * size).round());
        }
      });
      await u.update();
      expect(u.state, AppUpdateState.installing, reason: u.error);
      expect(initialProgress, [
        0,
        resumeAt,
      ], reason: 'resumed at the saved 1 MiB offset');
      expect(dl.listSync().where((f) => f.path.endsWith('.part')), isEmpty);
      expect(await platform.sha256Of(platform.installs.single), sha);

      // The Mac's page saw it all: who, which version, how far.
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      final uri = Uri.parse('http://127.0.0.1:${mac.uiPort}/api/state');
      late Map<String, Object?> st;
      late Map<String, Object?> up;
      final wait = Stopwatch()..start();
      do {
        final req = await http.getUrl(uri);
        st =
            jsonDecode(await utf8.decodeStream(await req.close()))
                as Map<String, Object?>;
        up = st['update']! as Map<String, Object?>;
        if ((up['phone'] as Map?)?['state'] == 'installing') break;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      } while (wait.elapsed < const Duration(seconds: 5));
      expect((up['phone'] as Map?)?['state'], 'installing');
      expect(up['downloads'], 1);
      final clients = (st['clients']! as List).cast<Map<String, Object?>>();
      expect(clients.map((c) => c['app_version']), contains('old+${code - 1}'));
    },
  );

  test(
    'a phone that was never paired gets 401, not data',
    skip: skip,
    () async {
      final stranger = CompanionClient('127.0.0.1', port: mac.port);
      await expectLater(
        stranger.getPendingTransfers(),
        throwsA(isA<CompanionAuthError>()),
      );
    },
  );

  test(
    "the computer's page: closed, then a sign-in link that works once",
    skip: skip,
    () async {
      final c = CompanionClient(
        '127.0.0.1',
        port: mac.port,
        deviceName: 'Pixel 8',
      );
      c.authToken = await c.pair('4821');
      // Open from the start only on a server without a screen.
      if (_hasScreen) {
        expect(await c.pageLink(), isNull, reason: 'closed off a server');
      }
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      final on = await http.postUrl(
        Uri.parse('http://127.0.0.1:${mac.uiPort}/api/page/remote'),
      );
      on.headers
        ..set('x-maian', '1')
        ..contentType = ContentType.json;
      on.write(jsonEncode({'on': true}));
      expect((await on.close()).statusCode, 200);

      final uri = (await c.pageLink())!;
      expect(
        uri.toString(),
        startsWith('http://127.0.0.1:${mac.port}/signin?code='),
      );
      Future<int> open() async {
        final r = await http.getUrl(uri);
        r.followRedirects = false;
        final resp = await r.close();
        await resp.drain<void>();
        return resp.statusCode;
      }

      expect(await open(), 303);
      expect(await open(), 401, reason: 'used');
    },
  );

  test(
    'the household for the Network screen: this computer and the phone',
    skip: skip,
    () async {
      final c = CompanionClient(
        '127.0.0.1',
        port: mac.port,
        deviceName: 'Pixel 9',
      );
      c.authToken = await c.pair('4821');
      c.rttMs = 7;
      c.streamCacheBytes = 8192;
      // A computer with a screen is a Companion (5.0 D2.1, 5.3 fixes N3),
      // Linux without one the server (5.2 D17).
      final role = _hasScreen ? 'companion' : 'server';
      expect((await c.ping())['role'], role);
      final n = (await c.network())!;
      expect((n['me'] as Map)['name'], isA<String>());
      expect((n['me'] as Map)['role'], role);
      final me = (n['phones'] as List).cast<Map<String, Object?>>().firstWhere(
        (p) => p['name'] == 'Pixel 9',
      );
      expect(me['online'], isTrue);
      expect(me['rtt'], 7);
      expect(me['cache'], 8192);
      expect(n['computers'], isEmpty);
      await expectLater(
        CompanionClient('127.0.0.1', port: mac.port).network(),
        throwsA(isA<CompanionAuthError>()),
      );
    },
  );
}
