import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'catalogue.dart';
import 'formats.dart';
import 'search_result.dart';
import 'sync.dart' show SyncEngine;
import 'write_tx.dart';

enum DownloadJobPhase {
  queued('queued'),
  waitingForHandover('waiting_for_handover'),
  transferring('transferring'),
  pausedInUse('paused_in_use'),
  done('done'),
  failed('failed'),
  cancelled('cancelled');

  const DownloadJobPhase(this.wire);

  final String wire;

  bool get terminal => this == done || this == failed || this == cancelled;
}

enum DownloadItemState { queued, transferring, done, failed }

class DownloadItemProgress {
  const DownloadItemProgress({
    this.state = DownloadItemState.queued,
    this.bytesReceived = 0,
    this.bytesTotal,
    this.failureCode,
    this.message,
    this.resultFormat,
    this.resultDevice,
  });

  final DownloadItemState state;
  final int bytesReceived;
  final int? bytesTotal;
  final String? failureCode;
  final String? message;
  final String? resultFormat;
  final String? resultDevice;

  Map<String, Object?> _toJson() => {
    'state': state.name,
    'bytes_received': bytesReceived,
    'bytes_total': ?bytesTotal,
    'failure_code': ?failureCode,
    'message': ?message,
    'result_format': ?resultFormat,
    'result_device': ?resultDevice,
  };

  factory DownloadItemProgress._fromJson(Map<String, Object?> json) =>
      DownloadItemProgress(
        state: DownloadItemState.values.firstWhere(
          (s) => s.name == json['state'],
          orElse: () => throw const FormatException('Unknown item state'),
        ),
        bytesReceived: json['bytes_received'] as int,
        bytesTotal: json['bytes_total'] as int?,
        failureCode: json['failure_code'] as String?,
        message: json['message'] as String?,
        resultFormat: json['result_format'] as String?,
        resultDevice: json['result_device'] as String?,
      );
}

class DownloadJobProgress {
  DownloadJobProgress({
    required this.phase,
    required Iterable<DownloadItemProgress> items,
    this.failureCode,
    this.message,
  }) : items = List.unmodifiable(items);

  final DownloadJobPhase phase;

  /// Same order and length as the job's immutable list of search results.
  final List<DownloadItemProgress> items;
  final String? failureCode;
  final String? message;

  Map<String, Object?> _toJson() => {
    'phase': phase.wire,
    'items': [for (final item in items) item._toJson()],
    'failure_code': ?failureCode,
    'message': ?message,
  };

  factory DownloadJobProgress._fromJson(Map<String, Object?> json) =>
      DownloadJobProgress(
        phase: DownloadJobPhase.values.firstWhere(
          (p) => p.wire == json['phase'],
          orElse: () => throw const FormatException('Unknown job phase'),
        ),
        items: [
          for (final item in json['items'] as List)
            DownloadItemProgress._fromJson(item as Map<String, Object?>),
        ],
        failureCode: json['failure_code'] as String?,
        message: json['message'] as String?,
      );

  factory DownloadJobProgress._queued(int count) => DownloadJobProgress(
    phase: DownloadJobPhase.queued,
    items: List.filled(count, const DownloadItemProgress()),
  );
}

class DownloadJob {
  DownloadJob._(Row row)
    : uid = row['uid'] as String,
      requestedBy = row['requested_by'] as String,
      targetDevice = row['target_device'] as String,
      source = row['source'] as String,
      tier = row['tier'] as String,
      created = (row['created'] as num).toDouble(),
      items = List.unmodifiable(
        _decodeItems(jsonDecode(row['items'] as String)),
      ),
      progress = DownloadJobProgress._fromJson(
        jsonDecode(row['progress'] as String) as Map<String, Object?>,
      ),
      cancelRequested = row['cancel_requested'] == 1;

  final String uid;
  final String requestedBy;
  final String targetDevice;
  final String source;
  final String tier;
  final double created;
  final List<SearchResult> items;

  /// The target's last reported snapshot.
  final DownloadJobProgress progress;

  /// Retry only files that reached a peer failure. Copies already filed and
  /// later files that the failed job never requested are left alone.
  List<SearchResult> otherPeerFiles() => [
    if (source == 'soulseek' && phase == DownloadJobPhase.failed)
      for (final (index, item) in items.indexed)
        if (progress.items[index].state == DownloadItemState.failed &&
            const {
              'peer',
              'incomplete',
            }.contains(progress.items[index].failureCode))
          ?item.tryAnotherPeer(),
  ];

