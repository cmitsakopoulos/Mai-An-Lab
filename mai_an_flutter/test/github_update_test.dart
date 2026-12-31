import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/releases.dart';
import 'package:mai_an_lab/sync/app_update.dart';
import 'package:mai_an_lab/sync/app_update_view.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/update_check.dart';

/// Updates from GitHub releases (4.3): no Companion needed. A local server
/// stands in for api.github.com and its downloads.

const pkg = 'lab.maian.port';

class FakePlatform implements AppUpdatePlatform {
  FakePlatform(this.dir, this.mine);
  final Directory dir;
  AppBuild mine;
  AppBuild? engine;

  /// What a downloaded APK says it is, by its bytes' first word.
  AppBuild? Function(String path)? archive;
  final installs = <(String, String?)>[];
  final _results = StreamController<InstallResult>.broadcast();

  void emit(String status, [String? package]) =>
      _results.add((status, null, package));

  @override
  Stream<InstallResult> get results => _results.stream;
  @override
  Future<AppBuild?> info() async => mine;
  @override
  Future<AppBuild?> packageInfo(String package) async =>
      package == engine?.package ? engine : null;
  @override
  Future<AppBuild?> archiveInfo(String path) async => archive?.call(path);
  @override
  Future<String> sha256Of(String path) async =>
      '${sha256.convert(File(path).readAsBytesSync())}';
  @override
  Future<bool> canInstall() async => true;
  @override
  Future<void> openInstallSettings() async {}
  @override
  Future<void> install(String path, {String? package}) async =>
      installs.add((path, package));
  @override
  Future<Directory> downloadDir() async =>
      Directory('${dir.path}/dl')..createSync(recursive: true);
}

AppBuild build(
  String name,
  int code, {
  String package = pkg,
  List<String> signers = const [releaseSigner],
  String apkPath = '',
  int lastUpdateTime = 0,
}) => AppBuild(
  package: package,
  versionCode: code,
  versionName: name,
  apkPath: apkPath,
  signers: signers,
  lastUpdateTime: lastUpdateTime,
);

