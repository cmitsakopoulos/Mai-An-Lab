import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';

typedef CatalogueReceipt = ({CatalogueJournal store, int id});

/// Stores user requests and receipts for published tracks. The provider is
/// asked for fresh metadata and stream permission on every retry. Cookies,
/// stream URLs, artwork links and partially decoded bytes never enter this DB.
class CatalogueJournal {
  CatalogueJournal(String dataDir, {String? cacheDir})
    : _file = '$dataDir/catalogue_jobs.db',
      _parts = '${cacheDir ?? dataDir}/catalogue_parts';

  final String _file;
  String get databasePath => _file;
  final String _parts;
  Database? _opened;

  Database get _db {
    if (_opened case final db?) return db;
    final db = sqlite3.open(_file);
    try {
      db.execute('PRAGMA foreign_keys=ON');
      db.execute('''CREATE TABLE IF NOT EXISTS requests (
        id INTEGER PRIMARY KEY AUTOINCREMENT, source TEXT NOT NULL, media TEXT NOT NULL,
        item TEXT NOT NULL, tier TEXT NOT NULL, title TEXT NOT NULL, artist TEXT NOT NULL,
        cancelled INTEGER NOT NULL DEFAULT 0
      )''');
      db.execute('''CREATE TABLE IF NOT EXISTS receipts (
        job INTEGER NOT NULL REFERENCES requests(id) ON DELETE CASCADE,
        track TEXT NOT NULL, path TEXT NOT NULL, size INTEGER NOT NULL,
        modified INTEGER NOT NULL, digest TEXT NOT NULL, PRIMARY KEY(job, track, path)
      )''');
      return _opened = db;
    } catch (_) {
      db.close();
      rethrow;
    }
  }

  List<Row> get interrupted {
    for (final row in _db.select('SELECT id FROM requests WHERE cancelled=1')) {
      forget(row['id'] as int);
    }
    return _db.select('SELECT * FROM requests ORDER BY id');
  }

  void cancel(int id) =>
      _db.execute('UPDATE requests SET cancelled=1 WHERE id=?', [id]);

  bool hasPublished(int id) =>
      _db.select('SELECT 1 FROM receipts WHERE job=? LIMIT 1', [id]).isNotEmpty;

  int add(
    String source,
    String media,
    String item,
    String tier,
    String title,
    String artist,
  ) {
    final db = _db;
    db.execute(
      'INSERT INTO requests(source,media,item,tier,title,artist) VALUES(?,?,?,?,?,?)',
      [source, media, item, tier, title, artist],
    );
    return db.lastInsertRowId;
  }

  Directory partials(int id) => Directory('$_parts/$id');

  void forget(int id) {
    final dir = partials(id);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    _db.execute('DELETE FROM requests WHERE id=?', [id]);
  }

  Future<bool> published(int job, String track, File destination) async {
    final rows = _db.select(
      'SELECT size,modified,digest FROM receipts WHERE job=? AND track=? AND path=?',
      [job, track, destination.path],
    );
    if (rows.isEmpty) return false;
    final stat = destination.statSync();
    return stat.type == FileSystemEntityType.file &&
        stat.size == rows.first['size'] &&
        stat.modified.microsecondsSinceEpoch == rows.first['modified'] &&
        !FileSystemEntity.isLinkSync(destination.path) &&
        (await sha256.bind(destination.openRead()).first).toString() ==
            rows.first['digest'];
  }

  void record(int job, String track, File destination, String digest) {
    final stat = destination.statSync();
    if (stat.type != FileSystemEntityType.file || stat.size <= 0) {
      throw FileSystemException(
        'Published track unavailable',
        destination.path,
      );
    }
    _db.execute('INSERT OR REPLACE INTO receipts VALUES(?,?,?,?,?,?)', [
      job,
      track,
      destination.path,
      stat.size,
      stat.modified.microsecondsSinceEpoch,
      digest,
    ]);
  }

  void close() {
    _opened?.close();
    _opened = null;
  }
}
