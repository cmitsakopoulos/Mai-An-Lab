import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:mai_an_core/catalogue.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'hasher.dart';
import 'folder_away.dart';
import 'home.dart';
import 'os/os.dart';

/// The Mac's own music: folders and drives in the catalogue (Library 4.0
/// step 2.6), beside the phone's songs the link mirrors in.
///
/// Each folder is a location; its files are scanned with the core tag
/// reader in a background isolate, fingerprinted when `fpcalc` (Homebrew
/// `chromaprint`) is installed, and matched to songs, the phone's
/// included: a FLAC here and the phone's AAC become one song. Unsure
/// matches wait in [reviews].
class MacLocations {
  MacLocations(this._home, {this.onChange, String? fpcalc, bool findFp = true})
    : fpcalc = fpcalc ?? (findFp ? findFpcalc() : null);

  final MaiAnHome _home;
  Catalogue get _cat => _home.catalogue;

  /// Something changed (a scan moved on or ended, a review or proposal
  /// was settled).
  final void Function()? onChange;

  /// Goes up with every change, so the page knows when to fetch again.
  int rev = 0;

  void _bump() {
    rev++;
    onChange?.call();
  }

  /// The catalogue changed elsewhere (a tool's edit or suggestion): the
  /// page fetches again, and files follow where tags are written.
  void changed() {
    _bump();
    projectSoon(after: const Duration(seconds: 1));
  }

  /// Whether any scan is running.
  bool get busy => scans.values.any((s) => s['state'] == 'scanning');

  /// The fingerprint tool, or null when it isn't installed.
  final String? fpcalc;

  /// Scans running or finished this session, by location id: `{state:
  /// scanning|done|failed|cancelled, done, total, result?, error?}`.
  final scans = <int, Map<String, Object?>>{};
  final _cancel = <int, File>{};

  /// Files this Mac asked for and has just received, by location id: the
  /// next scan of the location joins each to its song with no matching
  /// (relative path → song uid). See [fileLanded].
  final _hints = <int, Map<String, String>>{};
  final _again = <int>{};
  final _later = <int, Timer>{};

  String get _dbPath => '${_home.root.path}/catalogue.db';

  /// Every location with its counts; the Mac's own ones say whether their
  /// folder is there now, whether their files take the songs' tags, and
  /// how many are waiting for that.
  Map<String, Object?> list({String? downloads}) {
    final db = _cat.db;
    final counts = {
      for (final r in db.select(
        'SELECT location_id AS id, COUNT(*) AS files, '
        'COUNT(DISTINCT song_id) AS songs FROM files GROUP BY location_id',
      ))
        r['id'] as int: r,
    };
    final stale = {
      for (final r in db.select(
        'SELECT f.location_id AS id, COUNT(*) AS n FROM files f '
        'JOIN songs s ON s.id = f.song_id '
        'WHERE ${Catalogue.staleWhere} GROUP BY f.location_id',
      ))
        r['id'] as int: r['n'] as int,
    };
    final names = {
      for (final r in db.select(
        'SELECT l.id, ${Catalogue.locationName} AS name FROM locations l',
      ))
        r['id'] as int: r['name'],
    };
    return {
      'fingerprints': fpcalc != null,
      'reviews':
          db
                  .select(
                    "SELECT COUNT(*) AS n FROM match_review WHERE state = 'open'",
                  )
                  .first['n']
              as int,
      'proposals':
          db
                  .select(
                    "SELECT COUNT(*) AS n FROM proposals WHERE state = 'open'",
                  )
                  .first['n']
              as int,
      'locations': [
        for (final l in _cat.locations())
          // Another computer's folder is mirrored here with no root: it is
          // that computer's to scan or take out, not this one's.
          if (l['kind'] == 'phone' || l['root'] != null)
            {
              'id': l['id'],
              'kind': l['kind'],
              'name': names[l['id']] ?? l['name'],
              'root': l['root'],
              'master': l['is_master'] == 1,
              'downloads': l['kind'] != 'phone' && l['root'] == downloads,
              'online': l['kind'] == 'phone'
                  ? l['online'] == 1
                  : l['root'] != null && !away(l['id'] as int),
              'files': counts[l['id']]?['files'] ?? 0,
              'songs': counts[l['id']]?['songs'] ?? 0,
              'write_tags': l['write_tags'] == 1,
              'stale': stale[l['id']] ?? 0,
              'last_seen': l['last_seen'],
              'scan': ?scans[l['id']],
            },
      ],
    };
  }

