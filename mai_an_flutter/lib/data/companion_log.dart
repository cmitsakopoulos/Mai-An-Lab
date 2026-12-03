import 'dart:math';

import 'package:sqlite3/sqlite3.dart';

/// The change log the Mac companion syncs from (COMPANION_V3_PLAN.md, 6b):
/// one row per changed key, written by triggers so no code path can forget
/// to. The Mac keeps a copy of the library, playlists and play history, and
/// asks for the rows after the last `seq` it has; the phone answers with
/// the current state of each key (see [companionDeltaJob]).
///
/// Kinds and keys:
/// - `track`: the path. Album and artist edits log every track they touch,
///   because the Mac's rows carry the album and artist names.
/// - `playlist`: the id. The whole playlist is resent, with its order.
/// - `play`: a `playback_history` rowid (append-only).
/// - `song`: a 4.0 catalogue song's `uid` (mai_an_core `Catalogue`). A
///   file joining another song logs its path as `track`, since the track
///   row carries the song's uid (`u`).
///
/// A re-edit moves the key to a new `seq`, so the log stays as small as
/// what changed. `companion_meta` holds the `epoch` (a random id; a new one
/// forces the Mac to resync) and `pruned` (the highest `seq` deleted after
/// a Mac acked it).
///
/// These objects are the port's own, outside the Python schema the golden
/// tests compare, so [installCompanionLog] runs after `migrateLibrary`.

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
    // The track triggers look up the playlists holding a path.
    db.execute(
      'CREATE INDEX IF NOT EXISTS idx_cc_pt_path ON playlist_tracks(track_path)',
    );
    for (final t in _triggerNames) {
      db.execute('DROP TRIGGER IF EXISTS $t');
    }
    for (final sql in _triggers) {
      db.execute(sql);
    }
    if (_hasRuleTable(db)) {
      for (final sql in _ruleTriggers) {
        db.execute(sql);
      }
    }
    if (hasCatalogue(db)) {
      for (final sql in _catalogueTriggers) {
        db.execute(sql);
      }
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
  for (final r in db.select('${_playSelect(db)} ORDER BY h.rowid')) _play(r),
];

/// History rows, with the song and who chose it from the 4.0 catalogue's
/// play of the same time and event, where there is one.
String _playSelect(Database db) => hasCatalogue(db)
    ? 'SELECT h.rowid AS id, h.track_path, h.played_at, h.event, '
          'h.listened_s, s.uid AS u, p.source AS src FROM playback_history h '
          'LEFT JOIN files f ON f.location_id = $_selfLocationId '
          'AND f.path = h.track_path '
          'LEFT JOIN songs s ON s.id = f.song_id '
          'LEFT JOIN plays p ON p.song_id = f.song_id '
          'AND p.at = h.played_at AND p.event = h.event'
    : 'SELECT h.rowid AS id, h.track_path, h.played_at, h.event, '
          'h.listened_s FROM playback_history h';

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

/// The tracks query [companionTrackRow] reads, with the song uid where
/// the database has the 4.0 catalogue.
String companionTrackSelect(Database db) => hasCatalogue(db)
    ? 'SELECT t.path AS p, t.title AS t, ar.name AS a, al.title AS al, '
          't.duration AS d, t.format AS f, '
          'al.genre AS g, al.year AS y, t.added_date AS ad, t.bitrate AS br, '
          's.uid AS u FROM tracks t '
          'JOIN albums al ON al.id = t.album_id '
          'JOIN artists ar ON ar.id = al.artist_id '
          'LEFT JOIN files f ON f.location_id = $_selfLocationId '
          'AND f.path = t.path '
          'LEFT JOIN songs s ON s.id = f.song_id'
    : 'SELECT t.path AS p, t.title AS t, ar.name AS a, al.title AS al, '
          't.duration AS d, t.format AS f, '
          'al.genre AS g, al.year AS y, t.added_date AS ad, t.bitrate AS br '
          'FROM tracks t '
          'JOIN albums al ON al.id = t.album_id '
          'JOIN artists ar ON ar.id = al.artist_id';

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
      '${_playSelect(db)} WHERE h.rowid IN ($marks) ORDER BY h.rowid',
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

/// The playlists holding [path] (a track came or went: their visible rows
/// changed).
String _playlistsOf(String path) => _logAll(
  'playlist',
  'SELECT DISTINCT CAST(playlist_id AS TEXT) AS k FROM playlist_tracks '
      'WHERE track_path = $path',
);

const _trackCols = [
  'title',
  'track_num',
  'duration',
  'path',
  'format',
  'album_id',
  'added_date',
  'bitrate',
  'artist_tag',
];

String _differs(List<String> cols) =>
    cols.map((c) => 'OLD.$c IS NOT NEW.$c').join(' OR ');

const _triggerNames = [
  'trg_cc_tracks_insert',
  'trg_cc_tracks_delete',
  'trg_cc_tracks_update',
  'trg_cc_tracks_path',
  'trg_cc_albums_update',
  'trg_cc_artists_update',
  'trg_cc_playlists_insert',
  'trg_cc_playlists_delete',
  'trg_cc_playlists_update',
  'trg_cc_pt_insert',
  'trg_cc_pt_delete',
  'trg_cc_pt_update',
  'trg_cc_history_insert',
  'trg_cc_rules_insert',
  'trg_cc_rules_delete',
  'trg_cc_rules_update',
  'trg_cc_songs_insert',
  'trg_cc_songs_delete',
  'trg_cc_songs_update',
  'trg_cc_files_update',
];

