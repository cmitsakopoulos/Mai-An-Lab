import 'package:sqlite3/sqlite3.dart';

import '../core/db_worker.dart';
import '../core/py_text.dart';
import 'library_repository.dart';

/// db_manager's playlist methods (`get_all_playlists`,
/// `get_tracks_in_playlist`, `create_playlist`, `add_track_to_playlist`,
/// `remove_track_from_playlist`, `move_playlist_track`, `update_playlist`,
/// `delete_playlist`), with its SQL, golden-tested against Python's output
/// (tool/export_playlist_goldens.py, test/playlists_test.dart).
///
/// Search runs in memory (BrowseController), as for the other views, so the
/// `LIKE` half of `get_all_playlists` isn't here.

class PlaylistRow {
  const PlaylistRow({
    required this.id,
    required this.name,
    required this.created,
    required this.color,
    required this.trackCount,
    int? present,
    this.seconds = 0,
    this.rule,
  }) : present = present ?? trackCount;

  final int id;
  final String? name;
  final int? created;

  /// `#RRGGBB` from the playlist editor, or null (the default orange).
  final String? color;

  /// `COUNT(pt.track_path)`: playlist_tracks rows, including any whose track
  /// has gone from the library (the Flet count includes them too).
  final int trackCount;

  /// The rows whose track is still in the library: what the playlist plays
  /// and shows. [trackCount] minus these are missing.
  final int present;
  int get missing => trackCount - present;

  /// Total length of the present tracks, in seconds.
  final double seconds;

  /// A smart playlist's rule (`playlist_rules.rule`, JSON), or null.
  final String? rule;
  bool get isSmart => rule != null;

  /// library.py `_playlist_row`: `name or "Untitled Playlist"`.
  String get displayName =>
      (name == null || name!.isEmpty) ? 'Untitled Playlist' : name!;
}

/// db_manager's order: `name` (A–Z, NOCASE) or anything else (newest
/// first).
DbJob<List<PlaylistRow>> allPlaylistsJob(String sortMode) => (db) {
  final order = sortMode == 'name'
      ? 'p.name COLLATE NOCASE ASC'
      : 'p.created DESC';
  final rules = _hasRules(db);
  return [
    for (final r in db.select('''
            SELECT p.id, p.name, p.created, p.color, COUNT(pt.track_path) AS track_count,
                   COUNT(t.path) AS present, TOTAL(t.duration) AS seconds,
                   ${rules ? '(SELECT rule FROM playlist_rules r WHERE r.playlist_id = p.id)' : 'NULL'} AS rule
            FROM playlists p
            LEFT JOIN playlist_tracks pt ON pt.playlist_id = p.id
            LEFT JOIN tracks t ON t.path = pt.track_path
            GROUP BY p.id
            ORDER BY $order
        '''))
      PlaylistRow(
        id: r['id'] as int,
        name: r['name'] as String?,
        created: r['created'] as int?,
        color: r['color'] as String?,
        trackCount: r['track_count'] as int,
        present: r['present'] as int,
        seconds: (r['seconds'] as num).toDouble(),
        rule: r['rule'] as String?,
      ),
  ];
};

bool _hasRules(Database db) => db
    .select(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' "
      "AND name = 'playlist_rules'",
    )
    .isNotEmpty;

/// `get_tracks_in_playlist`: INNER joins, so a row whose track is gone
/// doesn't show.
DbJob<List<Track>> tracksInPlaylistJob(int playlistId) =>
    (db) => [
      for (final r in db.select(
        '''
            SELECT t.id, t.path, t.title, t.duration, t.format, t.track_num,
                   t.added_date, t.bitrate, t.album_id, al.artist_id,
                   al.title AS album, ar.name AS artist
            FROM playlist_tracks pt
            JOIN tracks t  ON t.path    = pt.track_path
            JOIN albums al ON al.id     = t.album_id
            JOIN artists ar ON ar.id    = al.artist_id
            WHERE pt.playlist_id = ?
            ORDER BY pt.order_index ASC
        ''',
        [playlistId],
      ))
        trackFromRow(r),
    ];

/// `create_playlist`: the name stripped. Throws on a name clash (NOCASE
/// UNIQUE), with SQLite's message, as Python's IntegrityError has.
DbJob<int> createPlaylistJob(String name) => (db) {
  db.execute('INSERT INTO playlists (name) VALUES (?)', [pyStrip(name)]);
  return db.lastInsertRowId;
};

