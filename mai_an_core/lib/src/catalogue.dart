import 'dart:convert';
import 'dart:math';

import 'package:sqlite3/sqlite3.dart';

import 'entities.dart';
import 'fingerprint.dart';
import 'py_text.dart';
import 'schema.dart';
import 'write_tx.dart';

/// The song catalogue (4.0): the song is the unit, files are its children.
///
/// Lives in the same SQLite file as the rest of a device's library (the
/// phone's `library.db`, the Mac's catalogue), beside the older path-keyed
/// tables, which move over to song ids one at a time (HOME_SERVER_PLAN.md,
/// Stage 2 breakdown).
///
/// - A **song** holds all the metadata, with `meta_rev` raised by every edit
///   and each change kept in `song_revisions` (who, when, before → after),
///   so any edit can be undone.
/// - A **file** is one copy of a song at a **location** (the phone, a Mac
///   folder, a drive). It keeps only technical facts, and `written_rev`: the
///   song revision its tags were last written from. A file behind its song
///   is *stale*, and the device holding it rewrites it.
/// - Tags that a file shows but the song doesn't, when the file is not
///   stale, were changed by another program. Where they differ they become
///   **proposals**, never silent edits; where the song is blank they fill
///   it.
/// - A new file joins the song it surely matches (same fingerprint, or same
///   ISRC, or same artist, title and length). An unsure match makes a new
///   song plus a **match review** row; merging is the person's call.
class Catalogue {
  Catalogue(this.db, {Random? random}) : _rand = random ?? Random.secure() {
    // Keys are enforced from here on: the tables declare them (schema 2).
    db.execute('PRAGMA foreign_keys = ON');
    ensureSchema(db);
    normalised = schemaVersionOf(db) >= kSchemaVersion;
    settleFillIns();
  }

  final Database db;
  final Random _rand;

  /// The sync engine of this catalogue, once it is attached (sync.dart).
  SyncHooks? sync;

  /// Artists and albums of the songs ([entities]); false only on a database
  /// that still holds the Flet library's tables (the phone before its 4.5
  /// migration), where songs are not linked yet.
  late bool normalised;

  /// The artist and album rows the songs are grouped into.
  late final Entities entities = Entities(db)
    ..onCreated = ((kind, uid) => sync?.entityCreated(kind, uid))
    ..onAliasesChanged = (() => sync?.aliasesChanged());

  /// The catalogue's tables (their indexes are on these).
  static const tables = {
    'catalogue_meta',
    'locations',
    'songs',
    'files',
    'song_revisions',
    'proposals',
    'match_review',
    'plays',
    // Schema 2's own: `artists`, `albums`, `artist_aliases` and `playlists`
    // share their names with the Flet library's tables, so they aren't here.
    'song_artists',
    'artwork',
    'song_features',
    'song_lyrics',
    'download_jobs',
    'playlist_entries',
  };

  /// The version of the tables [ensureSchema] makes first; [upgradeSchema]
  /// takes them to [kSchemaVersion].
  static const _firstSchema = 1;

  /// The song's metadata fields: the only metadata there is.
  static const songFields = [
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
    'alone', // not by the others on its album ([Entities.creditNames])
  ];

  static const _intFields = {'track_no', 'disc_no'};

  /// How far apart two durations may be, in seconds, for a sure match. Two
  /// encodings of one recording differ by encoder padding, well under this.
  static const sureSeconds = 2.0;

  /// Beyond [sureSeconds] but within this, the match is unsure: review.
  static const unsureSeconds = 6.0;

  /// Creates the tables (idempotent).
  static void ensureSchema(Database db) {
    db.execute('''
      CREATE TABLE IF NOT EXISTS catalogue_meta (
        key   TEXT PRIMARY KEY,
        value TEXT
      )''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS locations (
        id        INTEGER PRIMARY KEY AUTOINCREMENT,
        uid       TEXT UNIQUE NOT NULL,
        kind      TEXT NOT NULL,          -- phone | folder | drive
        name      TEXT NOT NULL,
        root      TEXT,
        volume    TEXT,                   -- a drive's volume UUID
        is_master INTEGER NOT NULL DEFAULT 0,
        online    INTEGER NOT NULL DEFAULT 1,
        last_seen REAL,
        write_tags INTEGER NOT NULL DEFAULT 1 -- its files get the songs' tags
      )''');
    if (!db
        .select('PRAGMA table_info(locations)')
        .any((c) => c['name'] == 'write_tags')) {
      db.execute(
        'ALTER TABLE locations ADD COLUMN write_tags INTEGER NOT NULL DEFAULT 1',
      );
    }
    // The devices that share this library (schema.dart adds the rest of
    // its columns): read by [locationName], so it is always there.
    db.execute('''
      CREATE TABLE IF NOT EXISTS devices (
        uid     TEXT PRIMARY KEY,
        name    TEXT NOT NULL,
        kind    TEXT NOT NULL,
        created REAL NOT NULL
      ) WITHOUT ROWID''');
    // 4.5: the device that holds the location (see sync.dart).
    if (!db
        .select('PRAGMA table_info(locations)')
        .any((c) => c['name'] == 'device')) {
      db.execute('ALTER TABLE locations ADD COLUMN device TEXT');
    }
    db.execute('''
      CREATE TABLE IF NOT EXISTS songs (
        id           INTEGER PRIMARY KEY AUTOINCREMENT,
        uid          TEXT UNIQUE NOT NULL,
        title        TEXT,
        artist       TEXT,
        album_artist TEXT,
        album        TEXT,
        track_no     INTEGER,
        disc_no      INTEGER,
        year         TEXT,
        genre        TEXT,
        composer     TEXT,
        isrc         TEXT,
        lyrics       TEXT,
        artwork      TEXT,                -- content hash in the art store
        mb_recording TEXT,
        duration     REAL,
        match_key    TEXT,                -- folded artist + title
        meta_rev     INTEGER NOT NULL DEFAULT 1,
        owner        TEXT,                -- 4.0's copy of another device's
                                          -- song; cleared on 4.5, unused
        created      REAL NOT NULL,
        updated      REAL NOT NULL
      )''');
    // Added after the first 4.0 builds.
    if (!db
        .select('PRAGMA table_info(songs)')
        .any((c) => c['name'] == 'owner')) {
      db.execute('ALTER TABLE songs ADD COLUMN owner TEXT');
    }
    db.execute(
      'CREATE INDEX IF NOT EXISTS idx_songs_match ON songs(match_key)',
    );
    db.execute('CREATE INDEX IF NOT EXISTS idx_songs_isrc ON songs(isrc)');
    db.execute('''
      CREATE TABLE IF NOT EXISTS files (
        id          INTEGER PRIMARY KEY AUTOINCREMENT,
        song_id     INTEGER NOT NULL REFERENCES songs(id),
        location_id INTEGER NOT NULL REFERENCES locations(id),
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
        UNIQUE (location_id, path)
      )''');
    // 5.0 D.1: the file's bytes, hashed by the device that holds it.
    if (!db
        .select('PRAGMA table_info(files)')
        .any((c) => c['name'] == 'sha256')) {
      db.execute('ALTER TABLE files ADD COLUMN sha256 TEXT');
    }
    db.execute('CREATE INDEX IF NOT EXISTS idx_files_song ON files(song_id)');
    db.execute('CREATE INDEX IF NOT EXISTS idx_files_fp ON files(fingerprint)');
    db.execute('CREATE INDEX IF NOT EXISTS idx_files_dur ON files(duration)');
    db.execute('''
      CREATE TABLE IF NOT EXISTS song_revisions (
        id      INTEGER PRIMARY KEY AUTOINCREMENT,
        song_id INTEGER NOT NULL,
        rev     INTEGER NOT NULL,         -- the song's meta_rev after it
        at      REAL NOT NULL,
        author  TEXT NOT NULL,            -- phone | mac | jarvis | mcp | undo | …
        field   TEXT NOT NULL,
        before  TEXT,
        after   TEXT
      )''');
    db.execute(
      'CREATE INDEX IF NOT EXISTS idx_revisions_song '
      'ON song_revisions(song_id, rev)',
    );
    db.execute('''
      CREATE TABLE IF NOT EXISTS proposals (
        id      INTEGER PRIMARY KEY AUTOINCREMENT,
        song_id INTEGER NOT NULL,
        file_id INTEGER,
        at      REAL NOT NULL,
        source  TEXT NOT NULL,            -- file-tags | musicbrainz | mcp | …
        field   TEXT NOT NULL,
        value   TEXT,
        state   TEXT NOT NULL DEFAULT 'open'
      )''');
    db.execute(
      'CREATE INDEX IF NOT EXISTS idx_proposals_open '
      "ON proposals(state, song_id)",
    );
    db.execute('''
      CREATE TABLE IF NOT EXISTS match_review (
        id        INTEGER PRIMARY KEY AUTOINCREMENT,
        file_id   INTEGER NOT NULL,
        song_id   INTEGER NOT NULL,       -- the song it might be
        at        REAL NOT NULL,
        reason    TEXT NOT NULL,
        state     TEXT NOT NULL DEFAULT 'open'
      )''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS plays (
        id      INTEGER PRIMARY KEY AUTOINCREMENT,
        song_id INTEGER NOT NULL,
        at      REAL NOT NULL,
        event   TEXT NOT NULL,            -- completed | skipped_early | played
        seconds REAL,
        source  TEXT,                     -- you | autoplay | station | jarvis | playlist
        device  TEXT,
        UNIQUE (song_id, at, event)
      )''');
    db.execute('CREATE INDEX IF NOT EXISTS idx_plays_at ON plays(at DESC)');
    db.execute(
      'INSERT OR IGNORE INTO catalogue_meta (key, value) '
      "VALUES ('schema', '$_firstSchema')",
    );
    upgradeSchema(db);
  }

  // ── Helpers ──

  static double now() => DateTime.now().millisecondsSinceEpoch / 1000;

  // Proposals and reviews have a uid from schema 2 on (4.0 tables have none).
  String get _uidCol => normalised ? 'uid, ' : '';
  String get _uidArg => normalised ? '?, ' : '';

  String newUid() {
    final b = List<int>.generate(16, (_) => _rand.nextInt(256));
    return b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  }

