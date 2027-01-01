// queue_controller.py's tests (tests/test_download_queue.py), ported, plus
// the workflow paths Flet covers in test_sync_and_batch.py: retries, cancel,
// features stored with the file, the Mac told how each transfer ended, and
// one quiet scan after the queue drains.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maian_native/maian_native.dart';
import 'package:mai_an_core/download_history.dart';
import 'package:mai_an_core/download_jobs.dart' as remote;
import 'package:mai_an_core/search_result.dart';
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/downloads/companion_download.dart';
import 'package:mai_an_lab/downloads/download_queue.dart';
import 'package:mai_an_lab/downloads/household_downloads.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:flutter/material.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:mai_an_lab/ui/source_capsule.dart';
import 'package:mai_an_lab/sync/coming.dart';

import 'soulseek_test.dart' show ManualEngine, file, pump;
import 'support/fake_soulseek_platform.dart';

class _Sync extends Fake implements CompanionSyncManager {}

class _Remote extends Fake implements remote.DownloadJob {
  _Remote(
    this.uid,
    this.phase, {
    this.cancelRequested = false,
    this.bytes = 10,
  });
  @override
  final String uid;
  @override
  final remote.DownloadJobPhase phase;
  @override
  final bool cancelRequested;
  final int bytes;
  @override
  String get targetDevice => 'mac';
  @override
  List<SearchResult> get items => const [
    SearchResult(source: 'soulseek', kind: SearchKind.track, id: 'test'),
  ];
  @override
  remote.DownloadJobProgress get progress => remote.DownloadJobProgress(
    phase: phase,
    items: [
      remote.DownloadItemProgress(
        state: remote.DownloadItemState.done,
        bytesReceived: bytes,
        bytesTotal: 10,
      ),
    ],
  );
}

class _Household extends HouseholdDownloads {
  _Household() : super(_Sync(), () => null, null);
  @override
  String name(String uid) => 'Mac';
  @override
  Future<void> recordHistory(DownloadRecord record) async =>
      history.add(record);
  void refreshJobs(List<_Remote> rows) {
    jobs = rows;
    notifyListeners();
  }
}

class _Bridge implements NotificationBridge {
  final progress = <List<Object?>>[];
  final finished = <(String, String?)>[];

  @override
  Stream<NotificationAction> get actions => const Stream.empty();

  @override
  Future<void> showProgress({
    required String job,
    required String title,
    required String content,
    required int progress,
    required int total,
    required bool done,
    required bool cancellable,
    String? actionLabel,
    String? actionTarget,
    Map<String, Object?> look = const {},
  }) async {
    if (done) {
      finished.add((content, actionTarget));
    } else {
      this.progress.add([progress, total, content]);
    }
  }

  @override
  Future<void> showAlert({
    required String key,
    required String title,
    required String content,
    String navigateTo = '',
    String? actionLabel,
    String? actionTarget,
    bool urgent = false,
    String icon = '',
    String channel = '',
    int timeoutMs = 0,
    String? replyTo,
  }) async {}

  @override
  Future<void> cancelAlert(String key) async {}
}

class _Clock extends Stopwatch {
  _Clock(this.async);
  final FakeAsync async;
  @override
  Duration get elapsed => async.elapsed;
}

class _Host implements DownloadHost {
  final snacks = <String>[];
  final reports = <(String, bool)>[];
  final stored = <(String, Map<String, Object?>)>[];
  var successes = 0;
  var scans = 0;
  var downloads = 0;

  /// What each download call does; default: one file named after the job.
  Future<List<String>> Function(
    DownloadJob job,
    DownloadProgress progress,
    bool Function() isCancelled,
  )?
  onDownload;

  @override
  void snack(String text) => snacks.add(text);
  @override
  Future<String> downloadDir() async => '/music';
  @override
  Future<List<String>> download(
    DownloadJob job,
    String dir, {
    required DownloadProgress progress,
    required bool Function() isCancelled,
  }) {
    downloads++;
    final f = onDownload;
    if (f != null) return f(job, progress, isCancelled);
    return Future.value(['$dir/${job.title}.flac']);
  }

