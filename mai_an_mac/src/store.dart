import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

/// The Mac's one database, `companion.db` (step 6a): settings, the copy of
/// the phone's library, health, transfer and update history, the reports
/// index and the feature cache. Files stay files: APKs, cover art, report
/// attachments, `outbox/`, `cache/`.
///
/// The schema is the Mac's own and never mirrors the phone's; the wire
/// format (JSON rows) is the contract between them. SQLite is macOS's own
/// (`hooks: user_defines: sqlite3: source: system` in pubspec.yaml), so the
/// app bundles no library.
///
/// The JSON files earlier versions kept are imported by their owners the
/// first time they open the store ([importLegacy]), then renamed to
/// `*.imported`.
class Store {
  Store._(this.db, this.path);

  final Database db;
  final String path;

  /// `PRAGMA user_version` after [_migrations].
  static int get version => _migrations.length;

  /// Snapshots taken before a migration, newest kept.
  static const keepSnapshots = 5;

  /// Open (or create) the database at [path] and bring its schema up to
  /// date. An existing database is first copied into [snapshots] (with
  /// `VACUUM INTO`), so a bad migration can be undone by hand.
  static Store open(String path, {Directory? snapshots}) {
    final db = sqlite3.open(path);
    try {
      db.execute('PRAGMA journal_mode = WAL');
      db.execute('PRAGMA synchronous = NORMAL');
      db.execute('PRAGMA busy_timeout = 5000');
      db.execute('PRAGMA foreign_keys = ON');
      final s = Store._(db, path);
      s._migrate(snapshots);
      _restrictFile(path);
      return s;
    } catch (_) {
      db.close();
      rethrow;
    }
  }

  static void _restrictFile(String path) {
    if (Platform.isWindows) return;
    try {
      for (final p in [path, '$path-wal', '$path-shm']) {
        if (File(p).existsSync()) Process.runSync('chmod', ['600', p]);
      }
    } catch (_) {}
  }

  void close() => db.close();

  void _migrate(Directory? snapshots) {
    final from = db.userVersion;
    if (from >= version) return;
    if (from > 0 && snapshots != null) {
      snapshotTo(snapshots, 'before_v${from + 1}');
    }
    tx(() {
      for (var v = from; v < version; v++) {
        _migrations[v](db);
      }
      db.userVersion = version;
    });
  }

  /// A consistent copy of the whole database in [dir], named with [label]
  /// and the time. Only the newest [keepSnapshots] stay.
  File snapshotTo(Directory dir, String label) {
    dir.createSync(recursive: true);
    final t = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final ts =
        '${t.year}${two(t.month)}${two(t.day)}_${two(t.hour)}${two(t.minute)}${two(t.second)}';
    final f = File('${dir.path}/companion_${label}_$ts.db');
    if (f.existsSync()) f.deleteSync();
    db.execute('VACUUM INTO ?', [f.path]);
    _restrictFile(f.path);
    final old =
        dir
            .listSync()
            .whereType<File>()
            .where((x) => x.path.endsWith('.db'))
            .toList()
          ..sort((a, b) => b.path.compareTo(a.path));
    for (final x in old.skip(keepSnapshots)) {
      try {
        x.deleteSync();
      } catch (_) {}
    }
    return f;
  }

  /// Run [body] in one transaction. A nested call is a savepoint: if it
  /// throws, only its own writes are undone.
  T tx<T>(T Function() body) {
    final outer = db.autocommit;
    final sp = 'sp${_depth++}';
    db.execute(outer ? 'BEGIN IMMEDIATE' : 'SAVEPOINT $sp');
    try {
      final r = body();
      db.execute(outer ? 'COMMIT' : 'RELEASE $sp');
      return r;
    } catch (_) {
      if (outer) {
        if (!db.autocommit) db.execute('ROLLBACK');
      } else {
        db.execute('ROLLBACK TO $sp');
        db.execute('RELEASE $sp');
      }
      rethrow;
    } finally {
      _depth--;
    }
  }

  int _depth = 0;

  // ── small values ──────────────────────────────────────────────────────────

  /// Every row of a key → JSON table (`settings`, `meta`).
  Map<String, Object?> values(String table) {
    _check(table, _kvTables);
    return {
      for (final r in db.select('SELECT key, value FROM $table'))
        r['key'] as String: _decode(r['value'] as String),
    };
  }

  Object? value(String table, String key) {
    _check(table, _kvTables);
    final r = db.select('SELECT value FROM $table WHERE key = ?', [key]);
    return r.isEmpty ? null : _decode(r.first['value'] as String);
  }

