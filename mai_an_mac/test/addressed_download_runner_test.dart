import 'dart:async';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/download_jobs.dart';
import 'package:mai_an_core/search_result.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/addressed_download_runner.dart';
import '../src/download_jobs_page.dart';

void main() {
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
            source: 'qobuz',
            tier: 'cd',
            targetDevice: 'server',
            items: const [
              SearchResult(source: 'qobuz', kind: SearchKind.track, id: '1'),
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
          'qobuz': (job) async {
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
