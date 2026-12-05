import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import 'catalogue.dart';
import 'sync_schema.dart';

export 'sync_schema.dart'
    show
        kSyncDefaultLimit,
        songSyncFields,
        fileSyncFields,
        locationSyncFields,
        playlistSyncFields,
        featureSyncFields;

/// One change, as it is kept and as it travels (see sync_schema.dart).
class SyncRow {
  const SyncRow({
    required this.origin,
    required this.seq,
    required this.entity,
    required this.key,
    required this.field,
    required this.value,
    required this.clock,
  });

  factory SyncRow.fromJson(Map<String, Object?> j) => SyncRow(
    origin: j['o'] as String,
    seq: (j['s'] as num).toInt(),
    entity: j['e'] as String,
    key: j['k'] as String,
    field: j['f'] as String,
    value: j['v'] as String?,
    clock: j['c'] as String,
  );

  final String origin;
  final int seq;
  final String entity, key, field;

  /// JSON text of the new value (null: none).
  final String? value;
  final String clock;

  Map<String, Object?> toJson() => {
    'o': origin,
    's': seq,
    'e': entity,
    'k': key,
    'f': field,
    'v': value,
    'c': clock,
  };

  @override
  String toString() => '$origin#$seq $entity/$key/$field=$value @$clock';
}

class _Cell {
  const _Cell(this.value, this.clock, this.origin);
  final Object? value;
  final String clock, origin;
}

/// The sync engine of a catalogue: capture is by the triggers of
/// sync_schema.dart; this applies other devices' changes, and says what a
/// device has not seen yet. It moves no bytes: a transport (the link) calls
/// [vector], [pull], [apply] and [mergeVector].
///
/// A device pulls from a peer like this: send [vector]; the peer answers
/// [pull]`(vector)`, a page; [apply] it (one transaction); ask again with the
/// new [vector] until a page comes back short; then [mergeVector] the peer's.
class SyncEngine implements SyncHooks {
  SyncEngine._(this.cat, this.deviceUid);

  final Catalogue cat;
  @override
  final String deviceUid;
  Database get db => cat.db;

  /// Starts sync on [cat]: its device uid (made once, or [deviceUid]), the
  /// clock, the capture triggers, and, the first time, the log of what is
  /// there already. Safe to call on every start.
  static SyncEngine attach(
    Catalogue cat, {
    String? deviceUid,
    int? backfillFloorMs,
  }) {
    final db = cat.db;
    createSyncTables(db);
    String? state(String k) {
      final r = db.select('SELECT v FROM sync_state WHERE k = ?', [k]);
      return r.isEmpty ? null : '${r.first['v']}';
    }

    final had = state('device');
    final uid = had ?? deviceUid ?? cat.newUid();
    if (had != null && deviceUid != null && had != deviceUid) {
      throw StateError('This database already syncs as device $had');
    }
    void init(String k, Object v) => db.execute(
      'INSERT OR IGNORE INTO sync_state (k, v) VALUES (?, ?)',
      [k, v],
    );
    init('device', uid);
    init('applying', 0);
    init('wall', 0);
    init('ctr', 0);
    init('seq', 0);
    final e = SyncEngine._(cat, uid);
    installSyncTriggers(db);
    if (state('backfilled') == null) {
      db.execute('BEGIN');
      try {
        e._backfill();
        db.execute(
          "INSERT OR REPLACE INTO sync_state (k, v) VALUES ('backfilled', 1)",
        );
        db.execute('COMMIT');
      } catch (_) {
        db.execute('ROLLBACK');
        rethrow;
      }
    }
    cat.sync = e;
    return e;
  }

  // ── Clock, numbers, vector ──

  int _int(String k) =>
      db.select('SELECT v FROM sync_state WHERE k = ?', [k]).first['v'] as int;

  void _set(String k, Object v) =>
      db.execute('UPDATE sync_state SET v = ? WHERE k = ?', [v, k]);

  /// A clock that is later than every one this device has made or seen.
  String clock() {
    db.execute(syncTickSql.replaceAll(RegExp(r'\s+'), ' '));
    final r = db.select('SELECT $syncClockSql AS c');
    return r.first['c'] as String;
  }

  /// What this device has seen of each origin: the highest number.
  Map<String, int> vector() {
    final out = <String, int>{
      for (final r in db.select('SELECT origin, seq FROM sync_vector'))
        r['origin'] as String: r['seq'] as int,
    };
    final own = _int('seq');
    if (own > 0) out[deviceUid] = own;
    return out;
  }

