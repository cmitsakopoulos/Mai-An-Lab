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
void relocateIosDocuments(
  Database db,
  String data,
  String docs,
  int location, {
  String? library,
}) {
  const key = 'ios_documents_path';
  const pendingKey = 'ios_documents_pending_containers';
  String normalized(String p) =>
      p.startsWith('/private/var/') ? p.substring(8) : p;
  final documents = normalized(docs);
  final libraryRoot = library == null ? null : normalized(library);
  const uuid = r'[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}';
  final shape = RegExp('^(.*/Containers/Data/Application)/($uuid)/Documents\$');
  final here = shape.firstMatch(documents);
  if (here == null) return;
  final markers = {
    for (final r in db.select(
      'SELECT key,value FROM catalogue_meta WHERE key IN (?,?)',
      [key, pendingKey],
    ))
      r['key']: r['value'] as String,
  };
  final prior = markers[key];
  final pendingIds = markers[pendingKey];

  final sibling = RegExp(
    '^(${RegExp.escape(here[1]!)}/($uuid)/Documents)/(.+)\$',
  );
  // The missing owner can only be inferred inside the selected app library.
  // An opaque bookmark or an external provider cannot supply this evidence.
  final inDocuments =
      libraryRoot != null &&
      (libraryRoot == documents || libraryRoot.startsWith('$documents/'));
  String? oldLibraryOwner(String path) {
    final match = sibling.firstMatch(normalized(path));
    if (!inDocuments || match == null || match[1] == documents) return null;
    final destination = '$documents/${match[3]}';
    return destination.startsWith('$libraryRoot/') ? match[1] : null;
  }

  const localFiles = "f.location_id=? AND f.origin IS NOT 'mirror'";
  if (prior == documents && pendingIds == '') {
    if (!inDocuments) return;
    // A stranded catalogue must consist entirely of old paths. On a healthy
    // cold start it takes only one indexed row to rule this out.
    final first = db.select(
      'SELECT path FROM files f WHERE $localFiles LIMIT 1',
      [location],
    );
    if (first.isEmpty ||
        oldLibraryOwner(first.single['path'] as String) == null) {
      return;
    }
  }
  final rows = db.select(
    "SELECT f.path,f.size,f.mtime,f.duration,s.title,s.artist,s.uid,"
    "f.written_rev "
    "FROM files f JOIN songs s ON s.id=f.song_id "
    "WHERE $localFiles",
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
  // Build 32 recorded its current container even when it moved nothing.
  final inferred =
      pendingIds == null && !sources.contains(prior) && sources.length == 1
      ? sources.single
      : null;
  // Build 33 could mark migration complete with every file still pointing to
  // an older container. Only infer that owner if every local row agrees on it
  // and its exact suffix lies in the currently selected app-owned library.
  // An external Files scope, mixed roots or a partially matching library
  // cannot establish this missing link between containers.
  String? stranded;
  if (prior != null &&
      (pendingIds == '' ||
          (pendingIds == null &&
              rows.every((r) => r['written_rev'] as int <= 1))) &&
      sources.length == 1 &&
      !sources.contains(prior) &&
      paths.every((p) => oldLibraryOwner(p) == sources.single)) {
    stranded = sources.single;
  }
  final owners = {
    ?prior,
    ?inferred,
    ?stranded,
    for (final id in (pendingIds ?? '').split(','))
      if (id.isNotEmpty) '${here[1]}/$id/Documents',
  };
  final moved = <String, String>{};
  final destinations = <String>{};
  final ambiguous = <String>{};
  final eligible = <String, String>{};
  final candidates = sources.intersection(owners);
  final vanished = candidates.where((p) => !Directory(p).existsSync()).toSet();
  late final diskRoot = Directory(docs).resolveSymbolicLinksSync();
  for (final r in rows) {
    final old = r['path'] as String;
    final match = sibling.firstMatch(normalized(old));
    if (match == null || !candidates.contains(match[1])) continue;
    // A build-32 marker that has lost its source only justifies recovering
    // files affected by the known tag-write failure.
    if (match[1] == inferred &&
        inferred != stranded &&
        prior != null &&
        r['written_rev'] as int <= 1) {
      continue;
    }
    final relative = match[3]!;
    if (relative.split('/').any((p) => p.isEmpty || p == '.' || p == '..')) {
      continue;
    }
    // A previous app container can still exist while iOS finishes an update.
    // Remember it for retry, but never claim an inferred root that still exists.
    if (!vanished.contains(match[1]) && match[1] == inferred) continue;
    eligible[old] = match[2]!;
    if (!vanished.contains(match[1])) continue;
    final dest = '$docs/$relative';
    if (paths.contains(normalized(dest)) ||
        !_sameFile(File(dest), '$diskRoot/$relative', r)) {
      continue;
    }
    if (!destinations.add(dest)) ambiguous.add(dest);
    moved[old] = dest;
  }
  moved.removeWhere((_, dest) => ambiguous.contains(dest));
  // Verify the whole stranded set before writing any reference. Keep the
  // earlier completion marker untouched if a file is locked or identity is
  // ambiguous, so that another open can retry.
  if (stranded != null && moved.length != rows.length) return;
  if (inferred != null &&
      prior != null &&
      eligible.isNotEmpty &&
      moved.isEmpty) {
    // Nothing corroborated this legacy owner. Leave its marker for a retry.
    return;
  }
  // Keep the exact owners of unfinished paths across subsequent launches
  // and updates. Never infer a different owner just because it is left alone.
  final pending = {
    for (final e in eligible.entries)
      if (!moved.containsKey(e.key)) e.value,
  }.toList()..sort();
  final nextPending = pending.join(',');
  if (moved.isEmpty && prior == documents && pendingIds == nextPending) return;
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
    db.execute(
      'INSERT OR REPLACE INTO catalogue_meta(key,value) VALUES(?,?),(?,?)',
      [key, documents, pendingKey, nextPending],
    );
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
        file.resolveSymbolicLinksSync() != canonicalPath) {
      return false;
    }
    final rev = row['written_rev'] as int;
    final mtime = row['mtime'];
    // Downloads and tag edits record File.lastModifiedSync(), which has
    // whole-second precision on Darwin. The scanner records stat.modified.
    late final modified = file.lastModifiedSync();
    final indexed =
        stat.size == row['size'] &&
        (stat.modified.microsecondsSinceEpoch / 1e6 == mtime ||
            (rev == 1 && modified.microsecondsSinceEpoch / 1e6 == mtime));
    // meta.apply can change the size but records the new write time.
    final edited = rev > 1 && modified.millisecondsSinceEpoch / 1000 == mtime;
    if (!indexed && !edited) return false;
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
    final route = record['autoplay_route'];
    for (final rows in [
      record['queue'],
      record['autoplay_held'],
      if (route is Map) ...[route['rows'], route['held']],
    ]) {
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
