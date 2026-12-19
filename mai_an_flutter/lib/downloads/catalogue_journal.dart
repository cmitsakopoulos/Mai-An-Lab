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
      db.execute('''CREATE TABLE IF NOT EXISTS folder_publications (
        job INTEGER NOT NULL REFERENCES requests(id) ON DELETE CASCADE,
        folder TEXT NOT NULL, name TEXT NOT NULL, digest TEXT NOT NULL,
        published_path TEXT, PRIMARY KEY(job, folder, name, digest)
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

  /// A Files provider receives verified, tagged tracks from this stable local
  /// directory. The caller may expose a separate rescue copy in Documents.
  /// It is safe for iOS to purge this cache. Receipts then fail verification.
  Future<Directory> filesStage(int id) =>
      Directory('${partials(id).path}/ready').create(recursive: true);

  static Future<bool> matchesDigest(String path, String expected) async =>
      (await sha256.bind(File(path).openRead()).first).toString() == expected;

  /// The Files coordinator may have committed a numbered copy before the app
  /// died or lost the reply. Record the intent first. On Retry, the caller
  /// supplies a complete coordinated listing of the destination directory
  /// and reads matching files within the current security scope. Any access
  /// failure propagates before another copy can be created.
  Future<String> publishToFiles(
    int id,
    String grant,
    File staged, {
    required Future<Iterable<String>> Function() listDestination,
    required Future<bool> Function(String path, String digest) verify,
    required Future<String> Function() publish,
    required void Function() checkCancelled,
  }) async {
    checkCancelled();
    final name = staged.uri.pathSegments.last;
    final digest = (await sha256.bind(staged.openRead()).first).toString();
    final key = [id, grant, name, digest];
    const where = 'job=? AND folder=? AND name=? AND digest=?';
    final rows = _db.select(
      'SELECT published_path FROM folder_publications WHERE $where',
      key,
    );
    void saved(String path) => _db.execute(
      'UPDATE folder_publications SET published_path=? WHERE $where',
      [path, ...key],
    );
    if (rows.isEmpty) {
      _db.execute(
        'INSERT INTO folder_publications(job,folder,name,digest) VALUES(?,?,?,?)',
        key,
      );
    } else {
      final paths = (await listDestination()).toSet();
      final previous = rows.first['published_path'] as String?;
      final dot = name.lastIndexOf('.');
      final stem = dot > 0 ? name.substring(0, dot) : name;
      final ext = dot > 0 ? name.substring(dot) : '';
      final numbered = RegExp(
        '^${RegExp.escape(stem)} \\([0-9]+\\)${RegExp.escape(ext)}\$',
      );
      // Prefer the exact prior return path, then the original and collision
      // names used by ScopedFolder.publish. Never trust a name alone.
      final candidates = [
        if (previous != null && paths.remove(previous)) previous,
        for (final path in paths)
          if (path.split('/').last == name ||
              numbered.hasMatch(path.split('/').last))
            path,
      ];
      for (final path in candidates) {
        checkCancelled();
        if (await verify(path, digest)) {
          saved(path);
          return path;
        }
      }
    }
    checkCancelled();
    final path = await publish();
    saved(path);
    return path;
  }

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
