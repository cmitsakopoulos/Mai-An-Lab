import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/download_history.dart';
import 'package:mai_an_core/download_jobs.dart';
import 'package:mai_an_core/search_result.dart';

import '../core/progress_notify.dart';
import '../data/library_repository.dart';
import '../soulseek/soulseek_session.dart';
import '../sync/rpc.dart';
import '../sync/sync_manager.dart';
import 'download_destinations.dart';
import 'download_history.dart';

/// The requested batch must have been filed in full on the target.
extension DownloadReceipt on DownloadJob {
  bool get saved =>
      !cancelRequested &&
      phase == DownloadJobPhase.done &&
      items.isNotEmpty &&
      progress.items.length == items.length &&
      progress.items.every(
        (item) =>
            item.state == DownloadItemState.done &&
            (item.bytesTotal == null || item.bytesTotal == item.bytesReceived),
      );
}

/// The catalogue is authoritative even while the submitting phone is away.
/// The live link only speeds up delivery of the same durable changes.
class HouseholdDownloads extends ChangeNotifier {
  HouseholdDownloads(this.sync, this.repository, this.session) {
    session?.beforeLogin = takeLogin;
  }

  final CompanionSyncManager sync;
  final LibraryRepository? Function() repository;
  final SoulseekSession? session;
  final _cards = <String, ProgressNotifier>{};
  Map<String, String> defaults = {};
  List<DownloadJob> jobs = [];
  List<DownloadRecord> history = [];
  DownloadHistoryStore? _legacy;
  bool _submitting = false;
  int _revision = 0;
  String? self;

  String get current {
    final uid = sync.currentComputer?.uid ?? '';
    return uid.isNotEmpty ? uid : '${sync.discoveredServer?['uid'] ?? ''}';
  }

  List<DownloadDestination> get devices => [
    DownloadDestination(
      uid: '',
      name: 'This phone',
      kind: 'phone',
      reachable: true,
      sources: {if (session != null) 'soulseek'},
    ),
    for (final d in sync.household)
      if (d.uid != self &&
          d.kind != 'phone' &&
          d.can.any((c) => c.startsWith('download:')))
        DownloadDestination(
          uid: d.uid,
          name: d.name,
          kind: d.kind,
          sources: {
            for (final source in downloadSources)
              if (d.can.contains(DownloadDestination.sourceCapability(source)))
                source,
          },
          reachable:
              (sync.isConnected && current == d.uid) ||
              sync.known.all.any(
                (k) =>
                    k.uid == d.uid &&
                    (k.host.isNotEmpty || k.p2pMac.isNotEmpty),
              ),
        ),
  ];

  /// A device by its name, never "Server" or "Computer" when the household
  /// knows it (5.2 F3).
  String name(String uid) =>
      devices.where((d) => d.uid == uid).firstOrNull?.name ??
      sync.household.where((d) => d.uid == uid).firstOrNull?.name ??
      'Computer';

  /// Where a Get on [source] goes: the Settings default while that device can
  /// still download from it, else this phone (5.2 F3). A default naming a
  /// server, or a Companion that lost the source, never hides the phone.
  String targetFor(String source) {
    final uid = defaults[source] ?? '';
    return devices.any((d) => d.uid == uid && d.sources.contains(source))
        ? uid
        : '';
  }

  late final destinations = DownloadDestinations(
    targets: () async => devices,
    defaults: () async => await repository()?.downloadDefaults() ?? defaults,
    enqueue: _submit,
  );

  Future<void> _sync() async {
    final c = sync.client;
    if (c != null && sync.isConnected) await sync.librarySync?.run(c);
  }

  Future<void> setDefault(String source, String uid) async {
    final repo = repository();
    if (repo == null) return;
    await repo.setDownloadDefault(source, uid);
    await refresh();
    unawaited(_sync());
  }

