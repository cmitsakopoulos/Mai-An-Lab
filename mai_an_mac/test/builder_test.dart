import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../src/builder.dart';
import '../src/home.dart';
import '../src/reports.dart';
import '../src/server.dart';
import '../src/ui_server.dart';
import '../src/updates.dart';
import 'helpers/memory_vault.dart';
import 'updates_test.dart' show writeApk;

/// Building the phone app from the page (with a fake `flutter`), and the
/// background services the page switches on and off.

late Directory tmp;
late CompanionServer srv;
late UiServer ui;
late String project;
late String fakeBin;

String get uiBase => 'http://127.0.0.1:${ui.port}';

const h = {'x-maian': '1', 'content-type': 'application/json'};

Future<({int status, Map<String, Object?> json})> post(
  String url, [
  Object? body,
  Map<String, String> headers = h,
]) async {
  final c = HttpClient();
  try {
    final r = await c.postUrl(Uri.parse(url));
    headers.forEach(r.headers.set);
    r.write(jsonEncode(body ?? {}));
    final resp = await r.close();
    final text = await resp.transform(utf8.decoder).join();
    return (
      status: resp.statusCode,
      json: (text.isEmpty ? {} : jsonDecode(text)) as Map<String, Object?>,
    );
  } finally {
    c.close(force: true);
  }
}

/// A `flutter` that runs [script] (bash) in the project folder.
void fakeFlutter(String script) {
  final f = File(
    '$fakeBin/flutter',
  )..writeAsStringSync('#!/bin/bash\necho "\$@" > "\$PWD/args.txt"\n$script\n');
  Process.runSync('chmod', ['+x', f.path]);
}

