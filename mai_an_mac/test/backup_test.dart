// Backup in one step (4.1, step 3.2): a folder per backup with both
// databases and the phone's newest bundle, the schedule, pruning, and a
// restore staged for the next start.
import 'dart:io';

import 'package:test/test.dart';

import '../src/backup.dart';
import '../src/home.dart';
import 'seed_library.dart';

void main() {
  late Directory tmp;
  late MaiAnHome home;
  late Map<String, Object?> settings;
  late Backups b;
  late String dest;

  int songs(MaiAnHome h) =>
      h.catalogue.db.select('SELECT COUNT(*) AS n FROM songs').first['n']
          as int;
  String title(MaiAnHome h) =>
      h.catalogue.db.select('SELECT title FROM songs').first['title'] as String;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('bk');
    home = MaiAnHome('${tmp.path}/home');
    dest = '${tmp.path}/Drive';
    Directory(dest).createSync();
    seedPhone(home, {
      'rev': 'r',
      'epoch': 'e',
      'seq': 1,
      'loc': 'pixel',
      'playlists': const [],
      'tracks': [
        {'p': '/sdcard/a.m4a', 't': 'A', 'a': 'X', 'd': 1, 'u': 's1'},
      ],
      'songs': [
        {'u': 's1', 'rev': 1, 'title': 'A', 'artist': 'X'},
      ],
    });
    home.store.list('library_ops'); // the settings database exists
    settings = {};
    b = Backups(home, (k) => settings[k], (k, v) => settings[k] = v);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test(
    'a backup holds both databases, the phone\'s bundle, a manifest',
    () async {
      await expectLater(b.now(), throwsStateError, reason: 'no folder yet');
      b.configure(dir: '${tmp.path}/nowhere');
      await expectLater(b.now(), throwsStateError, reason: 'drive away');

      File(
        '${home.backups.path}/mai_an_lab_state_1_portable.zip',
      ).writeAsStringSync('z');
      File(
        '${home.backups.path}/mai_an_lab_state_2.zip',
      ).writeAsStringSync('legacy bundle with provider credentials');
      b.configure(dir: dest);
      final e = await b.now();
      expect(e['has'], ['catalogue.db', 'companion.db']);
      expect((e['counts']! as Map)['songs'], 1);
      expect(e['phone_state'], isNotNull);
      expect(File('${e['path']}/phone_state.zip').readAsStringSync(), 'z');
      expect(b.list(), hasLength(1));
      expect((settings['backup_last']! as Map)['ok'], isTrue);
      // No half-finished folders left behind.
      expect(
        Directory(dest).listSync().where((x) => x.path.endsWith('.part')),
        isEmpty,
      );
    },
  );

  test(
    'a backup excludes credential storage and unfiltered phone bundles',
    () async {
      final stored = Directory('${home.root.path}/provider-credentials')
        ..createSync();
      File('${stored.path}/soulseek.sealed').writeAsStringSync('test-arl');
      File('${stored.path}/vault.key').writeAsStringSync('test-arl');
      File(
        '${home.backups.path}/mai_an_lab_state_legacy.zip',
      ).writeAsStringSync('test-arl');
      b.configure(dir: dest);
      final out = await b.now();
      final files = Directory(out['path'] as String).listSync();
      expect(
        files.map((file) => file.uri.pathSegments.last),
        unorderedEquals(['catalogue.db', 'companion.db', 'manifest.json']),
      );
      final marker = 'test-arl'.codeUnits;
      for (final file in files.whereType<File>()) {
        final content = file.readAsBytesSync();
        expect(
          String.fromCharCodes(content),
          isNot(contains(String.fromCharCodes(marker))),
        );
      }
    },
  );

  test('the newest few are kept; the schedule backs up when due', () async {
    b.configure(dir: dest, keep: 2);
    for (var i = 0; i < 3; i++) {
      await b.now();
      await Future<void>.delayed(const Duration(milliseconds: 1100));
    }
    expect(b.list(), hasLength(2));

    final s2 = <String, Object?>{};
    final daily = Backups(home, (k) => s2[k], (k, v) => s2[k] = v)
      ..configure(dir: '${tmp.path}/D2', every: 'daily');
    final t0 = DateTime.now();
    await daily.tick(clock: t0);
    expect(daily.list(), isEmpty, reason: 'the folder isn\'t there');
    Directory('${tmp.path}/D2').createSync();
    await daily.tick(clock: t0.add(const Duration(minutes: 11)));
    expect(daily.list(), hasLength(1));
    await daily.tick(clock: t0.add(const Duration(hours: 5)));
    expect(daily.list(), hasLength(1), reason: 'not due yet');
    await daily.tick(clock: t0.add(const Duration(days: 1, minutes: 20)));
    expect(daily.list(), hasLength(2));
    expect(
      () => daily.configure(every: 'hourly'),
      throwsA(isA<ArgumentError>()),
    );
  });

  test(
    'a restore is checked, staged, and put back at the next start',
    () async {
      b.configure(dir: dest);
      final e = await b.now();
      final device = home.sync.deviceUid;
      // Then more happens: the title changes.
      home.catalogue.db.execute("UPDATE songs SET title = 'Changed'");
      expect(title(home), 'Changed');

      expect(
        () => b.stageRestore('${tmp.path}/nothing'),
        throwsA(isA<ArgumentError>()),
      );
      final broken = Directory('$dest/${Backups.prefix}broken')..createSync();
      File(
        '${e['path']}/manifest.json',
      ).copySync('${broken.path}/manifest.json');
      File('${broken.path}/catalogue.db').writeAsStringSync('not a database');
      expect(() => b.stageRestore(broken.path), throwsA(anything));
      expect(b.pending, isNull);

      b.stageRestore(e['path']! as String);
      expect(b.pending!['path'], e['path']);
      expect(applyPendingRestore(MaiAnHome('${tmp.path}/other')), isNull);

      // Next start: the databases are put back before anything opens them.
      home.catalogue.db.close();
      home.store.close();
      final note = applyPendingRestore(MaiAnHome(home.root.path));
      expect(note, contains('catalogue.db and companion.db'));
      final again = MaiAnHome(home.root.path);
      expect(songs(again), 1);
      expect(title(again), 'A');
      expect(
        again.sync.deviceUid,
        isNot(device),
        reason: 'a restored Mac is a new device to the phones',
      );
      expect(
        Directory('${home.root.path}/restore_pending').existsSync(),
        false,
      );
      final kept = home.backups.listSync().whereType<Directory>().single;
      expect(File('${kept.path}/catalogue.db').existsSync(), isTrue);
      again.catalogue.db.close();
    },
  );

  test('a cancelled restore leaves nothing', () async {
    b.configure(dir: dest);
    final e = await b.now();
    b.stageRestore(e['path']! as String);
    b.cancelRestore();
    expect(b.pending, isNull);
    expect(applyPendingRestore(home), isNull);
  });
}
