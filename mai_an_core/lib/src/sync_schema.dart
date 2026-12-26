import 'package:sqlite3/sqlite3.dart';

/// The tables and triggers of the sync engine (4.5, Stage B); the engine
/// itself is in sync.dart.
///
/// **The model.** Every change to a synced row is one row in `sync_log`:
/// who made it (`origin`) and its number there (`seq`), what it changed
/// (`entity`, `key`, `field`), the new value (JSON) and its clock. The log
/// keeps only the newest change of each (entity, key, field), so it stays
/// the size of what exists, not of what ever happened. The catalogue's
/// tables are what the log says: two devices that hold the same log hold the
/// same catalogue, whatever order the changes arrived in.
///
/// **Capture is by trigger**, so every writer is covered (the scanner, the
/// playlist code, an edit) and none has to know about sync. A change made
/// while `sync_state.applying` is 1 (the engine applying another device's)
/// is not logged again.
///
/// **Clocks** are hybrid logical clocks, text that sorts: wall milliseconds
/// (13 digits), a counter (4 hex digits) and the device's uid. A device's
/// own clock never goes back, and one that has seen a change is later than
/// it, so a change made after seeing another is newer than it.
///
/// **Entities and their fields** (`field`):
/// - `song` (uid): `''` is the song's creation (JSON of its fields), then one
///   row per field edited; `'!'` is its deletion, final.
/// - `merge` (`src|dst`): two songs are one; the survivor of a set of merged
///   songs is the smallest uid.
/// - `location` (uid), `file` (`location uid|path`): creation `''` with its
///   fields, `'!'` its removal. A file's rows are written only by the device
///   that holds its location.
/// - `play` (`device|song uid|ms|event`): creation only.
/// - `playlist` (uid), `entry` (uid), `features` (song uid): see below.
/// - `artist` (uid `a:<folded name>`) and `album` (uid): the facts about
///   them (MusicBrainz id, country, genres, cover); the rows themselves are
///   made from the songs on every device. `alias` (folded alias): another
///   name for an artist, `'!'` when undone. `artwork` (hash): a cover's
///   thumbnail and size. `device` (uid): a device's name and record (its
///   role, addresses, what it can do), written by itself.
/// - `lyrics` (song uid): a song's lyrics (5.1), the whole `record` at once
///   (status, text, source, fetched), as `features`.
/// - `download_job` (uid): `''` is the immutable request, `progress:<target>`
///   is the target's whole snapshot, and `cancel` is a sticky Stop from any
///   device. The entity can pass through peers that don't read it yet.
/// - `proposal` and `review` (uid): To review. Only open ones are logged:
///   `''` is what it says (JSON), then `state` when it closes. Nothing closes
///   one except a change of its state, so devices that saw different things
///   end with the same open ones.
const kSyncDefaultLimit = 500;

/// About how much one page holds, in characters: covers come 25,000 each.
const kSyncPageChars = 2 << 20;

void createSyncTables(Database db) {
  db.execute('''
    CREATE TABLE IF NOT EXISTS sync_state (
      k TEXT PRIMARY KEY,
      v
    ) WITHOUT ROWID''');
  db.execute('''
    CREATE TABLE IF NOT EXISTS sync_vector (
      origin TEXT PRIMARY KEY,
      seq    INTEGER NOT NULL
    ) WITHOUT ROWID''');
  db.execute('''
    CREATE TABLE IF NOT EXISTS sync_log (
      id     INTEGER PRIMARY KEY AUTOINCREMENT,
      origin TEXT NOT NULL,
      seq    INTEGER NOT NULL,
      entity TEXT NOT NULL,
      key    TEXT NOT NULL,
      field  TEXT NOT NULL,
      value  TEXT,
      clock  TEXT NOT NULL,
      UNIQUE (entity, key, field)
    )''');
  db.execute(
    'CREATE INDEX IF NOT EXISTS idx_sync_log_origin ON sync_log(origin, seq)',
  );
  // A song merged on this device, as it is being deleted: its deletion is
  // not a deletion.
  db.execute('''
    CREATE TABLE IF NOT EXISTS sync_hint (
      uid TEXT PRIMARY KEY
    ) WITHOUT ROWID''');
  // Changes that wait for a row they point at (a play for a song that hasn't
  // arrived): re-tried when it does.
  db.execute('''
    CREATE TABLE IF NOT EXISTS sync_pending (
      entity TEXT NOT NULL,
      key    TEXT NOT NULL,
      ref    TEXT NOT NULL,
      PRIMARY KEY (entity, key, ref)
    ) WITHOUT ROWID''');
  db.execute(
    'CREATE INDEX IF NOT EXISTS idx_sync_pending_ref ON sync_pending(ref)',
  );
}

