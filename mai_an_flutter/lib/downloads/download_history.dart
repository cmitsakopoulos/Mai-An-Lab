import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:mai_an_core/download_history.dart';

/// Port of `StreamripApp/utils/history_manager.py`: persists up to 100 recent
/// download records in `<dataDir>/history.json` (deduplicated by `url`, newest
/// first, 4-space indented JSON).
class DownloadHistoryStore {
  DownloadHistoryStore(this.dataDir, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  static const maxEntries = 100;

  final String dataDir;
  final DateTime Function() _clock;

  File get file => File('$dataDir${Platform.pathSeparator}history.json');

  // Display only. A legacy request (including artwork) may contain secrets
  // or a local path. Never put these records in the household sync log.
  static bool isLocal(String id) => id.startsWith('local-history/');

  // A previous release may have stopped after writing some rows, or
  // completed and removed the file. Never display saved retry/art payloads.
  static List<DownloadRecord> merge(
    List<DownloadRecord> shared,
    List<DownloadRecord> local,
  ) {
    final records = [...local];
    for (final r in shared) {
      if (!DownloadHistory.isLegacy(r.id)) {
        records.add(r);
        continue;
      }
      if (local.any(
        (l) =>
            l.title == r.title &&
            l.artist == r.artist &&
            l.source == r.source &&
            l.kind == r.kind &&
            (l.startedAt == 0 || l.startedAt == r.startedAt),
      )) {
        continue;
      }
      records.add(
        DownloadRecord(
          id: r.id,
          title: r.title,
          artist: r.artist,
          kind: r.kind,
          source: r.source,
          deviceUid: r.deviceUid,
          deviceName: r.deviceName,
          startedAt: r.startedAt,
          finishedAt: r.finishedAt,
          outcome: r.outcome,
        ),
      );
    }
    return records;
  }

  DownloadRecord? _record(int index, Object? raw) {
    if (raw is! Map ||
        raw['name'] is! String ||
        (raw['name'] as String).trim().isEmpty) {
      return null;
    }
    final date = DateTime.tryParse('${raw['date'] ?? ''}');
    final digest = sha256.convert(utf8.encode(jsonEncode(raw)));
    return DownloadRecord(
      id: 'local-history/$index/$digest',
      title: raw['name'] as String,
      artist: '${raw['artist'] ?? ''}',
      kind: '${raw['media_type'] ?? 'track'}',
      source: '${raw['source'] ?? 'qobuz'}',
      deviceUid: '',
      deviceName: 'This phone only',
      startedAt: date?.millisecondsSinceEpoch ?? 0,
      outcome: DownloadOutcome.done,
    );
  }

  Future<List<DownloadRecord>> localRecords() async {
    try {
      if (await FileSystemEntity.isLink(file.path)) return const [];
      final rows = jsonDecode(await file.readAsString());
      if (rows is List) {
        return [for (var i = 0; i < rows.length; i++) ?_record(i, rows[i])];
      }
    } on Object {
      // Missing, unreadable or incomplete. Retry from the original on refresh.
    }
    return const [];
  }

  // Only an explicit user action edits the old file. Keep unrecognized rows
  // and never rewrite a failed read as an empty list. Use a single writer and
  // atomic replacement so an interrupted edit leaves the previous file valid.
  bool _editing = false;
  Future<void> removeLocal({String? id}) async {
    if (_editing) throw const FileSystemException('History is busy.');
    _editing = true;
    try {
      final f = file;
      final String original;
      try {
        original = await f.readAsString();
      } on PathNotFoundException {
        return;
      }
      final rows = jsonDecode(original);
      if (rows is! List) return;
      final kept = <Object?>[];
      for (var i = 0; i < rows.length; i++) {
        final record = _record(i, rows[i]);
        if (record == null || (id != null && record.id != id)) {
          kept.add(rows[i]);
        }
      }
      if (kept.length == rows.length) return;
      final tmp = File('${f.path}.tmp');
      if (await FileSystemEntity.isLink(tmp.path) ||
          await FileSystemEntity.isLink(f.path)) {
        throw const FileSystemException('Invalid history file.');
      }
      await tmp.create(exclusive: true);
      try {
        await tmp.writeAsString(jsonEncode(kept), flush: true);
        if (await f.readAsString() != original) {
          throw const FileSystemException('History changed.');
        }
        await tmp.rename(f.path);
      } finally {
        if (await tmp.exists()) await tmp.delete();
      }
    } on FormatException {
      // Unrecognized data is never a target for Clear.
      return;
    } finally {
      _editing = false;
    }
  }

  /// `history_manager.load_history`.
  Future<List<Map<String, Object?>>> load() async {
    final f = file;
    if (!await f.exists()) return const [];
    try {
      final decoded = jsonDecode(await f.readAsString());
      if (decoded is! List) return const [];
      return [
        for (final item in decoded)
          if (item is Map) {for (final e in item.entries) '${e.key}': e.value},
      ];
    } catch (_) {
      return const [];
    }
  }

  /// `history_manager.save_history`.
  Future<void> save(List<Map<String, Object?>> history) async {
    final f = file;
    await f.parent.create(recursive: true);
    const encoder = JsonEncoder.withIndent('    ');
    await f.writeAsString(encoder.convert(history));
  }

  /// `history_manager.add_to_history`.
  Future<List<Map<String, Object?>>> add(Map<String, Object?> itemData) async {
    final now = _clock();
    String two(int n) => n.toString().padLeft(2, '0');
    final date =
        '${now.year}-${two(now.month)}-${two(now.day)} '
        '${two(now.hour)}:${two(now.minute)}';

    final entry = <String, Object?>{
      'name': '${itemData['name'] ?? itemData['ui_title'] ?? 'Unknown'}',
      'artist':
          '${itemData['artist'] ?? itemData['ui_subtitle'] ?? 'Unknown Artist'}',
      'source': '${itemData['source'] ?? 'qobuz'}',
      'image': '${itemData['image'] ?? itemData['image_url'] ?? ''}',
      'year': '${itemData['year'] ?? 'N/A'}',
      'media_type': '${itemData['media_type'] ?? 'track'}',
      'url': '${itemData['url'] ?? ''}',
      'date': date,
    };

    final existing = await load();
    final updated = <Map<String, Object?>>[
      entry,
      for (final h in existing)
        if ('${h['url'] ?? ''}' != entry['url']) h,
    ];
    final trimmed = updated.length > maxEntries
        ? updated.sublist(0, maxEntries)
        : updated;
    await save(trimmed);
    return trimmed;
  }
}
