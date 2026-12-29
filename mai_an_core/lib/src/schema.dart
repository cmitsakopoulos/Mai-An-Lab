import 'package:sqlite3/sqlite3.dart';

import 'catalogue.dart';
import 'entities.dart';
import 'lyrics.dart';
import 'sync_schema.dart';

/// Schema 2 (4.5): one library schema on every device. The 4.0 tables get
/// foreign keys and checks, and the library's other parts join them:
/// artists, albums, who sings a song, artwork, a song's analysis and
/// playlists by song.
///
/// The 4.0 tables are made first ([Catalogue.ensureSchema]); [upgradeSchema]
/// then rebuilds them with their keys and adds the rest, in one transaction.
///
/// A database that still holds the Flet library's own `artists`, `albums` or
/// `playlists` (the phone before its 4.5 migration) is left at schema 1: the
/// names are taken, and the phone moves them aside first.

const kSchemaVersion = 2;

/// The song events a play can have.
const kPlayEvents = ['completed', 'skipped_early', 'played'];

int schemaVersionOf(Database db) {
  final has = db.select(
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'catalogue_meta'",
  );
  if (has.isEmpty) return 0;
  final r = db.select("SELECT value FROM catalogue_meta WHERE key = 'schema'");
  return r.isEmpty ? 0 : int.tryParse('${r.first['value']}') ?? 1;
}

/// The Flet tables whose names schema 2 uses: `artists`, `albums` and
/// `playlists` (no `uid` there) and `artist_aliases` (`canonical`).
bool hasFletNames(Database db) {
  List<Object?> cols(String t) => [
    for (final c in db.select('PRAGMA table_info("$t")')) c['name'],
  ];
  for (final t in ['artists', 'albums', 'playlists']) {
    final c = cols(t);
    if (c.isNotEmpty && !c.contains('uid')) return true;
  }
  return cols('artist_aliases').contains('canonical');
}

/// Brings a catalogue (schema 1, or none yet) to schema 2. Returns whether it
/// is at schema 2 afterwards: false when the Flet library's tables are in the
/// way, or a transaction is open (the foreign keys can't be set aside inside
/// one), and then it runs the next time.
bool upgradeSchema(Database db) {
  if (schemaVersionOf(db) >= kSchemaVersion) {
    _createNew(db); // anything a later 2.x added
    return true;
  }
  if (hasFletNames(db) || !db.autocommit) return false;
  inTransactionWithoutKeys(db, () => applySchema2(db));
  return true;
}

void _addColumns(Database db, String table, List<String> cols) {
  final have = {
    for (final c in db.select('PRAGMA table_info($table)')) c['name'],
  };
  for (final c in cols) {
    if (!have.contains(c)) db.execute('ALTER TABLE $table ADD COLUMN $c TEXT');
  }
}

/// 5.3: which of a song's facts were found online ([Catalogue.foundFields]).
void _addFound(Database db) => _addColumns(db, 'songs', [
  for (final f in Catalogue.foundFields) 'found_$f',
  'alone', // by nobody else on its album (Entities)
]);

