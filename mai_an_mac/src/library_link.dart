import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';

import 'home.dart';
import 'library_where.dart';
import 'store.dart';

/// The phone's playlists as the Mac last saw them, and the edits made here
/// that the phone hasn't applied yet.
///
/// The phone stays the source of truth: it sends a snapshot
/// (`POST /api/v1/library/snapshot`) when its revision differs from [rev],
/// pulls [pending] (`GET /api/v1/library/ops`), applies each edit through
/// its own playlist code, acks the results and sends a fresh snapshot.
///
/// A phone that keeps a change log (step 6c) sends deltas instead
/// (`POST /api/v1/library/delta`, see [applyDelta]): the rows changed since
/// the [seq] of its [epoch] that the Mac holds. A snapshot from such a
/// phone carries its epoch, seq and play history.
///
/// Kept in `companion.db`: `tracks` (searched through `tracks_fts`),
/// `playlists` and `playlist_tracks`, `plays`, `library_ops` (the edits
/// waiting), and `meta.library` (rev, epoch, seq, when, which phone, loc).
///
/// A 4.0 phone also sends its song catalogue: songs keyed by uid, each
/// track's song (`u`), each play's song and who chose it, and its location
/// uid (`loc`). Those are mirrored into the Mac's core [Catalogue]
/// (`catalogue.db`, [MaiAnHome.catalogue]), the phone's songs owned by the
/// phone. A mirror failure is logged and never fails the link: the tracks
/// above still drive the Mac's pages until 2.10.
class LibraryLink {
  LibraryLink(MaiAnHome home, {DateTime Function()? now})
    : _home = home,
      _now = now ?? DateTime.now {
    _import();
    _load();
  }

  static const maxTracks = 200000;
  static const maxPlaylists = 5000;
  static const maxPathsPerOp = 5000;

  final MaiAnHome _home;
  final DateTime Function() _now;
  Store get _store => _home.store;

  /// The phone's revision of what [playlists] and [catalogue] hold.
  String rev = '';

  /// Where the copy stands in the phone's change log: its epoch (empty
  /// for a phone without one) and the last seq applied.
  String epoch = '';
  int seq = 0;

  /// The phone's catalogue location uid the mirror holds (4.0), or empty.
  String loc = '';

  /// The phone's songs changed in the mirror: the Mac's copies of them may
  /// need their tags rewritten (step 2.7).
  void Function()? onSongs;

  /// The mirror failed in this process: don't ask for resyncs to retry it.
  bool _mirrorBroken = false;

  /// How many listens the copy holds: [kListen] rows, not skips or the
  /// assistant's picks.
  int plays = 0;

  /// The phone's event for a real listen (≥30 s of audible time, or half a
  /// short track). 'skipped_early' is a shorter play and 'played' is the
  /// assistant choosing a track; neither is a play.
  static const kListen = 'completed';

  static int _listens(Database db) =>
      db.select('SELECT COUNT(*) AS n FROM plays WHERE event = ?', [
            kListen,
          ]).first['n']
          as int;

  /// When the snapshot (or the last delta) arrived (ms), and from which
  /// phone.
  int at = 0;
  String device = '';

  /// `{id, name, color, created, paths}`, in the phone's order.
  var playlists = <Map<String, Object?>>[];

  /// path → `{p, t, a, al, d, f}` (path, title, artist, album, seconds,
  /// format).
  var catalogue = <String, Map<String, Object?>>{};

  /// Edits not yet applied on the phone: `{id, op, at, ...}`.
  final pending = <Map<String, Object?>>[];

  /// An edit was queued (the live link pokes the phone).
  void Function()? onQueued;

  /// The last few edits the phone refused (`{op, error, at}`).
  final failures = <Map<String, Object?>>[];

  int _seq = 0;

  /// `library.json` and `library_ops.json` from before companion.db (once).
  void _import() {
    final root = _home.root.path;
    _store.importLegacy(File('$root/library.json'), (text) {
      final v = jsonDecode(text) as Map<String, Object?>;
      at = (v['at'] as num?)?.toInt() ?? 0;
      device = '${v['device'] ?? ''}';
      _take(v, wipe: true);
    });
    _store.importLegacy(File('$root/library_ops.json'), (text) {
      final v = jsonDecode(text) as Map<String, Object?>;
      _store.saveList('library_ops', [
        for (final o in (v['pending'] as List? ?? const []))
          if (o is Map<String, Object?>) o,
      ]);
      _store.setValue('meta', 'library_op_seq', (v['seq'] as num?)?.toInt());
    });
    // _load reads it all back from the store.
    catalogue = {};
    playlists = [];
    at = 0;
    device = '';
  }

  void _load() {
    final m = _store.value('meta', 'library');
    if (m is Map) {
      rev = _str(m['rev']);
      epoch = _str(m['epoch']);
      seq = (m['seq'] as num?)?.toInt() ?? 0;
      loc = _str(m['loc']);
      at = (m['at'] as num?)?.toInt() ?? 0;
      device = _str(m['device']);
    }
    final db = _store.db;
    for (final r in db.select(
      'SELECT path, title, artist, album, seconds, format, '
      'genre, year, added_date, bitrate FROM tracks ORDER BY rowid',
    )) {
      final p = r['path'] as String;
      catalogue[p] = {
        'p': p,
        't': r['title'],
        'a': r['artist'],
        'al': r['album'],
        'd': r['seconds'],
        'f': r['format'],
        'g': r['genre'] ?? '',
        'y': r['year'] ?? '',
        'ad': r['added_date'] ?? 0,
        'br': r['bitrate'] ?? 0,
      };
    }
    final byId = <int, Map<String, Object?>>{};
    for (final r in db.select(
      'SELECT id, name, color, created, smart, missing FROM playlists '
      'ORDER BY name COLLATE NOCASE, id',
    )) {
      final p = <String, Object?>{
        'id': r['id'],
        'name': r['name'],
        'color': r['color'],
        'created': r['created'],
        'smart': _smart(r['smart']),
        'missing': r['missing'] as int? ?? 0,
        'paths': <String>[],
      };
      byId[r['id'] as int] = p;
      playlists.add(p);
    }
    for (final r in db.select(
      'SELECT playlist, path FROM playlist_tracks ORDER BY playlist, pos',
    )) {
      (byId[r['playlist']]?['paths'] as List<String>?)?.add(
        r['path'] as String,
      );
    }
    plays = _listens(db);
    pending.addAll(_store.list('library_ops'));
    _seq =
        (_store.value('meta', 'library_op_seq') as num?)?.toInt() ??
        pending.length;
  }

  bool get known => at > 0;

  /// Take a snapshot from the phone. Throws [FormatException] if it isn't
  /// one.
  void ingest(Map<String, Object?> body, {required String device}) {
    if (body['playlists'] is! List || body['tracks'] is! List) {
      throw const FormatException('Not a library snapshot');
    }
    at = _now().millisecondsSinceEpoch;
    this.device = device;
    _store.tx(() => _take(body));
    _mirror(body, full: true);
  }