  /// Set [key] in [table]; null removes it.
  void setValue(String table, String key, Object? value) {
    _check(table, _kvTables);
    if (value == null) {
      db.execute('DELETE FROM $table WHERE key = ?', [key]);
    } else {
      db.execute(
        'INSERT INTO $table (key, value) VALUES (?, ?) '
        'ON CONFLICT (key) DO UPDATE SET value = excluded.value',
        [key, jsonEncode(value)],
      );
    }
  }

  // ── short ordered lists of JSON rows ─────────────────────────────────────

  /// The rows of a list table, in the order they were saved.
  List<Map<String, Object?>> list(String table) {
    _check(table, _listTables);
    return [
      for (final r in db.select('SELECT body FROM $table ORDER BY seq'))
        if (_decode(r['body'] as String) case final Map<String, Object?> m) m,
    ];
  }

  /// Replace a list table's rows with [rows] (these lists hold a few hundred
  /// rows at most, so a rewrite is simplest and always consistent).
  void saveList(String table, Iterable<Map<String, Object?>> rows) {
    _check(table, _listTables);
    tx(() {
      db.execute('DELETE FROM $table');
      final st = db.prepare('INSERT INTO $table (seq, body) VALUES (?, ?)');
      try {
        var i = 0;
        for (final r in rows) {
          st.execute([i++, jsonEncode(r)]);
        }
      } finally {
        st.close();
      }
    });
  }

  // ── the JSON files earlier versions kept ──────────────────────────────────

  /// If [legacy] exists, hand its text to [apply] inside a transaction, then
  /// rename it to `*.imported`. [apply] must replace (not add to) what it
  /// writes, so a crash between the commit and the rename only means the
  /// same import runs again. Text that isn't valid JSON is imported as
  /// nothing, as the old loaders treated it.
  void importLegacy(File legacy, void Function(String text) apply) {
    if (!legacy.existsSync()) return;
    String text;
    try {
      text = legacy.readAsStringSync();
    } catch (_) {
      return;
    }
    try {
      tx(() => apply(text));
    } on FormatException {
      // Corrupt: nothing to keep, as before. Its writes were undone.
    } on TypeError {
      // Valid JSON of the wrong shape: the same.
    }
    try {
      legacy.renameSync('${legacy.path}.imported');
    } catch (_) {}
  }

  static Object? _decode(String s) {
    try {
      return jsonDecode(s);
    } catch (_) {
      return null;
    }
  }

  static const _kvTables = {'settings', 'meta'};
  static const _listTables = {
    'transfers',
    'received',
    'sent',
    'sessions',
    'update_history',
    'library_ops',
  };

  static void _check(String table, Set<String> allowed) {
    if (!allowed.contains(table)) throw ArgumentError.value(table, 'table');
  }
}

/// Each entry takes the schema from version i to i + 1. Never edit one that
/// has shipped: add another.
final List<void Function(Database)> _migrations = [_v1, _v2, _v3, _v4, _v5];