/// `add_track_to_playlist` for each path in turn (Flet's loop), in one
/// transaction: each goes at the next order_index; one already there is
/// ignored.
DbJob<void> addTracksToPlaylistJob(int playlistId, List<String> paths) =>
    (db) => _transaction(db, () {
      for (final p in paths) {
        final next =
            db.select(
                  'SELECT COALESCE(MAX(order_index), -1) + 1 AS next_idx '
                  'FROM playlist_tracks WHERE playlist_id = ?',
                  [playlistId],
                ).first['next_idx']
                as int;
        db.execute(
          'INSERT OR IGNORE INTO playlist_tracks '
          '(playlist_id, track_path, order_index) VALUES (?, ?, ?)',
          [playlistId, p, next],
        );
      }
    });

DbJob<void> removeTrackFromPlaylistJob(int playlistId, String path) =>
    (db) => db.execute(
      'DELETE FROM playlist_tracks WHERE playlist_id = ? AND track_path = ?',
      [playlistId, path],
    );

/// `move_playlist_track`: [from] and [to] are positions in the playlist as
/// shown. Rows whose track is gone are dropped first, then the indices are
/// clamped and every row renumbered.
DbJob<void> movePlaylistTrackJob(int playlistId, int from, int to) =>
    (db) => _transaction(db, () {
      db.execute(
        'DELETE FROM playlist_tracks '
        'WHERE playlist_id = ? '
        'AND track_path NOT IN (SELECT path FROM tracks)',
        [playlistId],
      );
      final paths = [
        for (final r in db.select(
          'SELECT track_path FROM playlist_tracks '
          'WHERE playlist_id = ? ORDER BY order_index ASC',
          [playlistId],
        ))
          r['track_path'] as String,
      ];
      if (paths.isEmpty) return;
      final f = from.clamp(0, paths.length - 1);
      final t = to.clamp(0, paths.length);
      final item = paths.removeAt(f);
      paths.insert(t > paths.length ? paths.length : t, item);
      for (var i = 0; i < paths.length; i++) {
        db.execute(
          'UPDATE playlist_tracks SET order_index = ? '
          'WHERE playlist_id = ? AND track_path = ?',
          [i, playlistId, paths[i]],
        );
      }
    });

/// `update_playlist`: an empty or null [name] or [color] is left as it is.
/// The name is not stripped (Flet's editor doesn't). Throws on a name clash.
DbJob<void> updatePlaylistJob(int playlistId, {String? name, String? color}) =>
    (db) => _transaction(db, () {
      if (name != null && name.isNotEmpty) {
        db.execute('UPDATE playlists SET name = ? WHERE id = ?', [
          name,
          playlistId,
        ]);
      }
      if (color != null && color.isNotEmpty) {
        db.execute('UPDATE playlists SET color = ? WHERE id = ?', [
          color,
          playlistId,
        ]);
      }
    });

/// `delete_playlist`: its playlist_tracks rows go by ON DELETE CASCADE
/// (the connection has foreign keys on, as Python's does).
DbJob<void> deletePlaylistJob(int playlistId) =>
    (db) => db.execute('DELETE FROM playlists WHERE id = ?', [playlistId]);

/// The Mac companion's reorder: [paths] first (those still in the
/// playlist), then the rest in their order; every row renumbered.
DbJob<void> reorderPlaylistJob(int playlistId, List<String> paths) =>
    (db) => _transaction(db, () {
      final have = [
        for (final r in db.select(
          'SELECT track_path FROM playlist_tracks '
          'WHERE playlist_id = ? ORDER BY order_index ASC',
          [playlistId],
        ))
          r['track_path'] as String,
      ];
      final there = have.toSet();
      final seen = <String>{};
      final order = [
        for (final p in paths)
          if (there.contains(p) && seen.add(p)) p,
        for (final p in have)
          if (!seen.contains(p)) p,
      ];
      for (var i = 0; i < order.length; i++) {
        db.execute(
          'UPDATE playlist_tracks SET order_index = ? '
          'WHERE playlist_id = ? AND track_path = ?',
          [i, playlistId, order[i]],
        );
      }
    });