  static String _mountKey(int id) => 'mount_$id';

  /// Whether the drive with location [id]'s folder is away: its files stay
  /// listed, and nothing is written or deleted there.
  bool away(int id) => folderAway(_cat.db, id, mount: _mountOf(id));

  /// Where the disk with location [id]'s folder was mounted when last seen.
  String? mountedAt(int id) => _mountOf(id);

  /// Whether a drive with music of this computer is away.
  bool get anyAway => [
    for (final l in _cat.locations())
      if (l['kind'] != 'phone' && l['root'] != null) l['id'] as int,
  ].any(away);

  /// Whether nothing may be saved or deleted in the folder [path] now: the
  /// drive with the library's folder that holds it is away.
  bool awayAt(String path) {
    final at = placeOf('$path/.');
    return at != null &&
        folderAway(_cat.db, at.id, mount: _mountOf(at.id), writing: true);
  }

  /// Whether a folder of this computer that is here now is on another disk
  /// than [path].
  bool onOtherDisk(String path) {
    final own = HostOs.current.mountOf(path);
    if (own == null) return false;
    for (final l in _cat.locations()) {
      final root = l['root'] as String?;
      if (root == null || l['kind'] == 'phone' || away(l['id'] as int)) {
        continue;
      }
      final m = HostOs.current.mountOf(root);
      if (m != null && m != own) return true;
    }
    return false;
  }

  /// Remembers where each folder that is here is mounted, to know later
  /// that its drive has gone.
  void sawMounts() {
    for (final l in _cat.locations()) {
      final id = l['id'] as int, root = l['root'] as String?;
      if (root == null || l['kind'] == 'phone' || away(id)) continue;
      _sawMount(id, root);
    }
  }

  /// Scans every folder that is here, one after another.
  Future<void> scanAll() async {
    for (final l in _cat.locations()) {
      final id = l['id'] as int;
      if (l['root'] == null || l['kind'] == 'phone' || away(id)) continue;
      await scan(id);
    }
  }

  String? _mountOf(int id) =>
      _home.store.value('meta', _mountKey(id)) as String?;

  /// Remembers where the drive of location [id], which is here, is mounted.
  void _sawMount(int id, String root) {
    final m = HostOs.current.mountOf(root);
    if (m != _mountOf(id)) _home.store.setValue('meta', _mountKey(id), m);
  }

  /// Adds the folder at [path] (a drive when it is where drives mount: `/Volumes`, `/media`, …) and
  /// starts scanning it. Throws [ArgumentError] when it isn't a folder or
  /// overlaps one already added.
  ///
  /// Its files take the songs' tags only with [writeTags]: someone's music
  /// folder is never rewritten without them saying so (**[added
  /// overnight]**, 2.7).
  ///
  /// With [scanNow] false the caller scans it when it's ready ([scanSoon]).
  int add(String path, {bool writeTags = false, bool scanNow = true}) {
    // Normalised (no `.`, `..` or trailing slash), so the overlap checks
    // below compare like with like.
    final root = p.normalize(p.absolute(path));
    if (!Directory(root).existsSync()) {
      throw ArgumentError('There is no folder at $root');
    }
    for (final l in _cat.locations()) {
      final r = l['root'] as String?;
      if (r == null || l['kind'] == 'phone') continue;
      if (isInside(r, root, orSame: true)) {
        throw ArgumentError('That folder is already in "${l['name']}"');
      }
      if (isInside(root, r)) {
        throw ArgumentError(
          'That folder holds "${l['name']}", already added: remove it first',
        );
      }
    }
    final drive = HostOs.current.isDrivePath(root);
    final id = _cat.ensureLocation(
      uid: _cat.newUid(),
      kind: drive ? 'drive' : 'folder',
      name: root.split('/').lastWhere((s) => s.isNotEmpty, orElse: () => root),
      root: root,
      volume: drive ? volumeUuid(root) : null,
      writeTags: writeTags,
    );
    _sawMount(id, root);
    if (scanNow) unawaited(scan(id));
    return id;
  }

  /// Songs from the phone are saved in location [id]'s folder from now on
  /// ("Downloads go here"). Returns the folder.
  String downloadsTo(int id) {
    final l = _location(id);
    final root = l['root'] as String?;
    if (l['kind'] == 'phone' || root == null) {
      throw ArgumentError('Pick a folder of this computer');
    }
    return root;
  }

