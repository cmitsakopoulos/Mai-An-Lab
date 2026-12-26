// The comparisons with Flet on a real library (the *_real_* and *_golden
// tests, real_library_test and companion_protocol_test) must never find
// private data by themselves: only an explicit opt-in with an explicit
// disposable copy gives them any. Synthetic files only.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/disk_log.dart';
import 'support/flet_reference.dart';

const _override = 'LIBRARY_GOLDEN';

void main() {
  late Directory tmp;
  late Directory disposable;
  late File sentinel;

  /// A prepared reference as the preparer leaves it, with [changes].
  String reference(String name, [Map<String, String> changes = const {}]) {
    final dir = Directory('${disposable.path}/$name/run-1/goldens')
      ..createSync(recursive: true);
    File('${dir.path}/library.db').writeAsStringSync('synthetic');
    final root = dir.parent.parent.path;
    File('$root/current.json').writeAsStringSync(
      jsonEncode({
        'goldens': dir.path,
        'python': '/usr/bin/python3',
        ...changes,
      }),
    );
    return root;
  }

  FletFixtures? fixtures(Map<String, String> asked) => fletFixtures(
    env: {'HOME': '${tmp.path}/home', ...asked},
    disposable: [disposable.path],
  );

  setUp(() {
    tmp = Directory(
      Directory.systemTemp
          .createTempSync('flet_reference')
          .resolveSymbolicLinksSync(),
    );
    disposable = Directory('${tmp.path}/disposable')..createSync();
    sentinel = File('${tmp.path}/home/private/library.db')
      ..createSync(recursive: true)
      ..writeAsStringSync('sentinel');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('without the opt-in: nothing, and the disk is never asked', () {
    final root = reference('ready');
    for (final asked in <Map<String, String>>[
      {},
      {kFletReference: root, _override: sentinel.path},
      {kRealFixtures: 'true', kFletReference: root},
    ]) {
      final disk = DiskLog();
      final found = IOOverrides.runWithIOOverrides(() => fixtures(asked), disk);
      expect(disk.asked, isEmpty, reason: '$asked');
      expect(found, isNull, reason: '$asked');
    }
  });

  test('the opt-in without an input fails instead of looking for one', () {
    final disk = DiskLog();
    IOOverrides.runWithIOOverrides(() {
      for (final given in [null, '', 'run-1']) {
        final f = fixtures({kRealFixtures: '1', kFletReference: ?given})!;
        expect(() => f.golden('library.db'), throwsArgumentError);
        expect(() => f.path('source'), throwsArgumentError);
        expect(() => f.python, throwsArgumentError);
      }
    }, disk);
    expect(disk.asked, isEmpty);
  });

  test('a prepared reference is used from the folder given', () {
    final root = reference('ready');
    final f = fixtures({kRealFixtures: '1', kFletReference: root})!;
    expect(f.golden('library.db').path, '$root/run-1/goldens/library.db');
    expect(f.path('goldens'), '$root/run-1/goldens');
    expect(f.python, '/usr/bin/python3');
  });

  test('a single export can be given instead', () {
    final file = File('${disposable.path}/library_views.json')..createSync();
    final f = fixtures({kRealFixtures: '1', _override: file.path})!;
    expect(f.golden('library_views.json', override: _override).path, file.path);
  });

  test('an input outside the disposable folders is refused', () {
    final out = Directory('${tmp.path}/home/reference')..createSync();
    File('${out.path}/current.json').writeAsStringSync('{}');
    final link = Link('${disposable.path}/link')..createSync(out.path);
    for (final given in [
      out.path,
      '${disposable.path}/../home/reference',
      link.path,
    ]) {
      final f = fixtures({kRealFixtures: '1', kFletReference: given})!;
      expect(() => f.path('goldens'), throwsArgumentError, reason: given);
    }
    final place = Link('${tmp.path}/prepared')..createSync(out.path);
    expect(
      () => fletFixtures(
        env: {kRealFixtures: '1', kFletReference: place.path},
        disposable: [place.path],
      )!.path('goldens'),
      throwsArgumentError,
      reason: 'a link in the place of a disposable folder',
    );
    final file = Link('${disposable.path}/library.db')
      ..createSync(sentinel.path);
    for (final given in [sentinel.path, file.path]) {
      final f = fixtures({kRealFixtures: '1', _override: given})!;
      expect(
        () => f.golden('library.db', override: _override),
        throwsArgumentError,
        reason: given,
      );
    }
  });

  test('a reference that leads out of its folder is refused', () {
    final private = sentinel.parent.path;
    final other = reference('other');
    for (final (i, goldens) in [
      private,
      '../../home/private',
      '$other/run-1/goldens',
    ].indexed) {
      final root = reference('out$i', {'goldens': goldens});
      final f = fixtures({kRealFixtures: '1', kFletReference: root})!;
      expect(
        () => f.golden('library.db'),
        throwsArgumentError,
        reason: goldens,
      );
    }

    final linked = reference('linked');
    File('$linked/run-1/goldens/library.db').deleteSync();
    Link('$linked/run-1/goldens/library.db').createSync(sentinel.path);
    expect(
      () => fixtures({
        kRealFixtures: '1',
        kFletReference: linked,
      })!.golden('library.db'),
      throwsArgumentError,
    );

    final manifest = reference('manifest');
    File('$manifest/current.json').deleteSync();
    Link('$manifest/current.json').createSync('$other/current.json');
    expect(
      () => fixtures({
        kRealFixtures: '1',
        kFletReference: manifest,
      })!.path('goldens'),
      throwsArgumentError,
    );
  });

  test('the files an export names stay beside it', () {
    final folder = disposable.path;
    File('$folder/library.db').createSync();
    expect(insideFolder(folder, 'library.db'), '$folder/library.db');
    Link('$folder/linked.db').createSync(sentinel.path);
    for (final named in [
      '../home/private/library.db',
      sentinel.path,
      'linked.db',
      '',
    ]) {
      expect(
        () => insideFolder(folder, named),
        throwsArgumentError,
        reason: named,
      );
    }
  });

  test('a folder with a link anywhere in it is refused', () {
    final album = Directory('${disposable.path}/music/album')
      ..createSync(recursive: true);
    File('${album.path}/song.flac').createSync();
    refuseLinks('${disposable.path}/music');
    Link('${album.path}/linked.flac').createSync(sentinel.path);
    expect(() => refuseLinks('${disposable.path}/music'), throwsArgumentError);
  });

  group("Flet's server gets nothing personal", () {
    late File stub;
    late String scratch;

    setUp(() {
      scratch = (Directory('${tmp.path}/scratch')..createSync()).path;
      // Stands in for the server: it uses its settings as Flet's does, and
      // says what it was given.
      stub = File('${tmp.path}/stub.sh')
        ..writeAsStringSync(r'''
mkdir -p "$HOME/Library/Application Support/streamrip"
printf used >> "${STREAMRIP_CONFIG_PATH:-$HOME/Library/Application Support/streamrip/config.toml}"
printf used >> "${TMPDIR:-/nowhere}/decoded.pcm"
[ -z "$APP_FILES_PATH" ] || printf used >> "$APP_FILES_PATH/app.txt"
printf ran > "$1"
/usr/bin/env
''');
    });

    /// A caller with settings of its own at every place Flet looks.
    Map<String, String> caller() {
      final home = '${tmp.path}/home';
      final settings = File('$home/private/config.toml')
        ..writeAsStringSync('sentinel');
      return {
        'PATH': '/usr/bin:/bin',
        'LANG': 'en_US.UTF-8',
        'HOME': home,
        'TMPDIR': '$home/private',
        'STREAMRIP_CONFIG_PATH': settings.path,
        for (final name in [
          'APP_FILES_PATH',
          'FILES_DIR',
          'INTERNAL_STORAGE',
          'FLET_APP_STORAGE_DATA',
          'XDG_CONFIG_HOME',
          'PYTHONPATH',
        ])
          name: '$home/private',
        'SOME_TOKEN': 'secret',
      };
    }

    Map<String, String> homeFiles() => {
      for (final e in Directory('${tmp.path}/home').listSync(recursive: true))
        e.path: e is File ? e.readAsStringSync() : '',
    };

    test('its home, settings and temporary files are new ones', () async {
      final env = caller();
      final before = homeFiles();
      final child = await startPrivately(
        '/bin/sh',
        [stub.path, '${tmp.path}/ran'],
        scratch: scratch,
        env: env,
      );
      final said = await child.stdout.transform(utf8.decoder).join();
      expect(await child.exitCode, 0);
      expect(homeFiles(), before);

      final got = {
        for (final line in const LineSplitter().convert(said))
          line.split('=').first: line.substring(line.indexOf('=') + 1),
      };
      for (final name in ['HOME', 'TMPDIR', 'STREAMRIP_CONFIG_PATH']) {
        expect(got[name], startsWith('$scratch/'), reason: name);
      }
      expect(got['PATH'], env['PATH']);
      expect(got['LANG'], env['LANG']);
      // `sh` adds PWD, SHLVL and _ itself, and macOS the text encoding.
      expect(
        got.keys.toSet().difference({
          'PWD',
          'OLDPWD',
          'SHLVL',
          '_',
          '__CF_USER_TEXT_ENCODING',
        }),
        {'HOME', 'TMPDIR', 'STREAMRIP_CONFIG_PATH', 'PATH', 'LANG'},
      );
      expect(File(got['STREAMRIP_CONFIG_PATH']!).readAsStringSync(), 'used');
      expect(File('${got['TMPDIR']}/decoded.pcm').existsSync(), isTrue);
    });

    test('without a place for them it is not started', () async {
      final env = caller();
      final before = homeFiles();
      await expectLater(
        () => startPrivately(
          '/bin/sh',
          [stub.path, '${tmp.path}/ran'],
          scratch: '${tmp.path}/gone',
          env: env,
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(File('${tmp.path}/ran').existsSync(), isFalse);
      expect(homeFiles(), before);
    });
  });
}
