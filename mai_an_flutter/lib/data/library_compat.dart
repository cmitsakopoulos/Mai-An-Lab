import 'package:sqlite3/sqlite3.dart';

/// The Flet library's names and shapes, served over schema 2 (4.5, step A3)
/// until the app's readers move to songs (A4). The phone's queries were
/// written against `tracks`, `play_counts`, `playback_history`,
/// `playlist_tracks`, `track_neighbors` and `track_partitions`, and against
/// the album and artist counts; schema 2 holds the same facts keyed by song.
///
/// - **Views** with the old names and columns. A view row is a **file at
///   this phone**, as a `tracks` row was: `tracks.id` is the file's id, and
///   a song with two files here has two rows. Plays, playlist rows and
///   analyses belong to the song and show against the file's path.
/// - **`artists.album_count`, `artists.track_count`, `albums.track_count`**
///   are kept by triggers that recount what they cover, so a recount is
///   always right however a row came to change. An artist's are of the songs
///   they are on, for those with a song of their own here; a guest has 0.
/// - **The search index** (`fts_search`, rowid = the file's id) is kept by
///   triggers on files, songs, albums and artists.
///
/// All of it is derived: [rebuildLibraryCompat] makes it again from the
/// tables. Installed on every open of a writable library, after the 4.5
/// migration. Nothing here is synced or kept in the Mac's database.

/// This phone's own location, as a scalar subquery.
const _loc =
    '(SELECT l.id FROM locations l WHERE l.uid = '
    "(SELECT value FROM catalogue_meta WHERE key = 'self_location'))";

/// The file of song `X.song_id` at this phone with the smallest id: the one a
/// song-keyed row (a play, a playlist row) shows against.
String _pathOf(String song) =>
    '(SELECT f.path FROM files f WHERE f.song_id = $song '
    'AND f.location_id = $_loc ORDER BY f.id LIMIT 1)';

/// The artists (`a`) songs are by: not the guests, nor a joint name that came
/// apart.
const hasSongs =
    "a.id IN (SELECT artist_id FROM album_artists WHERE role = 'main')";

/// The artist of song `s` as it is shown: an alias by the name it stands for.
const ownArtist =
    'COALESCE((SELECT a.name FROM artist_aliases l '
    'JOIN artists a ON a.id = l.artist_id '
    'WHERE l.alias = TRIM(s.artist) COLLATE NOCASE), '
    "NULLIF(TRIM(s.artist), ''))";

/// What a song of `tracks` (t) shows as its artist: its own, not that of its
/// album (`artists` ar, all a library without songs has).
const shownArtist = 'COALESCE(t.artist, ar.name)';

/// Everyone credited on a song of `tracks` (t): their ids and names, as text.
const credited =
    '(SELECT group_concat(x.artist_id) FROM track_artists x '
    'WHERE x.track_id = t.id) AS artist_ids, '
    "(SELECT group_concat(a.name, ' · ') FROM track_artists x "
    'JOIN artists a ON a.id = x.artist_id WHERE x.track_id = t.id) AS names';

/// The artist a song of `tracks` (t) is by first: whose genres and country
/// count for it.
const leadArtist =
    "COALESCE((SELECT x.artist_id FROM track_artists x "
    "WHERE x.track_id = t.id AND x.role = 'main' AND x.position = 0), "
    'al.artist_id)';

/// Whose album `albums` al is, for what is known of artists: its own artist
/// when they are on it, else whom most of its songs are by first.
const albumLead =
    'COALESCE((SELECT x.artist_id FROM tracks t '
    "JOIN track_artists x ON x.track_id = t.id AND x.role = 'main' "
    'WHERE t.album_id = al.id GROUP BY x.artist_id '
    'ORDER BY x.artist_id = al.artist_id DESC, COUNT(*) DESC, '
    'MIN(x.position), x.artist_id LIMIT 1), al.artist_id)';