  /// Ended because Soulseek signed in elsewhere (D24), the other app took
  /// over (D22) or the computer slept or locked (D21): paused, never
  /// retried by itself, resumed by the user.
  bool get waitsForResume =>
      source == 'soulseek' &&
      phase == DownloadJobPhase.failed &&
      const {
        'kicked',
        'tookOver',
        'computerAway',
      }.contains(progress.failureCode);

  /// The files a Resume asks for again: every one not yet filed.
  List<SearchResult> notDone() => [
    for (final (index, item) in items.indexed)
      if (progress.items[index].state != DownloadItemState.done) item,
  ];

  /// Sticky across sync and replay. The runner checks this before each item
  /// and during transfers, then reports cancellation after releasing its
  /// session. Even a queued job awaits the target’s acknowledgement.
  final bool cancelRequested;

  DownloadJobPhase get phase => progress.phase;

  int get filesDone =>
      progress.items.where((i) => i.state == DownloadItemState.done).length;

  /// How much of it has come, 0 to 1, by size where every file's is known.
  /// Null until the first part is here: the other person may still be busy.
  double? get fraction {
    int size(int i) => progress.items[i].bytesTotal ?? items[i].size;
    final sized = [for (var i = 0; i < items.length; i++) size(i)];
    final bySize = sized.every((s) => s > 0);
    var came = 0.0, all = 0.0;
    for (final (i, item) in progress.items.indexed) {
      final weight = bySize ? sized[i].toDouble() : 1.0;
      all += weight;
      if (item.state == DownloadItemState.done) {
        came += weight;
      } else if (sized[i] > 0) {
        came += weight * (item.bytesReceived / sized[i]).clamp(0.0, 1.0);
      }
    }
    return came == 0 ? null : (came / all).clamp(0.0, 1.0);
  }

  /// [fraction] in whole percent; 100 only once every file is filed.
  int? get percent => switch (fraction) {
    null => null,
    final f when filesDone < items.length => (f * 100).floor().clamp(0, 99),
    _ => 100,
  };

  /// "3 of 12 · 41%", or "41%" for one file; empty before anything came.
  String get howFar => [
    if (items.length > 1) '$filesDone of ${items.length}',
    if (percent case final p?) '$p%',
  ].join(' · ');
}

/// Durable snapshots for display and addressed work for the local runner.
/// The attached catalogue's regular sync link carries requests, progress and
/// stops. While connected a caller can request a sync round after a change.
class DownloadJobs {
  DownloadJobs(this._catalogue) {
    if (_catalogue.sync == null) {
      throw StateError('Attach catalogue sync before opening download jobs');
    }
  }

  final Catalogue _catalogue;
  Database get _db => _catalogue.db;
  String get _device => _catalogue.sync!.deviceUid;

  static const _sources = {'soulseek'};

  // One independently synced cell per preference or handover. Storing
  // these in the log lets older household members relay them as well.
  void _setCell(String entity, String key, String value) {
    final tx = WriteTx(_db);
    try {
      final clock = (_catalogue.sync! as SyncEngine).clock();
      _db.execute("UPDATE sync_state SET v = v + 1 WHERE k = 'seq'");
      _db.execute(
        "DELETE FROM sync_log WHERE entity = ? AND key = ? AND field = ''",
        [entity, key],
      );
      _db.execute(
        'INSERT INTO sync_log (origin,seq,entity,key,field,value,clock) '
        "SELECT ?,v,?,?,'',?,? FROM sync_state WHERE k = 'seq'",
        [_device, entity, key, jsonEncode(value), clock],
      );
      tx.commit();
    } catch (_) {
      tx.rollback();
      rethrow;
    }
  }

  Map<String, String> get defaults => {
    for (final row in _db.select(
      "SELECT key,value FROM sync_log WHERE entity='download_default' AND field='' AND json_valid(value)",
    ))
      if (_sources.contains(row['key']) &&
          jsonDecode(row['value'] as String) is String)
        row['key'] as String: jsonDecode(row['value'] as String) as String,
  };

  void setDefault(String source, String target) {
    if (!_sources.contains(source)) throw ArgumentError.value(source);
    if ((defaults[source] ?? '') != target) {
      _setCell('download_default', source, target);
    }
  }

  bool pauseRequested(DownloadJob job) => _db.select(
    "SELECT 1 FROM sync_log WHERE entity='download_pause' AND key=? "
    "AND origin=? AND field='' AND value=?",
    [job.uid, job.requestedBy, jsonEncode('pause')],
  ).isNotEmpty;

  void handover(String uid, {required bool pause}) {
    final job = get(uid);
    if (job == null ||
        job.source != 'soulseek' ||
        job.requestedBy != _device ||
        job.phase.terminal) {
      return;
    }
    if (pauseRequested(job) != pause) {
      _setCell('download_pause', uid, pause ? 'pause' : 'resume');
    }
  }

