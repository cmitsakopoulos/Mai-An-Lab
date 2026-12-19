import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart' show songUidOf;
import 'package:mai_an_core/tinytag.dart';
import 'package:sqlite3/sqlite3.dart';

import '../player/queue_entry.dart' show pathToUri;
import '../player/queue_store.dart' show QueueStore;

/// iOS moves the whole data directory during some in-place updates. Build 27
/// stored absolute Documents paths, while playlists and features use song IDs.
/// Run on the database worker, before the library and player restore.
void relocateIosDocuments(Database db, String data, String docs, int location) {
  const key = 'ios_documents_path';
  String normalized(String p) =>
      p.startsWith('/private/var/') ? p.substring(8) : p;
  final documents = normalized(docs);
  const uuid = r'[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}';
  final shape = RegExp('^(.*/Containers/Data/Application)/($uuid)/Documents\$');
  final here = shape.firstMatch(documents);
  if (here == null) return;
  final marker = db.select('SELECT value FROM catalogue_meta WHERE key=?', [
    key,
  ]);
  final prior = marker.firstOrNull?['value'] as String?;
  if (prior == documents) return;

  final sibling = RegExp(
    '^(${RegExp.escape(here[1]!)}/$uuid/Documents)/(.+)\$',
  );
  final rows = db.select(
    "SELECT f.path,f.size,f.mtime,f.duration,s.title,s.artist,s.uid "
    "FROM files f JOIN songs s ON s.id=f.song_id "
    "WHERE f.location_id=? AND f.origin IS NOT 'mirror'",
    [location],
  );
  final paths = {for (final r in rows) normalized(r['path'] as String)};
  final sources = <String>{};
  for (final p in paths) {
    final source = sibling.firstMatch(p)?[1];
    if (source != null && source != documents) sources.add(source);
  }
  // Build 27 indexed ordinary files only within its own Documents. If an
  // imported catalogue has several possible owners, don't guess among them.
  final source = prior ?? (sources.length == 1 ? sources.single : null);
  final moved = <String, String>{};
  final destinations = <String>{};
  final ambiguous = <String>{};
  if (source != null &&
      sources.contains(source) &&
      !Directory(source).existsSync()) {
    final diskRoot = Directory(docs).resolveSymbolicLinksSync();
    for (final r in rows) {
      final old = r['path'] as String;
      final match = sibling.firstMatch(normalized(old));
      if (match == null || match[1] != source) continue;
      final relative = match[2]!;
      if (relative.split('/').any((p) => p.isEmpty || p == '.' || p == '..')) {
        continue;
      }
      final dest = '$docs/$relative';
      final file = File(dest);
      if (paths.contains(normalized(dest)) ||
          !_sameFile(file, '$diskRoot/$relative', r)) {
        continue;
      }
      if (!destinations.add(dest)) ambiguous.add(dest);
      moved[old] = dest;
    }
  }
  moved.removeWhere((_, dest) => ambiguous.contains(dest));
  // Queue files go first. A process killed before the DB commit can repeat
  // their exact substitutions on the next open. Preserve resume precedence.
  if (moved.isNotEmpty) _relocateQueue(QueueStore(data), moved);
  db.execute('BEGIN IMMEDIATE');
  try {
    for (final e in moved.entries) {
      db.execute('UPDATE files SET path=? WHERE location_id=? AND path=?', [
        e.value,
        location,
        e.key,
      ]);
    }
    db.execute('INSERT OR REPLACE INTO catalogue_meta(key,value) VALUES(?,?)', [
      key,
      documents,
    ]);
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
}

bool _sameFile(File file, String canonicalPath, Row row) {
  try {
    final stat = file.statSync();
    if (stat.type != FileSystemEntityType.file ||
        stat.size != row['size'] ||
        stat.modified.microsecondsSinceEpoch / 1e6 != row['mtime'] ||
        file.resolveSymbolicLinksSync() != canonicalPath) {
      return false;
    }
    final tag = TinyTag.get(file.path);
    final uid = songUidOf(tag);
    if (uid != null) return uid == row['uid'];
    // A basename alone cannot identify an unmarked legacy copy.
    return (tag.title != null || tag.artist != null) &&
        tag.duration == row['duration'] &&
        (tag.title == null || tag.title == row['title']) &&
        (tag.artist == null || tag.artist == row['artist']);
  } on FileSystemException {
    return false;
  } on TinyTagException {
    return false;
  }
}

void _relocateQueue(QueueStore store, Map<String, String> moved) {
  final uris = {
    ...moved, // Older native records may hold an unencoded absolute path.
    for (final e in moved.entries) pathToUri(e.key): pathToUri(e.value),
  };
  for (final path in [
    store.queueStatePath,
    store.positionPath,
    store.nativeResumePath,
    store.partitionPath('queue_regular.json'),
    store.partitionPath('queue_shuffle.json'),
  ]) {
    final file = File(path);
    if (!file.existsSync()) continue;
    final Object? record;
    try {
      record = jsonDecode(file.readAsStringSync());
    } on FormatException {
      continue; // QueueStore already tolerates an unreadable snapshot.
    }
    if (record is! Map<String, Object?>) continue;
    var changed = false;
    void replace(
      Map<String, Object?> row,
      String key,
      Map<String, String> paths,
    ) {
      final next = paths[row[key]];
      if (next != null) {
        row[key] = next;
        changed = true;
      }
    }

    replace(record, 'path', moved);
    replace(record, 'src', uris);
    for (final rows in [record['queue'], record['autoplay_held']]) {
      if (rows is List) {
        for (final row in rows.whereType<Map<String, Object?>>()) {
          replace(row, 'path', moved);
        }
      }
    }
    if (!changed) continue;
    final tmp = File('$path.relocating');
    tmp.writeAsStringSync(jsonEncode(record), flush: true);
    tmp.setLastModifiedSync(file.lastModifiedSync());
    tmp.renameSync(path);
  }
}
