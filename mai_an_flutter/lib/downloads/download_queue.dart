import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/download_history.dart';
import 'package:mai_an_core/download_jobs.dart' as addressed;
import 'package:mai_an_core/download_workflow.dart';
import 'package:mai_an_core/formats.dart';

import '../core/finite_job.dart';
import '../core/progress_notify.dart';
import '../soulseek/soulseek_session.dart';
import '../soulseek/soulseek_models.dart';
import 'household_downloads.dart';
import '../sync/sync_manager.dart' show TransferQueue;
import 'catalogue_journal.dart';
import 'file_names.dart';

/// queue_controller.py: the download queue (despite the Flet name, not the
/// play queue). Owns the jobs and their lifecycle and knows nothing about
/// any screen: the dock is one listener among any.
///
/// Until the source clients exist (decision A) the only jobs are the Mac's
/// transfers (`companion`); anything else fails with Python's "Could not
/// parse" message.

enum JobState {
  queued,
  downloading,
  done,
  failed,
  cancelled;

  bool get terminal => this == done || this == failed || this == cancelled;
}

/// How many finished jobs the dock keeps showing. Bounded: this list lives
/// for the whole session.
const historyLimit = 30;

/// One download, as the dock renders it. Mutable, like Python's job dict.
class DownloadJob {
  DownloadJob._({
    required this.id,
    required this.url,
    required this.metadata,
    required this.source,
    required this.mediaType,
    required this.title,
    required this.artist,
    required this.image,
    required this.qualityLabel,
    required this.tier,
  });

  final String id;
  final String url;
  final Map<String, Object?> metadata;
  final String source;
  final String mediaType;
  final String title;
  final String artist;
  final String image;
  final String qualityLabel;
  final String tier;
  bool userInitiated = true;
  CatalogueReceipt? receipt;
  JobState state = JobState.queued;
  double percent = 0;
  String status = 'Queued';
  String detail = '';

  /// The Mac transfer this job downloads, if any.
  String? get transferId {
    final t = metadata['companion_transfer_id'];
    return (t == null || t == '') ? null : '$t';
  }

  DownloadJob _copy(String id) => DownloadJob._(
    id: id,
    url: url,
    metadata: metadata,
    source: source,
    mediaType: mediaType,
    title: title,
    artist: artist,
    image: image,
    qualityLabel: qualityLabel,
    tier: tier,
  )..receipt = receipt;
}

/// What the queue needs from the app.
abstract class DownloadHost {
  void snack(String text);

  /// `pick_download_dir(target_folder or default, library_folder)`.
  Future<String> downloadDir();

  /// Download [job] into [dir]; Python's `streamrip_api.download`.
  Future<List<String>> download(
    DownloadJob job,
    String dir, {
    required DownloadProgress progress,
    required bool Function() isCancelled,
  });

  /// Store features that came with the job; null when there is no writable
  /// library.
  Future<void> Function(String path, Map<String, Object?> dsp)?
  get persistFeatures;

  /// `play_success_notification`.
  void downloadSucceeded();

  /// A quiet library scan (library.py `start_scan(quiet=True)`).
  void quietScan();

  /// The sync manager's `on_transfer_finished`.
  void transferFinished(String transferId, {required bool ok});
}

String _pyStr(Object? v) =>
    (v == null || v == '' || v == false || v == 0) ? '' : '$v';

class DownloadQueue implements Listenable, TransferQueue {
  DownloadQueue(
    this.host, {
    NotificationBridge? bridge,
    Stopwatch? clock,
    this.retryDelay = defaultDownloadRetryDelay,
    this.journal,
  }) : _bridge = bridge,
       _clock = clock ?? (Stopwatch()..start());

  final DownloadHost host;
  final CatalogueJournal? journal;
  bool _restoredCatalogue = false;
  final NotificationBridge? _bridge;
  final Stopwatch _clock;

  /// `5 * 2 ** attempt` seconds before retry [attempt] + 1.
  final Duration Function(int attempt) retryDelay;