  /// After a peer's whole answer was applied: everything it had seen is seen
  /// here too (what it kept out was out of date).
  void mergeVector(Map<String, int> theirs) {
    for (final e in theirs.entries) {
      if (e.key == deviceUid) continue;
      db.execute(
        'INSERT INTO sync_vector (origin, seq) VALUES (?, ?) '
        'ON CONFLICT (origin) DO UPDATE SET seq = MAX(seq, excluded.seq)',
        [e.key, e.value],
      );
    }
  }

  /// Up to [limit] changes the holder of [theirs] has not seen, in the order
  /// they came to this log (so each row's causes come before it, except where
  /// a newer change moved a row to the end: the receiver waits for those).
  List<SyncRow> pull(Map<String, int> theirs, {int limit = kSyncDefaultLimit}) {
    return [
      for (final r in db.select(
        'WITH v AS (SELECT key AS origin, value AS seq FROM json_each(?)) '
        'SELECT l.* FROM sync_log l LEFT JOIN v ON v.origin = l.origin '
        'WHERE l.seq > COALESCE(v.seq, 0) ORDER BY l.id LIMIT ?',
        [jsonEncode(theirs), limit],
      ))
        SyncRow(
          origin: r['origin'] as String,
          seq: r['seq'] as int,
          entity: r['entity'] as String,
          key: r['key'] as String,
          field: r['field'] as String,
          value: r['value'] as String?,
          clock: r['clock'] as String,
        ),
    ];
  }

  // ── Applying ──

  /// Applies changes from another device, in one transaction. Rows of this
  /// device's own are skipped; a row older than what is kept is only
  /// counted as seen. What a row points at but has not arrived waits.
  void apply(List<SyncRow> rows) {
    db.execute('SAVEPOINT sync_apply');
    try {
      _set('applying', 1);
      final dirty = <String, Set<String>>{};
      for (final r in rows) {
        if (r.origin == deviceUid) continue;
        db.execute(
          'INSERT INTO sync_vector (origin, seq) VALUES (?, ?) '
          'ON CONFLICT (origin) DO UPDATE SET seq = MAX(seq, excluded.seq)',
          [r.origin, r.seq],
        );
        _see(r.clock);
        final have = db.select(
          'SELECT clock FROM sync_log WHERE entity = ? AND key = ? AND field = ?',
          [r.entity, r.key, r.field],
        );
        if (have.isNotEmpty &&
            (have.first['clock'] as String).compareTo(r.clock) >= 0) {
          continue;
        }
        db.execute(
          'INSERT OR REPLACE INTO sync_log '
          '(origin, seq, entity, key, field, value, clock) '
          'VALUES (?, ?, ?, ?, ?, ?, ?)',
          [r.origin, r.seq, r.entity, r.key, r.field, r.value, r.clock],
        );
        (dirty[r.entity] ??= {}).add(r.key);
      }
      _materialize(dirty);
      _set('applying', 0);
      db.execute('RELEASE sync_apply');
    } catch (_) {
      db.execute('ROLLBACK TO sync_apply');
      db.execute('RELEASE sync_apply');
      rethrow;
    }
  }

  /// The clock moves past one seen.
  void _see(String clock) {
    final p = clock.split('-');
    if (p.length < 3) return;
    final w = int.tryParse(p[0]), c = int.tryParse(p[1], radix: 16);
    if (w == null || c == null) return;
    final wall = _int('wall'), ctr = _int('ctr');
    if (w > wall) {
      _set('wall', w);
      _set('ctr', c);
    } else if (w == wall && c > ctr) {
      _set('ctr', c);
    }
  }

  // ── Reading the log ──

  Map<String, _Cell> _cells(String entity, String key) => {
    for (final r in db.select(
      'SELECT origin, field, value, clock FROM sync_log '
      'WHERE entity = ? AND key = ?',
      [entity, key],
    ))
      r['field'] as String: _Cell(
        r['value'] == null ? null : jsonDecode(r['value'] as String),
        r['clock'] as String,
        r['origin'] as String,
      ),
  };

  // ── Merged songs ──