  /// Whether location [id]'s files take their songs' tags. Turning it on
  /// rewrites the stale ones now (a scan, then the rewrite).
  void setWriteTags(int id, bool on) {
    final l = _location(id);
    if (l['kind'] == 'phone') {
      throw ArgumentError('The phone writes its own files');
    }
    _cat.setWriteTags(id, on);
    _bump();
    if (on) unawaited(scan(id));
  }

  Timer? _soon;

  /// The server is stopping: no scan or rewrite is started after this.
  void stop() {
    _soon?.cancel();
    for (final t in _later.values) {
      t.cancel();
    }
    _later.clear();
  }

  /// How many folders and drives of this computer the library holds.
  int get ownCount => _cat
      .locations()
      .where((l) => l['kind'] != 'phone' && l['root'] != null)
      .length;

  /// Where a download lands when the person hasn't chosen (4.5): the first
  /// folder of this Mac (not a drive, which may be unplugged), or null when
  /// there is none.
  String? firstFolderRoot() {
    for (final l in _cat.locations()) {
      final r = l['root'] as String?;
      if (l['kind'] == 'folder' && r != null) return r;
    }
    return null;
  }

  /// The folder of this Mac that holds [path], and the path inside it; null
  /// when no folder of the library does.
  ({int id, String rel})? placeOf(String path) {
    for (final l in _cat.locations()) {
      final r = l['root'] as String?;
      if (r == null || l['kind'] == 'phone') continue;
      if (isInside(r, path, orSame: true)) {
        return (
          id: l['id'] as int,
          rel: p.relative(p.normalize(path), from: p.normalize(r)),
        );
      }
    }
    return null;
  }

  /// Makes [dir] part of the library when no folder of it already holds it,
  /// so what lands there is scanned. A new one isn't scanned yet: the file
  /// about to land there says which song it is first ([fileLanded]).
  void ensureFolder(String dir) {
    if (placeOf('$dir/.') != null) return;
    try {
      add(dir, scanNow: false);
    } on ArgumentError {
      // Overlaps another folder or is not there: nothing to add.
    }
  }

  /// A file landed at [path] (sent by the phone): its folder is scanned in a
  /// moment (a batch of files makes one scan). With [songUid], this Mac
  /// asked for that song: the scan attaches the file to it, whatever its
  /// tags say. Outside the library's folders nothing is done.
  void fileLanded(String path, {String? songUid}) {
    final at = placeOf(path);
    if (at == null) return;
    if (songUid != null) (_hints[at.id] ??= {})[at.rel] = songUid;
    scanSoon(at.id);
  }

  /// Files were put in a folder and in the catalogue at once: no scan is
  /// needed, only the page told.
  void landed() => _bump();

  /// This Mac's own files of song [songId], with where each is on disk:
  /// the ones in its folders and drives (the phone's and other devices' are
  /// theirs to delete).
  List<({int fileId, String path, String where})> filesOf(int songId) => [
    for (final r in _cat.db.select(
      'SELECT f.id, f.path, l.root, l.name FROM files f '
      'JOIN locations l ON l.id = f.location_id '
      "WHERE f.song_id = ? AND l.kind <> 'phone' AND l.root IS NOT NULL",
      [songId],
    ))
      (
        fileId: r['id'] as int,
        path:
            '${(r['root'] as String).replaceFirst(RegExp(r'/$'), '')}'
            '/${r['path']}',
        where: r['name'] as String,
      ),
  ];

  /// 5.3 H3: this Mac's kept files [fileIds], which a better copy of their
  /// song now here replaces, are deleted from disk and their rows dropped:
  /// each one [may] lets go, given its facts. How many went.
  int dropReplaced(
    Iterable<int> fileIds,
    bool Function(Map<String, Object?> facts) may,
  ) {
    var n = 0;
    for (final id in fileIds) {
      final r = _cat.db.select(
        'SELECT f.path, f.codec, f.bitrate, f.sample_rate, f.bit_depth, '
        'l.root FROM files f JOIN locations l ON l.id = f.location_id '
        "WHERE f.id = ? AND l.kind <> 'phone' AND l.root IS NOT NULL",
        [id],
      );
      if (r.isEmpty || !may(r.first)) continue;
      final path =
          '${(r.first['root'] as String).replaceFirst(RegExp(r'/$'), '')}'
          '/${r.first['path']}';
      if (_delete(path) != null) continue;
      _cat.removeFile(id);
      n++;
    }
    if (n > 0) _bump();
    return n;
  }