  final _pending = <DownloadJob>[];
  final _history = <DownloadJob>[];
  DownloadJob? currentJob;
  bool isProcessing = false;
  bool _cancel = false;
  int _ids = 0;
  final _listeners = <VoidCallback>[];
  bool _scanNeeded = false;

  /// The running batch's notification (which also keeps the native task
  /// service, and the download, alive with the screen off).
  ProgressNotifier? _notifier;
  FiniteJob? _catalogueTask;
  int _finishedCatalogueJobs = 0;
  bool _catalogueSucceeded = true;

  bool _localCatalogue(DownloadJob job) =>
      job.userInitiated && job.receipt != null;

  Future<void> _endCatalogue() async {
    final task = _catalogueTask;
    _catalogueTask = null;
    await task?.end(success: _catalogueSucceeded);
    _finishedCatalogueJobs = 0;
    _catalogueSucceeded = true;
  }

  final _batchCounts = {
    JobState.done: 0,
    JobState.failed: 0,
    JobState.cancelled: 0,
  };

  /// The failed jobs of the current or last batch: the summary card's Retry
  /// covers exactly the failures it reports.
  final _batchFailedIds = <String>[];

  /// Tests hold the worker to inspect queued jobs (Python replaces
  /// `_ensure_worker`).
  @visibleForTesting
  bool holdWorker = false;

  Future<void>? _worker;

  /// The running worker (tests await it).
  @visibleForTesting
  Future<void>? get worker => _worker;

  // ── observation ───────────────────────────────────────────────────────────

  @override
  void addListener(VoidCallback listener) {
    if (!_listeners.contains(listener)) _listeners.add(listener);
  }

  @override
  void removeListener(VoidCallback listener) => _listeners.remove(listener);

  void _notify() {
    _observeDownloads();
    for (final fn in List.of(_listeners)) {
      try {
        fn();
      } catch (e) {
        debugPrint('queue listener failed: $e');
      }
    }
  }

  // ── introspection ─────────────────────────────────────────────────────────

  /// Jobs still waiting.
  List<DownloadJob> get pending => List.unmodifiable(_pending);

  @visibleForTesting
  List<DownloadJob> get history => List.unmodifiable(_history);

  /// Everything the dock renders: active first, then waiting, then the
  /// newest finished.
  List<DownloadJob> get jobs => [
    ?currentJob,
    ..._pending,
    ..._history.reversed,
  ];

  /// Jobs that have not reached a terminal state.
  int get activeCount => _pending.length + (currentJob != null ? 1 : 0);

  HouseholdDownloads? _household;
  HouseholdDownloads? get household => _household;
  set household(HouseholdDownloads value) {
    _household?.removeListener(_notify);
    _household = value..addListener(_notify);
    _notify();
  }

  Future<int> runAddressedHere(String uid) async {
    final household = _household;
    final job = household?.jobs.where((job) => job.uid == uid).firstOrNull;
    final waiting = job != null && household!.waiting(job);
    if (job == null ||
        job.requestedBy != household?.self ||
        (job.phase != addressed.DownloadJobPhase.failed && !waiting) ||
        job.source == 'library') {
      throw StateError('That download cannot be moved to this phone.');
    }
    // Waiting for a computer that's away (5.2 gap 1): stop its copy first,
    // so it doesn't download the same files when it wakes.
    if (waiting && !await household.cancelWaiting(uid)) {
      throw StateError(
        '${household.name(job.targetDevice)} already started it.',
      );
    }
    var queued = 0;
    for (final (i, item) in job.items.indexed) {
      if (job.progress.items[i].state == addressed.DownloadItemState.done) {
        continue;
      }
      if (!item.isSoulseek) {
        enqueue(item.toMap(), qualityTier: job.tier);
        queued++;
        continue;
      }
      final session = _soulseek;
      if (session == null) throw StateError('Soulseek is unavailable.');
      final added = await session.download(
        item.peer!.username,
        SoulseekFile(
          filename: item.filename,
          size: item.size,
          bitRate: item.quality.bitRate,
          bitDepth: item.quality.bitDepth,
          sampleRate: item.quality.sampleRate,
          isVbr: item.quality.vbr,
        ),
        requestedTier: FormatProfile.tryParseTier(job.tier),
      );
      if (added) queued++;
    }
    return queued;
  }