  @override
  Future<void> Function(String path, Map<String, Object?> dsp)?
  get persistFeatures =>
      (path, dsp) async => stored.add((path, dsp));
  @override
  void downloadSucceeded() => successes++;
  @override
  void quietScan() => scans++;
  @override
  void transferFinished(String transferId, {required bool ok}) =>
      reports.add((transferId, ok));
}

Map<String, Object?> _item(int i, {String source = 'soulseek'}) => {
  'id': '$i',
  'media_type': 'track',
  'source': source,
  'ui_title': 'Track $i',
  'ui_subtitle': 'Artist',
  'image': '',
};

Map<String, Object?> _transfer(String id, {Object? dsp}) => {
  'source': 'companion',
  'media_type': 'track',
  'id': id,
  'companion_transfer_id': id,
  'url': 'http://mac/api/v1/tracks/stream?path=%2Fm%2F$id.flac',
  'ui_title': 'T$id',
  'ui_subtitle': 'A',
  'dsp_features': dsp,
  'quality_label': 'FLAC',
};

DownloadQueue _held([_Host? host]) =>
    DownloadQueue(host ?? _Host(), bridge: _Bridge())..holdWorker = true;

void main() {
  testWidgets('a failure shown once is not news when the app opens again', (
    t,
  ) async {
    final prefs = <String, Object?>{};
    // Each run reads the jobs from the library after the pill is up.
    Future<(_Household, ComingSongs)> open() async {
      await t.pumpWidget(const SizedBox());
      final household = _Household(), coming = ComingSongs();
      final queue = DownloadQueue(_Host(), bridge: _Bridge())
        ..household = household;
      await t.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(),
          home: Scaffold(
            body: SourceCapsule(
              downloads: queue,
              coming: coming,
              pref: (k) => prefs[k],
              savePref: (k, v) async => prefs[k] = v,
              onSearchTab: false,
              onOpenDownloads: () {},
            ),
          ),
        ),
      );
      return (household, coming);
    }

    Future<void> settle() async {
      await t.pump();
      await t.pump(const Duration(seconds: 1));
    }

    const failed = remote.DownloadJobPhase.failed;
    var (household, coming) = await open();
    household.refreshJobs([_Remote('bug', failed)]);
    coming.fail('s1', 'Gone');
    await settle();
    expect(find.text('2 failed'), findsOneWidget);
    await t.pump(const Duration(minutes: 1));
    expect(find.text('2 failed'), findsOneWidget, reason: 'until it is tapped');

    (household, coming) = await open();
    household.refreshJobs([_Remote('bug', failed)]);
    coming.fail('s1', 'Gone');
    await settle();
    expect(find.textContaining('failed'), findsNothing);
    household.refreshJobs([_Remote('new', failed), _Remote('bug', failed)]);
    await settle();
    expect(find.text('1 failed'), findsOneWidget);

    // Asked for again by hand, and it failed again.
    (household, coming) = await open();
    coming.fail('s1', 'Gone');
    await settle();
    expect(find.textContaining('failed'), findsNothing);
    coming.forgive(['s1']);
    coming.fail('s1', 'Gone');
    await settle();
    expect(find.text('1 failed'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  test('Companion snapshots need the same live job and a complete receipt', () {
    final household = _Household();
    final queue = _held()..household = household;
    const active = remote.DownloadJobPhase.transferring;
    const done = remote.DownloadJobPhase.done;
    for (final row in [
      _Remote('old', done),
      _Remote('new', done, bytes: 4),
      _Remote('new', done, cancelRequested: true),
      _Remote('new', remote.DownloadJobPhase.cancelled),
    ]) {
      household.refreshJobs([_Remote('new', active)]);
      household.refreshJobs([row]);
      expect(queue.completion, isNull);
      if (row.uid == 'new') {
        expect(household.line(row), isNot(contains('Saved')));
      }
    }
    household.refreshJobs([_Remote('final', active)]);
    household.refreshJobs([_Remote('final', done)]);
    expect(queue.completion, isNotNull);
    expect(household.line(household.jobs.single), 'Saved on Mac');
    household.refreshJobs([]);
    expect(queue.completion, isNull);
    household.refreshJobs([_Remote('final', done)]);
    expect(queue.completion, isNull);
    household.dispose();
  });

  test(
    'peer history separates a mixed folder from its successful retry',
    () async {
      final engine = ManualEngine();
      final session = SoulseekSession(
        platform: FakePlatform(),
        config: () => const SoulseekConfig(
          enabled: true,
          username: 'fixture',
          password: 'fixture',
          listenPort: 50300,
        ),
        engineFor: (_) => engine,
      );
      addTearDown(session.dispose);
      final household = _Household();
      final host = _Host();
      final queue = _held(host)
        ..household = household
        ..soulseek = session;
      final a = file('first.flac'), b = file('second.flac');
      await session.download('peer', a);
      await session.download('peer', b);
      const saved = TransferUpdate(
        TransferState.completed,
        bytes: 1000,
        localPath: '/fixture/song.flac',
      );
      engine.downloads[a.filename]!.add(saved);
      await pump();
      expect(household.history, isEmpty);
      engine.downloads[b.filename]!.add(
        const TransferUpdate(TransferState.failed),
      );
      await pump();
      expect(household.history.single.outcome, DownloadOutcome.failed);
      expect(queue.completion, isNull);
      await session.retry(session.transfers.firstWhere((t) => t.file == b));
      engine.downloads[b.filename]!.add(saved);
      await pump();
      expect(household.history.last.outcome, DownloadOutcome.done);
      expect(household.history.last.trackCount, 1);
      expect(host.successes, 2);
      session.clearFinished();
      expect(household.history.length, 2);
      expect(queue.completion, isNull);
    },
  );

  group('chip desync regression', () {
    test('rapid enqueues all survive', () {
      final q = _held()
        ..enqueue(_item(1))
        ..enqueue(_item(2))
        ..enqueue(_item(3));
      expect(q.pending.length, 3);
      expect(q.activeCount, 3);
      expect(q.pending.map((j) => j.title), ['Track 1', 'Track 2', 'Track 3']);
    });

    test('every job gets a distinct id', () {
      final jobs = _held().enqueueMany([for (var i = 0; i < 5; i++) _item(i)]);
      expect(jobs.map((j) => j.id).toSet().length, 5);
    });
  });

  group('job model', () {
    test('denormalises display fields', () {
      final job = _held().enqueue(_item(1), qualityTier: 'hires');
      expect(job.state, JobState.queued);
      expect(job.source, 'soulseek');
      expect(job.title, 'Track 1');
      expect(job.qualityLabel, 'HIRES');
      // Only the old Qobuz/Deezer numbers had a hires value (gone in 5.3).
      expect(job.metadata['quality'], isNull);
    });

    test('the old quality numbers are the same for every source', () {
      expect(DownloadQueue.qualityInt('soulseek', 'mp3'), 1);
      expect(DownloadQueue.qualityInt('soulseek', 'cd'), 2);
      expect(DownloadQueue.qualityInt('soulseek', 'hires'), isNull);
    });

    test('a Mac transfer shows its real quality', () {
      final job = _held().enqueueMany([
        {..._transfer('a'), 'quality_label': 'AAC 320'},
      ], qualityTier: 'original').single;
      expect(job.qualityLabel, 'AAC 320');
      expect(job.url, startsWith('http://mac/'));
      expect(job.transferId, 'a');
    });

    test('enqueue_many notifies once for the batch', () {
      final q = _held();
      var calls = 0;
      q.addListener(() => calls++);
      q.enqueueMany([for (var i = 0; i < 40; i++) _item(i)]);
      expect(calls, 1);
    });
  });

  group('removal and retry', () {
    test('remove a pending job', () {
      final q = _held();
      final jobs = q.enqueueMany([for (var i = 0; i < 3; i++) _item(i)]);
      q.remove(jobs[1].id);
      expect(q.pending.map((j) => j.id), [jobs[0].id, jobs[2].id]);
      expect(jobs[1].state, JobState.cancelled);
      expect(jobs[1].status, 'Removed');
    });

    test('removing the job in flight requests cancellation', () {
      final host = _Host();
      final q = _held(host);
      final job = q.enqueue(_item(1));
      q.currentJob = q.pending.single;
      q.remove(job.id);
      expect(q.cancelRequested, isTrue);
      expect(host.snacks, isEmpty);
    });

    test('retry re-queues a failed job', () {
      final q = _held();
      final job = q.enqueue(_item(1));
      q.remove(job.id); // pending → history (cancelled)
      job.state = JobState.failed;
      final fresh = q.retry(job.id);
      expect(fresh, isNotNull);
      expect(fresh!.state, JobState.queued);
      expect(fresh.percent, 0.0);
      expect(fresh.id, isNot(job.id));
      expect(q.pending.length, 1);
    });

    test('retry refuses an active job', () {
      final q = _held();
      expect(q.retry(q.enqueue(_item(1)).id), isNull);
    });

    test('clear cancels everything and records it', () {
      final host = _Host();
      final q = _held(host);
      final jobs = q.enqueueMany([for (var i = 0; i < 3; i++) _item(i)]);
      expect(q.clear(), 3);
      expect(q.pending, isEmpty);
      expect(q.cancelRequested, isTrue);
      expect(jobs.every((j) => j.state == JobState.cancelled), isTrue);
      // Cleared jobs stay visible as outcomes.
      expect(q.history.length, 3);
      expect(host.snacks, ['Queue cleared (3 items).']);
    });

    test('history is bounded', () {
      final q = _held();
      for (var i = 0; i < historyLimit + 15; i++) {
        q.remove(q.enqueue(_item(i)).id);
      }
      expect(q.history.length, historyLimit);
    });

    test('clear_finished leaves active jobs alone', () {
      final q = _held();
      q.remove(q.enqueue(_item(1)).id);
      q.enqueue(_item(2));
      q.clearFinished();
      expect(q.history, isEmpty);
      expect(q.activeCount, 1);
    });

    test('a removed Mac transfer is reported as not arrived', () {
      final host = _Host();
      final q = _held(host);
      q.remove(q.enqueueMany([_transfer('t1')]).single.id);
      expect(host.reports, [('t1', false)]);
    });
  });

  group('observers', () {
    test('listeners hear state changes', () {
      final q = _held();
      var calls = 0;
      q.addListener(() => calls++);
      final job = q.enqueue(_item(1));
      q.set(job, status: 'Downloading', percent: 50);
      q.remove(job.id);
      expect(calls, greaterThanOrEqualTo(3));
    });

    test('a failing listener does not break the queue', () {
      final q = _held();
      q.addListener(() => throw StateError('boom'));
      var ok = 0;
      q.addListener(() => ok++);
      q.enqueue(_item(1));
      expect(q.pending.length, 1);
      expect(ok, 1);
    });

    test('active first, then pending, then newest finished', () {
      final q = _held();
      final old = q.enqueue(_item(0));
      q.remove(old.id);
      old.state = JobState.done;
      final newer = q.enqueue(_item(1));
      q.remove(newer.id);
      newer.state = JobState.done;
      q.enqueue(_item(2));
      q.currentJob = q.pending.first;
      q.enqueue(_item(3));
      // currentJob is still in pending here; the worker pops it first.
      expect(q.jobs.first.title, 'Track 2');
      expect(q.jobs.map((j) => j.title).skip(2), [
        'Track 3',
        'Track 1',
        'Track 0',
      ]);
    });
  });

  group('download notification', () {
    Future<_Bridge> runBatch(List<JobState> outcomes) async {
      final bridge = _Bridge();
      final q = DownloadQueue(_Host(), bridge: bridge);
      final states = outcomes.iterator;
      q.workflowOverride = (job) async {
        q.set(job, percent: 50);
        states.moveNext();
        q.set(job, state: states.current, percent: 100);
      };
      q.enqueueMany([for (var i = 0; i < outcomes.length; i++) _item(i)]);
      await q.worker;
      return bridge;
    }

    test('batch progress counts finished jobs', () async {
      final b = await runBatch([JobState.done, JobState.done]);
      // The second job at 50 %: one finished (100) + 50, of 2 × 100. The
      // notifier throttles, so look at what it was asked to show.
      expect(
        b.progress.any((p) => p[1] == 200 && '${p[2]}'.contains('of 2')),
        isTrue,
      );
    });

    test('summary reports done and failed', () async {
      final b = await runBatch([JobState.done, JobState.failed, JobState.done]);
      expect(b.finished.last.$1, '2 downloads finished · 1 failed.');
      // A failed non-Mac job can be retried from the card.
      expect(b.finished.last.$2, 'downloads:retry');
    });

    test('all cancelled removes the notification', () async {
      final b = await runBatch([JobState.cancelled]);
      expect(b.finished.last.$1, '');
    });

    test('a worker crash still finishes', () async {
      final bridge = _Bridge();
      final q = DownloadQueue(_Host(), bridge: bridge);
      q.workflowOverride = (job) async {
        q.set(job, percent: 10);
        throw StateError('boom');
      };
      q.enqueue(_item(1));
      await expectLater(q.worker, throwsStateError);
      expect(bridge.finished.length, 1);
      expect(q.isProcessing, isFalse);
    });
  });

  group('workflow', () {
    for (final cancel in [false, true]) {
      test(
        'no success for ${cancel ? "late cancellation" : "empty result"}',
        () async {
          final host = _Host();
          final q = DownloadQueue(
            host,
            bridge: _Bridge(),
            retryDelay: (_) => Duration.zero,
          );
          host.onDownload = (job, progress, _) async {
            if (cancel) q.remove(job.id);
            return cancel ? ['/fixture/late.flac'] : [];
          };
          q.enqueue(_transfer('late'));
          await q.worker;
          expect(host.successes, 0);
          expect(host.reports.single, ('late', false));
          expect(
            q.history.single.state,
            cancel ? JobState.cancelled : JobState.failed,
          );
        },
      );
    }

    test(
      'mixed attempts, late staging progress and retry use the live job',
      () {
        fakeAsync((time) {
          final host = _Host();
          final queue = DownloadQueue(host, bridge: _Bridge());
          final statuses = <String>[];
          queue.addListener(() => statuses.add(queue.currentJob?.status ?? ''));
          late DownloadProgress oldProgress;
          host.onDownload = (job, progress, _) async {
            progress('Finished', 100, 'Saved staging file');
            if (job.title == 'Track 1') {
              oldProgress = progress;
              throw StateError('publication failed');
            }
            return ['/fixture/ok.flac'];
          };
          queue.enqueueMany([_item(1), _item(2)]);
          time.elapse(const Duration(milliseconds: 399));
          expect(statuses, isNot(contains('Finished')));
          expect(host.successes, 0);
          time.elapse(const Duration(milliseconds: 1));
          expect(host.successes, 1);
          expect(queue.completion, isNull);
          final failed = queue.history.first;
          host.onDownload = (_, _, _) async => ['/fixture/retried.flac'];
          final retry = queue.retry(failed.id)!;
          oldProgress('transferring', 99, 'stale');
          expect(failed.state, JobState.failed);
          expect(failed.status, 'Failed');
          time.elapse(Duration.zero);
          expect(queue.completion, same(retry));
          expect(host.successes, 2);
          queue.clearFinished();
          expect(queue.completion, isNull);
          expect(host.successes, 2);
        });
      },
    );

    test('a Mac transfer lands: features, ack, haptic, one quiet scan', () {
      fakeAsync((async) {
        final host = _Host();
        final q = DownloadQueue(host, bridge: _Bridge());
        host.onDownload = (job, progress, _) async {
          progress('transferring', 40, '0.4/1.0 MB');
          // The Mac's name arrives decomposed (NFD).
          return ['/music/Ά.flac'.replaceAll('Ά', 'Ά')];
        };
        q.enqueueMany([
          _transfer('t1', dsp: {'bpm': 120.0, 'timbre_b64': ''}),
          _transfer('t2'),
        ], qualityTier: 'original');
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 1));
        expect(q.isIdle, isTrue);
        expect(q.history.map((j) => j.state), [JobState.done, JobState.done]);
        expect(q.history.first.status, 'Finished');
        expect(q.history.first.detail, 'Download complete');
        expect(host.reports, [('t1', true), ('t2', true)]);
        expect(host.stored.single.$1, '/music/Ά.flac'); // stored under NFC
        expect(host.successes, 2);
        expect(host.scans, 0);
        async.elapse(const Duration(seconds: 1));
        expect(host.scans, 1);
      });
    });

    test('three failures end the job, with Python\'s text', () {
      fakeAsync((async) {
        final host = _Host();
        final bridge = _Bridge();
        final q = DownloadQueue(host, bridge: bridge);
        final details = <String>[];
        q.addListener(() {
          final j = q.currentJob;
          if (j != null && j.status == 'Retrying') details.add(j.detail);
        });
        host.onDownload = (_, _, _) async => throw const DownloadError(
          'FileNotFoundError',
          'Track is no longer queued on the Mac',
        );
        q.enqueueMany([_transfer('t1')]);
        async.elapse(const Duration(seconds: 20));
        expect(host.downloads, 3);
        expect(details.toSet(), {
          'Track is no longer queued on the Mac. Retrying in 5s…',
          'Track is no longer queued on the Mac. Retrying in 10s…',
        });
        final job = q.history.single;
        expect(job.state, JobState.failed);
        expect(
          job.detail,
          'Failed after 3 attempts: Track is no longer queued on the Mac',
        );
        expect(host.reports, [('t1', false)]);
        expect(host.scans, 0);
        // Mac transfers are re-offered by the manager, not retried here.
        expect(bridge.finished.single, ('1 failed.', null));
      });
    });

    test('a failed provider request waits for an explicit retry', () {
      fakeAsync((async) {
        final host = _Host();
        final q = DownloadQueue(host, bridge: _Bridge());
        host.onDownload = (_, _, _) async => throw StateError('offline');
        q.enqueue(_item(1));
        async.elapse(const Duration(seconds: 2));
        async.elapse(const Duration(seconds: 20));
        final job = q.history.single;
        expect(job.state, JobState.failed);
        expect(job.detail, contains('offline'));
        expect(host.downloads, 1);
      });
    });

    test('progress is throttled to four updates a second', () {
      fakeAsync((async) {
        final host = _Host();
        final q = DownloadQueue(host, bridge: _Bridge(), clock: _Clock(async));
        final seen = <double>[];
        host.onDownload = (job, progress, _) async {
          for (var i = 1; i <= 10; i++) {
            progress('transferring', i, '');
          }
          progress('finished', 100, 'Transfer complete.');
          return ['/music/x.flac'];
        };
        q.addListener(() {
          final j = q.currentJob;
          if (j != null && j.status == 'Transferring') seen.add(j.percent);
        });
        q.enqueue(_item(1));
        async.elapse(const Duration(seconds: 1));
        expect(seen, [1.0]);
      });
    });
  });
}