  /// Remove from this Mac (4.5): the files this Mac holds of [songIds] are
  /// deleted from disk and their rows dropped; the songs stay in the
  /// library. A file that can't be deleted (a drive that isn't plugged in,
  /// no permission) stays, and is said in `failed`.
  ({int files, List<String> failed}) removeFiles(Iterable<int> songIds) {
    var n = 0;
    final failed = <String>[];
    for (final id in songIds) {
      for (final f in filesOf(id)) {
        final why = _delete(f.path);
        if (why != null) {
          failed.add('${f.path.split('/').last}: $why');
          continue;
        }
        _cat.removeFile(f.fileId);
        n++;
      }
    }
    _bump();
    return (files: n, failed: failed);
  }

  /// Remove from this computer under the last-copy rule (5.0 D.4): a file
  /// here goes only when another device holds the same bytes (the same
  /// hash). A file with no hash, or one whose size on disk is no longer
  /// the scanned one, is hashed first. [device] is this computer's
  /// catalogue id; [known] adds hashes learnt just now, per song, by
  /// device id (the phone's, asked over the link). With [dryRun] nothing
  /// is deleted: what would go and what would stay is said.
  ///
  /// `kept` names each song with a file that stays, and why (the first
  /// such file's [CopiesElsewhere]); `files` counts the files deleted (or
  /// that would be).
  Future<({int files, List<String> failed, Map<int, CopiesElsewhere> kept})>
  removeHere(
    Iterable<int> songIds, {
    required String device,
    Map<int, Map<String, Set<String>>> known = const {},
    bool dryRun = false,
    bool Function(int fileId)? made,
  }) async {
    var n = 0;
    final failed = <String>[];
    final kept = <int, CopiesElsewhere>{};
    for (final id in songIds) {
      for (final f in filesOf(id)) {
        final sha = await hashFor(f.fileId, f.path);
        final c = copiesElsewhere(
          _cat,
          id,
          sha,
          device: device,
          known: known[id] ?? const {},
          made: made?.call(f.fileId) ?? false,
        );
        if (!c.safe) {
          kept.putIfAbsent(id, () => c);
          continue;
        }
        if (dryRun) {
          n++;
          continue;
        }
        final why = _delete(f.path);
        if (why != null) {
          failed.add('${f.path.split('/').last}: $why');
          continue;
        }
        _cat.removeFile(f.fileId);
        n++;
      }
    }
    if (!dryRun) _bump();
    return (files: n, failed: failed, kept: kept);
  }

  /// Free up space (5.0 D.5): this computer's files go in [freeUpOrder]
  /// (the song played longest ago first; songs in [keep] passed over),
  /// each under the last-copy rule, until [bytes] are freed. [learn] gives
  /// hashes learnt just now for a batch of songs (the phone's, asked over
  /// the link). `bytes` is what was freed; `kept` counts the files passed
  /// over because no other device is known to hold the same bytes.
  ///
  /// For one drive (5.3): [at] are its folders, [drives] those of the other
  /// drives connected now, and [made] says which files are smaller copies
  /// Mai An made. [only] are the files a person was shown.
  Future<({int bytes, int files, int kept, List<String> failed})> freeUp(
    int bytes, {
    required String device,
    Set<String> keep = const {},
    Future<Map<int, Map<String, Set<String>>>> Function(Set<int> songs)? learn,
    Set<int>? at,
    Set<int> drives = const {},
    bool Function(int fileId)? made,
    Set<int>? only,
  }) async {
    var freed = 0, n = 0, kept = 0;
    final failed = <String>[];
    final order = [
      for (final f in freeUpOrder(
        _cat,
        device: device,
        keep: keep,
        limit: 100000,
        at: at,
        drives: drives,
      ))
        if (only == null || only.contains(f.fileId)) f,
    ];
    for (var i = 0; i < order.length && freed < bytes; i += 50) {
      final batch = order.sublist(i, (i + 50).clamp(0, order.length));
      final known = learn == null
          ? const <int, Map<String, Set<String>>>{}
          : await learn({for (final f in batch) f.songId});
      for (final f in batch) {
        if (freed >= bytes) break;
        // Kept relative to its folder: where it is on disk now.
        final path = [
          for (final h in filesOf(f.songId))
            if (h.fileId == f.fileId) h.path,
        ].firstOrNull;
        if (path == null) continue;
        final sha = await hashFor(f.fileId, path);
        final c = copiesElsewhere(
          _cat,
          f.songId,
          sha,
          device: device,
          known: known[f.songId] ?? const {},
          drives: drives,
          made: made?.call(f.fileId) ?? false,
        );
        if (!c.safe) {
          kept++;
          continue;
        }
        final size = _sizeOf(path) ?? f.size;
        final why = _delete(path);
        if (why != null) {
          failed.add('${p.basename(path)}: $why');
          continue;
        }
        _cat.removeFile(f.fileId);
        freed += size;
        n++;
      }
    }
    if (n > 0) _bump();
    return (bytes: freed, files: n, kept: kept, failed: failed);
  }