final _views = <String, String>{
  // What is known of artists, from the library's own `artists`. `source` is
  // who gave the genres (or the country, where there are none).
  'artist_enrichment': '''
    CREATE VIEW artist_enrichment AS
    SELECT name AS artist_name, mbid, country, area, genres,
           CASE WHEN CASE WHEN has_genres THEN found_genres
                          ELSE has_country AND found_country END
                     OR NOT (has_genres OR has_country)
                THEN 'auto' ELSE 'manual' END AS source,
           100 AS score,
           'ok' AS status,
           json_object(
             'genres', CASE WHEN has_genres THEN
                         CASE WHEN found_genres THEN 'auto' ELSE 'manual' END
                       END,
             'country', CASE WHEN has_country THEN
                          CASE WHEN found_country THEN 'auto' ELSE 'manual' END
                        END) AS provenance,
           NULL AS fetched_at
    FROM (SELECT *,
                 COALESCE(genres, '') NOT IN ('', '[]') AS has_genres,
                 COALESCE(country, '') <> '' AS has_country,
                 COALESCE(found, '') LIKE '%genres%' AS found_genres,
                 COALESCE(found, '') LIKE '%country%' AS found_country
          FROM artists)
    WHERE has_genres OR has_country OR mbid > ''
  ''',
  'tracks':
      '''
    CREATE VIEW tracks AS
    SELECT f.id AS id,
           s.album_id AS album_id,
           s.title AS title,
           s.track_no AS track_num,
           COALESCE(f.duration, s.duration) AS duration,
           f.path AS path,
           f.codec AS format,
           f.added AS added_date,
           f.bitrate AS bitrate,
           COALESCE(sf.bpm, 0.0) AS bpm,
           COALESCE(sf.energy, 0.0) AS energy,
           COALESCE(sf.brightness, 0.0) AS brightness,
           $ownArtist AS artist,
           CASE WHEN s.artist IS NOT NULL AND TRIM(s.artist) <> ''
                AND EXISTS (SELECT 1 FROM artist_aliases l
                            WHERE l.alias = TRIM(s.artist) COLLATE NOCASE)
                THEN s.artist END AS artist_tag
    FROM files f
    JOIN songs s ON s.id = f.song_id
    LEFT JOIN albums al ON al.id = s.album_id
    LEFT JOIN artists ar ON ar.id = al.artist_id
    LEFT JOIN song_features sf ON sf.song_id = s.id
    WHERE f.location_id = $_loc''',
  // Who the songs here are by and with, by file.
  'track_artists': '''
    CREATE VIEW track_artists AS
    SELECT f.id AS track_id, x.artist_id, x.role, x.position
    FROM files f JOIN song_artists x ON x.song_id = f.song_id
    WHERE f.location_id = $_loc AND x.role IN ('main', 'featured')''',
  // Who is on an album's songs, here or not.
  'album_artists': '''
    CREATE VIEW album_artists AS
    SELECT DISTINCT s.album_id, x.artist_id, x.role
    FROM songs s JOIN song_artists x ON x.song_id = s.id
    WHERE x.role IN ('main', 'featured')''',
  'play_counts':
      '''
    CREATE VIEW play_counts AS
    SELECT f.path AS track_path,
           (SELECT COUNT(*) FROM plays p
             WHERE p.song_id = f.song_id AND p.event = 'completed') AS count,
           (SELECT CAST(MAX(p.at) AS INTEGER) FROM plays p
             WHERE p.song_id = f.song_id AND p.event = 'completed') AS last_played,
           CASE WHEN sf.song_id IS NULL THEN 0.0 ELSE sf.bpm END AS bpm,
           CASE WHEN sf.song_id IS NULL THEN 0.0 ELSE sf.energy END AS energy,
           CASE WHEN sf.song_id IS NULL THEN 0.0 ELSE sf.brightness END AS brightness,
           pca.coords AS pca_coords,
           sf.timbre AS timbre,
           COALESCE(sf.version, 0) AS features_version,
           CASE WHEN sf.song_id IS NULL THEN 0.0 ELSE sf.rolloff END AS rolloff,
           CASE WHEN sf.song_id IS NULL THEN 0.0 ELSE sf.beat_strength END AS beat_strength,
           CASE WHEN sf.song_id IS NULL THEN 0.0 ELSE sf.spectral_flatness END AS spectral_flatness,
           CASE WHEN sf.song_id IS NULL THEN 0.0 ELSE sf.spectral_contrast END AS spectral_contrast,
           CASE WHEN sf.song_id IS NULL THEN 0 ELSE sf.key_index END AS key_index,
           pca.cluster_id AS cluster_id
    FROM files f
    LEFT JOIN song_features sf ON sf.song_id = f.song_id
    LEFT JOIN song_pca pca ON pca.song_id = f.song_id
    WHERE f.location_id = $_loc
      -- a row, as 3.x had one, once the track was listened to or analysed
      AND (COALESCE(sf.version, 0) > 0 OR pca.song_id IS NOT NULL
           OR EXISTS (SELECT 1 FROM plays p WHERE p.song_id = f.song_id
                      AND p.event = 'completed'))''',
  'playback_history':
      '''
    CREATE VIEW playback_history AS
    SELECT p.id AS id,
           ${_pathOf('p.song_id')} AS track_path,
           p.at AS played_at,
           p.event AS event,
           NULL AS seed_path,
           p.seconds AS listened_s
    FROM plays p
    WHERE ${_pathOf('p.song_id')} IS NOT NULL''',
  'playlist_tracks':
      '''
    CREATE VIEW playlist_tracks AS
    SELECT e.id AS id,
           e.playlist_id AS playlist_id,
           ${_pathOf('e.song_id')} AS track_path,
           ROW_NUMBER() OVER (PARTITION BY e.playlist_id
                              ORDER BY e.position, e.id) - 1 AS order_index
    FROM playlist_entries e
    WHERE ${_pathOf('e.song_id')} IS NOT NULL''',
  'track_neighbors':
      '''
    CREATE VIEW track_neighbors AS
    SELECT ${_pathOf('n.song_id')} AS track_path,
           ${_pathOf('n.neighbor_id')} AS neighbor_path,
           n.weight AS weight,
           n.edge_kind AS edge_kind
    FROM song_neighbors n
    WHERE ${_pathOf('n.song_id')} IS NOT NULL
      AND ${_pathOf('n.neighbor_id')} IS NOT NULL''',
  'track_partitions':
      '''
    CREATE VIEW track_partitions AS
    SELECT ${_pathOf('p.song_id')} AS track_path,
           p.mood AS mood,
           p.islet_id AS islet_id
    FROM song_partitions p
    WHERE ${_pathOf('p.song_id')} IS NOT NULL''',
};