  /// [uid] can be reserved with Catalogue.newUid and reused after an
  /// uncertain submission. Reusing it with different request data fails.
  /// Soulseek folders must be expanded into the exact files before enqueue.
  DownloadJob enqueue({
    required String targetDevice,
    required String source,
    required String tier,
    required Iterable<SearchResult> items,
    String? uid,
  }) {
    final request = items.toList();
    uid ??= _catalogue.newUid();
    if (uid.trim().isEmpty ||
        !_validRequest(targetDevice, source, tier, request)) {
      throw ArgumentError('Invalid download job request');
    }
    final encoded = jsonEncode([for (final item in request) item.toJson()]);
    _db.execute(
      'INSERT INTO download_jobs (uid, requested_by, target_device, source, '
      'tier, items, created, progress) VALUES (?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT (uid) DO NOTHING',
      [
        uid,
        _device,
        targetDevice,
        source,
        tier,
        encoded,
        Catalogue.now(),
        jsonEncode(DownloadJobProgress._queued(request.length)._toJson()),
      ],
    );
    final row = _row(uid)!;
    if (row['requested_by'] != _device ||
        row['target_device'] != targetDevice ||
        row['source'] != source ||
        row['tier'] != tier ||
        row['items'] != encoded) {
      throw StateError('A different download job already uses this uid');
    }
    return DownloadJob._(row);
  }

  Row? _row(String uid) => _db.select(
    'SELECT * FROM download_jobs WHERE uid = ?',
    [uid],
  ).firstOrNull;

  DownloadJob? get(String uid) {
    final row = _row(uid);
    return row == null ? null : DownloadJob._(row);
  }

  List<DownloadJob> list({String? targetDevice}) => [
    for (final row in _db.select(
      'SELECT * FROM download_jobs '
      '${targetDevice == null ? '' : 'WHERE target_device = ? '}'
      'ORDER BY created DESC, uid',
      [?targetDevice],
    ))
      DownloadJob._(row),
  ];

  /// Claims a queued job once, on its target. A Soulseek runner can claim it
  /// in the handover phase before it is ready to connect.
  bool tryStart(
    String uid, {
    DownloadJobPhase phase = DownloadJobPhase.transferring,
  }) {
    if (phase != DownloadJobPhase.transferring &&
        phase != DownloadJobPhase.waitingForHandover) {
      throw ArgumentError.value(phase, 'phase', 'Invalid initial phase');
    }
    // Only the addressed host can know that a queued job never started.
    // A requester may still be looking at its initial snapshot during Stop.
    final cancelled = _db.select(
      "UPDATE download_jobs SET progress = json_set(progress, '\$.phase', 'cancelled') "
      'WHERE uid = ? AND target_device = ? AND cancel_requested = 1 '
      "AND json_extract(progress, '\$.phase') = 'queued' RETURNING uid",
      [uid, _device],
    );
    if (cancelled.isNotEmpty) return false;
    return _db.select(
      "UPDATE download_jobs SET progress = json_set(progress, '\$.phase', ?) "
      'WHERE uid = ? AND target_device = ? AND cancel_requested = 0 '
      "AND json_extract(progress, '\$.phase') = 'queued' RETURNING uid",
      [phase.wire, uid, _device],
    ).isNotEmpty;
  }

  /// Publishes an entire snapshot in one row. Only the target can report.
  /// After seeing Stop, it can only acknowledge cancellation. A terminal
  /// outcome recorded before the target saw Stop stands.
  bool reportProgress(String uid, DownloadJobProgress progress) {
    final row = _row(uid);
    if (row == null || row['target_device'] != _device) return false;
    final job = DownloadJob._(row);
    if (job.phase.terminal ||
        job.phase == DownloadJobPhase.queued ||
        (job.cancelRequested && progress.phase != DownloadJobPhase.cancelled)) {
      return false;
    }
    if (progress.phase == DownloadJobPhase.queued ||
        !_validProgress(progress, job.items.length)) {
      throw ArgumentError('Invalid download job progress');
    }
    for (final (i, item) in progress.items.indexed) {
      final previous = job.progress.items[i];
      if (item.bytesReceived < previous.bytesReceived ||
          (previous.state == DownloadItemState.transferring &&
              item.state == DownloadItemState.queued) ||
          ((previous.state == DownloadItemState.done ||
                  previous.state == DownloadItemState.failed) &&
              jsonEncode(previous._toJson()) != jsonEncode(item._toJson()))) {
        throw ArgumentError('Download item progress cannot go backwards');
      }
    }
    final encoded = jsonEncode(progress._toJson());
    return _db.select(
      'UPDATE download_jobs SET progress = ? '
      'WHERE uid = ? AND progress = ? AND progress != ? '
      'AND cancel_requested = ? RETURNING uid',
      [encoded, uid, row['progress'], encoded, row['cancel_requested']],
    ).isNotEmpty;
  }

