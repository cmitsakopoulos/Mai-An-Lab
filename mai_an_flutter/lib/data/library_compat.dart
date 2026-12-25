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
///   always right however a row came to change.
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
  'tracks': '''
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

/// The track-count recount of album [a] (an SQL expression for its id) and
/// the album and track counts of its artist.
String _recountAlbum(String a) =>
    '''
  UPDATE albums SET track_count = (
    SELECT COUNT(*) FROM files f JOIN songs s ON s.id = f.song_id
    WHERE s.album_id = albums.id AND f.location_id = $_loc)
  WHERE id = $a;
  UPDATE artists SET
    track_count = (SELECT COALESCE(SUM(track_count), 0) FROM albums
                   WHERE artist_id = artists.id),
    album_count = (SELECT COUNT(*) FROM albums
                   WHERE artist_id = artists.id AND track_count > 0)
  WHERE id = (SELECT artist_id FROM albums WHERE id = $a);''';

String _recountArtist(String a) => '''
  UPDATE artists SET
    track_count = (SELECT COALESCE(SUM(track_count), 0) FROM albums
                   WHERE artist_id = artists.id),
    album_count = (SELECT COUNT(*) FROM albums
                   WHERE artist_id = artists.id AND track_count > 0)
  WHERE id = $a;''';

/// The search row of file [f] (an SQL expression for its id).
String _ftsRow(String f) =>
    '''
  SELECT $f, s.title, al.title, ar.name FROM files f2
  JOIN songs s ON s.id = f2.song_id
  LEFT JOIN albums al ON al.id = s.album_id
  LEFT JOIN artists ar ON ar.id = al.artist_id
  WHERE f2.id = $f''';

final _triggers = <String, String>{
  // ── counts ──
  'trg_cx_files_ai':
      '''
    CREATE TRIGGER trg_cx_files_ai AFTER INSERT ON files
    BEGIN
      ${_recountAlbum('(SELECT album_id FROM songs WHERE id = NEW.song_id)')}
    END''',
  'trg_cx_files_ad':
      '''
    CREATE TRIGGER trg_cx_files_ad AFTER DELETE ON files
    BEGIN
      ${_recountAlbum('(SELECT album_id FROM songs WHERE id = OLD.song_id)')}
    END''',
  'trg_cx_files_au':
      '''
    CREATE TRIGGER trg_cx_files_au AFTER UPDATE OF song_id, location_id ON files
    BEGIN
      ${_recountAlbum('(SELECT album_id FROM songs WHERE id = OLD.song_id)')}
      ${_recountAlbum('(SELECT album_id FROM songs WHERE id = NEW.song_id)')}
    END''',
  'trg_cx_songs_au':
      '''
    CREATE TRIGGER trg_cx_songs_au AFTER UPDATE OF album_id ON songs
    WHEN OLD.album_id IS NOT NEW.album_id
    BEGIN
      ${_recountAlbum('OLD.album_id')}
      ${_recountAlbum('NEW.album_id')}
    END''',
  'trg_cx_songs_ad':
      '''
    CREATE TRIGGER trg_cx_songs_ad AFTER DELETE ON songs
    BEGIN
      ${_recountAlbum('OLD.album_id')}
    END''',
  'trg_cx_albums_ai':
      '''
    CREATE TRIGGER trg_cx_albums_ai AFTER INSERT ON albums
    BEGIN
      ${_recountArtist('NEW.artist_id')}
    END''',
  'trg_cx_albums_ad':
      '''
    CREATE TRIGGER trg_cx_albums_ad AFTER DELETE ON albums
    BEGIN
      ${_recountArtist('OLD.artist_id')}
    END''',
  'trg_cx_albums_au':
      '''
    CREATE TRIGGER trg_cx_albums_au AFTER UPDATE OF artist_id ON albums
    WHEN OLD.artist_id IS NOT NEW.artist_id
    BEGIN
      ${_recountArtist('OLD.artist_id')}
      ${_recountArtist('NEW.artist_id')}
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
      UPDATE fts_search SET
        title = NEW.title,
        album = (SELECT title FROM albums WHERE id = NEW.album_id),
        artist = (SELECT ar.name FROM albums al JOIN artists ar
                  ON ar.id = al.artist_id WHERE al.id = NEW.album_id)
      WHERE rowid IN (SELECT id FROM files WHERE song_id = NEW.id
                      AND location_id = $_loc);
    END''',
  'trg_fx_albums_au':
      '''
    CREATE TRIGGER trg_fx_albums_au AFTER UPDATE OF title, artist_id ON albums
    BEGIN
      UPDATE fts_search SET
        album = NEW.title,
        artist = (SELECT name FROM artists WHERE id = NEW.artist_id)
      WHERE rowid IN (SELECT f.id FROM files f JOIN songs s ON s.id = f.song_id
                      WHERE s.album_id = NEW.id AND f.location_id = $_loc);
    END''',
  'trg_fx_artists_au':
      '''
    CREATE TRIGGER trg_fx_artists_au AFTER UPDATE OF name ON artists
    BEGIN
      UPDATE fts_search SET artist = NEW.name
      WHERE rowid IN (SELECT f.id FROM files f JOIN songs s ON s.id = f.song_id
                      JOIN albums al ON al.id = s.album_id
                      WHERE al.artist_id = NEW.id AND f.location_id = $_loc);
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
  for (final name in _triggers.keys) {
    db.execute('DROP TRIGGER IF EXISTS $name');
    db.execute(_triggers[name]!);
  }
}

/// Takes the triggers away for a bulk write ([installLibraryCompat] and
/// [rebuildLibraryCompat] put back and recount what they kept).
void suspendLibraryCompatTriggers(Database db) {
  for (final name in _triggers.keys) {
    db.execute('DROP TRIGGER IF EXISTS $name');
  }
}

/// Counts and the search index made again from the tables: after the 4.5
/// migration, and after anything that changed rows with the triggers away.
void rebuildLibraryCompat(Database db) {
  db.execute(
    'UPDATE albums SET track_count = (SELECT COUNT(*) FROM files f '
    'JOIN songs s ON s.id = f.song_id WHERE s.album_id = albums.id '
    'AND f.location_id = $_loc)',
  );
  db.execute(
    'UPDATE artists SET '
    'track_count = (SELECT COALESCE(SUM(track_count), 0) FROM albums '
    'WHERE artist_id = artists.id), '
    'album_count = (SELECT COUNT(*) FROM albums '
    'WHERE artist_id = artists.id AND track_count > 0)',
  );
  db.execute('DELETE FROM fts_search');
  db.execute(
    'INSERT INTO fts_search(rowid, title, album, artist) '
    'SELECT t.id, t.title, al.title, ar.name FROM tracks t '
    'JOIN albums al ON al.id = t.album_id '
    'JOIN artists ar ON ar.id = al.artist_id',
  );
}