  SoulseekSession? _soulseek;
  SoulseekSession? get soulseek => _soulseek;
  final _historyPending = <SoulseekTransfer>{};
  set soulseek(SoulseekSession? session) {
    _soulseek?.removeListener(_onSoulseekChanged);
    if (!identical(session, _soulseek)) _historyPending.clear();
    _soulseek = session;
    session?.addListener(_onSoulseekChanged);
    _notify();
  }

  void _onSoulseekChanged() {
    _notify();
    _recordFinishedSoulseek();
  }

  // The same phone and peer objects survive progress updates. Household
  // snapshots are replaced on every refresh, so use their durable job IDs.
  Set<Object> _active = {};
  bool _interrupted = false;
  Object? _completion;

  /// Changes once when all observed jobs in a run succeeded. Mounting the
  /// dock, refreshing history or clearing finished rows cannot replay it.
  Object? get completion => _completion;

  bool _savedPeer(SoulseekTransfer t) =>
      !t.restored &&
      t.state == TransferState.completed &&
      t.localPath?.trim().isNotEmpty == true;

  void _observeDownloads() {
    final peers = soulseek?.transfers ?? const <SoulseekTransfer>[];
    final remote = household?.jobs ?? const <addressed.DownloadJob>[];
    final active = <Object>{
      ?currentJob,
      ..._pending,
      for (final t in peers)
        if (t.state.isActive || t.state.isWaiting) t,
      for (final j in remote)
        if (!j.phase.terminal) (household, j.uid),
    };
    final ended = _active.difference(active);
    _active = active;
    if (active.isNotEmpty) _completion = null;
    if (ended.isEmpty && _completion == null) return;
    final saved = <Object>{
      for (final j in _history)
        if (j.state == JobState.done) j,
      for (final t in peers)
        if (_savedPeer(t)) t,
      for (final j in remote)
        if (j.saved) (household, j.uid),
    };
    if (_completion != null && !saved.contains(_completion)) _completion = null;
    if (ended.isEmpty) return;
    _interrupted |= !saved.containsAll(ended);
    if (active.isEmpty) {
      if (!_interrupted) _completion = ended.first;
      _interrupted = false;
    }
    for (final t in ended.whereType<SoulseekTransfer>()) {
      if (saved.contains(t)) _successFeedback();
    }
  }

  void _successFeedback() {
    try {
      host.downloadSucceeded();
    } catch (e) {
      debugPrint('success notification failed: $e');
    }
  }

