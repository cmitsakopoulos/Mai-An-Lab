import 'dart:io';

import 'catalogue.dart';
import 'fingerprint.dart';
import 'safe_path.dart';
import 'scan_tags.dart';
import 'tinytag.dart';

/// How a scan of a location went.
class LocationScanResult {
  /// Files read, by [Catalogue.addFile] outcome, plus `unreadable`.
  final outcomes = <String, int>{};

  /// Files on disk unchanged since the last scan (not read again).
  int unchanged = 0;

  /// Files gone from the location since the last scan.
  int removed = 0;

  /// Files passed over because their song was deleted from the library.
  int ignored = 0;

  /// The location's folder wasn't there, or couldn't be read (an unplugged
  /// drive): nothing was changed.
  bool offline = false;

  int get read => outcomes.values.fold(0, (a, b) => a + b);

  Map<String, Object?> toJson() => {
    'read': read,
    'unchanged': unchanged,
    'removed': removed,
    'ignored': ignored,
    'offline': offline,
    'outcomes': outcomes,
  };
}

/// Where a scan is: [done] of [total] files on disk looked at.
typedef ScanProgress = void Function(int done, int total, String? path);

/// The audio files the catalogue takes, by lower-case extension.
const kAudioExtensions = {
  '.mp3',
  '.flac',
  '.m4a',
  '.mp4',
  '.aac',
  '.ogg',
  '.oga',
  '.opus',
  '.wav',
  '.aif',
  '.aiff',
  '.aifc',
  '.wma',
};