  /// Folded text for matching: case, accents, punctuation and a trailing
  /// "(feat. …)" don't count.
  static String fold(String? s) {
    if (s == null) return '';
    var t = nfkdCasefoldStrip(s);
    t = t.replaceAll(RegExp(r'[\(\[]\s*(feat|ft|with)\.?\s[^\)\]]*[\)\]]'), '');
    t = t.replaceAll(RegExp(r'\s(feat|ft)\.?\s.*$'), '');
    t = t.replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();
    return t;
  }

  static String matchKey(String? artist, String? title) {
    final a = fold(artist), t = fold(title);
    return a.isEmpty && t.isEmpty ? '' : '$a\u0000$t';
  }

  T _tx<T>(T Function() body) {
    final tx = WriteTx(db);
    try {
      final r = body();
      tx.commit();
      return r;
    } catch (_) {
      tx.rollback();
      rethrow;
    }
  }

  static Object? _clean(String field, Object? v) {
    if (v == null) return null;
    if (_intFields.contains(field)) {
      if (v is int) return v <= 0 ? null : v;
      if (v is num) return v <= 0 ? null : v.toInt();
      final n = int.tryParse('$v'.split('/').first.trim());
      return n == null || n <= 0 ? null : n;
    }
    final s = '$v'.trim();
    return s.isEmpty ? null : s;
  }

  static String? _text(Object? v) => v?.toString();

  // ── Locations ──