  void _recordFinishedSoulseek() {
    final session = _soulseek;
    final hh = _household;
    if (session == null || hh == null) return;
    final byGroup = <String, List<SoulseekTransfer>>{};
    final current = session.transfers.toSet();
    _historyPending.retainAll(current);
    // Only group attempts seen in progress, never old receipts from the
    // same folder. Retrying the same file starts a new attempt.
    _historyPending.addAll(
      current.where(
        (t) => !t.restored && (t.state.isActive || t.state.isWaiting),
      ),
    );
    for (final t in _historyPending) {
      final path = t.file.filename.replaceAll('\\', '/');
      final slash = path.lastIndexOf('/');
      final folder = slash > 0 ? path.substring(0, slash) : path;
      final groupKey = '${t.username}|$folder|${t.queueBatch}';
      (byGroup[groupKey] ??= []).add(t);
    }
    for (final entry in byGroup.entries) {
      final group = entry.value;
      if (!group.every(
        (t) =>
            t.state == TransferState.completed ||
            t.state == TransferState.failed ||
            t.state == TransferState.cancelled,
      )) {
        continue;
      }
      _historyPending.removeAll(group);
      if (group.any((t) => t.restored)) continue;
      final complete = group.every(_savedPeer);
      if (!complete && !group.any((t) => t.state == TransferState.failed)) {
        continue; // cancellations are not history
      }
      final first = group.first;
      final path = first.file.filename.replaceAll('\\', '/');
      final parts = path.split('/').where((s) => s.isNotEmpty).toList();
      final isFolder = group.length > 1;
      final title = isFolder && parts.length >= 2
          ? parts[parts.length - 2]
          : (parts.isNotEmpty ? parts.last : first.file.filename);
      final artist = isFolder && parts.length >= 3
          ? parts[parts.length - 3]
          : (parts.length >= 2 ? parts[parts.length - 2] : first.username);
      final now = DateTime.now().millisecondsSinceEpoch;
      final rec = DownloadRecord(
        id: 'slsk_${now}_${entry.key.hashCode.abs()}',
        title: title,
        artist: artist,
        kind: isFolder ? 'folder' : 'track',
        source: 'soulseek',
        format: first.file.extension.toUpperCase(),
        deviceUid: hh.self ?? '',
        deviceName: 'This phone',
        startedAt: now,
        finishedAt: now,
        outcome: complete ? DownloadOutcome.done : DownloadOutcome.failed,
        reason: complete ? null : 'Some files could not be downloaded.',
        trackCount: group.length,
      );
      unawaited(hh.recordHistory(rec));
    }
  }

  void _recordJobHistory(
    DownloadJob job, {
    required DownloadOutcome outcome,
    int trackCount = 1,
    String? reason,
  }) {
    final hh = _household;
    if (hh == null || job.source == 'companion') return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final cover = '${job.metadata['image'] ?? job.metadata['image_url'] ?? ''}';
    final rec = DownloadRecord(
      id: 'job_${now}_${job.id}',
      title: job.title.isEmpty ? 'Unknown' : job.title,
      artist: job.artist,
      kind: job.mediaType.isEmpty ? 'track' : job.mediaType,
      coverUrl: cover.isEmpty ? null : cover,
      source: job.source,
      tier: job.qualityLabel,
      format: job.qualityLabel,
      deviceUid: hh.self ?? '',
      deviceName: 'This phone',
      startedAt: now,
      finishedAt: now,
      outcome: outcome,
      reason: reason,
      trackCount: trackCount,
      request: {
        'id': job.metadata['id'],
        'source': job.source,
        'media_type': job.mediaType,
        'name': job.title,
        'artist': job.artist,
        'url': job.url,
        if (cover.isNotEmpty) 'image': cover,
      },
    );
    unawaited(hh.recordHistory(rec));
  }

  /// Service queue counters also drive the foreground worker and its
  /// batch notification. Include peer transfers only in the shared UI.
  int get visibleActiveCount => _active.length;

  /// Local filing can outlive the peer socket. Keep Downloads reachable
  /// without extending the network session or showing 100% as a save.
  bool get filingOnly =>
      _active.isNotEmpty &&
      _active.every((job) => job is SoulseekTransfer && job.filing);

  bool get isIdle => activeCount == 0;

  int get unfinishedCount =>
      unfinishedCatalogueCount +
      (soulseek?.isIPhone == true ? soulseek!.pausedCount : 0);

  int get unfinishedCatalogueCount => journal == null
      ? 0
      : _history
            .where((job) => job.receipt != null || job.status == 'Paused')
            .length;

  @visibleForTesting
  bool get cancelRequested => _cancel;

  DownloadJob? find(String id) {
    for (final j in jobs) {
      if (j.id == id) return j;
    }
    return null;
  }

  // ── job construction ──────────────────────────────────────────────────────

  /// `_quality_int`: the old quality number for a tier (kept on the job's
  /// metadata for older readers; no source uses it since 5.3).
  static int? qualityInt(String source, String tier) {
    if (tier == 'mp3') return 1;
    if (tier == 'cd') return 2;
    return null;
  }