Future<void> settle() async {
  for (var i = 0; i < 200 && srv.builder.running; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('maian_build_');
    final home = MaiAnHome('${tmp.path}/home');
    srv = CompanionServer(
      home: home,
      settings: Settings.load(home)..set('receive_dir', '${tmp.path}/recv'),
      port: 0,
      pin: '1234',
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
      downloadCredentialVault: MemoryVault(),
    );
    srv.notifier = (_, _) {};
    await srv.start();
    ui = UiServer(srv, port: 0);
    await ui.start();
    project = '${tmp.path}/app';
    fakeBin = '${tmp.path}/bin';
    Directory(fakeBin).createSync(recursive: true);
    File('$project/pubspec.yaml')
      ..createSync(recursive: true)
      ..writeAsStringSync('name: app\nversion: 0.4.0+7\n');
    writeApk('${tmp.path}/built.apk', code: 8, name: '0.4.0');
    srv.builder.setProject(project);
    srv.builder.shellEnv = () async => {
      'PATH': '$fakeBin:/usr/bin:/bin',
      'BUILT': '${tmp.path}/built.apk',
    };
  });

  tearDown(() async {
    await ui.stop();
    await srv.stop();
    tmp.deleteSync(recursive: true);
  });

  group('build from the page', () {
    test('builds, raises the build number, and offers the APK', () async {
      fakeFlutter(r'''
echo "Running Gradle task 'assembleRelease'..."
mkdir -p build/app/outputs/flutter-apk
cp "$BUILT" build/app/outputs/flutter-apk/app-release.apk
echo "✓ Built build/app/outputs/flutter-apk/app-release.apk (9.1MB)"
''');
      await post('$uiBase/api/build/option', {'name': 'bump', 'on': true});
      final r = await post('$uiBase/api/build/start');
      expect(r.json['started'], true);
      await settle();
      final b = srv.builder;
      expect(b.phase, 'done', reason: b.error);
      expect(b.built, '0.4.0 (8)');
      expect(srv.updates.offer?['version_code'], 8);
      expect(srv.updates.current?['source'], 'built here');
      expect(
        File('$project/pubspec.yaml').readAsStringSync(),
        contains('version: 0.4.0+8'),
      );
      expect(
        File('$project/args.txt').readAsStringSync().trim(),
        'build apk --release --target-platform android-arm64',
      );
      expect(b.lines, contains(startsWith('✓ Built')));
      expect(srv.settings.get('build_last_ms'), isA<int>());
      final s = await srv.snapshot();
      expect((s['build'] as Map)['phase'], 'done');
      expect(s['receive_dir'], '${tmp.path}/recv');
      expect(srv.updates.hold, isFalse);
    });

    test('all architectures when 64-bit ARM only is off', () async {
      fakeFlutter(r'''
mkdir -p build/app/outputs/flutter-apk
cp "$BUILT" build/app/outputs/flutter-apk/app-release.apk
''');
      srv.builder.setOption('arm64', false);
      await srv.builder.build();
      expect(
        File('$project/args.txt').readAsStringSync().trim(),
        'build apk --release',
      );
      expect(
        File('$project/pubspec.yaml').readAsStringSync(),
        contains('0.4.0+7'),
      );
    });

    test('a failed build says what went wrong and offers nothing', () async {
      fakeFlutter(r'''
echo "FAILURE: Build failed with an exception." >&2
echo "* What went wrong:" >&2
echo "Execution failed for task ':app:minifyReleaseWithR8'." >&2
exit 1
''');
      await srv.builder.build();
      expect(srv.builder.phase, 'failed');
      expect(srv.builder.error, contains('minifyReleaseWithR8'));
      expect(srv.updates.current, isNull);
    });

    test('no new APK is a failure, not a stale offer', () async {
      fakeFlutter('echo ok');
      await srv.builder.build();
      expect(srv.builder.phase, 'failed');
      expect(srv.builder.error, contains('no new APK'));
    });

    test('no flutter on PATH', () async {
      srv.builder.shellEnv = () async => {'PATH': '/usr/bin:/bin'};
      await srv.builder.build();
      expect(srv.builder.phase, 'failed');
      expect(srv.builder.error, contains('PATH'));
    });

    const copyApk = r'''
mkdir -p build/app/outputs/flutter-apk
cp "$BUILT" build/app/outputs/flutter-apk/app-release.apk
''';

    test('the bump raises kAppBuildNumber with pubspec', () async {
      fakeFlutter(copyApk);
      File('$project/lib/core/app_version.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('const int kAppBuildNumber = 7;\n');
      // Asked for by the start call, though the switch is off.
      await post('$uiBase/api/build/start', {'bump': true});
      await settle();
      expect(srv.builder.phase, 'done', reason: srv.builder.error);
      expect(
        File('$project/pubspec.yaml').readAsStringSync(),
        contains('version: 0.4.0+8'),
      );
      expect(
        File('$project/lib/core/app_version.dart').readAsStringSync(),
        'const int kAppBuildNumber = 8;\n',
      );
      expect(
        (await srv.snapshot())['build'],
        containsPair('line_count', isA<int>()),
      );
    });

    test('bump false at start wins over the switch', () async {
      fakeFlutter(copyApk);
      srv.builder.setOption('bump', true);
      await post('$uiBase/api/build/start', {'bump': false});
      await settle();
      expect(
        File('$project/pubspec.yaml').readAsStringSync(),
        contains('0.4.0+7'),
      );
    });

    group('link library', () {
      late Directory rust;
      late File lib;
      setUp(() {
        rust = Directory('${tmp.path}/maian_p2p')..createSync();
        File('${rust.path}/build.sh').writeAsStringSync(r'''
echo "$@" > ran.txt
mkdir -p ../app/android/app/src/main/jniLibs/arm64-v8a
echo so > ../app/android/app/src/main/jniLibs/arm64-v8a/libmaian_p2p.so
''');
        File('${rust.path}/src/lib.rs')
          ..createSync(recursive: true)
          ..writeAsStringSync('// rust');
        lib = File(
          '$project/android/app/src/main/jniLibs/arm64-v8a/libmaian_p2p.so',
        );
        fakeFlutter(copyApk);
      });

      test('built first when missing', () async {
        expect(srv.builder.toJson()['rust_stale'], true);
        await srv.builder.build();
        expect(srv.builder.phase, 'done', reason: srv.builder.error);
        expect(
          File('${rust.path}/ran.txt').readAsStringSync().trim(),
          '--android',
        );
        expect(lib.existsSync(), isTrue);
      });

      test('built again when its source is newer', () async {
        lib
          ..createSync(recursive: true)
          ..writeAsStringSync('old');
        lib.setLastModifiedSync(
          DateTime.now().subtract(const Duration(hours: 1)),
        );
        await srv.builder.build();
        expect(File('${rust.path}/ran.txt').existsSync(), isTrue);
      });

      test('left alone when fresh, or when switched off', () async {
        lib
          ..createSync(recursive: true)
          ..writeAsStringSync('new');
        File('${rust.path}/src/lib.rs').setLastModifiedSync(
          DateTime.now().subtract(const Duration(hours: 1)),
        );
        expect(srv.builder.toJson()['rust_stale'], false);
        await srv.builder.build();
        expect(File('${rust.path}/ran.txt').existsSync(), isFalse);
        lib.deleteSync();
        srv.builder.setOption('rust', false);
        await srv.builder.build();
        expect(srv.builder.phase, 'done');
        expect(File('${rust.path}/ran.txt').existsSync(), isFalse);
      });

      test('a failed library build fails the build', () async {
        File(
          '${rust.path}/build.sh',
        ).writeAsStringSync('echo boom >&2; exit 3');
        await srv.builder.build();
        expect(srv.builder.phase, 'failed');
        expect(srv.builder.error, contains('link library'));
        expect(File('$project/args.txt').existsSync(), isFalse);
      });
    });

    test('cancel stops the build', () async {
      fakeFlutter('sleep 20');
      final done = srv.builder.build();
      for (var i = 0; i < 100 && !File('$project/args.txt').existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await post('$uiBase/api/build/cancel');
      await done.timeout(const Duration(seconds: 5));
      expect(srv.builder.phase, 'cancelled');
    });

    test('without one chosen, the app beside the checkout is found', () {
      final app = Directory('${tmp.path}/repo/mai_an_flutter')
        ..createSync(recursive: true);
      final from = Directory('${tmp.path}/repo/mai_an_mac/cli')
        ..createSync(recursive: true);
      expect(guessFlutterProject(from.path), app.path);
      expect(guessFlutterProject(from.parent.path), app.path);
    });

    test('says when this computer lacks the signing key', () {
      final g = File('$project/android/app/build.gradle.kts');
      expect(AppBuilder.keyMissing(project), isFalse, reason: 'another app');
      g
        ..createSync(recursive: true)
        ..writeAsStringSync('rootProject.file("key.properties")');
      expect(AppBuilder.keyMissing(project), isTrue);
      expect(srv.builder.toJson()['key_missing'], contains('signing key'));
      final k = File('$project/android/key.properties')
        ..writeAsStringSync('storeFile=../our.jks\nkeyAlias=a\n');
      expect(AppBuilder.keyMissing(project), isTrue);
      File('$project/android/our.jks').writeAsStringSync('k');
      expect(AppBuilder.keyMissing(project), isFalse);
      k.writeAsStringSync('storeFile=$project/android/our.jks\n');
      expect(srv.builder.toJson().containsKey('key_missing'), isFalse);
    });

    test('cancelled or failed: the build number goes back', () async {
      final v = File('$project/lib/core/app_version.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('const int kAppBuildNumber = 7;\n');
      srv.builder.setOption('bump', true);
      final was = File('$project/pubspec.yaml').readAsStringSync();
      fakeFlutter('echo "Error: no"; exit 1');
      await srv.builder.build();
      expect(srv.builder.phase, 'failed');
      expect(File('$project/pubspec.yaml').readAsStringSync(), was);
      expect(v.readAsStringSync(), contains('= 7;'));
      // Edited meanwhile: the edit stays.
      fakeFlutter('echo "# mine" >> pubspec.yaml; exit 1');
      await srv.builder.build();
      expect(
        File('$project/pubspec.yaml').readAsStringSync(),
        allOf(contains('0.4.0+8'), contains('# mine')),
      );
    });

    test('cancelled before flutter starts: it never does', () async {
      fakeFlutter('sleep 20');
      final env = Completer<Map<String, String>>();
      srv.builder.shellEnv = () => env.future;
      final done = srv.builder.build();
      srv.builder.cancel();
      env.complete({'PATH': '$fakeBin:/usr/bin:/bin'});
      await done.timeout(const Duration(seconds: 3));
      expect(srv.builder.phase, 'cancelled');
      expect(File('$project/args.txt').existsSync(), isFalse);
    });

    test('one that ignores the stop is ended, with what it started', () async {
      fakeFlutter('''
trap "" TERM
(trap "" TERM; echo \$BASHPID > child.txt; while true; do sleep 1; done) &
while true; do sleep 1; done''');
      final done = srv.builder.build();
      final child = File('$project/child.txt');
      for (var i = 0; i < 200 && !child.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      srv.builder.cancel();
      await done.timeout(const Duration(seconds: 9));
      expect(srv.builder.phase, 'cancelled');
      final pid = child.readAsStringSync().trim();
      expect(Process.runSync('kill', ['-0', pid]).exitCode, isNot(0));
    });

    test('quitting ends the build, stops Gradle and waits for both', () async {
      fakeFlutter('sleep 20');
      final w = File('$project/android/gradlew')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '#!/bin/bash\nsleep 0.3\necho "\$@" > ../stopped.txt\n',
        );
      Process.runSync('chmod', ['+x', w.path]);
      unawaited(srv.builder.build());
      for (var i = 0; i < 100 && !File('$project/args.txt').existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await srv.builder.close();
      expect(srv.builder.phase, 'cancelled');
      expect(File('$project/stopped.txt').readAsStringSync().trim(), '--stop');
    });

    test('half-made copies go: a full disk, or a Companion killed', () async {
      final dir = srv.updates.dir;
      final half = File('${dir.path}/incoming_current_1.apk.tmp')
        ..writeAsStringSync('half');
      final kept = File('${dir.path}/current.apk')..writeAsStringSync('x');
      AppUpdates(srv.home, srv.settings);
      expect(half.existsSync(), isFalse);
      expect(kept.existsSync(), isTrue);
    });
  });

  group('background services', () {
    Future<int> ping() async {
      final c = HttpClient()..connectionTimeout = const Duration(seconds: 2);
      try {
        final r = await (await c.getUrl(
          Uri.parse('http://127.0.0.1:${srv.port}/api/v1/ping'),
        )).close();
        await r.drain<void>();
        return r.statusCode;
      } on SocketException {
        return -1;
      } finally {
        c.close(force: true);
      }
    }

    test('phone connection off closes the port; on reopens it', () async {
      expect(await ping(), 200);
      await post('$uiBase/api/service', {'name': 'phone', 'on': false});
      expect(await ping(), -1);
      final s = await srv.snapshot();
      expect((s['services'] as Map)['listening'], false);
      await post('$uiBase/api/service', {'name': 'phone', 'on': true});
      expect(await ping(), 200);
      expect(srv.settings.get('svc_phone'), true);
    });

    test(
      'Devices refresh: the Mac re-reads, an absent phone is not asked',
      () async {
        final mac = await post('$uiBase/api/mac/refresh');
        expect(mac.status, 200);
        final phone = await post('$uiBase/api/phone/refresh');
        expect(phone.status, 200);
        expect(phone.json['asked'], false);
      },
    );

    test(
      'the page stays on this Mac: strict CSP, covers only via the phone',
      () async {
        final c = HttpClient();
        try {
          final page = await (await c.getUrl(Uri.parse('$uiBase/'))).close();
          await page.drain<void>();
          final csp = page.headers.value('content-security-policy') ?? '';
          expect(csp, contains("default-src 'self'"));
          expect(csp, contains("img-src 'self' data: blob:"));
          expect(csp, contains("connect-src 'self'"));
          // No phone: the cover can't be fetched, and the Mac never tries itself.
          final cover = await (await c.getUrl(
            Uri.parse(
              '$uiBase/api/ext/cover?u=${Uri.encodeQueryComponent('https://e-cdns-images.dzcdn.net/images/cover/1/250x250.jpg')}',
            ),
          )).close();
          await cover.drain<void>();
          expect(cover.statusCode, 404);
        } finally {
          c.close(force: true);
        }
      },
    );

    test('analysis off: the phone gets 503 with a reason', () async {
      final pair = await post(
        'http://127.0.0.1:${srv.port}/api/v1/pair',
        {'pin': '1234', 'device_name': 'Pixel'},
        const {'content-type': 'application/json'},
      );
      final token = pair.json['token'];
      await srv.setService('offload', false);
      final r = await post(
        'http://127.0.0.1:${srv.port}/api/v1/dsp/match',
        {
          'tracks': [
            {'path': '/a.flac'},
          ],
        },
        {
          'content-type': 'application/json',
          'authorization': 'Bearer $token',
          'x-link-protocol': '3',
        },
      );
      expect(r.status, 503);
      expect(r.json['reason'], 'offload_off');
    });

    test('switches are remembered across restarts', () async {
      await srv.setService('awake', false);
      await srv.setService('beacon', false);
      final again = Settings.load(srv.home);
      expect(again.get('svc_awake'), false);
      expect(again.get('svc_beacon'), false);
      expect((await srv.snapshot())['services'], containsPair('awake', false));
    });

    test('an unknown service is refused', () async {
      final r = await post('$uiBase/api/service', {'name': 'x', 'on': true});
      expect(r.status, 400);
    });
  });

  group('release notes', () {
    void buildsOk() => fakeFlutter(r"""
mkdir -p build/app/outputs/flutter-apk
cp "$BUILT" build/app/outputs/flutter-apk/app-release.apk
""");

    void git(List<String> args) {
      final r = Process.runSync('git', [
        '-C',
        project,
        '-c',
        'user.name=t',
        '-c',
        'user.email=t@t',
        ...args,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
    }

    test('the draft goes with the next build and is cleared', () async {
      buildsOk();
      await post('$uiBase/api/update/draft-notes', {
        'text': '- Fixed the queue\n',
      });
      expect(
        (await srv.snapshot())['update'],
        containsPair('draft_notes', '- Fixed the queue\n'),
      );
      await post('$uiBase/api/build/start');
      await settle();
      expect(srv.builder.phase, 'done', reason: srv.builder.error);
      expect(srv.updates.offer?['notes'], '- Fixed the queue');
      expect(srv.updates.draftNotes, '');
    });

    test('the offered build\'s notes can be edited', () async {
      final r0 = await post('$uiBase/api/update/notes', {'text': 'x'});
      expect(r0.status, 400); // nothing on offer
      await srv.updates.publish('${tmp.path}/built.apk');
      expect(srv.updates.offer?['notes'], '');
      await post('$uiBase/api/update/notes', {'text': 'Faster scans '});
      expect(srv.updates.offer?['notes'], 'Faster scans');
      expect(
        jsonDecode(
          File('${srv.updates.dir.path}/current.json').readAsStringSync(),
        )['notes'],
        'Faster scans',
      );
    });

    test('from git: commits since the last build made here', () async {
      git(['init', '-q']);
      git(['add', '.']);
      git(['commit', '-qm', 'First thing']);
      File('$project/second.txt').writeAsStringSync('x');
      git(['add', '.']);
      git(['commit', '-qm', 'Second thing']);
      var r = await post('$uiBase/api/update/git-notes');
      expect(r.json['text'], '- Second thing\n- First thing');
      buildsOk();
      await post('$uiBase/api/build/start');
      await settle();
      expect(srv.builder.phase, 'done', reason: srv.builder.error);
      r = await post('$uiBase/api/update/git-notes');
      expect(r.json['text'], '');
      File('$project/third.txt').writeAsStringSync('x');
      git(['add', '.']);
      git(['commit', '-qm', 'Third thing']);
      r = await post('$uiBase/api/update/git-notes');
      expect(r.json['text'], '- Third thing');
    });

    test('from git outside a repository says so', () async {
      final r = await post('$uiBase/api/update/git-notes');
      expect(r.status, 400);
      expect('${r.json['error']}', contains('git'));
    });
  });

  group('problem reports', () {
    String phone(String p) => 'http://127.0.0.1:${srv.port}$p';
    Future<String> pair() async =>
        (await post(
              phone('/api/v1/pair'),
              {'pin': '1234', 'device_name': 'Pixel'},
              const {'content-type': 'application/json'},
            )).json['token']
            as String;

    test('needs the pairing token', () async {
      final r = await post(
        phone('/api/v1/report'),
        {'kind': 'bug', 'text': 'x'},
        const {'content-type': 'application/json'},
      );
      expect(r.status, 401);
      expect(srv.reports.items, isEmpty);
    });

    test('kept with its log, listed, notified, copied, deleted', () async {
      final auth = {
        'content-type': 'application/json',
        'authorization': 'Bearer ${await pair()}',
        'x-device-name': 'Pixel',
        'x-link-protocol': '3',
      };
      final notes = <String>[];
      srv.notifier = (t, b) => notes.add('$t: $b');
      final r = await post(phone('/api/v1/report'), {
        'kind': 'bug',
        'text': 'Queue jumped to the start\nafter skipping',
        'app_version': '0.3.0+5',
        'logs': ['12:00:01 player: skip', '12:00:02 queue: reset'],
      }, auth);
      expect(r.status, 200);
      final id = r.json['id'] as String;
      final e = await post(phone('/api/v1/report'), {
        'kind': 'error',
        'error': 'Null check operator used on a null value',
        'stack': '#0 main (file.dart:1)',
        'count': 3,
      }, auth);
      expect(e.status, 200);
      expect(notes, hasLength(2));
      expect(notes.first, contains('Queue jumped to the start'));

      var s = (await srv.snapshot())['reports'] as Map;
      expect(s['unseen'], 2);
      final items = s['items'] as List;
      expect(items.first, containsPair('kind', 'error'));
      expect(items.last, containsPair('title', 'Queue jumped to the start'));
      expect(items.last, containsPair('log_lines', 2));

      final t = await post('$uiBase/api/report/text', {'id': id});
      expect(
        t.json['text'],
        allOf(contains('Pixel'), contains('0.3.0+5'), contains('queue: reset')),
      );
      expect(File('${srv.reports.dir.path}/$id.txt').existsSync(), isTrue);

      await post('$uiBase/api/report/seen');
      s = (await srv.snapshot())['reports'] as Map;
      expect(s['unseen'], 0);

      await post('$uiBase/api/report/delete', {'id': id});
      expect(srv.reports.items, hasLength(1));
      expect(File('${srv.reports.dir.path}/$id.txt').existsSync(), isFalse);
      // Survives a restart.
      expect(ProblemReports(srv.home, srv.settings).items, hasLength(1));
    });

    test('an empty report or a made-up id is refused', () async {
      final auth = {
        'content-type': 'application/json',
        'authorization': 'Bearer ${await pair()}',
      };
      final r = await post(phone('/api/v1/report'), {
        'kind': 'bug',
        'text': ' ',
      }, auth);
      expect(r.status, 400);
      final t = await post('$uiBase/api/report/text', {'id': '../../settings'});
      expect(t.status, 404);
    });
  });
}