  /// The location with [uid], created (or renamed) as given.
  ///
  /// [device] is the device that holds it (and writes its file rows): by
  /// default this one, for a folder or a drive; a phone's location is the
  /// phone's own only when it says so.
  int ensureLocation({
    required String uid,
    required String kind,
    required String name,
    String? root,
    String? volume,
    bool writeTags = true,
    String? device,
  }) {
    final r = db.select('SELECT id FROM locations WHERE uid = ?', [uid]);
    if (r.isNotEmpty) {
      final id = r.first['id'] as int;
      db.execute(
        'UPDATE locations SET kind = ?, name = ?, root = COALESCE(?, root), '
        'volume = COALESCE(?, volume), last_seen = ?, '
        'device = COALESCE(device, ?) WHERE id = ?',
        [kind, name, root, volume, now(), device, id],
      );
      return id;
    }
    final first = db.select('SELECT 1 FROM locations LIMIT 1').isEmpty;
    db.execute(
      'INSERT INTO locations (uid, kind, name, root, volume, is_master, '
      'last_seen, write_tags, device) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        uid,
        kind,
        name,
        root,
        volume,
        first ? 1 : 0,
        now(),
        writeTags ? 1 : 0,
        device ?? (kind == 'phone' ? null : sync?.deviceUid),
      ],
    );
    return db.lastInsertRowId;
  }

  /// Whether the files at [locationId] get their songs' tags written into
  /// them ([projectStale]). Given when the location is made ([writeTags]),
  /// for a folder of someone's music only when they agree.
  void setWriteTags(int locationId, bool on) => db.execute(
    'UPDATE locations SET write_tags = ? WHERE id = ?',
    [on ? 1 : 0, locationId],
  );

  /// This database's own location (the phone, or the Mac's library): its
  /// uid is made once and kept in `catalogue_meta`.
  int selfLocation({required String kind, required String name}) {
    final r = db.select(
      "SELECT value FROM catalogue_meta WHERE key = 'self_location'",
    );
    final uid = r.isEmpty ? newUid() : r.first['value'] as String;
    if (r.isEmpty) {
      db.execute(
        "INSERT INTO catalogue_meta (key, value) VALUES ('self_location', ?)",
        [uid],
      );
    }
    return ensureLocation(
      uid: uid,
      kind: kind,
      name: name,
      device: sync?.deviceUid,
    );
  }

  /// Paths at [locationId] imported from 3.x whose tags haven't been read.
  List<String> unreadImports(int locationId, {int limit = 500}) => [
    for (final r in db.select(
      "SELECT path FROM files WHERE location_id = ? AND origin = '3x' "
      'ORDER BY id LIMIT ?',
      [locationId, limit],
    ))
      r['path'] as String,
  ];

  /// The file at [locationId]/[path], or null.
  ({int fileId, int songId, int writtenRev})? fileAt(
    int locationId,
    String path,
  ) {
    final r = db.select(
      'SELECT id, song_id, written_rev FROM files '
      'WHERE location_id = ? AND path = ?',
      [locationId, path],
    );
    if (r.isEmpty) return null;
    return (
      fileId: r.first['id'] as int,
      songId: r.first['song_id'] as int,
      writtenRev: r.first['written_rev'] as int,
    );
  }

  /// Removes the file at [locationId]/[path], if there is one.
  void removePath(int locationId, String path) {
    final f = fileAt(locationId, path);
    if (f != null) removeFile(f.fileId);
  }

  List<Map<String, Object?>> locations() => [
    for (final r in db.select('SELECT * FROM locations ORDER BY id')) {...r},
  ];

  void setOnline(int locationId, bool online) => db.execute(
    'UPDATE locations SET online = ?, last_seen = ? WHERE id = ?',
    [online ? 1 : 0, now(), locationId],
  );

  // ── Songs ──

  Map<String, Object?>? song(int id) {
    final r = db.select('SELECT * FROM songs WHERE id = ?', [id]);
    return r.isEmpty ? null : {...r.first};
  }

  int? songIdByUid(String uid) {
    final r = db.select('SELECT id FROM songs WHERE uid = ?', [uid]);
    return r.isEmpty ? null : r.first['id'] as int;
  }

  int _insertSong(
    Map<String, Object?> meta,
    double? duration, {
    String? uid,
    double? created,
  }) {
    final t = created ?? now();
    final cols = <String>[], vals = <Object?>[];
    for (final f in songFields) {
      final v = _clean(f, meta[f]);
      if (v != null) {
        cols.add(f);
        vals.add(v);
      }
    }
    cols.addAll([
      'uid',
      'duration',
      'match_key',
      'meta_rev',
      'created',
      'updated',
    ]);
    vals.addAll([
      uid ?? newUid(),
      duration,
      matchKey(_text(meta['artist']), _text(meta['title'])),
      1,
      t,
      t,
    ]);
    db.execute(
      'INSERT INTO songs (${cols.join(', ')}) '
      'VALUES (${List.filled(cols.length, '?').join(', ')})',
      vals,
    );
    final id = db.lastInsertRowId;
    _link(id);
    return id;
  }

  /// A song that came from another device through sync: [uid] and [created]
  /// are the originating device's, [fields] its song fields.
  int insertSyncedSong(
    String uid,
    Map<String, Object?> fields, {
    double? duration,
    double? created,
    Map<String, String?> found = const {},
  }) {
    final id = _insertSong(fields, duration, uid: uid, created: created);
    if (found.values.any((v) => v != null)) {
      applySyncedFields(id, const {}, author: 'sync', found: found);
    }
    return id;
  }

  /// The fields whose change moves a song between albums or artists, or
  /// changes what its album shows.
  static const _linkFields = {
    'title', // names guests
    'artist',
    'album_artist',
    'album',
    'year',
    'genre',
    'alone',
  };

  /// Groups song [id] under its album and artist again (schema 2), after one
  /// of the [_linkFields] changed.
  void _link(int id) {
    if (normalised) entities.link(id);
  }

  /// Applies [changes] (field → value; null clears) to song [id] as one
  /// revision by [author]. Returns the new `meta_rev`, or the current one
  /// when nothing changed. Unknown fields throw [ArgumentError].
  int editSong(
    int id,
    Map<String, Object?> changes, {
    required String author,
  }) => _edit(id, changes, author, force: false);

  /// The fields that may hold what was found online ([fillSong]). `found_`
  /// and the name is the column that says so: the value found, as JSON, or
  /// `[value]` once a person has set the field since.
  static const foundFields = ['track_no', 'year', 'genre', 'isrc'];

  /// Whether the tag for [field] is not [song]'s to write: what it holds was
  /// found online, and no file gets that. Undone, it is blank, and the file
  /// was never told either.
  static bool leavesTag(Map<String, Object?> song, String field) {
    if (_notInFiles.contains(field)) return true;
    final f = _foundIn(song, field);
    return f != null &&
        !f.edited &&
        (song[field] == null || '${song[field]}' == f.value);
  }

  /// What a file's tag for [field] should say, if not [leavesTag]. Found
  /// again after a person's own words were undone, it is written as blank.
  static Object? tagOf(Map<String, Object?> song, String field) {
    final f = _foundIn(song, field);
    return f != null && '${song[field]}' == f.value ? null : song[field];
  }

  static ({String value, bool edited})? _foundIn(
    Map<String, Object?> song,
    String field,
  ) {
    final raw = song['found_$field'];
    if (raw is! String) return null;
    try {
      return switch (jsonDecode(raw)) {
        [final Object v] => (value: '$v', edited: true),
        final List<Object?> _ || null => null,
        final Object v => (value: '$v', edited: false),
      };
    } on FormatException {
      return null;
    }
  }

  /// Whether a file that shows [a]'s tag for [f] shows [b]'s too.
  static bool _sameTag(
    Map<String, Object?> a,
    Map<String, Object?> b,
    String f,
  ) => leavesTag(b, f)
      ? leavesTag(a, f) || tagOf(a, f) == null
      : !leavesTag(a, f) && '${tagOf(a, f)}' == '${tagOf(b, f)}';

  /// [editSong] with what was found online: it stays in the library, no
  /// music file is written.
  int fillSong(int id, Map<String, Object?> found, {required String author}) =>
      _edit(
        id,
        found,
        author,
        force: false,
        found: {
          if (normalised)
            for (final f in foundFields)
              if (_clean(f, found[f]) case final v?) f: jsonEncode('$v'),
        },
      );

  /// [editSong] for a change that comes from another device through sync: it
  /// closes no proposal (that device sent what it closed). [found] is what
  /// its `found_` columns become ([foundFields]).
  int applySyncedFields(
    int id,
    Map<String, Object?> changes, {
    required String author,
    Map<String, String?> found = const {},
  }) => _edit(id, changes, author, force: true, found: found);

  int _edit(
    int id,
    Map<String, Object?> changes,
    String author, {
    required bool force,
    Map<String, String?> found = const {},
  }) {
    for (final k in changes.keys) {
      if (!songFields.contains(k)) {
        throw ArgumentError.value(k, 'field', 'not a song field');
      }
    }
    return _tx(() {
      final s = song(id);
      if (s == null) throw StateError('No song $id');
      final diff = <String, (Object?, Object?)>{};
      changes.forEach((k, v) {
        final nv = _clean(k, v);
        if ('${s[k]}' != '$nv') diff[k] = (s[k], nv);
      });
      final rev = s['meta_rev'] as int;
      final marks = {...found};
      if (!force) {
        // A person's own words go into the files, found before or not.
        for (final k in diff.keys) {
          final f = marks.containsKey(k) ? null : _foundIn(s, k);
          if (f == null || f.edited) continue;
          if (!leavesTag(s, k) || !leavesTag({...s, k: diff[k]!.$2}, k)) {
            marks[k] = jsonEncode([f.value]);
          }
        }
      }
      final after = {
        ...s,
        for (final e in diff.entries) e.key: e.value.$2,
        for (final e in marks.entries) 'found_${e.key}': e.value,
      };
      if (diff.isEmpty) {
        if (marks.isNotEmpty) {
          db.execute(
            'UPDATE songs SET '
            '${[for (final k in marks.keys) 'found_$k = ?'].join(', ')} '
            'WHERE id = ?',
            [...marks.values, id],
          );
        }
        return rev;
      }
      final next = rev + 1, t = now();
      final sets = [
        for (final k in diff.keys) '$k = ?',
        for (final k in marks.keys) 'found_$k = ?',
      ];
      final artist = diff.containsKey('artist')
          ? diff['artist']!.$2
          : s['artist'];
      final title = diff.containsKey('title') ? diff['title']!.$2 : s['title'];
      db.execute(
        'UPDATE songs SET ${sets.join(', ')}, meta_rev = ?, updated = ?, '
        'match_key = ? WHERE id = ?',
        [
          for (final d in diff.values) d.$2,
          ...marks.values,
          next,
          t,
          matchKey(_text(artist), _text(title)),
          id,
        ],
      );
      final ins = db.prepare(
        'INSERT INTO song_revisions (song_id, rev, at, author, field, before, after) '
        'VALUES (?, ?, ?, ?, ?, ?, ?)',
      );
      try {
        diff.forEach((k, d) {
          ins.execute([id, next, t, author, k, _text(d.$1), _text(d.$2)]);
        });
      } finally {
        ins.close();
      }
      // An open proposal the edit settles is no longer open. (An edit that
      // came from another device leaves that to the proposal's own state,
      // which the device that made the edit sent: devices that saw different
      // things must still end with the same open proposals.)
      if (!force) {
        db.execute(
          "UPDATE proposals SET state = 'superseded' WHERE song_id = ? "
          "AND state = 'open' AND field IN (${List.filled(diff.length, '?').join(', ')})",
          [id, ...diff.keys],
        );
      }
      if (diff.keys.any(_linkFields.contains)) {
        _link(id);
        if (normalised) entities.showAsWritten(id);
      }
      // Nothing a file shows changed: files that were current still are.
      if (diff.keys.every((k) => _sameTag(s, after, k))) {
        db.execute(
          'UPDATE files SET written_rev = ? WHERE song_id = ? '
          'AND written_rev >= ?',
          [next, id, rev],
        );
      }
      return next;
    });
  }

  /// Fields no file's tags are written from (see trackFromSong).
  static const _notInFiles = {'mb_recording', 'artwork', 'alone'};

  /// The song's history, newest first: `[{rev, at, author, changes: {field:
  /// [before, after]}}]`.
  List<Map<String, Object?>> history(int songId) {
    final out = <int, Map<String, Object?>>{};
    for (final r in db.select(
      'SELECT * FROM song_revisions WHERE song_id = ? ORDER BY rev DESC, id',
      [songId],
    )) {
      final e = out.putIfAbsent(
        r['rev'] as int,
        () => {
          'rev': r['rev'],
          'at': r['at'],
          'author': r['author'],
          'changes': <String, List<Object?>>{},
        },
      );
      (e['changes'] as Map<String, List<Object?>>)[r['field'] as String] = [
        r['before'],
        r['after'],
      ];
    }
    return out.values.toList();
  }

  /// Undoes revision [rev] of song [songId], as a new revision by `undo`.
  /// Fields changed again since are left alone and returned as conflicts.
  ({int rev, List<String> skipped}) revert(int songId, int rev) {
    return _tx(() {
      final s = song(songId);
      if (s == null) throw StateError('No song $songId');
      final rows = db.select(
        'SELECT field, before, after FROM song_revisions WHERE song_id = ? AND rev = ?',
        [songId, rev],
      );
      if (rows.isEmpty) throw StateError('No revision $rev of song $songId');
      final changes = <String, Object?>{};
      final skipped = <String>[];
      for (final r in rows) {
        final f = r['field'] as String;
        if (!songFields.contains(f)) {
          skipped.add(f); // a merge can't be undone field by field
          continue;
        }
        // Changed again later: undoing would overwrite a newer edit.
        if ('${_text(s[f])}' != '${r['after']}') {
          skipped.add(f);
          continue;
        }
        changes[f] = r['before'];
      }
      final next = changes.isEmpty
          ? s['meta_rev'] as int
          : editSong(songId, changes, author: 'undo');
      return (rev: next, skipped: skipped);
    });
  }

  // ── Files ──

  /// Records a file seen at [locationId] with its [tags] (song fields) and
  /// technical facts, matching it to a song. [added] is when it joined the
  /// library (default now). [origin] `3x` marks a file imported from a 3.x
  /// library, whose tags were guessed from the old tables
  /// ([importPhoneLibrary]).
  ///
  /// Returns what happened: `new-song`, `matched`, `review` (new song, but
  /// maybe the same as another), `known` (same file, no change),
  /// `proposed` (the tags differ from the song: proposals made), `stale`,
  /// `absorbed` (an imported file read for the first time).
  ({int fileId, int songId, String outcome}) addFile(
    int locationId,
    String path, {
    Map<String, Object?> tags = const {},
    FileFacts facts = const FileFacts(),
    String source = 'file-tags',
    double? added,
    String? origin,
    String? songUid,
  }) {
    return _tx(() {
      final t = now();
      final existing = db.select(
        'SELECT f.id, f.song_id, f.written_rev, f.origin, s.meta_rev FROM files f '
        'JOIN songs s ON s.id = f.song_id WHERE f.location_id = ? AND f.path = ?',
        [locationId, path],
      );
      if (existing.isNotEmpty) {
        final e = existing.first;
        final fileId = e['id'] as int, songId = e['song_id'] as int;
        _updateFacts(fileId, facts);
        if (e['origin'] == '3x' && origin == null) {
          _absorb(songId, fileId, tags);
          return (fileId: fileId, songId: songId, outcome: 'absorbed');
        }
        // A stale file shows old tags on purpose: it's waiting to be
        // rewritten, so its tags say nothing new.
        if ((e['written_rev'] as int) < (e['meta_rev'] as int)) {
          return (fileId: fileId, songId: songId, outcome: 'stale');
        }
        final n = _propose(songId, fileId, tags, source);
        return (
          fileId: fileId,
          songId: songId,
          outcome: n > 0 ? 'proposed' : 'known',
        );
      }

      // A file that says which song it is (the tag a projection or a
      // download writes) is that song, unless its length says otherwise.
      final named = songUid == null ? null : _songNamed(songUid, facts);
      final m = named != null
          ? (sure: named, maybe: null, reason: 'song tag')
          : _match(tags, facts);
      final int songId;
      String outcome;
      if (m.sure != null) {
        songId = m.sure!;
        outcome = 'matched';
      } else {
        songId = _insertSong(tags, facts.duration, created: added);
        outcome = 'new-song';
      }
      db.execute(
        'INSERT INTO files (song_id, location_id, path, codec, bitrate, sample_rate, '
        'bit_depth, channels, size, mtime, duration, fingerprint, written_rev, added, '
        'origin) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [
          songId,
          locationId,
          path,
          facts.codec,
          facts.bitrate,
          facts.sampleRate,
          facts.bitDepth,
          facts.channels,
          facts.size,
          facts.mtime,
          facts.duration,
          facts.fingerprint,
          // A new song was made from these very tags: they're current.
          outcome == 'new-song' ? 1 : 0, added ?? t, origin,
        ],
      );
      final fileId = db.lastInsertRowId;
      _heal(songId, locationId, path);
      if (outcome == 'matched' && origin == null) {
        // The new copy's tags may say more, or something else: proposals,
        // and the file is stale until it's rewritten from the song.
        final n = _propose(songId, fileId, tags, source);
        if (n > 0) {
          outcome = 'proposed';
        } else {
          // Its tags agree with the song: nothing to rewrite.
          db.execute(
            'UPDATE files SET written_rev = '
            '(SELECT meta_rev FROM songs WHERE id = ?) WHERE id = ?',
            [songId, fileId],
          );
        }
      } else if (m.maybe != null) {
        db.execute(
          'INSERT INTO match_review (${_uidCol}file_id, song_id, at, reason) '
          'VALUES ($_uidArg?, ?, ?, ?)',
          [if (normalised) newUid(), fileId, m.maybe, t, m.reason],
        );
        outcome = 'review';
      }
      return (fileId: fileId, songId: songId, outcome: outcome);
    });
  }

  /// The song whose uid a file's tag carries, when the file can be it: the
  /// song is held, and the file isn't of a clearly different length (a tag
  /// copied onto another recording).
  int? _songNamed(String uid, FileFacts facts) {
    if (!normalised || uid.isEmpty) return null;
    final r = db.select('SELECT id, duration FROM songs WHERE uid = ?', [uid]);
    if (r.isEmpty) return null;
    final sd = r.first['duration'] as num?, d = facts.duration;
    if (sd != null && d != null && (sd - d).abs() > unsureSeconds) return null;
    return r.first['id'] as int;
  }

  /// A file back at a path the phone's library once had (a playlist row and
  /// plays kept when schema 2 replaced the Flet tables) takes them again.
  void _heal(int songId, int locationId, String path) {
    if (!normalised) return;
    final k = db.select('SELECT kind FROM locations WHERE id = ?', [
      locationId,
    ]);
    if (k.isEmpty || k.first['kind'] != 'phone') return;
    for (final r in db.select(
      'SELECT playlist_id, position FROM playlist_missing WHERE path = ?',
      [path],
    ).toList()) {
      db.execute(
        'INSERT INTO playlist_entries (uid, playlist_id, song_id, position) '
        'VALUES (?, ?, ?, ?)',
        [newUid(), r['playlist_id'], songId, r['position']],
      );
    }
    db.execute('DELETE FROM playlist_missing WHERE path = ?', [path]);
    for (final r in db.select(
      'SELECT at, event, seconds, source, device FROM play_orphans WHERE path = ?',
      [path],
    ).toList()) {
      recordPlay(
        songId,
        at: (r['at'] as num).toDouble(),
        event: r['event'] as String,
        seconds: (r['seconds'] as num?)?.toDouble(),
        source: r['source'] as String?,
        device: r['device'] as String?,
      );
    }
    db.execute('DELETE FROM play_orphans WHERE path = ?', [path]);
  }

  /// An imported file's real tags replace what the import guessed, field by
  /// field, except fields the person has edited since (those have a
  /// revision). Not an edit: no revision, no `meta_rev` change.
  void _absorb(int songId, int fileId, Map<String, Object?> tags) {
    final edited = {
      for (final r in db.select(
        'SELECT DISTINCT field FROM song_revisions WHERE song_id = ?',
        [songId],
      ))
        r['field'] as String,
    };
    final s = song(songId)!;
    final sets = <String, Object?>{};
    for (final f in songFields) {
      if (edited.contains(f) || !tags.containsKey(f)) continue;
      final v = _clean(f, tags[f]);
      if (v != null && '${s[f]}' != '$v') sets[f] = v;
    }
    if (sets.isNotEmpty) {
      final artist = sets['artist'] ?? s['artist'];
      final title = sets['title'] ?? s['title'];
      db.execute(
        'UPDATE songs SET ${[for (final k in sets.keys) '$k = ?'].join(', ')}, '
        'match_key = ? WHERE id = ?',
        [...sets.values, matchKey(_text(artist), _text(title)), songId],
      );
      if (sets.keys.any(_linkFields.contains)) _link(songId);
    }
    db.execute('UPDATE files SET origin = NULL WHERE id = ?', [fileId]);
  }

  void _updateFacts(int fileId, FileFacts f) {
    // Other bytes: the hash no longer says anything (5.0 D.1).
    db.execute(
      'UPDATE files SET sha256 = NULL WHERE id = ? AND sha256 IS NOT NULL '
      'AND ((? IS NOT NULL AND ? IS NOT size) OR (? IS NOT NULL AND ? IS NOT mtime))',
      [fileId, f.size, f.size, f.mtime, f.mtime],
    );
    db.execute(
      'UPDATE files SET codec = COALESCE(?, codec), bitrate = COALESCE(?, bitrate), '
      'sample_rate = COALESCE(?, sample_rate), bit_depth = COALESCE(?, bit_depth), '
      'channels = COALESCE(?, channels), size = COALESCE(?, size), '
      'mtime = COALESCE(?, mtime), duration = COALESCE(?, duration), '
      'fingerprint = COALESCE(?, fingerprint) WHERE id = ?',
      [
        f.codec,
        f.bitrate,
        f.sampleRate,
        f.bitDepth,
        f.channels,
        f.size,
        f.mtime,
        f.duration,
        f.fingerprint,
        fileId,
      ],
    );
  }

  /// Finds the song [tags]/[facts] surely belong to, or one it might.
  /// A fingerprint matches by equality: the scanner stores a coarse hash of
  /// the Chromaprint, so one recording in two encodings agrees.
  ///
  /// [allow] says which songs may be the answer (for a song already held, the
  /// others that live on another device); null is any.
  ({int? sure, int? maybe, String reason}) _match(
    Map<String, Object?> tags,
    FileFacts facts, {
    bool Function(int songId)? allow,
  }) {
    final ok = allow ?? (_) => true;
    final fp = facts.fingerprint;
    final d = facts.duration;
    // What the audio says: the same recording as these songs' files, not
    // these, or can't tell.
    final other = <int>{}, doubt = <int>{};
    if (fp != null && fp.isNotEmpty) {
      final best = <int, double>{};
      for (final r in db.select(
        'SELECT song_id, fingerprint FROM files WHERE fingerprint = ? '
        'OR (fingerprint IS NOT NULL AND duration BETWEEN ? AND ?)',
        [fp, (d ?? -1e9) - unsureSeconds, (d ?? -1e9) + unsureSeconds],
      )) {
        final id = r['song_id'] as int;
        if (!ok(id)) continue;
        final sim = fingerprintSimilarity(fp, r['fingerprint'] as String);
        if (sim > (best[id] ?? -1)) best[id] = sim;
      }
      final same = [
        for (final e in best.entries)
          if (e.value >= kSameRecording) e.key,
      ];
      if (same.length == 1) {
        return (sure: same.single, maybe: null, reason: 'fingerprint');
      }
      if (same.length > 1) {
        return (
          sure: null,
          maybe: same.first,
          reason: 'sounds like several songs',
        );
      }
      for (final e in best.entries) {
        (e.value <= kOtherRecording ? other : doubt).add(e.key);
      }
    }
    final isrc = _clean('isrc', tags['isrc']) as String?;
    bool near(Object? sd, double tol) =>
        d == null || sd == null || ((sd as num) - d).abs() <= tol;
    if (isrc != null) {
      final r = db.select('SELECT id, duration FROM songs WHERE isrc = ?', [
        isrc,
      ]);
      final hits = [
        for (final s in r)
          if (near(s['duration'], unsureSeconds) &&
              !other.contains(s['id']) &&
              ok(s['id'] as int))
            s['id'] as int,
      ];
      if (hits.length == 1) {
        return doubt.contains(hits.first)
            ? (
                sure: null,
                maybe: hits.first,
                reason: 'same ISRC, audio differs',
              )
            : (sure: hits.first, maybe: null, reason: 'isrc');
      }
    }
    final key = matchKey(_text(tags['artist']), _text(tags['title']));
    if (key.isEmpty || !key.contains(RegExp(r'\S\u0000\S'))) {
      return (sure: null, maybe: null, reason: '');
    }
    final cands = db.select(
      'SELECT id, duration, album FROM songs WHERE match_key = ?',
      [key],
    );
    final sure = <int>[], maybe = <int>[];
    final album = fold(_text(tags['album']));
    for (final c in cands) {
      // The audio says it's another recording (a live take, a remix
      // tagged the same): not even worth a review.
      if (other.contains(c['id']) || !ok(c['id'] as int)) continue;
      final sameAlbum = album.isEmpty || fold(c['album'] as String?) == album;
      if (sameAlbum &&
          d != null &&
          c['duration'] != null &&
          near(c['duration'], sureSeconds)) {
        sure.add(c['id'] as int);
      } else if (near(c['duration'], unsureSeconds) ||
          (sameAlbum &&
              album.isNotEmpty &&
              near(c['duration'], _albumSlack(d)))) {
        // Same album and close in length: an edit or a cut copy is the
        // listener's call, never a silent second song (5.2.1). A take
        // much longer than that is simply another song.
        maybe.add(c['id'] as int);
      }
    }
    if (sure.length == 1) {
      return doubt.contains(sure.first)
          ? (sure: null, maybe: sure.first, reason: 'same tags, audio differs')
          : (sure: sure.first, maybe: null, reason: 'tags');
    }
    if (sure.length > 1) {
      return (sure: null, maybe: sure.first, reason: 'several songs match');
    }
    if (maybe.isNotEmpty) {
      return (
        sure: null,
        maybe: maybe.first,
        reason: 'same artist and title, other album or length',
      );
    }
    return (sure: null, maybe: null, reason: '');
  }

  /// Fields that hold several values joined with `;` ("Hip Hop;Trap").
  static const _listFields = {'artist', 'album_artist', 'genre', 'composer'};

  /// Whether [file]'s value says nothing the song's [current] doesn't: a
  /// reader that keeps only the first of several values ("Hip Hop" for
  /// "Hip Hop;Trap") isn't a disagreement.
  static bool _within(String field, Object? current, Object file) {
    if (!_listFields.contains(field) || current == null) return false;
    Set<String> parts(Object v) => {
      for (final x in '$v'.split(';'))
        if (x.trim().isNotEmpty) x.trim().toLowerCase(),
    };
    final have = parts(current);
    return parts(file).every(have.contains);
  }

  /// Compares a file's [tags] with its song (5.2.1). A field the song lacks
  /// is filled from the file at once: a blank isn't a disagreement, and
  /// the copies were asked about one at a time before, by the hundred.
  /// A field the song holds differently becomes a proposal, unless the
  /// file only names some of the song's values. An empty tag never clears
  /// a field. Returns how many fields disagree.
  int _propose(
    int songId,
    int fileId,
    Map<String, Object?> tags,
    String source,
  ) {
    final s = song(songId)!;
    final t = now();
    var n = 0;
    final fills = <String, Object?>{};
    for (final f in songFields) {
      if (!tags.containsKey(f) || f == 'artwork') continue;
      final v = _clean(f, tags[f]);
      if (v == null) continue;
      if ('${s[f]}' == '$v') continue;
      if (s[f] == null || '${s[f]}'.trim().isEmpty) {
        fills[f] = v;
        continue;
      }
      if (_within(f, s[f], v)) continue;
      final open = db.select(
        "SELECT 1 FROM proposals WHERE song_id = ? AND field = ? AND value = ? AND state = 'open'",
        [songId, f, '$v'],
      );
      if (open.isEmpty) {
        db.execute(
          'INSERT INTO proposals (${_uidCol}song_id, file_id, at, source, field, value) '
          'VALUES ($_uidArg?, ?, ?, ?, ?, ?)',
          [if (normalised) newUid(), songId, fileId, t, source, f, '$v'],
        );
      }
      n++;
    }
    if (fills.isNotEmpty) {
      final before = s['meta_rev'] as int;
      final rev = editSong(songId, fills, author: source);
      // This file already says what was filled: it is as current as it
      // was, not behind.
      db.execute(
        'UPDATE files SET written_rev = ? WHERE id = ? AND written_rev >= ?',
        [rev, fileId, before],
      );
    }
    return n;
  }

  /// How far apart two copies on the same album may be and still be asked
  /// about: [unsureSeconds], or 5% of the length when that is more.
  static double _albumSlack(double? d) => d == null
      ? unsureSeconds
      : (d * 0.05 > unsureSeconds ? d * 0.05 : unsureSeconds);

  /// Songs made apart before 5.2.1 only because their lengths differ by
  /// more than [unsureSeconds]: same artist, title and album, never
  /// reviewed. Each pair goes to review. Returns how many.
  int _reviewSplitPairs() {
    var n = 0;
    final t = now();
    for (final r in db.select(
      'SELECT a.id AS keep, b.id AS newer, '
      '(SELECT MIN(f.id) FROM files f WHERE f.song_id = b.id) AS file '
      'FROM songs a JOIN songs b ON b.match_key = a.match_key AND b.id > a.id '
      'WHERE substr(a.match_key, 1, 1) != char(0) '
      'AND substr(a.match_key, -1) != char(0) '
      "AND a.album IS NOT NULL AND a.album != '' "
      'AND lower(trim(a.album)) = lower(trim(b.album)) '
      'AND a.duration IS NOT NULL AND b.duration IS NOT NULL '
      'AND abs(a.duration - b.duration) <= '
      'max($unsureSeconds, 0.05 * max(a.duration, b.duration)) '
      'AND NOT EXISTS (SELECT 1 FROM match_review m WHERE '
      '(m.song_id = a.id AND m.file_id IN (SELECT id FROM files WHERE song_id = b.id)) OR '
      '(m.song_id = b.id AND m.file_id IN (SELECT id FROM files WHERE song_id = a.id)))',
    )) {
      if (r['file'] == null) continue;
      db.execute(
        'INSERT INTO match_review (${_uidCol}file_id, song_id, at, reason) '
        'VALUES ($_uidArg?, ?, ?, ?)',
        [
          if (normalised) newUid(),
          r['file'],
          r['keep'],
          t,
          'same artist, title and album, other length',
        ],
      );
      n++;
    }
    return n;
  }

  /// Settles the proposals made before 5.2.1 that only fill a blank, or
  /// that name some of a field's values: blanks are filled, the rest
  /// closed. Runs once per catalogue. Returns how many were settled.
  int settleFillIns() {
    if (!normalised) return 0;
    const key = 'fill_ins_settled';
    final done = db.select('SELECT 1 FROM catalogue_meta WHERE key = ?', [key]);
    if (done.isNotEmpty) return 0;
    return _tx(() {
      var settled = 0;
      final open = db.select(
        // From a file only: a tool's suggestion stays the listener's call.
        "SELECT id, song_id, field, value, source FROM proposals "
        "WHERE state = 'open' AND file_id IS NOT NULL ORDER BY id",
      );
      for (final p in open) {
        final id = p['id'] as int, sid = p['song_id'] as int;
        final field = p['field'] as String;
        final s = song(sid);
        if (s == null || p['value'] == null) continue;
        final cur = s[field];
        if (cur == null || '$cur'.trim().isEmpty) {
          editSong(sid, {field: p['value']}, author: '${p['source']}');
          db.execute("UPDATE proposals SET state = 'accepted' WHERE id = ?", [
            id,
          ]);
          settled++;
        } else if (_within(field, cur, p['value']!)) {
          closeProposal(id, 'superseded');
          settled++;
        }
      }
      settled += _reviewSplitPairs();
      db.execute('INSERT INTO catalogue_meta (key, value) VALUES (?, ?)', [
        key,
        '${now()}',
      ]);
      return settled;
    });
  }

  /// The SQL condition on `files f JOIN songs s` for a stale file: behind
  /// its song, read at least once (an imported file's song holds guesses
  /// until then, which must never be written into it), and with no open
  /// proposals (the listener decides first; rewriting would erase what
  /// they're deciding about).
  /// The name a location `l` shows (SQL, for a query that joins
  /// `locations l`): a phone's is its device's name ("Pixel 8"), except on
  /// that phone itself, which keeps its own ("This phone"). Folders and
  /// drives keep theirs.
  static const locationName =
      "(CASE WHEN l.kind = 'phone' AND l.uid IS NOT "
      "(SELECT value FROM catalogue_meta WHERE key = 'self_location') "
      'THEN COALESCE((SELECT name FROM devices WHERE uid = l.device), l.name) '
      'ELSE l.name END)';

  /// Files (of `files`, by its own column names) that may be FLAC in an M4A,
  /// listed before FLAC there was recognised: nothing is known of the sound,
  /// which AAC and ALAC always tell. A scan reads them again.
  static const maybeFlacWhere =
      "(UPPER(COALESCE(codec, '')) IN ('M4A', 'MP4') "
      'AND bit_depth IS NULL AND bitrate IS NULL AND sample_rate IS NULL)';

  static const staleWhere =
      'f.written_rev < s.meta_rev AND f.origin IS NULL AND NOT EXISTS '
      "(SELECT 1 FROM proposals p WHERE p.file_id = f.id AND p.state = 'open')";

  /// Files at [locationId] (or anywhere) whose tags are behind their song.
  /// An imported file waits until it has been read once (its song holds
  /// guesses until then, which must never be written into it).
  /// [afterId] continues a listing past the files already seen.
  List<Map<String, Object?>> staleFiles({
    int? locationId,
    int afterId = 0,
    int limit = 500,
  }) => [
    for (final r in db.select(
      'SELECT f.id, f.path, f.location_id, f.song_id, f.written_rev, s.meta_rev '
      'FROM files f JOIN songs s ON s.id = f.song_id '
      'WHERE $staleWhere AND f.id > ? '
      '${locationId == null ? '' : 'AND f.location_id = ?'} '
      'ORDER BY f.id LIMIT ?',
      [afterId, ?locationId, limit],
    ))
      {...r},
  ];

  int staleCount({int? locationId}) =>
      db.select(
            'SELECT COUNT(*) AS n FROM files f JOIN songs s ON s.id = f.song_id '
            'WHERE $staleWhere '
            '${locationId == null ? '' : 'AND f.location_id = ?'}',
            [?locationId],
          ).first['n']
          as int;

  /// The device holding file [fileId] rewrote its tags from revision [rev];
  /// the file's new [size] and [mtime], so the next scan doesn't read it
  /// again as if someone else had changed it.
  void markWritten(int fileId, int rev, {int? size, double? mtime}) =>
      db.execute(
        'UPDATE files SET written_rev = MAX(written_rev, ?), '
        'size = COALESCE(?, size), mtime = COALESCE(?, mtime) WHERE id = ?',
        [rev, size, mtime, fileId],
      );

  /// Replacing an audio file changes its path key on sync. Insert the
  /// verified copy first so the song, its plays and playlists never vanish.
  void replaceAudioCopy({
    required int locationId,
    required String oldPath,
    required String newPath,
    required String songUid,
    required FileFacts facts,
  }) => _tx(() {
    final old = fileAt(locationId, oldPath);
    if (old == null ||
        songIdByUid(songUid) != old.songId ||
        (newPath != oldPath && fileAt(locationId, newPath) != null)) {
      throw StateError('The library changed during conversion.');
    }
    // An M4A made from an M4A keeps its name: the same file, other bytes.
    if (newPath == oldPath) {
      _updateFacts(old.fileId, facts);
      return;
    }
    final added =
        db.select('SELECT added FROM files WHERE id = ?', [
              old.fileId,
            ]).single['added']
            as num?;
    final next = addFile(
      locationId,
      newPath,
      facts: facts,
      songUid: songUid,
      added: added?.toDouble(),
    );
    if (next.songId != old.songId) {
      throw StateError('The converted song does not match.');
    }
    removeFile(old.fileId);
  });

  void removeFile(int fileId) => _tx(() {
    // Closed first: deleting the file takes its reviews with it.
    db.execute(
      "UPDATE match_review SET state = 'gone' WHERE file_id = ? AND state = 'open'",
      [fileId],
    );
    db.execute('DELETE FROM files WHERE id = ?', [fileId]);
  });

  List<Map<String, Object?>> files(int songId) => [
    for (final r in db.select(
      'SELECT f.*, $locationName AS location, l.kind, l.online FROM files f '
      'JOIN locations l ON l.id = f.location_id WHERE f.song_id = ? ORDER BY f.id',
      [songId],
    ))
      {...r},
  ];

  // ── Proposals ──

  List<Map<String, Object?>> openProposals({int? songId, int limit = 500}) => [
    for (final r in db.select(
      "SELECT * FROM proposals WHERE state = 'open' "
      '${songId == null ? '' : 'AND song_id = ?'} ORDER BY id LIMIT ?',
      [?songId, limit],
    ))
      {...r},
  ];

  /// Suggests [changes] (field → value) for song [id] from [source] (a
  /// tool, say `mcp:Claude`): open proposals for the listener to accept or
  /// turn down, for any song wherever its truth lives. A value equal to the
  /// song's, or one already suggested, is skipped; clearing a field isn't
  /// suggested. Returns how many were added. Unknown fields, `artwork` or an
  /// unknown song throw [ArgumentError].
  int suggest(int id, Map<String, Object?> changes, {required String source}) {
    for (final k in changes.keys) {
      if (!songFields.contains(k) || k == 'artwork') {
        throw ArgumentError.value(k, 'field', 'not a song field');
      }
    }
    return _tx(() {
      final s = song(id);
      if (s == null) throw ArgumentError.value(id, 'id', 'no such song');
      final t = now();
      var n = 0;
      for (final e in changes.entries) {
        final v = _clean(e.key, e.value);
        if (v == null) {
          throw ArgumentError.value(e.value, e.key, 'empty or not valid');
        }
        if ('${s[e.key]}' == '$v') continue;
        final open = db.select(
          "SELECT 1 FROM proposals WHERE song_id = ? AND field = ? AND value = ? AND state = 'open'",
          [id, e.key, '$v'],
        );
        if (open.isNotEmpty) continue;
        db.execute(
          'INSERT INTO proposals (${_uidCol}song_id, file_id, at, source, field, value) '
          'VALUES ($_uidArg?, NULL, ?, ?, ?, ?)',
          [if (normalised) newUid(), id, t, source, e.key, '$v'],
        );
        n++;
      }
      return n;
    });
  }

  /// Applies proposal [id] to its song (and so, in time, to every file).
  int acceptProposal(int id, {String author = 'review'}) => _tx(() {
    final p = _proposal(id);
    final rev = editSong(p['song_id'] as int, {
      p['field'] as String: p['value'],
    }, author: '$author (${p['source']})');
    db.execute("UPDATE proposals SET state = 'accepted' WHERE id = ?", [id]);
    return rev;
  });

  /// Turns proposal [id] down; the file it came from is rewritten from the
  /// song, so it stops disagreeing.
  void rejectProposal(int id) => _tx(() {
    final p = _proposal(id);
    db.execute("UPDATE proposals SET state = 'rejected' WHERE id = ?", [id]);
    if (p['file_id'] != null) {
      db.execute('UPDATE files SET written_rev = 0 WHERE id = ?', [
        p['file_id'],
      ]);
    }
  });

  /// Closes proposal [id] as [state] without touching its song: it was
  /// settled where the song's truth lives (another device's tag editor),
  /// and that device's next mirror brings the result.
  void closeProposal(int id, String state) => db.execute(
    "UPDATE proposals SET state = ? WHERE id = ? AND state = 'open'",
    [state, id],
  );

  Map<String, Object?> _proposal(int id) {
    final r = db.select(
      "SELECT * FROM proposals WHERE id = ? AND state = 'open'",
      [id],
    );
    if (r.isEmpty) throw StateError('No open proposal $id');
    return {...r.first};
  }

  // ── Matching review ──

  List<Map<String, Object?>> openReviews({int limit = 200}) => [
    for (final r in db.select(
      "SELECT * FROM match_review WHERE state = 'open' ORDER BY id LIMIT ?",
      [limit],
    ))
      {...r},
  ];

  /// The two are one song: [drop]'s files and plays move to [keep], and
  /// [drop] goes. Fields [keep] lacks are filled from [drop] as an edit.
  void mergeSongs(int keep, int drop, {required String author}) => _tx(() {
    if (keep == drop) return;
    final k = song(keep), d = song(drop);
    if (k == null || d == null) throw StateError('No such song');
    final fill = <String, Object?>{
      for (final f in songFields)
        if (k[f] == null && d[f] != null) f: d[f],
    };
    if (fill.isNotEmpty) {
      _edit(
        keep,
        fill,
        author,
        force: false,
        found: {
          for (final f in foundFields)
            if (fill.containsKey(f) && d['found_$f'] != null)
              f: d['found_$f'] as String,
        },
      );
    }
    sync?.mergeStarting(d['uid'] as String);
    _moveInto(keep, drop);
    sync?.mergeDone(
      dropUid: d['uid'] as String,
      keepUid: k['uid'] as String,
      keepId: keep,
    );
    // Its own revision: the moved files are rewritten from [keep].
    final rev = (song(keep)!['meta_rev'] as int) + 1, t = now();
    db.execute('UPDATE songs SET meta_rev = ?, updated = ? WHERE id = ?', [
      rev,
      t,
      keep,
    ]);
    db.execute(
      'INSERT INTO song_revisions (song_id, rev, at, author, field, before, after) '
      "VALUES (?, ?, ?, ?, 'merged', ?, NULL)",
      [keep, rev, t, author, d['uid']],
    );
  });

  /// Song [drop] becomes song [keep]: its files, plays and playlist entries
  /// go to [keep], and the row goes. Fields are not touched. Its open
  /// proposals and the reviews that merge settles are closed, unless the
  /// merge came from another device ([close] false): that device sent what
  /// it closed.
  void moveSongInto(int keep, int drop, {bool close = true}) =>
      _tx(() => _moveInto(keep, drop, close: close));

  void _moveInto(int keep, int drop, {bool close = true}) {
    db.execute(
      'UPDATE files SET song_id = ?, written_rev = 0 WHERE song_id = ?',
      [keep, drop],
    );
    db.execute('UPDATE OR IGNORE plays SET song_id = ? WHERE song_id = ?', [
      keep,
      drop,
    ]);
    db.execute('DELETE FROM plays WHERE song_id = ?', [drop]);
    if (normalised) {
      db.execute('UPDATE playlist_entries SET song_id = ? WHERE song_id = ?', [
        keep,
        drop,
      ]);
      db.execute('DELETE FROM song_features WHERE song_id = ?', [drop]);
      // As its analysis: the sync engine gives the survivor the newest.
      db.execute('DELETE FROM song_lyrics WHERE song_id = ?', [drop]);
    }
    if (close) {
      db.execute(
        "UPDATE proposals SET state = 'superseded' WHERE song_id = ? AND state = 'open'",
        [drop],
      );
      db.execute(
        "UPDATE match_review SET state = 'merged' WHERE state = 'open' AND "
        '((song_id = ? AND file_id IN (SELECT id FROM files WHERE song_id = ?)) OR song_id = ?)',
        [keep, keep, drop],
      );
    }
    final album = db.select('SELECT album_id FROM songs WHERE id = ?', [drop]);
    db.execute('DELETE FROM songs WHERE id = ?', [drop]);
    if (normalised) {
      // The album shows what its songs say, and one fewer says it.
      if (album.isNotEmpty && album.first['album_id'] != null) {
        entities.refreshAlbum(album.first['album_id'] as int);
      }
      entities.prune();
    }
  }

  // ── The same recording on two devices ──

  /// The devices that hold a file of song [id] (a location with no device,
  /// as the old link made them, stands for itself).
  Set<String> _holders(int id) => {
    for (final r in db.select(
      'SELECT COALESCE(l.device, l.uid) AS d FROM files f '
      'JOIN locations l ON l.id = f.location_id WHERE f.song_id = ?',
      [id],
    ))
      r['d'] as String,
  };

  /// A review already joins these two songs: in any state, or one that was
  /// [answered].
  bool _reviewed(int a, int b, {bool answered = false}) => db.select(
    'SELECT 1 FROM match_review r JOIN files f ON f.id = r.file_id '
    'WHERE ((f.song_id = ? AND r.song_id = ?) '
    'OR (f.song_id = ? AND r.song_id = ?)) '
    "${answered ? "AND r.state != 'open' " : ''}LIMIT 1",
    [a, b, b, a],
  ).isNotEmpty;

  /// Songs [a] and [b] become one; the one edited more keeps its words.
  void _joinSongs(int a, int b, {required String author}) {
    final keepB =
        (song(b)!['meta_rev'] as int) >= (song(a)!['meta_rev'] as int);
    mergeSongs(keepB ? b : a, keepB ? a : b, author: author);
  }

  /// Files with the very bytes of one whose song is known join that song,
  /// also when the device that had it is gone: what was found out about it
  /// there (which song it is, a review answered) would be asked again for
  /// each new computer. Returns how many songs were joined.
  int _joinKnownBytes({required String author}) {
    final known = sync?.songsByHash() ?? const <String, Set<int>>{};
    if (known.isEmpty) return 0;
    var n = 0;
    for (final f in db.select(
      'SELECT id, sha256 FROM files WHERE sha256 IS NOT NULL ORDER BY id',
    )) {
      final songs = known[f['sha256']];
      if (songs == null) continue;
      // As it is by now: an earlier file may have joined it.
      final now = db.select('SELECT song_id FROM files WHERE id = ?', [
        f['id'],
      ]);
      final mine = now.first['song_id'] as int;
      final others = [
        for (final s in songs)
          if (s != mine && song(s) != null) s,
      ];
      if (others.length != 1) continue;
      final other = others.single;
      // Both on one device: apart on purpose.
      if (_holders(mine).intersection(_holders(other)).isNotEmpty ||
          _reviewed(mine, other, answered: true)) {
        continue;
      }
      _joinSongs(mine, other, author: author);
      n++;
    }
    return n;
  }

  /// What an album's name says of its edition ("(Deluxe Edition)", "[2021,
  /// Reissue with Bonus Track]"). A remaster or a live album is not one: its
  /// recordings are others.
  static final _edition = RegExp(
    r'\s*[\(\[](?![^\)\]]*\b(?:remaster|live|remix|acoustic|demo))'
    r'[^\)\]]*\b(?:deluxe|reissue|bonus|edition|expanded|explicit)\b'
    r'[^\)\]]*[\)\]]\s*$',
    caseSensitive: false,
  );

  static String _albumProper(Object? album) =>
      fold('${album ?? ''}'.replaceFirst(_edition, ''));

  /// Whether two songs' artists are one credit written shorter or longer
  /// ("A" and "A, B, C"). A song without an artist goes by its album's.
  static bool _sameCredit(Map<String, Object?> a, Map<String, Object?> b) {
    String credit(Map<String, Object?> s) {
      final own = fold(s['artist'] as String?);
      return own.isEmpty ? fold(s['album_artist'] as String?) : own;
    }

    final x = credit(a), y = credit(b);
    return x.isNotEmpty &&
        y.isNotEmpty &&
        (x == y || x.startsWith('$y ') || y.startsWith('$x '));
  }

  /// The devices that hold song [id] of their own accord: a file as large as
  /// one another device had of it before, in the same format, was copied from
  /// there (a mirror's, a download's) and says nothing.
  Set<String> _ownHolders(int id) {
    final files = db.select(
      'SELECT COALESCE(l.device, l.uid) AS d, f.size, f.codec, f.added '
      'FROM files f JOIN locations l ON l.id = f.location_id '
      'WHERE f.song_id = ?',
      [id],
    );
    bool copied(Map<String, Object?> f) => files.any(
      (o) =>
          o['d'] != f['d'] &&
          f['size'] != null &&
          o['size'] == f['size'] &&
          o['codec'] == f['codec'] &&
          o['added'] != null &&
          f['added'] != null &&
          (o['added'] as num) < (f['added'] as num),
    );
    return {
      for (final f in files)
        if (!copied(f)) f['d'] as String,
    };
  }

  /// How far apart the lengths of one recording in two formats are, at most,
  /// where the names alone don't settle it ([_joinSameNamed]).
  static const _sameLength = 0.5;

  /// Joins songs of two devices that the tags of one file or the other tell
  /// apart by a detail only: another edition of the album, a longer list of
  /// artists, no artist at all. The title, the album proper and the length
  /// (to half a second) must be the same, no two ISRCs may differ, and one
  /// song only may answer. Looks at every song each time: a copy that comes
  /// later, or a rule that wasn't there, must not leave a pair for good.
  int _joinSameNamed({required String author}) {
    final byTitle = <String, List<Map<String, Object?>>>{};
    for (final r in db.select(
      'SELECT id, artist, album_artist, album, isrc, duration, match_key '
      'FROM songs WHERE duration IS NOT NULL AND album IS NOT NULL '
      'AND match_key IS NOT NULL ORDER BY id',
    )) {
      final title = (r['match_key'] as String).split('\u0000').last;
      if (title.isNotEmpty) (byTitle[title] ??= []).add(r);
    }
    var n = 0;
    for (final group in byTitle.values) {
      if (group.length < 2) continue;
      bool same(Map<String, Object?> a, Map<String, Object?> b) {
        final x = a['id'] as int, y = b['id'] as int;
        if (x == y ||
            ((a['duration'] as num) - (b['duration'] as num)).abs() >
                _sameLength ||
            (a['isrc'] != null &&
                b['isrc'] != null &&
                a['isrc'] != b['isrc'])) {
          return false;
        }
        final album = _albumProper(a['album']);
        if (album.isEmpty ||
            album != _albumProper(b['album']) ||
            !_sameCredit(a, b)) {
          return false;
        }
        final p = _ownHolders(x), q = _ownHolders(y);
        return p.isNotEmpty &&
            q.isNotEmpty &&
            p.intersection(q).isEmpty &&
            !_reviewed(x, y, answered: true);
      }

      final gone = <Object?>{};
      for (final a in group) {
        if (gone.contains(a['id'])) continue;
        final hits = [
          for (final b in group)
            if (!gone.contains(b['id']) && same(a, b)) b,
        ];
        // Several could be it, from here or from there: not for us to say.
        if (hits.length != 1 ||
            group.where((c) => same(hits.single, c)).length != 1) {
          continue;
        }
        _joinSongs(a['id'] as int, hits.single['id'] as int, author: author);
        gone.addAll([a['id'], hits.single['id']]);
        n++;
      }
    }
    return n;
  }

  /// Songs that two devices made on their own (a file copied to the phone,
  /// scanned there; the same album ripped twice) may be one recording. Each
  /// song not yet looked at is compared with the songs held only by other
  /// devices, by the rules a new file is matched by: a sure match is merged,
  /// an unsure one waits in To review (as the file of the one and the song
  /// of the other). Songs on one device are left alone (kept apart on
  /// purpose, or never matched), and so is a pair a review already joined.
  /// A song whose ISRC became known or changed since is looked at again: the
  /// lookup online comes after the scan, and says of many an open review that
  /// the two are one. Files whose exact bytes are known join their song first
  /// ([_joinKnownBytes]), those told apart by a detail of their tags last
  /// ([_joinSameNamed]).
  /// Run where the decision should be made once (the Mac); the merges and
  /// reviews reach the others through sync.
  ({int merged, int reviews}) matchAcrossDevices({String author = 'match'}) {
    if (!normalised) return (merged: 0, reviews: 0);
    db.execute(
      'CREATE TABLE IF NOT EXISTS match_checked (uid TEXT PRIMARY KEY) '
      'WITHOUT ROWID',
    );
    // The ISRC a song had when it was looked at.
    if (!db
        .select('PRAGMA table_info(match_checked)')
        .any((c) => c['name'] == 'isrc')) {
      db.execute('ALTER TABLE match_checked ADD COLUMN isrc TEXT');
    }
    var merged = 0, reviews = 0;
    _tx(() {
      merged += _joinKnownBytes(author: author);
      final todo = [
        for (final r in db.select(
          'SELECT s.id, s.uid, s.isrc, m.uid IS NOT NULL AS again FROM songs s '
          'LEFT JOIN match_checked m ON m.uid = s.uid WHERE m.uid IS NULL '
          'OR (s.isrc IS NOT NULL AND s.isrc IS NOT m.isrc) ORDER BY s.id',
        ))
          (
            id: r['id'] as int,
            uid: r['uid'] as String,
            isrc: r['isrc'] as String?,
            again: r['again'] == 1,
          ),
      ];
      for (final t in todo) {
        final s = song(t.id);
        db.execute(
          'INSERT INTO match_checked (uid, isrc) VALUES (?, ?) '
          'ON CONFLICT (uid) DO UPDATE SET isrc = excluded.isrc',
          [t.uid, t.isrc],
        );
        if (s == null) continue; // merged into another meanwhile
        final mine = _holders(t.id);
        if (mine.isEmpty) continue;
        final fp = db.select(
          'SELECT fingerprint FROM files WHERE song_id = ? '
          "AND fingerprint IS NOT NULL AND fingerprint != '' LIMIT 1",
          [t.id],
        );
        final m = _match(
          {
            'artist': s['artist'],
            'title': s['title'],
            'album': s['album'],
            'isrc': s['isrc'],
          },
          FileFacts(
            duration: (s['duration'] as num?)?.toDouble(),
            fingerprint: fp.isEmpty ? null : fp.first['fingerprint'] as String,
          ),
          allow: (c) {
            if (c == t.id) return false;
            final h = _holders(c);
            return h.isNotEmpty &&
                h.intersection(mine).isEmpty &&
                !_reviewed(t.id, c, answered: t.again);
          },
        );
        // An ISRC looked up online was found by the song's name: on its own
        // it doesn't make one song of two with other names or lengths.
        final sure = m.sure != null && (!t.again || _alike(s, song(m.sure!)!));
        if (sure) {
          _joinSongs(t.id, m.sure!, author: author);
          merged++;
        } else if (m.maybe != null && !_reviewed(t.id, m.maybe!)) {
          final f = db.select(
            'SELECT id FROM files WHERE song_id = ? ORDER BY id LIMIT 1',
            [t.id],
          );
          db.execute(
            'INSERT INTO match_review (${_uidCol}file_id, song_id, at, reason) '
            'VALUES ($_uidArg?, ?, ?, ?)',
            [if (normalised) newUid(), f.first['id'], m.maybe, now(), m.reason],
          );
          reviews++;
        }
      }
      merged += _joinSameNamed(author: author);
    });
    return (merged: merged, reviews: reviews);
  }

  /// The same artist and title, and as good as the same length.
  static bool _alike(Map<String, Object?> a, Map<String, Object?> b) {
    final x = a['duration'] as num?, y = b['duration'] as num?;
    return a['match_key'] == b['match_key'] &&
        x != null &&
        y != null &&
        (x - y).abs() <= sureSeconds;
  }

  /// Whether a song without a file on [device] is, as far as anyone can tell
  /// yet, one [device] already holds under another entry: two devices that
  /// each scanned the same recording are two songs until the matching has
  /// joined them. By the rules of [matchAcrossDevices], a sure match and an
  /// unsure one alike (that one waits in To review). Not so for a pair the
  /// matching looked at and left alone, or that was told apart.
  ///
  /// [also] are songs [device] is about to get: one of them counts as held.
  bool Function(int songId) twinOn(String device, {Set<int> also = const {}}) {
    if (!normalised) return (_) => false;
    final holders = <int, Set<String>>{};
    for (final r in db.select(
      'SELECT DISTINCT f.song_id AS s, COALESCE(l.device, l.uid) AS d '
      'FROM files f JOIN locations l ON l.id = f.location_id '
      'WHERE f.song_id IS NOT NULL',
    )) {
      (holders[r['s'] as int] ??= {}).add(r['d'] as String);
    }
    final open = <(int, int)>{}, closed = <(int, int)>{};
    for (final r in db.select(
      'SELECT f.song_id AS a, r.song_id AS b, r.state FROM match_review r '
      'JOIN files f ON f.id = r.file_id '
      'WHERE f.song_id IS NOT NULL AND r.song_id IS NOT NULL',
    )) {
      final a = r['a'] as int, b = r['b'] as int;
      (r['state'] == 'open' ? open : closed).addAll([(a, b), (b, a)]);
    }
    final looked = {
      if (db
          .select("SELECT 1 FROM sqlite_master WHERE name = 'match_checked'")
          .isNotEmpty)
        for (final r in db.select(
          'SELECT s.id FROM songs s JOIN match_checked m ON m.uid = s.uid',
        ))
          r['id'] as int,
    };
    return (id) {
      final mine = holders[id];
      if (mine == null) return false;
      bool held(int c) =>
          also.contains(c) || (holders[c]?.contains(device) ?? false);
      if (open.any((p) => p.$1 == id && held(p.$2))) return true;
      final s = song(id);
      if (s == null) return false;
      final fp = db.select(
        'SELECT fingerprint FROM files WHERE song_id = ? '
        "AND fingerprint IS NOT NULL AND fingerprint != '' LIMIT 1",
        [id],
      );
      final m = _match(
        {
          'artist': s['artist'],
          'title': s['title'],
          'album': s['album'],
          'isrc': s['isrc'],
        },
        FileFacts(
          duration: (s['duration'] as num?)?.toDouble(),
          fingerprint: fp.isEmpty ? null : fp.first['fingerprint'] as String,
        ),
        allow: (c) =>
            c != id &&
            held(c) &&
            !closed.contains((id, c)) &&
            !(looked.contains(id) && looked.contains(c)) &&
            holders[c]!.intersection(mine).isEmpty,
      );
      return m.sure != null || m.maybe != null;
    };
  }

  /// Not the same song after all: the review closes.
  void keepApart(int reviewId) => db.execute(
    "UPDATE match_review SET state = 'apart' WHERE id = ?",
    [reviewId],
  );

  // ── Content hashes (5.0 D.1) ──

  /// This device's file [fileId] hashes to [sha256] (lower-case hex), or
  /// its hash is unknown again (null). Synced: the other devices learn that
  /// this one holds these exact bytes.
  void setFileHash(int fileId, String? sha256) => db.execute(
    'UPDATE files SET sha256 = ? WHERE id = ? AND sha256 IS NOT ?',
    [sha256, fileId, sha256],
  );

  /// The right bytes were put back over file [fileId], which was damaged:
  /// its hash [sha256] says so again, and its time is the new file's.
  void setFileRepaired(int fileId, String sha256, double mtime) => db.execute(
    'UPDATE files SET sha256 = ?, mtime = ? WHERE id = ?',
    [sha256, mtime, fileId],
  );

  /// Up to [limit] of this device's files with no hash yet, in [locations]
  /// (ids), by id from just past [after]: `(fileId, locationId, path,
  /// size)`.
  List<({int fileId, int locationId, String path, int? size})> filesToHash(
    Iterable<int> locations, {
    int limit = 50,
    int after = 0,
  }) {
    final ids = locations.toList();
    if (ids.isEmpty) return const [];
    return [
      for (final r in db.select(
        'SELECT id, location_id, path, size FROM files WHERE sha256 IS NULL '
        "AND (origin IS NULL OR origin != 'mirror') "
        'AND location_id IN (${List.filled(ids.length, '?').join(',')}) '
        'AND id > ? ORDER BY id LIMIT ?',
        [...ids, after, limit],
      ))
        (
          fileId: r['id'] as int,
          locationId: r['location_id'] as int,
          path: r['path'] as String,
          size: r['size'] as int?,
        ),
    ];
  }

  /// Whether a device other than [exceptDevice] holds a file of song
  /// [songId] with these exact bytes ([sha256]): the copy here may go.
  bool heldElsewhere(int songId, String sha256, String exceptDevice) =>
      db.select(
        'SELECT 1 FROM files f JOIN locations l ON l.id = f.location_id '
        'WHERE f.song_id = ? AND f.sha256 = ? '
        'AND COALESCE(l.device, l.uid) != ? LIMIT 1',
        [songId, sha256, exceptDevice],
      ).isNotEmpty;

  // ── Mirrors ──
  //
  // Another device's files, as sync brings them: origin `mirror`, so they
  // are never rewritten from here (that device writes its own).

  /// [locationId]'s file at [path] belongs to song [songId], as that device
  /// reports it.
  int mirrorFile(
    int locationId,
    String path,
    int songId, {
    FileFacts facts = const FileFacts(),
    double? added,
    String? sha256,
  }) {
    db.execute(
      'INSERT INTO files (song_id, location_id, path, codec, bitrate, sample_rate, '
      'bit_depth, channels, size, mtime, duration, fingerprint, written_rev, added, '
      "origin, sha256) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, 'mirror', ?) "
      'ON CONFLICT (location_id, path) DO UPDATE SET song_id = excluded.song_id, '
      'codec = excluded.codec, bitrate = excluded.bitrate, '
      'sample_rate = excluded.sample_rate, bit_depth = excluded.bit_depth, '
      'channels = excluded.channels, size = excluded.size, mtime = excluded.mtime, '
      'duration = excluded.duration, fingerprint = excluded.fingerprint, '
      "added = excluded.added, origin = 'mirror', sha256 = excluded.sha256",
      [
        songId,
        locationId,
        path,
        facts.codec,
        facts.bitrate,
        facts.sampleRate,
        facts.bitDepth,
        facts.channels,
        facts.size,
        facts.mtime,
        facts.duration,
        facts.fingerprint,
        added ?? now(),
        sha256,
      ],
    );
    return fileAt(locationId, path)!.fileId;
  }

  /// Song [id] is gone from the library, with its files' rows, plays,
  /// history, proposals and what it stood in (playlists, analysis). Files on
  /// disk are never touched. Artists and albums nothing is left in go too.
  ///
  /// [forget] is *Delete from library*: this device's files of the song that
  /// are still listed go on the ignored list (so a scan does not bring the
  /// song back), and the deletion says so to the other devices, which do the
  /// same with theirs. Without it (clearing the library) files are scanned in
  /// again.
  void removeSong(int id, {bool forget = false}) => _tx(() {
    for (final t in ['plays', 'song_revisions', 'proposals', 'match_review']) {
      db.execute('DELETE FROM $t WHERE song_id = ?', [id]);
    }
    final album = db.select('SELECT album_id FROM songs WHERE id = ?', [id]);
    if (forget && normalised) {
      db.execute(
        'INSERT OR REPLACE INTO ignored_files '
        '(location_id, path, size, mtime, song_uid, at) '
        'SELECT f.location_id, f.path, f.size, COALESCE(f.mtime, f.added), s.uid, ? '
        'FROM files f JOIN songs s ON s.id = f.song_id '
        "WHERE f.song_id = ? AND f.origin IS NOT 'mirror'",
        [now(), id],
      );
      _setForget(1);
      try {
        db.execute('DELETE FROM songs WHERE id = ?', [id]);
      } finally {
        _setForget(0);
      }
    } else {
      db.execute('DELETE FROM songs WHERE id = ?', [id]);
    }
    if (normalised) {
      if (album.isNotEmpty && album.first['album_id'] != null) {
        entities.refreshAlbum(album.first['album_id'] as int);
      }
      entities.prune();
    }
  });

  /// The file at [path] lets go of its song, to be read again as another
  /// (a download a scan read before this device knew which song it was):
  /// its row goes, and the song too when nothing else is left of it (no file
  /// anywhere, no play, no place in a playlist): it was only that file.
  void releaseFile(int locationId, String path) => _tx(() {
    final f = fileAt(locationId, path);
    if (f == null) return;
    removeFile(f.fileId);
    final left = db.select(
      'SELECT 1 FROM files WHERE song_id = ?1 UNION ALL '
      'SELECT 1 FROM plays WHERE song_id = ?1 '
      '${normalised ? 'UNION ALL SELECT 1 FROM playlist_entries WHERE song_id = ?1 ' : ''}'
      'LIMIT 1',
      [f.songId],
    );
    if (left.isEmpty) removeSong(f.songId);
  });

  void _setForget(int v) => db.execute(
    "INSERT OR REPLACE INTO sync_state (k, v) VALUES ('forget', ?)",
    [v],
  );

  /// The files at [locationId] a scan passes over (their song was deleted
  /// from the library), by path, with the size and time they had.
  Map<String, ({int? size, double? mtime})> ignoredAt(int locationId) => {
    if (normalised)
      for (final r in db.select(
        'SELECT path, size, mtime FROM ignored_files WHERE location_id = ?',
        [locationId],
      ))
        r['path'] as String: (
          size: r['size'] as int?,
          mtime: (r['mtime'] as num?)?.toDouble(),
        ),
  };

  /// [paths] at [locationId] are no longer passed over (the file changed or
  /// left).
  void unignore(int locationId, Iterable<String> paths) {
    if (!normalised) return;
    _tx(() {
      for (final p in paths) {
        db.execute(
          'DELETE FROM ignored_files WHERE location_id = ? AND path = ?',
          [locationId, p],
        );
      }
    });
  }

  /// Nothing is passed over any more (the library was wiped: every file is
  /// scanned in again).
  void clearIgnored() {
    if (normalised) db.execute('DELETE FROM ignored_files');
  }

  /// Whether a file found with [size] and [mtime] is still the one [was]
  /// recorded: same time (within a second, the phone's scanner's grain) and,
  /// when both are known, the same size.
  static bool sameIgnored(
    ({int? size, double? mtime}) was, {
    int? size,
    required double mtime,
  }) =>
      was.mtime != null &&
      (was.mtime! - mtime).abs() <= 1.0 &&
      (was.size == null || size == null || was.size == size);

  /// Forgets the plays the old link copied here from other devices (a play
  /// recorded here has no device, or this Mac's old name for it, `mac`): sync
  /// brings them again, from the device that heard them. For the migration
  /// that turns sync on. Returns how many went.
  int dropCopiedPlays() => _quietly(() {
    db.execute("DELETE FROM plays WHERE device NOT IN ('', 'mac')");
    return db.updatedRows;
  });

  T _quietly<T>(T Function() body) => sync == null ? body() : sync!.quiet(body);

  // ── Plays ──

  /// Plays this device heard are stored with no device (`''`; sync reads that
  /// as "mine"). An earlier 4.5 build stamped them with the location's
  /// uid, which sync takes for a copy of another device's. This re-stamps
  /// those as its own (each is deleted and recorded again, so the capture
  /// triggers log it). Returns how many it moved; a no-op once there are none.
  int claimPlays(String stamp) {
    if (stamp.isEmpty) return 0;
    return _tx(() {
      db.execute("UPDATE play_orphans SET device = '' WHERE device = ?", [
        stamp,
      ]);
      final rows = db.select(
        'SELECT song_id, at, event, seconds, source FROM plays '
        'WHERE device = ?',
        [stamp],
      ).toList();
      if (rows.isEmpty) return 0;
      db.execute('DELETE FROM plays WHERE device = ?', [stamp]);
      for (final r in rows) {
        recordPlay(
          r['song_id'] as int,
          at: (r['at'] as num).toDouble(),
          event: r['event'] as String,
          seconds: (r['seconds'] as num?)?.toDouble(),
          source: r['source'] as String?,
        );
      }
      return rows.length;
    });
  }

  /// Records a play; a repeat of the same (song, time, event) is ignored.
  void recordPlay(
    int songId, {
    required double at,
    required String event,
    double? seconds,
    String? source,
    String? device,
  }) => db.execute(
    'INSERT OR IGNORE INTO plays (song_id, at, event, seconds, source, device) '
    'VALUES (?, ?, ?, ?, ?, ?)',
    [songId, at, event, seconds, source, device ?? ''],
  );

  // ── Summary ──

  Map<String, Object?> summary() {
    int n(String sql) => db.select(sql).first['n'] as int;
    return {
      'songs': n('SELECT COUNT(*) AS n FROM songs'),
      'files': n('SELECT COUNT(*) AS n FROM files'),
      'stale': staleCount(),
      'proposals': n(
        "SELECT COUNT(*) AS n FROM proposals WHERE state = 'open'",
      ),
      'reviews': n(
        "SELECT COUNT(*) AS n FROM match_review WHERE state = 'open'",
      ),
      'locations': locations().length,
    };
  }
}

