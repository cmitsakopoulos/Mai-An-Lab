import 'dart:async';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/download_jobs.dart';
import 'package:mai_an_core/search_result.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/addressed_download_runner.dart';
import '../src/download_jobs_page.dart';

void main() {
  test('a kicked Soulseek job is paused loudly, never resumed by itself, '
      'and offers Resume once (5.2 F10, D24)', () async {
    final host = Catalogue(sqlite3.openInMemory());
    addTearDown(host.db.close);
    SyncEngine.attach(host, deviceUid: 'mac');
    final jobs = DownloadJobs(host);
    SearchResult song(String n) => SearchResult(
      source: 'soulseek',
      kind: SearchKind.track,
      id: 'p|$n',
      filename: n,
      peer: const PeerOffer(username: 'p'),
      size: 10,
    );
    jobs.enqueue(
      source: 'soulseek',
      tier: 'mp3',
      targetDevice: 'mac',
      items: [song('one'), song('two')],
    );
    var starts = 0;
    final ended = Completer<DownloadJob>();
    final runner = AddressedDownloadRunner(
      jobs: jobs,
      device: 'mac',
      onChange: (job) {
        if (job != null && !ended.isCompleted) ended.complete(job);
      },
      workers: {
        'soulseek': (active) async {
          starts++;
          active.transferring(0, total: 10, received: 10);
          active.complete(0, 'MP3', 'Mac');
          active.transferring(1, received: 3, total: 10);
          throw const DownloadFailure(
            'kicked',
            'Soulseek signed this account in somewhere else.',
          );
        },
      },
    );
    addTearDown(runner.close);
    runner.tick();
    final job = await ended.future.timeout(const Duration(seconds: 2));
    expect(job.phase, DownloadJobPhase.failed);
    expect(job.waitsForResume, isTrue);
    expect(job.notDone().map((i) => i.filename), ['two']);
    for (var i = 0; i < 3; i++) {
      runner.tick();
      await Future<void>.delayed(Duration.zero);
    }
    expect(starts, 1, reason: 'a kicked job never runs again by itself');

    final say = downloadJobPage(job, 'Mac')['say'] as Map;
    expect(say['line'], 'Soulseek signed in elsewhere: this job is paused');
    expect(say['tone'], 'problem');
    expect(say['action'], 'resume');
    final after = downloadJobPage(job, 'Mac', resumed: true)['say'] as Map;
    expect(after.containsKey('action'), isFalse);
    expect(after['line'], 'Resumed');
  });

  test(
    'phone pauses the engine, waits for logout and explicitly resumes the remaining files',
    () async {
      final phone = Catalogue(sqlite3.openInMemory()),
          host = Catalogue(sqlite3.openInMemory());
      addTearDown(phone.db.close);
      addTearDown(host.db.close);
      final a = SyncEngine.attach(phone, deviceUid: 'a'),
          b = SyncEngine.attach(host, deviceUid: 'b');
      final here = DownloadJobs(phone), there = DownloadJobs(host);
      final uid = here
          .enqueue(
            source: 'soulseek',
            tier: 'mp3',
            targetDevice: 'b',
            items: const [
              SearchResult(
                source: 'soulseek',
                kind: SearchKind.track,
                id: 'p|song',
                filename: 'song',
                peer: PeerOffer(username: 'p'),
                size: 10,
              ),
            ],
          )
          .uid;
      b.apply(a.pull({}));
      final logout = Completer<void>();
      var starts = 0;
      final runner = AddressedDownloadRunner(
        jobs: there,
        device: 'b',
        onChange: (_) {},
        workers: {
          'soulseek': (active) async {
            if (++starts == 1) {
              active.transferring(0, received: 4, total: 10);
              await active.whenStopped;
              await logout.future;
            } else {
              active.transferring(0, total: 10);
              active.transferring(0, total: 10, received: 10);
              active.complete(0, 'AAC 320', 'Server');
            }
          },
        },
      );
      addTearDown(runner.close);
      runner.tick();
      here.handover(uid, pause: true);
      b.apply(a.pull({}));
      runner.tick();
      expect(there.get(uid)!.phase, DownloadJobPhase.transferring);
      logout.complete();
      await Future<void>.delayed(Duration.zero);
      runner.tick();
      a.apply(b.pull({}));
      expect(here.get(uid)!.phase, DownloadJobPhase.pausedInUse);
      expect(starts, 1);
      here.handover(uid, pause: false);
      b.apply(a.pull({}));
      runner.tick();
      await Future<void>.delayed(Duration.zero);
      expect(there.get(uid)!.phase, DownloadJobPhase.done);
      expect(starts, 2);
    },
  );
  test(
    'a role switch fails the running Soulseek job loudly (5.2 F1)',
    () async {
      final catalogue = Catalogue(sqlite3.openInMemory());
      addTearDown(catalogue.db.close);
      SyncEngine.attach(catalogue, deviceUid: 'mac');
      final jobs = DownloadJobs(catalogue);
      final uid = jobs
          .enqueue(
            source: 'soulseek',
            tier: 'cd',
            targetDevice: 'mac',
            items: const [
              SearchResult(
                source: 'soulseek',
                kind: SearchKind.track,
                id: 'p|song',
                filename: 'song',
                peer: PeerOffer(username: 'p'),
                size: 10,
              ),
            ],
          )
          .uid;
      final started = Completer<void>(), ended = Completer<DownloadJob>();
      final runner = AddressedDownloadRunner(
        jobs: jobs,
        device: 'mac',
        workers: {
          'soulseek': (job) async {
            job.transferring(0, received: 2, total: 10);
            started.complete();
            await job.whenStopped;
          },
        },
        onChange: (job) {
          if (job != null && !ended.isCompleted) ended.complete(job);
        },
      );
      addTearDown(runner.close);
      runner.tick();
      await started.future;
      runner.stopActive(
        const DownloadFailure('serverRole', "Servers don't download."),
        sources: const {'library'},
      );
      await Future<void>.delayed(Duration.zero);
      expect(jobs.get(uid)!.phase, DownloadJobPhase.transferring);
      runner.stopActive(
        const DownloadFailure('serverRole', "Servers don't download."),
        sources: const {'soulseek'},
      );
      final job = await ended.future;
      expect(job.phase, DownloadJobPhase.failed);
      expect(job.progress.message, "Servers don't download.");
    },
  );
  for (final stop in ['queued', 'transferring', 'after completion']) {
    test('Stop while requester still sees queued, host $stop', () async {
      final phone = Catalogue(sqlite3.openInMemory());
      final server = Catalogue(sqlite3.openInMemory());
      addTearDown(phone.db.close);
      addTearDown(server.db.close);
      final a = SyncEngine.attach(phone, deviceUid: 'phone');
      final b = SyncEngine.attach(server, deviceUid: 'server');
      final requests = DownloadJobs(phone);
      final jobs = DownloadJobs(server);
      final id = requests
          .enqueue(
            source: 'soulseek',
            tier: 'cd',
            targetDevice: 'server',
            items: const [
              SearchResult(
                source: 'soulseek',
                kind: SearchKind.track,
                id: 'p|song',
                filename: 'song',
                peer: PeerOffer(username: 'p'),
                size: 10,
              ),
            ],
          )
          .uid;
      b.apply(a.pull({}));
      final end = Completer<DownloadJob>();
      var starts = 0;
      final runner = AddressedDownloadRunner(
        jobs: jobs,
        device: 'server',
        workers: {
          'soulseek': (job) async {
            starts++;
            job.transferring(0, received: 8, total: 10);
            if (stop == 'transferring') await job.whenStopped;
            if (!job.stopped) job.complete(0, 'FLAC', 'Server');
          },
        },
        onChange: (job) {
          if (job != null) end.complete(job);
        },
      );
      addTearDown(runner.close);
      if (stop != 'queued') runner.tick();
      if (stop == 'after completion') await end.future;
      final stale = b.pull({});
      expect(requests.requestCancel(id), isTrue);
      String line() =>
          (downloadJobPage(requests.get(id)!, 'Server')['say'] as Map)['line']
              as String;
      expect(line(), 'Stop requested on Server');
      if (stop == 'transferring') {
        expect(jobs.get(id)!.phase, DownloadJobPhase.transferring);
        expect(jobs.get(id)!.cancelRequested, isFalse);
      }
      b.apply(a.pull({}));
      runner.tick();
      await end.future.timeout(const Duration(seconds: 2));
      a.apply(b.pull({}).reversed.toList());
      a.apply(stale);
      expect(starts, stop == 'queued' ? 0 : 1);
      expect(
        line(),
        stop == 'after completion'
            ? 'Saved on Server · FLAC'
            : 'Stopped on Server',
      );
    });
  }
}