  /// Make [body] the copy, in memory and in the store. [wipe] rewrites
  /// every row; otherwise only the tracks that changed are written.
  void _take(Map<String, Object?> body, {bool wipe = false}) {
    final cat = <String, Map<String, Object?>>{};
    for (final t in (body['tracks'] as List? ?? const []).take(maxTracks)) {
      if (_track(t) case final row?) cat[row['p'] as String] = row;
    }
    final pls = <Map<String, Object?>>[];
    for (final p in (body['playlists'] as List? ?? const []).take(
      maxPlaylists,
    )) {
      if (_playlist(p) case final row?) pls.add(row);
    }
    _writeTracks(cat, wipe ? const {} : catalogue, wipe: wipe);
    _writePlaylists(pls);
    catalogue = cat;
    playlists = pls;
    rev = _str(body['rev']);
    // A phone with a change log: where this snapshot stands in it, and its
    // whole play history.
    epoch = _str(body['epoch']);
    seq = (body['seq'] as num?)?.toInt() ?? 0;
    if (body['plays'] is List) {
      _store.db.execute('DELETE FROM plays');
      _writePlays(body['plays'] as List);
    }
    _saveMeta();
  }

  void _saveMeta() => _store.setValue('meta', 'library', {
    'rev': rev,
    'epoch': epoch,
    'seq': seq,
    'loc': loc,
    'at': at,
    'device': device,
  });

  /// Apply a delta from the phone's change log, in one transaction:
  /// `{epoch, from, to, upserts: {tracks, playlists, plays}, deletes:
  /// {tracks, playlists}}`. Returns `{seq}` (the phone may prune up to it),
  /// or `{resync: true}` when the delta doesn't follow from what is here
  /// (another epoch, or rows missing before `from`): the phone then sends
  /// a full snapshot. Throws [FormatException] if it isn't a delta.
  Map<String, Object?> applyDelta(
    Map<String, Object?> body, {
    required String device,
  }) {
    final e = body['epoch'], from = body['from'], to = body['to'];
    if (e is! String || from is! num || to is! num || to < from) {
      throw const FormatException('Not a library delta');
    }
    if (e.isEmpty || e != epoch || from > seq) {
      return {'resync': true, 'epoch': epoch, 'seq': seq};
    }
    // A phone whose songs the mirror doesn't hold (it moved to 4.0, or this
    // Mac did): one full snapshot brings them.
    if (body['loc'] case final String l
        when l.isNotEmpty && l != loc && !_mirrorBroken) {
      return {'resync': true, 'epoch': epoch, 'seq': seq};
    }
    Map up = body['upserts'] is Map ? body['upserts'] as Map : const {};
    Map del = body['deletes'] is Map ? body['deletes'] as Map : const {};
    List list(Map m, String k) => m[k] is List ? m[k] as List : const [];

    final cat = <String, Map<String, Object?>>{};
    for (final t in list(up, 'tracks')) {
      if (_track(t) case final row?) cat[row['p'] as String] = row;
    }
    final gone = {
      for (final p in list(del, 'tracks'))
        if (p is String) p,
    }..removeAll(cat.keys);
    final pls = {
      for (final p in list(up, 'playlists'))
        if (_playlist(p) case final row?) row['id'] as int: row,
    };
    final dropped = {
      for (final id in list(del, 'playlists'))
        if (id is num) id.toInt(),
    }..removeAll(pls.keys);
    if (catalogue.length + cat.length > maxTracks ||
        playlists.length + pls.length > maxPlaylists) {
      throw const FormatException('The library is too big');
    }

    _store.tx(() {
      _writeTracks(cat, catalogue, wipe: false, only: true);
      final del = _store.db.prepare('DELETE FROM tracks WHERE path = ?');
      try {
        for (final p in gone) {
          del.execute([p]);
        }
      } finally {
        del.close();
      }
      _upsertPlaylists(pls.values, dropped);
      _writePlays(list(up, 'plays'));
      seq = to.toInt() > seq ? to.toInt() : seq;
      at = _now().millisecondsSinceEpoch;
      this.device = device;
      _saveMeta();
    });
    catalogue.addAll(cat);
    gone.forEach(catalogue.remove);
    playlists
      ..removeWhere(
        (p) => pls.containsKey(p['id']) || dropped.contains(p['id']),
      )
      ..addAll(pls.values)
      ..sort((a, b) {
        final c = '${a['name']}'.toLowerCase().compareTo(
          '${b['name']}'.toLowerCase(),
        );
        return c != 0 ? c : (a['id'] as int).compareTo(b['id'] as int);
      });
    _mirror(body, full: false);
    return {'seq': seq};
  }

  /// The phone's songs, files and plays in [body] (a snapshot when [full],
  /// else a delta) into the Mac's catalogue, in one transaction.
  void _mirror(Map<String, Object?> body, {required bool full}) {
    final l = body['loc'];
    if (l is! String || l.isEmpty) return;
    List list(Object? v) => v is List ? v : const [];
    final Map up = full
        ? body
        : (body['upserts'] is Map ? body['upserts'] as Map : const {});
    final Map del = !full && body['deletes'] is Map
        ? body['deletes'] as Map
        : const {};
    final Catalogue cat;
    try {
      cat = _home.catalogue;
      cat.db.execute('BEGIN');
    } catch (e) {
      _mirrorFailed(e);
      return;
    }
    try {
      final at = cat.ensureLocation(
        uid: l,
        kind: 'phone',
        name: device.isEmpty ? 'Phone' : device,
      );
      final uids = <String>{};
      for (final s in list(up['songs'])) {
        if (s is! Map || s['u'] is! String) continue;
        final u = s['u'] as String;
        uids.add(u);
        cat.mirrorSong(
          u,
          {
            for (final f in Catalogue.songFields)
              if (s[f] != null) f: s[f],
          },
          owner: l,
          metaRev: (s['rev'] as num?)?.toInt() ?? 1,
          duration: (s['d'] as num?)?.toDouble(),
          keep: const {'lyrics', 'artwork'},
        );
      }
      final paths = <String>{};
      for (final t in list(up['tracks'])) {
        if (t is! Map || t['p'] is! String || t['u'] is! String) continue;
        final song = cat.songIdByUid(t['u'] as String);
        if (song == null) continue;
        final p = t['p'] as String;
        paths.add(p);
        num? pos(Object? v) => v is num && v > 0 ? v : null;
        cat.mirrorFile(
          at,
          p,
          song,
          facts: FileFacts(
            codec: t['f'] is String ? t['f'] as String : null,
            bitrate: pos(t['br'])?.round(),
            duration: pos(t['d'])?.toDouble(),
          ),
          added: pos(t['ad'])?.toDouble(),
        );
      }
      for (final p in list(del['tracks'])) {
        if (p is String) cat.removePath(at, p);
      }
      for (final u in list(del['songs'])) {
        if (u is String) cat.forgetSong(u, at);
      }
      if (full) {
        cat.pruneMirror(at, paths: paths, uids: uids);
        cat.clearPlaysOf(l);
      }
      for (final r in list(up['plays'])) {
        if (r is! Map || r['u'] is! String) continue;
        final t = r['at'], e = r['e'];
        if (t is! num || e is! String) continue;
        final song = cat.songIdByUid(r['u'] as String);
        if (song == null) continue;
        cat.recordPlay(
          song,
          at: t.toDouble(),
          event: e,
          seconds: (r['s'] as num?)?.toDouble(),
          source: r['src'] is String ? r['src'] as String : null,
          device: l,
        );
      }
      cat.db.execute('COMMIT');
    } catch (e) {
      try {
        cat.db.execute('ROLLBACK');
      } catch (_) {}
      _mirrorFailed(e);
      return;
    }
    if (list(up['songs']).isNotEmpty) onSongs?.call();
    if (full && loc != l) {
      loc = l;
      _saveMeta();
    }
  }