// ── SQL pieces ──

const _dev = "(SELECT v FROM sync_state WHERE k = 'device')";
const _idle = "(SELECT v FROM sync_state WHERE k = 'applying') = 0";
const _wall = "(SELECT v FROM sync_state WHERE k = 'wall')";
const _ctr = "(SELECT v FROM sync_state WHERE k = 'ctr')";
const _seq = "(SELECT v FROM sync_state WHERE k = 'seq')";

/// The time now, in ms; a test can set `fake_now`.
const syncNowSql =
    "COALESCE((SELECT v FROM sync_state WHERE k = 'fake_now'), "
    "CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER))";

/// The next clock: a later wall time starts the counter again, the same one
/// goes on from it.
const syncTickSql =
    '''
  UPDATE sync_state SET v = CASE WHEN $syncNowSql > $_wall THEN 0 ELSE v + 1 END WHERE k = 'ctr';
  UPDATE sync_state SET v = MAX(v, $syncNowSql) WHERE k = 'wall';
''';

/// The clock the last tick made.
const syncClockSql = "printf('%013d-%04x-%s', $_wall, $_ctr, $_dev)";

/// A log row: the [i]th (from 0) of its trigger's, so its number is the
/// counter plus [i] + 1 (the trigger raises the counter by the number of rows
/// it may write at the end). Numbers start at 1: a vector of 0 has seen none.
String syncLogSql(
  int i,
  String entity,
  String key,
  String field,
  String value, {
  String? where,
}) {
  // Delete, then insert: a re-logged change takes a new place at the end of
  // the log (pull sends in that order), and nothing can conflict. (OR REPLACE
  // would do the same, but a statement that fires the trigger and has an ON
  // CONFLICT of its own overrides it, and fails.)
  final cond = where ?? 'true';
  return "DELETE FROM sync_log WHERE entity = '$entity' AND key = $key AND field = '$field' AND ($cond); "
      'INSERT INTO sync_log (origin, seq, entity, key, field, value, clock) '
      "SELECT $_dev, $_seq + ${i + 1}, '$entity', $key, '$field', $value, $syncClockSql "
      'WHERE $cond;';
}

String _bump(int n) => "UPDATE sync_state SET v = v + $n WHERE k = 'seq';";

// ── What is synced ──

/// A song's fields, in the order of its creation record.
const songSyncFields = [
  // Which of the others were found online, so no device writes them into a
  // file (5.3, `Catalogue.foundFields`). First, so they arrive first.
  'found_track_no',
  'found_year',
  'found_genre',
  'found_isrc',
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
  'lyrics',
  'artwork',
  'mb_recording',
  'alone',
  'duration',
];

/// A file's fields besides its song.
const fileSyncFields = [
  'codec',
  'bitrate',
  'sample_rate',
  'bit_depth',
  'channels',
  'size',
  'duration',
  'fingerprint',
  'added',
  'sha256',
];

const locationSyncFields = ['kind', 'name', 'device'];

/// What is known *about* an artist or an album, not what they are made of.
const artistSyncFields = [
  'sort_name',
  'mbid',
  'country',
  'area',
  'genres',
  'picture',
  'found',
  'parts',
];
const albumSyncFields = ['genre_bucket', 'mb_release', 'artwork'];

/// A name that stands for an artist (`canonical` is the artist's name).
const aliasSyncFields = ['alias', 'canonical', 'enrichment', 'created'];

/// A cover's small copy in the log: `true`, "it is on the artwork's row". It
/// is kept there once, and goes to another device as hex ([SyncEngine.pull]).
const kThumbHere = 'true';

/// A cover: for its `thumb` see [kThumbHere].
const artworkSyncFields = [
  'type',
  'size',
  'width',
  'height',
  'thumb',
  'origin',
  'url',
];

