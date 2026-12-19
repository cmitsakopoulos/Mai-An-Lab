import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/scan/library_scanner.dart';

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

  Future<LibraryRepository> open(String root, {bool legacy = false}) =>
      LibraryRepository.open(
        '$root/library.db',
        writable: true,
        iosDocuments: legacy ? null : '$root/Documents',
      );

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
