import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/download_history.dart';
import 'package:mai_an_lab/core/zip_archive.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/data/state_export.dart';
import 'package:mai_an_lab/downloads/download_history.dart';
import 'package:mai_an_lab/downloads/household_downloads.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';

class _Disconnected extends Fake implements SyncHost {
  @override
  Object? pref(String key) => false;
}

void main() {
  late Directory home;
  late LibraryRepository db;
  late DownloadHistoryStore old;
  late CompanionSyncManager sync;
  LibraryRepository? available;

  HouseholdDownloads phone() => HouseholdDownloads(sync, () => available, null);

  Future<HouseholdDownloads> open() async {
    final h = phone();
    await h.importLegacyHistory(home.path);
    return h;
  }

  Map<String, Object?> row(int i) => {
    'name': 'Track $i',
    'source': 'soulseek',
    'url': 'https://test:secret@invalid.test/$i?token=private',
    'image': '/private/fixture/$i',
    'date': '2025-01-01 10:10',
  };

  Future<void> checkLocal() async {
    expect(
      await db.debugSelect(
        "SELECT 1 FROM sync_log WHERE entity='download_record'",
      ),
      isEmpty,
    );
    expect(sync.client, isNull);
    expect(sync.librarySync, isNull);
  }

  setUp(() async {
    home = await Directory.systemTemp.createTemp('history-');
    old = DownloadHistoryStore(home.path);
    db = await LibraryRepository.open(
      '${home.path}/library.db',
      writable: true,
    );
    available = db;
    sync = CompanionSyncManager(_Disconnected());
  });
  tearDown(() async {
    await db.close();
    await home.delete(recursive: true);
  });

  for (final count in [0, 2, 50, 60, 100]) {
    test(
      'startup preserves $count including ties and repeated refresh',
      () async {
        await old.save(List.generate(count, row));
        final bytes = await old.file.readAsBytes();
        final h = phone();
        await Future.wait([h.importLegacyHistory(home.path), h.refresh()]);
        for (final instance in [h, await open()]) {
          await instance.importLegacyHistory(home.path);
          expect(
            instance.history.map((r) => r.title),
            List.generate(count, (i) => 'Track $i').take(50),
          );
          expect(
            instance.history.every(
              (r) =>
                  r.request == null &&
                  r.coverUrl == null &&
                  !r.id.contains('secret'),
            ),
            isTrue,
          );
          expect(await old.file.readAsBytes(), bytes);
          expect(await old.load(), hasLength(count));
        }
        await checkLocal();
      },
    );
  }

  test(
    'malformed, unreadable and incomplete files survive for retry',
    () async {
      for (final bytes in [
        [255, 0],
        utf8.encode('[{'),
        utf8.encode('{}'),
      ]) {
        await old.file.writeAsBytes(bytes);
        expect((await open()).history, isEmpty);
        expect(await old.file.readAsBytes(), bytes);
      }
      await old.file.delete();
      await Directory(old.file.path).create();
      expect((await open()).history, isEmpty);
      await Directory(old.file.path).delete();
      await old.save([row(1)]);
      available = null;
      final h = await open();
      expect(await old.load(), hasLength(1));
      available = db;
      await h.refresh();
      expect(h.history.single.title, 'Track 1');
      await checkLocal();
    },
  );

  test('mixed input keeps unrecognized data through explicit edits', () async {
    final unknown = [
      null,
      false,
      7,
      {'future': true},
    ];
    final raw = jsonEncode([row(1), ...unknown, row(2)]);
    await old.file.writeAsString(raw);
    final h = await open();
    expect(await old.file.readAsString(), raw);
    expect(h.history.map((e) => e.title), ['Track 1', 'Track 2']);
    await h.removeHistory(h.history.first.id);
    expect((await open()).history.single.title, 'Track 2');
    await h.clearHistory();
    expect((await open()).history, isEmpty);
    expect(jsonDecode(await old.file.readAsString()), unknown);
    await checkLocal();
  });

  test(
    'failed explicit edit preserves original, retry and 41 changes work',
    () async {
      await old.save(List.generate(60, row));
      final h = await open();
      final blocked = Directory('${old.file.path}.tmp')..createSync();
      await expectLater(
        h.removeHistory(h.history.first.id),
        throwsA(isA<FileSystemException>()),
      );
      expect(await old.load(), hasLength(60));
      await blocked.delete();
      await h.removeHistory(h.history.first.id);
      expect(h.history.last.title, 'Track 50');
      expect(await old.load(), hasLength(59));
      await old.add(row(90));
      final again = await open();
      expect(again.history.first.title, 'Track 90');
      expect(again.history.map((r) => r.title), isNot(contains('Track 0')));
      await again.clearHistory();
      expect(await old.load(), isEmpty);
      expect((await open()).history, isEmpty);
      await checkLocal();
    },
  );

  test('a failed database read cannot publish a raw backup', () async {
    final broken = File('${home.path}/partial.db');
    await broken.writeAsString('incomplete database with private history');
    final previous = File('${home.path}/snapshot.zip');
    await previous.writeAsString('previous snapshot');
    await expectLater(
      exportStateSnapshot(
        dbPath: broken.path,
        configPath: null,
        outDir: home.path,
        name: 'snapshot.zip',
      ),
      throwsA(isA<Exception>()),
    );
    expect(await previous.readAsString(), 'previous snapshot');
    expect(await broken.readAsString(), contains('private history'));
  });

  test('a display record cannot be written back or relayed', () async {
    await old.save([row(1)]);
    final h = await open();
    await h.recordHistory(h.history.single);
    await db.recordDownloadHistory(h.history.single);
    await checkLocal();
    await h.removeHistory(h.history.single.id);
    await checkLocal();
  });

  test('old peers cannot restore a private record into a clean log', () async {
    await old.save([row(1)]);
    final local = (await open()).history.single;
    for (final id in [local.id, 'legacy_1234_0']) {
      final payload = {...local.toJson(), 'id': id};
      await db.recordDownloadHistory(DownloadRecord.fromJson(payload)!);
      final seen = await db.syncAccept([
        {
          'o': 'older',
          's': 8,
          'e': 'download_record',
          'k': id,
          'f': '',
          'v': jsonEncode(payload),
          'c': '1-1-older',
        },
      ], null);
      expect(seen['older'], 8);
      await checkLocal();
    }
  });

  test(
    'interrupted older migration stays private across sync and snapshots',
    () async {
      await old.save([row(1), row(2)]);
      final date = DateTime.parse('2025-01-01 10:10').millisecondsSinceEpoch;
      // Simulate the first durable write by the previous importer before a crash.
      final migrated = DownloadRecord(
        id: 'legacy_${date}_1',
        title: 'Track 2',
        artist: '',
        kind: 'track',
        source: 'soulseek',
        deviceUid: 'fixture',
        startedAt: date,
        finishedAt: date,
        outcome: DownloadOutcome.done,
        request: {'url': row(2)['url']},
        coverUrl: row(2)['image'] as String,
      );
      await db.debugExecute([
        (
          "INSERT INTO sync_log(origin, seq, entity, key, field, value, clock) "
              "VALUES ('fixture', 1, 'download_record', ?, '', ?, '1-1-fixture')",
          [migrated.id, jsonEncode(migrated.toJson())],
        ),
      ]);
      final h = await open();
      await h.recordHistory(
        DownloadRecord(
          id: 'shared',
          title: 'Household track',
          artist: '',
          kind: 'track',
          source: 'soulseek',
          deviceUid: 'fixture',
          startedAt: date + 1,
          outcome: DownloadOutcome.done,
        ),
      );
      final page = jsonEncode(await db.syncPull({}, 1000));
      expect(page, contains('Household track'));
      for (final marker in [
        'Track 1',
        'Track 2',
        'legacy_',
        'private/fixture',
        'token=private',
      ]) {
        expect(page, isNot(contains(marker)));
      }
      final bundle = ZipReader(
        await exportStateSnapshot(
          dbPath: '${home.path}/library.db',
          configPath: null,
          dataDir: home.path,
          outDir: home.path,
          name: 'snapshot.zip',
        ),
      );
      try {
        expect(bundle.names, isNot(contains('data/history.json')));
        final bytes = latin1.decode(bundle.read('library.db')!);
        expect(bytes, contains('Household track'));
        for (final marker in [
          'Track 1',
          'Track 2',
          'legacy_',
          'private/fixture',
          'token=private',
        ]) {
          expect(bytes, isNot(contains(marker)));
        }
      } finally {
        bundle.close();
      }
      expect((await open()).history.map((r) => r.title), [
        'Household track',
        'Track 1',
        'Track 2',
      ]);
      expect(
        h.history.every((r) => r.request == null && r.coverUrl == null),
        isTrue,
      );
      expect(await old.load(), hasLength(2));
      expect(await db.downloadHistory(), hasLength(2));
      await old.file.delete(); // Completed older migration, no original left.
      final reopened = await open();
      expect(reopened.history.last.title, 'Track 2');
      expect(reopened.history.last.request, isNull);
      expect(reopened.history.last.coverUrl, isNull);
    },
  );

  test(
    'household rows remain separate and cannot displace local storage',
    () async {
      await old.save(List.generate(100, row));
      final h = await open();
      await h.recordHistory(
        DownloadRecord(
          id: 'new',
          title: 'New',
          artist: '',
          kind: 'track',
          source: 'soulseek',
          deviceUid: 'fixture',
          startedAt: DateTime.utc(2026).millisecondsSinceEpoch,
          outcome: DownloadOutcome.done,
        ),
      );
      expect(h.history, hasLength(50));
      expect(h.history.first.title, 'New');
      expect((await db.downloadHistory()).single.id, 'new');
      expect(await old.load(), hasLength(100));
      await h.removeHistory('new');
      expect((await open()).history.first.title, 'Track 0');
      expect(await old.load(), hasLength(100));
      expect(await db.downloadHistory(), isEmpty);
    },
  );
}
