import 'catalogue.dart';

/// What [importPhoneLibrary] did.
typedef ImportResult = ({
  int files,
  int songs,
  int removed,
  int plays,
  int orphanPlays,
});

/// Brings a 3.x phone library (the path-keyed `tracks`/`albums`/`artists`
/// and `playback_history` tables in the same database) into the catalogue,
/// at the phone's location: [locationUid], or this database's own
/// ([Catalogue.selfLocation]) when null.
///
/// Additive and repeatable: the old tables are left as they are (they still
/// drive the phone's features until each moves over), and a second run only
/// adds tracks and history rows that are new since the last, and drops files
/// whose track is gone (their songs and plays stay). So the phone can run it
/// on every start until its scanner writes the catalogue itself.
///
/// The old tables keep one artist per track (album artist, else artist) and
/// no composer, ISRC or disc, so imported songs hold guesses. Their files
/// carry origin `3x`: the first scan that reads one replaces the guesses with
/// its real tags (see [Catalogue.addFile]), and nothing is ever written into
/// such a file before that. Nothing is proposed during import either: two
/// imported copies disagreeing only shows the guesses.
///
/// Plays whose track is no longer in the library ([ImportResult.orphanPlays])
/// stay only in `playback_history`. A play's source is `jarvis` when it was
/// seeded by Jarvis; the 3.x phone recorded nothing else about it.
///
/// [backupTo]: on the first import, the database is copied there first
/// (`VACUUM INTO`); it must not exist. Must not be called inside a
/// transaction.
ImportResult importPhoneLibrary(
  Catalogue cat, {
  String? locationUid,
  required String name,
  String? backupTo,
}) {
  final db = cat.db;
  bool has(String table) => db.select(
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
    [table],
  ).isNotEmpty;
  if (!has('tracks') || !has('albums') || !has('artists')) {
    return (files: 0, songs: 0, removed: 0, plays: 0, orphanPlays: 0);
  }
  String? meta(String k) {
    final r = db.select('SELECT value FROM catalogue_meta WHERE key = ?', [k]);
    return r.isEmpty ? null : r.first['value'] as String?;
  }

  void setMeta(String k, Object v) => db.execute(
    'INSERT OR REPLACE INTO catalogue_meta (key, value) VALUES (?, ?)',
    [k, '$v'],
  );

  if (backupTo != null && meta('imported_3x') == null) {
    db.execute('VACUUM INTO ?', [backupTo]);
  }

  db.execute('BEGIN');
  try {
    final loc = locationUid == null
        ? cat.selfLocation(kind: 'phone', name: name)
        : cat.ensureLocation(uid: locationUid, kind: 'phone', name: name);
    final device =
        db.select('SELECT uid FROM locations WHERE id = ?', [loc]).first['uid']
            as String;
    final songsBefore =
        db.select('SELECT COUNT(*) AS n FROM songs').first['n'] as int;

    // Files whose track is gone.
    final gone = db.select(
      'SELECT f.id FROM files f LEFT JOIN tracks t ON t.path = f.path '
      'WHERE f.location_id = ? AND t.id IS NULL',
      [loc],
    );
    for (final r in gone) {
      cat.removeFile(r['id'] as int);
    }

    final rows = db.select(
      'SELECT t.path, t.title, t.track_num, t.duration, t.format, t.added_date, '
      // The tag only means something when an alias redirects it.
      "${has('artist_aliases') ? "CASE WHEN EXISTS (SELECT 1 FROM artist_aliases l WHERE l.alias = t.artist_tag COLLATE NOCASE) THEN t.artist_tag END" : 't.artist_tag'} AS artist_tag, "
      't.bitrate, al.title AS album, al.year, al.genre, '
      'ar.name AS artist FROM tracks t '
      'JOIN albums al ON al.id = t.album_id JOIN artists ar ON ar.id = al.artist_id '
      'LEFT JOIN files f ON f.location_id = ? AND f.path = t.path '
      'WHERE f.id IS NULL ORDER BY t.id',
      [loc],
    );
    for (final r in rows) {
      final album = r['album'] as String?;
      final artist = (r['artist_tag'] as String?) ?? r['artist'] as String?;
      final dur = (r['duration'] as num?)?.toDouble();
      final br = (r['bitrate'] as num?)?.toInt();
      final added = cat.addFile(
        loc,
        r['path'] as String,
        tags: {
          'title': r['title'],
          // The scanner's placeholders aren't names.
          'artist': artist == 'Unknown Artist' ? null : artist,
          'album': album == 'Unknown Album' ? null : album,
          'track_no': r['track_num'],
          'year': r['year'],
          'genre': r['genre'],
        },
        facts: FileFacts(
          codec: r['format'] as String?,
          bitrate: br == null || br <= 0 ? null : br,
          duration: dur == null || dur <= 0 ? null : dur,
        ),
        added: (r['added_date'] as num?)?.toDouble(),
        origin: '3x',
      );
      // Nothing is rewritten because of an import.
      final rev = cat.song(added.songId)!['meta_rev'] as int;
      cat.markWritten(added.fileId, rev);
    }

    var plays = 0, orphans = 0;
    if (has('playback_history')) {
      final cols = {
        for (final c in db.select('PRAGMA table_info(playback_history)'))
          c['name'] as String,
      };
      final since = int.tryParse(meta('history_rowid') ?? '') ?? 0;
      final hist = db.select(
        'SELECT h.rowid AS rid, h.played_at, h.event, h.seed_path, '
        '${cols.contains('listened_s') ? 'h.listened_s' : 'NULL AS listened_s'}, '
        'f.song_id FROM playback_history h '
        'LEFT JOIN files f ON f.location_id = ? AND f.path = h.track_path '
        'WHERE h.rowid > ? ORDER BY h.rowid',
        [loc, since],
      );
      var last = since;
      for (final h in hist) {
        last = h['rid'] as int;
        final songId = h['song_id'] as int?;
        if (songId == null) {
          orphans++;
          continue;
        }
        cat.recordPlay(
          songId,
          at: (h['played_at'] as num).toDouble(),
          event: h['event'] as String,
          seconds: (h['listened_s'] as num?)?.toDouble(),
          source: h['seed_path'] == null ? null : 'jarvis',
          device: device,
        );
        plays += db.updatedRows; // 0 when it was already there
      }
      setMeta('history_rowid', last);
    }

    if (meta('imported_3x') == null) setMeta('imported_3x', Catalogue.now());
    final songsAfter =
        db.select('SELECT COUNT(*) AS n FROM songs').first['n'] as int;
    db.execute('COMMIT');
    return (
      files: rows.length,
      songs: songsAfter - songsBefore,
      removed: gone.length,
      plays: plays,
      orphanPlays: orphans,
    );
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
}