  /// Songs merged into each other: sets of uids; the survivor of a set is
  /// its smallest.
  _Merges _merges() => _Merges([
    for (final r in db.select(
      "SELECT key FROM sync_log WHERE entity = 'merge'",
    ))
      (r['key'] as String).split('|'),
  ]);

  // ── Materializing ──

  /// Brings the tables to what the log says for the rows in [dirty].
  void _materialize(Map<String, Set<String>> dirty) {
    final merges = _merges();
    final songs = <String>{...?dirty['song']};
    for (final k in dirty['merge'] ?? const <String>{}) {
      songs.addAll(k.split('|'));
    }
    for (final k in dirty['location'] ?? const <String>{}) {
      _readable(() => _location(k));
    }
    for (final k in dirty['playlist'] ?? const <String>{}) {
      _readable(() => _playlist(k));
    }
    final comps = <String>{};
    for (final u in songs) {
      final c = merges.of(u);
      if (comps.add(c.first)) _readable(() => _song(c, merges));
    }
    // What waited for what just arrived.
    final arrived = <String>{
      ...?dirty['location'],
      ...?dirty['playlist'],
      for (final u in songs) ...merges.of(u),
    };
    final again = <(String, String)>{};
    for (final ref in arrived) {
      for (final r in db.select(
        'SELECT entity, key FROM sync_pending WHERE ref = ?',
        [ref],
      )) {
        again.add((r['entity'] as String, r['key'] as String));
      }
    }
    // A song set whose members were folded has its analysis again.
    for (final c in comps) {
      _features(merges.of(c).first, merges);
    }
    for (final e in ['file', 'play', 'entry', 'features']) {
      for (final k in {
        ...?dirty[e],
        for (final (en, k) in again)
          if (en == e) k,
      }) {
        _readable(() => _dependent(e, k, merges));
      }
    }
  }

  /// A row this version cannot read (a newer one's, or a damaged one) is
  /// left alone: it must not stop the rest.
  void _readable(void Function() body) {
    try {
      body();
    } on FormatException {
      return;
    } on RangeError {
      return;
    } on TypeError {
      return;
    }
  }

  void _location(String uid) {
    final c = _cells('location', uid);
    final create = c[''];
    if (create == null) return;
    final base = Map<String, Object?>.from(create.value as Map);
    for (final f in locationSyncFields) {
      final cell = c[f];
      if (cell != null && cell.clock.compareTo(create.clock) > 0) {
        base[f] = cell.value;
      }
    }
    final id = db.select('SELECT id FROM locations WHERE uid = ?', [uid]);
    if (id.isEmpty) {
      db.execute(
        'INSERT INTO locations (uid, kind, name, device, last_seen) '
        'VALUES (?, ?, ?, ?, ?)',
        [uid, base['kind'], base['name'], base['device'], Catalogue.now()],
      );
    } else {
      db.execute(
        'UPDATE locations SET kind = ?, name = ?, device = ? WHERE uid = ?',
        [base['kind'], base['name'], base['device'], uid],
      );
    }
  }

