import 'package:mai_an_core/catalogue.dart' show Catalogue;
import 'package:sqlite3/sqlite3.dart';

import '../core/db_worker.dart';
import 'catalogue_sync.dart' show phoneLocation;
import 'library_compat.dart';
import 'library_repository.dart';

/// Every song this phone has no file of (4.5), as grey rows of the Library:
/// the catalogue is the same on every device, the files are not. Each row
/// says where the song is held and carries the size of the best copy, so the
/// phone can say what a download costs before it asks the Mac.
///
/// The best copy is what the Mac would send: on a connected device, a Mac
/// before another phone (only a Mac can serve a file), lossless before lossy,
/// then the higher bitrate.
List<Track> greyTracksJob(Database db) => _grey(db);

/// The grey songs of one playlist, in the playlist's order (an entry twice
/// shows twice). Plain playlists only list what is held here, so these are
/// what the page keeps in its own "Not on this phone" section.
DbJob<List<Track>> greyInPlaylistJob(int playlistId) =>
    (db) => _grey(db, playlist: playlistId);

/// The grey songs of [genre], as `tracksByGenreJob` finds those here.
DbJob<List<Track>> greyInGenreJob(String genre) =>
    (db) => _grey(db, genre: genre);

/// Song [uid] as a grey row, or null (unknown, or this phone has a file).
Track? greyTrackJob(Database db, String uid) {
  final r = _grey(db, uid: uid);
  return r.isEmpty ? null : r.first;
}

List<Track> _grey(Database db, {int? playlist, String? uid, String? genre}) {
  // A library still in the old layout (or a test's) has no songs to list.
  final has = db.select(
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'songs'",
  );
  if (has.isEmpty) return const [];
  final rows = db.select(
    '''
    WITH me AS (
      SELECT l.id FROM locations l WHERE l.uid =
        (SELECT value FROM catalogue_meta WHERE key = 'self_location')),
    best AS (
      SELECT f.song_id, f.codec, f.bitrate, f.size, f.duration AS fdur,
             f.sample_rate, f.bit_depth,
             f.added, ${Catalogue.locationName} AS loc, l.kind AS lkind, l.online AS online,
             d.name AS device,
             ROW_NUMBER() OVER (
               PARTITION BY f.song_id
               ORDER BY COALESCE(l.online, 1) DESC,
                        CASE WHEN l.kind = 'phone' THEN 1 ELSE 0 END,
                        CASE WHEN UPPER(COALESCE(f.codec, '')) IN
                          ('FLAC', 'WAV', 'AIFF', 'AIF', 'ALAC', 'APE', 'WV')
                          THEN 0 ELSE 1 END,
                        COALESCE(f.bitrate, 0) DESC, f.id) AS rn
      FROM files f
      JOIN locations l ON l.id = f.location_id
      LEFT JOIN devices d ON d.uid = l.device
      WHERE f.location_id NOT IN (SELECT id FROM me))
    SELECT s.id AS sid, s.uid, s.title, s.track_no, s.duration, s.album_id,
           s.created, COALESCE($ownArtist, ar.name) AS artist,
           (SELECT group_concat(x.artist_id) FROM song_artists x
            WHERE x.song_id = s.id AND x.role IN ('main', 'featured'))
             AS artist_ids,
           (SELECT group_concat(a.name, ' · ') FROM song_artists x
            JOIN artists a ON a.id = x.artist_id
            WHERE x.song_id = s.id AND x.role IN ('main', 'featured'))
             AS names,
           al.title AS album,
           b.codec, b.bitrate, b.size, b.sample_rate, b.bit_depth, b.fdur, b.added, b.loc, b.lkind,
           b.online, b.device
    ${playlist == null ? 'FROM songs s' : 'FROM playlist_entries e JOIN songs s ON s.id = e.song_id'}
    LEFT JOIN albums al ON al.id = s.album_id
    LEFT JOIN artists ar ON ar.id = al.artist_id
    LEFT JOIN best b ON b.song_id = s.id AND b.rn = 1
    WHERE s.id NOT IN (
      SELECT f.song_id FROM files f WHERE f.location_id IN (SELECT id FROM me))
    ${playlist == null ? '' : 'AND e.playlist_id = ?'}
    ${uid == null ? '' : 'AND s.uid = ?'}
    ${genre == null ? '' : "AND ((',' || COALESCE(al.genre_bucket, al.genre, '') || ',') LIKE ? OR al.genre LIKE ?)"}
    ORDER BY ${playlist == null ? 's.id' : 'e.position, e.id'}
  ''',
    [
      ?playlist,
      ?uid,
      if (genre != null) ...['%,$genre,%', '%$genre%'],
    ],
  );
  return [for (final r in rows) greyTrackFromRow(r)];
}

/// A grey row. The id is the negative of the song's, so it never meets a
/// file's id; the path is empty because there is no file here.
Track greyTrackFromRow(Row r) {
  final title = (r['title'] as String?) ?? '';
  final online = (r['online'] as int?) != 0;
  final kind = r['lkind'] as String?;
  final loc = r['loc'] as String?;
  final device = (r['device'] as String?)?.trim();
  final String place;
  if (loc == null) {
    place = 'Nowhere';
  } else {
    final who = device != null && device.isNotEmpty
        ? device
        : (kind == 'phone' ? 'another phone' : 'a computer');
    // A phone's location goes by its device's name: said once.
    final at = loc == who ? '' : ' · $loc';
    place = 'On $who$at${online ? '' : ' (not connected)'}';
  }
  return Track(
    id: -(r['sid'] as int),
    path: '',
    title: title.isEmpty ? 'Unknown' : title,
    artist: _or(r['artist'] as String?, 'Unknown'),
    album: _or(r['album'] as String?, 'Unknown'),
    duration: ((r['fdur'] as num?) ?? (r['duration'] as num?))?.toDouble() ?? 0,
    format: ((r['codec'] as String?) ?? '').toLowerCase(),
    trackNum: r['track_no'] as int?,
    addedDate: ((r['added'] as num?) ?? (r['created'] as num?))?.toDouble(),
    albumId: r['album_id'] as int?,
    artistIds: artistIdsOf(r['artist_ids']),
    names: r['names'] as String? ?? '',
    bitrate: r['bitrate'] as num?,
    songUid: r['uid'] as String,
    onPhone: false,
    place: place,
    size: r['size'] as int?,
    sampleRate: r['sample_rate'] as num?,
    bitDepth: r['bit_depth'] as num?,
    canGet: loc != null && kind != 'phone' && online,
  );
}

String _or(String? v, String fallback) =>
    (v == null || v.isEmpty) ? fallback : v;

/// The other places the song of the file at [path] is held (4.5): the name
/// of each location but this phone's that has a file of it, connected or
/// not. Empty when this phone has the only copy anywhere.
DbJob<List<String>> otherCopiesJob(String path) => (db) {
  final has = db.select(
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'songs'",
  );
  if (has.isEmpty) return const [];
  final me = phoneLocation(db);
  return [
    for (final r in db.select(
      '''
      SELECT DISTINCT ${Catalogue.locationName} AS name FROM files g
      JOIN files f ON f.song_id = g.song_id AND f.location_id <> g.location_id
      JOIN locations l ON l.id = f.location_id
      WHERE g.location_id = ? AND g.path = ?
      ORDER BY name
      ''',
      [me, path],
    ))
      r['name'] as String,
  ];
};
