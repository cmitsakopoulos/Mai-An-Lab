import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'catalogue.dart';
import 'entities.dart';
import 'import_3x.dart';
import 'schema.dart';

/// What [adoptFletLibrary] kept.
class AdoptResult {
  const AdoptResult({
    required this.songs,
    required this.files,
    required this.plays,
    required this.listens,
    required this.playOrphans,
    required this.playlists,
    required this.entries,
    required this.missingEntries,
    required this.features,
    required this.neighbours,
    required this.partitions,
    required this.aliases,
    required this.artists,
    required this.albums,
    this.backup,
  });

  final int songs, files;

  /// All plays, and those that count as listens (`completed`).
  final int plays, listens;

  /// Plays of files that have left the phone: kept apart, see
  /// `play_orphans`.
  final int playOrphans;
  final int playlists, entries;

  /// Playlist rows of files that have left the phone, kept in
  /// `playlist_missing`.
  final int missingEntries;
  final int features, neighbours, partitions, aliases, artists, albums;

  /// The copy made before anything changed, if one was asked for.
  final String? backup;

  Map<String, Object?> toJson() => {
    'songs': songs,
    'files': files,
    'plays': plays,
    'listens': listens,
    'playOrphans': playOrphans,
    'playlists': playlists,
    'entries': entries,
    'missingEntries': missingEntries,
    'features': features,
    'neighbours': neighbours,
    'partitions': partitions,
    'aliases': aliases,
    'artists': artists,
    'albums': albums,
    'backup': backup,
  };
}

/// The migration found something it could not carry over. Nothing was
/// changed: the database is as it was.
class AdoptFailure implements Exception {
  AdoptFailure(this.message);
  final String message;
  @override
  String toString() => 'AdoptFailure: $message';
}

/// The Flet library's tables, which schema 2 replaces.
const _legacyTables = [
  'tracks',
  'albums',
  'artists',
  'play_counts',
  'playback_history',
  'playlist_tracks',
  'playlists',
  'playlist_rules',
  'track_neighbors',
  'track_partitions',
  'artist_aliases',
  'feature_cache',
];

