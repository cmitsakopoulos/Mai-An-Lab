import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'catalogue.dart';
import 'sync.dart' show SyncEngine;

/// Outcome of a completed download recorded in household history.
/// Cancelled downloads are never recorded.
enum DownloadOutcome {
  done,
  failed;

  static DownloadOutcome fromWire(Object? raw) =>
      raw == 'failed' ? failed : done;
}

/// One household-wide download history entry (one per Get: album, track, or
/// Soulseek folder), synced via `sync_log` entity `download_record`.
class DownloadRecord {
  DownloadRecord({
    required this.id,
    required this.title,
    required this.artist,
    required this.kind,
    this.coverUrl,
    required this.source,
    this.tier,
    this.format,
    required this.deviceUid,
    this.deviceName,
    required this.startedAt,
    this.finishedAt,
    required this.outcome,
    this.reason,
    Iterable<String> trackUids = const [],
    this.trackCount = 1,
    this.request,
  }) : trackUids = List.unmodifiable(trackUids);

  final String id;
  final String title;
  final String artist;

  /// `'album'`, `'track'`, or `'folder'`.
  final String kind;
  final String? coverUrl;

  /// `'qobuz'`, `'deezer'`, or `'soulseek'`.
  final String source;
  final String? tier;
  final String? format;
  final String deviceUid;
  final String? deviceName;

  /// Milliseconds since epoch.
  final int startedAt;
  final int? finishedAt;
  final DownloadOutcome outcome;
  final String? reason;

  /// Track UIDs added to the catalogue (for opening in Library).
  final List<String> trackUids;
  final int trackCount;

  /// Optional lightweight request payload for Retry / Search again.
  final Map<String, Object?>? request;

  int get sortTime => finishedAt ?? startedAt;

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'artist': artist,
    'kind': kind,
    if (coverUrl != null && coverUrl!.isNotEmpty) 'cover_url': coverUrl,
    'source': source,
    if (tier != null && tier!.isNotEmpty) 'tier': tier,
    if (format != null && format!.isNotEmpty) 'format': format,
    'device_uid': deviceUid,
    if (deviceName != null && deviceName!.isNotEmpty) 'device_name': deviceName,
    'started_at': startedAt,
    if (finishedAt != null) 'finished_at': finishedAt,
    'outcome': outcome.name,
    if (reason != null && reason!.isNotEmpty) 'reason': reason,
    if (trackUids.isNotEmpty) 'track_uids': trackUids,
    'track_count': trackCount,
    if (request != null && request!.isNotEmpty) 'request': request,
  };

  static DownloadRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final title = raw['title'];
    if (id is! String || id.isEmpty || title is! String) return null;
    final started = (raw['started_at'] as num?)?.toInt() ?? 0;
    final finished = (raw['finished_at'] as num?)?.toInt();
    final uids = <String>[
      if (raw['track_uids'] case final List list)
        for (final u in list)
          if (u is String && u.isNotEmpty) u,
    ];
    final req = raw['request'];
    return DownloadRecord(
      id: id,
      title: title,
      artist: '${raw['artist'] ?? ''}',
      kind: '${raw['kind'] ?? 'track'}',
      coverUrl: raw['cover_url'] as String?,
      source: '${raw['source'] ?? 'qobuz'}',
      tier: raw['tier'] as String?,
      format: raw['format'] as String?,
      deviceUid: '${raw['device_uid'] ?? ''}',
      deviceName: raw['device_name'] as String?,
      startedAt: started,
      finishedAt: finished,
      outcome: DownloadOutcome.fromWire(raw['outcome']),
      reason: raw['reason'] as String?,
      trackUids: uids,
      trackCount:
          (raw['track_count'] as num?)?.toInt() ??
          (uids.isNotEmpty ? uids.length : 1),
      request: req is Map
          ? {for (final e in req.entries) '${e.key}': e.value}
          : null,
    );
  }
}

