import 'package:sqlite3/sqlite3.dart';

import '../stream/stream_path.dart';
import 'library_compat.dart';

/// The songs that play here only streamed: no file at this phone, one at a
/// computer. The Flet queries (`tracks`, `play_counts`) list this phone's
/// files, so whatever chooses songs by how they sound adds these to them,
/// after them. Their path is [streamPath]'s.
const _away = '''
  NOT EXISTS (SELECT 1 FROM files f WHERE f.song_id = s.id AND f.location_id =
    (SELECT l.id FROM locations l WHERE l.uid =
      (SELECT value FROM catalogue_meta WHERE key = 'self_location')))
  AND EXISTS (SELECT 1 FROM files f JOIN locations l ON l.id = f.location_id
    WHERE f.song_id = s.id AND l.kind <> 'phone' AND COALESCE(l.online, 1) <> 0)''';

const _path = "'$streamPathPrefix' || s.uid";

const _shown = 'COALESCE($ownArtist, ar.name)';

const _albums = '''
  LEFT JOIN albums al ON al.id = s.album_id
  LEFT JOIN artists ar ON ar.id = al.artist_id''';

/// A library still in the old layout (or a test's) has no songs to list.
bool _hasSongs(Database db) => db
    .select(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'songs'",
    )
    .isNotEmpty;

/// How many there are, how many of them are analysed, how many have
/// coordinates, and how many are analysed and wait for theirs.
({int songs, int analysed, int withCoords, int waiting}) streamedCounts(
  Database db, [
  int featuresVersion = 5,
]) {
  if (!_hasSongs(db)) {
    return (songs: 0, analysed: 0, withCoords: 0, waiting: 0);
  }
  final r = db
      .select(
        '''
    SELECT COUNT(*) AS n,
           COUNT(CASE WHEN sf.timbre IS NOT NULL
                       AND COALESCE(sf.version, 0) >= ? THEN 1 END) AS analysed,
           COUNT(p.coords) AS coords,
           COUNT(CASE WHEN sf.timbre IS NOT NULL AND p.coords IS NULL
                       AND COALESCE(sf.version, 0) >= ? THEN 1 END) AS waiting
    FROM songs s
    LEFT JOIN song_features sf ON sf.song_id = s.id
    LEFT JOIN song_pca p ON p.song_id = s.id
    WHERE $_away
    ''',
        [featuresVersion, featuresVersion],
      )
      .first;
  return (
    songs: r['n'] as int,
    analysed: r['analysed'] as int,
    withCoords: r['coords'] as int,
    waiting: r['waiting'] as int,
  );
}

/// `get_tracks_with_features`' columns.
List<Row> streamedFeatures(Database db, int featuresVersion) => !_hasSongs(db)
    ? const []
    : db.select(
        '''
        SELECT $_path AS path, sf.timbre,
               COALESCE(sf.bpm, 0) AS bpm,
               COALESCE(sf.brightness, 0) AS brightness,
               COALESCE(sf.energy, 0) AS energy,
               COALESCE(sf.rolloff, 0) AS rolloff,
               COALESCE(sf.beat_strength, 0) AS beat_strength,
               COALESCE(sf.spectral_flatness, 0) AS spectral_flatness,
               COALESCE(sf.spectral_contrast, 0) AS spectral_contrast,
               COALESCE(sf.key_index, 0) AS key_index
        FROM songs s JOIN song_features sf ON sf.song_id = s.id
        WHERE sf.timbre IS NOT NULL AND COALESCE(sf.version, 0) >= ? AND $_away
        ORDER BY s.id
        ''',
        [featuresVersion],
      );

