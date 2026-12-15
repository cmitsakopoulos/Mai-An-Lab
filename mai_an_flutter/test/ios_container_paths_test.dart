import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/scan/library_scanner.dart';
import 'package:mai_an_lab/sync/metadata_rpc.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory trial;
  late String old, current;
  const oldId = 'ACA10000-A000-4000-9000-000000000001';
  const newId = 'ACA10000-A000-4000-9000-000000000002';
  const relative = '/Documents/Music/one #1.flac';

  setUp(() {
    trial = Directory.systemTemp.createTempSync('iphone-update');
    final parent = '${trial.path}/Containers/Data/Application';
    old = '$parent/$oldId';
    current = '$parent/$newId';
    final track = File('$old$relative');
    track.parent.createSync(recursive: true);
    File('../mai_an_core/test/fixtures/tagged.flac').copySync(track.path);
  });
  tearDown(() => trial.deleteSync(recursive: true));

  Future<LibraryRepository> open(
    String root, {
    bool legacy = false,
    String? library,
  }) => LibraryRepository.open(
    '$root/library.db',
    writable: true,
    iosDocuments: legacy ? null : '$root/Documents',
    iosLibrary: legacy ? null : library ?? '$root/Documents/Music',
  );

  Future<void> editGenre(LibraryRepository repo, String path) async {
    final meta = RemoteMetadataService(repository: () => repo);
    final read = await meta.trackTags({
      'paths': [path],
    });
    final edited = await meta.applyTrackEdits({
      'baseRev': read['rev'],
      'edits': [
        {
          'path': path,
          'set': {'genre': 'Field Recording'},
        },
      ],
    });
    expect(edited['applied'], [path]);
  }

  test(
    'opening a build 27 library repairs identity, cache and resume once',
    () async {
      final before = '$old$relative', after = '$current$relative';
      final initial = await open(old, legacy: true);
      await LibraryScanner(targetFolder: '$old/Documents', repo: initial).run();
      final track = (await initial.allTracks()).single;
      final list = await initial.createPlaylist('Field notes');
      await initial.addTracksToPlaylist(list, [before]);
      await initial.persistFeatures(before, {'bpm': 91.0, 'energy': 0.42});
      final features = await initial.storedFeatures(before);
      final identity = await initial.debugSelect('SELECT id,uid FROM songs');
      await initial.close();

      const grant = 'ios-files:synthetic';
      final external =
          '${trial.path}/Containers/Shared/AppGroup/provider/one #1.flac';
      const remote = 'https://companion.example/audio?id=42';
      final paths = [before, external, remote, 'song:42'];
      final entries = [
        for (final p in paths) QueueEntry({'path': p}),
      ];
      final store = QueueStore(old);
      await store.saveQueueState(
        queue: entries,
        index: 0,
        position: 5,
        duration: 20,
        autoplayHeld: [entries.first.toJson()],
      );
      await store.savePartition(
        'queue_shuffle.json',
        queue: entries,
        index: 0,
        position: 2,
        duration: 20,
      );
      final posTime = File(store.positionPath).lastModifiedSync();
      File(store.nativeResumePath).writeAsStringSync(
        jsonEncode({
          'src': pathToUri(before),
          'index': 0,
          'position_ms': 7300,
          'at': posTime.millisecondsSinceEpoch / 1000 + 2,
        }),
      );
      await Prefs(old).set('library_path', grant);

      Directory(old).renameSync(current);
      // Simulate interruption after the main queue was rewritten, before
      // the native resume file could be atomically replaced. Opening the
      // library still succeeds and the next launch finishes the repair.
      final blocked = Directory(
        '${QueueStore(current).nativeResumePath}.relocating',
      )..createSync();
      final interrupted = await open(current);
      expect((await interrupted.allTracks()).single.path, before);
      await interrupted.close();
      blocked.deleteSync();
      for (var launch = 0; launch < 2; launch++) {
        final repo = await open(current);
        expect((await repo.allTracks()).single.id, track.id);
        expect(await repo.debugSelect('SELECT id,uid FROM songs'), identity);
        expect((await repo.tracksInPlaylist(list)).single.path, after);
        expect(await repo.storedFeatures(after), features);
        expect(await repo.storedFeatures(before), isNull);
        await repo.close();
        final restored = QueueStore(current);
        final (queue, resume) = (await restored.loadResume())!;
        expect(queue.queue.map((t) => t.path), [after, ...paths.skip(1)]);
        expect((queue.autoplayHeld as List).single['path'], after);
        expect(resume.position, 7.3);
        expect(
          (await restored.loadPartition(
            'queue_shuffle.json',
          ))!.queue.first.path,
          after,
        );
        final prefs = Prefs(current);
        await prefs.load();
        expect(prefs['library_path'], grant);
      }
    },
  );

  // Indexed on the phone, then edited from the Mac (`meta.apply`): the phone
  // rewrites the tags, which changes the file's size and time. Build 32 then
  // opened the library in its new container, moved nothing, and recorded
  // that container as checked; [again]: the next update moved it once more.
  Future<void> retaggedThenUpdated({required bool again}) async {
    final before = '$old$relative';
    final initial = await open(old, legacy: true);
    await LibraryScanner(targetFolder: '$old/Documents', repo: initial).run();
    final track = (await initial.allTracks()).single;
    await editGenre(initial, before);
    final bytes = File(before).readAsBytesSync();
    await initial.recordListens([
      (path: before, listenedS: 30, durationS: 45, endedAt: 123, source: 'you'),
    ]);
    final history = await initial.debugSelect('SELECT * FROM plays');
    expect(history, hasLength(1));
    final identity = await initial.debugSelect('SELECT id,uid FROM songs');
    await QueueStore(old).saveQueueState(
      queue: [
        QueueEntry({'path': before}),
      ],
      index: 0,
      position: 12,
      duration: 30,
    );
    await initial.close();

    Directory(old).renameSync(current);
    final stuck = sqlite3.open('$current/library.db');
    stuck.execute(
      'INSERT OR REPLACE INTO catalogue_meta(key,value) VALUES(?,?)',
      ['ios_documents_path', '$current/Documents'],
    );
    stuck.close();
    var root = current;
    if (again) {
      root =
          '${trial.path}/Containers/Data/Application/'
          'ACA10000-A000-4000-9000-000000000004';
      Directory(current).renameSync(root);
    }

    final after = '$root$relative';
    for (var launch = 0; launch < 2; launch++) {
      final repo = await open(root);
      final moved = (await repo.allTracks()).single;
      expect(moved.path, after);
      expect(moved.id, track.id);
      expect(await repo.debugSelect('SELECT id,uid FROM songs'), identity);
      expect(await repo.debugSelect('SELECT * FROM plays'), history);
      expect(File(after).readAsBytesSync(), bytes);
      await repo.close();
    }
    final (queue, _) = (await QueueStore(root).loadResume())!;
    expect(queue.queue.single.path, after);
  }

  test(
    'files the app re-tagged move with the sandbox, after an update that '
    'recorded its container without moving them',
    () => retaggedThenUpdated(again: false),
  );

  test(
    'files the app re-tagged move with the sandbox, after that update and '
    'one more move',
    () => retaggedThenUpdated(again: true),
  );

  void markBuild33Complete() {
    final db = sqlite3.open('$current/library.db');
    db.execute(
      'INSERT OR REPLACE INTO catalogue_meta(key,value) VALUES(?,?),(?,?)',
      [
        'ios_documents_path',
        '$current/Documents',
        'ios_documents_pending_containers',
        '',
      ],
    );
    db.close();
  }

  test(
    'a downloaded FLAC uses its import timestamp when the completed migration retries',
    () async {
      const suffix = '/Documents/Music/Soulseek-test/Marée/Port Pelegrí.flac';
      final file = File('$old$suffix');
      file.parent.createSync(recursive: true);
      final bytes = File('$old$relative').readAsBytesSync();
      // A transfer writes file bytes. File.setLastModifiedSync truncates to
      // seconds on Darwin, so it cannot produce this filesystem condition.
      file.writeAsBytesSync(bytes);
      if (Platform.isMacOS &&
          file.statSync().modified.millisecondsSinceEpoch % 1000 == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        file.writeAsBytesSync(bytes);
      }
      final stamp = file.lastModifiedSync();
      if (Platform.isMacOS) expect(stamp, isNot(file.statSync().modified));
      final imported = LibraryController(() => open(old, legacy: true));
      await imported.load();
      await imported.importDownloadedFiles([file.path]);
      final repo = imported.repository!;
      final id = imported.allTracks.single.id;
      expect(await repo.debugSelect('SELECT mtime,written_rev FROM files'), [
        [stamp.microsecondsSinceEpoch / 1e6, 1],
      ]);
      await repo.recordListens([
        (
          path: file.path,
          listenedS: 30,
          durationS: 45,
          endedAt: 123,
          source: 'you',
        ),
      ]);
      final history = await repo.debugSelect('SELECT * FROM plays');
      final store = QueueStore(old);
      await store.saveQueueState(
        queue: [
          QueueEntry({'path': file.path}),
        ],
        index: 0,
        position: 2,
        duration: 45,
      );
      File(
        store.nativeResumePath,
      ).writeAsStringSync(jsonEncode({'src': pathToUri(file.path)}));
      imported.dispose();
      await repo.close();
      Directory(old).renameSync(current);
      markBuild33Complete();

      // Matching size, recorded mtime, duration and artist cannot identify a
      // replacement if its embedded title differs.
      final after = '$current$suffix';
      final held = File(after).renameSync('${trial.path}/original.flac');
      final content = latin1.decode(bytes);
      expect(content, contains('Flac Title'));
      File(after)
        ..writeAsBytesSync(
          latin1.encode(content.replaceFirst('Flac Title', 'Fake Title')),
        )
        ..setLastModifiedSync(stamp);
      final rejected = await open(current);
      expect((await rejected.allTracks()).single.path, file.path);
      await rejected.close();
      held.renameSync(after);

      for (var launch = 0; launch < 2; launch++) {
        final restored = LibraryController(() => open(current));
        await restored.load();
        expect(restored.allTracks.single.path, after);
        expect(restored.allTracks.single.id, id);
        final loaded = restored.repository!;
        expect(await loaded.debugSelect('SELECT * FROM plays'), history);
        final saved = QueueStore(current);
        expect((await saved.loadResume())!.$1.queue.single.path, after);
        expect(
          jsonDecode(File(saved.positionPath).readAsStringSync())['path'],
          after,
        );
        expect(
          jsonDecode(File(saved.nativeResumePath).readAsStringSync())['src'],
          pathToUri(after),
        );
        restored.dispose();
        await loaded.close();
      }
    },
  );

  // The phone's build 33 already recorded the current Documents and an empty
  // retry list. All normal, unedited files still named the earlier container.
  for (final again in [false, true]) {
    test(
      'a completed build 33 migration recovers revision 1 (move again: $again)',
      () async {
        final initial = await open(old, legacy: true);
        await LibraryScanner(
          targetFolder: '$old/Documents',
          repo: initial,
        ).run();
        final before = '$old$relative';
        final track = (await initial.allTracks()).single;
        const fields = 'SELECT id,song_id,size,mtime,written_rev FROM files';
        final fileRow = (await initial.debugSelect(fields)).single;
        expect(fileRow.last, 1);
        await initial.recordListens([
          (
            path: before,
            listenedS: 30,
            durationS: 45,
            endedAt: 123,
            source: 'you',
          ),
        ]);
        final plays = await initial.debugSelect('SELECT * FROM plays');
        await initial.close();
        final store = QueueStore(old);
        await store.saveQueueState(
          queue: [
            QueueEntry({'path': before}),
          ],
          index: 0,
          position: 5,
          duration: 45,
        );
        File(store.nativeResumePath).writeAsStringSync(
          jsonEncode({
            'src': pathToUri(before),
            'index': 0,
            'position_ms': 7000,
          }),
        );
        Directory(old).renameSync(current);
        markBuild33Complete();
        final root = again
            ? Directory(current)
                  .renameSync(
                    '${Directory(current).parent.path}/ACA10000-A000-4000-9000-000000000004',
                  )
                  .path
            : current;
        final after = '$root$relative';
        for (var launch = 0; launch < 2; launch++) {
          final repo = await open(root);
          expect((await repo.allTracks()).single.id, track.id);
          expect((await repo.allTracks()).single.path, after);
          expect((await repo.debugSelect(fields)).single, fileRow);
          expect(await repo.debugSelect('SELECT * FROM plays'), plays);
          await repo.close();
          final saved = QueueStore(root);
          expect((await saved.loadResume())!.$1.queue.single.path, after);
          expect(
            jsonDecode(File(saved.positionPath).readAsStringSync())['path'],
            after,
          );
          expect(
            jsonDecode(File(saved.nativeResumePath).readAsStringSync())['src'],
            pathToUri(after),
          );
        }
      },
    );
  }

  test(
    'a completed marker needs a single verified app library before moving any row',
    () async {
      final before = '$old$relative';
      final second = File(before).copySync('$old/Documents/Music/two.flac');
      final initial = await open(old, legacy: true);
      await LibraryScanner(targetFolder: '$old/Documents', repo: initial).run();
      await initial.close();
      Directory(old).renameSync(current);
      markBuild33Complete();

      Future<void> check(List<String> expected, {String? library}) async {
        final repo = await open(current, library: library);
        expect(
          await repo.debugSelect('SELECT path FROM files ORDER BY id'),
          unorderedEquals(expected.map((p) => [p])),
        );
        await repo.close();
      }

      final original = [before, second.path];
      // Both files exist under the expected suffix, but the original rows
      // name different container owners. No substitution is safe.
      final foreign = second.path.replaceFirst(
        oldId,
        'ACA10000-A000-4000-9000-000000000003',
      );
      void changeOrigin(String from, String to) {
        final db = sqlite3.open('$current/library.db');
        db.execute('UPDATE files SET path=? WHERE path=?', [to, from]);
        db.close();
      }

      changeOrigin(second.path, foreign);
      await check([before, foreign]);
      changeOrigin(foreign, second.path);
      await check(original, library: 'ios-files:unavailable');
      await check(original, library: '${trial.path}/FilesProvider');
      final after = '$current/Documents/Music/two.flac';
      final held = File(
        after,
      ).renameSync('${trial.path}/temporarily-unavailable.flac');
      await check(original);
      held.renameSync(after);
      await check(['$current$relative', after]);
    },
  );

  test('a later replacement at a re-tagged path is left alone', () async {
    final before = '$old$relative';
    final initial = await open(old);
    await LibraryScanner(targetFolder: '$old/Documents', repo: initial).run();
    await editGenre(initial, before);
    await initial.close();
    Directory(old).renameSync(current);
    // Same title, artist and duration, but a different, unedited copy.
    final replacement = File(
      '../mai_an_core/test/fixtures/tagged.flac',
    ).copySync('$current$relative');
    replacement.setLastModifiedSync(DateTime.utc(2020));
    final reopened = await open(current);
    expect((await reopened.allTracks()).single.path, before);
    await reopened.close();
  });

  test('a second open leaves another app’s Documents alone', () async {
    final otherRoot = Directory(
      '${Directory(old).parent.path}/ACA10000-A000-4000-9000-000000000003',
    );
    final provider = Directory('${otherRoot.path}/Documents/Music')
      ..createSync(recursive: true);
    final external = File('$old$relative').copySync('${provider.path}/two.flac')
      ..setLastModifiedSync(DateTime.utc(2020));
    final initial = await open(old);
    await LibraryScanner(targetFolder: trial.path, repo: initial).run();
    await initial.close();
    Directory(old).renameSync(current);
    final copy = external.copySync('$current/Documents/Music/two.flac');
    copy.setLastModifiedSync(external.lastModifiedSync());
    otherRoot.renameSync('${trial.path}/detached-provider');
    for (var launch = 0; launch < 2; launch++) {
      final repo = await open(current);
      expect(
        (await repo.allTracks()).map((t) => t.path),
        unorderedEquals(['$current$relative', external.path]),
      );
      await repo.close();
    }
  });

  test(
    'a moved sandbox never adopts a foreign bookmark, changed file or symlink',
    () async {
      final music = '$old/Documents/Music';
      final foreign =
          '${trial.path}/Containers/Data/Application/ACA10000-A000-4000-9000-000000000003/Documents/Music';
      Directory(foreign).createSync(recursive: true);
      final original = File('$old$relative');
      final bookmarked = original.copySync('$foreign/other.flac');
      original.copySync('$music/changed.flac');
      original.copySync('$music/link.flac');
      original.copySync('$music/impostor.flac');
      final repo = await open(old);
      await LibraryScanner(targetFolder: trial.path, repo: repo).run();
      await repo.close();
      Directory(old).renameSync(current);
      final currentMusic = '$current/Documents/Music';
      File(
        '$currentMusic/changed.flac',
      ).writeAsBytesSync([1, 2, 3], mode: FileMode.append);
      final impostor = File('$currentMusic/impostor.flac');
      final stamp = impostor.lastModifiedSync();
      // A different title with exactly the original size, duration and mtime.
      final tagged = latin1.decode(impostor.readAsBytesSync());
      expect(tagged, contains('Flac Title'));
      impostor.writeAsBytesSync(
        latin1.encode(tagged.replaceFirst('Flac Title', 'Fake Title')),
      );
      impostor.setLastModifiedSync(stamp);
      final linkStamp = File('$currentMusic/link.flac').lastModifiedSync();
      File('$currentMusic/link.flac').deleteSync();
      final outside = bookmarked.copySync('${trial.path}/outside.flac');
      outside.setLastModifiedSync(linkStamp);
      Link('$currentMusic/link.flac').createSync(outside.path);
      // Even when a provider becomes unavailable and an identical relative
      // file is present, the recorded previous app container is the only owner.
      final other = bookmarked.copySync('$currentMusic/other.flac');
      other.setLastModifiedSync(bookmarked.lastModifiedSync());
      Directory(foreign).parent.renameSync('${trial.path}/detached-provider');
      final fixed = await open(current);
      final indexed = (await fixed.allTracks()).map((t) => t.path);
      expect(
        indexed,
        containsAll([
          '$current$relative',
          '$music/changed.flac',
          '$music/impostor.flac',
          '$music/link.flac',
          bookmarked.path,
        ]),
      );
      expect(indexed, isNot(contains(other.path)));
      await fixed.close();
    },
  );
}