  static int? _sizeOf(String path) {
    try {
      return File(path).lengthSync();
    } on FileSystemException {
      return null;
    }
  }

  /// The hash of this computer's file [fileId] at [path]: the one kept
  /// when the size on disk is still the scanned one, else worked out now
  /// (and kept, so it syncs). Null when the file can't be read.
  Future<String?> hashFor(int fileId, String path) async {
    final r = _cat.db.select('SELECT sha256, size FROM files WHERE id = ?', [
      fileId,
    ]);
    if (r.isEmpty) return null;
    final st = File(path).statSync();
    if (st.type != FileSystemEntityType.file) return null;
    final had = r.first['sha256'] as String?;
    if (had != null && r.first['size'] == st.size) return had;
    final sha = await Isolate.run(() => hashFile(File(path)));
    if (sha != null) _cat.setFileHash(fileId, sha);
    return sha;
  }

  /// Delete from library (4.5): the files this Mac holds of [songIds] are
  /// deleted from disk, then each song goes on every device (a song with a
  /// file that couldn't be deleted stays). Other devices' files are never
  /// touched on disk; each device passes over its own from then on.
  ({int songs, int files, List<String> failed}) deleteSongs(
    Iterable<int> songIds,
  ) {
    var songs = 0, files = 0;
    final failed = <String>[];
    for (final id in songIds) {
      final r = removeFiles([id]);
      files += r.files;
      failed.addAll(r.failed);
      if (r.failed.isNotEmpty) continue;
      _cat.removeSong(id, forget: true);
      songs++;
    }
    _bump();
    return (songs: songs, files: files, failed: failed);
  }

  /// [_deleteFile], unless the drive is away: then the file is on it.
  String? _delete(String path) => awayAt(File(path).parent.path)
      ? 'its drive is not connected'
      : _deleteFile(path);

  /// Deletes the file at [path]; null when it's gone (or was), else why not.
  static String? _deleteFile(String path) {
    try {
      final f = File(path);
      if (f.existsSync()) {
        deleteRetrying(f);
      } else if (!Directory(f.parent.path).existsSync()) {
        // A folder that isn't there (a drive not plugged in) says nothing
        // about the file: leave the row.
        return 'its folder is not there';
      }
      return null;
    } on FileSystemException catch (e) {
      return e.osError?.message ?? e.message;
    }
  }

  /// Scans location [id] in a moment; one running already runs once more
  /// when it ends.
  void scanSoon(int id, {Duration after = const Duration(seconds: 1)}) {
    _later[id]?.cancel();
    _later[id] = Timer(after, () {
      _later.remove(id);
      if (scanning(id)) {
        _again.add(id);
      } else {
        unawaited(scan(id));
      }
    });
  }

  /// Songs changed (the phone edited some): in a few seconds, each Mac
  /// location that takes tags and has stale files is rescanned and
  /// rewritten. Bursts of changes make one pass.
  void projectSoon({Duration after = const Duration(seconds: 3)}) {
    _soon?.cancel();
    _soon = Timer(after, () {
      final stale = {
        for (final r in _cat.db.select(
          'SELECT DISTINCT f.location_id AS id FROM files f '
          'JOIN songs s ON s.id = f.song_id JOIN locations l ON l.id = f.location_id '
          "WHERE ${Catalogue.staleWhere} AND l.write_tags = 1 "
          "AND l.kind <> 'phone' AND l.root IS NOT NULL",
        ))
          r['id'] as int,
      };
      for (final id in stale) {
        if (!scanning(id)) unawaited(scan(id));
      }
    });
  }

