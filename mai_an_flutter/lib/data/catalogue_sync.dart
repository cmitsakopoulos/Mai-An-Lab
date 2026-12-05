import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/adopt.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/db_worker.dart';
import 'library_compat.dart';
import 'library_schema.dart'
    show createLookupTables, migrateLibrary, recountPlays;
import 'scan_writes.dart';

/// The phone's writes to the song catalogue (mai_an_core), in the phone's
/// `library.db`. Every job here runs on the database isolate, inside or
/// beside the scanner's own writes.
///
/// Since 4.5 the catalogue is the library: scans, edits and removals write
/// songs and files here, and the Flet names the app still reads
/// (library_compat.dart) are views over them.

/// The phone's location name until the link names it (2.5).
const kPhoneLocationName = 'This phone';

final _cats = Expando<Catalogue>('catalogue');
final _locs = Expando<int>('phone location');

/// The catalogue of [db] with sync attached (4.5): its triggers log what this
/// phone writes, and the first time they log what is already there.
Catalogue catalogueOf(Database db) => _cats[db] ??= _attached(db);

Catalogue _attached(Database db) {
  final cat = Catalogue(db);
  SyncEngine.attach(cat, deviceKind: 'phone');
  // An earlier 4.5 build stamped this phone's plays with its location uid;
  // sync only takes plays with no device as its own.
  final loc = cat.selfLocation(kind: 'phone', name: kPhoneLocationName);
  cat.claimPlays(
    db.select('SELECT uid FROM locations WHERE id = ?', [loc]).first['uid']
        as String,
  );
  return cat;
}

/// The sync engine of [db]'s catalogue.
SyncEngine syncEngineOf(Database db) => catalogueOf(db).sync! as SyncEngine;

int phoneLocation(Database db) => _locs[db] ??= catalogueOf(
  db,
).selfLocation(kind: 'phone', name: kPhoneLocationName);

/// The catalogue is the library now (4.5): a failure is logged and goes on
/// to fail the scan or edit it rides on, so the two never disagree.
void _guard(String what, void Function() body) {
  try {
    body();
  } catch (e, st) {
    debugPrint('Catalogue: $what failed: $e\n$st');
    rethrow;
  }
}

/// What a start-up did to the library file.
typedef LibraryOpened = ({AdoptResult? adopted});

/// At start-up, before the companion log is installed (so it logs the
/// catalogue's changes too): the library at schema 2, with the Flet names
/// the app still reads over it (library_compat.dart).
///
/// - A library already at schema 2 only gets its views and triggers made
///   again.
/// - A new one is made at schema 2 directly.
/// - A Flet library (3.x, or 4.x with its catalogue beside it) is adopted:
///   copied to `<db>.before-4.5` first, then moved into schema 2 in one
///   transaction, checked, and rolled back if anything is off, in which case
///   this throws and the file is as it was.
LibraryOpened openLibraryJob(Database db, String dbPath) {
  try {
    db.execute('PRAGMA journal_mode = WAL');
    db.execute('PRAGMA synchronous = NORMAL');
  } on SqliteException {
    db.execute('PRAGMA journal_mode = DELETE');
  }
  db.execute('PRAGMA foreign_keys = ON');
  db.execute('PRAGMA cache_size = -65536'); // 64 MB page cache

  AdoptResult? adopted;
  final schema2 = libraryIsSchema2(db);
  if (!schema2 &&
      db
          .select(
            "SELECT 1 FROM sqlite_master WHERE type = 'table' "
            "AND name = 'tracks'",
          )
          .isNotEmpty) {
    // The Flet schema, current, and its play counts right, as adoption reads
    // them.
    migrateLibrary(db);
    recountPlays(db);
    final backup = '$dbPath.before-4.5';
    adopted = adoptFletLibrary(
      db,
      name: kPhoneLocationName,
      // Only when there is a library worth keeping, and never over a copy.
      backupTo:
          dbPath.isNotEmpty &&
              dbPath != ':memory:' &&
              !File(backup).existsSync() &&
              db.select('SELECT 1 FROM tracks LIMIT 1').isNotEmpty
          ? backup
          : null,
    );
    if (adopted != null) {
      debugPrint(
        'Library: adopted ${adopted.files} files (${adopted.songs} songs), '
        '${adopted.plays} plays, ${adopted.entries} playlist entries',
      );
    }
  }
  catalogueOf(db); // schema 2 for a library that has none yet
  createLookupTables(db);
  final hadCompat = db
      .select(
        "SELECT 1 FROM sqlite_master WHERE type = 'view' AND name = 'tracks'",
      )
      .isNotEmpty;
  installLibraryCompat(db);
  if (adopted != null || !hadCompat) rebuildLibraryCompat(db);
  return (adopted: adopted);
}

