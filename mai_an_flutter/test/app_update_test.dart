import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maian_native/maian_native.dart';
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/sync/app_update.dart';
import 'package:mai_an_lab/sync/app_update_view.dart' show engineAlongText;
import 'package:mai_an_lab/sync/companion_client.dart';

/// The phone's half of app updates: judging the Mac's offer, the download
/// and its checksum, the install hand-off and what is reported back.

class FakePlatform implements AppUpdatePlatform {
  FakePlatform(this.dir, this.mine);
  final Directory dir;
  AppBuild mine;
  AppBuild? engine;
  bool allowed = true;
  final installs = <String>[];
  final installedAs = <String?>[];
  final _results = StreamController<InstallResult>.broadcast();

  void emit(String status, [String? msg, String? package]) =>
      _results.add((status, msg, package));

  @override
  Stream<InstallResult> get results => _results.stream;
  @override
  Future<AppBuild?> info() async => mine;
  @override
  Future<AppBuild?> packageInfo(String package) async =>
      package == engine?.package ? engine : null;

  /// What a downloaded APK says it is (null: unreadable, as off Android).
  AppBuild? archive;
  @override
  Future<AppBuild?> archiveInfo(String path) async => archive;
  @override
  Future<String> sha256Of(String path) async =>
      '${sha256.convert(File(path).readAsBytesSync())}';
  @override
  Future<bool> canInstall() async => allowed;
  @override
  Future<void> openInstallSettings() async {}
  @override
  Future<void> install(String path, {String? package}) async {
    installs.add(path);
    installedAs.add(package);
  }

  @override
  Future<Directory> downloadDir() async =>
      Directory('${dir.path}/dl')..createSync(recursive: true);
}

late Directory tmp;
late HttpServer mac;
late List<int> served;
List<int> engineServed = utf8.encode('engine apk bytes' * 500);
final statuses = <String>[];

/// Progress reports (`got` of `total`), kept apart from the states.
final reported = <List<Object?>>[];
final seenHeaders = <String, String>{};

Map<String, Object?> offerFor(
  List<int> apk, {
  int code = 5,
  String name = '0.4.0',
  String package = 'lab.maian.port',
}) => {
  'package': package,
  'version_code': code,
  'version_name': name,
  'sha256': '${sha256.convert(apk)}',
  'size': apk.length,
  'debuggable': false,
  'path': '/api/v1/app/apk',
};

