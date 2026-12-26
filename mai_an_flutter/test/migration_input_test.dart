// The real-library migration check (manual/real_migration_check.dart) must
// never find a library by itself: only an explicit opt-in with an explicit
// disposable copy gives it one. Synthetic files only.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/disk_log.dart';
import 'support/migration_input.dart';

void main() {
  late Directory tmp;
  late Directory disposable;
  late File sentinel;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('migration_input');
    disposable = Directory('${tmp.path}/disposable')..createSync();
    // Where the check used to look, under a made-up home.
    sentinel =
        File(
            '${tmp.path}/home/Library/Application Support/MaiAn/state_backups/'
            'mai_an_lab_state_20990101_000000.zip',
          )
          ..createSync(recursive: true)
          ..writeAsStringSync('sentinel');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  File? input(Map<String, String> asked) => manualMigrationInput({
    'HOME': '${tmp.path}/home',
    ...asked,
  }, disposableRoot: disposable);

  for (final (name, env) in <(String, Map<String, String>)>[
    ('nothing asked', {}),
    ('a path without the opt-in', {kMigrationInput: 'SENTINEL'}),
    (
      'an opt-in that is not 1',
      {kMigrationOptIn: 'true', kMigrationInput: 'SENTINEL'},
    ),
  ]) {
    test('$name: no library, and the disk is never asked', () {
      final disk = DiskLog();
      final found = IOOverrides.runWithIOOverrides(
        () => input({
          for (final e in env.entries)
            e.key: e.value == 'SENTINEL' ? sentinel.path : e.value,
        }),
        disk,
      );
      expect(disk.asked, isEmpty);
      expect(found, isNull);
    });
  }

  test('the opt-in without a path fails instead of looking for one', () {
    final disk = DiskLog();
    IOOverrides.runWithIOOverrides(() {
      expect(() => input({kMigrationOptIn: '1'}), throwsArgumentError);
      expect(
        () => input({kMigrationOptIn: '1', kMigrationInput: 'library.db'}),
        throwsArgumentError,
        reason: 'a relative path',
      );
    }, disk);
    expect(disk.asked, isEmpty);
  });

  test('a library outside the disposable folder is refused', () {
    expect(
      () => input({kMigrationOptIn: '1', kMigrationInput: sentinel.path}),
      throwsArgumentError,
    );
    expect(
      () => input({
        kMigrationOptIn: '1',
        kMigrationInput:
            '${disposable.path}/../home/Library/Application Support/MaiAn/'
            'state_backups/${sentinel.uri.pathSegments.last}',
      }),
      throwsArgumentError,
      reason: 'climbing out',
    );
    final link = Link('${disposable.path}/copy.zip')..createSync(sentinel.path);
    expect(
      () => input({kMigrationOptIn: '1', kMigrationInput: link.path}),
      throwsArgumentError,
      reason: 'a link to the original',
    );
  });

  test('the opt-in with a disposable copy uses that copy', () {
    final copy = File('${disposable.path}/copy.db')..createSync();
    expect(
      input({kMigrationOptIn: '1', kMigrationInput: copy.path})?.path,
      copy.resolveSymbolicLinksSync(),
    );
  });

  group('the library inside a state ZIP', () {
    late String work;
    late File zip;

    setUp(() {
      work = (Directory('${tmp.path}/work')..createSync()).path;
      zip = File('${disposable.path}/state.zip');
    });

    /// Zips [names] from a folder of their own, links kept as links.
    void pack(List<String> names) {
      final made = Process.runSync('zip', [
        '-q',
        '-y',
        zip.path,
        ...names,
      ], workingDirectory: work);
      expect(made.exitCode, 0, reason: '${made.stderr}');
    }

    String target() => '${tmp.path}/out.db';

    void expectRefused() {
      expect(() => copyLibrary(zip, target()), throwsArgumentError);
      expect(
        FileSystemEntity.typeSync(target(), followLinks: false),
        FileSystemEntityType.notFound,
      );
      expect(sentinel.readAsStringSync(), 'sentinel');
    }

    test('one ordinary database is copied, and nothing else', () {
      final db = [...'SQLite format 3\x00'.codeUnits, 0, 255, 13, 10];
      File('$work/library.db').writeAsBytesSync(db);
      File('$work/config.toml').writeAsStringSync('private');
      pack(['library.db', 'config.toml']);
      copyLibrary(zip, target());
      expect(File(target()).readAsBytesSync(), db);
      expect(
        FileSystemEntity.typeSync(target(), followLinks: false),
        FileSystemEntityType.file,
      );
      expect(File('${tmp.path}/config.toml').existsSync(), isFalse);
    });

    test('a linked library.db is refused, its target untouched', () {
      sentinel.writeAsStringSync('sentinel');
      Link('$work/library.db').createSync(sentinel.path);
      pack(['library.db']);
      expectRefused();
    });

    test('a link named like a database is refused', () {
      Link('$work/library.db').createSync('SQLite format 3');
      pack(['library.db']);
      expectRefused();
    });

    test('two entries named library.db are refused', () {
      final db = 'SQLite format 3\x00'.codeUnits;
      File('$work/library.db').writeAsBytesSync(db);
      File('$work/library.dc').writeAsBytesSync(db);
      pack(['library.db', 'library.dc']);
      zip.writeAsBytesSync(
        latin1.encode(
          latin1
              .decode(zip.readAsBytesSync())
              .replaceAll('library.dc', 'library.db'),
        ),
      );
      expectRefused();
    });

    test('no library.db, or one that is no database, is refused', () {
      File('$work/config.toml').writeAsStringSync('private');
      pack(['config.toml']);
      expectRefused();
      File('$work/library.db').writeAsStringSync('not a database');
      pack(['library.db']);
      expectRefused();
    });

    test('a target that is already there is never written through', () {
      File(
        '$work/library.db',
      ).writeAsBytesSync('SQLite format 3\x00'.codeUnits);
      pack(['library.db']);
      Link(target()).createSync(sentinel.path);
      expect(
        () => copyLibrary(zip, target()),
        throwsA(isA<FileSystemException>()),
      );
      expect(sentinel.readAsStringSync(), 'sentinel');
    });
  });
}