/// Runs [body] in one transaction with foreign keys set aside (they are put
/// back as they were, and checked before the commit): the way tables are
/// rebuilt. Must not be called inside a transaction.
void inTransactionWithoutKeys(Database db, void Function() body) {
  final fk = db.select('PRAGMA foreign_keys').first.values.first;
  db.execute('PRAGMA foreign_keys = OFF');
  try {
    db.execute('BEGIN IMMEDIATE');
    try {
      body();
      final bad = db.select('PRAGMA foreign_key_check');
      if (bad.isNotEmpty) {
        final r = bad.first;
        throw StateError(
          'Schema 2 would leave ${r['table']} row ${r['rowid']} pointing at a '
          'missing ${r['parent']}',
        );
      }
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  } finally {
    db.execute('PRAGMA foreign_keys = ${fk == 1 ? 'ON' : 'OFF'}');
  }
}

/// The steps of the upgrade, inside [inTransactionWithoutKeys]: the new
/// tables, [afterNewTables] (the library being adopted fills what the songs
/// are linked through: aliases), the 4.0 tables rebuilt with their keys,
/// every song linked, and the version stamped.
void applySchema2(Database db, {void Function(Entities)? afterNewTables}) {
  _createNew(db);
  afterNewTables?.call(Entities(db));
  _rebuildOld(db);
  Entities(db).linkAll();
  db.execute(
    "INSERT OR REPLACE INTO catalogue_meta (key, value) VALUES ('schema', ?)",
    ['$kSchemaVersion'],
  );
}

/// The tables schema 2 adds (idempotent).
void _createNew(Database db) {
  if (!db
      .select('PRAGMA table_info(locations)')
      .any((c) => c['name'] == 'device')) {
    db.execute('ALTER TABLE locations ADD COLUMN device TEXT');
  }
  if (!db
      .select('PRAGMA table_info(files)')
      .any((c) => c['name'] == 'sha256')) {
    db.execute('ALTER TABLE files ADD COLUMN sha256 TEXT');
  }
  _addFound(db);
  createSyncTables(db);
  createLyricsTable(db); // 5.1
  // 5.2 O2: an additive catalogue table. Existing local queues are separate.
  db.execute('''
    CREATE TABLE IF NOT EXISTS download_jobs (
      uid              TEXT PRIMARY KEY,
      requested_by     TEXT NOT NULL,
      target_device    TEXT NOT NULL,
      source           TEXT NOT NULL,
      tier             TEXT NOT NULL,
      items            TEXT NOT NULL,
      created          REAL NOT NULL,
      progress         TEXT NOT NULL,
      cancel_requested INTEGER NOT NULL DEFAULT 0 CHECK (cancel_requested IN (0, 1))
    ) WITHOUT ROWID''');
  db.execute(
    'CREATE INDEX IF NOT EXISTS idx_download_jobs_target '
    'ON download_jobs (target_device, created DESC, uid)',
  );
  // The devices that share this library, each as it names itself.
  db.execute('''
    CREATE TABLE IF NOT EXISTS devices (
      uid     TEXT PRIMARY KEY,
      name    TEXT NOT NULL,
      kind    TEXT NOT NULL,                -- phone | mac
      created REAL NOT NULL
    ) WITHOUT ROWID''');
  // 5.0 D2.2: what each device says about itself, for the household list:
  // its role, where it is reached, what it can do, when it last said so.
  // Never a key: keys stay in each device's settings.
  final have = {
    for (final c in db.select('PRAGMA table_info(devices)'))
      c['name'] as String,
  };
  for (final (col, type) in const [
    ('role', 'TEXT'),
    ('addrs', 'TEXT'),
    ('remote', 'TEXT'),
    ('seen', 'REAL'),
    ('can', 'TEXT'),
  ]) {
    if (!have.contains(col)) {
      db.execute('ALTER TABLE devices ADD COLUMN $col $type');
    }
  }
  // 5.2 C7: per-device storage format preference, synced across the household.
  // NULL/missing defaults to FormatProfile.original so existing installs stay unchanged.
  if (!have.contains('keep_format')) {
    db.execute('ALTER TABLE devices ADD COLUMN keep_format TEXT');
  }
  db.execute('''
    CREATE TABLE IF NOT EXISTS artists (
      id        INTEGER PRIMARY KEY AUTOINCREMENT,
      uid       TEXT NOT NULL UNIQUE,         -- derived from the folded name
      name      TEXT NOT NULL COLLATE NOCASE, -- as first seen
      fold      TEXT NOT NULL UNIQUE,         -- the folded name: its key
      sort_name TEXT,
      mbid      TEXT,                         -- MusicBrainz artist id
      country   TEXT,
      area      TEXT,
      genres    TEXT                          -- JSON [{"name": .., "count": ..}]
    )''');
  db.execute('''
    CREATE TABLE IF NOT EXISTS artist_aliases (
      alias_key  TEXT PRIMARY KEY,            -- the alias, folded
      alias      TEXT NOT NULL,
      artist_id  INTEGER NOT NULL REFERENCES artists(id) ON DELETE CASCADE,
      enrichment TEXT,                        -- the alias's own facts, kept
      created    REAL NOT NULL
    )''');
  db.execute('''
    CREATE TABLE IF NOT EXISTS artwork (
      hash   TEXT PRIMARY KEY,                -- of the image's bytes
      type   TEXT NOT NULL,                   -- image/jpeg, image/png, …
      size   INTEGER NOT NULL,
      width  INTEGER,
      height INTEGER,
      thumb  BLOB                             -- a small copy, synced
    )''');
  // 5.3: where a cover came from (`file` or `web`), the page of a larger one,
  // artists' pictures, which of an artist's facts were found online
  // (song_match/artists.dart; the rest a person set), and how a joint name
  // comes apart (credits.dart).
  _addColumns(db, 'artwork', const ['origin', 'url']);
  _addColumns(db, 'artists', const ['picture', 'found', 'parts']);
  db.execute('''
    CREATE TABLE IF NOT EXISTS albums (
      id           INTEGER PRIMARY KEY AUTOINCREMENT,
      uid          TEXT NOT NULL UNIQUE,      -- from the artist's and title's keys
      artist_id    INTEGER NOT NULL REFERENCES artists(id),  -- the album artist
      title        TEXT NOT NULL COLLATE NOCASE,
      fold         TEXT NOT NULL,             -- the folded title
      year         TEXT,                      -- what most of its songs say
      genre        TEXT,                      -- likewise
      genre_bucket TEXT,
      mb_release   TEXT,
      artwork      TEXT REFERENCES artwork(hash) ON DELETE SET NULL,
      UNIQUE (artist_id, fold)
    )''');
  db.execute(
    'CREATE INDEX IF NOT EXISTS idx_albums_artist ON albums(artist_id)',
  );
  db.execute('''
    CREATE TABLE IF NOT EXISTS song_artists (
      song_id   INTEGER NOT NULL REFERENCES songs(id) ON DELETE CASCADE,
      artist_id INTEGER NOT NULL REFERENCES artists(id),
      role      TEXT NOT NULL CHECK (role IN ('main', 'featured', 'composer')),
      position  INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (song_id, role, position)
    ) WITHOUT ROWID''');
  db.execute(
    'CREATE INDEX IF NOT EXISTS idx_song_artists_artist '
    'ON song_artists(artist_id)',
  );
  db.execute('''
    CREATE TABLE IF NOT EXISTS song_features (
      song_id           INTEGER PRIMARY KEY REFERENCES songs(id) ON DELETE CASCADE,
      version           INTEGER NOT NULL,     -- the analysis' version
      codec             TEXT,                 -- the file it was analysed from
      bpm               REAL,
      energy            REAL,
      brightness        REAL,
      rolloff           REAL,
      beat_strength     REAL,
      spectral_flatness REAL,
      spectral_contrast REAL,
      key_index         INTEGER,
      timbre            BLOB,
      analysed          REAL
    )''');
  db.execute('''
    CREATE TABLE IF NOT EXISTS playlists (
      id      INTEGER PRIMARY KEY AUTOINCREMENT,
      uid     TEXT NOT NULL UNIQUE,
      name    TEXT NOT NULL COLLATE NOCASE,   -- not unique: two devices may
                                              -- each make "Running"
      color   TEXT,
      smart   TEXT,                           -- the rule (JSON), if smart
      created INTEGER
    )''');
  db.execute('''
    CREATE TABLE IF NOT EXISTS playlist_entries (
      id          INTEGER PRIMARY KEY AUTOINCREMENT,
      uid         TEXT NOT NULL UNIQUE,
      playlist_id INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
      song_id     INTEGER NOT NULL REFERENCES songs(id) ON DELETE CASCADE,
      position    REAL NOT NULL               -- fractional: a move or an
                                              -- insert is one entry's change
    )''');
  _addColumns(db, 'playlists', const ['artwork']); // 5.3: a cover chosen
  db.execute(
    'CREATE INDEX IF NOT EXISTS idx_pe_playlist '
    'ON playlist_entries(playlist_id, position)',
  );
  db.execute(
    'CREATE INDEX IF NOT EXISTS idx_pe_song ON playlist_entries(song_id)',
  );

  // This device's own, never synced.
  //
  // What the stations draw on, rebuilt from the synced analysis.
  db.execute('''
    CREATE TABLE IF NOT EXISTS song_pca (
      song_id    INTEGER PRIMARY KEY REFERENCES songs(id) ON DELETE CASCADE,
      coords     BLOB,                        -- float32s
      cluster_id INTEGER
    )''');
  db.execute('''
    CREATE TABLE IF NOT EXISTS song_neighbors (
      song_id     INTEGER NOT NULL REFERENCES songs(id) ON DELETE CASCADE,
      neighbor_id INTEGER NOT NULL REFERENCES songs(id) ON DELETE CASCADE,
      weight      REAL NOT NULL,
      edge_kind   TEXT NOT NULL,
      PRIMARY KEY (song_id, neighbor_id, edge_kind)
    ) WITHOUT ROWID''');
  db.execute(
    'CREATE INDEX IF NOT EXISTS idx_neighbors_song '
    'ON song_neighbors(song_id, edge_kind, weight DESC)',
  );
  db.execute('''
    CREATE TABLE IF NOT EXISTS song_partitions (
      song_id  INTEGER NOT NULL REFERENCES songs(id) ON DELETE CASCADE,
      mood     TEXT NOT NULL,
      islet_id INTEGER,
      PRIMARY KEY (song_id, mood)
    ) WITHOUT ROWID''');
  db.execute(
    'CREATE INDEX IF NOT EXISTS idx_partitions_mood ON song_partitions(mood)',
  );
  // Files of this device whose song was deleted from the library (Delete
  // from library, here or on another device): the scanners pass over them
  // while they are unchanged, so a deleted song does not come back as a new
  // one. A file that changes, or leaves, is forgotten here.
  db.execute('''
    CREATE TABLE IF NOT EXISTS ignored_files (
      location_id INTEGER NOT NULL REFERENCES locations(id) ON DELETE CASCADE,
      path        TEXT NOT NULL,
      size        INTEGER,
      mtime       REAL,
      song_uid    TEXT,
      at          REAL NOT NULL,
      PRIMARY KEY (location_id, path)
    ) WITHOUT ROWID''');
  // What a library kept from before it had songs for them: a playlist row
  // and plays of a file that has left the phone. They come back to the song
  // when a file turns up at the same path ([Catalogue.addFile]).
  db.execute('''
    CREATE TABLE IF NOT EXISTS playlist_missing (
      playlist_id INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
      path        TEXT NOT NULL,
      position    REAL NOT NULL,
      PRIMARY KEY (playlist_id, path)
    ) WITHOUT ROWID''');
  db.execute(
    'CREATE INDEX IF NOT EXISTS idx_missing_path ON playlist_missing(path)',
  );
  db.execute('''
    CREATE TABLE IF NOT EXISTS play_orphans (
      path    TEXT NOT NULL,
      at      REAL NOT NULL,
      event   TEXT NOT NULL,
      seconds REAL,
      source  TEXT,
      device  TEXT NOT NULL DEFAULT '',
      PRIMARY KEY (path, at, event)
    ) WITHOUT ROWID''');
}

/// The 4.0 tables again, with keys and checks. Rows keep their ids.
void _rebuildOld(Database db) {
  // [select] gives each column's value when it isn't the column as it is.
  void rebuild(
    String table,
    String ddl,
    String columns, {
    Map<String, String> select = const {},
  }) {
    db.execute('DROP TABLE IF EXISTS ${table}_new');
    db.execute(
      ddl.replaceFirst('CREATE TABLE $table', 'CREATE TABLE ${table}_new'),
    );
    final cols = [for (final c in columns.split(',')) c.trim()];
    db.execute(
      'INSERT INTO ${table}_new (${cols.join(', ')}) '
      'SELECT ${[for (final c in cols) select[c] ?? c].join(', ')} FROM $table',
    );
    db.execute('DROP TABLE $table');
    db.execute('ALTER TABLE ${table}_new RENAME TO $table');
  }

  // Locations: the kinds are closed.
  rebuild(
    'locations',
    '''
    CREATE TABLE locations (
      id        INTEGER PRIMARY KEY AUTOINCREMENT,
      uid       TEXT UNIQUE NOT NULL,
      kind      TEXT NOT NULL CHECK (kind IN ('phone', 'folder', 'drive')),
      name      TEXT NOT NULL,
      root      TEXT,
      volume    TEXT,                   -- a drive's volume UUID
      is_master INTEGER NOT NULL DEFAULT 0,
      online    INTEGER NOT NULL DEFAULT 1,
      last_seen REAL,
      write_tags INTEGER NOT NULL DEFAULT 1, -- its files get the songs' tags
      device    TEXT                    -- the device that holds it: the only
                                        -- one that writes its file rows
    )''',
    'id, uid, kind, name, root, volume, is_master, online, last_seen, write_tags',
  );

  // Songs: an album and, where one is set, a cover.
  rebuild(
    'songs',
    '''
    CREATE TABLE songs (
      id           INTEGER PRIMARY KEY AUTOINCREMENT,
      uid          TEXT UNIQUE NOT NULL,
      title        TEXT,
      artist       TEXT,
      album_artist TEXT,
      album        TEXT,
      album_id     INTEGER REFERENCES albums(id),
      track_no     INTEGER,
      disc_no      INTEGER,
      year         TEXT,
      genre        TEXT,
      composer     TEXT,
      isrc         TEXT,
      lyrics       TEXT,
      artwork      TEXT REFERENCES artwork(hash) ON DELETE SET NULL,
      mb_recording TEXT,
      duration     REAL,
      match_key    TEXT,                -- folded artist + title
      meta_rev     INTEGER NOT NULL DEFAULT 1,
      owner        TEXT,                -- 4.0's copy of another device's
                                        -- song; cleared on 4.5, unused
      created      REAL NOT NULL,
      updated      REAL NOT NULL
    )''',
    'id, uid, title, artist, album_artist, album, track_no, disc_no, '
        'year, genre, composer, isrc, lyrics, mb_recording, duration, match_key, '
        'meta_rev, owner, created, updated',
  );
  _addFound(db); // the new table has none
  db.execute('CREATE INDEX IF NOT EXISTS idx_songs_match ON songs(match_key)');
  db.execute('CREATE INDEX IF NOT EXISTS idx_songs_isrc ON songs(isrc)');
  db.execute('CREATE INDEX IF NOT EXISTS idx_songs_album ON songs(album_id)');

  rebuild(
    'files',
    '''
    CREATE TABLE files (
      id          INTEGER PRIMARY KEY AUTOINCREMENT,
      song_id     INTEGER NOT NULL REFERENCES songs(id) ON DELETE CASCADE,
      location_id INTEGER NOT NULL REFERENCES locations(id) ON DELETE CASCADE,
      path        TEXT NOT NULL,
      codec       TEXT,
      bitrate     INTEGER,              -- kbps
      sample_rate INTEGER,
      bit_depth   INTEGER,
      channels    INTEGER,
      size        INTEGER,
      mtime       REAL,
      duration    REAL,
      fingerprint TEXT,
      written_rev INTEGER NOT NULL DEFAULT 0,
      origin      TEXT,                 -- '3x': imported, tags not yet read;
                                        -- 'mirror': another device's file
      added       REAL NOT NULL,
      sha256      TEXT,                 -- the file's bytes, hashed by the
                                        -- device holding it (5.0 D.1)
      UNIQUE (location_id, path)
    )''',
    'id, song_id, location_id, path, codec, bitrate, sample_rate, '
        'bit_depth, channels, size, mtime, duration, fingerprint, written_rev, '
        'origin, added',
  );
  db.execute('CREATE INDEX IF NOT EXISTS idx_files_song ON files(song_id)');
  db.execute('CREATE INDEX IF NOT EXISTS idx_files_fp ON files(fingerprint)');
  db.execute('CREATE INDEX IF NOT EXISTS idx_files_dur ON files(duration)');

  rebuild('song_revisions', '''
    CREATE TABLE song_revisions (
      id      INTEGER PRIMARY KEY AUTOINCREMENT,
      song_id INTEGER NOT NULL REFERENCES songs(id) ON DELETE CASCADE,
      rev     INTEGER NOT NULL,         -- the song's meta_rev after it
      at      REAL NOT NULL,
      author  TEXT NOT NULL,            -- phone | mac | jarvis | mcp | undo | …
      field   TEXT NOT NULL,
      before  TEXT,
      after   TEXT
    )''', 'id, song_id, rev, at, author, field, before, after');
  db.execute(
    'CREATE INDEX IF NOT EXISTS idx_revisions_song '
    'ON song_revisions(song_id, rev)',
  );

  rebuild(
    'proposals',
    '''
    CREATE TABLE proposals (
      id      INTEGER PRIMARY KEY AUTOINCREMENT,
      uid     TEXT NOT NULL UNIQUE DEFAULT (lower(hex(randomblob(16)))),
      song_id INTEGER NOT NULL REFERENCES songs(id) ON DELETE CASCADE,
      file_id INTEGER REFERENCES files(id) ON DELETE SET NULL,
      at      REAL NOT NULL,
      source  TEXT NOT NULL,            -- file-tags | musicbrainz | mcp | …
      field   TEXT NOT NULL,
      value   TEXT,
      state   TEXT NOT NULL DEFAULT 'open'
              CHECK (state IN ('open', 'accepted', 'rejected', 'superseded'))
    )''',
    'id, song_id, file_id, at, source, field, value, state',
    select: {
      'state':
          "CASE WHEN state IN ('open', 'accepted', 'rejected', 'superseded') "
          "THEN state ELSE 'superseded' END",
    },
  );
  db.execute(
    'CREATE INDEX IF NOT EXISTS idx_proposals_open '
    'ON proposals(state, song_id)',
  );

  rebuild(
    'match_review',
    '''
    CREATE TABLE match_review (
      id        INTEGER PRIMARY KEY AUTOINCREMENT,
      uid       TEXT NOT NULL UNIQUE DEFAULT (lower(hex(randomblob(16)))),
      file_id   INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE,
      song_id   INTEGER NOT NULL REFERENCES songs(id) ON DELETE CASCADE,
      at        REAL NOT NULL,
      reason    TEXT NOT NULL,
      state     TEXT NOT NULL DEFAULT 'open'
                CHECK (state IN ('open', 'merged', 'apart', 'gone'))
    )''',
    'id, file_id, song_id, at, reason, state',
    select: {
      'state':
          "CASE WHEN state IN ('open', 'merged', 'apart', 'gone') "
          "THEN state ELSE 'gone' END",
    },
  );

  // A play is a device's, so two devices can each hear a song at the same
  // second.
  rebuild(
    'plays',
    '''
    CREATE TABLE plays (
      id      INTEGER PRIMARY KEY AUTOINCREMENT,
      song_id INTEGER NOT NULL REFERENCES songs(id) ON DELETE CASCADE,
      at      REAL NOT NULL,
      event   TEXT NOT NULL
              CHECK (event IN ('completed', 'skipped_early', 'played')),
      seconds REAL,
      source  TEXT,                     -- you | autoplay | jarvis | playlist
      device  TEXT NOT NULL DEFAULT '',
      UNIQUE (song_id, at, event, device)
    )''',
    'id, song_id, at, event, seconds, source, device',
    select: {
      // An event nobody knows is not a listen.
      'event':
          "CASE WHEN event IN ('completed', 'skipped_early', 'played') "
          "THEN event ELSE 'played' END",
      'device': "COALESCE(device, '')",
    },
  );
  db.execute('CREATE INDEX IF NOT EXISTS idx_plays_at ON plays(at DESC)');
}