void _v1(Database db) {
  db.execute('''
    CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);

    CREATE TABLE transfers (seq INTEGER PRIMARY KEY, body TEXT NOT NULL);
    CREATE TABLE received (seq INTEGER PRIMARY KEY, body TEXT NOT NULL);
    CREATE TABLE sent (seq INTEGER PRIMARY KEY, body TEXT NOT NULL);
    CREATE TABLE sessions (seq INTEGER PRIMARY KEY, body TEXT NOT NULL);
    CREATE TABLE update_history (seq INTEGER PRIMARY KEY, body TEXT NOT NULL);
    CREATE TABLE library_ops (seq INTEGER PRIMARY KEY, body TEXT NOT NULL);

    CREATE TABLE health_samples (
      t INTEGER PRIMARY KEY,
      battery, free, total, tracks, bytes, analysed, seconds
    );

    CREATE TABLE features (
      path TEXT PRIMARY KEY,
      version INTEGER,
      body TEXT NOT NULL
    );

    CREATE TABLE reports (
      id TEXT PRIMARY KEY,
      at INTEGER NOT NULL,
      summary TEXT NOT NULL
    );
    CREATE INDEX reports_at ON reports (at);

    -- The phone's catalogue, in the wire format's fields.
    CREATE TABLE tracks (
      path TEXT PRIMARY KEY,
      title TEXT NOT NULL DEFAULT '',
      artist TEXT NOT NULL DEFAULT '',
      album TEXT NOT NULL DEFAULT '',
      seconds INTEGER NOT NULL DEFAULT 0,
      format TEXT NOT NULL DEFAULT ''
    );
    -- Trigrams: any substring of three or more characters matches, as the
    -- old in-memory search did.
    CREATE VIRTUAL TABLE tracks_fts USING fts5 (
      title, artist, album, path,
      content = 'tracks', content_rowid = 'rowid', tokenize = 'trigram'
    );
    CREATE TRIGGER tracks_ai AFTER INSERT ON tracks BEGIN
      INSERT INTO tracks_fts (rowid, title, artist, album, path)
      VALUES (new.rowid, new.title, new.artist, new.album, new.path);
    END;
    CREATE TRIGGER tracks_ad AFTER DELETE ON tracks BEGIN
      INSERT INTO tracks_fts (tracks_fts, rowid, title, artist, album, path)
      VALUES ('delete', old.rowid, old.title, old.artist, old.album, old.path);
    END;
    CREATE TRIGGER tracks_au AFTER UPDATE ON tracks BEGIN
      INSERT INTO tracks_fts (tracks_fts, rowid, title, artist, album, path)
      VALUES ('delete', old.rowid, old.title, old.artist, old.album, old.path);
      INSERT INTO tracks_fts (rowid, title, artist, album, path)
      VALUES (new.rowid, new.title, new.artist, new.album, new.path);
    END;

    CREATE TABLE playlists (
      id INTEGER PRIMARY KEY,
      pos INTEGER NOT NULL,
      name TEXT NOT NULL,
      color TEXT,
      created INTEGER
    );
    CREATE TABLE playlist_tracks (
      playlist INTEGER NOT NULL REFERENCES playlists (id) ON DELETE CASCADE,
      pos INTEGER NOT NULL,
      path TEXT NOT NULL,
      PRIMARY KEY (playlist, pos)
    ) WITHOUT ROWID;
  ''');
}

/// Step 6c: the phone's play history, copied row by row. `id` is the
/// phone's `playback_history` rowid; the natural key keeps a row that
/// comes back under another id (after a resync) from counting twice.
void _v2(Database db) {
  db.execute('''
    CREATE TABLE plays (
      id INTEGER PRIMARY KEY,
      path TEXT NOT NULL,
      at REAL NOT NULL,
      event TEXT NOT NULL,
      seconds REAL,
      UNIQUE (path, at, event)
    );
    CREATE INDEX plays_at ON plays (at);
  ''');
}

/// Smart playlists: the phone's rule (JSON) and how many of a playlist's
/// rows have left its library. The copy is dropped so the phone resends it
/// with both (the phone is the source of truth).
void _v3(Database db) {
  db.execute('''
    ALTER TABLE playlists ADD COLUMN smart TEXT;
    ALTER TABLE playlists ADD COLUMN missing INTEGER NOT NULL DEFAULT 0;
    DELETE FROM meta WHERE key = 'library';
  ''');
}

/// Pack 2: enrich the mirrored catalogue with genre, year, added_date, and
/// bitrate. Drop the cached library rev so the phone resends enriched rows.
void _v4(Database db) {
  db.execute('''
    ALTER TABLE tracks ADD COLUMN genre TEXT NOT NULL DEFAULT '';
    ALTER TABLE tracks ADD COLUMN year TEXT NOT NULL DEFAULT '';
    ALTER TABLE tracks ADD COLUMN added_date INTEGER NOT NULL DEFAULT 0;
    ALTER TABLE tracks ADD COLUMN bitrate INTEGER NOT NULL DEFAULT 0;
    DELETE FROM meta WHERE key = 'library';
  ''');
}

/// 5.3: the files Mai An itself put on a drive, by the folder's id in the
/// catalogue and the path there (only those are ever replaced or removed by
/// a drive's rule), and the one-time copies under way.
void _v5(Database db) {
  db.execute('''
    CREATE TABLE drive_copies (
      loc TEXT NOT NULL,
      path TEXT NOT NULL,
      fmt TEXT NOT NULL,
      once INTEGER NOT NULL DEFAULT 0,
      at INTEGER NOT NULL,
      PRIMARY KEY (loc, path)
    ) WITHOUT ROWID;
    CREATE TABLE copy_jobs (
      id INTEGER PRIMARY KEY,
      to_drive TEXT NOT NULL,
      title TEXT NOT NULL,
      fmt TEXT NOT NULL,
      songs TEXT NOT NULL,
      at INTEGER NOT NULL
    );
  ''');
}