  DownloadJob _makeJob(Map<String, Object?> item, String tier) {
    final source = (item['source'] ?? 'companion').toString();
    final mediaType = (item['media_type'] ?? 'track').toString();
    final id = (item['id'] ?? '').toString();
    final url = _pyStr(item['url']).isNotEmpty
        ? '${item['url']}'
        : 'https://www.$source.com/$mediaType/$id';
    final meta = Map<String, Object?>.of(item);
    meta['quality'] = qualityInt(source, tier);
    // Mac transfers carry the Mac's actual encode ("AAC 320"); the tier only
    // says the phone takes the bytes as they are.
    final label = _pyStr(item['quality_label']).isNotEmpty
        ? '${item['quality_label']}'
        : tier.toUpperCase();
    meta['quality_label'] = label;
    String first(List<String> keys, String fallback) {
      for (final k in keys) {
        final v = _pyStr(meta[k]);
        if (v.isNotEmpty) return v;
      }
      return fallback;
    }

    return DownloadJob._(
      id: 'dl${++_ids}',
      url: url,
      metadata: meta,
      source: source,
      mediaType: mediaType,
      title: first(['ui_title', 'name'], 'Unknown'),
      artist: first(['ui_subtitle', 'artist'], ''),
      image: first(['image', 'image_url'], ''),
      qualityLabel: label,
      tier: tier,
    );
  }

  // ── public API ────────────────────────────────────────────────────────────

  DownloadJob enqueue(Map<String, Object?> item, {String qualityTier = 'mp3'}) {
    final job = _makeJob(item, qualityTier);
    _queue(job, qualityTier);
    _ensureWorker();
    _notify();
    return job;
  }

  /// One notification and one worker check for the whole batch, so 40
  /// selected tracks don't schedule 40 UI passes.
  @override
  List<DownloadJob> enqueueMany(
    List<Map<String, Object?>> items, {
    String qualityTier = 'mp3',
    bool userInitiated = true,
  }) {
    final jobs = [for (final i in items) _makeJob(i, qualityTier)];
    for (final job in jobs) {
      job.userInitiated = userInitiated;
      _queue(job, qualityTier);
    }
    if (jobs.isNotEmpty) {
      _ensureWorker();
      _notify();
    }
    return jobs;
  }

  void _queue(DownloadJob job, String tier) {
    // New catalogue receipts were for Qobuz/Deezer only (removed in 5.3).
    _pending.add(job);
  }

  /// Restored requests wait for a tap. Never restart a force-quit transfer,
  /// or reproduce a provider URL / login session from disk.
  void restoreCatalogue() {
    final store = journal;
    if (store == null || _restoredCatalogue) return;
    try {
      final known = {for (final j in jobs) j.receipt?.id};
      for (final row in store.interrupted) {
        final id = row['id'] as int;
        if (known.contains(id)) continue;
        final job =
            _makeJob({
                'source': row['source'],
                'media_type': row['media'],
                'id': row['item'],
                'name': row['title'],
                'artist': row['artist'],
              }, row['tier'] as String)
              ..receipt = (store: store, id: id)
              ..state = JobState.failed
              ..status = 'Unfinished'
              ..detail =
                  'Tap Retry to finish the download. Completed tracks are checked first.';
        _history.add(job);
        _batchFailedIds.add(job.id);
      }
      _restoredCatalogue = true;
      _notify();
    } catch (e) {
      debugPrint('Catalogue recovery unavailable: $e');
    }
  }

  void _forget(DownloadJob job) {
    if (job.receipt case final record?) {
      try {
        record.store.forget(record.id);
        job.receipt = null;
      } catch (e) {
        debugPrint('Could not clear catalogue receipt: $e');
      }
    }
  }

  void _ensureWorker() {
    if (holdWorker || _worker != null) return;
    // Started on the next turn, as asyncio.create_task is.
    _worker = Future(_workerLoop);
  }