/// `get_tracks_pca_coords`' columns, with the play count.
List<Row> streamedCoords(Database db) => !_hasSongs(db)
    ? const []
    : db.select('''
        SELECT $_path AS path, p.coords AS pca_coords, p.cluster_id,
               COALESCE(sf.bpm, 0) AS bpm, COALESCE(sf.energy, 0) AS energy,
               (SELECT COUNT(*) FROM plays x
                 WHERE x.song_id = s.id AND x.event = 'completed') AS play_count,
               s.title, s.duration, $_shown AS artist,
               al.title AS album, al.genre AS genre
        FROM songs s JOIN song_pca p ON p.song_id = s.id
        LEFT JOIN song_features sf ON sf.song_id = s.id
        $_albums
        WHERE p.coords IS NOT NULL AND $_away
        ORDER BY s.id
      ''');

/// `get_artist_meta_for_paths`' columns.
List<Row> streamedArtistMeta(Database db) => !_hasSongs(db)
    ? const []
    : db.select('''
        SELECT $_path AS path, who.name AS artist,
               e.country AS country, e.genres AS genres, e.source AS source
        FROM songs s
        LEFT JOIN albums al ON al.id = s.album_id
        JOIN artists who ON who.id = COALESCE(
          (SELECT x.artist_id FROM song_artists x WHERE x.song_id = s.id
             AND x.role = 'main' AND x.position = 0), al.artist_id)
        LEFT JOIN artist_enrichment e ON e.artist_name = who.name
        WHERE $_away
        ORDER BY s.id
      ''');

/// The streamed songs played last, newest first: (path, when).
List<Row> streamedRecent(Database db, int limit) => !_hasSongs(db)
    ? const []
    : db.select(
        '''
        SELECT $_path AS path, MAX(p.at) AS last_played
        FROM plays p JOIN songs s ON s.id = p.song_id
        WHERE p.event IN ('played', 'completed') AND $_away
        GROUP BY s.id ORDER BY last_played DESC LIMIT ?
        ''',
        [limit],
      );

/// Song [path] (`song:<id>`) as `db_manager.get_track_full` gives a file,
/// wherever its files are; null when it isn't in the library.
Row? streamedTrack(Database db, String path) {
  final uid = streamedSong(path);
  if (uid == null || !_hasSongs(db)) return null;
  return db
      .select(
        '''
    SELECT -s.id AS id, $_path AS path, s.title, s.track_no AS track_num,
           COALESCE(s.duration, (SELECT MAX(f.duration) FROM files f
                                  WHERE f.song_id = s.id)) AS duration,
           (SELECT LOWER(f.codec) FROM files f WHERE f.song_id = s.id
             AND f.codec IS NOT NULL ORDER BY f.id LIMIT 1) AS format,
           COALESCE(sf.bpm, 0.0) AS bpm, COALESCE(sf.energy, 0.0) AS energy,
           COALESCE(sf.brightness, 0.0) AS brightness,
           $_shown AS artist, al.title AS album, al.year, al.genre,
           sf.timbre, COALESCE(sf.version, 0) AS features_version, s.uid
    FROM songs s
    LEFT JOIN song_features sf ON sf.song_id = s.id
    $_albums
    WHERE s.uid = ?
    ''',
        [uid],
      )
      .firstOrNull;
}

/// The other name of the song at [path]: a file here for a streamed one, the
/// streamed one for a file here. A song that was downloaded, or whose file
/// went, while it plays keeps the name it was started by.
String? otherNameOf(Database db, String path) {
  if (!_hasSongs(db)) return null;
  const here =
      '(SELECT l.id FROM locations l WHERE l.uid = '
      "(SELECT value FROM catalogue_meta WHERE key = 'self_location'))";
  final uid = streamedSong(path);
  final r = uid == null
      ? db.select(
          'SELECT $_path AS p FROM files f JOIN songs s ON s.id = f.song_id '
          'WHERE f.location_id = $here AND f.path = ?',
          [path],
        )
      : db.select(
          'SELECT f.path AS p FROM files f JOIN songs s ON s.id = f.song_id '
          'WHERE f.location_id = $here AND s.uid = ? ORDER BY f.id LIMIT 1',
          [uid],
        );
  return r.firstOrNull?['p'] as String?;
}