  /// Posts Stop from any household device. Repeated requests, missing jobs
  /// and jobs already known to be terminal leave the log alone.
  bool requestCancel(String uid) => _db.select(
    'UPDATE download_jobs SET cancel_requested = 1 '
    'WHERE uid = ? AND cancel_requested = 0 '
    "AND json_extract(progress, '\$.phase') IN "
    "('queued', 'waiting_for_handover', 'transferring', 'paused_in_use') "
    'RETURNING uid',
    [uid],
  ).isNotEmpty;
}

List<SearchResult> _decodeItems(Object? json) => [
  for (final item in json as List)
    SearchResult.fromJson(item as Map<String, Object?>),
];

bool _hasText(String? value) => value != null && value.trim().isNotEmpty;

bool _validRequest(
  String targetDevice,
  String source,
  String tier,
  List<SearchResult> items,
) =>
    _hasText(targetDevice) &&
    (source == 'library'
        ? FormatProfile.conversionProfiles.any((format) => format.wire == tier)
        : source == 'soulseek' &&
              const {'mp3', 'cd', 'hires'}.contains(tier)) &&
    items.isNotEmpty &&
    items.every((item) {
      if (item.source != source || !_hasText(item.id)) return false;
      if (source == 'library') return item.kind == SearchKind.track;
      if (item.isSoulseek) {
        return item.kind == SearchKind.track &&
            _hasText(item.peer?.username) &&
            _hasText(item.filename) &&
            item.size > 0 &&
            item.peerFiles.every(
              (offer) =>
                  _hasText(offer.username) &&
                  _hasText(offer.filename) &&
                  offer.size > 0,
            );
      }
      return const {
        SearchKind.track,
        SearchKind.album,
        SearchKind.artist,
        SearchKind.playlist,
      }.contains(item.kind);
    });

bool _validProgress(DownloadJobProgress progress, int count) =>
    progress.items.length == count &&
    progress.items.every(
      (item) =>
          item.bytesReceived >= 0 &&
          (item.bytesTotal == null || item.bytesTotal! >= item.bytesReceived) &&
          (item.state != DownloadItemState.failed ||
              (_hasText(item.failureCode) && _hasText(item.message))) &&
          (item.state != DownloadItemState.done ||
              (_hasText(item.resultFormat) && _hasText(item.resultDevice))) &&
          (progress.phase != DownloadJobPhase.done ||
              item.state == DownloadItemState.done),
    );

/// Projects the latest log cells. Delivery order is irrelevant, including
/// progress or Stop that arrived before the request.
void materializeDownloadJob(Database db, String uid) {
  final cells = {
    for (final row in db.select(
      "SELECT origin, field, value FROM sync_log WHERE entity = 'download_job' "
      "AND key = ? AND (field IN ('', 'cancel') OR field = 'progress:' || origin)",
      [uid],
    ))
      row['field'] as String: row,
  };
  final creation = cells[''];
  if (creation == null) return;
  final request =
      jsonDecode(creation['value'] as String) as Map<String, Object?>;
  final target = request['target_device'] as String;
  final source = request['source'] as String;
  final tier = request['tier'] as String;
  final items = _decodeItems(request['items']);
  final created = request['created'] as num;
  if (!_validRequest(target, source, tier, items)) return;

  final reported = cells['progress:$target']?['value'];
  final progress = reported == null
      ? DownloadJobProgress._queued(items.length)
      : DownloadJobProgress._fromJson(
          jsonDecode(reported as String) as Map<String, Object?>,
        );
  if (!_validProgress(progress, items.length)) return;
  db.execute(
    'INSERT INTO download_jobs (uid, requested_by, target_device, source, '
    'tier, items, created, progress, cancel_requested) '
    'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT (uid) DO UPDATE SET '
    'requested_by = excluded.requested_by, target_device = excluded.target_device, '
    'source = excluded.source, tier = excluded.tier, items = excluded.items, '
    'created = excluded.created, progress = excluded.progress, '
    'cancel_requested = excluded.cancel_requested',
    [
      uid,
      creation['origin'],
      target,
      source,
      tier,
      jsonEncode(request['items']),
      created,
      jsonEncode(progress._toJson()),
      cells['cancel']?['value'] == 'true' ? 1 : 0,
    ],
  );
}