  void _mirrorFailed(Object e) {
    _mirrorBroken = true;
    stderr.writeln('Library: the song catalogue mirror failed: $e');
  }

  /// A wire track, cleaned; null if it has no path.
  static Map<String, Object?>? _track(Object? t) {
    if (t is! Map) return null;
    final p = t['p'];
    if (p is! String || p.isEmpty) return null;
    return {
      'p': p,
      't': _str(t['t']),
      'a': _str(t['a']),
      'al': _str(t['al']),
      'd': (t['d'] as num?)?.round() ?? 0,
      'f': _str(t['f']),
      'g': _str(t['g']),
      'y': _str(t['y']),
      'ad': (t['ad'] as num?)?.round() ?? 0,
      'br': (t['br'] as num?)?.round() ?? 0,
    };
  }

  /// A wire playlist, cleaned; null without an id.
  static Map<String, Object?>? _playlist(Object? p) {
    if (p is! Map || p['id'] is! num) return null;
    return {
      'id': (p['id'] as num).toInt(),
      'name': _str(p['name']),
      'color': _color(p['color']),
      'created': (p['created'] as num?)?.toInt(),
      'smart': _smart(p['smart']),
      'missing': (p['missing'] as num?)?.toInt() ?? 0,
      'paths': [
        for (final x in (p['paths'] as List? ?? const []))
          if (x is String) x,
      ],
    };
  }

  /// Rewrite the playlists in [now] and delete those in [dropped].
  void _upsertPlaylists(
    Iterable<Map<String, Object?>> now,
    Iterable<int> dropped,
  ) {
    final db = _store.db;
    final del = db.prepare('DELETE FROM playlists WHERE id = ?');
    final pl = db.prepare(
      'INSERT INTO playlists (id, pos, name, color, created, smart, missing) '
      'VALUES (?, 0, ?, ?, ?, ?, ?)',
    );
    final row = db.prepare(
      'INSERT INTO playlist_tracks (playlist, pos, path) VALUES (?, ?, ?)',
    );
    try {
      for (final id in dropped) {
        del.execute([id]);
      }
      for (final p in now) {
        del.execute([p['id']]);
        pl.execute([
          p['id'],
          p['name'],
          p['color'],
          p['created'],
          _smartText(p['smart']),
          p['missing'] ?? 0,
        ]);
        var j = 0;
        for (final x in p['paths'] as List<String>) {
          row.execute([p['id'], j++, x]);
        }
      }
    } finally {
      del.close();
      pl.close();
      row.close();
    }
  }

  /// `{id, p, at, e, s?}` rows from the phone's play history.
  void _writePlays(List rows) {
    final st = _store.db.prepare(
      'INSERT OR REPLACE INTO plays (id, path, at, event, seconds) '
      'VALUES (?, ?, ?, ?, ?)',
    );
    try {
      for (final r in rows) {
        if (r is! Map) continue;
        final id = r['id'], p = r['p'], t = r['at'], e = r['e'];
        if (id is! num || p is! String || t is! num || e is! String) continue;
        st.execute([id.toInt(), p, t.toDouble(), _str(e), r['s'] as num?]);
      }
    } finally {
      st.close();
    }
    plays = _listens(_store.db);
  }

  static const _trackFields = [
    'p',
    't',
    'a',
    'al',
    'd',
    'f',
    'g',
    'y',
    'ad',
    'br',
  ];

  void _writeTracks(
    Map<String, Map<String, Object?>> now,
    Map<String, Map<String, Object?>> was, {
    required bool wipe,
    bool only = false,
  }) {
    final db = _store.db;
    if (wipe) db.execute('DELETE FROM tracks');
    final up = db.prepare(
      'INSERT INTO tracks '
      '(path, title, artist, album, seconds, format, genre, year, added_date, bitrate) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT (path) DO UPDATE SET '
      'title = excluded.title, artist = excluded.artist, '
      'album = excluded.album, seconds = excluded.seconds, '
      'format = excluded.format, genre = excluded.genre, '
      'year = excluded.year, added_date = excluded.added_date, '
      'bitrate = excluded.bitrate',
    );
    final del = db.prepare('DELETE FROM tracks WHERE path = ?');
    try {
      for (final t in now.values) {
        final old = was[t['p']];
        if (old != null && _trackFields.every((k) => old[k] == t[k])) {
          continue;
        }
        up.execute([for (final k in _trackFields) t[k]]);
      }
      // [only]: [now] is just the changed rows, not the whole catalogue.
      if (!only) {
        for (final p in was.keys) {
          if (!now.containsKey(p)) del.execute([p]);
        }
      }
    } finally {
      up.close();
      del.close();
    }
  }

  void _writePlaylists(List<Map<String, Object?>> pls) {
    final db = _store.db;
    db.execute('DELETE FROM playlists'); // and their rows (ON DELETE CASCADE)
    final pl = db.prepare(
      'INSERT INTO playlists (id, pos, name, color, created, smart, missing) '
      'VALUES (?, ?, ?, ?, ?, ?, ?)',
    );
    final row = db.prepare(
      'INSERT INTO playlist_tracks (playlist, pos, path) VALUES (?, ?, ?)',
    );
    try {
      final seen = <int>{};
      var i = 0;
      for (final p in pls) {
        final id = p['id'] as int;
        if (!seen.add(id)) continue; // a duplicate id: the first one wins
        pl.execute([
          id,
          i++,
          p['name'],
          p['color'],
          p['created'],
          _smartText(p['smart']),
          p['missing'] ?? 0,
        ]);
        var j = 0;
        for (final x in p['paths'] as List<String>) {
          row.execute([id, j++, x]);
        }
      }
    } finally {
      pl.close();
      row.close();
    }
  }

  static String _str(Object? v) {
    final s = v == null ? '' : '$v';
    return s.length > 500 ? s.substring(0, 500) : s;
  }

  /// A smart playlist's rule as the phone sends it (a JSON string), as a
  /// map the page reads; null for a plain playlist or junk.
  static Map<String, Object?>? _smart(Object? v) {
    if (v is Map) return v.cast<String, Object?>();
    if (v is! String || v.isEmpty) return null;
    try {
      final m = jsonDecode(v);
      return m is Map ? m.cast<String, Object?>() : null;
    } catch (_) {
      return null;
    }
  }

  static String? _smartText(Object? v) =>
      v is Map ? jsonEncode(v) : (v is String ? v : null);

  /// A rule whose order is the rule's: hand edits are refused.
  static bool _live(Map<String, Object?> p) {
    final s = p['smart'];
    return s is Map && s['kind'] != null && s['kind'] != 'walk';
  }

  static const smartKinds = {
    'walk',
    'mostPlayed',
    'recentlyAdded',
    'recentlyPlayed',
    'neverPlayed',
    'genre',
  };
  static const sortKeys = {
    'title',
    'artist',
    'album',
    'added',
    'duration',
    'reverse',
  };

  static final _hex = RegExp(r'^#[0-9a-fA-F]{6}$');
  static String? _color(Object? v) =>
      v is String && _hex.hasMatch(v) ? v.toUpperCase() : null;