/// Scans the folder of location [locationId] (its `root`) into [cat].
///
/// Paths are kept relative to the root, so a drive that mounts elsewhere,
/// or a folder that moves, keeps its files. A file whose size and
/// modification time haven't changed isn't read again. New and changed
/// files are read with the core tag reader and fingerprinted with
/// [fingerprint] when given (`fpcalc`), then matched by [Catalogue.addFile]:
/// a copy of a known song joins it, an unsure one waits for review. Files
/// gone from disk leave the catalogue (their songs stay), but not those in
/// a folder that couldn't be read. Hidden folders and files are skipped.
///
/// A drive that isn't mounted can leave its folder behind, empty. [away] is
/// asked when none of the known files is there: true, and the location is
/// offline and keeps its files, as when its folder is missing.
///
/// Writes go in batches of [batch] files, each one transaction, so a
/// large first scan doesn't hold one transaction for minutes. [songHints]
/// names the song of files this device knows it asked for (relative path →
/// song uid): a file with no `MAIAN_SONG` tag of its own joins that song
/// with no matching, the same as a tagged one; one already scanned as
/// another song (by a scan that ran before the hint) is moved to it. [cancelled]
/// is checked between files: a cancelled scan keeps what it wrote and
/// removes nothing. Must not be called inside a transaction.
LocationScanResult scanLocation(
  Catalogue cat,
  int locationId, {
  Fingerprinter? fingerprint,
  ScanProgress? onProgress,
  bool Function()? cancelled,
  int batch = 100,
  Map<String, String> songHints = const {},
  bool Function()? away,
}) {
  final db = cat.db;
  final out = LocationScanResult();
  final loc = db.select('SELECT root FROM locations WHERE id = ?', [
    locationId,
  ]);
  if (loc.isEmpty) throw StateError('No location $locationId');
  final root = loc.first['root'] as String?;
  LocationScanResult offline() {
    cat.setOnline(locationId, false);
    return out..offline = true;
  }

  if (root == null || !Directory(root).existsSync()) return offline();
  final base = root.endsWith('/') ? root : '$root/';

  final disk = <String, File>{};
  // Folders that couldn't be read, relative to the root: nothing is known
  // of the files in them.
  final unread = <String>[];
  void walk(Directory d) {
    final List<FileSystemEntity> kids;
    try {
      kids = d.listSync(followLinks: false);
    } on FileSystemException {
      // Skip it, keep going.
      unread.add(d.path == root ? '' : '${d.path.substring(base.length)}/');
      return;
    }
    for (final e in kids) {
      final name = e.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
      if (name.startsWith('.')) continue;
      if (e is Directory) {
        walk(e);
      } else if (e is File) {
        final dot = name.lastIndexOf('.');
        if (dot <= 0) continue;
        if (!kAudioExtensions.contains(name.substring(dot).toLowerCase())) {
          continue;
        }
        disk[e.path.substring(base.length)] = e;
      }
    }
  }

  walk(Directory(root));
  if (unread.contains('')) return offline();
  bool unseen(String rel) => unread.any(rel.startsWith);

  final known = <String, ({int? size, double? mtime})>{
    for (final r in db.select(
      'SELECT path, size, mtime, ${Catalogue.maybeFlacWhere} AS again '
      'FROM files WHERE location_id = ?',
      [locationId],
    ))
      r['path'] as String: (
        size: r['size'] as int?,
        // Read again: it may be FLAC that an older version took for AAC.
        mtime: r['again'] == 1 ? null : (r['mtime'] as num?)?.toDouble(),
      ),
  };

  if (!known.keys.any(disk.containsKey) && (away?.call() ?? false)) {
    return offline();
  }

  // Files of songs deleted from the library: passed over while unchanged;
  // one that changed or left is no longer on the list.
  final ignored = cat.ignoredAt(locationId);
  final unignore = <String>[];
  final rehome = <String>{};

  final paths = disk.keys.toList()..sort();
  var done = 0;
  var stopped = false;
  // Read outside any transaction (tags, and fpcalc decoding audio, are the
  // slow part), then written [batch] at a time, so other writers to the
  // database (the phone's link) never wait long.
  final ready = <(String, Map<String, Object?>, FileFacts, String?)>[];
  void flush() {
    if (ready.isEmpty) return;
    db.execute('BEGIN IMMEDIATE');
    try {
      for (final (rel, tags, facts, uid) in ready) {
        if (rehome.remove(rel)) cat.releaseFile(locationId, rel);
        final r = cat.addFile(
          locationId,
          rel,
          tags: tags,
          facts: facts,
          songUid: uid,
        );
        out.outcomes[r.outcome] = (out.outcomes[r.outcome] ?? 0) + 1;
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    ready.clear();
  }

  void unreadable() =>
      out.outcomes['unreadable'] = (out.outcomes['unreadable'] ?? 0) + 1;

  for (final rel in paths) {
    if (cancelled?.call() ?? false) {
      stopped = true;
      break;
    }
    final f = disk[rel]!;
    onProgress?.call(done++, paths.length, rel);
    final FileStat st;
    try {
      st = f.statSync();
    } on FileSystemException {
      continue;
    }
    final mtime = st.modified.millisecondsSinceEpoch / 1000;
    final k = known[rel];
    // A file this device asked for, read by a scan that ran before it knew
    // (the hint came while that scan was going): it is let go of the song
    // that scan gave it, and read again as the song it is.
    final hint = songHints[rel];
    final misplaced =
        k != null &&
        hint != null &&
        cat.songIdByUid(hint) != null &&
        cat.fileAt(locationId, rel)?.songId != cat.songIdByUid(hint);
    if (misplaced) {
      rehome.add(rel);
    } else if (k != null && k.size == st.size && k.mtime == mtime) {
      out.unchanged++;
      continue;
    }
    final gone = ignored[rel];
    if (k == null && gone != null) {
      if (Catalogue.sameIgnored(gone, size: st.size, mtime: mtime)) {
        out.ignored++;
        continue;
      }
      unignore.add(rel);
    }
    final codec = rel.substring(rel.lastIndexOf('.') + 1).toUpperCase();
    final TinyTag tag;
    try {
      tag = TinyTag.get(f.path);
    } catch (_) {
      // Not audio after all, or damaged: left out (and tried again on the
      // next scan), never a nameless song.
      unreadable();
      continue;
    }
    final facts = fileFactsOf(tag, codec: codec, mtime: mtime);
    final tags = songTagsOf(tag);
    // Nothing to hear and nothing said: a stray file with an audio name.
    if (facts.duration == null && tags.isEmpty) {
      unreadable();
      continue;
    }
    // Untitled: the file's name, as the phone's scanner does.
    if (!tags.containsKey('title')) {
      final name = rel.substring(rel.lastIndexOf('/') + 1);
      tags['title'] = name.substring(0, name.lastIndexOf('.'));
    }
    ready.add((
      rel,
      tags,
      FileFacts(
        codec: facts.codec,
        bitrate: facts.bitrate,
        sampleRate: facts.sampleRate,
        bitDepth: facts.bitDepth,
        channels: facts.channels,
        size: st.size,
        mtime: mtime,
        duration: facts.duration,
        fingerprint: fingerprint?.call(f.path),
      ),
      songUidOf(tag) ?? songHints[rel],
    ));
    if (ready.length >= batch) flush();
  }
  flush();
  if (!stopped) {
    for (final p in ignored.keys) {
      if (!disk.containsKey(p) && !unseen(p)) unignore.add(p);
    }
  }
  if (unignore.isNotEmpty) cat.unignore(locationId, unignore);
  if (!stopped) {
    db.execute('BEGIN IMMEDIATE');
    try {
      for (final p in known.keys) {
        if (disk.containsKey(p) || unseen(p)) continue;
        cat.removePath(locationId, p);
        out.removed++;
      }
      cat.setOnline(locationId, true);
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }
  onProgress?.call(done, paths.length, null);
  return out;
}

/// The file's full path on disk at a location with [root] (paths at Mac
/// locations are relative to it). Throws when [rel] would reach outside
/// [root]; for a path that came from elsewhere use [safePathAt].
String pathAt(String root, String rel) =>
    safePathAt(root, rel) ??
    (throw ArgumentError.value(rel, 'rel', 'outside $root'));