/// The tags of a track whose reader gave no catalogue fields (a test's, or
/// an older scanner's): what its columns say.
Map<String, Object?> _guessedTags(ScannedTrack t) {
  final out = <String, Object?>{
    'title': t.title,
    'artist': t.artist,
    'album': t.album,
    'year': t.year,
    'genre': t.genre,
    'track_no': t.trackNum,
  };
  out.removeWhere((_, v) => v == null || (v is String && v.trim().isEmpty));
  return out;
}

/// The scanner read these files: each joins (or makes) its song.
void catalogueScanned(Database db, List<ScannedTrack> tracks) =>
    _guard('scan', () {
      final cat = catalogueOf(db);
      final loc = phoneLocation(db);
      for (final t in tracks) {
        // A file with no title tag is named for its file, as the scanner
        // names it ([ScannedTrack.title]).
        final tags = t.songTags.isNotEmpty
            ? {
                ...t.songTags,
                if ('${t.songTags['title'] ?? ''}'.trim().isEmpty)
                  'title': t.title,
              }
            : _guessedTags(t);
        cat.addFile(
          loc,
          t.path,
          tags: tags,
          facts:
              t.facts ??
              FileFacts(
                codec: t.format,
                bitrate: t.bitrate > 0 ? t.bitrate.round() : null,
                duration: t.duration > 0 ? t.duration : null,
              ),
          added: t.addedDate,
          songUid: t.songUid,
        );
      }
    });

int catalogueUnreadCountJob(Database db) {
  try {
    return db.select(
          "SELECT COUNT(*) AS n FROM files WHERE location_id = ? "
          "AND origin = '3x'",
          [phoneLocation(db)],
        ).first['n']
        as int;
  } on SqliteException {
    return 0;
  }
}

List<String> catalogueUnreadJob(Database db, int limit) {
  try {
    return catalogueOf(db).unreadImports(phoneLocation(db), limit: limit);
  } on SqliteException {
    return const [];
  }
}