// The counts and the search rows below go from the songs to their files, never
// from the files: CROSS JOIN keeps SQLite to that order. Left to choose, it
// went through every file here for each artist and album, so four times the
// work for twice the library, on every file added.

/// The track-count recount of album [a] (an SQL expression for its id).
String _recountAlbum(String a) =>
    '''
  UPDATE albums SET track_count = (
    SELECT COUNT(*) FROM songs s CROSS JOIN files f ON f.song_id = s.id
    WHERE s.album_id = albums.id AND f.location_id = $_loc)
  WHERE id = $a;''';

/// The counts of the artists of [where].
String _recountArtists(String where) {
  String here(String what, [String and = '']) =>
      '(SELECT $what FROM song_artists x '
      'CROSS JOIN files f ON f.song_id = x.song_id '
      'JOIN songs s ON s.id = x.song_id WHERE x.artist_id = artists.id '
      "AND x.role IN ('main', 'featured') AND f.location_id = $_loc $and)";
  final own = "EXISTS ${here('1', "AND x.role = 'main'")}";
  return '''
  UPDATE artists SET
    track_count = CASE WHEN $own THEN ${here('COUNT(DISTINCT f.id)')} ELSE 0 END,
    album_count = CASE WHEN $own THEN ${here('COUNT(DISTINCT s.album_id)')} ELSE 0 END
  WHERE $where;''';
}

/// The counts of everyone on song [s] (an SQL expression for its id).
String _recountOn(String s) => _recountArtists(
  'id IN (SELECT artist_id FROM song_artists '
  'WHERE song_id = $s)',
);

/// Everyone a search finds song [s] by: those on it and its album's artist.
String _ftsArtist(String s) =>
    "(SELECT group_concat(n, ' · ') FROM ("
    'SELECT a.name AS n FROM song_artists x JOIN artists a '
    'ON a.id = x.artist_id WHERE x.song_id = $s.id '
    "AND x.role IN ('main', 'featured') UNION SELECT a.name FROM albums b "
    'JOIN artists a ON a.id = b.artist_id WHERE b.id = $s.album_id))';