  /// The song set [comp] (merged songs, or one): its row is what the log
  /// says, or gone if any of it was deleted.
  void _song(List<String> comp, _Merges merges) {
    final cells = {for (final u in comp) u: _cells('song', u)};
    final localRows = [
      for (final r in db.select(
        'SELECT id, uid FROM songs WHERE uid IN '
        '(${List.filled(comp.length, '?').join(',')}) ORDER BY uid',
        comp,
      ))
        (id: r['id'] as int, uid: r['uid'] as String),
    ];
    if (cells.values.any((c) => c.containsKey('!'))) {
      for (final r in localRows) {
        cat.removeSong(r.id);
      }
      return;
    }
    final created = [
      for (final u in comp)
        if (cells[u]!.containsKey('')) u,
    ];
    if (created.isEmpty) return;
    final target = created.first; // comp is sorted
    // The row that stays: the target's, else the smallest of the others'
    // (renamed), else a new one.
    int? row;
    for (final r in localRows) {
      if (r.uid == target) row = r.id;
    }
    if (row == null && localRows.isNotEmpty) {
      row = localRows.first.id;
      db.execute('UPDATE songs SET uid = ? WHERE id = ?', [target, row]);
    }
    for (final r in localRows) {
      if (r.id != row) cat.moveSongInto(row!, r.id);
    }
    // Each field: the newest of the song's creation and edits, over all the
    // songs that are one.
    final fields = <String, _Cell>{};
    for (final u in comp) {
      final c = cells[u]!;
      final create = c[''];
      if (create != null) {
        (create.value as Map).forEach((k, v) {
          final cur = fields[k];
          if (cur == null || create.clock.compareTo(cur.clock) > 0) {
            fields[k as String] = _Cell(v, create.clock, create.origin);
          }
        });
      }
      for (final f in songSyncFields) {
        final cell = c[f];
        if (cell == null) continue;
        final cur = fields[f];
        if (cur == null || cell.clock.compareTo(cur.clock) > 0)
          fields[f] = cell;
      }
    }
    final meta = {for (final f in Catalogue.songFields) f: fields[f]?.value};
    final duration = (fields['duration']?.value as num?)?.toDouble();
    final createdAt = (fields['created']?.value as num?)?.toDouble();
    if (row == null) {
      cat.insertSyncedSong(
        target,
        meta,
        duration: duration,
        created: createdAt,
      );
    } else {
      final cur = cat.song(row)!;
      final changes = <String, Object?>{};
      for (final f in Catalogue.songFields) {
        if (cur[f]?.toString() != meta[f]?.toString()) changes[f] = meta[f];
      }
      if (changes.isNotEmpty) {
        // The newest change's origin is the author.
        final who = [
          for (final f in changes.keys)
            if (fields[f] != null) fields[f]!,
        ]..sort((a, b) => b.clock.compareTo(a.clock));
        cat.applySyncedFields(
          row,
          changes,
          author: who.isEmpty ? 'sync' : 'sync:${_short(who.first.origin)}',
        );
      }
      if ((cur['duration'] as num?)?.toDouble() != duration &&
          duration != null) {
        db.execute('UPDATE songs SET duration = ? WHERE id = ?', [
          duration,
          row,
        ]);
      }
    }
  }

  /// The local row a song uid stands for: its set's one row; null if none
  /// yet; [dead] when the song was deleted.
  ({int? id, bool dead}) _localSong(String uid, _Merges merges) {
    final comp = merges.of(uid);
    for (final u in comp) {
      if (db.select(
        "SELECT 1 FROM sync_log WHERE entity = 'song' AND key = ? AND field = '!'",
        [u],
      ).isNotEmpty) {
        return (id: null, dead: true);
      }
    }
    final r = db.select(
      'SELECT id FROM songs WHERE uid IN (${List.filled(comp.length, '?').join(',')})',
      comp,
    );
    return (id: r.isEmpty ? null : r.first['id'] as int, dead: false);
  }

  void _wait(String entity, String key, String ref) => db.execute(
    'INSERT OR IGNORE INTO sync_pending (entity, key, ref) VALUES (?, ?, ?)',
    [entity, key, ref],
  );

  void _dependent(String entity, String key, _Merges merges) {
    db.execute('DELETE FROM sync_pending WHERE entity = ? AND key = ?', [
      entity,
      key,
    ]);
    switch (entity) {
      case 'file':
        _file(key, merges);
      case 'play':
        _play(key, merges);
      case 'entry':
        _entry(key, merges);
      case 'features':
        _features(key, merges);
    }
  }

  /// A row's fields: its creation, then each field edited after it.
  Map<String, Object?>? _fieldsOf(Map<String, _Cell> c, List<String> names) {
    final create = c[''];
    if (create == null) return null;
    final base = Map<String, Object?>.from(create.value as Map);
    for (final f in names) {
      final cell = c[f];
      if (cell != null && cell.clock.compareTo(create.clock) > 0) {
        base[f] = cell.value;
      }
    }
    return base;
  }

  void _playlist(String uid) {
    final c = _cells('playlist', uid);
    final id = db.select('SELECT id FROM playlists WHERE uid = ?', [uid]);
    if (c.containsKey('!')) {
      if (id.isNotEmpty) {
        db.execute('DELETE FROM playlists WHERE id = ?', [id.first['id']]);
      }
      return;
    }
    final f = _fieldsOf(c, playlistSyncFields);
    if (f == null) return;
    if (id.isEmpty) {
      db.execute(
        'INSERT INTO playlists (uid, name, color, smart, created) '
        'VALUES (?, ?, ?, ?, ?)',
        [uid, f['name'], f['color'], f['smart'], f['created']],
      );
    } else {
      db.execute(
        'UPDATE playlists SET name = ?, color = ?, smart = ?, created = ? '
        'WHERE id = ?',
        [f['name'], f['color'], f['smart'], f['created'], id.first['id']],
      );
    }
  }

