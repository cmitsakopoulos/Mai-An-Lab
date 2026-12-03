import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/import_3x.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/db_worker.dart';
import 'companion_log.dart';
import 'scan_writes.dart';

/// Keeps the 4.0 song catalogue (mai_an_core) in step with the phone's
/// path-keyed library, in the same `library.db`. Every job here runs on the
/// database isolate, inside or beside the scanner's own writes.
///
/// The catalogue is new and the old tables still drive the app, so a
/// catalogue failure is logged and never fails the scan or edit it rides
/// on: the old tables stay right, and the next start's import catches up.

/// The phone's location name until the link names it (2.5).
const kPhoneLocationName = 'This phone';

final _cats = Expando<Catalogue>('catalogue');
final _locs = Expando<int>('phone location');

Catalogue catalogueOf(Database db) => _cats[db] ??= Catalogue(db);

int phoneLocation(Database db) => _locs[db] ??= catalogueOf(
  db,
).selfLocation(kind: 'phone', name: kPhoneLocationName);

void _guard(String what, void Function() body) {
  try {
    body();
  } catch (e, st) {
    debugPrint('Catalogue: $what failed: $e\n$st');
  }
}

/// At start-up, before the companion log is installed (so it logs the
/// catalogue's changes too): the catalogue's tables.
void ensureCatalogueJob(Database db) => _guard('schema', () => catalogueOf(db));

/// At start-up: the catalogue's tables, then anything in the old tables it
/// doesn't have yet (all of it, the first time: a 3.x library). The first
/// import copies the database to `<db>.before-4.0` first.
ImportResult? openCatalogueJob(Database db, String dbPath) {
  ImportResult? out;
  _guard('import', () {
    final backup = '$dbPath.before-4.0';
    final cat = catalogueOf(db);
    final first = db
        .select("SELECT 1 FROM catalogue_meta WHERE key = 'imported_3x'")
        .isEmpty;
    out = importPhoneLibrary(
      cat,
      name: kPhoneLocationName,
      // Only when there is a library worth keeping, and never over a copy.
      backupTo:
          first &&
              dbPath.isNotEmpty &&
              dbPath != ':memory:' &&
              !File(backup).existsSync() &&
              db.select('SELECT 1 FROM tracks LIMIT 1').isNotEmpty
          ? backup
          : null,
    );
    // The first import logged every song and file: rather than make the
    // Mac page through that, it resyncs once, with the songs.
    if (first && out!.files > 0) renewCompanionEpoch(db);
    if (out!.files > 0 || out!.plays > 0) {
      debugPrint(
        'Catalogue: imported ${out!.files} files (${out!.songs} songs), '
        '${out!.plays} plays; ${out!.orphanPlays} plays of tracks no '
        'longer here stay in the history only',
      );
    }
  });
  return out;
}

/// The scanner read these files: each joins (or makes) its song.
void catalogueScanned(Database db, List<ScannedTrack> tracks) =>
    _guard('scan', () {
      final cat = catalogueOf(db);
      final loc = phoneLocation(db);
      for (final t in tracks) {
        cat.addFile(
          loc,
          t.path,
          tags: t.songTags.isNotEmpty
              ? t.songTags
              : {'title': t.title, 'album': t.album, 'year': t.year},
          facts:
              t.facts ??
              FileFacts(
                codec: t.format,
                bitrate: t.bitrate > 0 ? t.bitrate.round() : null,
                duration: t.duration > 0 ? t.duration : null,
              ),
          added: t.addedDate,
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

/// A listen the ledger recorded, as a play of the file's song. Same time
/// and event as its `playback_history` row, so the start-up import's rerun
/// of the history finds it already there.
void cataloguePlayed(
  Database db,
  String path,
  int at,
  String event,
  double seconds,
  String? source,
) => _guard('play', () {
  final cat = catalogueOf(db);
  final loc = phoneLocation(db);
  final f = cat.fileAt(loc, path);
  if (f == null) return;
  final uid =
      db.select('SELECT uid FROM locations WHERE id = ?', [loc]).first['uid']
          as String;
  cat.recordPlay(
    f.songId,
    at: at.toDouble(),
    event: event,
    seconds: seconds,
    source: source,
    device: uid,
  );
});

/// These files are gone from the phone.
void catalogueRemoved(Database db, List<String> paths) => _guard('remove', () {
  final cat = catalogueOf(db);
  final loc = phoneLocation(db);
  for (final p in paths) {
    cat.removePath(loc, p);
  }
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
  renewCompanionEpoch(db);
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