/// Takes a phone library, the Flet tables with or without the 4.0 catalogue
/// beside them, to schema 2: every song, file, play, playlist row, analysis
/// and alias moves to the new tables, and the Flet tables go.
///
/// **Safe by construction.** A copy is made first when [backupTo] is given
/// (`VACUUM INTO`, never over a file that is there). Everything then happens
/// in one transaction, and before it commits the result is checked against
/// the old tables: every track has its song and file, every history row its
/// play (or its place in `play_orphans`), every playlist row its entry (or
/// its place in `playlist_missing`), every analysis, neighbour and
/// partition its song, every playlist its id. Anything off throws
/// [AdoptFailure] and the transaction is undone: no half migration.
///
/// Returns null when there is nothing to adopt (no Flet tables in the way).
///
/// The caller installs its own triggers again afterwards: they all go, as
/// the tables they watch are rebuilt (the Flet library's search index and
/// counts, the Mac companion log). Must not be called inside a transaction.
///
/// Run the phone's play-count repair first (`recountPlays`): the listens
/// are counted from the history, so a count the history doesn't support is
/// not carried over.
AdoptResult? adoptFletLibrary(
  Database db, {
  required String name,
  String? locationUid,
  String? backupTo,
}) {
  if (!hasFletNames(db)) return null;
  if (!db.autocommit) {
    throw StateError('adoptFletLibrary needs no transaction open');
  }
  String? backup;
  if (backupTo != null && !File(backupTo).existsSync()) {
    db.execute('VACUUM INTO ?', [backupTo]);
    backup = backupTo;
  }

  final cat = Catalogue(db);
  // Every track is a song with a file, and every history row a play, first.
  importPhoneLibrary(cat, locationUid: locationUid, name: name);
  final loc = locationUid == null
      ? cat.selfLocation(kind: 'phone', name: name)
      : cat.ensureLocation(uid: locationUid, kind: 'phone', name: name);
  final device =
      db.select('SELECT uid FROM locations WHERE id = ?', [loc]).first['uid']
          as String;
  // This library's own location, whatever way it was named.
  db.execute(
    "INSERT OR IGNORE INTO catalogue_meta (key, value) VALUES ('self_location', ?)",
    [device],
  );

  int n(String sql, [List<Object?> args = const []]) =>
      db.select(sql, args).first.values.first as int;
  bool has(String t) => db.select(
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
    [t],
  ).isNotEmpty;
  Set<String> cols(String t) => {
    for (final c in db.select('PRAGMA table_info("$t")')) c['name'] as String,
  };

  final songsBefore = n('SELECT COUNT(*) FROM songs');
  final filesBefore = n('SELECT COUNT(*) FROM files');

  late AdoptResult result;
  inTransactionWithoutKeys(db, () {
    // The triggers go: they watch tables that are renamed or rebuilt.
    for (final r
        in db
            .select("SELECT name FROM sqlite_master WHERE type = 'trigger'")
            .toList()) {
      db.execute('DROP TRIGGER IF EXISTS "${r['name']}"');
    }
    for (final t in _legacyTables) {
      if (has(t)) db.execute('ALTER TABLE "$t" RENAME TO "legacy_$t"');
    }

    var aliases = 0;
    applySchema2(
      db,
      afterNewTables: (ent) {
        // The names the library showed are the ones the rows keep: a song's
        // own tag may spell its artist differently ("Beyonce"). Aliases
        // first, as songs are linked through them.
        if (has('legacy_artists')) {
          for (final r in db.select(
            'SELECT name FROM legacy_artists ORDER BY id',
          )) {
            ent.artist(r['name'] as String);
          }
        }
        if (has('legacy_artist_aliases')) {
          for (final r in db.select(
            'SELECT alias, canonical, enrichment, created_at '
            'FROM legacy_artist_aliases ORDER BY created_at, alias',
          )) {
            final alias = r['alias'] as String,
                canonical = r['canonical'] as String;
            final target = ent.artist(canonical);
            if (Entities.keyOf(alias) == Entities.keyOf(canonical)) continue;
            db.execute(
              'INSERT OR IGNORE INTO artist_aliases '
              '(alias_key, alias, artist_id, enrichment, created) '
              'VALUES (?, ?, ?, ?, ?)',
              [
                Entities.keyOf(alias),
                alias.trim(),
                target,
                r['enrichment'],
                (r['created_at'] as num?)?.toDouble() ?? Catalogue.now(),
              ],
            );
            aliases++;
          }
        }
        if (has('legacy_albums') && has('legacy_artists')) {
          for (final r in db.select(
            'SELECT al.title, ar.name FROM legacy_albums al '
            'JOIN legacy_artists ar ON ar.id = al.artist_id ORDER BY al.id',
          )) {
            ent.album(ent.artist(r['name'] as String), r['title'] as String);
          }
        }
      },
    );

    // What an album's genre bucket was.
    if (has('legacy_albums') &&
        cols('legacy_albums').contains('genre_bucket')) {
      final ent = Entities(db);
      for (final r in db.select(
        'SELECT al.title, al.genre_bucket, ar.name FROM legacy_albums al '
        'JOIN legacy_artists ar ON ar.id = al.artist_id '
        'WHERE al.genre_bucket IS NOT NULL',
      )) {
        final artist = ent.artist(r['name'] as String);
        db.execute(
          'UPDATE albums SET genre_bucket = ? WHERE artist_id = ? AND fold = ?',
          [r['genre_bucket'], artist, Entities.keyOf(r['title'] as String)],
        );
      }
    }

    // Playlists keep their ids; their rows become entries of songs.
    var playlists = 0, entries = 0, missing = 0, legacyRows = 0;
    if (has('legacy_playlists')) {
      final hasRules = has('legacy_playlist_rules');
      for (final p in db.select(
        'SELECT p.id, p.name, p.created, p.color, '
        '${hasRules ? '(SELECT rule FROM legacy_playlist_rules r WHERE r.playlist_id = p.id)' : 'NULL'} AS rule '
        'FROM legacy_playlists p ORDER BY p.id',
      )) {
        db.execute(
          'INSERT INTO playlists (id, uid, name, color, smart, created) '
          'VALUES (?, ?, ?, ?, ?, ?)',
          [
            p['id'],
            cat.newUid(),
            p['name'],
            p['color'],
            p['rule'],
            p['created'],
          ],
        );
        playlists++;
      }
      if (has('legacy_playlist_tracks')) {
        // A row of a playlist that is no longer there (Flet deleted with
        // foreign keys off) belongs to nothing: it is left behind.
        legacyRows = n(
          'SELECT COUNT(*) FROM legacy_playlist_tracks '
          'WHERE playlist_id IN (SELECT id FROM legacy_playlists)',
        );
        final find = db.prepare(
          'SELECT song_id FROM files WHERE location_id = ? AND path = ?',
        );
        try {
          var lastPlaylist = -1;
          var rank = 0;
          for (final r in db.select(
            'SELECT playlist_id, track_path, order_index '
            'FROM legacy_playlist_tracks '
            'WHERE playlist_id IN (SELECT id FROM legacy_playlists) '
            'ORDER BY playlist_id, order_index, id',
          )) {
            final pid = r['playlist_id'] as int;
            if (pid != lastPlaylist) {
              lastPlaylist = pid;
              rank = 0;
            }
            rank++;
            final path = r['track_path'] as String;
            final hit = find.select([loc, path]);
            if (hit.isEmpty) {
              db.execute(
                'INSERT OR IGNORE INTO playlist_missing '
                '(playlist_id, path, position) VALUES (?, ?, ?)',
                [pid, path, rank.toDouble()],
              );
              missing++;
            } else {
              db.execute(
                'INSERT INTO playlist_entries '
                '(uid, playlist_id, song_id, position) VALUES (?, ?, ?, ?)',
                [cat.newUid(), pid, hit.first['song_id'], rank.toDouble()],
              );
              entries++;
            }
          }
        } finally {
          find.close();
        }
      }
    }

    // Plays of files that are gone stay, apart.
    var orphans = 0;
    if (has('legacy_playback_history')) {
      final hc = cols('legacy_playback_history');
      db.execute(
        'INSERT OR IGNORE INTO play_orphans '
        '(path, at, event, seconds, source, device) '
        'SELECT h.track_path, h.played_at, h.event, '
        '${hc.contains('listened_s') ? 'h.listened_s' : 'NULL'}, '
        "CASE WHEN h.seed_path IS NOT NULL THEN 'jarvis' END, '' "
        'FROM legacy_playback_history h WHERE NOT EXISTS '
        '(SELECT 1 FROM files f WHERE f.location_id = ? AND f.path = h.track_path)',
        [loc],
      );
      orphans = n('SELECT COUNT(*) FROM play_orphans');
    }

    // The analysis, the stations' coordinates and the graph.
    var features = 0, neighbours = 0, partitions = 0;
    if (has('legacy_play_counts')) {
      final pc = cols('legacy_play_counts');
      String col(String c) => pc.contains(c) ? 'pc.$c' : 'NULL';
      if (pc.contains('features_version')) {
        // The scalars the track row also carries (older libraries wrote them
        // there): the play count row's, unless it has none.
        final tc = cols('legacy_tracks');
        String scalar(String c) => !tc.contains(c)
            ? col(c)
            : !pc.contains(c)
            ? 't.$c'
            : 'CASE WHEN COALESCE(pc.$c, 0) > 0 THEN pc.$c ELSE t.$c END';
        db.execute(
          'INSERT OR IGNORE INTO song_features (song_id, version, bpm, energy, '
          'brightness, rolloff, beat_strength, spectral_flatness, '
          'spectral_contrast, key_index, timbre) '
          'SELECT f.song_id, pc.features_version, ${scalar('bpm')}, '
          '${scalar('energy')}, ${scalar('brightness')}, ${col('rolloff')}, '
          '${col('beat_strength')}, ${col('spectral_flatness')}, '
          '${col('spectral_contrast')}, ${col('key_index')}, ${col('timbre')} '
          'FROM legacy_play_counts pc JOIN files f ON f.location_id = ? '
          'AND f.path = pc.track_path '
          'LEFT JOIN legacy_tracks t ON t.path = pc.track_path '
          'WHERE COALESCE(pc.features_version, 0) > 0',
          [loc],
        );
        features = n('SELECT COUNT(*) FROM song_features');
      }
      if (cols('legacy_tracks').contains('bpm')) {
        // Scalars only (version 0: not an analysis, so the song still waits
        // for one).
        db.execute(
          'INSERT OR IGNORE INTO song_features (song_id, version, bpm, energy, '
          'brightness) SELECT f.song_id, 0, t.bpm, '
          '${cols('legacy_tracks').contains('energy') ? 't.energy' : 'NULL'}, '
          '${cols('legacy_tracks').contains('brightness') ? 't.brightness' : 'NULL'} '
          'FROM legacy_tracks t JOIN files f ON f.location_id = ? '
          'AND f.path = t.path WHERE COALESCE(t.bpm, 0) > 0 '
          'OR ${cols('legacy_tracks').contains('energy') ? 'COALESCE(t.energy, 0) > 0' : '0'} '
          'OR ${cols('legacy_tracks').contains('brightness') ? 'COALESCE(t.brightness, 0) > 0' : '0'}',
          [loc],
        );
      }
      if (pc.contains('pca_coords')) {
        db.execute(
          'INSERT OR IGNORE INTO song_pca (song_id, coords, cluster_id) '
          'SELECT f.song_id, pc.pca_coords, ${col('cluster_id')} '
          'FROM legacy_play_counts pc JOIN files f ON f.location_id = ? '
          'AND f.path = pc.track_path WHERE pc.pca_coords IS NOT NULL',
          [loc],
        );
      }
    }
    if (has('legacy_track_neighbors')) {
      db.execute(
        'INSERT OR IGNORE INTO song_neighbors '
        '(song_id, neighbor_id, weight, edge_kind) '
        'SELECT a.song_id, b.song_id, k.weight, k.edge_kind '
        'FROM legacy_track_neighbors k '
        'JOIN files a ON a.location_id = ? AND a.path = k.track_path '
        'JOIN files b ON b.location_id = ? AND b.path = k.neighbor_path',
        [loc, loc],
      );
      neighbours = n('SELECT COUNT(*) FROM song_neighbors');
    }
    if (has('legacy_track_partitions')) {
      db.execute(
        'INSERT OR IGNORE INTO song_partitions (song_id, mood, islet_id) '
        'SELECT f.song_id, k.mood, k.islet_id FROM legacy_track_partitions k '
        'JOIN files f ON f.location_id = ? AND f.path = k.track_path '
        'WHERE k.mood IS NOT NULL',
        [loc],
      );
      partitions = n('SELECT COUNT(*) FROM song_partitions');
    }

    // ── Before it commits: is everything that was there, still there? ──
    void check(bool ok, String what) {
      if (!ok) throw AdoptFailure(what);
    }

    check(
      n('SELECT COUNT(*) FROM songs') == songsBefore,
      'the number of songs changed',
    );
    check(
      n('SELECT COUNT(*) FROM files') == filesBefore,
      'the number of files changed',
    );
    if (has('legacy_tracks')) {
      final lost = n(
        'SELECT COUNT(*) FROM legacy_tracks t WHERE NOT EXISTS '
        '(SELECT 1 FROM files f WHERE f.location_id = ? AND f.path = t.path)',
        [loc],
      );
      check(lost == 0, '$lost tracks have no song');
    }
    if (has('legacy_playback_history')) {
      const mapped =
          "CASE WHEN h.event IN ('completed', 'skipped_early', 'played') "
          "THEN h.event ELSE 'played' END";
      final lost = n(
        'SELECT COUNT(*) FROM (SELECT DISTINCT f.song_id AS s, h.played_at AS at, '
        '$mapped AS e FROM legacy_playback_history h JOIN files f '
        'ON f.location_id = ? AND f.path = h.track_path) x WHERE NOT EXISTS '
        '(SELECT 1 FROM plays p WHERE p.song_id = x.s AND p.at = x.at AND p.event = x.e)',
        [loc],
      );
      check(lost == 0, '$lost plays are missing from the new history');
      final gone = n(
        'SELECT COUNT(*) FROM (SELECT DISTINCT h.track_path, h.played_at, h.event '
        'FROM legacy_playback_history h WHERE NOT EXISTS (SELECT 1 FROM files f '
        'WHERE f.location_id = ? AND f.path = h.track_path))',
        [loc],
      );
      check(
        gone == orphans,
        'plays of removed files: $gone before, $orphans kept',
      );
    }
    if (has('legacy_playlists')) {
      check(
        n('SELECT COUNT(*) FROM playlists') ==
            n('SELECT COUNT(*) FROM legacy_playlists'),
        'a playlist was lost',
      );
    }
    if (has('legacy_playlist_tracks')) {
      check(
        entries + missing == legacyRows,
        'playlist rows: $legacyRows before, ${entries + missing} kept',
      );
    }
    if (has('legacy_play_counts') &&
        cols('legacy_play_counts').contains('features_version')) {
      final want = n(
        'SELECT COUNT(DISTINCT f.song_id) FROM legacy_play_counts pc JOIN files f '
        'ON f.location_id = ? AND f.path = pc.track_path '
        'WHERE COALESCE(pc.features_version, 0) > 0',
        [loc],
      );
      check(features == want, 'analyses: $want before, $features kept');
    }
    if (has('legacy_track_neighbors')) {
      final want = n(
        'SELECT COUNT(*) FROM (SELECT DISTINCT a.song_id, b.song_id, k.edge_kind '
        'FROM legacy_track_neighbors k '
        'JOIN files a ON a.location_id = ? AND a.path = k.track_path '
        'JOIN files b ON b.location_id = ? AND b.path = k.neighbor_path)',
        [loc, loc],
      );
      check(neighbours == want, 'neighbours: $want before, $neighbours kept');
    }
    check(
      n('SELECT COUNT(*) FROM songs WHERE album_id IS NULL') == 0,
      'a song has no album',
    );

    result = AdoptResult(
      songs: songsBefore,
      files: filesBefore,
      plays: n('SELECT COUNT(*) FROM plays'),
      listens: n("SELECT COUNT(*) FROM plays WHERE event = 'completed'"),
      playOrphans: orphans,
      playlists: playlists,
      entries: entries,
      missingEntries: missing,
      features: features,
      neighbours: neighbours,
      partitions: partitions,
      aliases: aliases,
      artists: n('SELECT COUNT(*) FROM artists'),
      albums: n('SELECT COUNT(*) FROM albums'),
      backup: backup,
    );

    for (final t in _legacyTables) {
      db.execute('DROP TABLE IF EXISTS "legacy_$t"');
    }
  });
  cat.normalised = true;
  return result;
}
