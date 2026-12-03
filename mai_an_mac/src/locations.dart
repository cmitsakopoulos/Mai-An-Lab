import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';

import 'home.dart';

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

  /// Whether any scan is running.
  bool get busy => scans.values.any((s) => s['state'] == 'scanning');

  /// The fingerprint tool, or null when it isn't installed.
  final String? fpcalc;

  /// Scans running or finished this session, by location id: `{state:
  /// scanning|done|failed|cancelled, done, total, result?, error?}`.
  final scans = <int, Map<String, Object?>>{};
  final _cancel = <int, File>{};

  String get _dbPath => '${_home.root.path}/catalogue.db';

  /// Every location with its counts; the Mac's own ones say whether their
  /// folder is there now, whether their files take the songs' tags, and
  /// how many are waiting for that.
  Map<String, Object?> list() {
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
          {
            'id': l['id'],
            'kind': l['kind'],
            'name': l['name'],
            'root': l['root'],
            'master': l['is_master'] == 1,
            'online': l['kind'] == 'phone'
                ? l['online'] == 1
                : l['root'] != null && Directory('${l['root']}').existsSync(),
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

  /// Adds the folder at [path] (a drive when it's under `/Volumes`) and
  /// starts scanning it. Throws [ArgumentError] when it isn't a folder or
  /// overlaps one already added.
  ///
  /// Its files take the songs' tags only with [writeTags]: someone's music
  /// folder is never rewritten without them saying so (**[added
  /// overnight]**, 2.7).
  int add(String path, {bool writeTags = false}) {
    var root = Directory(path).absolute.path;
    if (root.length > 1 && root.endsWith('/')) {
      root = root.substring(0, root.length - 1);
    }
    if (!Directory(root).existsSync()) {
      throw ArgumentError('There is no folder at $root');
    }
    for (final l in _cat.locations()) {
      final r = l['root'] as String?;
      if (r == null || l['kind'] == 'phone') continue;
      if (r == root || root.startsWith('$r/')) {
        throw ArgumentError('That folder is already in "${l['name']}"');
      }
      if (r.startsWith('$root/')) {
        throw ArgumentError(
          'That folder holds "${l['name']}", already added: remove it first',
        );
      }
    }
    final drive = root.startsWith('/Volumes/');
    final id = _cat.ensureLocation(
      uid: _cat.newUid(),
      kind: drive ? 'drive' : 'folder',
      name: root.split('/').lastWhere((s) => s.isNotEmpty, orElse: () => root),
      root: root,
      volume: drive ? volumeUuid(root) : null,
      writeTags: writeTags,
    );
    unawaited(scan(id));
    return id;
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
          "AND l.kind <> 'phone'",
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
    cancel(id);
    final db = _cat.db;
    db.execute('BEGIN');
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
            ).isEmpty &&
            _cat.song(s)?['owner'] == null) {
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
    if (scanning(id)) return null;
    final flag = File('${_home.tmp.path}/scan-cancel-$id');
    if (flag.existsSync()) flag.deleteSync();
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
      ], onExit: port.sendPort);
      final m = await finished.future;
      if (m['error'] != null) throw StateError('${m['error']}');
      final r = m['result'] as Map<String, Object?>;
      final res = LocationScanResult()
        ..unchanged = r['unchanged'] as int
        ..removed = r['removed'] as int
        ..offline = r['offline'] as bool;
      res.outcomes.addAll((r['outcomes'] as Map).cast<String, int>());
      state['state'] = flag.existsSync() ? 'cancelled' : 'done';
      state['result'] = r;
      return res;
    } catch (e) {
      state['state'] = 'failed';
      state['error'] = '$e';
      return null;
    } finally {
      port.close();
      if (flag.existsSync()) flag.deleteSync();
      _cancel.remove(id);
      state['at'] = DateTime.now().millisecondsSinceEpoch;
      _bump();
    }
  }

  /// Stops location [id]'s scan after the file it's on.
  void cancel(int id) {
    final f = _cancel[id];
    if (f != null && !f.existsSync()) f.writeAsStringSync('');
  }

  /// Matches the catalogue wasn't sure of: each a file and the song it
  /// might belong to, with enough to decide.
  List<Map<String, Object?>> reviews() {
    final out = <Map<String, Object?>>[];
    for (final r in _cat.openReviews()) {
      final f = _cat.db.select(
        'SELECT f.*, l.name AS location, l.root FROM files f '
        'JOIN locations l ON l.id = f.location_id WHERE f.id = ?',
        [r['file_id']],
      );
      if (f.isEmpty) continue;
      final file = f.first;
      final mine = _cat.song(file['song_id'] as int);
      final other = _cat.song(r['song_id'] as int);
      if (mine == null || other == null) continue;
      Map<String, Object?> brief(Map<String, Object?> s) => {
        'id': s['id'],
        'title': s['title'],
        'artist': s['artist'],
        'album': s['album'],
        'year': s['year'],
        'duration': s['duration'],
        'files': [
          for (final x in _cat.files(s['id'] as int))
            {
              'location': x['location'],
              'path': x['path'],
              'codec': x['codec'],
              'duration': x['duration'],
            },
        ],
      };
      out.add({
        'id': r['id'],
        'reason': r['reason'],
        'file': {
          'location': file['location'],
          'path': file['path'],
          'codec': file['codec'],
          'duration': file['duration'],
        },
        'song': brief(mine),
        'candidate': brief(other),
      });
    }
    return out;
  }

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

  /// The phone's tag editor (`meta.apply`) names for song fields it can
  /// set; a proposal on the phone's song for another field can't be
  /// accepted from here.
  static const phoneFields = {
    'title': 'title',
    'artist': 'artist',
    'album_artist': 'albumartist',
    'album': 'album',
    'year': 'year',
    'genre': 'genre',
    'track_no': 'tracknumber',
    'disc_no': 'discnumber',
  };

  /// Open proposals: a file here (or the phone's) says something other
  /// than its song. Each with the song's value beside it, the file that
  /// said it, and, for a song the phone owns, the phone file to edit:
  /// the phone holds that song's truth, so accepting goes through its tag
  /// editor (`phone_path`, `phone_field`), then the link brings it back.
  List<Map<String, Object?>> proposals({int limit = 300}) {
    final out = <Map<String, Object?>>[];
    final songs = <int, Map<String, Object?>?>{};
    for (final p in _cat.openProposals(limit: limit)) {
      final sid = p['song_id'] as int;
      final s = songs.putIfAbsent(sid, () => _cat.song(sid));
      if (s == null) continue;
      final field = p['field'] as String;
      Map<String, Object?>? file;
      if (p['file_id'] != null) {
        final f = _cat.db.select(
          'SELECT f.path, f.codec, l.name AS location, l.kind FROM files f '
          'JOIN locations l ON l.id = f.location_id WHERE f.id = ?',
          [p['file_id']],
        );
        if (f.isNotEmpty) file = {...f.first};
      }
      final owner = s['owner'] as String?;
      String? phonePath;
      if (owner != null) {
        final f = _cat.db.select(
          'SELECT f.path FROM files f JOIN locations l ON l.id = f.location_id '
          'WHERE f.song_id = ? AND l.uid = ? ORDER BY f.id LIMIT 1',
          [sid, owner],
        );
        if (f.isNotEmpty) phonePath = f.first['path'] as String;
      }
      out.add({
        'id': p['id'],
        'at': p['at'],
        'source': p['source'],
        'field': field,
        'value': p['value'],
        'current': s[field],
        'song': {
          'id': sid,
          'title': s['title'],
          'artist': s['artist'],
          'album': s['album'],
          'owner': owner,
        },
        'file': ?file,
        if (owner != null) ...{
          'phone_path': phonePath,
          'phone_field': phoneFields[field],
        },
      });
    }
    return out;
  }

  /// Settles proposals [ids]: [accept] applies each to its song (and so to
  /// every file); otherwise the file that made it is rewritten from the
  /// song (when its location takes tags). A song another device owns
  /// can't be edited here: accepting one throws [StateError] unless
  /// [appliedThere] (the page already set it through the phone's tag
  /// editor; the link brings the change back), which just closes it.
  /// Returns how many were settled.
  int settle(List<int> ids, {required bool accept, bool appliedThere = false}) {
    var n = 0;
    try {
      for (final id in ids) {
        final p = _cat.db.select(
          "SELECT p.*, s.owner FROM proposals p JOIN songs s ON s.id = p.song_id "
          "WHERE p.id = ? AND p.state = 'open'",
          [id],
        );
        if (p.isEmpty) continue;
        if (!accept) {
          _cat.rejectProposal(id);
        } else if (p.first['owner'] == null) {
          _cat.acceptProposal(id, author: 'mac');
        } else if (appliedThere) {
          _cat.closeProposal(id, 'accepted');
        } else {
          throw StateError(
            "This song is the phone's: change it on the phone, or here "
            'while the phone is connected',
          );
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
/// locationId, fpcalc?, cancelFlag, port]`. Sends `[done, total]` as it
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
          fullPath: (rel) => pathAt(root, rel),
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

/// The volume UUID of the drive holding [path] (`diskutil`), or null.
String? volumeUuid(String path) {
  if (!Platform.isMacOS) return null;
  try {
    final r = Process.runSync('/usr/sbin/diskutil', ['info', '-plist', path]);
    if (r.exitCode != 0) return null;
    final m = RegExp(
      r'<key>VolumeUUID</key>\s*<string>([^<]+)</string>',
    ).firstMatch('${r.stdout}');
    return m?.group(1);
  } catch (_) {
    return null;
  }
}