void main() {
  late FakePlatform platform;
  late AppUpdater u;
  late CompanionClient client;
  late Map<String, Object?> prefs;
  late List<int> installed;
  var prompts = 0;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('app_update_');
    installed = utf8.encode('installed apk bytes' * 100);
    final mineFile = File('${tmp.path}/base.apk')..writeAsBytesSync(installed);
    platform = FakePlatform(
      tmp,
      AppBuild(
        package: 'lab.maian.port',
        versionCode: 4,
        versionName: '0.3.0',
        apkPath: mineFile.path,
      ),
    );
    prefs = {};
    prompts = 0;
    statuses.clear();
    reported.clear();
    seenHeaders.clear();
    served = utf8.encode('new apk bytes' * 1000);
    mac = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    mac.listen((req) async {
      seenHeaders['x-app-version'] = req.headers.value('x-app-version') ?? '';
      seenHeaders['x-engine-version'] =
          req.headers.value('x-engine-version') ?? '-';
      if (req.uri.path == '/api/v1/app/apk') {
        req.response
          ..statusCode = 200
          ..contentLength = served.length
          ..add(served);
      } else if (req.uri.path == '/api/v1/app/engine.apk') {
        req.response
          ..statusCode = 200
          ..contentLength = engineServed.length
          ..add(engineServed);
      } else if (req.uri.path == '/api/v1/app/status') {
        final b = jsonDecode(await utf8.decodeStream(req)) as Map;
        if (b['got'] != null) {
          reported.add([b['state'], b['got'], b['total']]);
          req.response.write('{"status":"ok"}');
          return req.response.close();
        }
        statuses.add(
          b['target'] == null
              ? '${b['state']}'
              : '${b['target']}:${b['state']}',
        );
        req.response.write('{"status":"ok"}');
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });
    u = AppUpdater(
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
      platform: platform,
    )..onAvailable = (_) => prompts++;
    await u.init();
    client = CompanionClient('127.0.0.1', port: mac.port, authToken: 't');
  });

  tearDown(() async {
    CompanionClient.appHeaders = const {};
    await mac.close(force: true);
    tmp.deleteSync(recursive: true);
  });

  test('sends its version to the Mac with every request', () async {
    await client.postAppStatus('downloaded');
    expect(seenHeaders['x-app-version'], '0.3.0+4');
  });

  test('a newer build: prompt once, download, verify, install', () async {
    final offer = offerFor(served);
    await u.handleOffer(client, offer);
    await u.handleOffer(client, offer);
    expect(u.state, AppUpdateState.available);
    expect(prompts, 1);
    expect(u.offerLabel, '0.4.0 (5)');

    await u.update();
    expect(u.state, AppUpdateState.installing);
    expect(platform.installs, hasLength(1));
    expect(File(platform.installs.single).readAsBytesSync(), served);
    await pumpEventQueue();
    expect(statuses, ['downloaded', 'installing']);
    // The Mac hears what has really arrived, ending with all of it.
    expect(reported.first, ['downloading', 0, served.length]);
    expect(reported.last, ['downloading', served.length, served.length]);

    platform.emit('declined');
    await pumpEventQueue();
    expect(u.state, AppUpdateState.available);
    expect(statuses.last, 'declined');
  });

  test('the build we run: up to date, reported as installed once', () async {
    final offer = offerFor(installed, code: 4, name: '0.3.0');
    await u.handleOffer(client, offer);
    await u.handleOffer(client, offer);
    await pumpEventQueue();
    expect(u.state, AppUpdateState.upToDate);
    expect(statuses, ['installed']);
    expect(prompts, 0);
  });

  test('same version, offered since before this one was installed: not again, '
      'unless sent again', () async {
    platform.mine = AppBuild(
      package: 'lab.maian.port',
      versionCode: 4,
      versionName: '0.3.0',
      apkPath: '${tmp.path}/base.apk',
      lastUpdateTime: 2000,
    );
    await u.init();
    final old = {...offerFor(served, code: 4), 'published_at': 1000};
    await u.handleOffer(client, old);
    expect(u.state, AppUpdateState.none);
    expect(prompts, 0);
    await u.handleOffer(client, {...old, 'resent_at': 3000});
    expect(u.state, AppUpdateState.available);
    // A newer version is offered whenever it was put there.
    await u.handleOffer(client, {
      ...offerFor(served, code: 5),
      'published_at': 1000,
    });
    expect(u.state, AppUpdateState.available);
  });

  test('same version, different bytes: a rebuild is offered', () async {
    await u.handleOffer(client, offerFor(served, code: 4, name: '0.3.0'));
    expect(u.state, AppUpdateState.available);
    expect(u.isRebuild, isTrue);
  });

  test('older builds and other apps are ignored', () async {
    await u.handleOffer(client, offerFor(served, code: 3));
    expect(u.state, AppUpdateState.none);
    await u.handleOffer(client, offerFor(served, package: 'com.other'));
    expect(u.state, AppUpdateState.none);
    await u.handleOffer(client, null);
    expect(u.state, AppUpdateState.none);
    expect(prompts, 0);
  });

  group('the download card (L1)', () {
    late _Cards cards;
    setUp(() {
      cards = _Cards();
      u
        ..notify = true
        ..notifyBridge = cards
        ..sourceName = (() => 'Test Mac');
    });

    test('in the background: a ready card with Install, no install', () async {
      u.inForeground = () => false;
      await u.handleOffer(client, offerFor(served));
      await u.update();
      expect(platform.installs, isEmpty);
      expect(u.state, AppUpdateState.available);
      expect(u.downloaded, isTrue);
      final last = cards.calls.last;
      expect(last['job'], 'update');
      expect(last['done'], isTrue);
      expect(last['title'], 'Mai An 0.4.0 is ready');
      expect(last['action'], 'Install');
      expect(last['target'], 'update:install');
      expect(
        cards.calls.where((c) => c['done'] == false).map((c) => c['look']),
        everyElement(containsPair('kind', 'update')),
      );
      // Install from the card: the file is there, nothing downloads again.
      u.inForeground = () => true;
      await u.update();
      expect(platform.installs, hasLength(1));
    });

    test('a failed download: Try again on the card', () async {
      served = utf8.encode('tampered' * 1000);
      await u.handleOffer(
        client,
        offerFor(utf8.encode('new apk bytes' * 1000)),
      );
      await u.update();
      expect(u.state, AppUpdateState.failed);
      final last = cards.calls.last;
      expect(last['title'], "Couldn't download the update");
      expect(last['action'], 'Try again');
      expect(last['target'], 'update:install');
    });

    test('in the foreground: installs, and the card just goes', () async {
      await u.handleOffer(client, offerFor(served));
      await u.update();
      expect(platform.installs, hasLength(1));
      expect(cards.calls.last['done'], isTrue);
      expect(cards.calls.last['action'], isNull);
    });
  });

  group('the path a download takes', () {
    late HttpServer home;
    late CompanionClient atHome;
    late List<String?> homeRanges;
    late List<int> big;

    // The computer at its relayed address sends a part, then nothing; at
    // its home address it serves ranges, as the Companion does.
    setUp(() async {
      AppUpdater.pathCheckEvery = const Duration(milliseconds: 20);
      big = List.generate(200000, (i) => i % 251);
      homeRanges = [];
      home = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      home.listen((req) async {
        if (req.uri.path != '/api/v1/app/apk') {
          req.response.write('{"status":"ok"}');
          return req.response.close();
        }
        final r = req.headers.value('range');
        homeRanges.add(r);
        final from = r == null
            ? 0
            : int.parse(RegExp(r'bytes=(\d+)-').firstMatch(r)![1]!);
        if (r != null) {
          req.response
            ..statusCode = 206
            ..headers.set(
              'content-range',
              'bytes $from-${big.length - 1}/${big.length}',
            );
        }
        req.response
          ..contentLength = big.length - from
          ..add(big.sublist(from));
        await req.response.close();
      });
      atHome = CompanionClient('127.0.0.1', port: home.port, authToken: 't');
    });
    tearDown(() async {
      AppUpdater.pathCheckEvery = const Duration(seconds: 2);
      await home.close(force: true);
    });

    Future<(HttpServer, CompanionClient, Completer<void>)> relayed({
      bool drop = false,
    }) async {
      final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => s.close(force: true));
      final began = Completer<void>();
      s.listen((req) async {
        if (req.uri.path != '/api/v1/app/apk') {
          req.response.write('{"status":"ok"}');
          return req.response.close();
        }
        final sock = await req.response.detachSocket(writeHeaders: false);
        sock.write('HTTP/1.1 200 OK\r\ncontent-length: ${big.length}\r\n\r\n');
        sock.add(big.sublist(0, 50000));
        await sock.flush();
        if (!began.isCompleted) began.complete();
        if (drop) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          sock.destroy();
        }
      });
      return (
        s,
        CompanionClient('127.0.0.1', port: s.port, authToken: 't'),
        began,
      );
    }

    Map<String, Object?> build() => {...offerFor(big)};

    test('home Wi-Fi turns up on the way: it carries on there', () async {
      final (_, slow, began) = await relayed();
      var live = slow;
      u.liveClient = () => live;
      await u.handleOffer(slow, build());
      final done = u.update();
      await began.future;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      live = atHome;
      await done.timeout(const Duration(seconds: 5));
      expect(u.state, AppUpdateState.installing);
      expect(homeRanges, ['bytes=50000-']);
      expect(File(platform.installs.single).readAsBytesSync(), big);
    });

    test('the link drops: waits for it, then carries on', () async {
      final (_, slow, _) = await relayed(drop: true);
      var live = slow, waited = 0;
      u
        ..liveClient = (() => live)
        ..linkBack = (_) async {
          waited++;
          live = atHome;
          return true;
        };
      await u.handleOffer(slow, build());
      await u.update().timeout(const Duration(seconds: 5));
      expect(u.state, AppUpdateState.installing);
      expect((waited, homeRanges.length), (1, 1));
    });

    test('the user says no to a costlier path: it stops, resumable', () async {
      final (_, slow, _) = await relayed(drop: true);
      u
        ..liveClient = (() => slow)
        ..linkBack = ((_) async => true)
        ..pathGuard = () =>
            () async => false;
      await u.handleOffer(slow, build());
      await u.update().timeout(const Duration(seconds: 5));
      expect(u.state, AppUpdateState.failed);
      expect(homeRanges, isEmpty);
    });

    test('another computer took over: not its build', () async {
      final (_, slow, began) = await relayed();
      final other = CompanionClient(
        '127.0.0.1',
        port: home.port,
        authToken: 'other',
      );
      u.liveClient = () => other;
      await u.handleOffer(slow, build());
      final done = u.update();
      await began.future;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(homeRanges, isEmpty);
      // Cancel ends one on a silent link at once.
      u.cancel();
      await done.timeout(const Duration(seconds: 2));
      expect(u.state, AppUpdateState.available);
    });

    test('looks for a direct path first, and holds the link', () async {
      final log = <String>[];
      u
        ..liveClient = (() => atHome)
        ..findDirect = ((_) async => log.add('direct'))
        ..holdLink = (job) async {
          log.add('hold');
          await job();
          log.add('let go');
        };
      await u.handleOffer(atHome, build());
      await u.update();
      expect(log, ['hold', 'direct', 'let go']);
    });
  });

  test('a damaged download is refused and never installed', () async {
    final offer = offerFor(served);
    served = utf8.encode('tampered' * 1000);
    await u.handleOffer(client, offer);
    await u.update();
    expect(u.state, AppUpdateState.failed);
    expect(u.error, contains('checksum'));
    expect(platform.installs, isEmpty);
    await pumpEventQueue();
    expect(statuses, contains('failed'));
  });

  test('installs not allowed yet: ask, then carry on when back', () async {
    platform.allowed = false;
    await u.handleOffer(client, offerFor(served));
    await u.update();
    expect(u.state, AppUpdateState.needsPermission);
    expect(platform.installs, isEmpty);
    platform.allowed = true;
    await u.resumed();
    expect(u.state, AppUpdateState.installing);
    expect(platform.installs, hasLength(1));
  });

  test('"Not now" stops the prompt for that build only', () async {
    await u.handleOffer(client, offerFor(served));
    expect(prompts, 1);
    await u.decline();
    u = AppUpdater(
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
      platform: platform,
    )..onAvailable = (_) => prompts++;
    await u.init();
    await u.handleOffer(client, offerFor(served));
    expect(u.state, AppUpdateState.available);
    expect(prompts, 1);
    served = utf8.encode('newer still' * 1000);
    await u.handleOffer(client, offerFor(served, code: 6));
    expect(prompts, 2);
  });

  group('Soulseek engine', () {
    late AppUpdater e;
    var enginePrompts = 0;
    Map<String, Object?> engineOffer({int code = 3, String? signer}) => {
      ...offerFor(engineServed, code: code, name: '1.0.0'),
      'package': soulseekEnginePackage,
      'path': '/api/v1/app/engine.apk',
      'signer': ?signer,
    };

    setUp(() async {
      enginePrompts = 0;
      platform.mine = AppBuild(
        package: platform.mine.package,
        versionCode: 4,
        versionName: '0.3.0',
        apkPath: platform.mine.apkPath,
        signers: const ['mai-an-key'],
      );
      e = AppUpdater.engine(
        pref: (k) => prefs[k],
        savePref: (k, v) async => prefs[k] = v,
        platform: platform,
      )..onAvailable = (_) => enginePrompts++;
      await e.init();
      u.engine = e;
      u.trustedSigners = const ['mai-an-key'];
    });

    test(
      'not installed: the Mac\'s engine is offered as a first install',
      () async {
        expect(e.enabled, isTrue);
        expect(e.build, isNull);
        await e.handleOffer(client, engineOffer());
        expect(e.state, AppUpdateState.available);
        expect(enginePrompts, 1);
        // The app's own offer is not the engine's.
        await e.handleOffer(client, offerFor(served));
        expect(e.state, AppUpdateState.none);
      },
    );

    test('"Update now" installs the engine first, then the app', () async {
      await u.handleOffer(client, offerFor(served));
      await e.handleOffer(client, engineOffer());
      expect(engineAlongText(u), contains('Soulseek engine 1.0.0 (3)'));

      final run = u.update();
      await _untilInstalling(platform, soulseekEnginePackage);
      expect(u.chaining, isTrue);
      expect(platform.installedAs, [soulseekEnginePackage]);
      expect(File(platform.installs.single).readAsBytesSync(), engineServed);
      // Android reports the engine installed; the app goes next.
      platform.engine = AppBuild(
        package: soulseekEnginePackage,
        versionCode: 3,
        versionName: '1.0.0',
        apkPath: '${tmp.path}/engine_base.apk',
        lastUpdateTime: 1,
      );
      platform.emit('installed', null, soulseekEnginePackage);
      await run;
      expect(e.state, AppUpdateState.upToDate);
      expect(u.state, AppUpdateState.installing);
      expect(platform.installedAs, [soulseekEnginePackage, null]);
      await pumpEventQueue();
      expect(
        statuses,
        containsAllInOrder([
          'engine:downloaded',
          'engine:installing',
          'engine:installed',
          'downloaded',
          'installing',
        ]),
      );
      // The Mac learns the engine's version from every request.
      expect(seenHeaders['x-engine-version'], '1.0.0+3');
    });

    test('a failed engine install doesn\'t hold the app back', () async {
      await u.handleOffer(client, offerFor(served));
      await e.handleOffer(client, engineOffer());
      final run = u.update();
      // The engine downloads over a real socket first: under a busy suite
      // that takes longer than one event-queue pump, and a result sent
      // before the install starts is never heard.
      await _untilInstalling(platform, soulseekEnginePackage);
      platform.emit('failed', 'no space', soulseekEnginePackage);
      await run;
      expect(e.state, AppUpdateState.failed);
      expect(u.state, AppUpdateState.installing);
    });

    test('an engine signed with another key is refused unseen', () async {
      e.trustedSigners = const ['mai-an-key'];
      await e.handleOffer(client, engineOffer(signer: 'dotnet-key'));
      expect(e.state, AppUpdateState.failed);
      expect(e.error, contains("Mai An's key"));
      expect(enginePrompts, 0);
      await e.update();
      expect(platform.installs, isEmpty);
    });

    test('blocked while Soulseek is online', () async {
      final blocked = AppUpdater.engine(
        pref: (k) => prefs[k],
        savePref: (k, v) async => prefs[k] = v,
        platform: platform,
        installBlocked: () => 'Go offline first',
      );
      await blocked.init();
      await blocked.handleOffer(client, engineOffer());
      await blocked.update();
      expect(blocked.state, AppUpdateState.failed);
      expect(blocked.error, 'Go offline first');
      expect(platform.installs, isEmpty);
    });

    test('install results reach only their own updater', () async {
      await u.handleOffer(client, offerFor(served));
      await e.handleOffer(client, engineOffer());
      u.engine = null;
      await u.update();
      expect(u.state, AppUpdateState.installing);
      platform.emit('failed', 'engine trouble', soulseekEnginePackage);
      await pumpEventQueue();
      expect(u.state, AppUpdateState.installing);
      expect(e.state, AppUpdateState.failed);
    });
  });

  test('an install Android never answers is given up on', () async {
    // Play Protect's "scan this app?" cancelled: no result ever comes.
    u.installGrace = const Duration(milliseconds: 10);
    await u.handleOffer(client, offerFor(served));
    await u.update();
    expect(u.state, AppUpdateState.installing);
    await u.resumed();
    expect(u.state, AppUpdateState.failed);
    expect(u.error, AppUpdater.interruptedMessage);
    await pumpEventQueue();
    expect(statuses.last, 'failed');
    // Try again: the download is reused, the install starts afresh.
    await u.update();
    expect(u.state, AppUpdateState.installing);
    expect(platform.installs, hasLength(2));
    expect(platform.installs.toSet(), hasLength(1));
  });

  test('a result within the grace keeps the install', () async {
    u.installGrace = const Duration(milliseconds: 200);
    await u.handleOffer(client, offerFor(served));
    await u.update();
    final back = u.resumed();
    platform.emit('declined');
    await back;
    expect(u.state, AppUpdateState.available);
    expect(u.error, isEmpty);
  });

  test('"Send again" on the Mac asks once more, even after Not now', () async {
    final offer = offerFor(served);
    await u.handleOffer(client, offer);
    expect(prompts, 1);
    await u.decline();
    await u.handleOffer(client, offer);
    expect(prompts, 1);
    await u.handleOffer(client, {...offer, 'resent_at': 1});
    expect(prompts, 2);
    expect(u.state, AppUpdateState.available);
    await u.handleOffer(client, {...offer, 'resent_at': 1});
    expect(prompts, 2);
  });

  test('"Send again" frees an install stuck without a result', () async {
    final offer = offerFor(served);
    await u.handleOffer(client, offer);
    await u.update();
    expect(u.state, AppUpdateState.installing);
    await u.handleOffer(client, offer);
    expect(u.state, AppUpdateState.installing);
    await u.handleOffer(client, {...offer, 'resent_at': 2});
    expect(u.state, AppUpdateState.available);
    expect(prompts, 2);
    await u.update();
    expect(u.state, AppUpdateState.installing);
  });

  test('an install failure is shown and reported', () async {
    await u.handleOffer(client, offerFor(served));
    await u.update();
    platform.emit('failed', 'it is signed with a different key');
    await pumpEventQueue();
    expect(u.state, AppUpdateState.failed);
    expect(u.error, contains('different key'));
    expect(statuses.last, 'failed');
  });
}

/// Waits (real time, up to 10 s) until [package]'s install has been handed
/// to the platform.
Future<void> _untilInstalling(FakePlatform platform, String package) async {
  for (var i = 0; i < 500 && !platform.installedAs.contains(package); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(platform.installedAs, contains(package));
}

class _Cards implements NotificationBridge {
  final calls = <Map<String, Object?>>[];
  @override
  Stream<NotificationAction> get actions => const Stream.empty();
  @override
  Future<void> showProgress({
    required String job,
    required String title,
    required String content,
    required int progress,
    required int total,
    required bool done,
    required bool cancellable,
    String? actionLabel,
    String? actionTarget,
    Map<String, Object?> look = const {},
  }) async => calls.add({
    'job': job,
    'title': title,
    'content': content,
    'done': done,
    'action': actionLabel,
    'target': actionTarget,
    'look': look,
  });
  @override
  Future<void> showAlert({
    required String key,
    required String title,
    required String content,
    String navigateTo = '',
    String? actionLabel,
    String? actionTarget,
    bool urgent = false,
    String icon = '',
    String channel = '',
    int timeoutMs = 0,
    String? replyTo,
  }) async {}
  @override
  Future<void> cancelAlert(String key) async {}
}