/// A file's technical facts: what may differ between copies of one song.
class FileFacts {
  const FileFacts({
    this.codec,
    this.bitrate,
    this.sampleRate,
    this.bitDepth,
    this.channels,
    this.size,
    this.mtime,
    this.duration,
    this.fingerprint,
  });

  final String? codec;
  final int? bitrate;
  final int? sampleRate;
  final int? bitDepth;
  final int? channels;
  final int? size;
  final double? mtime;
  final double? duration;
  final String? fingerprint;
}

/// What the catalogue tells its sync engine that triggers can't see.
abstract class SyncHooks {
  /// This device's uid in sync.
  String get deviceUid;

  /// Song [dropUid] is about to be merged into another: its deletion is not a
  /// deletion.
  void mergeStarting(String dropUid);

  /// Song [dropUid] was merged into song [keepUid] (row [keepId]) here.
  void mergeDone({
    required String dropUid,
    required String keepUid,
    required int keepId,
  });

  /// The songs here each file ever heard of belongs to, by the file's
  /// SHA-256: also files of devices that are gone.
  Map<String, Set<int>> songsByHash();

  /// An artist or album row was made ([kind] 'artist' or 'album'): what other
  /// devices know about it belongs on it.
  void entityCreated(String kind, String uid);

  /// An alias was made or undone here.
  void aliasesChanged();

  /// Runs [body] without logging what it writes: what the old link copies
  /// from another device is that device's, and a copy dropped here must not
  /// say the original was.
  T quiet<T>(T Function() body);
}
