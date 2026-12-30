import 'package:sqlite3/sqlite3.dart';

import '../core/db_worker.dart';
import '../core/py_text.dart';
import '../stream/stream_path.dart';
import 'catalogue_sync.dart';
import 'grey_songs.dart';
import 'library_compat.dart';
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

  /// The playlist's songs, including any whose track has gone from the
  /// library (the Flet count includes them too).
  final int trackCount;

  /// The rows whose track is still in the library, on this phone or on
  /// another device: what the playlist plays and shows. [trackCount] minus
  /// these are missing.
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

/// The songs of playlist `p` that only other devices have a file of.
const _away =
    'FROM playlist_entries e JOIN songs s ON s.id = e.song_id '
    'WHERE e.playlist_id = p.id '
    'AND EXISTS (SELECT 1 FROM files f WHERE f.song_id = e.song_id) '
    'AND NOT EXISTS (SELECT 1 FROM files f JOIN locations l '
    'ON l.id = f.location_id WHERE f.song_id = e.song_id AND l.uid = '
    "(SELECT value FROM catalogue_meta WHERE key = 'self_location'))";

/// db_manager's order: `name` (A–Z, NOCASE) or anything else (newest
/// first).
DbJob<List<PlaylistRow>> allPlaylistsJob(String sortMode) => (db) {
  final order = sortMode == 'name'
      ? 'p.name COLLATE NOCASE ASC'
      : 'p.created DESC';
  return [
    for (final r in db.select('''
            SELECT p.id, p.name, p.created, p.color, p.smart AS rule,
                   COUNT(pt.track_path) AS track_count,
                   COUNT(t.path) AS present, TOTAL(t.duration) AS seconds,
                   (SELECT COUNT(*) FROM playlist_missing m
                     WHERE m.playlist_id = p.id) AS gone,
                   (SELECT COUNT(*) $_away) AS away,
                   (SELECT TOTAL(s.duration) $_away) AS away_seconds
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
        trackCount:
            (r['track_count'] as int) + (r['gone'] as int) + (r['away'] as int),
        present: (r['present'] as int) + (r['away'] as int),
        seconds: ((r['seconds'] as num) + (r['away_seconds'] as num))
            .toDouble(),
        rule: r['rule'] as String?,
      ),
  ];
};

/// `get_tracks_in_playlist`: INNER joins, so a row whose track is gone
/// doesn't show.
DbJob<List<Track>> tracksInPlaylistJob(int playlistId) =>
    (db) => [
      for (final r in db.select(
        '''
            SELECT t.id, t.path, t.title, t.duration, t.format, t.track_num,
                   t.added_date, t.bitrate, t.album_id,
                   al.title AS album, $shownArtist AS artist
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

/// The name is taken by another playlist (NOCASE): the same refusal the
/// Flet table's UNIQUE gave, with the same words, which the screens show.
class PlaylistNameTaken implements Exception {
  const PlaylistNameTaken();
  @override
  String toString() => 'UNIQUE constraint failed: playlists.name';
}

void _checkName(Database db, String name, {int? except}) {
  final r = db.select(
    'SELECT 1 FROM playlists WHERE name = ? COLLATE NOCASE '
    'AND (? IS NULL OR id != ?)',
    [name, except, except],
  );
  if (r.isNotEmpty) throw const PlaylistNameTaken();
}

/// The playlist as the phone plays it: every song that has a file somewhere,
/// in the playlist's own order, those here and those streamed
/// (`Track.onPhone`).
DbJob<List<Track>> songsInPlaylistJob(int playlistId) => (db) {
  final here = tracksInPlaylistJob(playlistId)(db);
  final away = [
    for (final t in greyInPlaylistJob(playlistId)(db))
      if (t.place != 'Nowhere') t,
  ];
  if (away.isEmpty) return here;
  final byPath = {for (final t in here) t.path: t};
  final bySong = {for (final t in away) -t.id: t};
  return [
    for (final r in db.select(
      'SELECT e.song_id, (SELECT f.path FROM files f '
      'WHERE f.song_id = e.song_id AND f.location_id = ? '
      'ORDER BY f.id LIMIT 1) AS path '
      'FROM playlist_entries e WHERE e.playlist_id = ? '
      'ORDER BY e.position, e.id',
      [phoneLocation(db), playlistId],
    ))
      ?byPath[r['path']] ?? bySong[r['song_id']],
  ];
};

/// The song named by [path]: that of the file at this phone, or the one
/// streamed (`song:<uid>`); or null.
int? _songAt(Database db, String path) {
  if (streamedSong(path) case final uid?) {
    final r = db.select('SELECT id FROM songs WHERE uid = ?', [uid]);
    return r.isEmpty ? null : r.first['id'] as int;
  }
  final r = db.select(
    'SELECT song_id FROM files WHERE location_id = ? AND path = ?',
    [phoneLocation(db), path],
  );
  return r.isEmpty ? null : r.first['song_id'] as int;
}

int _newPlaylist(Database db, String name, String? color, String? smart) {
  db.execute(
    'INSERT INTO playlists (uid, name, color, smart, created) '
    "VALUES (?, ?, ?, ?, CAST(strftime('%s','now') AS INTEGER))",
    [catalogueOf(db).newUid(), name, color, smart],
  );
  return db.lastInsertRowId;
}

/// The entries of [playlistId], in order.
List<({int id, int song, double position})> _entries(
  Database db,
  int playlistId,
) => [
  for (final r in db.select(
    'SELECT id, song_id, position FROM playlist_entries '
    'WHERE playlist_id = ? ORDER BY position, id',
    [playlistId],
  ))
    (
      id: r['id'] as int,
      song: r['song_id'] as int,
      position: (r['position'] as num).toDouble(),
    ),
];

void _addEntry(Database db, int playlistId, int song, double position) {
  db.execute(
    'INSERT INTO playlist_entries (uid, playlist_id, song_id, position) '
    'VALUES (?, ?, ?, ?)',
    [catalogueOf(db).newUid(), playlistId, song, position],
  );
}

/// `create_playlist`: the name stripped. Throws on a name clash (NOCASE),
/// with the Flet table's message.
DbJob<int> createPlaylistJob(String name) => (db) {
  final n = pyStrip(name);
  _checkName(db, n);
  return _newPlaylist(db, n, null, null);
};

/// `add_track_to_playlist` for each path in turn (Flet's loop), in one
/// transaction: each song goes after the last; one already there is
/// ignored. A path the library has no file for is kept aside
/// (`playlist_missing`) and comes back to its song when a file turns up.
DbJob<void> addTracksToPlaylistJob(int playlistId, List<String> paths) =>
    (db) => _transaction(db, () {
      for (final p in paths) {
        final song = _songAt(db, p);
        final there = song == null
            ? db.select(
                'SELECT 1 FROM playlist_missing WHERE playlist_id = ? '
                'AND path = ?',
                [playlistId, p],
              )
            : db.select(
                'SELECT 1 FROM playlist_entries WHERE playlist_id = ? '
                'AND song_id = ?',
                [playlistId, song],
              );
        if (there.isNotEmpty) continue;
        // A streamed song that is gone has no file to wait for.
        if (song == null && streamedSong(p) != null) continue;
        final last = db.select(
          'SELECT MAX(position) AS p FROM ('
          'SELECT position FROM playlist_entries WHERE playlist_id = ?1 '
          'UNION ALL SELECT position FROM playlist_missing '
          'WHERE playlist_id = ?1)',
          [playlistId],
        ).first['p'];
        final at = last == null ? 0.0 : (last as num) + 1.0;
        if (song == null) {
          db.execute(
            'INSERT INTO playlist_missing (playlist_id, path, position) '
            'VALUES (?, ?, ?)',
            [playlistId, p, at],
          );
        } else {
          _addEntry(db, playlistId, song, at);
        }
      }
    });

DbJob<void> removeTrackFromPlaylistJob(int playlistId, String path) =>
    (db) => _removeSong(db, playlistId, path);

void _removeSong(Database db, int playlistId, String path) => db.execute(
  'DELETE FROM playlist_entries WHERE playlist_id = ? AND song_id = ?',
  [playlistId, _songAt(db, path)],
);

/// `move_playlist_track`: [from] and [to] are positions in the playlist as
/// shown. The moved entry takes a position between its new neighbours, so a
/// move is one entry's change; the others keep theirs.
DbJob<void> movePlaylistTrackJob(int playlistId, int from, int to) =>
    (db) => _transaction(db, () {
      // As shown: the entries whose song has a file here.
      final shown = [
        for (final r in db.select(
          'SELECT e.id, e.position FROM playlist_entries e '
          'WHERE e.playlist_id = ? AND EXISTS (SELECT 1 FROM files f '
          'WHERE f.song_id = e.song_id AND f.location_id = ?) '
          'ORDER BY e.position, e.id',
          [playlistId, phoneLocation(db)],
        ))
          (id: r['id'] as int, position: (r['position'] as num).toDouble()),
      ];
      if (shown.isEmpty) return;
      final f = from.clamp(0, shown.length - 1);
      final t = to.clamp(0, shown.length);
      final item = shown.removeAt(f);
      final at = t > shown.length ? shown.length : t;
      final before = at > 0 ? shown[at - 1].position : null;
      final after = at < shown.length ? shown[at].position : null;
      final double position;
      if (before != null && after != null) {
        position = (before + after) / 2;
      } else if (before != null) {
        position = before + 1;
      } else if (after != null) {
        position = after - 1;
      } else {
        return;
      }
      if (position == item.position) return;
      db.execute('UPDATE playlist_entries SET position = ? WHERE id = ?', [
        position,
        item.id,
      ]);
    });

/// `update_playlist`: an empty or null [name] or [color] is left as it is.
/// The name is not stripped (Flet's editor doesn't). Throws on a name clash.
DbJob<void> updatePlaylistJob(int playlistId, {String? name, String? color}) =>
    (db) => _transaction(db, () {
      if (name != null && name.isNotEmpty) {
        _checkName(db, name, except: playlistId);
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

/// `delete_playlist`: its entries go by ON DELETE CASCADE (the connection
/// has foreign keys on, as Python's does).
DbJob<void> deletePlaylistJob(int playlistId) =>
    (db) => db.execute('DELETE FROM playlists WHERE id = ?', [playlistId]);

/// The Mac companion's reorder: [paths] first (those still in the
/// playlist), then the rest in their order. Only entries whose place
/// changed are written.
DbJob<void> reorderPlaylistJob(int playlistId, List<String> paths) =>
    (db) => _transaction(db, () {
      final have = _entries(db, playlistId);
      final bySong = {for (final e in have) e.song: e};
      final seen = <int>{};
      final order = [
        for (final p in paths)
          if (_songAt(db, p) case final song?)
            if (bySong.containsKey(song) && seen.add(song)) bySong[song]!,
        for (final e in have)
          if (!seen.contains(e.song)) e,
      ];
      for (var i = 0; i < order.length; i++) {
        if (order[i].position == i.toDouble()) continue;
        db.execute('UPDATE playlist_entries SET position = ? WHERE id = ?', [
          i.toDouble(),
          order[i].id,
        ]);
      }
    });

void _transaction(Database db, void Function() body) {
  db.execute('BEGIN IMMEDIATE');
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
/// library/smart_playlists.dart), kept in `playlists.smart`. A playlist with
/// a rule still keeps its songs as entries: the rule only says how to
/// refill them, so everything that reads playlists (the Mac, the assistant)
/// works unchanged.
///
/// [rule] null makes it a plain playlist again.
DbJob<void> setPlaylistRuleJob(int playlistId, String? rule) =>
    (db) => db.execute('UPDATE playlists SET smart = ? WHERE id = ?', [
      rule,
      playlistId,
    ]);

/// One playlist row (as [allPlaylistsJob] lists it), or null when gone.
DbJob<PlaylistRow?> playlistJob(int playlistId) => (db) {
  for (final p in allPlaylistsJob('date')(db)) {
    if (p.id == playlistId) return p;
  }
  return null;
};

/// The playlist's rows kept from before the library knew songs, whose file
/// has left the phone, in order (a path the playlist waits for).
DbJob<List<String>> missingPlaylistPathsJob(int playlistId) =>
    (db) => [
      for (final r in db.select(
        'SELECT path FROM playlist_missing WHERE playlist_id = ? '
        'ORDER BY position, path',
        [playlistId],
      ))
        r['path'] as String,
    ];

/// Drop those rows.
DbJob<void> removeMissingFromPlaylistJob(int playlistId) =>
    (db) => db.execute('DELETE FROM playlist_missing WHERE playlist_id = ?', [
      playlistId,
    ]);

/// Remove several rows at once.
DbJob<void> removeTracksFromPlaylistJob(int playlistId, List<String> paths) =>
    (db) => _transaction(db, () {
      for (final p in paths) {
        _removeSong(db, playlistId, p);
      }
    });

/// The playlist becomes exactly [paths], in that order (a smart playlist
/// refilled). Nothing is written when it already is, so the Mac's change
/// log only moves on a real change. Returns whether anything changed.
DbJob<bool> replacePlaylistTracksJob(int playlistId, List<String> paths) =>
    (db) {
      final seen = <int>{};
      final want = [
        for (final p in paths)
          if (_songAt(db, p) case final song?)
            if (seen.add(song)) song,
      ];
      final have = [for (final e in _entries(db, playlistId)) e.song];
      if (_sameList(have, want)) return false;
      _transaction(db, () {
        db.execute('DELETE FROM playlist_entries WHERE playlist_id = ?', [
          playlistId,
        ]);
        for (var i = 0; i < want.length; i++) {
          _addEntry(db, playlistId, want[i], i.toDouble());
        }
      });
      return true;
    };

/// A copy of [playlistId] called [name]: its colour and every entry, in
/// order (the rule is not copied, so a copy of a smart playlist is a plain
/// one you can edit). Returns the new id; throws on a name clash.
DbJob<int> duplicatePlaylistJob(int playlistId, String name) => (db) {
  late int id;
  _transaction(db, () {
    final n = pyStrip(name);
    _checkName(db, n);
    final color = db.select('SELECT color FROM playlists WHERE id = ?', [
      playlistId,
    ]);
    id = _newPlaylist(
      db,
      n,
      color.isEmpty ? null : color.first['color'] as String?,
      null,
    );
    for (final e in _entries(db, playlistId)) {
      _addEntry(db, id, e.song, e.position);
    }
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
                   al.title AS album, $shownArtist AS artist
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

bool _sameList(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
