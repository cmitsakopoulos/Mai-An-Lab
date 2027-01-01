// 5.2 F3: the choice is visible. A Get goes where Settings says while that
// device can still download from the source, else to this phone, and every
// device is named, never "Server" or "Computer".
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show Catalogue, DeviceRecord, DeviceRole, SyncEngine;
import 'package:mai_an_core/download_jobs.dart' as remote;
import 'package:mai_an_core/search_result.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/downloads/download_dock.dart';
import 'package:mai_an_lab/downloads/download_queue.dart';
import 'package:mai_an_lab/downloads/household_downloads.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:sqlite3/sqlite3.dart';

import 'sync_fakes.dart';

class _Host implements SyncHost {
  final prefs = <String, Object?>{};
  final q = FakeTransferQueue();
  late CompanionSyncManager manager;

  @override
  Object? pref(String key) => prefs[key];
  @override
  Future<void> savePref(String key, Object? value) async => prefs[key] = value;
  @override
  bool inBackground = false;
  @override
  void snack(String text, {SyncIcon? icon, bool red = false}) {}
  @override
  void showPinPrompt(PinPrompt prompt) {}
  @override
  void dismissPinPrompt(PinPrompt prompt) => manager.pinPromptClosed(prompt);
  @override
  void showTransferPrompt(TransferPrompt prompt) {}
  @override
  void dismissTransferPrompt(TransferPrompt prompt) =>
      manager.transferPromptClosed(prompt);
  @override
  TransferQueue? get queue => q;
}

void main() {
  late CompanionSyncManager sync;
  late HouseholdDownloads h;

  setUp(() {
    final host = _Host();
    sync = host.manager = CompanionSyncManager(
      host,
      listenerFactory: (f) => FakeListener(f, []),
      deviceName: () async => 'Pixel 8',
    );
    sync.household = const [
      DeviceRecord(
        uid: 'mac',
        name: 'Studio Mac',
        kind: 'computer',
        role: DeviceRole.companion,
        can: {'download:soulseek'},
      ),
      // A server without a Soulseek engine: it has no download:.
      DeviceRecord(
        uid: 'nas',
        name: 'Attic NAS',
        kind: 'computer',
        role: DeviceRole.server,
      ),
      DeviceRecord(
        uid: 'pixel-2',
        name: 'Other Pixel',
        kind: 'phone',
        role: DeviceRole.phone,
        can: {'download:soulseek'},
      ),
    ];
    h = HouseholdDownloads(sync, () => null, null);
    addTearDown(sync.dispose);
  });

  test('"On:" lists this phone and the Companions that can download', () {
    expect([for (final d in h.devices) d.name], ['This phone', 'Studio Mac']);
    expect(h.devices.last.sources, {'soulseek'});
  });

  test('the default goes to its device while it can download the source', () {
    h.defaults = {'soulseek': 'mac'};
    expect(h.targetFor('soulseek'), 'mac');
    expect(h.name(h.targetFor('soulseek')), 'Studio Mac');
    // A Mac without a Soulseek engine: the phone downloads, and says so.
    sync.household = const [
      DeviceRecord(
        uid: 'mac',
        name: 'Studio Mac',
        kind: 'computer',
        role: DeviceRole.companion,
      ),
    ];
    expect(h.targetFor('soulseek'), '');
    expect(h.name(h.targetFor('soulseek')), 'This phone');
  });

  test('a server that can download is offered like any computer', () {
    sync.household = const [
      DeviceRecord(
        uid: 'nas',
        name: 'Attic NAS',
        kind: 'computer',
        role: DeviceRole.server,
        can: {'download:soulseek'},
      ),
    ];
    h.defaults = {'soulseek': 'nas'};
    expect([for (final d in h.devices) d.name], ['This phone', 'Attic NAS']);
    expect(h.targetFor('soulseek'), 'nas');
  });

  test('a default naming a computer that cannot falls back to this phone', () {
    h.defaults = {'soulseek': 'nas'};
    expect(h.targetFor('soulseek'), '');
    expect(h.name(h.targetFor('soulseek')), 'This phone');
  });

  test('jobs on a device that can no longer download keep its name', () {
    expect(h.name('nas'), 'Attic NAS');
    expect(h.name('gone'), 'Computer');
  });

  test('a job for a computer that is away waits, says so, and can come '
      'back to this phone (5.2 gap 1)', () async {
    final tmp = Directory.systemTemp.createTempSync('maian_wait_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final repo = await LibraryRepository.open(
      '${tmp.path}/library.db',
      writable: true,
    );
    addTearDown(repo.close);
    h = HouseholdDownloads(sync, () => repo, null);
    final uid = await repo.delegateDownload('mac', 'soulseek', const [
      SearchResult(
        source: 'soulseek',
        kind: SearchKind.track,
        id: r'ann|Music\01 Song.flac',
        filename: r'Music\01 Song.flac',
        peer: PeerOffer(username: 'ann'),
        size: 500,
      ),
    ], 'cd');
    await h.refresh();
    final job = h.jobs.single;
    expect(job.uid, uid);
    expect(h.waiting(job), isTrue);
    expect(h.line(job), 'Waiting for Studio Mac to come online');

    expect(await h.cancelWaiting(uid), isTrue);
    final stopped = h.jobs.single;
    expect(h.waiting(stopped), isFalse);
    expect(h.line(stopped), 'Stop requested on Studio Mac');
    // Never twice: a second move finds nothing left to stop.
    expect(await h.cancelWaiting(uid), isFalse);
  });

  testWidgets('a song coming to a computer shows how far it is', (t) async {
    final host = Catalogue(sqlite3.openInMemory());
    addTearDown(host.db.close);
    SyncEngine.attach(host, deviceUid: 'mac');
    final jobs = remote.DownloadJobs(host);
    final uid = jobs
        .enqueue(
          targetDevice: 'mac',
          source: 'soulseek',
          tier: 'cd',
          items: const [
            SearchResult(
              source: 'soulseek',
              kind: SearchKind.track,
              id: 'ann|Song.flac',
              title: 'Song',
              filename: 'Song.flac',
              peer: PeerOffer(username: 'ann'),
              size: 500,
            ),
          ],
        )
        .uid;
    jobs.tryStart(uid);
    final queue = DownloadQueue(_NoHost())..household = h;
    Future<void> show() => t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(body: RemoteDownloadJobRow(queue, jobs.get(uid)!)),
      ),
    );
    double? bar() => t
        .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
        .value;

    await show();
    expect(find.text('Starting on Studio Mac'), findsOneWidget);
    expect(bar(), isNull);

    jobs.reportProgress(
      uid,
      remote.DownloadJobProgress(
        phase: remote.DownloadJobPhase.transferring,
        items: const [
          remote.DownloadItemProgress(
            state: remote.DownloadItemState.transferring,
            bytesReceived: 215,
            bytesTotal: 500,
          ),
        ],
      ),
    );
    await show();
    expect(find.text('Studio Mac is downloading · 43%'), findsOneWidget);
    expect(bar(), closeTo(0.43, 0.001));
  });
}

class _NoHost implements DownloadHost {
  @override
  dynamic noSuchMethod(Invocation i) => null;
}