/// The search rows of the songs of [where] (`songs` s) written again.
String _refreshFts(String where) =>
    '''
  UPDATE fts_search SET
    title = (SELECT s.title FROM files f JOIN songs s ON s.id = f.song_id
             WHERE f.id = fts_search.rowid),
    album = (SELECT b.title FROM files f JOIN songs s ON s.id = f.song_id
             JOIN albums b ON b.id = s.album_id WHERE f.id = fts_search.rowid),
    artist = (SELECT ${_ftsArtist('s')} FROM files f
              JOIN songs s ON s.id = f.song_id WHERE f.id = fts_search.rowid)
  WHERE rowid IN (SELECT f.id FROM songs s
                  CROSS JOIN files f ON f.song_id = s.id
                  WHERE $where AND f.location_id = $_loc);''';

/// The search row of file [f] (an SQL expression for its id).
String _ftsRow(String f) =>
    '''
  SELECT $f, s.title, al.title, ${_ftsArtist('s')} FROM files f2
  JOIN songs s ON s.id = f2.song_id
  LEFT JOIN albums al ON al.id = s.album_id
  WHERE f2.id = $f''';

final _triggers = <String, String>{
  // ── counts ──
  'trg_cx_files_ai':
      '''
    CREATE TRIGGER trg_cx_files_ai AFTER INSERT ON files
    BEGIN
      ${_recountAlbum('(SELECT album_id FROM songs WHERE id = NEW.song_id)')}
      ${_recountOn('NEW.song_id')}
    END''',
  'trg_cx_files_ad':
      '''
    CREATE TRIGGER trg_cx_files_ad AFTER DELETE ON files
    BEGIN
      ${_recountAlbum('(SELECT album_id FROM songs WHERE id = OLD.song_id)')}
      ${_recountOn('OLD.song_id')}
    END''',
  'trg_cx_files_au':
      '''
    CREATE TRIGGER trg_cx_files_au AFTER UPDATE OF song_id, location_id ON files
    BEGIN
      ${_recountAlbum('(SELECT album_id FROM songs WHERE id = OLD.song_id)')}
      ${_recountAlbum('(SELECT album_id FROM songs WHERE id = NEW.song_id)')}
      ${_recountOn('OLD.song_id')}
      ${_recountOn('NEW.song_id')}
    END''',
  'trg_cx_songs_au':
      '''
    CREATE TRIGGER trg_cx_songs_au AFTER UPDATE OF album_id ON songs
    WHEN OLD.album_id IS NOT NEW.album_id
    BEGIN
      ${_recountAlbum('OLD.album_id')}
      ${_recountAlbum('NEW.album_id')}
      ${_recountOn('NEW.id')}
    END''',
  'trg_cx_songs_ad':
      '''
    CREATE TRIGGER trg_cx_songs_ad AFTER DELETE ON songs
    BEGIN
      ${_recountAlbum('OLD.album_id')}
    END''',
  'trg_cx_credits_ai':
      '''
    CREATE TRIGGER trg_cx_credits_ai AFTER INSERT ON song_artists
    BEGIN
      ${_recountArtists('id = NEW.artist_id')}
    END''',
  'trg_cx_credits_ad':
      '''
    CREATE TRIGGER trg_cx_credits_ad AFTER DELETE ON song_artists
    BEGIN
      ${_recountArtists('id = OLD.artist_id')}
    END''',
  'trg_cx_credits_au':
      '''
    CREATE TRIGGER trg_cx_credits_au AFTER UPDATE ON song_artists
    BEGIN
      ${_recountArtists('id IN (OLD.artist_id, NEW.artist_id)')}
    END''',
  // ── the search index ──
  'trg_fx_files_ai':
      '''
    CREATE TRIGGER trg_fx_files_ai AFTER INSERT ON files
    WHEN NEW.location_id = $_loc
    BEGIN
      INSERT INTO fts_search(rowid, title, album, artist)
      ${_ftsRow('NEW.id')};
    END''',
  'trg_fx_files_ad': '''
    CREATE TRIGGER trg_fx_files_ad AFTER DELETE ON files
    BEGIN
      DELETE FROM fts_search WHERE rowid = OLD.id;
    END''',
  'trg_fx_songs_au':
      '''
    CREATE TRIGGER trg_fx_songs_au AFTER UPDATE OF title, album_id ON songs
    BEGIN
      ${_refreshFts('s.id = NEW.id')}
    END''',
  'trg_fx_credits_ai':
      '''
    CREATE TRIGGER trg_fx_credits_ai AFTER INSERT ON song_artists
    BEGIN
      ${_refreshFts('s.id = NEW.song_id')}
    END''',
  'trg_fx_credits_ad':
      '''
    CREATE TRIGGER trg_fx_credits_ad AFTER DELETE ON song_artists
    BEGIN
      ${_refreshFts('s.id = OLD.song_id')}
    END''',
  'trg_fx_albums_au':
      '''
    CREATE TRIGGER trg_fx_albums_au AFTER UPDATE OF title, artist_id ON albums
    BEGIN
      ${_refreshFts('s.album_id = NEW.id')}
    END''',
  'trg_fx_artists_au':
      '''
    CREATE TRIGGER trg_fx_artists_au AFTER UPDATE OF name ON artists
    BEGIN
      ${_refreshFts('(s.id IN (SELECT song_id FROM song_artists '
      'WHERE artist_id = NEW.id) OR s.album_id IN '
      '(SELECT id FROM albums WHERE artist_id = NEW.id))')}
    END''',
};

