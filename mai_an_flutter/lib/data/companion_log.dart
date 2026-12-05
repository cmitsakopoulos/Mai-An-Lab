import 'dart:math';

import 'package:sqlite3/sqlite3.dart';

/// The change log the Mac companion syncs from (COMPANION_V3_PLAN.md, 6b):
/// one row per changed key, written by triggers so no code path can forget
/// to. The Mac keeps a copy of the library, playlists and play history, and
/// asks for the rows after the last `seq` it has; the phone answers with
/// the current state of each key (see [companionDeltaJob]).
///
/// Kinds and keys:
/// - `track`: the path of a file at this phone. Song, album and artist edits
///   log every file they touch, because the Mac's rows carry the album and
///   artist names.
/// - `playlist`: the id. The whole playlist is resent, with its order.
/// - `play`: a play's id (append-only).
/// - `song`: a catalogue song's `uid` (mai_an_core `Catalogue`). A file
///   joining another song logs its path as `track`, since the track row
///   carries the song's uid (`u`).
///
/// Since 4.5 the triggers sit on the catalogue's own tables (files, songs,
/// albums, artists, playlists, playlist_entries, plays), and the rows are
/// read through the Flet-named views (library_compat.dart). The wire is
/// unchanged: this is the "old link" that keeps working until the new one
/// replaces it.
///
/// A re-edit moves the key to a new `seq`, so the log stays as small as
/// what changed. `companion_meta` holds the `epoch` (a random id; a new one
/// forces the Mac to resync) and `pruned` (the highest `seq` deleted after
/// a Mac acked it).
///
/// [installCompanionLog] runs after the library is at schema 2.

/// Past this many rows the log is dropped and a new epoch starts.
const kCompanionLogCap = 50000;

/// Delta rows per page.
const kCompanionPage = 500;