  void _entry(String uid, _Merges merges) {
    final c = _cells('entry', uid);
    final have = db.select('SELECT id FROM playlist_entries WHERE uid = ?', [
      uid,
    ]);
    void drop() {
      if (have.isNotEmpty) {
        db.execute('DELETE FROM playlist_entries WHERE id = ?', [
          have.first['id'],
        ]);
      }
    }

    if (c.containsKey('!')) return drop();
    final f = _fieldsOf(c, const ['position']);
    if (f == null) return;
    final plUid = f['playlist'] as String, songUid = f['song'] as String;
    if (db.select(
      "SELECT 1 FROM sync_log WHERE entity = 'playlist' AND key = ? AND field = '!'",
      [plUid],
    ).isNotEmpty) {
      return drop();
    }
    final pl = db.select('SELECT id FROM playlists WHERE uid = ?', [plUid]);
    if (pl.isEmpty) {
      _wait('entry', uid, plUid);
      return;
    }
    final s = _localSong(songUid, merges);
    if (s.dead) return drop();
    if (s.id == null) {
      _wait('entry', uid, songUid);
      return;
    }
    if (have.isEmpty) {
      db.execute(
        'INSERT INTO playlist_entries (uid, playlist_id, song_id, position) '
        'VALUES (?, ?, ?, ?)',
        [uid, pl.first['id'], s.id, f['position']],
      );
    } else {
      db.execute(
        'UPDATE playlist_entries SET song_id = ?, position = ? WHERE id = ?',
        [s.id, f['position'], have.first['id']],
      );
    }
  }