  // ── edits ──────────────────────────────────────────────────────────────

  /// Queue an edit made on the page. Throws [FormatException] when it
  /// doesn't make sense against what we know.
  Map<String, Object?> enqueue(Map<String, Object?> body) {
    final kind = '${body['op'] ?? ''}';
    final op = <String, Object?>{'op': kind};
    int playlistId() {
      final id = body['playlist'];
      if (id is! num) throw const FormatException('Which playlist?');
      final i = id.toInt();
      if (!playlists.any((p) => p['id'] == i)) {
        throw const FormatException('That playlist is no longer on the phone');
      }
      if (pending.any((o) => o['op'] == 'delete' && o['playlist'] == i)) {
        throw const FormatException('That playlist is being deleted');
      }
      return i;
    }

    /// A playlist whose songs may be edited by hand.
    int editable() {
      final i = playlistId();
      final p = playlists.firstWhere((p) => p['id'] == i);
      if (_live(p)) {
        throw const FormatException(
          'It is a smart playlist that updates itself. Make it a plain '
          'playlist first',
        );
      }
      return i;
    }

    Map<String, Object?> smartOf(int i) {
      final s = playlists.firstWhere((p) => p['id'] == i)['smart'];
      if (s is! Map) throw const FormatException('It is not a smart playlist');
      return s.cast<String, Object?>();
    }

    String name(String key) {
      final n = '${body[key] ?? ''}'.trim();
      if (n.isEmpty) throw const FormatException('The name is empty');
      if (n.length > 200) throw const FormatException('The name is too long');
      return n;
    }

    List<String> paths() {
      final ps = [
        for (final p in (body['paths'] as List? ?? const []))
          if (p is String && catalogue.containsKey(p)) p,
      ];
      if (ps.length > maxPathsPerOp) {
        throw const FormatException('Too many tracks in one edit');
      }
      return ps;
    }

    switch (kind) {
      case 'create':
        final n = name('name');
        final taken = _view().any(
          (p) => '${p['name']}'.toLowerCase() == n.toLowerCase(),
        );
        if (taken) {
          throw FormatException('There is already a playlist called $n');
        }
        op['name'] = n;
        if (_color(body['color']) case final c?) op['color'] = c;
        op['paths'] = paths();
      case 'rename':
        op['playlist'] = playlistId();
        final n = name('name');
        final taken = _view().any(
          (p) =>
              p['id'] != op['playlist'] &&
              '${p['name']}'.toLowerCase() == n.toLowerCase(),
        );
        if (taken) {
          throw FormatException('There is already a playlist called $n');
        }
        op['name'] = n;
      case 'color':
        op['playlist'] = playlistId();
        final c = _color(body['color']);
        if (c == null) throw const FormatException('Not a colour');
        op['color'] = c;
      case 'delete':
        final id = playlistId();
        op['playlist'] = id;
        // The phone checks the name still matches, so a playlist renamed
        // there since is never deleted by mistake.
        op['name'] = playlists.firstWhere((p) => p['id'] == id)['name'];
      case 'add':
        op['playlist'] = editable();
        op['paths'] = paths();
        if ((op['paths'] as List).isEmpty) {
          throw const FormatException('No tracks to add');
        }
      case 'remove':
        op['playlist'] = editable();
        final p = body['path'];
        if (p is! String || p.isEmpty) {
          throw const FormatException('Which track?');
        }
        op['path'] = p;
      case 'order':
        op['playlist'] = editable();
        op['paths'] = [
          for (final p in (body['paths'] as List? ?? const []))
            if (p is String) p,
        ];
      case 'smart':
        final n = name('name');
        if (_view().any(
          (p) => '${p['name']}'.toLowerCase() == n.toLowerCase(),
        )) {
          throw FormatException('There is already a playlist called $n');
        }
        final r = body['rule'];
        if (r is! Map || !smartKinds.contains(r['kind'])) {
          throw const FormatException('Fill it with what?');
        }
        final size = (r['size'] as num?)?.toInt() ?? 25;
        final rule = <String, Object?>{
          'kind': r['kind'],
          'size': size.clamp(1, 500),
        };
        if (r['kind'] == 'walk') {
          final seed = r['seed'];
          if (seed is! String || !catalogue.containsKey(seed)) {
            throw const FormatException('Choose a song to start the walk from');
          }
          rule['seed'] = seed;
          final t = catalogue[seed]!;
          rule['seed_label'] = '${t['t']} · ${t['a']}';
          if (r['focused'] == true) rule['focused'] = true;
        }
        if (r['kind'] == 'genre') {
          final g = '${r['genre'] ?? ''}'.trim();
          if (g.isEmpty) throw const FormatException('Which genre?');
          rule['genre'] = g;
        }
        op['name'] = n;
        op['rule'] = rule;
        if (_color(body['color']) case final c?) op['color'] = c;
      case 'refresh':
        final i = playlistId();
        smartOf(i);
        op['playlist'] = i;
        if (body['size'] case final num n) op['size'] = n.toInt().clamp(1, 500);
      case 'extend':
        final i = playlistId();
        if (smartOf(i)['kind'] != 'walk') {
          throw const FormatException('Only a seed walk can be extended');
        }
        op['playlist'] = i;
        op['count'] = ((body['count'] as num?)?.toInt() ?? 10).clamp(1, 100);
      case 'plain':
        final i = playlistId();
        smartOf(i);
        op['playlist'] = i;
      case 'sort':
        op['playlist'] = editable();
        final by = '${body['by'] ?? ''}';
        if (!sortKeys.contains(by))
          throw const FormatException('Sort by what?');
        op['by'] = by;
      case 'duplicate':
        op['playlist'] = playlistId();
        if (body['name'] case final String n when n.trim().isNotEmpty) {
          op['name'] = n.trim();
        }
      case 'remove_missing':
        op['playlist'] = playlistId();
      default:
        throw FormatException('Unknown edit: $kind');
    }
    // A newer reorder of the same playlist replaces the older one.
    if (kind == 'order') {
      pending.removeWhere(
        (o) => o['op'] == 'order' && o['playlist'] == op['playlist'],
      );
    }
    op['id'] = 'e${++_seq}';
    op['at'] = _now().millisecondsSinceEpoch;
    pending.add(op);
    _saveOps();
    onQueued?.call();
    return op;
  }

