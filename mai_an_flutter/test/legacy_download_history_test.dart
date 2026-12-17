import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/download_history.dart';
import 'package:mai_an_lab/data/library_repository.dart';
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

  HouseholdDownloads phone() =>
      HouseholdDownloads(sync, () => available, null, localProviders: false);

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

  test(
    'private records omit retry, artwork and error payloads from sync',
    () async {
      await old.save([row(1)]);
      final h = await open();
      await h.recordHistory(h.history.single);
      await checkLocal();
      await h.recordHistory(
        DownloadRecord(
          id: 'job_1',
          title: 'Test',
          artist: 'Artist',
          kind: 'track',
          source: 'qobuz',
          deviceUid: 'fixture',
          startedAt: 100,
          outcome: DownloadOutcome.failed,
          coverUrl: '/private/art',
          reason: 'Cannot open /private/file',
          request: {'url': 'https://invalid.test/file?token=secret'},
        ),
      );
      final record = (await db.downloadHistory()).single;
      expect(record.title, 'Test');
      expect(record.request, isNull);
      expect(record.coverUrl, isNull);
      expect(record.reason, isNull);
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