/// A device's record (5.0 D2.2 adds role, addresses as JSON `host:port`,
/// its remote-link id, when it last said so, and what it can do as JSON;
/// 5.2 C7 adds `keep_format`): written by itself only. Keys are never here.
const deviceSyncFields = [
  'name',
  'kind',
  'created',
  'role',
  'addrs',
  'remote',
  'seen',
  'can',
  'keep_format',
];

const playlistSyncFields = ['name', 'color', 'smart', 'created', 'artwork'];

/// A song's analysis, kept whole: one change, so a song never has the scalars
/// of one analysis and the timbre of another.
const featureSyncFields = [
  'version',
  'codec',
  'bpm',
  'energy',
  'brightness',
  'rolloff',
  'beat_strength',
  'spectral_flatness',
  'spectral_contrast',
  'key_index',
  'analysed',
];

String _json(Iterable<String> cols, String row, {Map<String, String>? as}) =>
    'json_object(${[for (final c in cols) "'${as?[c] ?? c}', $row.$c"].join(', ')})';

String _changed(Iterable<String> cols) =>
    cols.map((c) => 'old.$c IS NOT new.$c').join(' OR ');

/// `plays.device` as sync names it: a play heard here has no device (or `mac`,
/// the Mac's old name for it); any other is a copy of one another device
/// heard, and that device says so, not this one.
const _playDevice =
    "CASE WHEN {r}.device IN ('', 'mac') THEN $_dev ELSE {r}.device END";

String _playKey(String r) =>
    "${_playDevice.replaceAll('{r}', r)} || '|' || "
    "(SELECT uid FROM songs WHERE id = $r.song_id) || '|' || "
    "CAST(ROUND($r.at * 1000) AS INTEGER) || '|' || $r.event";

/// A song's deletion: `{"forget":1}` when it was *Delete from library*
/// (every device then passes over its own files of the song), `{}` when the
/// library was cleared (Wipe DB, Clear Library Index: files are scanned in
/// again).
const _songGone =
    "CASE WHEN (SELECT v FROM sync_state WHERE k = 'forget') = 1 "
    "THEN json_object('forget', 1) ELSE '{}' END";

String _fileKey(String r, [String? path]) =>
    "(SELECT uid FROM locations WHERE id = $r.location_id) || '|' || "
    '${path ?? '$r.path'}';

String _ownFile(String r) =>
    '(SELECT device FROM locations WHERE id = $r.location_id) = $_dev';

