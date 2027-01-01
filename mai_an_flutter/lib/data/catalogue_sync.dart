import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/adopt.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/db_worker.dart';
import '../stream/stream_path.dart' show streamPath, streamedSong;
import 'library_compat.dart';
import 'library_sync_jobs.dart' show songUidAtJob;
import 'library_schema.dart'
    show kGeometryVersion, createLookupTables, migrateLibrary, recountPlays;
import 'metadata_queries.dart' show moveArtistFacts, rejectAliasPairJob;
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
  // A library made at schema 2 never went through the Flet migration that
  // marks which geometry its coordinates are from, and without the mark no
  // station opens. Only this app writes there: they are the current one's.
  if (db.select('PRAGMA user_version').first.values.first == 0) {
    db.execute('PRAGMA user_version = $kGeometryVersion');
  }
  compactCatalogue(db);
  createLookupTables(db);
  moveArtistFacts(db);
  final current = libraryCompatIsCurrent(db);
  installLibraryCompat(db);
  if (adopted != null || !current) rebuildLibraryCompat(db);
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
  db.execute('BEGIN IMMEDIATE');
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
    return {'reviews': reviewList(cat), 'proposals': proposalList(cat)};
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

// ── Filling in what songs lack (5.3; core `song_match`) ──

/// The device that does it for the household instead of this phone: its name,
/// whether it is switched on there, whether somebody [picked] it, whether it
/// is a computer (which can be asked how far it is) and when it was last
/// [seen]. Null when none does.
typedef FactsElsewhere = ({
  String name,
  bool on,
  bool picked,
  bool computer,
  DateTime? seen,
});

FactsElsewhere? factsElsewhereJob(Database db) {
  final d = fillsInstead(db, self: syncEngineOf(db).deviceUid, willing: false);
  return d == null
      ? null
      : (
          name: d.name,
          on: d.can.contains(DeviceCan.facts),
          picked: factsPick(db).uid != null,
          computer: !d.isPhone,
          seen: d.seen,
        );
}

/// Who may do it and who was picked (core `factsWho`).
Map<String, Object?> factsWhoJob(Database db) =>
    factsWho(db, self: syncEngineOf(db).deviceUid);

/// [uid] does it from now on; null: whichever fits.
DbJob<bool> pickFactsJob(String? uid) => (db) {
  final e = syncEngineOf(db);
  return pickFacts(e.cat, self: e.deviceUid, uid: uid);
};

/// This phone's record says that it can, and whether it is [on] here.
DbJob<bool> sayFactsJob(bool on) => (db) {
  final e = syncEngineOf(db);
  return sayFacts(e.cat, self: e.deviceUid, on: on);
};

/// The next songs to look up, at most [limit]. Not those that only lack an id
/// nobody sees: that isn't worth a phone's battery, and comes by itself with
/// anything else a song is looked up for. With [since] only songs added after
/// that.
DbJob<List<SongQuery>> songsToFillJob(int limit, {DateTime? since}) =>
    (db) => songsToFill(db, limit: limit, ids: false, since: since);

/// Does what a lookup came to.
DbJob<int> applyFillJob(FillPlan plan) =>
    (db) => applyFill(catalogueOf(db), plan);

/// Takes back of what was filled in what [body] asks (core `undoAsked`).
DbJob<int?> undoAskedJob(Map<String, Object?> body) =>
    (db) => undoAsked(catalogueOf(db), body);

/// How far it is ([fillCounts]), the newest ones filled in (`recent`), the
/// what waits for a person (`offers`), covers and pictures found (`art`) and what was found of artists
/// (`artistFacts`).
Map<String, Object?> factsStatusJob(Database db) {
  catalogueOf(db);
  return {
    ...fillCounts(db, ids: false),
    'recent': recentFills(db, limit: 200),
    'art': foundArt(db, limit: 200),
    'artistFacts': foundArtists(db, limit: 200),
    'offers': factOffers(db, limit: 200),
  };
}

/// Fills in what a person picked of what sources offered.
DbJob<bool> takeOfferJob(String uid, String field, Object? value) =>
    (db) => takeOffer(catalogueOf(db), uid, field, value);

/// [field] of song [uid] stays blank.
DbJob<bool> leaveOfferJob(String uid, String field) =>
    (db) => leaveOffer(db, uid, field);

// ── The Edit of a song, album, artist or playlist (5.3; core `edit.dart`) ──

