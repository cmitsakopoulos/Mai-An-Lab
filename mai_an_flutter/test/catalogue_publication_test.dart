import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/downloads/catalogue_journal.dart';
import 'package:mai_an_lab/downloads/companion_download.dart' show JobCancelled;

void main() {
  test(
    'Files retry recovers a numbered copy after a lost publication reply',
    () async {
      final root = Directory.systemTemp.createTempSync('catalogue_publish');
      var journal = CatalogueJournal(root.path);
      addTearDown(() {
        journal.close();
        root.deleteSync(recursive: true);
      });
      final id = journal.add('qobuz', 'track', '1', 'cd', 'Song', '');
      final stage = await journal.filesStage(id);
      final source = File('${stage.path}/Song.flac')
        ..writeAsStringSync('tagged audio');
      final folder = Directory('${root.path}/provider')..createSync();
      final original = File('${folder.path}/Song.flac')
        ..writeAsStringSync('existing file');
      final numbered = File('${folder.path}/Song (2).flac');
      var copies = 0, locked = false, stopped = false;
      Future<String> run() => journal.publishToFiles(
        id,
        'folder-grant',
        source,
        listDestination: () async {
          if (locked) throw const FileSystemException('Provider unavailable');
          return folder.listSync().map((e) => e.path);
        },
        verify: CatalogueJournal.matchesDigest,
        checkCancelled: () {
          if (stopped) throw const JobCancelled();
        },
        publish: () async {
          copies++;
          await source.copy(numbered.path);
          if (copies == 1) {
            throw const FileSystemException('Provider reply lost');
          }
          return numbered.path;
        },
      );
      await expectLater(run(), throwsA(isA<FileSystemException>()));
      journal.close();
      journal = CatalogueJournal(root.path);
      expect((await journal.filesStage(id)).path, stage.path);
      expect(source.readAsStringSync(), 'tagged audio');
      locked = true;
      await expectLater(run(), throwsA(isA<FileSystemException>()));
      locked = false;
      stopped = true;
      await expectLater(run(), throwsA(isA<JobCancelled>()));
      stopped = false;
      expect(await run(), numbered.path);
      expect(await run(), numbered.path);
      expect(copies, 1);
      expect(original.readAsStringSync(), 'existing file');
      expect(numbered.readAsStringSync(), 'tagged audio');
      numbered.deleteSync();
      expect(await run(), numbered.path);
      expect(copies, 2);
      journal.forget(id);
      expect(stage.existsSync(), isFalse);
      expect(numbered.existsSync(), isTrue);
    },
  );
}