  /// Drop one job; cancels it if it is the one in flight.
  bool remove(String id) {
    if (currentJob?.id == id) {
      cancelCurrent();
      return true;
    }
    final i = _pending.indexWhere((j) => j.id == id);
    if (i >= 0) {
      final job = _pending.removeAt(i)
        ..state = JobState.cancelled
        ..status = 'Removed';
      _pushHistory(job);
      _notify();
      return true;
    }
    // Already finished: drop it from the history outright.
    final h = _history.indexWhere((j) => j.id == id);
    if (h >= 0) {
      _forget(_history.removeAt(h));
      _notify();
      return true;
    }
    return false;
  }

  /// Re-queue a finished job.
  DownloadJob? retry(String id, {bool userInitiated = true}) {
    final job = find(id);
    if (job == null || !job.state.terminal) return null;
    _history.removeWhere((j) => j.id == id);
    final fresh = job._copy('dl${++_ids}')..userInitiated = userInitiated;
    _queue(fresh, job.tier);
    _ensureWorker();
    _notify();
    return fresh;
  }

  /// The last batch's failed jobs a Retry can re-queue. Mac transfers are
  /// left out: the sync manager offers those again on its next poll, so
  /// retrying them here as well would download them twice.
  List<DownloadJob> retryableFailures() => [
    for (final j in _history)
      if (_batchFailedIds.contains(j.id) &&
          j.state == JobState.failed &&
          j.transferId == null)
        j,
  ];

  /// The summary notification's Retry.
  int retryFailed() {
    var n = 0;
    for (final j in retryableFailures()) {
      if (retry(j.id) != null) n++;
    }
    return n;
  }

  int clearFinished() {
    final n = _history.length;
    for (final job in _history) {
      _forget(job);
    }
    _history.clear();
    _notify();
    return n;
  }

  /// Cancel everything, the job in flight included.
  int clear() {
    final n = activeCount;
    for (final job in _pending) {
      job
        ..state = JobState.cancelled
        ..status = 'Cancelled';
      _pushHistory(job);
    }
    _pending.clear();
    cancelCurrent();
    _notify();
    host.snack('Queue cleared ($n item${n != 1 ? 's' : ''}).');
    return n;
  }

  void cancelCurrent() {
    _cancel = true;
    if (currentJob?.receipt case final record?) {
      try {
        record.store.cancel(record.id);
      } catch (e) {
        debugPrint('Could not checkpoint catalogue cancellation: $e');
      }
    }
  }

  // ── worker ────────────────────────────────────────────────────────────────

  /// Every terminal job passes through here exactly once.
  @visibleForTesting
  void pushHistory(DownloadJob job) => _pushHistory(job);

  void _pushHistory(DownloadJob job) {
    _reportCompanionResult(job);
    if (job.receipt case final record?) {
      try {
        _scanNeeded |= record.store.hasPublished(record.id);
      } catch (e) {
        debugPrint('Catalogue receipt unavailable: $e');
      }
    }
    if (job.state == JobState.done || job.state == JobState.cancelled) {
      _forget(job);
    }
    _history.add(job);
    // Unfinished catalogue requests keep their Retry button until dismissed.
    final disposable = _history.where((j) => j.receipt == null).toList();
    if (disposable.length > historyLimit) {
      _history.removeWhere(
        disposable.take(disposable.length - historyLimit).toSet().contains,
      );
    }
  }

  /// Tests replace the per-job workflow (Python patches `_workflow`).
  @visibleForTesting
  Future<void> Function(DownloadJob job)? workflowOverride;