bool _hasColumn(Database db, String table, String column) =>
    db.select('PRAGMA table_info("$table")').any((c) => c['name'] == column);

/// Whether the library is at schema 2 and has its song tables (the Flet
/// tables are not in the way): the only libraries this can serve.
bool libraryIsSchema2(Database db) {
  try {
    final r = db.select(
      "SELECT value FROM catalogue_meta WHERE key = 'schema'",
    );
    return r.isNotEmpty && (int.tryParse('${r.first['value']}') ?? 0) >= 2;
  } on SqliteException {
    return false; // no catalogue yet
  }
}

/// Installs the compatibility layer, replacing what an earlier open
/// installed (idempotent). Safe inside or outside a transaction.
void installLibraryCompat(Database db) {
  for (final (table, col) in const [
    ('artists', 'album_count'),
    ('artists', 'track_count'),
    ('albums', 'track_count'),
  ]) {
    if (!_hasColumn(db, table, col)) {
      db.execute(
        'ALTER TABLE $table ADD COLUMN $col INTEGER NOT NULL DEFAULT 0',
      );
    }
  }
  db.execute('''
    CREATE VIRTUAL TABLE IF NOT EXISTS fts_search USING fts5(
      title, album, artist, tokenize='unicode61')''');
  for (final name in _views.keys) {
    db.execute('DROP VIEW IF EXISTS $name');
    db.execute(_views[name]!);
  }
  suspendLibraryCompatTriggers(db);
  _triggers.values.forEach(db.execute);
}

/// Whether every view and trigger is as this version makes it, so the counts
/// and search index they kept are right. Not after another version, newer or
/// older, had the library.
bool libraryCompatIsCurrent(Database db) {
  final there = {
    for (final r in db.select(
      "SELECT name, sql FROM sqlite_master WHERE type IN ('view', 'trigger')",
    ))
      r['name']: r['sql'],
  };
  return {
    ..._views,
    ..._triggers,
  }.entries.every((e) => there[e.key] == e.value.trim());
}

/// Takes the triggers away for a bulk write ([installLibraryCompat] and
/// [rebuildLibraryCompat] put back and recount what they kept).
void suspendLibraryCompatTriggers(Database db) {
  // By name: those of an earlier version too.
  for (final r in db.select(
    "SELECT name FROM sqlite_master WHERE type = 'trigger' "
    "AND (name LIKE 'trg!_cx!_%' ESCAPE '!' OR name LIKE 'trg!_fx!_%' ESCAPE '!')",
  )) {
    db.execute('DROP TRIGGER ${r['name']}');
  }
}

/// Counts and the search index made again from the tables: after the 4.5
/// migration, and after anything that changed rows with the triggers away.
void rebuildLibraryCompat(Database db) {
  db.execute(_recountAlbum('albums.id'));
  db.execute(_recountArtists('1'));
  db.execute('DELETE FROM fts_search');
  db.execute(
    'INSERT INTO fts_search(rowid, title, album, artist) '
    'SELECT f.id, s.title, al.title, ${_ftsArtist('s')} FROM files f '
    'JOIN songs s ON s.id = f.song_id JOIN albums al ON al.id = s.album_id '
    'WHERE f.location_id = $_loc',
  );
}