  /// Takes the location out of the library: its files leave the catalogue
  /// (never the disk). Songs that then have no file and no plays go too.
  void remove(int id) {
    final l = _location(id);
    if (l['kind'] == 'phone') {
      throw ArgumentError('The phone is removed by unpairing it');
    }
    if (l['root'] == null) {
      throw ArgumentError('That folder is on another computer');
    }
    cancel(id);
    _later.remove(id)?.cancel();
    _hints.remove(id);
    final db = _cat.db;
    db.execute('BEGIN IMMEDIATE');
    try {
      final songs = {
        for (final r in db.select(
          'SELECT DISTINCT song_id FROM files WHERE location_id = ?',
          [id],
        ))
          r['song_id'] as int,
      };
      for (final r in db.select('SELECT id FROM files WHERE location_id = ?', [
        id,
      ])) {
        _cat.removeFile(r['id'] as int);
      }
      for (final s in songs) {
        if (db.select(
          'SELECT 1 FROM files WHERE song_id = ? UNION ALL '
          'SELECT 1 FROM plays WHERE song_id = ? LIMIT 1',
          [s, s],
        ).isEmpty) {
          for (final t in ['song_revisions', 'proposals', 'match_review']) {
            db.execute('DELETE FROM $t WHERE song_id = ?', [s]);
          }
          db.execute('DELETE FROM songs WHERE id = ?', [s]);
        }
      }
      db.execute('DELETE FROM locations WHERE id = ?', [id]);
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
    scans.remove(id);
    _home.store.setValue('meta', _mountKey(id), null);
    _bump();
  }

  Map<String, Object?> _location(int id) {
    final r = _cat.db.select('SELECT * FROM locations WHERE id = ?', [id]);
    if (r.isEmpty) throw ArgumentError('No such location');
    return {...r.first};
  }

  bool scanning(int id) => scans[id]?['state'] == 'scanning';

  /// Scans location [id] in a background isolate (its own connection to
  /// `catalogue.db`). One scan per location at a time.
  Future<LocationScanResult?> scan(int id) async {
    final l = _location(id);
    if (l['kind'] == 'phone') {
      throw ArgumentError('The phone scans its own storage');
    }
    // Another computer's folder, mirrored here with no root: it scans it.
    if (l['root'] == null) return null;
    if (scanning(id)) return null;
    final flag = File('${_home.tmp.path}/scan-cancel-$id');
    if (flag.existsSync()) flag.deleteSync();
    final hints = _hints.remove(id) ?? const <String, String>{};
    _cancel[id] = flag;
    final state = scans[id] = {'state': 'scanning', 'done': 0, 'total': 0};
    _bump();
    final port = ReceivePort();
    final finished = Completer<Map<String, Object?>>();
    var lastNote = DateTime(0);
    port.listen((m) {
      if (m is List && m.length == 2) {
        state['done'] = m[0];
        state['total'] = m[1];
        final now = DateTime.now();
        // The page polls; a change note at most twice a second.
        if (now.difference(lastNote).inMilliseconds > 500) {
          lastNote = now;
          _bump();
        }
      } else if (m is Map && !finished.isCompleted) {
        finished.complete(m.cast<String, Object?>());
      } else if (m == null && !finished.isCompleted) {
        // The isolate died without a word.
        finished.complete({'error': 'The scan stopped unexpectedly'});
      }
    });
    try {
      await Isolate.spawn(_scanEntry, [
        _dbPath,
        id,
        fpcalc,
        flag.path,
        port.sendPort,
        hints,
        _mountOf(id),
      ], onExit: port.sendPort);
      final m = await finished.future;
      if (m['error'] != null) throw StateError('${m['error']}');
      final r = m['result'] as Map<String, Object?>;
      final res = LocationScanResult()
        ..unchanged = r['unchanged'] as int
        ..removed = r['removed'] as int
        ..ignored = r['ignored'] as int? ?? 0
        ..offline = r['offline'] as bool;
      res.outcomes.addAll((r['outcomes'] as Map).cast<String, int>());
      if (!res.offline) _sawMount(id, l['root'] as String);
      state['state'] = flag.existsSync() ? 'cancelled' : 'done';
      state['result'] = r;
      return res;
    } catch (e) {
      state['state'] = 'failed';
      state['error'] = '$e';
      // The hints were not used: keep them for the next scan.
      for (final h in hints.entries) {
        (_hints[id] ??= {}).putIfAbsent(h.key, () => h.value);
      }
      return null;
    } finally {
      port.close();
      if (flag.existsSync()) flag.deleteSync();
      _cancel.remove(id);
      state['at'] = DateTime.now().millisecondsSinceEpoch;
      _bump();
      if (_again.remove(id)) scanSoon(id, after: Duration.zero);
    }
  }

  /// Stops location [id]'s scan after the file it's on.
  void cancel(int id) {
    final f = _cancel[id];
    if (f != null && !f.existsSync()) f.writeAsStringSync('');
  }

  /// Matches the catalogue wasn't sure of (see [reviewList]).
  List<Map<String, Object?>> reviews() => reviewList(_cat);

  /// Settles review [id]: [same] merges the file's song into the one it
  /// might be (that one stays, with every file and play), else they stay
  /// apart.
  void decide(int id, {required bool same}) {
    final r = _cat.db.select(
      "SELECT * FROM match_review WHERE id = ? AND state = 'open'",
      [id],
    );
    if (r.isEmpty) throw ArgumentError('No such review');
    if (!same) {
      _cat.keepApart(id);
    } else {
      final f = _cat.db.select('SELECT song_id FROM files WHERE id = ?', [
        r.first['file_id'],
      ]);
      if (f.isEmpty) throw ArgumentError('The file is gone');
      _cat.mergeSongs(
        r.first['song_id'] as int,
        f.first['song_id'] as int,
        author: 'mac',
      );
      projectSoon();
    }
    _bump();
  }

  /// Open proposals (see [proposalList]).
  List<Map<String, Object?>> proposals({int limit = 300}) =>
      proposalList(_cat, limit: limit);

  /// Settles proposals [ids]: [accept] applies each to its song (and so to
  /// every file); otherwise the file that made it is rewritten from the
  /// song (when its location takes tags). Returns how many were settled.
  int settle(List<int> ids, {required bool accept}) {
    var n = 0;
    try {
      for (final id in ids) {
        final p = _cat.db.select(
          "SELECT 1 FROM proposals WHERE id = ? AND state = 'open'",
          [id],
        );
        if (p.isEmpty) continue;
        if (!accept) {
          _cat.rejectProposal(id);
        } else {
          _cat.acceptProposal(id, author: 'mac');
        }
        n++;
      }
    } finally {
      if (n > 0) {
        _bump();
        projectSoon();
      }
    }
    return n;
  }
}

/// The scan, in its own isolate with its own connection: `[dbPath,
/// locationId, fpcalc?, cancelFlag, port, hints, mount?]`. Sends `[done, total]` as it
/// goes, then `{result}` or `{error}`. After a full scan, stale files are
/// rewritten from their songs when the location takes tags (2.7); the
/// result's `tags` says how that went.
void _scanEntry(List<Object?> a) {
  final send = a[4] as SendPort;
  try {
    final db = sqlite3.open(a[0] as String);
    try {
      db.execute('PRAGMA busy_timeout = 10000');
      final flag = File(a[3] as String);
      final fp = a[2] as String?;
      var n = 0;
      final r = scanLocation(
        Catalogue(db),
        a[1] as int,
        fingerprint: fp == null ? null : fpcalcFingerprinter(fp),
        cancelled: () => n++ % 20 == 0 && flag.existsSync(),
        songHints: (a[5] as Map).cast<String, String>(),
        away: () => folderAway(db, a[1] as int, mount: a[6] as String?),
        onProgress: (done, total, _) {
          if (done % 25 == 0 || done == total) send.send([done, total]);
        },
      );
      final out = r.toJson();
      final cancelled = flag.existsSync();
      if (!r.offline && !cancelled) {
        final root =
            db.select('SELECT root FROM locations WHERE id = ?', [
                  a[1],
                ]).first['root']
                as String;
        final p = projectStale(
          Catalogue(db),
          a[1] as int,
          // An unsafe path gives '', which no writer can tag.
          fullPath: (rel) => safePathAt(root, rel) ?? '',
          cancelled: () => flag.existsSync(),
        );
        if (!p.disabled) out['tags'] = p.toJson();
      }
      send.send({'result': out});
    } finally {
      db.close();
    }
  } catch (e) {
    send.send({'error': '$e'});
  }
}

/// A stable id of the drive holding [path] (macOS: the volume UUID), or
/// null.
String? volumeUuid(String path) => HostOs.current.volumeId(path);