  Future<void> _workerLoop() async {
    isProcessing = true;
    final notifier = _notifier = ProgressNotifier(
      'download',
      'Downloads',
      asksPermission: true,
      bridge: _bridge,
    )..setCancelHandler(clear);
    _batchCounts.updateAll((_, _) => 0);
    _batchFailedIds.clear();
    _batchClock = Stopwatch()..start();
    _notify();
    try {
      while (_pending.isNotEmpty) {
        final job = _pending.removeAt(0);
        _cancel = false;
        currentJob = job;
        if (_catalogueTask != null && !_localCatalogue(job)) {
          await _endCatalogue();
        }
        job
          ..state = JobState.downloading
          ..status = 'Starting…';
        _notify();
        _postProgress(job);

        await (workflowOverride ?? _workflow)(job);

        if (_catalogueTask != null) {
          _finishedCatalogueJobs++;
          _catalogueSucceeded &= job.state == JobState.done;
        }
        if (_batchCounts.containsKey(job.state)) {
          _batchCounts[job.state] = _batchCounts[job.state]! + 1;
        }
        if (job.state == JobState.failed) _batchFailedIds.add(job.id);
        _pushHistory(job);
        currentJob = null;
        _notify();

        if (_catalogueTask != null && _pending.isEmpty) await _endCatalogue();
        if (_pending.isNotEmpty && _catalogueTask?.pauseReason == null) {
          // A brief beat between jobs, so a burst doesn't look like one
          // continuous blur of progress.
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
      }
    } finally {
      if (_catalogueTask != null) {
        _catalogueSucceeded = false;
        await _endCatalogue();
      }
      isProcessing = false;
      _worker = null;
      _cancel = false;
      // Also on a crash: an unfinished notifier would keep the native task
      // service (and its wakelock) running.
      final summary = _batchSummary();
      notifier.finish(
        summary,
        retryableFailures().isNotEmpty
            ? ('Retry', 'downloads:retry')
            : _batchCounts[JobState.done]! > 0
            ? ('Open', 'downloads:')
            : null,
      );
      _notifier = null;
      _notify();
      // Re-index once, after the whole queue drains.
      if (_scanNeeded) {
        _scanNeeded = false;
        Timer(const Duration(seconds: 1), host.quietScan);
      }
    }
  }

  /// Change a job and tell the observers. Status prose never names the
  /// backend: the source is a badge.
  @visibleForTesting
  void set(
    DownloadJob job, {
    String? status,
    double? percent,
    String? detail,
    JobState? state,
  }) {
    if (status != null) job.status = status;
    if (percent != null) job.percent = percent;
    if (detail != null) job.detail = detail;
    if (state != null) job.state = state;
    _notify();
    _postProgress(job);
  }

  /// The batch bar: finished jobs count 100 each, the running one its
  /// percent. The total grows when more is queued mid-batch.
  void _postProgress(DownloadJob job) {
    final notifier = _notifier;
    if (notifier == null || !identical(job, currentJob)) return;
    final finished = _batchCounts.values.fold(0, (a, b) => a + b);
    final total = finished + activeCount;
    final pct = job.percent.clamp(0.0, 100.0);
    var head = job.title.isEmpty ? 'Unknown' : job.title;
    if (job.artist.isNotEmpty) head += ' — ${job.artist}';
    final count = total > 1 ? '${finished + 1} of $total' : '';
    final text = [
      count,
      job.status,
      if (job.detail.isNotEmpty) job.detail,
    ].where((p) => p.isNotEmpty).join(' · ');
    if (_catalogueTask case final task?) {
      final count =
          _finishedCatalogueJobs +
          1 +
          _pending.takeWhile(_localCatalogue).length;
      task.progress(
        _finishedCatalogueJobs * 100 + pct.toInt(),
        count * 100,
        '$head · ${job.status}',
      );
    }
    // The bar's ends (L0): where this song comes from, to this phone;
    // the status bar chip once the batch is long.
    final from = switch (job.source) {
      'companion' => ProgressEnd.computer,
      'soulseek' => ProgressEnd.soulseek,
      _ => ProgressEnd.none,
    };
    notifier.look = ProgressLook(
      kind: from == ProgressEnd.computer ? 'receive' : 'download',
      from: from,
      to: from == ProgressEnd.none ? ProgressEnd.none : ProgressEnd.phone,
      live: total >= liveSongs,
    );
    notifier.update(
      finished * 100 + pct.toInt(),
      total * 100,
      text.isEmpty ? 'Downloading…' : text,
      title: head,
    );
  }

  /// The done notification's text; empty (the notification is removed)
  /// when everything was cancelled.
  Stopwatch? _batchClock;

  String _batchSummary() {
    final done = _batchCounts[JobState.done]!;
    final failed = _batchCounts[JobState.failed]!;
    if (done == 0 && failed == 0) return '';
    final parts = [
      if (done > 0) '$done download${done != 1 ? 's' : ''} finished',
      if (failed > 0) '$failed failed',
      // L5: how long a long batch took.
      if ((_batchClock?.elapsed.inMinutes ?? 0) >= 1)
        '${_batchClock!.elapsed.inMinutes} min',
    ];
    return '${parts.join(' · ')}.';
  }

  Future<void> _workflow(DownloadJob job) async {
    try {
      final saved = await runDownloadWorkflow(
        downloadDir: () async {
          final target = await host.downloadDir();
          if (_localCatalogue(job) && _catalogueTask == null) {
            _catalogueTask = await FiniteJob.begin(
              'catalogue',
              'Catalogue downloads',
              (_) {},
              workingPaths: [target, journal!.databasePath],
            );
          }
          return target;
        },
        progress: (status, percent, detail) {
          // A staging file may still need publication through Files.
          if (status == 'Finished' || _cancel || !identical(job, currentJob)) {
            return;
          }
          set(
            job,
            status: status,
            percent: percent?.toDouble(),
            detail: detail,
          );
        },
        isCancelled: () => _cancel,
        maxAttempts: job.source == 'companion' ? 3 : 1,
        retryDelay: retryDelay,
        clock: _clock,
        download: (target, {required progress, required isCancelled}) async {
          late final List<String> paths;
          try {
            paths = await host.download(
              job,
              target,
              progress: progress,
              isCancelled: () =>
                  isCancelled() || _catalogueTask?.pauseReason != null,
            );
          } catch (_) {
            if (isCancelled()) throw const JobCancelled();
            if (_catalogueTask?.pauseReason case final reason?) {
              throw JobInterrupted(reason);
            }
            rethrow;
          }
          if (isCancelled()) throw const JobCancelled();
          if (paths.isEmpty || paths.any((path) => path.trim().isEmpty)) {
            throw StateError('No file was saved.');
          }
          final dsp = job.metadata['dsp_features'];
          final persist = host.persistFeatures;
          if (dsp is Map && dsp.isNotEmpty && persist != null) {
            try {
              await persist(
                normalizeNfc(paths.first),
                dsp.cast<String, Object?>(),
              );
            } catch (e) {
              debugPrint('Failed to persist pre-computed DSP features: $e');
            }
          }
          return paths;
        },
      );
      if (_cancel || !identical(job, currentJob)) throw const JobCancelled();
      if (_catalogueTask?.pauseReason case final reason?) {
        throw JobInterrupted(reason);
      }
      set(
        job,
        state: JobState.done,
        status: 'Finished',
        percent: 100,
        detail: 'Download complete',
      );
      _recordJobHistory(
        job,
        outcome: DownloadOutcome.done,
        trackCount: saved.length,
      );
      _successFeedback();
      _scanNeeded = true;
    } on JobInterrupted catch (e) {
      set(
        job,
        state: JobState.failed,
        status: 'Paused',
        detail: '${e.reason} Tap Retry to continue.',
      );
    } on JobCancelled {
      set(
        job,
        state: JobState.cancelled,
        status: 'Cancelled',
        percent: 0,
        detail: 'Aborted by user',
      );
    } catch (e) {
      set(
        job,
        state: JobState.failed,
        status: 'Failed',
        percent: 0,
        detail: '$e',
      );
      _recordJobHistory(job, outcome: DownloadOutcome.failed, reason: '$e');
    }
  }

  /// Tell the sync manager how a Mac transfer ended: it acks the Mac only
  /// for files that arrived, so a failure stays queued there.
  void _reportCompanionResult(DownloadJob job) {
    final tid = job.transferId;
    if (tid == null) return;
    try {
      host.transferFinished(tid, ok: job.state == JobState.done);
    } catch (e) {
      debugPrint('companion transfer report failed: $e');
    }
  }
}