/// Creates the capture triggers (or makes them as they should be).
/// Idempotent, and a no-op for those already right.
void installSyncTriggers(Database db) {
  // [when] is the event, ' WHEN ' and the condition.
  void trigger(String name, String when, String on, String body) {
    final i = when.indexOf(' WHEN ');
    final event = when.substring(0, i), cond = when.substring(i + 6);
    final sql = 'CREATE TRIGGER $name $event ON $on WHEN $cond BEGIN $body END';
    // The same trigger already there is left alone: every connection that
    // attaches comes through here, and a rewritten schema makes the others
    // prepare their statements again.
    final have = db.select(
      "SELECT sql FROM sqlite_master WHERE type = 'trigger' AND name = ?",
      [name],
    );
    if (have.isNotEmpty && have.first['sql'] == sql) return;
    db.execute('DROP TRIGGER IF EXISTS $name');
    db.execute(sql);
  }

  // Songs.
  trigger(
    'sx_song_ai',
    'AFTER INSERT WHEN $_idle',
    'songs',
    '$syncTickSql '
        '${syncLogSql(0, 'song', 'new.uid', '', _json([...songSyncFields, 'created'], 'new'))} '
        '${_bump(1)}',
  );
  trigger(
    'sx_song_au',
    'AFTER UPDATE WHEN $_idle AND (${_changed(songSyncFields)})',
    'songs',
    '$syncTickSql '
        '${[for (final (i, f) in songSyncFields.indexed) syncLogSql(i, 'song', 'new.uid', f, 'json_quote(new.$f)', where: 'old.$f IS NOT new.$f')].join(' ')} '
        '${_bump(songSyncFields.length)}',
  );
  trigger(
    'sx_song_ad',
    'AFTER DELETE WHEN $_idle AND NOT EXISTS (SELECT 1 FROM sync_hint WHERE uid = old.uid)',
    'songs',
    "$syncTickSql ${syncLogSql(0, 'song', 'old.uid', '!', _songGone)} ${_bump(1)}",
  );

  // Locations: a device writes its own.
  trigger(
    'sx_location_ai',
    'AFTER INSERT WHEN $_idle AND new.device = $_dev',
    'locations',
    '$syncTickSql '
        '${syncLogSql(0, 'location', 'new.uid', '', _json(locationSyncFields, 'new'))} '
        '${_bump(1)}',
  );
  trigger(
    'sx_location_au',
    'AFTER UPDATE WHEN $_idle AND new.device = $_dev AND (${_changed(locationSyncFields)})',
    'locations',
    '$syncTickSql '
        '${[for (final (i, f) in locationSyncFields.indexed) syncLogSql(i, 'location', 'new.uid', f, 'json_quote(new.$f)', where: 'old.$f IS NOT new.$f')].join(' ')} '
        '${_bump(locationSyncFields.length)}',
  );

  // Files, of the locations this device holds.
  const songUid = '(SELECT uid FROM songs WHERE id = {r}.song_id)';
  String fileCreate(String r) => syncLogSql(
    0,
    'file',
    _fileKey(r),
    '',
    "json_object('song', ${songUid.replaceAll('{r}', r)}, "
        '${[for (final f in fileSyncFields) "'$f', $r.$f"].join(', ')})',
  );
  trigger(
    'sx_file_ai',
    'AFTER INSERT WHEN $_idle AND ${_ownFile('new')}',
    'files',
    '$syncTickSql ${fileCreate('new')} ${_bump(1)}',
  );
  final fileFields = ['song_id', ...fileSyncFields];
  trigger(
    'sx_file_au',
    'AFTER UPDATE WHEN $_idle AND ${_ownFile('new')} AND old.path IS new.path '
        'AND (${_changed(fileFields)})',
    'files',
    '$syncTickSql '
        "${syncLogSql(0, 'file', _fileKey('new'), 'song', 'json_quote(${songUid.replaceAll('{r}', 'new')})', where: 'old.song_id IS NOT new.song_id')} "
        '${[for (final (i, f) in fileSyncFields.indexed) syncLogSql(i + 1, 'file', _fileKey('new'), f, 'json_quote(new.$f)', where: 'old.$f IS NOT new.$f')].join(' ')} '
        '${_bump(fileSyncFields.length + 1)}',
  );
  // A file at another path is a removal and a creation.
  trigger(
    'sx_file_up',
    'AFTER UPDATE OF path WHEN $_idle AND ${_ownFile('new')} AND old.path IS NOT new.path',
    'files',
    '$syncTickSql '
        "${syncLogSql(0, 'file', _fileKey('old'), '!', "'{}'")} "
        '${syncLogSql(1, 'file', _fileKey('new'), '', "json_object('song', ${songUid.replaceAll('{r}', 'new')}, ${[for (final f in fileSyncFields) "'$f', new.$f"].join(', ')})")} '
        '${_bump(2)}',
  );
  trigger(
    'sx_file_ad',
    'AFTER DELETE WHEN $_idle AND ${_ownFile('old')}',
    'files',
    "$syncTickSql ${syncLogSql(0, 'file', _fileKey('old'), '!', "'{}'")} ${_bump(1)}",
  );

  // Playlists, and their entries (an entry's song or playlist never changes;
  // a move is its position).
  trigger(
    'sx_playlist_ai',
    'AFTER INSERT WHEN $_idle',
    'playlists',
    '$syncTickSql '
        '${syncLogSql(0, 'playlist', 'new.uid', '', _json(playlistSyncFields, 'new'))} '
        '${_bump(1)}',
  );
  trigger(
    'sx_playlist_au',
    'AFTER UPDATE WHEN $_idle AND (${_changed(playlistSyncFields)})',
    'playlists',
    '$syncTickSql '
        '${[for (final (i, f) in playlistSyncFields.indexed) syncLogSql(i, 'playlist', 'new.uid', f, 'json_quote(new.$f)', where: 'old.$f IS NOT new.$f')].join(' ')} '
        '${_bump(playlistSyncFields.length)}',
  );
  trigger(
    'sx_playlist_ad',
    'AFTER DELETE WHEN $_idle',
    'playlists',
    "$syncTickSql ${syncLogSql(0, 'playlist', 'old.uid', '!', "'{}'")} ${_bump(1)}",
  );
  trigger(
    'sx_entry_ai',
    'AFTER INSERT WHEN $_idle',
    'playlist_entries',
    '$syncTickSql '
        "${syncLogSql(0, 'entry', 'new.uid', '', "json_object('playlist', (SELECT uid FROM playlists WHERE id = new.playlist_id), 'song', (SELECT uid FROM songs WHERE id = new.song_id), 'position', new.position)")} "
        '${_bump(1)}',
  );
  trigger(
    'sx_entry_au',
    'AFTER UPDATE OF position WHEN $_idle AND old.position IS NOT new.position',
    'playlist_entries',
    "$syncTickSql ${syncLogSql(0, 'entry', 'new.uid', 'position', 'json_quote(new.position)')} ${_bump(1)}",
  );
  trigger(
    'sx_entry_ad',
    'AFTER DELETE WHEN $_idle',
    'playlist_entries',
    "$syncTickSql ${syncLogSql(0, 'entry', 'old.uid', '!', "'{}'")} ${_bump(1)}",
  );

  // Download progress and Stop are independent so a racing snapshot cannot
  // clear an offline device's request to stop.
  const jobRequest =
      "json_object('target_device', new.target_device, 'source', new.source, "
      "'tier', new.tier, 'items', json(new.items), 'created', new.created)";
  trigger(
    'sx_download_job_ai',
    'AFTER INSERT WHEN $_idle AND new.requested_by = $_dev',
    'download_jobs',
    "$syncTickSql ${syncLogSql(0, 'download_job', 'new.uid', '', jobRequest)} ${_bump(1)}",
  );
  // The progress field includes its author's uid. Other devices cannot
  // occupy the target's cell while the request is still in transit.
  trigger(
    'sx_download_job_progress',
    'AFTER UPDATE OF progress WHEN $_idle AND new.target_device = $_dev '
        'AND old.progress IS NOT new.progress',
    'download_jobs',
    '''
    $syncTickSql
    DELETE FROM sync_log WHERE entity = 'download_job' AND key = new.uid
      AND field = 'progress:' || $_dev;
    INSERT INTO sync_log (origin, seq, entity, key, field, value, clock)
      VALUES ($_dev, $_seq + 1, 'download_job', new.uid, 'progress:' || $_dev,
              new.progress, $syncClockSql);
    ${_bump(1)}
    ''',
  );
  trigger(
    'sx_download_job_cancel',
    'AFTER UPDATE OF cancel_requested WHEN $_idle '
        'AND new.cancel_requested = 1 AND old.cancel_requested = 0',
    'download_jobs',
    "$syncTickSql ${syncLogSql(0, 'download_job', 'new.uid', 'cancel', "'true'")} ${_bump(1)}",
  );

  // A song's analysis: the whole record, the timbre as hex.
  const featureRecord =
      "json_object('version', new.version, 'codec', new.codec, "
      "'bpm', new.bpm, 'energy', new.energy, "
      "'brightness', new.brightness, 'rolloff', new.rolloff, "
      "'beat_strength', new.beat_strength, "
      "'spectral_flatness', new.spectral_flatness, "
      "'spectral_contrast', new.spectral_contrast, 'key_index', new.key_index, "
      "'timbre', hex(new.timbre), 'analysed', new.analysed)";
  for (final (name, event) in [
    ('sx_features_ai', 'AFTER INSERT'),
    ('sx_features_au', 'AFTER UPDATE'),
  ]) {
    trigger(
      name,
      '$event WHEN $_idle',
      'song_features',
      '$syncTickSql '
          "${syncLogSql(0, 'features', '(SELECT uid FROM songs WHERE id = new.song_id)', 'record', featureRecord)} "
          '${_bump(1)}',
    );
  }

  // A song's lyrics (5.1): the whole record, as its analysis.
  const lyricsRecord =
      "json_object('status', new.status, 'text', new.text, "
      "'source', new.source, 'fetched', new.fetched)";
  for (final (name, event) in [
    ('sx_lyrics_ai', 'AFTER INSERT'),
    ('sx_lyrics_au', 'AFTER UPDATE'),
  ]) {
    trigger(
      name,
      '$event WHEN $_idle',
      'song_lyrics',
      '$syncTickSql '
          "${syncLogSql(0, 'lyrics', '(SELECT uid FROM songs WHERE id = new.song_id)', 'record', lyricsRecord)} "
          '${_bump(1)}',
    );
  }

  // Facts about artists and albums. The row is made from the songs on every
  // device; what is logged is what was learned about it.
  String anyOf(String r, Iterable<String> cols) =>
      cols.map((c) => '$r.$c IS NOT NULL').join(' OR ');
  String factsOnInsert(String entity, String r, List<String> cols) => [
    for (final (i, f) in cols.indexed)
      syncLogSql(
        i,
        entity,
        '$r.uid',
        f,
        'json_quote($r.$f)',
        where: '$r.$f IS NOT NULL',
      ),
  ].join(' ');
  String factsOnChange(String entity, List<String> cols) => [
    for (final (i, f) in cols.indexed)
      syncLogSql(
        i,
        entity,
        'new.uid',
        f,
        'json_quote(new.$f)',
        where: 'old.$f IS NOT new.$f',
      ),
  ].join(' ');
  for (final (entity, table, cols) in [
    ('artist', 'artists', artistSyncFields),
    ('album', 'albums', albumSyncFields),
  ]) {
    trigger(
      'sx_${entity}_ai',
      'AFTER INSERT WHEN $_idle AND (${anyOf('new', cols)})',
      table,
      '$syncTickSql ${factsOnInsert(entity, 'new', cols)} ${_bump(cols.length)}',
    );
    trigger(
      'sx_${entity}_au',
      'AFTER UPDATE WHEN $_idle AND (${_changed(cols)})',
      table,
      '$syncTickSql ${factsOnChange(entity, cols)} ${_bump(cols.length)}',
    );
  }
  // An album that another artist's name took in (an alias) has a new uid: its
  // facts are said again under it.
  trigger(
    'sx_album_rekey',
    'AFTER UPDATE OF uid WHEN $_idle AND old.uid IS NOT new.uid AND (${anyOf('new', albumSyncFields)})',
    'albums',
    '$syncTickSql ${factsOnInsert('album', 'new', albumSyncFields)} ${_bump(albumSyncFields.length)}',
  );

  // Aliases of artist names.
  const canonical = '(SELECT name FROM artists WHERE id = {r}.artist_id)';
  trigger(
    'sx_alias_ai',
    'AFTER INSERT WHEN $_idle',
    'artist_aliases',
    '$syncTickSql '
        "${syncLogSql(0, 'alias', 'new.alias_key', '', "json_object('alias', new.alias, 'canonical', ${canonical.replaceAll('{r}', 'new')}, 'enrichment', new.enrichment, 'created', new.created)")} "
        '${_bump(1)}',
  );
  trigger(
    'sx_alias_au',
    'AFTER UPDATE WHEN $_idle AND (old.alias IS NOT new.alias OR old.artist_id IS NOT new.artist_id OR old.enrichment IS NOT new.enrichment)',
    'artist_aliases',
    '$syncTickSql '
        "${syncLogSql(0, 'alias', 'new.alias_key', 'alias', 'json_quote(new.alias)', where: 'old.alias IS NOT new.alias')} "
        "${syncLogSql(1, 'alias', 'new.alias_key', 'canonical', 'json_quote(${canonical.replaceAll('{r}', 'new')})', where: 'old.artist_id IS NOT new.artist_id')} "
        "${syncLogSql(2, 'alias', 'new.alias_key', 'enrichment', 'json_quote(new.enrichment)', where: 'old.enrichment IS NOT new.enrichment')} "
        '${_bump(3)}',
  );
  trigger(
    'sx_alias_ad',
    'AFTER DELETE WHEN $_idle',
    'artist_aliases',
    "$syncTickSql ${syncLogSql(0, 'alias', 'old.alias_key', '!', "'{}'")} ${_bump(1)}",
  );

  // Covers: content-addressed, so a row is made once; its thumbnail may come
  // later. A placeholder (no type) is not a fact.
  // The log says only that there is one ([kThumbHere]).
  String thumb(String r) =>
      "json(CASE WHEN $r.thumb IS NULL THEN 'null' ELSE '$kThumbHere' END)";
  trigger(
    'sx_artwork_ai',
    "AFTER INSERT WHEN $_idle AND new.type != ''",
    'artwork',
    '$syncTickSql '
        "${syncLogSql(0, 'artwork', 'new.hash', '', "json_object('type', new.type, 'size', new.size, 'width', new.width, 'height', new.height, 'thumb', ${thumb('new')}, 'origin', new.origin, 'url', new.url)")} "
        '${_bump(1)}',
  );
  trigger(
    'sx_artwork_au',
    "AFTER UPDATE WHEN $_idle AND new.type != '' AND (${_changed(artworkSyncFields)})",
    'artwork',
    '$syncTickSql '
        '${[for (final (i, f) in artworkSyncFields.indexed) syncLogSql(i, 'artwork', 'new.hash', f, f == 'thumb' ? thumb('new') : 'json_quote(new.$f)', where: 'old.$f IS NOT new.$f')].join(' ')} '
        '${_bump(artworkSyncFields.length)}',
  );

  // A device says what it is called, and only its own.
  trigger(
    'sx_device_ai',
    'AFTER INSERT WHEN $_idle AND new.uid = $_dev',
    'devices',
    '$syncTickSql '
        "${syncLogSql(0, 'device', 'new.uid', '', _json(deviceSyncFields, 'new'))} "
        '${_bump(1)}',
  );
  trigger(
    'sx_device_au',
    'AFTER UPDATE WHEN $_idle AND new.uid = $_dev AND (${_changed(deviceSyncFields)})',
    'devices',
    '$syncTickSql '
        '${[for (final (i, f) in deviceSyncFields.indexed) syncLogSql(i, 'device', 'new.uid', f, 'json_quote(new.$f)', where: 'old.$f IS NOT new.$f')].join(' ')} '
        '${_bump(deviceSyncFields.length)}',
  );

  // To review: a proposal (a field of a song a file or a tool says otherwise
  // about) and a match to look at (a file that may be a song it isn't yet).
  // Closed ones are history and not logged when made; a change of state is
  // logged for one that was.
  String fileOf(String r) =>
      "(SELECT ${_fileKey('f')} FROM files f WHERE f.id = $r.file_id)";
  const songOf = '(SELECT uid FROM songs WHERE id = new.song_id)';
  trigger(
    'sx_proposal_ai',
    "AFTER INSERT WHEN $_idle AND new.state = 'open'",
    'proposals',
    '$syncTickSql '
        "${syncLogSql(0, 'proposal', 'new.uid', '', "json_object('song', $songOf, 'file', ${fileOf('new')}, 'at', new.at, 'source', new.source, 'field', new.field, 'value', new.value)")} "
        '${_bump(1)}',
  );
  trigger(
    'sx_review_ai',
    "AFTER INSERT WHEN $_idle AND new.state = 'open'",
    'match_review',
    '$syncTickSql '
        "${syncLogSql(0, 'review', 'new.uid', '', "json_object('song', $songOf, 'file', ${fileOf('new')}, 'at', new.at, 'reason', new.reason)")} "
        '${_bump(1)}',
  );
  for (final (entity, table) in [
    ('proposal', 'proposals'),
    ('review', 'match_review'),
  ]) {
    trigger(
      'sx_${entity}_au',
      'AFTER UPDATE OF state WHEN $_idle AND old.state IS NOT new.state AND '
          "EXISTS (SELECT 1 FROM sync_log WHERE entity = '$entity' AND key = new.uid AND field = '')",
      table,
      '$syncTickSql '
          "${syncLogSql(0, entity, 'new.uid', 'state', 'json_quote(new.state)')} "
          '${_bump(1)}',
    );
  }

  // Plays: added, never changed.
  trigger(
    'sx_play_ai',
    "AFTER INSERT WHEN $_idle AND new.device IN ('', 'mac')",
    'plays',
    '$syncTickSql '
        "${syncLogSql(0, 'play', _playKey('new'), '', "json_object('seconds', new.seconds, 'source', new.source)")} "
        '${_bump(1)}',
  );
}

/// Removes the capture triggers (a test, or turning sync off).
void dropSyncTriggers(Database db) {
  for (final r in db.select(
    "SELECT name FROM sqlite_master WHERE type = 'trigger' AND name LIKE 'sx\\_%' ESCAPE '\\'",
  )) {
    db.execute('DROP TRIGGER IF EXISTS ${r['name']}');
  }
}
