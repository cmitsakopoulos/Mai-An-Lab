// 5.2 F3: the choice is visible. A Get goes where Settings says while that
// device can still download from the source, else to this phone, and every
// device is named, never "Server" or "Computer".
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show DeviceRecord, DeviceRole;
import 'package:mai_an_core/download_jobs.dart'
    show DownloadJob, DownloadJobPhase;
import 'package:mai_an_core/search_result.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/downloads/download_dock.dart';
import 'package:mai_an_lab/downloads/household_downloads.dart';
import 'package:mai_an_lab/downloads/download_queue.dart'
    show DownloadQueue, DownloadHost;
import 'package:mai_an_lab/sync/sync_manager.dart';

import 'package:mai_an_lab/ui/tokens.dart';

import 'sync_fakes.dart';

class _Downloads extends Fake implements DownloadHost {}

class _RemoteJob extends Fake implements DownloadJob {
  _RemoteJob(this.phase);
  @override
  final DownloadJobPhase phase;
}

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
  @override
  Future<Map<String, Object?>?> storedFeatures(String path) async => null;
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
        can: {'download:qobuz', 'download:deezer'},
      ),
      // A server never downloads (D13): it says so by having no download:.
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
        can: {'download:qobuz'},
      ),
    ];
    h = HouseholdDownloads(sync, () => null, null);
    addTearDown(sync.dispose);
  });

  test('"On:" lists this phone and the Companions that can download', () {
    expect([for (final d in h.devices) d.name], ['This phone', 'Studio Mac']);
    expect(h.devices.last.sources, {'qobuz', 'deezer'});
  });

  test('A handover waits in the queue until the computer starts', () {
    h.jobs = [
      _RemoteJob(DownloadJobPhase.waitingForHandover),
      _RemoteJob(DownloadJobPhase.queued),
      _RemoteJob(DownloadJobPhase.transferring),
      _RemoteJob(DownloadJobPhase.pausedInUse),
    ];
    final summary = DownloadSummary.of(
      DownloadQueue(_Downloads())..household = h,
    );
    expect(summary.active, 3);
    expect(summary.label, '1 downloading · 2 queued · 1 paused');
  });

  test('the default goes to its device while it can download the source', () {
    h.defaults = {'qobuz': 'mac', 'soulseek': 'mac'};
    expect(h.targetFor('qobuz'), 'mac');
    expect(h.name(h.targetFor('qobuz')), 'Studio Mac');
    // The Mac has no Soulseek engine: the phone downloads, and says so.
    expect(h.targetFor('soulseek'), '');
    expect(h.name(h.targetFor('soulseek')), 'This phone');
  });

  test('a default naming the server falls back to this phone', () {
    h.defaults = {'deezer': 'nas'};
    expect(h.targetFor('deezer'), '');
    expect(h.name(h.targetFor('deezer')), 'This phone');
  });

  test('jobs on a device that can no longer download keep its name', () {
    expect(h.name('nas'), 'Attic NAS');
    expect(h.name('gone'), 'Computer');
  });

  testWidgets('a waiting job only offers local takeover on a capable phone', (
    tester,
  ) async {
    final tmp = Directory.systemTemp.createTempSync('maian_takeover_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    late LibraryRepository repo;
    await tester.runAsync(() async {
      repo = await LibraryRepository.open(
        '${tmp.path}/library.db',
        writable: true,
      );
      await repo.delegateDownload('mac', 'qobuz', const [
        SearchResult(source: 'qobuz', kind: SearchKind.album, id: 'fixture'),
      ], 'cd');
    });
    addTearDown(repo.close);
    for (final allowed in [false, true]) {
      final household = HouseholdDownloads(
        sync,
        () => repo,
        null,
        localProviders: allowed,
      );
      await tester.runAsync(household.refresh);
      household.self = household.jobs.single.requestedBy;
      final queue = DownloadQueue(_Downloads())..household = household;
      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(),
          home: Scaffold(
            body: RemoteDownloadJobRow(queue, household.jobs.single),
          ),
        ),
      );
      expect(
        find.text('Download on this phone instead'),
        allowed ? findsOneWidget : findsNothing,
      );
      expect(
        find.textContaining('protected computer'),
        allowed ? findsNothing : findsOneWidget,
      );
    }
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
    final uid = await repo.delegateDownload('mac', 'qobuz', const [
      SearchResult(source: 'qobuz', kind: SearchKind.album, id: 'a-42'),
    ], 'cd');
    await h.refresh();
    final job = h.jobs.single;
    expect(job.uid, uid);
    expect(h.waiting(job), isTrue);
    expect(h.line(job), 'Waiting for Studio Mac to come online');

    final phone = HouseholdDownloads(
      sync,
      () => repo,
      null,
      localProviders: false,
    );
    await phone.refresh();
    final queue = DownloadQueue(_Downloads())..household = phone;
    expect(DownloadSummary.of(queue).label, '1 queued');
    for (final source in ['qobuz', 'deezer']) {
      expect(queue.localDownloadBlock(source), contains('protected computer'));
    }
    expect(phone.devices.first.sources, isEmpty);
    expect(phone.devices.last.sources, {'qobuz', 'deezer'});
    await expectLater(queue.runAddressedHere(uid), throwsStateError);
    await h.refresh();
    expect(h.waiting(h.jobs.single), isTrue);
    expect(h.jobs.single.cancelRequested, isFalse);
    expect(queue.pending, isEmpty);

    expect(await h.cancelWaiting(uid), isTrue);
    final stopped = h.jobs.single;
    expect(h.waiting(stopped), isFalse);
    expect(h.line(stopped), 'Stop requested on Studio Mac');
    // Never twice: a second move finds nothing left to stop.
    expect(await h.cancelWaiting(uid), isFalse);
  });
}