final _triggers = [
  '''
  CREATE TRIGGER trg_cc_tracks_insert AFTER INSERT ON tracks
  BEGIN ${_log('track', 'NEW.path')} ${_playlistsOf('NEW.path')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_tracks_delete AFTER DELETE ON tracks
  BEGIN ${_log('track', 'OLD.path')} ${_playlistsOf('OLD.path')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_tracks_update
  AFTER UPDATE OF ${_trackCols.join(', ')} ON tracks
  WHEN ${_differs(_trackCols)}
  BEGIN ${_log('track', 'NEW.path')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_tracks_path AFTER UPDATE OF path ON tracks
  WHEN OLD.path IS NOT NEW.path
  BEGIN
    ${_log('track', 'OLD.path')}
    ${_playlistsOf('OLD.path')} ${_playlistsOf('NEW.path')}
  END
  ''',
  '''
  CREATE TRIGGER trg_cc_albums_update
  AFTER UPDATE OF title, artist_id, year, genre ON albums
  WHEN ${_differs(['title', 'artist_id', 'year', 'genre'])}
  BEGIN ${_logAll('track', 'SELECT path AS k FROM tracks WHERE album_id = NEW.id')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_artists_update AFTER UPDATE OF name ON artists
  WHEN OLD.name IS NOT NEW.name
  BEGIN ${_logAll('track', 'SELECT t.path AS k FROM tracks t JOIN albums al ON al.id = t.album_id WHERE al.artist_id = NEW.id')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_playlists_insert AFTER INSERT ON playlists
  BEGIN ${_log('playlist', 'CAST(NEW.id AS TEXT)')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_playlists_delete AFTER DELETE ON playlists
  BEGIN ${_log('playlist', 'CAST(OLD.id AS TEXT)')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_playlists_update AFTER UPDATE OF name, color ON playlists
  WHEN ${_differs(['name', 'color'])}
  BEGIN ${_log('playlist', 'CAST(NEW.id AS TEXT)')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_pt_insert AFTER INSERT ON playlist_tracks
  BEGIN ${_log('playlist', 'CAST(NEW.playlist_id AS TEXT)')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_pt_delete AFTER DELETE ON playlist_tracks
  BEGIN ${_log('playlist', 'CAST(OLD.playlist_id AS TEXT)')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_pt_update
  AFTER UPDATE OF playlist_id, track_path, order_index ON playlist_tracks
  WHEN ${_differs(['playlist_id', 'track_path', 'order_index'])}
  BEGIN
    ${_log('playlist', 'CAST(OLD.playlist_id AS TEXT)')}
    ${_log('playlist', 'CAST(NEW.playlist_id AS TEXT)')}
  END
  ''',
  '''
  CREATE TRIGGER trg_cc_history_insert AFTER INSERT ON playback_history
  BEGIN ${_log('play', 'CAST(NEW.rowid AS TEXT)')} END
  ''',
];

/// Smart playlists' rules travel with their playlist (playlists.dart
/// `installPlaylistRules`); only where that table exists.
final _ruleTriggers = [
  '''
  CREATE TRIGGER trg_cc_rules_insert AFTER INSERT ON playlist_rules
  BEGIN ${_log('playlist', 'CAST(NEW.playlist_id AS TEXT)')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_rules_delete AFTER DELETE ON playlist_rules
  BEGIN ${_log('playlist', 'CAST(OLD.playlist_id AS TEXT)')} END
  ''',
  '''
  CREATE TRIGGER trg_cc_rules_update AFTER UPDATE OF rule ON playlist_rules
  WHEN OLD.rule IS NOT NEW.rule
  BEGIN ${_log('playlist', 'CAST(NEW.playlist_id AS TEXT)')} END
  ''',
];

/// The 4.0 catalogue (mai_an_core): a song's fields, and a phone file
/// moving to another song (a merge: its track row's `u` changed). A file
/// coming or going needs nothing of its own: its track row comes or goes
/// in the same transaction, and the delta reads `u` as it is then. Only
/// where the tables exist; other locations' files don't log.
final _catalogueTriggers = [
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
  '''
  CREATE TRIGGER trg_cc_files_update AFTER UPDATE OF song_id, path ON files
  WHEN NEW.location_id = $_selfLocationId
  AND (OLD.song_id IS NOT NEW.song_id OR OLD.path IS NOT NEW.path)
  BEGIN ${_log('track', 'OLD.path')} ${_log('track', 'NEW.path')} END
  ''',
];

bool _hasRuleTable(Database db) => db
    .select(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' "
      "AND name = 'playlist_rules'",
    )
    .isNotEmpty;

/// How many of the playlist's rows have left the library, or null for none.
int? _missingOf(Database db, int id) {
  final n =
      db.select(
            'SELECT COUNT(*) AS n FROM playlist_tracks WHERE playlist_id = ? '
            'AND track_path NOT IN (SELECT path FROM tracks)',
            [id],
          ).first['n']
          as int;
  return n == 0 ? null : n;
}

/// The rule column of the wire playlist (`smart`), or null.
String? _ruleOf(Database db, int id) {
  if (!_hasRuleTable(db)) return null;
  final r = db.select('SELECT rule FROM playlist_rules WHERE playlist_id = ?', [
    id,
  ]);
  return r.isEmpty ? null : r.first['rule'] as String?;
}