/// [read] are the tags of [paths] the reader could read; the rest have
/// none worth keeping (or are unreadable), so their guesses stay and they
/// count as read.
void catalogueReadImportsJob(
  Database db,
  List<String> paths,
  List<ScannedTrack> read,
) => _guard('read imports', () {
  db.execute('BEGIN');
  try {
    catalogueScanned(db, read);
    final cat = catalogueOf(db);
    final loc = phoneLocation(db);
    final got = {for (final t in read) t.path};
    for (final p in paths) {
      if (!got.contains(p)) cat.addFile(loc, p);
    }
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
});

/// These files are gone from the phone.
void catalogueRemoved(Database db, List<String> paths) => _guard('remove', () {
  final cat = catalogueOf(db);
  final loc = phoneLocation(db);
  for (final p in paths) {
    cat.removePath(loc, p);
  }
});

/// The song whose file is at [path] is deleted from the library (4.5):
/// every device drops it, with its plays and its places in playlists, and
/// passes over its own files of it from then on (so no scan brings the song
/// back). A path the catalogue doesn't know does nothing. Files on disk are
/// never touched.
void catalogueSongDeleted(Database db, String path) =>
    _guard('delete song', () {
      final cat = catalogueOf(db);
      final f = cat.fileAt(phoneLocation(db), path);
      if (f != null) cat.removeSong(f.songId, forget: true);
    });

/// Delete from library (4.5) for a song this phone has no file of: by its
/// uid. Other devices pass over their files of it from then on (D6).
void catalogueSongUidDeleted(Database db, String uid) =>
    _guard('delete song', () {
      final cat = catalogueOf(db);
      final id = cat.songIdByUid(uid);
      if (id != null) cat.removeSong(id, forget: true);
    });

/// The app wrote these tags into the files itself (the metadata editor):
/// an edit of each song, and those files are current with it.
void catalogueEdited(Database db, List<TrackMetadataPatch> patches) =>
    _guard('edit', () {
      final cat = catalogueOf(db);
      final loc = phoneLocation(db);
      for (final p in patches) {
        final changes = p.songChanges;
        if (changes == null || changes.isEmpty) continue;
        final f = cat.fileAt(loc, p.path);
        if (f == null) continue;
        final rev = cat.editSong(f.songId, changes, author: p.author);
        if (p.fileWritten) cat.markWritten(f.fileId, rev);
      }
    });

// ── Tag projection (4.0 step 2.7) ──

/// A stale file on the phone, with the song its tags should show.
typedef StaleFile = ({int id, String path, Map<String, Object?> song});

/// What rewriting one file came to: written at `rev` with its new size and
/// time, or an error.
typedef Projected = ({
  int id,
  int rev,
  int? size,
  double? mtime,
  String? error,
});

/// Up to [limit] of the phone's files whose tags are behind their songs (a
/// merge, a turned-down proposal), after file id [afterId].
List<StaleFile> catalogueStaleJob(Database db, int afterId, int limit) {
  try {
    final cat = catalogueOf(db);
    return [
      for (final r in cat.staleFiles(
        locationId: phoneLocation(db),
        afterId: afterId,
        limit: limit,
      ))
        if (cat.song(r['song_id'] as int) case final s?)
          (id: r['id'] as int, path: r['path'] as String, song: s),
    ];
  } on SqliteException {
    return const [];
  }
}

/// Rewrites [files] from their songs (no database: runs in a helper
/// isolate). A format that can't be tagged, or a file that can't be
/// rewritten intact, is left alone and reported.
List<Projected> projectFilesBatch(List<StaleFile> files) => [
  for (final f in files)
    () {
      final rev = f.song['meta_rev'] as int;
      try {
        final w = projectFile(f.path, f.song);
        return (id: f.id, rev: rev, size: w.size, mtime: w.mtime, error: null);
      } catch (e) {
        return (
          id: f.id,
          rev: rev,
          size: null,
          mtime: null,
          error: e is FormatException ? e.message : '$e',
        );
      }
    }(),
];

/// The files rewritten in [done] are current with their songs.
void catalogueProjectedJob(Database db, List<Projected> done) =>
    _guard('projected', () {
      final cat = catalogueOf(db);
      for (final d in done) {
        if (d.error == null) {
          cat.markWritten(d.id, d.rev, size: d.size, mtime: d.mtime);
        }
      }
    });

// ── What waits for the listener (4.0 step 2.8) ──

/// The phone's unsure matches and proposals, for the Mac's Library & Files
/// page: `{reviews, proposals}` (see core `reviewList`, `proposalList`).
Map<String, Object?> catalogueInboxJob(Database db) {
  try {
    final cat = catalogueOf(db);
    return {
      'reviews': reviewList(cat),
      'proposals': proposalList(cat, phoneLocation: phoneLocation(db)),
    };
  } on SqliteException {
    return {'reviews': const [], 'proposals': const []};
  }
}

/// Settles review [id]: [same] merges the file's song into the one it
/// might be, else they stay apart. False when there's no such open review.
///
/// A merge moves plays from one song to the other, which the change log
/// can't carry (it sends plays by history row, once): a new epoch makes the
/// Mac fetch the whole library again, so it doesn't keep the merged-away
/// song's plays (the gap noted in 2.5).
DbJob<bool> catalogueReviewJob(int id, bool same) => (db) {
  final cat = catalogueOf(db);
  final r = db.select(
    "SELECT * FROM match_review WHERE id = ? AND state = 'open'",
    [id],
  );
  if (r.isEmpty) return false;
  if (!same) {
    cat.keepApart(id);
    return true;
  }
  final f = db.select('SELECT song_id FROM files WHERE id = ?', [
    r.first['file_id'],
  ]);
  if (f.isEmpty) return false;
  cat.mergeSongs(
    r.first['song_id'] as int,
    f.first['song_id'] as int,
    author: 'phone',
  );
  return true;
};

/// Settles proposals [ids]: [accept] applies each to its song (its files
/// are rewritten after the next scan); otherwise the file that made it is
/// rewritten from the song. Returns how many were open.
DbJob<int> catalogueSettleJob(List<int> ids, bool accept) => (db) {
  final cat = catalogueOf(db);
  var n = 0;
  for (final id in ids) {
    final open = db.select(
      "SELECT 1 FROM proposals WHERE id = ? AND state = 'open'",
      [id],
    );
    if (open.isEmpty) continue;
    if (accept) {
      cat.acceptProposal(id, author: 'phone');
    } else {
      cat.rejectProposal(id);
    }
    n++;
  }
  return n;
};