  Future<String> _submit({
    required String target,
    required String source,
    required List<SearchResult> items,
    required String tier,
  }) async {
    final repo = repository();
    if (repo == null || _submitting) {
      throw const RpcException(
        RpcException.unavailable,
        'Wait for the library and try again.',
      );
    }
    _submitting = true;
    try {
      if (!sync.isConnected || current != target) {
        final known = sync.known.all.where((k) => k.uid == target).firstOrNull;
        if (known != null) await sync.useComputer(known);
      }
      if (!sync.isConnected || current != target) {
        throw StateError('${name(target)} is offline.');
      }
      if (source == 'soulseek') {
        if (session == null || !session!.config().enabled) {
          throw StateError('Turn on Soulseek first.');
        }
        final health = await session!.platform.notificationHealth();
        if (!health.enabled ||
            !health.alertsChannelOk ||
            !health.statusChannelOk) {
          throw StateError(
            'Turn on Soulseek notifications before handing over.',
          );
        }
        if ((await repo.addressedDownloads()).any(
          (j) => j.source == 'soulseek' && !j.phase.terminal,
        )) {
          throw StateError('Finish or stop the other Soulseek job first.');
        }
      }
      // The login is the household's (5.2 F11): make sure this phone's is
      // in, and that the computer holds the key to open it. The job waits
      // there for it otherwise and says so.
      final logins = sync.householdLogins;
      final c = sync.client;
      if (logins != null) {
        await logins.reconcile();
        if (c != null) {
          try {
            await logins.meet(c);
          } catch (_) {}
        }
      }
      Future<String> submit() =>
          repo.delegateDownload(target, source, items, tier);
      final uid = source == 'soulseek'
          ? await session!.handOver(submit)
          : await submit();
      // Once durable, never suggest fallback merely because the link broke.
      unawaited(refresh());
      unawaited(_sync());
      return uid;
    } catch (e) {
      throw RpcException(
        RpcException.unavailable,
        e is StateError ? e.message : 'Cannot reach ${name(target)}.',
        details: {'action': 'downloadOnThisPhone', 'on': target},
      );
    } finally {
      _submitting = false;
    }
  }

  /// Asks the target to drop a job it hasn't started; false when it can't.
  Future<bool> cancelWaiting(String uid) async {
    final ok = await repository()?.stopAddressed(uid) ?? false;
    await refresh();
    unawaited(_sync());
    return ok;
  }

  Future<void> stop(String uid) async {
    await repository()?.stopAddressed(uid);
    await refresh();
    await _sync();
  }

  Future<String> tryOtherPeer(String uid) async {
    final job = jobs.where((job) => job.uid == uid).firstOrNull;
    final items = job?.otherPeerFiles() ?? const <SearchResult>[];
    if (job == null || job.requestedBy != self || items.isEmpty) {
      throw const RpcException(
        RpcException.notFound,
        'No other source for this file. Search again to find more people.',
      );
    }
    return destinations.submit(
      uid: job.targetDevice,
      source: 'soulseek',
      items: items,
      tier: job.tier,
    );
  }

