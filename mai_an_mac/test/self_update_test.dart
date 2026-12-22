// The Companion updating itself from GitHub releases (4.3): check, the
// daily gate, download + checksum + unpack + version check, the swap
// script's hand-off, and the cases where it must not install.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:mai_an_core/releases.dart';
import '../src/home.dart';
import '../src/self_update.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late HttpServer server;
  late String base;
  late MaiAnHome home;
  late Settings settings;
  var zipBytes = utf8.encode('pretend zip');
  var tag = 'v4.3.0';
  var hits = 0;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('selfupd');
    home = MaiAnHome('${tmp.path}/home');
    settings = Settings.load(home);
    zipBytes = utf8.encode('pretend zip');
    tag = 'v4.3.0';
    hits = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((req) async {
      final res = req.response;
      if (req.uri.path == '/repos/o/r/releases/latest') {
        hits++;
        final v = tag.substring(1);
        res.write(
          jsonEncode({
            'tag_name': tag,
            'name': 'Mai An $v',
            'body': '- Faster',
            'html_url': 'https://github.com/o/r/releases/tag/$tag',
            'published_at': '2026-12-10T10:00:00Z',
            'draft': false,
            'prerelease': false,
            'assets': [
              {
                'name': companionZipName(v),
                'size': zipBytes.length,
                'browser_download_url': '$base/dl/zip',
                'digest':
                    'sha256:${sha256.convert(utf8.encode('pretend zip'))}',
              },
              {
                'name': companionLinuxName(v, 'x64'),
                'size': zipBytes.length,
                'browser_download_url': '$base/dl/zip',
                'digest':
                    'sha256:${sha256.convert(utf8.encode('pretend zip'))}',
              },
            ],
          }),
        );
      } else if (req.uri.path == '/dl/zip') {
        res.add(zipBytes);
      } else {
        res.statusCode = 404;
      }
      await res.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await tmp.delete(recursive: true);
  });

  SelfUpdate make({
    Directory? bundle,
    bool dev = false,
    String unpackedVersion = '4.3.0',
    List<List<String>>? spawned,
    void Function()? quit,
    DateTime Function()? clock,
    bool linux = false,
    Abi abi = Abi.linuxX64,
    Map<String, String> env = const {},
    bool endsWithPage = false,
  }) => SelfUpdate(
    endsWithPage: endsWithPage,
    linux: linux,
    abi: abi,
    environment: env,
    home: home,
    settings: settings,
    version: '4.2.0',
    bundle:
        bundle ?? Directory('${tmp.path}/Applications/Mai An Companion.app'),
    devBuild: dev,
    github: GithubReleases(
      repo: 'o/r',
      api: Uri.parse('$base/'),
      allowHost: (u) => u.host == '127.0.0.1',
    ),
    quit: quit,
    clock: clock,
    spawn: (script, args) async => spawned?.add([script, ...args]),
    unzip: (zip, to) async => Directory(
      linux
          ? '${to.path}/${SelfUpdate.linuxFolder}/bin'
          : '${to.path}/${SelfUpdate.appName}.app/Contents',
    ).createSync(recursive: true),
    bundleVersion: (_) async => unpackedVersion,
  );

  test('bundleOf finds the .app around maian', () {
    expect(
      SelfUpdate.bundleOf(
        '/Applications/Mai An Companion.app/Contents/Resources/maian',
      )?.path,
      '/Applications/Mai An Companion.app',
    );
    expect(SelfUpdate.bundleOf('/usr/local/bin/dart'), isNull);
    expect(SelfUpdate.bundleOf('maian'), isNull);
  });

  test('a newer release is offered, with its notes', () async {
    final u = make();
    expect(await u.check(), isTrue);
    final j = u.toJson();
    expect(j['available'], isTrue);
    expect(j['latest'], '4.3.0');
    expect(j['notes'], '• Faster');
    expect(j['why_not'], isNull);
    expect(j['checked_at'], isNotNull);
  });

  test('the same or an older release is not', () async {
    tag = 'v4.2.0';
    final u = make();
    await u.check();
    expect(u.available, isFalse);
    expect(u.toJson()['notes'], '');
  });

  test('daily: once per 23 hours, and never when switched off', () async {
    var now = DateTime(2026, 12, 10, 9);
    final u = make(clock: () => now);
    await u.checkIfDue();
    await u.checkIfDue();
    expect(hits, 1);
    now = now.add(const Duration(hours: 23));
    await u.checkIfDue();
    expect(hits, 2);
    u.auto = false;
    now = now.add(const Duration(days: 2));
    await u.checkIfDue();
    expect(hits, 2);
    expect(make().auto, isFalse, reason: 'saved');
  });

  test('install: download, check, unpack, hand off, quit', () async {
    final spawned = <List<String>>[];
    var quits = 0;
    final u = make(spawned: spawned, quit: () => quits++);
    await u.check();
    await u.install();
    expect(u.error, isNull);
    expect(u.phase, 'restarting');
    expect(quits, 1);
    expect(spawned, hasLength(1));
    final [script, p, app, dest, log] = spawned.single;
    expect(File(script).readAsStringSync(), swapScript);
    expect(p, '$pid');
    expect(app, endsWith('updates/companion/staged/Mai An Companion.app'));
    expect(dest, endsWith('Applications/Mai An Companion.app'));
    expect(log, endsWith('swap.log'));
  });

  test('a damaged download is thrown away, nothing restarts', () async {
    zipBytes = utf8.encode('pretend zap');
    final spawned = <List<String>>[];
    final u = make(spawned: spawned);
    await u.check();
    await u.install();
    expect(u.error, contains('damaged'));
    expect(u.phase, 'idle');
    expect(spawned, isEmpty);
    expect(
      File('${u.dir.path}/${companionZipName('4.3.0')}').existsSync(),
      isFalse,
    );
  });

  test('an app inside that is another version: refused', () async {
    final spawned = <List<String>>[];
    final u = make(spawned: spawned, unpackedVersion: '4.1.0');
    await u.check();
    await u.install();
    expect(u.error, contains('4.1.0'));
    expect(spawned, isEmpty);
  });

  test('a developer build checks but never installs', () async {
    final spawned = <List<String>>[];
    final u = make(dev: true, spawned: spawned);
    await u.check();
    expect(u.available, isTrue);
    expect(u.toJson()['why_not'], contains('developer build'));
    await u.install();
    expect(spawned, isEmpty);
    expect(u.error, contains('developer build'));
  });

  test('the swap script parses', () async {
    final f = File('${tmp.path}/swap.sh')..writeAsStringSync(swapScript);
    final r = await Process.run('/bin/bash', ['-n', f.path]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
  });

  group('Linux', () {
    final installed = '/home/u/.local/share/mai-an-companion';

    test('bundleOf finds the installed folder around bin/maian', () {
      expect(SelfUpdate.bundleOf('$installed/bin/maian')?.path, installed);
      expect(SelfUpdate.bundleOf('/usr/bin/maian'), isNull);
    });

    test('the bundle for this processor is offered; none for others', () async {
      final u = make(linux: true, bundle: Directory(installed));
      await u.check();
      expect(u.available, isTrue);
      final other = make(
        linux: true,
        abi: Abi.linuxArm64,
        bundle: Directory(installed),
      );
      await other.check();
      expect(other.available, isFalse, reason: 'the release has x64 only');
      final none = make(
        linux: true,
        abi: Abi.linuxRiscv64,
        bundle: Directory(installed),
      );
      expect(none.whyNot, contains('processor'));
    });

    test('install under systemd: hands the unit to the swap script', () async {
      final spawned = <List<String>>[];
      var quits = 0;
      final u = make(
        linux: true,
        bundle: Directory(installed),
        spawned: spawned,
        quit: () => quits++,
        env: const {'INVOCATION_ID': 'abc'},
      );
      await u.check();
      await u.install();
      expect(u.error, isNull);
      expect(quits, 1);
      final [script, p, folder, dest, log, unit] = spawned.single;
      expect(File(script).readAsStringSync(), linuxSwapScript);
      expect(p, '$pid');
      expect(folder, endsWith('updates/companion/staged/mai-an-companion'));
      expect(dest, installed);
      expect(log, endsWith('swap.log'));
      expect(unit, 'maian.service');
    });

    test('started by hand: no unit, the script starts it itself', () async {
      final spawned = <List<String>>[];
      final u = make(
        linux: true,
        bundle: Directory(installed),
        spawned: spawned,
      );
      await u.check();
      await u.install();
      expect(spawned.single.last, '');
    });

    test('opened from its app icon: the new one ends with its page too, '
        'even though the desktop has a unit id', () async {
      final spawned = <List<String>>[];
      final u = make(
        linux: true,
        bundle: Directory(installed),
        spawned: spawned,
        env: {'INVOCATION_ID': 'gnome'},
        endsWithPage: true,
      );
      await u.check();
      await u.install();
      expect(spawned.single.sublist(spawned.single.length - 2), ['', 'page']);
      expect(linuxSwapScript, contains('--no-open --quit-with-page'));
    });

    test('the Linux swap script parses', () async {
      final f = File('${tmp.path}/swap.sh')..writeAsStringSync(linuxSwapScript);
      final r = await Process.run('/bin/bash', ['-n', f.path]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
    });

    test(
      'the swap itself: folder replaced, old one kept aside, started',
      () async {
        final dest = Directory('${tmp.path}/share/mai-an-companion')
          ..createSync(recursive: true);
        File('${dest.path}/VERSION').writeAsStringSync('4.2.0');
        final fresh = Directory('${tmp.path}/staged/mai-an-companion/bin')
          ..createSync(recursive: true);
        File('${fresh.parent.path}/VERSION').writeAsStringSync('4.3.0');
        // A stand-in maian that records it was started.
        File('${fresh.path}/maian')..writeAsStringSync(
          '#!/bin/bash\necho "\$@" > "\$(dirname "\$0")/../started"\n',
        );
        await Process.run('chmod', ['+x', '${fresh.path}/maian']);
        final f = File('${tmp.path}/swap.sh')
          ..writeAsStringSync(linuxSwapScript);
        final dead = await Process.start('true', []);
        await dead.exitCode;
        final r = await Process.run('/bin/bash', [
          f.path,
          '${dead.pid}',
          fresh.parent.path,
          dest.path,
          '${tmp.path}/swap.log',
          '',
        ]);
        expect(
          r.exitCode,
          0,
          reason: File('${tmp.path}/swap.log').readAsStringSync(),
        );
        expect(File('${dest.path}/VERSION').readAsStringSync(), '4.3.0');
        expect(File('${dest.path}.old/VERSION').readAsStringSync(), '4.2.0');
        final started = File('${dest.path}/started');
        for (var i = 0; i < 50 && !started.existsSync(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(started.readAsStringSync().trim(), 'serve --headless');
      },
    );

    test('in a container: checks, never installs', () async {
      final spawned = <List<String>>[];
      final u = make(
        linux: true,
        bundle: Directory(installed),
        spawned: spawned,
        env: const {'MAIAN_CONTAINER': '1'},
      );
      await u.check();
      expect(u.whyNot, contains('container'));
      await u.install();
      expect(spawned, isEmpty);
    });

    test('the set-aside folder goes when the new one starts', () {
      final b = Directory('${tmp.path}/x/mai-an-companion')
        ..createSync(recursive: true);
      final old = Directory('${b.path}.old')..createSync();
      make(linux: true, bundle: b).start(firstAfter: const Duration(hours: 1));
      expect(old.existsSync(), isFalse);
    });
  });
}