  /// The newest analysis of a song set (its `record` rows, whichever uid
  /// they were made under).
  void _features(String uid, _Merges merges) {
    final comp = merges.of(uid);
    _Cell? best;
    for (final u in comp) {
      final cell = _cells('features', u)['record'];
      if (cell != null &&
          (best == null || cell.clock.compareTo(best.clock) > 0)) {
        best = cell;
      }
    }
    if (best == null) return;
    final s = _localSong(uid, merges);
    if (s.dead) return;
    if (s.id == null) {
      _wait('features', uid, uid);
      return;
    }
    final r = best.value as Map;
    db.execute(
      'INSERT OR REPLACE INTO song_features (song_id, version, codec, bpm, '
      'energy, brightness, rolloff, beat_strength, spectral_flatness, '
      'spectral_contrast, key_index, timbre, analysed) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        s.id,
        r['version'],
        r['codec'],
        r['bpm'],
        r['energy'],
        r['brightness'],
        r['rolloff'],
        r['beat_strength'],
        r['spectral_flatness'],
        r['spectral_contrast'],
        r['key_index'],
        (r['timbre'] ?? '') == '' ? null : _unhex(r['timbre'] as String),
        r['analysed'],
      ],
    );
  }

  void _file(String key, _Merges merges) {
    final cut = key.indexOf('|');
    final locUid = key.substring(0, cut), path = key.substring(cut + 1);
    final c = _cells('file', key);
    final create = c[''], gone = c['!'];
    final loc = db.select('SELECT id FROM locations WHERE uid = ?', [locUid]);
    if (loc.isEmpty) {
      _wait('file', key, locUid);
      return;
    }
    final locId = loc.first['id'] as int;
    final live =
        create != null &&
        (gone == null || create.clock.compareTo(gone.clock) > 0);
    if (!live) {
      db.execute('DELETE FROM files WHERE location_id = ? AND path = ?', [
        locId,
        path,
      ]);
      return;
    }
    final base = Map<String, Object?>.from(create.value as Map);
    for (final f in ['song', ...fileSyncFields]) {
      final cell = c[f];
      if (cell != null && cell.clock.compareTo(create.clock) > 0) {
        base[f] = cell.value;
      }
    }
    final song = base['song'] as String;
    final s = _localSong(song, merges);
    if (s.dead) {
      db.execute('DELETE FROM files WHERE location_id = ? AND path = ?', [
        locId,
        path,
      ]);
      return;
    }
    if (s.id == null) {
      _wait('file', key, song);
      return;
    }
    cat.mirrorFile(
      locId,
      path,
      s.id!,
      facts: FileFacts(
        codec: base['codec'] as String?,
        bitrate: (base['bitrate'] as num?)?.toInt(),
        sampleRate: (base['sample_rate'] as num?)?.toInt(),
        bitDepth: (base['bit_depth'] as num?)?.toInt(),
        channels: (base['channels'] as num?)?.toInt(),
        size: (base['size'] as num?)?.toInt(),
        duration: (base['duration'] as num?)?.toDouble(),
        fingerprint: base['fingerprint'] as String?,
      ),
      added: (base['added'] as num?)?.toDouble(),
    );
  }

  void _play(String key, _Merges merges) {
    final c = _cells('play', key)[''];
    if (c == null) return;
    // device | song uid | ms | event; a uid has no '|'.
    final p = key.split('|');
    final device = p[0], songUid = p[1], ms = int.parse(p[2]), event = p[3];
    if (device == deviceUid) return; // ours: it is in the table already
    final s = _localSong(songUid, merges);
    if (s.dead) return;
    if (s.id == null) {
      _wait('play', key, songUid);
      return;
    }
    final v = c.value as Map;
    db.execute(
      'INSERT OR IGNORE INTO plays (song_id, at, event, seconds, source, device) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [s.id, ms / 1000, event, v['seconds'], v['source'], device],
    );
  }

  // ── What the triggers can't see: a merge made here ──

  @override
  void mergeStarting(String dropUid) =>
      db.execute('INSERT OR IGNORE INTO sync_hint (uid) VALUES (?)', [dropUid]);

  @override
  void mergeDone({
    required String dropUid,
    required String keepUid,
    required int keepId,
  }) {
    db.execute('DELETE FROM sync_hint WHERE uid = ?', [dropUid]);
    // The smaller uid is the song; the row that stays takes it.
    final survivor = dropUid.compareTo(keepUid) < 0 ? dropUid : keepUid;
    final other = survivor == dropUid ? keepUid : dropUid;
    if (survivor != keepUid) {
      db.execute('UPDATE songs SET uid = ? WHERE id = ?', [survivor, keepId]);
    }
    db.execute(syncTickSql);
    var i = 0;
    String log(
      String entity,
      String key,
      String field,
      String value, {
      String from = '',
    }) =>
        'INSERT OR REPLACE INTO sync_log (origin, seq, entity, key, field, value, clock) '
        "SELECT (SELECT v FROM sync_state WHERE k = 'device'), "
        "(SELECT v FROM sync_state WHERE k = 'seq') + ${++i}, "
        "'$entity', $key, '$field', $value, $syncClockSql $from";
    db.execute(log('merge', "'$other|$survivor'", '', "'{}'"));
    // The merged song says what it is now, as newer than anything either had,
    // so another device that merges the same two gets the same fields.
    for (final f in songSyncFields) {
      db.execute(
        log(
          'song',
          's.uid',
          f,
          'json_quote(s.$f)',
          from: 'FROM songs s WHERE s.id = ?',
        ),
        [keepId],
      );
    }
    db.execute("UPDATE sync_state SET v = v + $i WHERE k = 'seq'");
    // The merged song has the newest analysis either had, as every other
    // device will make it.
    _set('applying', 1);
    try {
      _features(survivor, _merges());
    } finally {
      _set('applying', 0);
    }
  }

  // ── The log of what is already there ──

  /// The first time: a creation for everything this device writes, dated
  /// by the row's own times (so a device that edited a song later wins).
  void _backfill() {
    final dev = deviceUid;
    // Locations this device holds: the phone's own; a Mac's folders and drives.
    db.execute(
      'UPDATE locations SET device = ? WHERE device IS NULL AND '
      "(kind IN ('folder', 'drive') OR uid = (SELECT value FROM catalogue_meta WHERE key = 'self_location'))",
      [dev],
    );
    var seq = _int('seq');
    var maxMs = 0;
    String stamp(num? seconds) {
      final ms = ((seconds ?? 0) * 1000).round();
      if (ms > maxMs) maxMs = ms;
      return '${ms.toString().padLeft(13, '0')}-0000-$dev';
    }

    final ins = db.prepare(
      'INSERT OR REPLACE INTO sync_log (origin, seq, entity, key, field, value, clock) '
      'VALUES (?, ?, ?, ?, ?, ?, ?)',
    );
    void put(String entity, String key, Object? value, String clock) =>
        ins.execute([dev, ++seq, entity, key, '', jsonEncode(value), clock]);
    try {
      for (final r in db.select('SELECT * FROM locations WHERE device = ?', [
        dev,
      ])) {
        put('location', r['uid'] as String, {
          for (final f in locationSyncFields) f: r[f],
        }, stamp(0));
      }
      for (final r in db.select('SELECT * FROM songs')) {
        put('song', r['uid'] as String, {
          for (final f in [...songSyncFields, 'created']) f: r[f],
        }, stamp(r['updated'] as num?));
      }
      for (final r in db.select(
        'SELECT f.*, l.uid AS luid, s.uid AS suid FROM files f '
        'JOIN locations l ON l.id = f.location_id '
        'JOIN songs s ON s.id = f.song_id WHERE l.device = ?',
        [dev],
      )) {
        put('file', '${r['luid']}|${r['path']}', {
          'song': r['suid'],
          for (final f in fileSyncFields) f: r[f],
        }, stamp(r['added'] as num?));
      }
      for (final r in db.select('SELECT * FROM playlists')) {
        put('playlist', r['uid'] as String, {
          for (final f in playlistSyncFields) f: r[f],
        }, stamp(r['created'] as num?));
      }
      for (final r in db.select(
        'SELECT e.uid, e.position, p.uid AS puid, p.created AS pcreated, '
        's.uid AS suid FROM playlist_entries e '
        'JOIN playlists p ON p.id = e.playlist_id '
        'JOIN songs s ON s.id = e.song_id',
      )) {
        put('entry', r['uid'] as String, {
          'playlist': r['puid'],
          'song': r['suid'],
          'position': r['position'],
        }, stamp(r['pcreated'] as num?));
      }
      for (final r in db.select(
        'SELECT f.*, s.uid AS suid FROM song_features f JOIN songs s ON s.id = f.song_id',
      )) {
        ins.execute([
          dev,
          ++seq,
          'features',
          r['suid'],
          'record',
          jsonEncode({
            for (final f in featureSyncFields) f: r[f],
            'timbre': r['timbre'] is Uint8List
                ? _hex(r['timbre'] as Uint8List)
                : null,
          }),
          stamp(r['analysed'] as num?),
        ]);
      }
      for (final r in db.select(
        'SELECT p.*, s.uid AS suid FROM plays p JOIN songs s ON s.id = p.song_id',
      )) {
        final d = (r['device'] as String?) ?? '';
        put(
          'play',
          '${d.isEmpty ? dev : d}|${r['suid']}|${((r['at'] as num) * 1000).round()}|${r['event']}',
          {'seconds': r['seconds'], 'source': r['source']},
          stamp(r['at'] as num?),
        );
      }
    } finally {
      ins.close();
    }
    _set('seq', seq);
    final now = db.select('SELECT $syncNowSql AS n').first['n'] as int;
    _set('wall', maxMs > now ? maxMs : now);
  }
}