  /// A new playlist from an M3U file's [text]: each entry matched to a
  /// phone track by path, then file name, then artist and title. Returns
  /// the queued edit and how many entries matched and didn't.
  Map<String, Object?> importM3u(String fileName, String text) {
    var name = fileName.replaceFirst(
      RegExp(r'\.m3u8?$', caseSensitive: false),
      '',
    );
    final byName = <String, String?>{};
    final byMeta = <String, String?>{};
    String low(Object? v) => '${v ?? ''}'.trim().toLowerCase();
    for (final t in catalogue.values) {
      final p = t['p'] as String;
      final n = p.split('/').last.toLowerCase();
      byName[n] = byName.containsKey(n) ? null : p;
      final m = '${low(t['a'])}\u0000${low(t['t'])}';
      byMeta[m] = byMeta.containsKey(m) ? null : p;
    }
    final seen = <String>{};
    final paths = <String>[];
    var missed = 0, entries = 0;
    String? artist, title;
    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.replaceAll('\uFEFF', '').trim();
      if (line.isEmpty) continue;
      final up = line.toUpperCase();
      if (up.startsWith('#PLAYLIST:')) {
        if (line.substring(10).trim() case final n when n.isNotEmpty) name = n;
        continue;
      }
      if (up.startsWith('#EXTINF:')) {
        final comma = line.indexOf(',');
        final info = comma < 0 ? '' : line.substring(comma + 1).trim();
        final dash = info.indexOf(' - ');
        artist = dash > 0 ? info.substring(0, dash) : null;
        title = dash > 0
            ? info.substring(dash + 3)
            : (info.isEmpty ? null : info);
        continue;
      }
      if (line.startsWith('#')) continue;
      entries++;
      var loc = line.startsWith('file://')
          ? Uri.decodeFull(line.substring(7))
          : line;
      loc = loc.replaceAll('\\', '/');
      String? hit = catalogue.containsKey(loc) ? loc : null;
      hit ??= byName[loc.split('/').last.toLowerCase()];
      if (hit == null && title != null) {
        hit = byMeta['${low(artist)}\u0000${low(title)}'];
      }
      artist = null;
      title = null;
      if (hit == null) {
        missed++;
      } else if (seen.add(hit)) {
        paths.add(hit);
      }
    }
    if (paths.isEmpty) {
      throw FormatException(
        entries == 0
            ? 'That file lists no songs'
            : 'None of its $entries songs are on the phone',
      );
    }
    final taken = {for (final p in _view()) '${p['name']}'.toLowerCase()};
    var free = name.trim().isEmpty ? 'Imported' : name.trim();
    if (free.length > 190) free = free.substring(0, 190);
    for (var n = 2; taken.contains(free.toLowerCase()); n++) {
      free = '${name.trim()} $n';
    }
    final op = enqueue({
      'op': 'create',
      'name': free,
      'color': '#FF9F0A',
      'paths': paths,
    });
    return {'op': op, 'matched': paths.length, 'missed': missed};
  }

  /// Take back an edit the phone hasn't applied yet.
  bool cancel(String id) {
    final n = pending.length;
    pending.removeWhere((o) => o['id'] == id);
    if (pending.length == n) return false;
    _saveOps();
    return true;
  }

  /// The phone applied (or refused) these edits.
  void ack(List results) {
    final done = <String, Map>{
      for (final r in results)
        if (r is Map && r['id'] is String) r['id'] as String: r,
    };
    final now = _now().millisecondsSinceEpoch;
    pending.removeWhere((o) {
      final r = done[o['id']];
      if (r == null) return false;
      if (r['ok'] != true) {
        failures.add({
          'op': o,
          'error': _str(r['error'] ?? 'The phone refused it'),
          'at': now,
        });
      }
      return true;
    });
    if (failures.length > 10) failures.removeRange(0, failures.length - 10);
    // The phone resends its snapshot after applying, so the new playlists
    // show with their real ids; until then the optimistic view stands.
    _saveOps();
  }

  void dismissFailures() => failures.clear();

  void _saveOps() => _store.tx(() {
    _store.saveList('library_ops', pending);
    _store.setValue('meta', 'library_op_seq', _seq);
  });

  // ── what the page sees ──────────────────────────────────────────────────

  /// The playlists with the pending edits applied, each marked with what's
  /// waiting.
  List<Map<String, Object?>> _view() {
    final out = [
      for (final p in playlists)
        {...p, 'paths': List<String>.of(p['paths'] as List<String>)},
    ];
    Map<String, Object?>? find(Object? id) {
      for (final p in out) {
        if (p['id'] == id) return p;
      }
      return null;
    }

    void mark(Map<String, Object?> p, String id) =>
        p['waiting'] = [...(p['waiting'] as List? ?? const []), id];

    for (final o in pending) {
      final id = o['id'] as String;
      switch (o['op']) {
        case 'create':
          out.add({
            'id': id,
            'name': o['name'],
            'color': o['color'],
            'created': (o['at'] as int) ~/ 1000,
            'paths': [
              for (final x in o['paths'] as List? ?? const []) x as String,
            ],
            'new': true,
            'waiting': [id],
          });
        case 'rename':
          final p = find(o['playlist']);
          if (p == null) continue;
          p['name'] = o['name'];
          mark(p, id);
        case 'color':
          final p = find(o['playlist']);
          if (p == null) continue;
          p['color'] = o['color'];
          mark(p, id);
        case 'delete':
          final p = find(o['playlist']);
          if (p == null) continue;
          p['deleting'] = true;
          mark(p, id);
        case 'add':
          final p = find(o['playlist']);
          if (p == null) continue;
          final have = (p['paths'] as List<String>).toSet();
          for (final x in o['paths'] as List) {
            if (have.add(x as String)) (p['paths'] as List<String>).add(x);
          }
          mark(p, id);
        case 'remove':
          final p = find(o['playlist']);
          if (p == null) continue;
          (p['paths'] as List<String>).remove(o['path']);
          mark(p, id);
        case 'order':
          final p = find(o['playlist']);
          if (p == null) continue;
          p['paths'] = _reorder(p['paths'] as List<String>, [
            for (final x in o['paths'] as List) x as String,
          ]);
          mark(p, id);
        case 'smart':
          out.add({
            'id': id,
            'name': o['name'],
            'color': o['color'],
            'created': (o['at'] as int) ~/ 1000,
            'smart': o['rule'],
            'paths': <String>[],
            'new': true,
            'waiting': [id],
          });
        case 'sort':
          final p = find(o['playlist']);
          if (p == null) continue;
          p['paths'] = _sorted(p['paths'] as List<String>, '${o['by']}');
          mark(p, id);
        case 'plain':
          final p = find(o['playlist']);
          if (p == null) continue;
          p['smart'] = null;
          mark(p, id);
        case 'remove_missing':
          final p = find(o['playlist']);
          if (p == null) continue;
          p['missing'] = 0;
          mark(p, id);
        case 'refresh' || 'extend' || 'duplicate':
          final p = find(o['playlist']);
          if (p != null) mark(p, id);
      }
    }
    return out;
  }

  /// The phone's one-shot sorts, done here too so the page shows the new
  /// order before the phone has applied it.
  List<String> _sorted(List<String> paths, String by) {
    if (by == 'reverse') return paths.reversed.toList();
    String f(String p, String k) => '${catalogue[p]?[k] ?? ''}'.toLowerCase();
    final out = [...paths];
    switch (by) {
      case 'title':
        out.sort((a, b) => f(a, 't').compareTo(f(b, 't')));
      case 'artist':
        out.sort((a, b) {
          final c = f(a, 'a').compareTo(f(b, 'a'));
          return c != 0 ? c : f(a, 'al').compareTo(f(b, 'al'));
        });
      case 'album':
        out.sort((a, b) => f(a, 'al').compareTo(f(b, 'al')));
      case 'duration':
        out.sort(
          (a, b) => ((catalogue[a]?['d'] as int?) ?? 0).compareTo(
            (catalogue[b]?['d'] as int?) ?? 0,
          ),
        );
      // 'added': the Mac doesn't know when; the phone's order arrives soon.
    }
    return out;
  }

  /// [want] first (only those still in [have]), then the rest of [have] in
  /// their order. The phone does the same.
  static List<String> _reorder(List<String> have, List<String> want) {
    final h = have.toSet();
    final seen = <String>{};
    return [
      for (final p in want)
        if (h.contains(p) && seen.add(p)) p,
      for (final p in have)
        if (!seen.contains(p)) p,
    ];
  }

  int _seconds(List paths) {
    var s = 0;
    for (final p in paths) {
      s += (catalogue[p]?['d'] as int?) ?? 0;
    }
    return s;
  }

  /// One track per album, the first [max] albums, for a playlist's cover
  /// mosaic (step 1e): `{p, a, al}`, as the page's catalogue rows.
  List<Map<String, Object?>> _artTracks(List paths, [int max = 12]) {
    final seen = <String>{};
    final out = <Map<String, Object?>>[];
    for (final p in paths) {
      final t = catalogue[p];
      if (t == null) continue;
      final al = '${t['al'] ?? ''}';
      final k = al.isEmpty || al == 'Unknown' ? '$p' : '${t['a']}\u0000$al';
      if (!seen.add(k)) continue;
      out.add({'p': p, 'a': t['a'], 'al': t['al']});
      if (out.length >= max) break;
    }
    return out;
  }

  /// For the event stream: the playlists without their tracks.
  Map<String, Object?> toJson() => {
    'known': known,
    'at': at,
    'device': device,
    'rev': rev,
    'delta': epoch.isNotEmpty,
    'seq': seq,
    'plays': plays,
    'tracks': catalogue.length,
    'pending': pending.length,
    'failures': failures,
    'playlists': [
      for (final p in _view())
        {
          'id': p['id'],
          'name': p['name'],
          'color': p['color'],
          'created': p['created'],
          'count': (p['paths'] as List).length,
          'seconds': _seconds(p['paths'] as List),
          'art': _artTracks(p['paths'] as List),
          'new': p['new'] == true,
          'deleting': p['deleting'] == true,
          'waiting': (p['waiting'] as List?)?.length ?? 0,
          'smart': p['smart'],
          'missing': p['missing'] ?? 0,
        },
    ],
  };

  /// One playlist with its tracks, as the page shows it.
  Map<String, Object?>? playlist(Object? id) {
    for (final p in _view()) {
      if ('${p['id']}' != '$id') continue;
      final waitingPaths = <String>{
        for (final o in pending)
          if (o['op'] == 'add' && o['playlist'] == p['id'])
            for (final x in o['paths'] as List) x as String,
        if (p['new'] == true) ...(p['paths'] as List<String>),
      };
      return {
        ...p,
        'paths': null,
        'tracks': [
          for (final path in p['paths'] as List<String>)
            {
              ...?catalogue[path],
              'p': path,
              if (!catalogue.containsKey(path)) 'missing': true,
              if (waitingPaths.contains(path)) 'waiting': true,
            },
        ],
        'seconds': _seconds(p['paths'] as List),
      };
    }
    return null;
  }

  /// Tracks in the phone's library matching every word of [query] (title,
  /// artist, album, file name).
  List<Map<String, Object?>> search(String query, {int limit = 60}) {
    final words = query
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return const [];
    // FTS5 trigrams narrow it down (words of three letters or more); the
    // exact check below keeps the old rule: every word is a substring.
    final long = [
      for (final w in words)
        if (w.length >= 3) '"${w.replaceAll('"', '""')}"',
    ];
    final Iterable<Map<String, Object?>> candidates = long.isEmpty
        ? catalogue.values
        : [
            for (final r in _store.db.select(
              'SELECT t.path FROM tracks_fts JOIN tracks t '
              'ON t.rowid = tracks_fts.rowid WHERE tracks_fts MATCH ? '
              'ORDER BY t.rowid',
              [long.join(' AND ')],
            ))
              ?catalogue[r['path']],
          ];
    final out = <Map<String, Object?>>[];
    for (final t in candidates) {
      final hay = '${t['t']} ${t['a']} ${t['al']} ${t['p']}'.toLowerCase();
      if (words.every(hay.contains)) {
        out.add(t);
        if (out.length >= limit) break;
      }
    }
    return out;
  }

  // ── browsing (the Library page) ─────────────────────────────────────────

  static const browseSorts = {
    'title',
    'artist',
    'album',
    'genre',
    'year',
    'added',
    'time',
    'format',
    'quality',
    'played',
  };

  /// A page of the catalogue for the Library table: tracks matching
  /// [query] (as [search]), only [artist] / [album] / [genre] when named,
  /// sorted by [sort]. `{total, rows}`.
  Map<String, Object?> browse({
    String query = '',
    String sort = 'artist',
    bool desc = false,
    String? artist,
    String? album,
    String? genre,
    int offset = 0,
    int limit = 200,
    LibraryWhere? where,
    String? filter,
  }) {
    Iterable<Map<String, Object?>> rows = query.trim().isEmpty
        ? catalogue.values
        : search(query, limit: 1 << 30);
    // Songs only this Mac holds join the phone's (Library 4.0 step 2.10).
    if (where != null && filter != 'phone_only') {
      final words = query.toLowerCase().split(RegExp(r'\s+'))
        ..removeWhere((w) => w.isEmpty);
      rows = rows.followedBy(
        where.macOnlyRows().where((t) {
          final hay = '${t['t'] ?? ''} ${t['a'] ?? ''} ${t['al'] ?? ''}'
              .toLowerCase();
          return words.every(hay.contains);
        }),
      );
    }
    if (where != null && filter != null) {
      rows = rows.where((t) => where.passes(t['p']! as String, filter));
    }
    if (artist != null) rows = rows.where((t) => t['a'] == artist);
    if (album != null) rows = rows.where((t) => t['al'] == album);
    if (genre != null) {
      final want = genre.toLowerCase();
      rows = rows.where(
        (t) => '${t['g'] ?? ''}'
            .toLowerCase()
            .split(RegExp(r'[,;/]'))
            .any((part) => part.trim() == want),
      );
    }
    final list = rows.toList();
    // When each song was last played (ms), from the phone's and this
    // Mac's play history: the Library's Played column and sort.
    final last = _lastPlayed(where);
    String low(Object? v) => '${v ?? ''}'.toLowerCase();
    int byText(String k, Map a, Map b) {
      // Untagged rows sink to the end either way.
      final x = low(a[k]), y = low(b[k]);
      if (x.isEmpty != y.isEmpty) return x.isEmpty ? 1 : -1;
      return x.compareTo(y);
    }

    int cmp(Map<String, Object?> a, Map<String, Object?> b) {
      // Never played sinks to the end, whichever way it sorts.
      if (sort == 'played') {
        final x = last[a['p']], y = last[b['p']];
        if ((x == null) != (y == null)) return x == null ? 1 : -1;
      }
      final c = switch (sort) {
        'played' => (last[a['p']] ?? 0).compareTo(last[b['p']] ?? 0),
        'title' => byText('t', a, b),
        'album' => byText('al', a, b),
        'genre' => byText('g', a, b),
        'year' => byText('y', a, b),
        'added' => ((a['ad'] as int?) ?? 0).compareTo((b['ad'] as int?) ?? 0),
        'time' => ((a['d'] as int?) ?? 0).compareTo((b['d'] as int?) ?? 0),
        'format' => byText('f', a, b),
        'quality' when where != null =>
          where
              .rank(a['p']! as String)
              .compareTo(where.rank(b['p']! as String)),
        _ => byText('a', a, b),
      };
      if (c != 0) return desc ? -c : c;
      // Then as an album plays: album, then the file (track numbers lead).
      final al = byText('al', a, b);
      if (al != 0) return al;
      return low(a['p']).compareTo(low(b['p']));
    }

    list.sort(cmp);
    final from = offset.clamp(0, list.length);
    return {
      'total': list.length,
      'seconds': list.fold<int>(0, (s, t) => s + ((t['d'] as int?) ?? 0)),
      'rows': [
        for (final t in list.sublist(
          from,
          (from + limit).clamp(from, list.length),
        ))
          {
            ...t,
            if (last[t['p']] case final at?) 'lp': at,
            if (where != null) 'w': where.column(t['p']! as String),
          },
      ],
    };
  }

  /// Path → when it was last played (ms since epoch), over every play the
  /// phone or this Mac recorded.
  Map<Object?, int> _lastPlayed(LibraryWhere? where) {
    final out = <Object?, int>{};
    void note(Object? path, num at) {
      final ms = (at * 1000).round();
      if (ms > (out[path] ?? 0)) out[path] = ms;
    }

    for (final r in _store.db.select(
      'SELECT path, MAX(at) AS last FROM plays GROUP BY path',
    )) {
      note(r['path'], r['last'] as num);
    }
    for (final r in where?.macPlays() ?? const <Map<String, Object?>>[]) {
      note(r['path'], r['at'] as num);
    }
    return out;
  }

  /// Artists, albums, or genres (`by`) with their track counts, for the
  /// Library's filter menus: `{name, count, artist?}`, by name.
  List<Map<String, Object?>> groups(String by) {
    if (by == 'genre') {
      final out = <String, Map<String, Object?>>{};
      for (final t in catalogue.values) {
        final raw = '${t['g'] ?? ''}';
        if (raw.isEmpty) continue;
        final seen = <String>{};
        for (final part in raw.split(RegExp(r'[,;/]'))) {
          final n = part.trim();
          if (n.isEmpty || !seen.add(n.toLowerCase())) continue;
          final key = n.toLowerCase();
          final g = out.putIfAbsent(key, () => {'name': n, 'count': 0});
          g['count'] = (g['count'] as int) + 1;
        }
      }
      return out.values.toList()..sort(
        (a, b) => '${a['name']}'.toLowerCase().compareTo(
          '${b['name']}'.toLowerCase(),
        ),
      );
    }
    final key = by == 'album' ? 'al' : 'a';
    final out = <String, Map<String, Object?>>{};
    for (final t in catalogue.values) {
      final n = '${t[key] ?? ''}';
      if (n.isEmpty) continue;
      final g = out.putIfAbsent(n, () => {'name': n, 'count': 0});
      g['count'] = (g['count'] as int) + 1;
      if (key == 'al') {
        final a = '${t['a'] ?? ''}';
        // An album by several artists shows as such.
        g['artist'] = g['artist'] == null || g['artist'] == a
            ? a
            : 'Various artists';
      }
    }
    return out.values.toList()..sort(
      (a, b) =>
          '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()),
    );
  }

  /// Listening over the last [days] (0 = all time), from the mirrored
  /// plays, for Home's teaser and the Listening page (3.3, steps 1c/1d).
  ///
  /// Time listened is each play's `seconds`, or the track's length for a
  /// completed play that has none. A listen is a `completed` play; a skip is
  /// any `skip…` event. Days and hours are local time. Tops are by listens,
  /// then time. `library` is the catalogue's make-up: formats, lossless
  /// share, bitrate bands and tracks added per month (the last 24).
  ///
  /// With [where], plays heard on this Mac (Library 4.0) count too, and a
  /// song only the Mac holds is described by its Library row.
  Map<String, Object?> stats({
    int days = 30,
    int top = 10,
    LibraryWhere? where,
  }) {
    final now = _now();
    final since = days <= 0
        ? 0.0
        : now.subtract(Duration(days: days)).millisecondsSinceEpoch / 1000;
    final rows = _withMac(
      _store.db.select(
        'SELECT path, at, event, seconds FROM plays WHERE at >= ? ORDER BY at',
        [since],
      ),
      where?.macPlays(since: since),
    );
    final catalogue = _catalogueWith(where);
    var seconds = 0, listens = 0, skips = 0;
    final perDay = <String, List<int>>{};
    final hours = List.filled(24, 0);
    final weekdays = List.filled(7, 0);
    final artists = <String, List<int>>{};
    final albums = <String, List<Object?>>{};
    final tracks = <String, List<int>>{};
    final genres = <String, List<int>>{};
    String two(int n) => n.toString().padLeft(2, '0');
    void bump(Map<String, List<int>> m, String k, int secs, bool listen) {
      final v = m.putIfAbsent(k, () => [0, 0]);
      if (listen) v[0]++;
      v[1] += secs;
    }

    for (final r in rows) {
      final path = r['path'] as String;
      final t = catalogue[path];
      final e = '${r['event']}';
      final listen = e == kListen;
      if (e.startsWith('skip')) skips++;
      if (listen) listens++;
      final raw = r['seconds'];
      final secs = raw is num
          ? raw.round()
          : listen
          ? ((t?['d'] as int?) ?? 0)
          : 0;
      seconds += secs;
      final at = DateTime.fromMillisecondsSinceEpoch(
        ((r['at'] as num) * 1000).round(),
      );
      final day = '${at.year}-${two(at.month)}-${two(at.day)}';
      final d = perDay.putIfAbsent(day, () => [0, 0, 0]);
      d[0] += secs;
      if (listen) d[1]++;
      if (e.startsWith('skip')) d[2]++;
      if (listen) {
        hours[at.hour]++;
        weekdays[at.weekday - 1]++;
      }
      if (!listen && secs == 0) continue;
      bump(tracks, path, secs, listen);
      if (t == null) continue;
      final a = '${t['a'] ?? ''}';
      if (a.isNotEmpty) bump(artists, a, secs, listen);
      final al = '${t['al'] ?? ''}';
      if (al.isNotEmpty && al != 'Unknown') {
        final v = albums.putIfAbsent('$a\u0000$al', () => [al, a, path, 0, 0]);
        if (listen) v[3] = (v[3] as int) + 1;
        v[4] = (v[4] as int) + secs;
      }
      final seen = <String>{};
      for (final g in '${t['g'] ?? ''}'.split(RegExp(r'[,;/]'))) {
        final n = g.trim();
        if (n.isNotEmpty && seen.add(n.toLowerCase())) {
          bump(genres, n, secs, listen);
        }
      }
    }

    int byUse(List a, List b) {
      final c = (b[0] as int).compareTo(a[0] as int);
      return c != 0 ? c : (b[1] as int).compareTo(a[1] as int);
    }

    List<Map<String, Object?>> ranked(
      Map<String, List<int>> m,
      Map<String, Object?> Function(String k, List<int> v) row,
    ) {
      final list = m.entries.toList()..sort((x, y) => byUse(x.value, y.value));
      return [for (final e in list.take(top)) row(e.key, e.value)];
    }

    final albumList = albums.values.toList()
      ..sort((x, y) => byUse([x[3], x[4]], [y[3], y[4]]));

    // The library's make-up.
    final formats = <String, int>{};
    final bands = <String, int>{};
    final added = <String, int>{};
    var lossless = 0;
    const losslessFormats = {'flac', 'alac', 'wav', 'aiff', 'aif', 'ape', 'wv'};
    for (final t in catalogue.values) {
      final f = '${t['f'] ?? ''}'.toLowerCase();
      formats[f.isEmpty ? 'other' : f] =
          (formats[f.isEmpty ? 'other' : f] ?? 0) + 1;
      if (losslessFormats.contains(f)) lossless++;
      final br = t['br'];
      if (br is num && br > 0) {
        final kbps = br > 10000 ? br / 1000 : br;
        final band = kbps >= 1400
            ? 'hi-res'
            : kbps >= 700
            ? 'lossless'
            : kbps >= 256
            ? '256+'
            : kbps >= 192
            ? '192–255'
            : '<192';
        bands[band] = (bands[band] ?? 0) + 1;
      }
      final ad = t['ad'];
      if (ad is num && ad > 0) {
        final at = DateTime.fromMillisecondsSinceEpoch((ad * 1000).round());
        final m = '${at.year}-${two(at.month)}';
        added[m] = (added[m] ?? 0) + 1;
      }
    }
    final months = added.keys.toList()..sort();

    // The window before this one, for "vs the 30 days before".
    Map<String, int>? prev;
    if (days > 0) {
      final from =
          now.subtract(Duration(days: days * 2)).millisecondsSinceEpoch / 1000;
      var ps = 0, pl = 0;
      for (final r in _withMac(
        _store.db.select(
          'SELECT path, at, event, seconds FROM plays WHERE at >= ? AND at < ?',
          [from, since],
        ),
        where?.macPlays(since: from, until: since),
      )) {
        final listen = '${r['event']}' == kListen;
        if (listen) pl++;
        final raw = r['seconds'];
        ps += raw is num
            ? raw.round()
            : listen
            ? ((catalogue[r['path']]?['d'] as int?) ?? 0)
            : 0;
      }
      prev = {'seconds': ps, 'listens': pl};
    }

    return {
      'days': days,
      'seconds': seconds,
      'listens': listens,
      'skips': skips,
      'plays': rows.length,
      'tracksPlayed': tracks.length,
      'artistsPlayed': artists.length,
      'first': rows.isEmpty ? null : rows.first['at'],
      'prev': prev,
      'perDay': [
        for (final e
            in (perDay.entries.toList()
              ..sort((a, b) => a.key.compareTo(b.key))))
          {'day': e.key, 's': e.value[0], 'n': e.value[1], 'k': e.value[2]},
      ],
      'hours': hours,
      'weekdays': weekdays,
      'topArtists': ranked(
        artists,
        (k, v) => {'name': k, 'n': v[0], 's': v[1]},
      ),
      'topAlbums': [
        for (final v in albumList.take(top))
          {'name': v[0], 'artist': v[1], 'p': v[2], 'n': v[3], 's': v[4]},
      ],
      'topTracks': ranked(
        tracks,
        (k, v) => {...?catalogue[k], 'p': k, 'n': v[0], 's': v[1]},
      ),
      'topGenres': ranked(genres, (k, v) => {'name': k, 'n': v[0], 's': v[1]}),
      'library': {
        'tracks': catalogue.length,
        'lossless': lossless,
        'formats': formats,
        'bitrates': bands,
        'added': [
          for (final m in months.skip(
            months.length > 24 ? months.length - 24 : 0,
          ))
            {'month': m, 'n': added[m]},
        ],
      },
    };
  }

  /// The phone's play history, newest first, with each track's catalogue
  /// row: `{p, t, a, al, d, f, at (ms), e, s?}`. [top] instead lists the
  /// most played tracks of the last [days]: `{..., n, last}`.
  Map<String, Object?> history({
    bool top = false,
    int days = 30,
    int limit = 200,
    LibraryWhere? where,
  }) {
    final db = _store.db;
    final catalogue = _catalogueWith(where);
    Map<String, Object?> row(String path) => {
      ...?catalogue[path],
      'p': path,
      if (!catalogue.containsKey(path)) 'missing': true,
    };
    if (top) {
      final since = days <= 0
          ? 0.0
          : _now().subtract(Duration(days: days)).millisecondsSinceEpoch / 1000;
      final byPath = <String, List<num>>{};
      for (final r in db.select(
        "SELECT path, COUNT(*) AS n, MAX(at) AS last FROM plays "
        "WHERE at >= ? AND event = '$kListen' GROUP BY path",
        [since],
      )) {
        byPath[r['path'] as String] = [r['n'] as int, r['last'] as num];
      }
      for (final r in where?.macPlays(since: since) ?? const []) {
        if (r['event'] != kListen) continue;
        final v = byPath.putIfAbsent(r['path'] as String, () => [0, 0]);
        v[0] += 1;
        if ((r['at'] as num) > v[1]) v[1] = r['at'] as num;
      }
      final ranked = byPath.entries.toList()
        ..sort((a, b) {
          final c = b.value[0].compareTo(a.value[0]);
          return c != 0 ? c : b.value[1].compareTo(a.value[1]);
        });
      return {
        'rows': [
          for (final e in ranked.take(limit))
            {
              ...row(e.key),
              'n': e.value[0],
              'last': (e.value[1] * 1000).round(),
            },
        ],
      };
    }
    final recent = _withMac(
      db.select(
        'SELECT path, at, event, seconds FROM plays '
        'ORDER BY at DESC, id DESC LIMIT ?',
        [limit],
      ).reversed,
      where?.macPlays(),
    ).reversed.take(limit);
    return {
      'rows': [
        for (final r in recent)
          {
            ...row(r['path'] as String),
            'at': ((r['at'] as num) * 1000).round(),
            'e': r['event'],
            if (r['seconds'] case final num s) 's': s.round(),
          },
      ],
    };
  }

  /// [phone] plays (oldest first, or newest first) with [mac]'s merged in,
  /// oldest first.
  static List<Map<String, Object?>> _withMac(
    Iterable<Map<String, Object?>> phone,
    List<Map<String, Object?>>? mac,
  ) {
    final all = [
      for (final r in phone)
        {
          'path': r['path'],
          'at': r['at'],
          'event': r['event'],
          'seconds': r['seconds'],
        },
      ...?mac,
    ];
    // Stable (by position on ties), so same-second plays keep their order.
    final order = List.generate(all.length, (i) => i)
      ..sort((i, j) {
        final c = (all[i]['at'] as num).compareTo(all[j]['at'] as num);
        return c != 0 ? c : i - j;
      });
    return [for (final i in order) all[i]];
  }

  /// The phone's catalogue, plus songs only this Mac holds.
  Map<String, Map<String, Object?>> _catalogueWith(LibraryWhere? where) {
    if (where == null) return catalogue;
    final mac = where.macOnlyRows();
    if (mac.isEmpty) return catalogue;
    return {...catalogue, for (final r in mac) r['p'] as String: r};
  }

  /// What the phone pulls.
  List<Map<String, Object?>> get wire => [
    for (final o in pending)
      {
        for (final e in o.entries)
          if (e.key != 'at') e.key: e.value,
      },
  ];
}