/// Household-wide download history stored directly in `sync_log` under entity
/// `download_record` (newest [maxRecords] kept; older peers relay and ignore).
class DownloadHistory {
  DownloadHistory(this._catalogue) {
    if (_catalogue.sync == null) {
      throw StateError('Attach catalogue sync before opening download history');
    }
  }

  static const entity = 'download_record';
  static const maxRecords = 50;

  // Older mobile builds copied private history.json into legacy_<ms>_<index>
  // cells. Keep existing data in place, but never relay it to another device.
  static bool isLegacy(String id) =>
      RegExp(r'^legacy_-?[0-9]+_[0-9]+$').hasMatch(id);
  static bool isPrivate(String id) =>
      id.startsWith('local-history/') || isLegacy(id);

  static const privateCellSql =
      "entity = 'download_record' AND (key GLOB 'legacy_[0-9]*_[0-9]*' "
      "OR key GLOB 'legacy_-[0-9]*_[0-9]*' OR key GLOB 'local-history/*')";

  final Catalogue _catalogue;
  Database get _db => _catalogue.db;
  String get _device => _catalogue.sync!.deviceUid;

  void _writeCell(String key, String? encodedValue) {
    final clock = (_catalogue.sync! as SyncEngine).clock();
    _db.execute("UPDATE sync_state SET v = v + 1 WHERE k = 'seq'");
    _db.execute(
      "DELETE FROM sync_log WHERE entity = ? AND key = ? AND field = ''",
      [entity, key],
    );
    _db.execute(
      'INSERT INTO sync_log (origin,seq,entity,key,field,value,clock) '
      "SELECT ?,v,?,?,'',?,? FROM sync_state WHERE k = 'seq'",
      [_device, entity, key, encodedValue, clock],
    );
  }

  /// All live download records, newest first.
  List<DownloadRecord> list() {
    final rows = _db.select(
      "SELECT value FROM sync_log "
      "WHERE entity = ? AND field = '' AND value IS NOT NULL AND json_valid(value)",
      [entity],
    );
    final out = <DownloadRecord>[];
    for (final row in rows) {
      try {
        final rec = DownloadRecord.fromJson(jsonDecode(row['value'] as String));
        if (rec != null) out.add(rec);
      } catch (_) {
        // Ignore malformed cells.
      }
    }
    out.sort((a, b) {
      final c = b.sortTime.compareTo(a.sortTime);
      return c != 0 ? c : b.id.compareTo(a.id);
    });
    return out;
  }

  /// Inserts or updates [record] and prunes anything beyond [maxRecords].
  void record(DownloadRecord record) {
    if (isPrivate(record.id)) return;
    _db.execute('SAVEPOINT download_history_record');
    try {
      _writeCell(record.id, jsonEncode(record.toJson()));
      _pruneOverCap();
      _db.execute('RELEASE download_history_record');
    } catch (_) {
      _db.execute('ROLLBACK TO download_history_record');
      _db.execute('RELEASE download_history_record');
      rethrow;
    }
  }

  /// Removes a single record for the entire household.
  void remove(String id) {
    if (id.startsWith('local-history/')) return;
    _db.execute('SAVEPOINT download_history_remove');
    try {
      _writeCell(id, null);
      _db.execute('RELEASE download_history_remove');
    } catch (_) {
      _db.execute('ROLLBACK TO download_history_remove');
      _db.execute('RELEASE download_history_remove');
      rethrow;
    }
  }

  /// Clears every live record for the entire household.
  void clear() {
    final live = list();
    if (live.isEmpty) return;
    _db.execute('SAVEPOINT download_history_clear');
    try {
      for (final rec in live) {
        _writeCell(rec.id, null);
      }
      _db.execute('RELEASE download_history_clear');
    } catch (_) {
      _db.execute('ROLLBACK TO download_history_clear');
      _db.execute('RELEASE download_history_clear');
      rethrow;
    }
  }

  void _pruneOverCap() {
    final live = list().where((r) => !isLegacy(r.id)).toList();
    if (live.length <= maxRecords) return;
    for (final extra in live.sublist(maxRecords)) {
      _writeCell(extra.id, null);
    }
  }
}