/// Songs that are one: each set sorted, its first the survivor.
class _Merges {
  _Merges(List<List<String>> edges) {
    String find(String x) {
      var r = x;
      while (_parent[r] != null && _parent[r] != r) {
        r = _parent[r]!;
      }
      return r;
    }

    for (final e in edges) {
      for (final u in e) {
        _parent.putIfAbsent(u, () => u);
      }
      for (var i = 1; i < e.length; i++) {
        final a = find(e[0]), b = find(e[i]);
        if (a != b)
          _parent[a.compareTo(b) < 0 ? b : a] = a.compareTo(b) < 0 ? a : b;
      }
    }
    final by = <String, List<String>>{};
    for (final u in _parent.keys) {
      (by[find(u)] ??= []).add(u);
    }
    for (final l in by.values) {
      l.sort();
      for (final u in l) {
        _of[u] = l;
      }
    }
  }

  final _parent = <String, String>{};
  final _of = <String, List<String>>{};

  /// The set [uid] is in (itself, if not merged), sorted.
  List<String> of(String uid) => _of[uid] ?? [uid];
}

String _short(String uid) => uid.length > 8 ? uid.substring(0, 8) : uid;

Uint8List _unhex(String h) => Uint8List.fromList([
  for (var i = 0; i + 1 < h.length; i += 2)
    int.parse(h.substring(i, i + 2), radix: 16),
]);

String _hex(Uint8List b) => [
  for (final x in b) x.toRadixString(16).padLeft(2, '0'),
].join().toUpperCase();
