import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/download_jobs.dart';
import 'package:test/test.dart';

import '../src/addressed_download_runner.dart';
import '../src/ffmpeg.dart';
import '../src/home.dart';
import '../src/library_conversion.dart';
import '../src/locations.dart';

void main() {
  test(
    'conversion keeps the song identity and requires consent for its last lossless copy',
    () async {
      final ffmpeg = (await Ffmpeg.find())!;
      final temp = Directory.systemTemp.createTempSync('library-conversion-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final home = MaiAnHome('${temp.path}/home', deviceName: 'Studio');
      final cat = home.catalogue;
      addTearDown(cat.db.close);
      final locations = MacLocations(home, findFp: false);
      final music = Directory('${temp.path}/Music')..createSync();
      final place = locations.add(music.path, scanNow: false);
      final original = File(
        '../mai_an_core/test/fixtures/tagged.flac',
      ).copySync('${music.path}/Original.flac');
      final id = cat
          .addFile(
            place,
            'Original.flac',
            facts: const FileFacts(codec: 'flac'),
          )
          .songId;
      final uid = cat.song(id)!['uid'] as String;
      final local = LibraryConversion(cat, locations, ffmpeg, 'Studio');
      final jobs = DownloadJobs(cat);
      expect(local.request([uid], 'aac_320k', confirm: true), {
        'count': 1,
        'last': 1,
        'lastSongs': [uid],
        'again': 0,
      });
      expect(jobs.list(), isEmpty);
      expect(original.existsSync(), isTrue);

      final request = local.request(
        [uid],
        'aac_320k',
        confirm: true,
        allowLast: {uid},
      );
      final finished = Completer<DownloadJob>();
      final runner = AddressedDownloadRunner(
        jobs: jobs,
        device: home.sync.deviceUid,
        workers: {'library': local.run},
        onChange: (job) {
          if (job != null && job.phase.terminal) finished.complete(job);
        },
      );
      addTearDown(runner.close);
      runner.tick();
      final job = await finished.future;
      expect(job.uid, request['jobId']);
      expect(job.phase, DownloadJobPhase.done, reason: job.progress.message);
      expect(original.existsSync(), isFalse);
      expect(cat.songIdByUid(uid), id);
      expect(cat.files(id).single['path'], 'Original.m4a');
      final converted = await ffmpeg.probeAudio('${music.path}/Original.m4a');
      expect(converted?.codec, 'aac');
      expect(converted?.durationSeconds, greaterThan(0));
    },
    skip: Ffmpeg.which('ffmpeg') == null || Ffmpeg.which('ffprobe') == null
        ? 'ffmpeg and ffprobe required'
        : false,
  );

  test('the server never converts its own files, whoever asks', () {
    final temp = Directory.systemTemp.createTempSync('library-conversion-');
    addTearDown(() => temp.deleteSync(recursive: true));
    final home = MaiAnHome('${temp.path}/home', deviceName: 'Server');
    addTearDown(home.catalogue.db.close);
    final locations = MacLocations(home, findFp: false);
    final music = Directory('${temp.path}/Music')..createSync();
    final place = locations.add(music.path, scanNow: false);
    final original = File('${music.path}/Song.flac')..writeAsStringSync('x');
    final id = home.catalogue
        .addFile(place, 'Song.flac', facts: const FileFacts(codec: 'flac'))
        .songId;
    final uid = home.catalogue.song(id)!['uid'] as String;
    final conversion = LibraryConversion(
      home.catalogue,
      locations,
      Ffmpeg.forExecutable('ffmpeg', probe: 'ffprobe'),
      'Server',
      locked: () => true,
    );
    expect(
      () => conversion.request(
        [uid],
        'opus_192k',
        confirm: true,
        allowLast: {uid},
      ),
      throwsStateError,
    );
    expect(DownloadJobs(home.catalogue).list(), isEmpty);
    expect(original.existsSync(), isTrue);
  });
}
