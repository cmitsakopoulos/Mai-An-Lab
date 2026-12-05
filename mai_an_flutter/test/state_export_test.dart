// Phase 4f: state bundles. Flet's test_state_export.py, ported, and the ZIP
// reader and writer. (The live cross-checks against Flet's state_export.py
// are on the `flet` branch.)
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_lab/core/zip_archive.dart';
import 'package:mai_an_lab/data/state_export.dart';
import 'package:sqlite3/sqlite3.dart';

import 'fixtures.dart';

late Directory tmp;
late String dbPath, configPath, bundleDir;

Future<void> _makeDb(String path, {String title = 'Song'}) async {
  final db = fletDb(path);
  db.execute("INSERT INTO artists(name) VALUES ('Artist')");
  db.execute("INSERT INTO albums(title, artist_id) VALUES ('Album', 1)");
  db.execute(
    "INSERT INTO tracks(path, title, album_id) VALUES ('/m/a.flac', ?, 1)",
    [title],
  );
  db.close();
}

List<Object?> _titles(String path) {
  final db = sqlite3.open(path, mode: OpenMode.readOnly);
  try {
    return [for (final r in db.select('SELECT title FROM tracks')) r['title']];
  } finally {
    db.close();
  }
}

void main() {
  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('bundle_test_');
    dbPath = '${tmp.path}/library.db';
    configPath = '${tmp.path}/config.toml';
    bundleDir = '${tmp.path}/bundles';
    Directory(bundleDir).createSync();
    File(configPath).writeAsStringSync('# test config\n');
    await _makeDb(dbPath);
  });
  tearDown(() => tmp.delete(recursive: true));

  Future<String> export() =>
      exportState(dbPath: dbPath, configPath: configPath, outDir: bundleDir);

  group('zip', () {
    test('crc32 is zlib.crc32', () {
      expect(crc32(utf8.encode('hello')), 0x3610a686);
      expect(crc32(const []), 0);
      expect(
        crc32(utf8.encode('world'), crc32(utf8.encode('hello '))),
        crc32(utf8.encode('hello world')),
      );
    });

    test('round trip: files, bytes, empty, larger than a chunk', () {
      final big = File('${tmp.path}/big.bin')
        ..writeAsBytesSync(List.generate(300000, (i) => (i * 7) % 251));
      final path = '${tmp.path}/a.zip';
      ZipWriter(path)
        ..addFile('big.bin', big.path)
        ..addString('m.json', '{"é": 1}')
        ..addBytes('empty', const [])
        ..close();
      final z = ZipReader(path);
      expect(z.names, ['big.bin', 'm.json', 'empty']);
      expect(z.read('big.bin'), big.readAsBytesSync());
      expect(utf8.decode(z.read('m.json')!), '{"é": 1}');
      expect(z.read('empty'), isEmpty);
      expect(z.read('missing'), isNull);
      expect(z.extractTo('big.bin', '${tmp.path}/out.bin'), isTrue);
      expect(
        File('${tmp.path}/out.bin').readAsBytesSync(),
        big.readAsBytesSync(),
      );
      z.close();
    });

    test('not a zip, and a corrupted member', () {
      final junk = File('${tmp.path}/junk.zip')..writeAsStringSync('nope');
      expect(
        () => ZipReader(junk.path),
        throwsA(
          isA<BadZipFile>().having(
            (e) => '$e',
            'text',
            'File is not a zip file',
          ),
        ),
      );
      final path = '${tmp.path}/b.zip';
      ZipWriter(path)
        ..addString('x', 'a' * 1000)
        ..close();
      final bytes = File(path).readAsBytesSync();
      bytes[35] ^= 0xFF; // inside the deflated data
      File(path).writeAsBytesSync(bytes);
      final z = ZipReader(path);
      expect(() => z.read('x'), throwsA(anything));
      z.close();
    });
  });

  group("Flet's test_state_export.py", () {
    test('a bundle of another version is refused', () async {
      final bundle = await export();
      final forged = '${tmp.path}/forged.zip';
      final src = ZipReader(bundle);
      final w = ZipWriter(forged);
      for (final n in src.names) {
        var data = src.read(n)!;
        if (n == 'manifest.json') {
          final m = jsonDecode(utf8.decode(data)) as Map<String, Object?>;
          m['bundle_version'] = 1;
          data = utf8.encode(jsonEncode(m));
        }
        w.addBytes(n, data);
      }
      w.close();
      src.close();
      expect(
        () => importState(
          zipPath: forged,
          dbPath: dbPath,
          configPath: configPath,
        ),
        throwsA(
          isA<BundleError>().having(
            (e) => e.message,
            'text',
            'bundle_version 1 != expected 3',
          ),
        ),
      );
    });

    test('the snapshot has its fixed name and imports', () async {
      final out = await exportStateSnapshot(
        dbPath: dbPath,
        configPath: configPath,
        outDir: bundleDir,
        name: 'mai_an_lab_state_latest.zip',
      );
      expect(out.split('/').last, 'mai_an_lab_state_latest.zip');
      final manifest = inspectBundle(out);
      expect(manifest['bundle_version'], kBundleVersion);
      expect(manifest['auto_snapshot'], isTrue);
      final r = importState(
        zipPath: out,
        dbPath: '${tmp.path}/imported.db',
        configPath: '${tmp.path}/imported.toml',
      );
      expect(r.replaced.keys, ['library.db', 'config.toml']);
      expect(_titles('${tmp.path}/imported.db'), ['Song']);
      expect(
        File('${tmp.path}/imported.toml').readAsStringSync(),
        '# test config\n',
      );
    });

    test('overlapping snapshots always carry the library', () async {
      final outs = await Future.wait([
        for (var i = 0; i < 8; i++)
          exportStateSnapshot(
            dbPath: dbPath,
            configPath: configPath,
            outDir: bundleDir,
            name: 'mai_an_lab_state_latest.zip',
          ),
      ]);
      for (final out in outs.toSet()) {
        final z = ZipReader(out);
        expect(z.names, contains('library.db'));
        z.close();
      }
      expect(
        Directory(bundleDir).listSync().map((e) => e.path.split('/').last),
        ['mai_an_lab_state_latest.zip'],
      );
    });

    test('a snapshot replaces the previous one', () async {
      Future<String> snap() => exportStateSnapshot(
        dbPath: dbPath,
        configPath: configPath,
        outDir: bundleDir,
        name: 'mai_an_lab_state_latest.zip',
      );
      final f = File(await snap());
      final first = f.lastModifiedSync();
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      await snap();
      expect(f.lastModifiedSync().isAfter(first), isTrue);
      expect(
        Directory(bundleDir).listSync().where((e) => e.path.endsWith('.zip')),
        hasLength(1),
      );
    });

    test('import deletes the stale WAL and SHM', () async {
      final bundle = await export();
      final target = '${tmp.path}/imported.db';
      File('$target-wal').writeAsStringSync('dummy wal data');
      File('$target-shm').writeAsStringSync('dummy shm data');
      importState(
        zipPath: bundle,
        dbPath: target,
        configPath: '${tmp.path}/imported.toml',
      );
      expect(File(target).existsSync(), isTrue);
      expect(File('$target-wal').existsSync(), isFalse);
      expect(File('$target-shm').existsSync(), isFalse);
    });
  });

  group('export', () {
    test('the snapshot holds what is committed in the WAL', () async {
      // A live connection with the change still in the WAL, not yet
      // checkpointed: the online backup sees it.
      final live = sqlite3.open(dbPath);
      live.execute("UPDATE tracks SET title = 'Live'");
      final out = await export();
      live.close();
      final r = importState(
        zipPath: out,
        dbPath: '${tmp.path}/x.db',
        configPath: null,
      );
      expect(r.replaced.keys, ['library.db']);
      expect(_titles('${tmp.path}/x.db'), ['Live']);
    });

    test('name, manifest and members; no temp files left', () async {
      final now = DateTime(2026, 11, 24, 9, 5, 7);
      File('${tmp.path}/recent_searches.json').writeAsStringSync('["a"]');
      final out = await exportState(
        dbPath: dbPath,
        configPath: configPath,
        searchHistoryPath: '${tmp.path}/recent_searches.json',
        outDir: bundleDir,
        now: now,
      );
      expect(out, '$bundleDir/mai_an_lab_state_20261124_090507.zip');
      final z = ZipReader(out);
      expect(z.names, [
        'library.db',
        'config.toml',
        'recent_searches.json',
        'manifest.json',
      ]);
      final manifest = utf8.decode(z.read('manifest.json')!);
      z.close();
      final dbBytes =
          (jsonDecode(manifest) as Map)['contents']['library.db']['bytes']
              as int;
      expect(
        manifest,
        '{\n  "bundle_version": 3,\n  "exported_at": "20261124_090507",\n'
        '  "contents": {\n    "library.db": {\n      "bytes": $dbBytes\n'
        '    },\n    "config.toml": {\n      "bytes": 14\n    },\n'
        '    "recent_searches.json": {\n      "bytes": 5\n    }\n  }\n}',
      );
      expect(Directory(bundleDir).listSync(), hasLength(1));
    });

    test('keeps the newest five bundles', () async {
      for (var i = 0; i < 7; i++) {
        final f = File('$bundleDir/mai_an_lab_state_2020010${i + 1}_000000.zip')
          ..writeAsStringSync('x');
        f.setLastModifiedSync(DateTime(2020, 1, 1 + i));
      }
      // Same prefix, not exports: the boot snapshot and a pending import.
      for (final n in ['latest', 'import']) {
        File('$bundleDir/mai_an_lab_state_$n.zip')
          ..writeAsStringSync('x')
          ..setLastModifiedSync(DateTime(2019));
      }
      File('$bundleDir/other.zip').writeAsStringSync('x');
      final out = await export();
      final left = Directory(
        bundleDir,
      ).listSync().map((e) => e.path.split('/').last).toList()..sort();
      expect(
        left,
        [
          'mai_an_lab_state_20200104_000000.zip',
          'mai_an_lab_state_20200105_000000.zip',
          'mai_an_lab_state_20200106_000000.zip',
          'mai_an_lab_state_20200107_000000.zip',
          'mai_an_lab_state_import.zip',
          'mai_an_lab_state_latest.zip',
          out.split('/').last,
          'other.zip',
        ]..sort(),
      );
    });

    test('a missing database exports without one', () async {
      File(dbPath).deleteSync();
      final out = await export();
      expect(inspectBundle(out)['contents'], {
        'config.toml': {'bytes': 14},
      });
    });
  });

  group('import', () {
    test("a bundle's errors, in Python's words", () async {
      final noManifest = '${tmp.path}/n.zip';
      ZipWriter(noManifest)
        ..addString('library.db', '')
        ..close();
      expect(
        () => importState(
          zipPath: noManifest,
          dbPath: dbPath,
          configPath: configPath,
        ),
        throwsA(
          isA<BundleError>().having(
            (e) => e.message,
            'text',
            'missing manifest.json',
          ),
        ),
      );
      final noVersion = '${tmp.path}/v.zip';
      ZipWriter(noVersion)
        ..addString('manifest.json', '{}')
        ..close();
      expect(
        () => importState(
          zipPath: noVersion,
          dbPath: dbPath,
          configPath: configPath,
        ),
        throwsA(
          isA<BundleError>().having(
            (e) => e.message,
            'text',
            'bundle_version None != expected 3',
          ),
        ),
      );
      expect(_titles(dbPath), ['Song']);
    });

    test(
      'a restored library syncs as a new device, keeping its old self',
      () async {
        final path = '${tmp.path}/four5.db';
        var db = sqlite3.open(path);
        final cat = Catalogue(db);
        final e = SyncEngine.attach(
          cat,
          deviceName: 'Pixel',
          deviceKind: 'phone',
        );
        final loc = cat.selfLocation(kind: 'phone', name: 'This phone');
        cat.addFile(loc, '/m/a.flac', tags: {'title': 'A', 'artist': 'X'});
        final old = e.deviceUid;
        final seq = e.vector()[old]!;
        db.close();
        final b = await exportState(
          dbPath: path,
          configPath: configPath,
          outDir: bundleDir,
        );
        importState(
          zipPath: b,
          dbPath: path,
          configPath: configPath,
          searchHistoryPath: '${tmp.path}/recent_searches.json',
        );
        db = sqlite3.open(path);
        addTearDown(db.close);
        final now = db.select("SELECT v FROM sync_state WHERE k = 'device'");
        expect(now.single['v'], isNot(old));
        expect(
          db.select('SELECT seq FROM sync_vector WHERE origin = ?', [
            old,
          ]).single['seq'],
          seq,
          reason: 'what it had of its old self is kept',
        );
        expect(
          db.select('SELECT device FROM locations WHERE kind = ?', [
            'phone',
          ]).single['device'],
          now.single['v'],
        );
      },
    );

    test('only the members present are replaced', () async {
      final b = '${tmp.path}/c.zip';
      ZipWriter(b)
        ..addString('config.toml', 'new\n')
        ..addString('manifest.json', '{"bundle_version": 3}')
        ..close();
      final r = importState(
        zipPath: b,
        dbPath: dbPath,
        configPath: configPath,
        searchHistoryPath: '${tmp.path}/recent_searches.json',
      );
      expect(r.replaced, {'config.toml': configPath});
      expect(File(configPath).readAsStringSync(), 'new\n');
      expect(_titles(dbPath), ['Song']);
      expect(File('${tmp.path}/recent_searches.json').existsSync(), isFalse);
    });

    test('the data folder moves with the bundle, and nothing else', () async {
      final from = Directory('${tmp.path}/old')..createSync();
      final to = Directory('${tmp.path}/new')..createSync();
      File('${from.path}/flet_prefs.json').writeAsStringSync('{"eq": 3}');
      File('${from.path}/soulseek_chat.json').writeAsStringSync('[]');
      File('${from.path}/problem_reports.json').writeAsStringSync('[1]');
      final b = await exportState(
        dbPath: dbPath,
        configPath: configPath,
        dataDir: from.path,
        outDir: bundleDir,
      );
      final manifest = inspectBundle(b);
      expect(
        (manifest['contents'] as Map).keys,
        containsAll(['data/flet_prefs.json', 'data/soulseek_chat.json']),
      );
      expect(
        (manifest['contents'] as Map).keys,
        isNot(contains('data/problem_reports.json')),
      );

      // A member outside the list never lands, even if a bundle carries it.
      final z = ZipWriter('${tmp.path}/evil.zip');
      final r0 = ZipReader(b);
      for (final n in r0.names.where((n) => n != 'library.db')) {
        z.addString(n, utf8.decode(r0.read(n)!));
      }
      r0.close();
      z
        ..addString('data/../escape.json', '{}')
        ..close();

      final r = importState(
        zipPath: '${tmp.path}/evil.zip',
        dbPath: '${to.path}/library.db',
        configPath: '${to.path}/config.toml',
        dataDir: to.path,
      );
      expect(r.replaced.keys, contains('data/flet_prefs.json'));
      expect(
        File('${to.path}/flet_prefs.json').readAsStringSync(),
        '{"eq": 3}',
      );
      expect(File('${to.path}/soulseek_chat.json').existsSync(), isTrue);
      expect(File('${to.path}/problem_reports.json').existsSync(), isFalse);
      expect(File('${tmp.path}/escape.json').existsSync(), isFalse);
    });
  });
}