  Future<void> takeLogin() async {
    final repo = repository();
    if (repo == null) return;
    final me = await sync.librarySync?.deviceUid();
    final active = (await repo.addressedDownloads())
        .where(
          (j) =>
              j.source == 'soulseek' &&
              j.requestedBy == me &&
              !j.phase.terminal,
        )
        .toList();
    if (active.isEmpty) return;
    for (final job in active) {
      await repo.requestHandover(job.uid, pause: true);
    }
    for (var i = 0; i < 12; i++) {
      if (!sync.isConnected) break;
      await _sync().timeout(const Duration(seconds: 5), onTimeout: () {});
      final remote = await repo.addressedDownloads();
      if (active.every(
        (j) => remote.any(
          (r) =>
              r.uid == j.uid &&
              (r.phase.terminal || r.phase == DownloadJobPhase.pausedInUse),
        ),
      )) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 600));
    }
    throw SoulseekBlockedException(
      SoulseekBlock.loginFailed,
      'Waiting for the download device to log out. Reconnect and try again.',
    );
  }

  Future<void> resume(DownloadJob job) async {
    await session?.handOver(() async {
      await repository()?.requestHandover(job.uid, pause: false);
      await _sync();
    });
  }

  /// A job sitting in the catalogue for a computer this phone can't see
  /// right now, asleep or off (5.2 gap 1). It waits, never expires on its
  /// own; the row says so and offers Stop and "Download on this phone
  /// instead".
  bool waiting(DownloadJob j) =>
      j.phase == DownloadJobPhase.queued &&
      !j.cancelRequested &&
      !(sync.isConnected && current == j.targetDevice);

  String line(DownloadJob j) {
    final host = name(j.targetDevice);
    if (j.cancelRequested && !j.phase.terminal) {
      return 'Stop requested on $host';
    }
    return switch (j.phase) {
      DownloadJobPhase.queued =>
        waiting(j) ? 'Waiting for $host to come online' : 'Queued on $host',
      DownloadJobPhase.waitingForHandover => 'Waiting for Soulseek on $host',
      DownloadJobPhase.transferring when j.fraction == null =>
        'Starting on $host',
      DownloadJobPhase.transferring => '$host is downloading · ${j.howFar}',
      DownloadJobPhase.pausedInUse =>
        'Soulseek is in use on your phone. Paused on $host.',
      DownloadJobPhase.cancelled => 'Stopped on $host',
      DownloadJobPhase.done when j.saved => 'Saved on $host',
      DownloadJobPhase.done => 'Download ended on $host',
      DownloadJobPhase.failed =>
        j.progress.message ?? 'Download failed on $host',
    };
  }

  Future<void> refresh() async {
    final repo = repository();
    if (repo == null) return;
    final revision = ++_revision;
    final me = await sync.librarySync?.deviceUid();
    final prefs = await repo.downloadDefaults();
    final latest = await repo.addressedDownloads();
    final records = DownloadHistoryStore.merge(
      await repo.downloadHistory(),
      await _legacy?.localRecords() ?? const [],
    );
    // Preserve file order for ties (the old timestamps had minute precision).
    mergeSort(records, compare: (a, b) => b.sortTime.compareTo(a.sortTime));
    if (revision != _revision || repository() != repo) return;
    self = me;
    defaults = prefs;
    history = records.take(DownloadHistory.maxRecords).toList();
    jobs = [
      ...latest.where((j) => !j.phase.terminal),
      ...latest.where((j) => j.phase.terminal).take(30),
    ];
    for (final job in latest.where((j) => j.requestedBy == me)) {
      if (job.phase.terminal) {
        _cards.remove(job.uid)?.finish(line(job), null, null, !job.saved);
        continue;
      }
      final card = _cards.putIfAbsent(
        job.uid,
        () => ProgressNotifier(
          'household-${job.uid}',
          '${job.source} · ${name(job.targetDevice)}',
          onCancel: () => unawaited(stop(job.uid)),
        ),
      );
      if (job.phase == DownloadJobPhase.transferring && !job.cancelRequested) {
        if (job.percent case final percent?) {
          card.update(percent, 100, line(job));
          continue;
        }
      }
      card.stage(line(job));
    }
    notifyListeners();
  }

  /// Writes one household download history record and syncs it.
  Future<void> recordHistory(DownloadRecord record) async {
    final repo = repository();
    if (repo == null || DownloadHistory.isPrivate(record.id)) return;
    await repo.recordDownloadHistory(record);
    await refresh();
    unawaited(_sync());
  }

  /// [DownloadRecord.kind] of songs that came from the household's own
  /// devices.
  static const fromDevices = 'songs';
  DownloadRecord? _came;

  /// [songs] came to this phone from the household's other devices. They are
  /// one line, not one each: the history is short, and shared by every device.
  /// A batch that goes on within the hour stays on its line.
  Future<void> recordCame(int songs) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final before = switch (_came) {
      final r? when now - r.sortTime < 3600000 => r,
      _ => null,
    };
    final all = songs + (before?.trackCount ?? 0);
    final record = _came = DownloadRecord(
      id: before?.id ?? 'came_$now',
      title: all == 1 ? '1 song' : '$all songs',
      artist: '',
      kind: fromDevices,
      source: 'companion',
      deviceUid: self ?? '',
      deviceName: 'This phone',
      startedAt: before?.startedAt ?? now,
      finishedAt: now,
      outcome: DownloadOutcome.done,
      trackCount: all,
    );
    await recordHistory(record);
  }

  /// Local records never generate sync cells, even deletion tombstones.
  Future<void> removeHistory(String id) async {
    if (DownloadHistoryStore.isLocal(id)) {
      await _legacy?.removeLocal(id: id);
      return refresh();
    }
    final repo = repository();
    if (repo == null) return;
    await repo.removeDownloadHistory(id);
    await refresh();
    unawaited(_sync());
  }

  /// Clears all history records for the entire household.
  Future<void> clearHistory() async {
    final repo = repository();
    if (repo == null) return;
    await _legacy?.removeLocal();
    await repo.clearDownloadHistory();
    await refresh();
    unawaited(_sync());
  }

  /// Attach the original store before the first await. Startup also refreshes
  /// independently, and the repository may only become available later.
  /// Reading the legacy file in place keeps it usable by older versions.
  Future<void> importLegacyHistory(String dataDir) async {
    if (_legacy?.dataDir != dataDir) _legacy = DownloadHistoryStore(dataDir);
    await refresh();
  }
}