const _editTables = {
  EditKind.song: 'songs',
  EditKind.album: 'albums',
  EditKind.artist: 'artists',
  EditKind.playlist: 'playlists',
};

/// What the Edit of row [id], or of the one called [uid], shows ([Edits.read]);
/// null when there is nothing to edit.
DbJob<Map<String, Object?>?> readEditJob(
  EditKind kind, {
  int? id,
  String? uid,
}) => (db) {
  final edits = Edits(catalogueOf(db));
  final of =
      uid ??
      db.select('SELECT uid FROM ${_editTables[kind]} WHERE id = ?', [
            id,
          ]).firstOrNull?['uid']
          as String?;
  return of == null ? null : edits.read(kind, of);
};

/// Does what the person changed; false when it isn't there any more.
DbJob<bool> applyEditJob(
  EditKind kind,
  String uid,
  Map<String, Object?> changes,
  PictureChange? picture,
) => (db) {
  final edits = Edits(catalogueOf(db), author: 'phone');
  final name = edits.read(kind, uid)?['name'];
  final now = edits.apply(kind, uid, changes, picture: picture);
  if (changes['part'] case final List<Object?> apart) {
    // Somebody else: not offered as the same one again.
    for (final a in apart) {
      rejectAliasPairJob('$a', '$name')(db);
    }
  }
  return now != null;
};

/// How many songs were looked up here, how many there are, and whether the
/// household has a computer, which then does the asking.
({int looked, int songs, bool computer}) factsAskJob(Database db) => (
  looked: songsLooked(db),
  songs: db.select('SELECT COUNT(*) FROM songs').first.columnAt(0) as int,
  computer: computerAsks(db, self: syncEngineOf(db).deviceUid),
);

// ── Covers and artists' pictures the library keeps (5.3; core `art.dart`) ──

DbJob<List<CoverCheck>> coversToCheckJob(Set<String> skip) => (db) {
  syncEngineOf(db); // whose files are this phone's
  return coversToCheck(db, skip: skip);
};

DbJob<bool> keepFileCoverJob(CoverCheck c, ArtPicture? p) =>
    (db) => keepFileCover(catalogueOf(db), c, p);

void allCoversCheckedJob(Database db) => allCoversChecked(db);

/// The library's cover of the row at [path] (a file here, or a streamed
/// song), or null.
DbJob<LibraryArt?> libraryCoverJob(String path) => (db) {
  final uid = streamedSong(path) ?? songUidAtJob(db, path);
  return uid == null ? null : coverOfSong(db, uid);
};

List<CoveredAlbum> coveredAlbumsJob(Database db) =>
    coveredAlbums(db, small: true);

DbJob<Uint8List?> artThumbJob(String hash) =>
    (db) => artThumb(db, hash);

/// The pictures there are (row → hash) of artists and of playlists, the songs
/// with a cover of their own (their paths here), and a mark that changes with
/// the covers.
typedef LibraryArtNow = ({
  Map<int, String> artists,
  Map<int, String> playlists,
  Set<String> alone,
  String covers,
});

LibraryArtNow libraryArtJob(Database db) {
  Map<int, String> of(String table, String column) => {
    for (final r in db.select(
      'SELECT x.id, aw.hash FROM $table x '
      'JOIN artwork aw ON aw.hash = x.$column WHERE aw.thumb IS NOT NULL',
    ))
      r['id'] as int: r['hash'] as String,
  };
  // Another picture in place of one that was there counts too.
  String mark(String table) => db
      .select(
        'SELECT COUNT(*) AS n, TOTAL(1.0 * x.id * aw.rowid) AS sum '
        'FROM $table x JOIN artwork aw ON aw.hash = x.artwork '
        'WHERE aw.thumb IS NOT NULL',
      )
      .first
      .values
      .join('/');
  return (
    artists: of('artists', 'picture'),
    playlists: of('playlists', 'artwork'),
    alone: {
      for (final r in db.select(
        'SELECT s.uid, f.path FROM songs s LEFT JOIN files f '
        'ON f.song_id = s.id AND f.location_id = ? WHERE s.artwork IS NOT NULL',
        [phoneLocation(db)],
      )) ...[streamPath(r['uid'] as String), ?(r['path'] as String?)],
    },
    covers: '${mark('albums')}:${mark('songs')}',
  );
}