void installCompanionLog(Database db) {
  db.execute('BEGIN');
  try {
    db.execute('''
      CREATE TABLE IF NOT EXISTS companion_meta (
        key   TEXT PRIMARY KEY,
        value TEXT
      )
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS companion_changes (
        seq  INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL,
        key  TEXT NOT NULL,
        UNIQUE (kind, key)
      )
    ''');
    for (final t in _triggerNames) {
      db.execute('DROP TRIGGER IF EXISTS $t');
    }
    for (final sql in _triggers) {
      db.execute(sql);
    }
    if (_meta(db, 'epoch') == null) {
      _newEpoch(db);
    } else {
      _capLog(db);
    }
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
}

/// Forget the log and start a new epoch: the Mac resyncs in full. For
/// changes the triggers can't describe (a wipe, a VACUUM that renumbers
/// `playback_history`). A no-op where the log isn't installed.
void renewCompanionEpoch(Database db) {
  if (!_hasLog(db)) return;
  _newEpoch(db);
}

bool _hasLog(Database db) => db
    .select(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' "
      "AND name = 'companion_meta'",
    )
    .isNotEmpty;

void _newEpoch(Database db) {
  final r = Random.secure();
  final epoch = [
    for (var i = 0; i < 8; i++)
      r.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();
  db.execute('DELETE FROM companion_changes');
  _setMeta(db, 'epoch', epoch);
  // Everything up to here is gone: a Mac that has less must resync.
  _setMeta(db, 'pruned', '${_maxSeq(db)}');
}

void _capLog(Database db) {
  final n = db.select('SELECT COUNT(*) AS n FROM companion_changes').first['n'];
  if ((n as int) > kCompanionLogCap) _newEpoch(db);
}

String? _meta(Database db, String key) {
  final r = db.select('SELECT value FROM companion_meta WHERE key = ?', [key]);
  return r.isEmpty ? null : r.first['value'] as String?;
}

void _setMeta(Database db, String key, String value) => db.execute(
  'INSERT INTO companion_meta (key, value) VALUES (?, ?) '
  'ON CONFLICT (key) DO UPDATE SET value = excluded.value',
  [key, value],
);

/// The highest `seq` ever handed out (AUTOINCREMENT keeps it even after
/// the rows are deleted).
int _maxSeq(Database db) {
  final r = db.select(
    "SELECT seq FROM sqlite_sequence WHERE name = 'companion_changes'",
  );
  return r.isEmpty ? 0 : (r.first['seq'] as int? ?? 0);
}

/// `{epoch, seq, loc?}`: where the log stands, and the phone's catalogue
/// location uid (4.0), which the Mac files the phone's songs under.
Map<String, Object?> companionLogStateJob(Database db) {
  if (!_hasLog(db)) return const {};
  return {
    'epoch': _meta(db, 'epoch'),
    'seq': _maxSeq(db),
    'loc': ?selfLocationUid(db),
  };
}

/// Whether the 4.0 catalogue's tables are in this database.
bool hasCatalogue(Database db) =>
    db
        .select(
          "SELECT COUNT(*) AS n FROM sqlite_master WHERE type = 'table' "
          "AND name IN ('songs', 'files', 'locations', 'catalogue_meta', 'plays')",
        )
        .first['n'] ==
    5;

/// The phone's own catalogue location uid, or null before 4.0.
String? selfLocationUid(Database db) {
  if (!hasCatalogue(db)) return null;
  final r = db.select(
    "SELECT value FROM catalogue_meta WHERE key = 'self_location'",
  );
  return r.isEmpty ? null : r.first['value'] as String?;
}

const _selfLocationId =
    '(SELECT l.id FROM locations l WHERE l.uid = '
    "(SELECT value FROM catalogue_meta WHERE key = 'self_location'))";

/// The Mac holds everything up to [seq] of [epoch]: those rows can go.
void Function(Database) companionAckJob(String epoch, int seq) => (db) {
  if (!_hasLog(db) || _meta(db, 'epoch') != epoch) return;
  final top = _maxSeq(db);
  if (seq <= 0 || seq > top) return;
  db.execute('BEGIN');
  try {
    db.execute('DELETE FROM companion_changes WHERE seq <= ?', [seq]);
    final pruned = int.tryParse(_meta(db, 'pruned') ?? '') ?? 0;
    if (seq > pruned) _setMeta(db, 'pruned', '$seq');
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
};

/// The rows after [from] in [epoch], as the Mac applies them:
/// `{epoch, loc?, from, to, more, upserts: {tracks, playlists, plays,
/// songs}, deletes: {tracks, playlists, songs}}`, at most [limit] keys. `{resync: true, epoch,
/// seq}` when the Mac can't catch up from [from] (another epoch, or rows it
/// lacks were pruned); then it needs a full snapshot.
Map<String, Object?> Function(Database) companionDeltaJob(
  String epoch,
  int from, {
  int limit = kCompanionPage,
}) => (db) {
  if (!_hasLog(db)) return const {'resync': true};
  final mine = _meta(db, 'epoch');
  final top = _maxSeq(db);
  final pruned = int.tryParse(_meta(db, 'pruned') ?? '') ?? 0;
  if (mine != epoch || from < pruned || from > top) {
    return {'resync': true, 'epoch': mine, 'seq': top};
  }
  final rows = db.select(
    'SELECT seq, kind, key FROM companion_changes WHERE seq > ? '
    'ORDER BY seq LIMIT ?',
    [from, limit],
  );
  final trackPaths = <String>[];
  final playlistIds = <int>[];
  final playIds = <int>[];
  final songUids = <String>[];
  for (final r in rows) {
    final key = r['key'] as String;
    switch (r['kind']) {
      case 'track':
        trackPaths.add(key);
      case 'playlist':
        if (int.tryParse(key) case final id?) playlistIds.add(id);
      case 'play':
        if (int.tryParse(key) case final id?) playIds.add(id);
      case 'song':
        songUids.add(key);
    }
  }
  final tracks = _tracks(db, trackPaths);
  final songs = companionSongs(db, songUids);
  final playlists = _playlists(db, playlistIds);
  final to = rows.isEmpty ? from : rows.last['seq'] as int;
  return {
    'epoch': mine,
    'loc': ?selfLocationUid(db),
    'from': from,
    'to': to,
    'more': to < top,
    'upserts': {
      'tracks': tracks.values.toList(),
      'playlists': playlists.values.toList(),
      'plays': _plays(db, playIds),
      'songs': songs.values.toList(),
    },
    'deletes': {
      'tracks': [
        for (final p in trackPaths)
          if (!tracks.containsKey(p)) p,
      ],
      'playlists': [
        for (final id in playlistIds)
          if (!playlists.containsKey(id)) id,
      ],
      'songs': [
        for (final u in songUids)
          if (!songs.containsKey(u)) u,
      ],
    },
  };
};

/// Every play, oldest first, for a full resync.
List<Map<String, Object?>> companionAllPlays(Database db) => [
  for (final r in db.select('${_playSelect(db)} ORDER BY h.id')) _play(r),
];

/// History rows, with the song and who chose it.
String _playSelect(Database db) =>
    'SELECT h.id AS id, h.track_path, h.played_at, h.event, h.listened_s, '
    's.uid AS u, p.source AS src FROM playback_history h '
    'JOIN plays p ON p.id = h.id JOIN songs s ON s.id = p.song_id';

/// A track as the Mac's catalogue holds it: `{p, t, a, al, d, f, g?, y?,
/// ad?, br?, u?}`; `u` is its 4.0 song's uid.
Map<String, Object?> companionTrackRow(Row r) => {
  'p': r['p'],
  't': r['t'] ?? '',
  'a': r['a'] ?? '',
  'al': r['al'] ?? '',
  'd': ((r['d'] as num?) ?? 0).round(),
  'f': r['f'] ?? '',
  if ('${r['g'] ?? ''}'.isNotEmpty) 'g': '${r['g']}',
  if ('${r['y'] ?? ''}'.isNotEmpty) 'y': '${r['y']}',
  if (r['ad'] case final num ad when ad > 0) 'ad': ad.round(),
  if (r['br'] case final num br when br > 0) 'br': br.round(),
  'u': ?r['u'],
};

/// The tracks query [companionTrackRow] reads, with the song uid.
String companionTrackSelect(Database db) =>
    'SELECT t.path AS p, t.title AS t, ar.name AS a, al.title AS al, '
    't.duration AS d, t.format AS f, '
    'al.genre AS g, al.year AS y, t.added_date AS ad, t.bitrate AS br, '
    's.uid AS u FROM tracks t '
    'JOIN albums al ON al.id = t.album_id '
    'JOIN artists ar ON ar.id = al.artist_id '
    'LEFT JOIN files f ON f.location_id = $_selfLocationId '
    'AND f.path = t.path '
    'LEFT JOIN songs s ON s.id = f.song_id';

/// The song fields that travel: all of the catalogue's but lyrics (long,
/// and only the player's song page wants them; it can ask) and artwork
/// (a hash into an art store the Mac doesn't share yet).
const companionSongFields = [
  'title',
  'artist',
  'album_artist',
  'album',
  'track_no',
  'disc_no',
  'year',
  'genre',
  'composer',
  'isrc',
  'mb_recording',
];

/// `{u, rev, d?, <field>?…}`: a song as the Mac's catalogue mirrors it;
/// empty fields left out.
Map<String, Object?> companionSongRow(Row r) => {
  'u': r['uid'],
  'rev': r['meta_rev'],
  if (r['duration'] case final num d when d > 0) 'd': d,
  for (final f in companionSongFields)
    if (r[f] != null) f: r[f],
};

final _songSelect =
    'SELECT uid, meta_rev, duration, ${companionSongFields.join(', ')} '
    'FROM songs';

/// Every song, for a full resync; empty before 4.0.
List<Map<String, Object?>> companionAllSongs(Database db) => hasCatalogue(db)
    ? [
        for (final r in db.select('$_songSelect ORDER BY id'))
          companionSongRow(r),
      ]
    : const [];

/// The songs with [uids] that still exist, by uid.
Map<String, Map<String, Object?>> companionSongs(
  Database db,
  List<String> uids,
) {
  final out = <String, Map<String, Object?>>{};
  if (uids.isEmpty || !hasCatalogue(db)) return out;
  for (final chunk in _chunks(uids)) {
    final marks = List.filled(chunk.length, '?').join(',');
    for (final r in db.select('$_songSelect WHERE uid IN ($marks)', chunk)) {
      out[r['uid'] as String] = companionSongRow(r);
    }
  }
  return out;
}

Map<String, Map<String, Object?>> _tracks(Database db, List<String> paths) {
  final out = <String, Map<String, Object?>>{};
  for (final chunk in _chunks(paths)) {
    final marks = List.filled(chunk.length, '?').join(',');
    for (final r in db.select(
      '${companionTrackSelect(db)} WHERE t.path IN ($marks)',
      chunk,
    )) {
      out[r['p'] as String] = companionTrackRow(r);
    }
  }
  return out;
}

/// `{id, name, color, created, paths}`; only tracks still in the library,
/// as the phone shows them.
Map<int, Map<String, Object?>> _playlists(Database db, List<int> ids) {
  final out = <int, Map<String, Object?>>{};
  for (final chunk in _chunks(ids)) {
    final marks = List.filled(chunk.length, '?').join(',');
    for (final r in db.select(
      'SELECT id, name, color, created FROM playlists WHERE id IN ($marks)',
      chunk,
    )) {
      out[r['id'] as int] = {
        'id': r['id'],
        'name': r['name'],
        'color': r['color'],
        'created': r['created'],
        'smart': ?_ruleOf(db, r['id'] as int),
        'missing': ?_missingOf(db, r['id'] as int),
        'paths': <String>[],
      };
    }
    for (final r in db.select(
      'SELECT pt.playlist_id AS id, pt.track_path AS p FROM playlist_tracks pt '
      'JOIN tracks t ON t.path = pt.track_path '
      'WHERE pt.playlist_id IN ($marks) '
      'ORDER BY pt.playlist_id, pt.order_index ASC',
      chunk,
    )) {
      (out[r['id'] as int]?['paths'] as List<String>?)?.add(r['p'] as String);
    }
  }
  return out;
}

List<Map<String, Object?>> _plays(Database db, List<int> ids) {
  final out = <Map<String, Object?>>[];
  for (final chunk in _chunks(ids)) {
    final marks = List.filled(chunk.length, '?').join(',');
    for (final r in db.select(
      '${_playSelect(db)} WHERE h.id IN ($marks) ORDER BY h.id',
      chunk,
    )) {
      out.add(_play(r));
    }
  }
  return out;
}

/// `{id, p, at, e, s?, u?, src?}`: rowid, path, when (unix seconds), the
/// event, the seconds listened, the song's uid and who chose it (4.0).
Map<String, Object?> _play(Row r) => {
  'id': r['id'],
  'p': r['track_path'],
  'at': r['played_at'],
  'e': r['event'],
  if (r['listened_s'] case final num s) 's': s,
  'u': ?r['u'],
  'src': ?r['src'],
};

Iterable<List<T>> _chunks<T>(List<T> xs, [int n = 500]) sync* {
  for (var i = 0; i < xs.length; i += n) {
    yield xs.sublist(i, min(i + n, xs.length));
  }
}

// ── the triggers ──────────────────────────────────────────────────────────

/// A key moves to the end of the log. DELETE then INSERT rather than
/// INSERT OR REPLACE: inside a trigger the outer statement's conflict
/// clause wins, and an outer OR IGNORE (the scanner's artist and album
/// inserts) would leave the key at its old, maybe acked, seq.
String _log(String kind, String key) =>
    "DELETE FROM companion_changes WHERE kind = '$kind' AND key = $key; "
    "INSERT INTO companion_changes (kind, key) VALUES ('$kind', $key);";

/// The same for every key a SELECT yields (one column, `k`).
String _logAll(String kind, String select) =>
    "DELETE FROM companion_changes WHERE kind = '$kind' AND key IN "
    "(SELECT k FROM ($select)); "
    "INSERT INTO companion_changes (kind, key) SELECT '$kind', k FROM ($select);";

/// The playlists holding song [song] (an SQL expression): a file came or
/// went, so their visible rows changed.
String _playlistsOf(String song) => _logAll(
  'playlist',
  'SELECT DISTINCT CAST(playlist_id AS TEXT) AS k FROM playlist_entries '
      'WHERE song_id = $song',
);

String _differs(List<String> cols) =>
    cols.map((c) => 'OLD.$c IS NOT NEW.$c').join(' OR ');

/// The paths of the files at this phone of the songs [songs] (a SELECT of
/// song ids) selects.
String _pathsOf(String songs) =>
    'SELECT f.path AS k FROM files f WHERE f.location_id = $_selfLocationId '
    'AND f.song_id IN ($songs)';

const _triggerNames = [
  'trg_cc_files_insert',
  'trg_cc_files_delete',
  'trg_cc_files_update',
  'trg_cc_songs_tracks',
  'trg_cc_albums_update',
  'trg_cc_artists_update',
  'trg_cc_playlists_insert',
  'trg_cc_playlists_delete',
  'trg_cc_playlists_update',
  'trg_cc_pt_insert',
  'trg_cc_pt_delete',
  'trg_cc_pt_update',
  'trg_cc_history_insert',
  'trg_cc_songs_insert',
  'trg_cc_songs_delete',
  'trg_cc_songs_update',
  // Earlier installs'; dropped if still there.
  'trg_cc_tracks_insert',
  'trg_cc_tracks_delete',
  'trg_cc_tracks_update',
  'trg_cc_tracks_path',
  'trg_cc_rules_insert',
  'trg_cc_rules_delete',
  'trg_cc_rules_update',
];

final _triggers = [
  // ── a file at this phone: a track ──
  '''
  CREATE TRIGGER trg_cc_files_insert AFTER INSERT ON files
  WHEN NEW.location_id = $_selfLocationId
  BEGIN ${_log('track', 'NEW.path')} ${_playlistsOf('NEW.song_id')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_files_delete AFTER DELETE ON files
  WHEN OLD.location_id = $_selfLocationId
  BEGIN ${_log('track', 'OLD.path')} ${_playlistsOf('OLD.song_id')} END
  ''',
  // A file moving to another song (a merge), or to another path, or its
  // facts changing: its track row differs.
  '''
  CREATE TRIGGER trg_cc_files_update
  AFTER UPDATE OF song_id, path, codec, bitrate, duration, added ON files
  WHEN NEW.location_id = $_selfLocationId
  AND ${_differs(['song_id', 'path', 'codec', 'bitrate', 'duration', 'added'])}
  BEGIN
    ${_log('track', 'OLD.path')} ${_log('track', 'NEW.path')}
    ${_playlistsOf('OLD.song_id')} ${_playlistsOf('NEW.song_id')}
  END
  ''',
  // ── what a track row shows of its song, album and artist ──
  '''
  CREATE TRIGGER trg_cc_songs_tracks
  AFTER UPDATE OF title, track_no, duration, album_id ON songs
  WHEN ${_differs(['title', 'track_no', 'duration', 'album_id'])}
  BEGIN ${_logAll('track', _pathsOf('NEW.id'))} END
  ''',
  '''
  CREATE TRIGGER trg_cc_albums_update
  AFTER UPDATE OF title, artist_id, year, genre ON albums
  WHEN ${_differs(['title', 'artist_id', 'year', 'genre'])}
  BEGIN ${_logAll('track', _pathsOf('SELECT id FROM songs WHERE album_id = NEW.id'))} END
  ''',
  '''
  CREATE TRIGGER trg_cc_artists_update AFTER UPDATE OF name ON artists
  WHEN OLD.name IS NOT NEW.name
  BEGIN ${_logAll('track', _pathsOf('SELECT s.id FROM songs s JOIN albums al ON al.id = s.album_id WHERE al.artist_id = NEW.id'))} END
  ''',
  // ── playlists (a smart rule travels with its playlist) ──
  '''
  CREATE TRIGGER trg_cc_playlists_insert AFTER INSERT ON playlists
  BEGIN ${_log('playlist', 'CAST(NEW.id AS TEXT)')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_playlists_delete AFTER DELETE ON playlists
  BEGIN ${_log('playlist', 'CAST(OLD.id AS TEXT)')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_playlists_update AFTER UPDATE OF name, color, smart ON playlists
  WHEN ${_differs(['name', 'color', 'smart'])}
  BEGIN ${_log('playlist', 'CAST(NEW.id AS TEXT)')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_pt_insert AFTER INSERT ON playlist_entries
  BEGIN ${_log('playlist', 'CAST(NEW.playlist_id AS TEXT)')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_pt_delete AFTER DELETE ON playlist_entries
  BEGIN ${_log('playlist', 'CAST(OLD.playlist_id AS TEXT)')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_pt_update
  AFTER UPDATE OF playlist_id, song_id, position ON playlist_entries
  WHEN ${_differs(['playlist_id', 'song_id', 'position'])}
  BEGIN
    ${_log('playlist', 'CAST(OLD.playlist_id AS TEXT)')}
    ${_log('playlist', 'CAST(NEW.playlist_id AS TEXT)')}
  END
  ''',
  // ── plays ──
  '''
  CREATE TRIGGER trg_cc_history_insert AFTER INSERT ON plays
  BEGIN ${_log('play', 'CAST(NEW.id AS TEXT)')} END
  ''',
  // ── songs, for the Mac's mirror of the catalogue ──
  '''
  CREATE TRIGGER trg_cc_songs_insert AFTER INSERT ON songs
  BEGIN ${_log('song', 'NEW.uid')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_songs_delete AFTER DELETE ON songs
  BEGIN ${_log('song', 'OLD.uid')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_songs_update AFTER UPDATE ON songs
  WHEN ${_differs(['meta_rev', 'duration', ...companionSongFields])}
  BEGIN ${_log('song', 'NEW.uid')} END
  ''',
];

/// How many of the playlist's rows have left the library, or null for none
/// (rows kept from before the library knew songs).
int? _missingOf(Database db, int id) {
  final n =
      db.select(
            'SELECT COUNT(*) AS n FROM playlist_missing WHERE playlist_id = ?',
            [id],
          ).first['n']
          as int;
  return n == 0 ? null : n;
}

/// The rule column of the wire playlist (`smart`), or null.
String? _ruleOf(Database db, int id) {
  final r = db.select('SELECT smart FROM playlists WHERE id = ?', [id]);
  return r.isEmpty ? null : r.first['smart'] as String?;
}