void _transaction(Database db, void Function() body) {
  db.execute('BEGIN');
  try {
    body();
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
}

// ── the port's own playlist features (not in db_manager) ───────────────────

/// Smart playlists' rules: one JSON rule per playlist (see
/// library/smart_playlists.dart). The port's own table, outside the Python
/// schema the golden tests compare, so it is created after
/// `migrateLibrary`, like the companion log. A playlist with a rule still
/// keeps its tracks in `playlist_tracks`: the rule only says how to refill
/// them, so everything that reads playlists (the Mac, the assistant) works
/// unchanged.
void installPlaylistRules(Database db) {
  db.execute('''
    CREATE TABLE IF NOT EXISTS playlist_rules (
      playlist_id INTEGER PRIMARY KEY
                  REFERENCES playlists(id) ON DELETE CASCADE,
      rule        TEXT NOT NULL,
      refreshed   INTEGER
    )
  ''');
}

/// The rule for [playlistId], or null (also on a library without the
/// table). [rule] null makes it a plain playlist again.
DbJob<void> setPlaylistRuleJob(int playlistId, String? rule) => (db) {
  if (rule == null) {
    if (_hasRules(db)) {
      db.execute('DELETE FROM playlist_rules WHERE playlist_id = ?', [
        playlistId,
      ]);
    }
    return;
  }
  db.execute(
    'INSERT INTO playlist_rules (playlist_id, rule, refreshed) '
    "VALUES (?, ?, CAST(strftime('%s','now') AS INTEGER)) "
    'ON CONFLICT(playlist_id) DO UPDATE SET rule = excluded.rule',
    [playlistId, rule],
  );
};

/// One playlist row (as [allPlaylistsJob] lists it), or null when gone.
DbJob<PlaylistRow?> playlistJob(int playlistId) => (db) {
  for (final p in allPlaylistsJob('date')(db)) {
    if (p.id == playlistId) return p;
  }
  return null;
};

/// The playlist's rows whose track has left the library, in order.
DbJob<List<String>> missingPlaylistPathsJob(int playlistId) =>
    (db) => [
      for (final r in db.select(
        'SELECT track_path FROM playlist_tracks '
        'WHERE playlist_id = ? '
        'AND track_path NOT IN (SELECT path FROM tracks) '
        'ORDER BY order_index ASC',
        [playlistId],
      ))
        r['track_path'] as String,
    ];

/// Drop the rows whose track has left the library.
DbJob<void> removeMissingFromPlaylistJob(int playlistId) =>
    (db) => db.execute(
      'DELETE FROM playlist_tracks WHERE playlist_id = ? '
      'AND track_path NOT IN (SELECT path FROM tracks)',
      [playlistId],
    );

/// Remove several rows at once.
DbJob<void> removeTracksFromPlaylistJob(int playlistId, List<String> paths) =>
    (db) => _transaction(db, () {
      final stmt = db.prepare(
        'DELETE FROM playlist_tracks WHERE playlist_id = ? AND track_path = ?',
      );
      try {
        for (final p in paths) {
          stmt.execute([playlistId, p]);
        }
      } finally {
        stmt.close();
      }
    });

/// The playlist becomes exactly [paths], in that order (a smart playlist
/// refilled). Nothing is written when it already is, so the Mac's change
/// log only moves on a real change. Returns whether anything changed.
DbJob<bool> replacePlaylistTracksJob(int playlistId, List<String> paths) =>
    (db) {
      final have = [
        for (final r in db.select(
          'SELECT track_path FROM playlist_tracks '
          'WHERE playlist_id = ? ORDER BY order_index ASC',
          [playlistId],
        ))
          r['track_path'] as String,
      ];
      final seen = <String>{};
      final want = [
        for (final p in paths)
          if (seen.add(p)) p,
      ];
      var changed = false;
      _transaction(db, () {
        if (_hasRules(db)) {
          db.execute(
            'UPDATE playlist_rules '
            "SET refreshed = CAST(strftime('%s','now') AS INTEGER) "
            'WHERE playlist_id = ?',
            [playlistId],
          );
        }
        if (_listEquals(have, want)) return;
        changed = true;
        db.execute('DELETE FROM playlist_tracks WHERE playlist_id = ?', [
          playlistId,
        ]);
        final stmt = db.prepare(
          'INSERT INTO playlist_tracks (playlist_id, track_path, order_index) '
          'VALUES (?, ?, ?)',
        );
        try {
          for (var i = 0; i < want.length; i++) {
            stmt.execute([playlistId, want[i], i]);
          }
        } finally {
          stmt.close();
        }
      });
      return changed;
    };

/// A copy of [playlistId] called [name]: its colour and every row, in
/// order (the rule is not copied, so a copy of a smart playlist is a plain
/// one you can edit). Returns the new id; throws on a name clash.
DbJob<int> duplicatePlaylistJob(int playlistId, String name) => (db) {
  late int id;
  _transaction(db, () {
    db.execute(
      'INSERT INTO playlists (name, color) '
      'SELECT ?, color FROM playlists WHERE id = ?',
      [pyStrip(name), playlistId],
    );
    id = db.lastInsertRowId;
    db.execute(
      'INSERT INTO playlist_tracks (playlist_id, track_path, order_index) '
      'SELECT ?, track_path, order_index FROM playlist_tracks '
      'WHERE playlist_id = ?',
      [id, playlistId],
    );
  });
  return id;
};

/// A name not taken yet: [base], else "[base] 2", "[base] 3", …
DbJob<String> freePlaylistNameJob(String base) => (db) {
  final taken = {
    for (final r in db.select('SELECT name FROM playlists'))
      (r['name'] as String? ?? '').toLowerCase(),
  };
  final b = pyStrip(base).isEmpty ? 'Playlist' : pyStrip(base);
  if (!taken.contains(b.toLowerCase())) return b;
  for (var n = 2; ; n++) {
    final c = '$b $n';
    if (!taken.contains(c.toLowerCase())) return c;
  }
};

/// Up to [perPlaylist] tracks from different albums of each playlist, in
/// playlist order: what its cover mosaic is made of.
DbJob<Map<int, List<Track>>> playlistCoverTracksJob({int perPlaylist = 4}) =>
    (db) {
      final out = <int, List<Track>>{};
      final albums = <int, Set<int>>{};
      for (final r in db.select('''
            SELECT pt.playlist_id AS pid, t.id, t.path, t.title, t.duration,
                   t.format, t.track_num, t.added_date, t.bitrate, t.album_id,
                   al.artist_id, al.title AS album, ar.name AS artist
            FROM playlist_tracks pt
            JOIN tracks t  ON t.path = pt.track_path
            JOIN albums al ON al.id  = t.album_id
            JOIN artists ar ON ar.id = al.artist_id
            ORDER BY pt.playlist_id, pt.order_index ASC
        ''')) {
        final pid = r['pid'] as int;
        final list = out[pid] ??= [];
        if (list.length >= perPlaylist) continue;
        if (!(albums[pid] ??= {}).add(r['album_id'] as int)) continue;
        list.add(trackFromRow(r));
      }
      return out;
    };

// ── smart playlist sources ─────────────────────────────────────────────────

/// Most listened first (`play_counts.count`, real listens only), ties by
/// the latest listen.
DbJob<List<String>> mostPlayedPathsJob(int limit) =>
    (db) => [
      for (final r in db.select(
        'SELECT pc.track_path AS p FROM play_counts pc '
        'JOIN tracks t ON t.path = pc.track_path '
        'WHERE pc.count > 0 '
        'ORDER BY pc.count DESC, pc.last_played DESC LIMIT ?',
        [limit],
      ))
        r['p'] as String,
    ];

/// Newest in the library first.
DbJob<List<String>> recentlyAddedPathsJob(int limit) =>
    (db) => [
      for (final r in db.select(
        'SELECT path AS p FROM tracks '
        'ORDER BY added_date DESC, id DESC LIMIT ?',
        [limit],
      ))
        r['p'] as String,
    ];

/// Never listened to (no count, or 0), newest in the library first.
DbJob<List<String>> neverPlayedPathsJob(int limit) =>
    (db) => [
      for (final r in db.select(
        'SELECT t.path AS p FROM tracks t '
        'LEFT JOIN play_counts pc ON pc.track_path = t.path '
        'WHERE COALESCE(pc.count, 0) = 0 '
        'ORDER BY t.added_date DESC, t.id DESC LIMIT ?',
        [limit],
      ))
        r['p'] as String,
    ];

/// Listened to most recently (a listen, not a skip), newest first.
DbJob<List<String>> recentlyPlayedPathsJob(int limit) =>
    (db) => [
      for (final r in db.select(
        'SELECT h.track_path AS p, MAX(h.played_at) AS at '
        'FROM playback_history h JOIN tracks t ON t.path = h.track_path '
        "WHERE h.event = 'completed' "
        'GROUP BY h.track_path ORDER BY at DESC LIMIT ?',
        [limit],
      ))
        r['p'] as String,
    ];

bool _listEquals(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