void main() {
  late Directory tmp;
  late HttpServer gh;
  late String base;
  late FakePlatform platform;
  late AppUpdater app, engine;
  late UpdateChecker checker;
  late Map<String, Object?> prefs;
  late List<int> appApk, engineApk, installedApk, macEngineApk;
  var latestTag = 'v0.4.0';
  var engineCreated = '2026-12-10T09:00:00Z';
  var checks = 0;
  var checkUpdates = true;
  var prompts = <AppUpdater>[];
  late DateTime now;

  Map<String, Object?> releaseJson(String tag) {
    final v = tag.substring(1);
    return {
      'tag_name': tag,
      'name': 'Mai An $v',
      'body': '## What changed\n\n- **Faster** search\n- [Docs](https://x)',
      'html_url': 'https://github.com/o/r/releases/tag/$tag',
      'published_at': '2026-12-10T10:00:00Z',
      'assets': [
        {
          'name': phoneApkName(v),
          'size': appApk.length,
          'browser_download_url': '$base/dl/app.apk',
          'digest': 'sha256:${sha256.convert(appApk)}',
        },
        {
          'name': engineApkName(v),
          'size': engineApk.length,
          'browser_download_url': '$base/dl/engine.apk',
          'digest': 'sha256:${sha256.convert(engineApk)}',
          'created_at': engineCreated,
        },
      ],
    };
  }

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('gh_update_');
    appApk = utf8.encode('app ${'new apk bytes' * 500}');
    engineApk = utf8.encode('engine ${'engine bytes' * 200}');
    macEngineApk = utf8.encode('engine ${'built on the Mac' * 200}');
    installedApk = utf8.encode('installed bytes' * 100);
    latestTag = 'v0.4.0';
    engineCreated = '2026-12-10T09:00:00Z';
    checks = 0;
    checkUpdates = true;
    prompts = [];
    now = DateTime.utc(2026, 12, 11, 12);
    prefs = {};
    gh = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${gh.port}';
    gh.listen((req) async {
      final p = req.uri.path;
      final res = req.response;
      if (p == '/repos/o/r/releases/latest') {
        checks++;
        res.write(jsonEncode(releaseJson(latestTag)));
      } else if (p.startsWith('/repos/o/r/releases/tags/')) {
        final tag = p.split('/').last;
        if (tag == 'v0.3.0') {
          res.write(jsonEncode(releaseJson(tag)));
        } else {
          res.statusCode = 404;
        }
      } else if (p == '/dl/app.apk') {
        res.add(appApk);
      } else if (p == '/dl/engine.apk') {
        res.add(engineApk);
      } else if (p == '/api/v1/app/engine.apk') {
        // The paired Mac's copy (PLAN_ONBOARDING O4).
        res.add(macEngineApk);
      } else if (p == '/api/v1/app/status') {
        res.write('{"status":"ok"}');
      } else {
        res.statusCode = 404;
      }
      await res.close();
    });
    final mine = File('${tmp.path}/base.apk')..writeAsBytesSync(installedApk);
    platform = FakePlatform(tmp, build('0.3.0', 4, apkPath: mine.path));
    // A download is what its first word says.
    platform.archive = (path) {
      final head = utf8.decode(File(path).readAsBytesSync().take(6).toList());
      return head.startsWith('engine')
          ? build('0.1.0', 900, package: soulseekEnginePackage)
          : build('0.4.0', 5);
    };
    final github = GithubReleases(
      repo: 'o/r',
      api: Uri.parse('$base/'),
      allowHost: (u) => u.host == '127.0.0.1',
    );
    app = AppUpdater(
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
      platform: platform,
      github: github,
    )..onAvailable = prompts.add;
    engine = AppUpdater.engine(
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
      platform: platform,
      github: github,
    )..preferGithub = (() => app.fromGithub);
    app.engine = engine;
    await app.init();
    await engine.init();
    checker = UpdateChecker(
      app: app,
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
      enabled: () => checkUpdates,
      github: github,
      clock: () => now,
    );
  });

  tearDown(() async {
    CompanionClient.appHeaders = const {};
    checker.dispose();
    await gh.close(force: true);
    tmp.deleteSync(recursive: true);
  });

  test(
    'a newer release: offered once, downloaded, checked, installed',
    () async {
      expect(await checker.check(), isTrue);
      expect(app.state, AppUpdateState.available);
      expect(app.fromGithub, isTrue);
      expect(app.offerLabel, '0.4.0');
      expect(app.notes, "What changed\n\n• Faster search\n• Docs");
      expect(prompts, [app]);
      expect(checker.latest!.versionName, '0.4.0');
      expect(prefs[UpdateChecker.lastCheckPref], now.toIso8601String());

      await checker.check();
      expect(prompts, hasLength(1), reason: 'once per release');

      await app.update();
      expect(app.state, AppUpdateState.installing);
      final (path, target) = platform.installs.single;
      expect(File(path).readAsBytesSync(), appApk);
      expect(target, isNull);
      platform.emit('installed');
      await pumpEventQueue();
      expect(app.state, AppUpdateState.upToDate);
    },
  );

  test('the release we run is up to date; an older one is nothing', () async {
    latestTag = 'v0.3.0';
    await checker.check();
    expect(app.state, AppUpdateState.upToDate);
    latestTag = 'v0.2.9';
    await checker.check();
    expect(app.state, AppUpdateState.none);
    expect(prompts, isEmpty);
  });

  test("the computer's build wins unless GitHub's is newer", () async {
    final c = CompanionClient('127.0.0.1', port: 1, authToken: 't');
    final mac = {
      'package': pkg,
      'version_code': 5,
      'version_name': '0.4.0',
      'sha256': '${sha256.convert(utf8.encode('mac'))}',
      'size': 3,
      'path': '/api/v1/app/apk',
    };
    await app.handleOffer(c, mac);
    await checker.check(); // GitHub has 0.4.0 too
    expect(app.fromGithub, isFalse);
    expect(app.offerLabel, '0.4.0 (5)');
    latestTag = 'v0.5.0';
    await checker.check();
    expect(app.fromGithub, isTrue);
    expect(app.offerLabel, '0.5.0');
    // Pings keep coming: GitHub's stays the one in use.
    await app.handleOffer(c, mac);
    expect(app.fromGithub, isTrue);
  });

  test('the same release on both: the source shows, and can switch', () async {
    final c = CompanionClient('127.0.0.1', port: 1, authToken: 't');
    final mac = {
      'package': pkg,
      'version_code': 5,
      'version_name': '0.4.0',
      'sha256': '${sha256.convert(utf8.encode('mac'))}',
      'size': 2048,
      'path': '/api/v1/app/apk',
    };
    await app.handleOffer(c, mac);
    expect(appUpdateTitle(app), 'Mai An 0.4.0 is ready');
    expect(updateSourceText(app), 'From your computer · 2 kB');
    expect(app.otherOffer, isNull, reason: 'GitHub not checked yet');

    await checker.check(); // GitHub has 0.4.0 too
    expect(app.fromGithub, isFalse);
    expect(app.otherOffer?['source'], 'github');
    expect(updateSourceText(app), 'From your computer · 2 kB · also on GitHub');
    expect(prompts, [app], reason: 'one prompt for one release');

    await app.useOther();
    expect(app.fromGithub, isTrue);
    expect(app.state, AppUpdateState.available);
    expect(updateSourceText(app), startsWith('From GitHub · '));
    expect(updateSourceText(app), endsWith(' · also on your computer'));
    expect(appUpdateNotificationText(app), startsWith('From GitHub ('));
    expect(prompts, [app], reason: 'switching source is no new update');

    // The choice holds through pings and checks; back to the Mac on asking.
    await app.handleOffer(c, mac);
    await checker.check();
    expect(app.fromGithub, isTrue);
    await app.useOther();
    expect(app.fromGithub, isFalse);

    // A newer release on GitHub leaves nothing to switch to.
    latestTag = 'v0.5.0';
    await checker.check();
    expect(app.fromGithub, isTrue);
    expect(app.otherOffer, isNull);
  });

  test("a rebuild of what we run comes only from the computer", () async {
    final c = CompanionClient('127.0.0.1', port: 1, authToken: 't');
    latestTag = 'v0.3.0';
    await checker.check();
    await app.handleOffer(c, {
      'package': pkg,
      'version_code': 4,
      'version_name': '0.3.0',
      'sha256': '${sha256.convert(utf8.encode('rebuild'))}',
      'size': 3,
      'path': '/api/v1/app/apk',
    });
    expect(app.isRebuild, isTrue);
    expect(appUpdateTitle(app), 'New build of Mai An 0.3.0');
    expect(app.otherOffer, isNull);
  });

  test('a download signed with another key is refused', () async {
    platform.archive = (_) => build('0.4.0', 5, signers: ['someone-else']);
    await checker.check();
    await app.update();
    expect(app.state, AppUpdateState.failed);
    expect(app.error, contains('signed'));
    expect(platform.installs, isEmpty);
  });

  test("a download that isn't newer, or isn't this app, is refused", () async {
    platform.archive = (_) => build('0.4.0', 4);
    await checker.check();
    await app.update();
    expect(app.state, AppUpdateState.failed);
    expect(app.error, contains("isn't newer"));

    platform.archive = (_) => build('0.4.0', 5, package: 'com.evil');
    await app.update();
    expect(app.error, contains('com.evil'));

    platform.archive = (_) => null;
    await app.update();
    expect(app.error, contains("couldn't read"));
    expect(platform.installs, isEmpty);
  });

  test('a development build is told before anything downloads', () async {
    platform.mine = build(
      '0.3.0',
      4,
      signers: ['debug-key'],
      apkPath: platform.mine.apkPath,
    );
    await app.init();
    await checker.check();
    expect(app.state, AppUpdateState.failed);
    expect(app.keyMismatch, isTrue);
    expect(app.error, contains('development build'));
    expect(prompts, isEmpty);
  });

  test('a damaged download is refused', () async {
    await checker.check();
    appApk = utf8.encode('app tampered');
    // Same size, so it's the hash that catches it.
    appApk = [
      ...appApk,
      ...List.filled(checker.app.offerSize - appApk.length, 0),
    ];
    await app.update();
    expect(app.state, AppUpdateState.failed);
    expect(app.error, contains('checksum'));
    expect(platform.installs, isEmpty);
  });

  test('daily: only when on, and only once a day', () async {
    checkUpdates = false;
    await checker.checkIfDue();
    expect(checks, 0);
    checkUpdates = true;
    await checker.checkIfDue();
    expect(checks, 1);
    now = now.add(const Duration(hours: 5));
    await checker.checkIfDue();
    expect(checks, 1);
    now = now.add(const Duration(hours: 20));
    await checker.checkIfDue();
    expect(checks, 2);
  });

  test('GitHub unreachable: a plain message, the offer kept', () async {
    await checker.check();
    await gh.close(force: true);
    expect(await checker.check(), isFalse);
    expect(checker.error, contains("Couldn't reach GitHub"));
    expect(app.state, AppUpdateState.available);
  });

  test('no engine: Install fetches the one of this version', () async {
    expect(engine.build, isNull);
    await checker.check();
    expect(engine.offer, isNull, reason: 'Soulseek is opt-in');
    await checker.installEngine();
    final (path, target) = platform.installs.single;
    expect(target, soulseekEnginePackage);
    expect(File(path).readAsBytesSync(), engineApk);
    expect(engine.offerLabel, '0.3.0', reason: "this app's release");
    expect(checker.error, isNull);
  });

  test(
    'a release engine that turns out to be another app is refused',
    () async {
      latestTag = 'v0.4.0';
      // No release for this version and the latest has no engine.
      platform.mine = build('0.9.0', 4, apkPath: platform.mine.apkPath);
      await app.init();
      engineApk = [];
      await checker.installEngine();
      expect(platform.installs, isEmpty);
      expect(engine.state, isNot(AppUpdateState.installing));
    },
  );

  test('GitHub fails: the paired Mac\'s engine is installed instead', () async {
    // GitHub's file turns out to be another app: refused.
    engineApk = utf8.encode('bogus ${'bytes' * 200}');
    await engine.handleOffer(
      CompanionClient('127.0.0.1', port: gh.port, authToken: 't'),
      {
        'package': soulseekEnginePackage,
        'version_code': 900,
        'version_name': '0.1.0',
        'sha256': '${sha256.convert(macEngineApk)}',
        'size': macEngineApk.length,
        'debuggable': false,
        'path': '/api/v1/app/engine.apk',
      },
    );
    await checker.installEngine();
    final (path, target) = platform.installs.single;
    expect(target, soulseekEnginePackage);
    expect(File(path).readAsBytesSync(), macEngineApk);
    expect(checker.error, isNull);
    expect(engine.state, AppUpdateState.installing);
  });

  test('GitHub fails and no Mac offers one: the failure is shown', () async {
    engineApk = utf8.encode('bogus ${'bytes' * 200}');
    await checker.installEngine();
    expect(platform.installs, isEmpty);
    expect(engine.state, AppUpdateState.failed);
    expect(engine.error, isNotEmpty);
  });

  test('Android older than 10: the engine is never fetched', () async {
    checker.androidSdk = 28;
    expect(checker.engineUnsupported, isTrue);
    final before = checks;
    await checker.installEngine();
    expect(platform.installs, isEmpty);
    expect(checks, before, reason: 'GitHub not asked');
    expect(checker.error, UpdateChecker.engineTooOld);
    checker.androidSdk = 29;
    expect(checker.engineUnsupported, isFalse);
  });

  test('an installed engine comes along with an app update', () async {
    final eFile = File('${tmp.path}/engine.apk')..writeAsBytesSync([1, 2, 3]);
    platform.engine = build(
      '0.1.0',
      800,
      package: soulseekEnginePackage,
      apkPath: eFile.path,
      lastUpdateTime: DateTime.utc(2026, 12, 1).millisecondsSinceEpoch,
    );
    await checker.check();
    expect(engine.fromGithub, isTrue);
    expect(engine.state, AppUpdateState.available);
    expect(app.engineFirst, isTrue);

    final done = app.update();
    // The download is checked on another thread: as long as that takes.
    for (var i = 0; i < 200 && platform.installs.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(platform.installs.first.$2, soulseekEnginePackage);
    platform.emit('installed', soulseekEnginePackage);
    await done;
    expect(platform.installs.last.$2, isNull);
  });

  test('an engine installed after the release (a newer, computer-built one) '
      'is left alone', () async {
    final eFile = File('${tmp.path}/engine.apk')..writeAsBytesSync([1, 2, 3]);
    platform.engine = build(
      '0.1.0',
      990,
      package: soulseekEnginePackage,
      apkPath: eFile.path,
      lastUpdateTime: DateTime.utc(2026, 12, 11).millisecondsSinceEpoch,
    );
    await checker.check();
    expect(engine.offer, isNull);
    expect(app.engineFirst, isFalse);
  });

  test('Not now: the reminder shows until dismissed', () async {
    await checker.check();
    expect(app.deferred, isFalse);
    await app.decline();
    expect(app.deferred, isTrue);
    await checker.check();
    expect(prompts, hasLength(1), reason: 'no new dialog');
    expect(app.deferred, isTrue);
    await app.dismissReminder();
    expect(app.deferred, isFalse);
    // A newer release brings both back.
    latestTag = 'v0.5.0';
    appApk = utf8.encode('app ${'newer still' * 500}');
    await checker.check();
    expect(prompts, hasLength(2));
    await app.decline();
    expect(app.deferred, isTrue);
  });

  test('release notes read as plain text', () {
    expect(
      plainReleaseNotes(
        '# 4.3.0\r\n\r\n\r\n\r\n### Added\n- **Updates** from `GitHub`\n'
        '  * see [the plan](docs/PLAN.md)',
      ),
      '4.3.0\n\nAdded\n• Updates from GitHub\n  • see the plan',
    );
  });
}
