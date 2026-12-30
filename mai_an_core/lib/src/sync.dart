import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import 'catalogue.dart';
import 'download_history.dart';
import 'download_jobs.dart';
import 'entities.dart';
import 'lyrics.dart';
import 'safe_path.dart';
import 'sync_schema.dart';
import 'write_tx.dart';

export 'sync_schema.dart'
    show
        kSyncDefaultLimit,
        kSyncPageChars,
        songSyncFields,
        fileSyncFields,
        locationSyncFields,
        playlistSyncFields,
        featureSyncFields,
        artistSyncFields,
        albumSyncFields,
        aliasSyncFields,
        artworkSyncFields,
        deviceSyncFields;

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

/// A database that came back from a copy (a restored backup) must not go on
/// as the device it was: the others saw numbers from it that the copy never
/// made, so what it wrote now would reuse them and be skipped. It becomes a
/// new device, in one transaction:
///
/// - what it had of its old self is kept as history (the old uid is now a
///   device it has seen, up to the copy's last number), and the others send
///   it what the old self said after the copy was made;
/// - the plays it heard are the old device's (they are keyed by it everywhere
///   else, so they must not arrive again as another device's);
/// - the locations it held are held by the new one, and are logged again as
///   such.
///
/// Returns the new uid, or null when the file does not sync (nothing to do).
/// Call before [SyncEngine.attach].
String? renewSyncDevice(Database db) {
  final has = db.select(
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'sync_state'",
  );
  if (has.isEmpty) return null;
  final r = db.select("SELECT v FROM sync_state WHERE k = 'device'");
  if (r.isEmpty) return null;
  final old = '${r.first['v']}';
  db.execute('BEGIN IMMEDIATE');
  try {
    final uid =
        db.select('SELECT lower(hex(randomblob(16))) AS u').first['u']
            as String;
    final own =
        db.select("SELECT v FROM sync_state WHERE k = 'seq'").first['v'] as int;
    if (own > 0) {
      db.execute(
        'INSERT INTO sync_vector (origin, seq) VALUES (?, ?) '
        'ON CONFLICT (origin) DO UPDATE SET seq = MAX(seq, excluded.seq)',
        [old, own],
      );
    }
    db.execute("UPDATE sync_state SET v = ? WHERE k = 'device'", [uid]);
    db.execute("UPDATE sync_state SET v = 0 WHERE k = 'seq'");
    db.execute("UPDATE plays SET device = ? WHERE device IN ('', 'mac')", [
      old,
    ]);
    db.execute(
      "UPDATE play_orphans SET device = ? WHERE device IN ('', 'mac')",
      [old],
    );
    // The triggers read the device from sync_state: this logs each as the new
    // device's.
    db.execute('UPDATE locations SET device = ? WHERE device = ?', [uid, old]);
    db.execute('COMMIT');
    return uid;
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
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
    String? deviceName,
    String deviceKind = 'phone',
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
      db.execute('BEGIN IMMEDIATE');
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
    if (state('lyrics_read') == null) {
      // Lyrics that came through before this version could read them.
      e._catchUpLyrics();
      db.execute(
        "INSERT OR REPLACE INTO sync_state (k, v) VALUES ('lyrics_read', 1)",
      );
    }
    if (state('download_jobs_read') == null) {
      // An older build may already have accepted and relayed these cells.
      // Rebuild their projection without publishing any of them as our own.
      final tx = WriteTx(db);
      try {
        e.quiet(() {
          for (final r in db.select(
            "SELECT key FROM sync_log WHERE entity = 'download_job' AND field = ''",
          )) {
            e._readable(() => materializeDownloadJob(db, r['key'] as String));
          }
        });
        init('download_jobs_read', 1);
        tx.commit();
      } catch (_) {
        tx.rollback();
        rethrow;
      }
    }
    if (state('device_keep_format_read') == null) {
      // 5.2 C7: an older build may already have accepted and relayed device
      // keep_format cells before the column existed.
      final tx = WriteTx(db);
      try {
        e.quiet(() {
          for (final r in db.select(
            "SELECT DISTINCT key FROM sync_log WHERE entity = 'device' AND "
            "(field = 'keep_format' OR "
            "(field = '' AND json_extract(value, '\$.keep_format') IS NOT NULL))",
          )) {
            e._readable(() => e._device(r['key'] as String));
          }
        });
        init('device_keep_format_read', 1);
        tx.commit();
      } catch (_) {
        tx.rollback();
        rethrow;
      }
    }
    if (state('artwork_read') == null) {
      // 5.3: an older build kept artists' pictures, where covers came from and
      // which facts were found online without reading them.
      final tx = WriteTx(db);
      try {
        e.quiet(() {
          for (final r in db.select(
            "SELECT DISTINCT entity, key FROM sync_log WHERE entity = 'artwork' "
            "OR (entity = 'artist' AND field = 'picture') "
            "OR (entity = 'song' AND substr(field, 1, 6) = 'found_')",
          )) {
            final key = r['key'] as String;
            e._readable(
              () => switch (r['entity']) {
                'artwork' => e._artwork(key),
                'song' => e._song(e._merges().of(key), e._merges()),
                _ => e._facts('artist', key),
              },
            );
          }
        });
        init('artwork_read', 1);
        tx.commit();
      } catch (_) {
        tx.rollback();
        rethrow;
      }
    }
    if (state('thumbs_once') == null) {
      // Until 5.3 the log held each small copy a second time, as hex.
      e._thumbsOnce();
    }
    if (state('artist_found_read') == null) {
      // Likewise which facts of an artist were found online.
      final tx = WriteTx(db);
      try {
        e.quiet(() {
          for (final r in db.select(
            "SELECT DISTINCT key FROM sync_log WHERE entity = 'artist' "
            "AND field = 'found'",
          )) {
            e._readable(() => e._facts('artist', r['key'] as String));
          }
        });
        init('artist_found_read', 1);
        tx.commit();
      } catch (_) {
        tx.rollback();
        rethrow;
      }
    }
    if (state('device_gone_read') == null) {
      // An older build may already have relayed that a device was forgotten.
      final tx = WriteTx(db);
      try {
        e.quiet(() {
          for (final uid in [for (final d in e.goneDevices()) d.uid]) {
            e._readable(() => e._device(uid));
          }
        });
        init('device_gone_read', 1);
        tx.commit();
      } catch (_) {
        tx.rollback();
        rethrow;
      }
    }
    cat.sync = e;
    if (state('edits_read') == null) {
      // 5.3: likewise a playlist's cover, and songs by one act of their album.
      final tx = WriteTx(db);
      try {
        e.quiet(() {
          for (final r in db.select(
            'SELECT DISTINCT entity, key FROM sync_log WHERE '
            "(entity = 'playlist' AND field = 'artwork') "
            "OR (entity = 'song' AND field = 'alone')",
          )) {
            final key = r['key'] as String;
            e._readable(
              () => r['entity'] == 'song'
                  ? e._song(e._merges().of(key), e._merges())
                  : e._playlist(key),
            );
          }
        });
        init('edits_read', 1);
        tx.commit();
      } catch (_) {
        tx.rollback();
        rethrow;
      }
    }
    if (state('credits_read') == null) {
      // 5.3: a song is by everyone its credit names (credits.dart), and an
      // older build may have relayed how joint names come apart.
      final tx = WriteTx(db);
      try {
        e.quiet(() {
          for (final r in db.select(
            "SELECT DISTINCT key FROM sync_log WHERE entity = 'artist' "
            "AND field = 'parts'",
          )) {
            e._readable(() => e._facts('artist', r['key'] as String));
          }
        });
        cat.entities.linkAll();
        init('credits_read', 1);
        tx.commit();
      } catch (_) {
        tx.rollback();
        rethrow;
      }
    }
    if (deviceName != null) {
      // What this device is called, said once and again if it changes.
      db.execute(
        'INSERT INTO devices (uid, name, kind, created) VALUES (?, ?, ?, ?) '
        'ON CONFLICT (uid) DO UPDATE SET name = excluded.name, '
        'kind = excluded.kind',
        [uid, deviceName, deviceKind, Catalogue.now()],
      );
    }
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
  List<SyncRow> pull(
    Map<String, int> theirs, {
    int limit = kSyncDefaultLimit,
  }) => pullUpTo(theirs, limit: limit).rows;

  /// [pull], ending once the page holds [chars] characters: `cut` then, and
  /// at least one change.
  ({List<SyncRow> rows, bool cut}) pullUpTo(
    Map<String, int> theirs, {
    required int limit,
    int? chars,
  }) {
    final out = <SyncRow>[];
    var size = 0;
    final st = db.prepare(
      'WITH v AS (SELECT key AS origin, value AS seq FROM json_each(?)) '
      'SELECT l.* FROM sync_log l LEFT JOIN v ON v.origin = l.origin '
      'WHERE l.seq > COALESCE(v.seq, 0) '
      'AND NOT (${DownloadHistory.privateCellSql}) ORDER BY l.id LIMIT ?',
    );
    try {
      final rows = st.selectCursor([jsonEncode(theirs), limit]);
      while (rows.moveNext()) {
        final r = rows.current;
        var value = r['value'] as String?;
        if (r['entity'] == 'artwork') {
          value = _withThumb(
            r['field'] as String,
            value,
            () =>
                db.select(
                      'SELECT hex(thumb) AS h FROM artwork '
                      'WHERE hash = ? AND thumb IS NOT NULL',
                      [r['key']],
                    ).firstOrNull?['h']
                    as String?,
          );
        }
        size += value?.length ?? 0;
        if (chars != null && size > chars && out.isNotEmpty) {
          return (rows: out, cut: true);
        }
        out.add(
          SyncRow(
            origin: r['origin'] as String,
            seq: r['seq'] as int,
            entity: r['entity'] as String,
            key: r['key'] as String,
            field: r['field'] as String,
            value: value,
            clock: r['clock'] as String,
          ),
        );
      }
    } finally {
      st.close();
    }
    return (rows: out, cut: false);
  }

  // ── Applying ──

  /// Applies changes from another device, in one transaction. Rows of this
  /// device's own are skipped; a row older than what is kept is only
  /// counted as seen. What a row points at but has not arrived waits.
  void apply(List<SyncRow> rows) {
    final tx = WriteTx(db);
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
        // Count the sequence even when an old peer offers a private import.
        if (r.entity == DownloadHistory.entity &&
            DownloadHistory.isPrivate(r.key)) {
          continue;
        }
        if (r.entity == 'download_job' &&
            ((r.field == 'cancel' && r.value != 'true') ||
                (r.field.startsWith('progress:') &&
                    r.field != 'progress:${r.origin}'))) {
          continue;
        }
        final have = db.select(
          'SELECT clock FROM sync_log WHERE entity = ? AND key = ? AND field = ?',
          [r.entity, r.key, r.field],
        );
        if (have.isNotEmpty &&
            (have.first['clock'] as String).compareTo(r.clock) >= 0) {
          continue;
        }
        var value = r.value;
        if (r.entity == 'artwork') {
          final (kept, thumb) = _withoutThumb(r.field, value);
          value = kept;
          if (thumb != null) {
            (_arriving[r.key] ??= {})[r.field] = (hex: thumb, value: r.value!);
          }
        }
        db.execute(
          'INSERT OR REPLACE INTO sync_log '
          '(origin, seq, entity, key, field, value, clock) '
          'VALUES (?, ?, ?, ?, ?, ?, ?)',
          [r.origin, r.seq, r.entity, r.key, r.field, value, r.clock],
        );
        (dirty[r.entity] ??= {}).add(r.key);
      }
      _materialize(dirty);
      _keepUnplaced();
      _set('applying', 0);
      tx.commit();
    } catch (_) {
      tx.rollback();
      rethrow;
    } finally {
      _arriving.clear();
    }
  }

  // ── Covers' small copies ──

  /// Small copies in the page being applied, as hex: by cover, then by the
  /// field of the change that brought it, and that change as it came.
  final _arriving = <String, Map<String, ({String hex, String value})>>{};

  /// The ones that found no row to be on (the cover's own record comes later)
  /// stay in the log as they came.
  void _keepUnplaced() {
    for (final MapEntry(key: hash, value: fields) in _arriving.entries) {
      if (db.select(
        'SELECT 1 FROM artwork WHERE hash = ? AND thumb IS NOT NULL',
        [hash],
      ).isNotEmpty) {
        continue;
      }
      for (final e in fields.entries) {
        db.execute(
          "UPDATE sync_log SET value = ? WHERE entity = 'artwork' "
          'AND key = ? AND field = ?',
          [e.value.value, hash, e.key],
        );
      }
    }
  }

  /// A change of a cover as another device gets it: with the small copy
  /// itself, not that it is here ([kThumbHere]).
  static String? _withThumb(
    String field,
    String? value,
    String? Function() thumb,
  ) {
    if (field == 'thumb') {
      return value == kThumbHere ? jsonEncode(thumb()) : value;
    }
    if (field != '' || value == null) return value;
    final v = jsonDecode(value);
    if (v is! Map || v['thumb'] != true) return value;
    return jsonEncode({...v, 'thumb': thumb()});
  }

  /// The other way round: the change as the log keeps it, and the small copy
  /// that was in it.
  static (String?, String?) _withoutThumb(String field, String? value) {
    if (value == null || (field != '' && field != 'thumb')) {
      return (value, null);
    }
    final Object? v;
    try {
      v = jsonDecode(value);
    } on FormatException {
      return (value, null);
    }
    final thumb = field == 'thumb' ? v : (v is Map ? v['thumb'] : null);
    if (thumb is! String || !_isHex(thumb)) return (value, null);
    return (
      field == 'thumb' ? kThumbHere : jsonEncode({...v as Map, 'thumb': true}),
      thumb,
    );
  }

  static bool _isHex(String s) =>
      s.isNotEmpty && s.length.isEven && RegExp(r'^[0-9A-Fa-f]+$').hasMatch(s);

  /// Takes the small copies out of a log from before [kThumbHere], where the
  /// cover's row has it too. Numbers and clocks stay: nothing is sent again.
  void _thumbsOnce() {
    final tx = WriteTx(db);
    try {
      const here =
          'AND EXISTS (SELECT 1 FROM artwork a WHERE a.hash = sync_log.key '
          'AND a.thumb IS NOT NULL)';
      db.execute(
        "UPDATE sync_log SET value = json_set(value, '\$.thumb', "
        "json('$kThumbHere')) WHERE entity = 'artwork' AND field = '' "
        "AND json_valid(value) AND json_type(value, '\$.thumb') = 'text' $here",
      );
      db.execute(
        "UPDATE sync_log SET value = '$kThumbHere' WHERE entity = 'artwork' "
        "AND field = 'thumb' AND substr(value, 1, 1) = '\"' $here",
      );
      db.execute(
        "INSERT OR REPLACE INTO sync_state (k, v) VALUES ('thumbs_once', 1)",
      );
      tx.commit();
    } catch (_) {
      tx.rollback();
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
    // Devices first: a forgotten one's locations are not made, and one that
    // came back has its locations and files made again.
    for (final k in dirty['device'] ?? const <String>{}) {
      final was = _cameBack(k);
      _readable(() => _device(k));
      if (was == null) continue;
      dirty = {
        ...dirty,
        'location': {...?dirty['location'], ...was.locations},
        'file': {...?dirty['file'], ...was.files},
      };
    }
    for (final k in dirty['location'] ?? const <String>{}) {
      _readable(() => _location(k));
    }
    for (final k in dirty['download_job'] ?? const <String>{}) {
      _readable(() => materializeDownloadJob(db, k));
    }
    for (final k in dirty['artwork'] ?? const <String>{}) {
      _readable(() => _artwork(k));
    }
    for (final k in dirty['playlist'] ?? const <String>{}) {
      _readable(() => _playlist(k));
    }
    // Names that stand for artists come before the songs, so they are linked
    // to the right artist at once.
    final aliased = (dirty['alias'] ?? const <String>{}).isNotEmpty;
    if (aliased) _readable(_settleAliases);
    final comps = <String>{};
    for (final u in songs) {
      final c = merges.of(u);
      if (comps.add(c.first)) _readable(() => _song(c, merges));
    }
    // What waited for what just arrived.
    final arrived = <String>{
      ...?dirty['location'],
      ...?dirty['playlist'],
      ...?dirty['file'],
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
    // What is known about artists and albums, now that their rows are there
    // (all of them when aliases moved albums to other artists).
    if (aliased) {
      _allFacts();
    } else {
      for (final k in dirty['artist'] ?? const <String>{}) {
        _readable(() => _facts('artist', k));
      }
      for (final k in dirty['album'] ?? const <String>{}) {
        _readable(() => _facts('album', k));
      }
    }
    // A song set whose members were folded has its analysis again.
    for (final c in comps) {
      _features(merges.of(c).first, merges);
      _lyrics(merges.of(c).first, merges);
    }
    // A merge took the song rows some proposals and reviews hung on (the
    // rows went with them): they are made again on the row that stays.
    final merged = <String>{
      for (final c in comps)
        if (merges.of(c).length > 1) ...merges.of(c),
    };
    final onMerged = <(String, String)>{
      if (merged.isNotEmpty)
        for (final r in db.select(
          "SELECT entity, key FROM sync_log WHERE entity IN ('proposal', 'review') "
          "AND field = '' AND json_extract(value, '\$.song') IN "
          '(${List.filled(merged.length, '?').join(',')})',
          merged.toList(),
        ))
          (r['entity'] as String, r['key'] as String),
    };
    for (final e in [
      'file',
      'play',
      'entry',
      'features',
      'lyrics',
      'proposal',
      'review',
    ]) {
      for (final k in {
        ...?dirty[e],
        for (final (en, k) in again)
          if (en == e) k,
        for (final (en, k) in onMerged)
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

  /// Runs [body] without logging what it writes (it is derived from the log).
  @override
  T quiet<T>(T Function() body) {
    final was = _int('applying');
    _set('applying', 1);
    try {
      return body();
    } finally {
      _set('applying', was);
    }
  }

  @override
  void entityCreated(String kind, String uid) =>
      quiet(() => _readable(() => _facts(kind, uid)));

  /// What the log says is known about an artist or an album, put on its row
  /// if it has one (and brought to it when it is made): exactly that, so a
  /// row that was moved or made again never keeps what the log doesn't say.
  void _facts(String kind, String uid) {
    final table = kind == 'artist' ? 'artists' : 'albums';
    final fields = kind == 'artist' ? artistSyncFields : albumSyncFields;
    final c = _cells(kind, uid);
    var row = db.select('SELECT * FROM $table WHERE uid = ?', [uid]);
    if (row.isEmpty) {
      // How a joint name comes apart is kept even where no song has it yet.
      if (kind != 'artist' || c['parts']?.value == null) return;
      final key = uid.substring(2);
      db.execute('INSERT INTO artists (uid, name, fold) VALUES (?, ?, ?)', [
        uid,
        key,
        key,
      ]);
      row = db.select('SELECT * FROM $table WHERE uid = ?', [uid]);
    }
    final sets = <String>[], args = <Object?>[];
    for (final f in fields) {
      final value = c[f]?.value;
      if (row.first[f]?.toString() == value?.toString()) continue;
      if ((f == 'artwork' || f == 'picture') && value != null) {
        _artworkStub('$value');
      }
      sets.add('$f = ?');
      args.add(value);
    }
    if (sets.isEmpty) return;
    db.execute('UPDATE $table SET ${sets.join(', ')} WHERE id = ?', [
      ...args,
      row.first['id'],
    ]);
    if (sets.contains('parts = ?')) {
      cat.entities.relinkNamed(row.first['fold'] as String);
    }
  }

  /// A cover a song or album names is there as a row, so the key holds; its
  /// own record fills it in when it arrives.
  void _artworkStub(String hash) => db.execute(
    "INSERT OR IGNORE INTO artwork (hash, type, size) VALUES (?, '', 0)",
    [hash],
  );

  void _artwork(String hash) {
    final cells = _cells('artwork', hash);
    // The small copies that came with this page, in their places.
    for (final MapEntry(key: field, value: came)
        in (_arriving[hash] ?? const {}).entries) {
      final c = cells[field]!;
      cells[field] = _Cell(
        field == 'thumb' ? came.hex : {...c.value as Map, 'thumb': came.hex},
        c.clock,
        c.origin,
      );
    }
    final f = _fieldsOf(cells, artworkSyncFields);
    if (f == null) return;
    // `true`: the one on the row stays.
    final here = f['thumb'] == true;
    final thumb = here ? null : f['thumb'] as String?;
    db.execute(
      'INSERT INTO artwork (hash, type, size, width, height, thumb, origin, '
      'url) VALUES (?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT (hash) DO UPDATE SET '
      'type = excluded.type, size = excluded.size, width = excluded.width, '
      'height = excluded.height, '
      'thumb = ${here ? 'artwork.thumb' : 'excluded.thumb'}, '
      'origin = excluded.origin, url = excluded.url',
      [
        hash,
        f['type'],
        f['size'],
        f['width'],
        f['height'],
        thumb == null || thumb.isEmpty ? null : _unhex(thumb),
        f['origin'],
        f['url'],
      ],
    );
  }

  void _device(String uid) {
    if (isDeviceGone(uid)) return _dropDevice(uid);
    final f = _fieldsOf(_cells('device', uid), deviceSyncFields);
    if (f == null) return;
    db.execute(
      'INSERT INTO devices (uid, name, kind, created, role, addrs, remote, '
      'seen, can, keep_format) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT (uid) DO UPDATE SET name = excluded.name, '
      'kind = excluded.kind, created = excluded.created, '
      'role = excluded.role, addrs = excluded.addrs, '
      'remote = excluded.remote, seen = excluded.seen, can = excluded.can, '
      'keep_format = COALESCE(excluded.keep_format, devices.keep_format)',
      [
        uid,
        f['name'],
        f['kind'],
        f['created'],
        f['role'],
        f['addrs'],
        f['remote'],
        f['seen'],
        f['can'],
        f['keep_format'],
      ],
    );
  }

  // ── Forgotten devices ──

  /// The field of a `device` that says it left the household (`true`), or
  /// was paired again (`false`). Any device may write it, unlike the rest of
  /// the record; the newest one counts. A build that doesn't know it keeps
  /// it and passes it on.
  static const goneField = 'gone';

  /// Whether [uid] was forgotten and not paired again since. This device is
  /// never gone to itself.
  bool isDeviceGone(String uid) =>
      uid != deviceUid &&
      db.select(
        "SELECT 1 FROM sync_log WHERE entity = 'device' AND key = ? "
        "AND field = '$goneField' AND value = 'true'",
        [uid],
      ).isNotEmpty;

  /// The devices that were forgotten, as they last said they were.
  List<({String uid, String name, String kind, String? remote, DateTime at})>
  goneDevices() {
    final out =
        <
          ({String uid, String name, String kind, String? remote, DateTime at})
        >[];
    for (final r in db.select(
      "SELECT key, clock FROM sync_log WHERE entity = 'device' "
      "AND field = '$goneField' AND value = 'true' AND key <> ? ORDER BY key",
      [deviceUid],
    )) {
      final uid = r['key'] as String;
      _readable(() {
        final f = _fieldsOf(_cells('device', uid), deviceSyncFields);
        final remote = f?['remote'];
        out.add((
          uid: uid,
          name: '${f?['name'] ?? ''}',
          kind: '${f?['kind'] ?? ''}',
          remote: remote is String && remote.isNotEmpty ? remote : null,
          at: DateTime.fromMillisecondsSinceEpoch(
            int.parse((r['clock'] as String).split('-').first),
          ),
        ));
      });
    }
    return out;
  }

  /// Forgets device [uid] in the whole household ([gone]), or takes it back
  /// when it is paired again. Its record, its locations and its files leave
  /// the catalogue, here now and on the others as they sync, so none of them
  /// counts a copy it holds. Its songs, plays and playlists stay. What it
  /// said is kept in the log: paired again, it is all there at once.
  /// Whether anything changed.
  bool setDeviceGone(String uid, {required bool gone}) {
    if (uid == deviceUid || isDeviceGone(uid) == gone) return false;
    if (gone &&
        db.select(
          "SELECT 1 FROM sync_log WHERE entity = 'device' AND key = ? LIMIT 1",
          [uid],
        ).isEmpty &&
        db.select('SELECT 1 FROM devices WHERE uid = ?', [uid]).isEmpty) {
      return false;
    }
    final tx = WriteTx(db);
    try {
      _logDevice(uid, goneField, '$gone');
      quiet(
        () => _materialize({
          'device': {uid},
        }),
      );
      tx.commit();
    } catch (_) {
      tx.rollback();
      rethrow;
    }
    return true;
  }

  /// Writes [field] of this device's own record in the log alone: something
  /// no column holds (`Introductions`).
  void logOwnField(String field, String? value) {
    final tx = WriteTx(db);
    try {
      _logDevice(deviceUid, field, value);
      tx.commit();
    } catch (_) {
      tx.rollback();
      rethrow;
    }
  }

  void _logDevice(String uid, String field, String? value) {
    final at = clock(), seq = _int('seq') + 1;
    _set('seq', seq);
    db.execute(
      'INSERT OR REPLACE INTO sync_log '
      '(origin, seq, entity, key, field, value, clock) '
      "VALUES (?, ?, 'device', ?, ?, ?, ?)",
      [deviceUid, seq, uid, field, value, at],
    );
  }

  void _dropDevice(String uid) {
    // Its files go with its locations.
    db.execute('DELETE FROM locations WHERE COALESCE(device, uid) = ?', [uid]);
    db.execute('DELETE FROM devices WHERE uid = ?', [uid]);
  }

  /// What the log holds of [uid]'s locations and files, when it was
  /// forgotten and is back; null when nothing has to be made again.
  ({Set<String> locations, Set<String> files})? _cameBack(String uid) {
    if (isDeviceGone(uid) ||
        db.select('SELECT 1 FROM devices WHERE uid = ?', [uid]).isNotEmpty ||
        db.select(
          "SELECT 1 FROM sync_log WHERE entity = 'device' AND key = ? "
          "AND field = '$goneField'",
          [uid],
        ).isEmpty) {
      return null;
    }
    final locations = <String>{
      for (final r in db.select(
        "SELECT DISTINCT key FROM sync_log WHERE entity = 'location'",
      ))
        if (_locationDevice(r['key'] as String) == uid) r['key'] as String,
    };
    return (
      locations: locations,
      files: {
        for (final l in locations)
          for (final r in db.select(
            "SELECT DISTINCT key FROM sync_log WHERE entity = 'file' "
            "AND key >= ? AND key < ?",
            ['$l|', '$l}'], // '}' comes right after '|'
          ))
            r['key'] as String,
      },
    );
  }

  /// The device that holds location [uid], as the log says.
  String? _locationDevice(String uid) {
    final f = _fieldsOf(_cells('location', uid), locationSyncFields);
    final d = f?['device'];
    return d is String ? d : null;
  }

  void _allFacts() {
    for (final (kind, table) in [('artist', 'artists'), ('album', 'albums')]) {
      for (final r in db.select('SELECT uid FROM $table').toList()) {
        _readable(() => _facts(kind, r['uid'] as String));
      }
    }
  }

  var _settling = false;

  /// An alias was made or undone here: the others are settled again.
  @override
  void aliasesChanged() {
    if (_settling) return;
    quiet(() {
      _readable(_settleAliases);
      _allFacts();
    });
  }

  void _settleAliases() {
    _settling = true;
    try {
      _aliases();
    } finally {
      _settling = false;
    }
  }

  /// The names that stand for artists, as the log says: the same on every
  /// device whatever order they were made in (two devices that each make the
  /// other's name an alias end with the one whose key comes first).
  void _aliases() {
    // What each alias key stands for, made the way [Entities.setAlias] does:
    // a name follows aliases to its artist, and aliases of a name that
    // becomes an alias go on to its artist.
    final want = <String, String>{};
    final text = <String, ({String alias, String canonical})>{};
    for (final r in db.select(
      "SELECT DISTINCT key FROM sync_log WHERE entity = 'alias' ORDER BY key",
    )) {
      final key = r['key'] as String;
      final c = _cells('alias', key);
      final create = c[''], gone = c['!'];
      if (create == null ||
          (gone != null && create.clock.compareTo(gone.clock) <= 0)) {
        continue;
      }
      final f = _fieldsOf(c, aliasSyncFields)!;
      final alias = f['alias'] as String, canonical = f['canonical'] as String;
      if (Entities.keyOf(alias) != key) continue;
      var target = Entities.keyOf(canonical);
      while (want.containsKey(target)) {
        target = want[target]!;
      }
      if (target == key) continue;
      for (final k in want.keys.toList()) {
        if (want[k] == key) want[k] = target;
      }
      want[key] = target;
      text[key] = (alias: alias, canonical: canonical);
    }
    String? have(String key) {
      final r = db.select(
        'SELECT ar.fold FROM artist_aliases a '
        'JOIN artists ar ON ar.id = a.artist_id WHERE a.alias_key = ?',
        [key],
      );
      return r.isEmpty ? null : r.first['fold'] as String;
    }

    final entities = cat.entities;
    for (final r
        in db
            .select(
              'SELECT alias_key, alias FROM artist_aliases ORDER BY alias_key',
            )
            .toList()) {
      final key = r['alias_key'] as String;
      if (want[key] != have(key)) entities.removeAlias(r['alias'] as String);
    }
    for (final e in want.entries) {
      if (have(e.key) == e.value) continue;
      entities.setAlias(text[e.key]!.alias, text[e.key]!.canonical);
    }
    // Their own facts.
    for (final key in want.keys) {
      final f = _fieldsOf(_cells('alias', key), aliasSyncFields)!;
      db.execute(
        'UPDATE artist_aliases SET alias = ?, enrichment = ?, created = ? '
        'WHERE alias_key = ?',
        [f['alias'], f['enrichment'], f['created'], key],
      );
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
    // A forgotten device's: made when it is paired again.
    if (base['device'] case final String d when isDeviceGone(d)) return;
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
      // Delete from library (not a cleared library): this device's own
      // files of the song are passed over by its scans from now on.
      final forget = cells.values.any((c) {
        final v = c['!']?.value;
        return v is Map && v['forget'] == 1;
      });
      for (final r in localRows) {
        cat.removeSong(r.id, forget: forget);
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
      if (r.id != row) cat.moveSongInto(row!, r.id, close: false);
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
        if (cur == null || cell.clock.compareTo(cur.clock) > 0) {
          fields[f] = cell;
        }
      }
    }
    final meta = {for (final f in Catalogue.songFields) f: fields[f]?.value};
    final found = {
      for (final f in Catalogue.foundFields)
        f: fields['found_$f']?.value as String?,
    };
    if (meta['artwork'] != null) _artworkStub('${meta['artwork']}');
    final duration = (fields['duration']?.value as num?)?.toDouble();
    final createdAt = (fields['created']?.value as num?)?.toDouble();
    if (row == null) {
      cat.insertSyncedSong(
        target,
        meta,
        duration: duration,
        created: createdAt,
        found: found,
      );
    } else {
      final cur = cat.song(row)!;
      final changes = <String, Object?>{};
      for (final f in Catalogue.songFields) {
        if (cur[f]?.toString() != meta[f]?.toString()) changes[f] = meta[f];
      }
      found.removeWhere((f, v) => cur['found_$f'] == v);
      if (changes.isNotEmpty || found.isNotEmpty) {
        // The newest change's origin is the author.
        final who = [
          for (final f in changes.keys)
            if (fields[f] != null) fields[f]!,
        ]..sort((a, b) => b.clock.compareTo(a.clock));
        cat.applySyncedFields(
          row,
          changes,
          author: who.isEmpty ? 'sync' : 'sync:${_short(who.first.origin)}',
          found: found,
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
      case 'lyrics':
        _lyrics(key, merges);
      case 'proposal':
        _proposal(key, merges);
      case 'review':
        _review(key, merges);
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
    if (f['artwork'] case final String hash) _artworkStub(hash);
    final says = [for (final k in playlistSyncFields) f[k]];
    if (id.isEmpty) {
      db.execute(
        'INSERT INTO playlists (uid, ${playlistSyncFields.join(', ')}) '
        'VALUES (?${', ?' * says.length})',
        [uid, ...says],
      );
    } else {
      db.execute(
        'UPDATE playlists SET '
        '${playlistSyncFields.map((k) => '$k = ?').join(', ')} WHERE id = ?',
        [...says, id.first['id']],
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

  void _catchUpLyrics() {
    final keys = [
      for (final r in db.select(
        "SELECT DISTINCT key FROM sync_log WHERE entity = 'lyrics'",
      ))
        r['key'] as String,
    ];
    if (keys.isEmpty) return;
    final merges = _merges();
    _set('applying', 1);
    try {
      for (final k in keys) {
        _readable(() => _lyrics(k, merges));
      }
    } finally {
      _set('applying', 0);
    }
  }

  /// The newest lyrics of a song set (5.1), as [_features].
  void _lyrics(String uid, _Merges merges) {
    final comp = merges.of(uid);
    _Cell? best;
    for (final u in comp) {
      final cell = _cells('lyrics', u)['record'];
      if (cell != null &&
          (best == null || cell.clock.compareTo(best.clock) > 0)) {
        best = cell;
      }
    }
    if (best == null) return;
    final l = SongLyrics.fromJson(best.value);
    if (l == null) return;
    final s = _localSong(uid, merges);
    if (s.dead) return;
    if (s.id == null) {
      _wait('lyrics', uid, uid);
      return;
    }
    storeLyrics(db, s.id!, l);
  }

  /// The local row of the file [key] (`location uid|path`), if this device
  /// has it.
  int? _fileId(String key) {
    final cut = key.indexOf('|');
    final r = db.select(
      'SELECT f.id FROM files f JOIN locations l ON l.id = f.location_id '
      'WHERE l.uid = ? AND f.path = ?',
      [key.substring(0, cut), key.substring(cut + 1)],
    );
    return r.isEmpty ? null : r.first['id'] as int;
  }

  /// Whether file [key] is gone for good: removed after it was made, or
  /// the song it belongs to was deleted. Such a file never arrives.
  bool _fileDead(String key, _Merges merges) {
    final c = _cells('file', key);
    final create = c[''], gone = c['!'];
    if (gone != null &&
        (create == null || gone.clock.compareTo(create.clock) >= 0)) {
      return true;
    }
    if (create == null) return false;
    var song = (create.value as Map)['song'] as String?;
    final edited = c['song'];
    if (edited != null && edited.clock.compareTo(create.clock) > 0) {
      song = edited.value as String?;
    }
    return song != null && _localSong(song, merges).dead;
  }

  /// A proposal, as the log says. It is made on every device that has its
  /// song, and stays open until its state says otherwise (a closed one that
  /// was never here is not made). The file it came from is linked if this
  /// device has it; a device that wrote the file and hears the proposal was
  /// turned down writes the file again from its song.
  void _proposal(String uid, _Merges merges) {
    final c = _cells('proposal', uid);
    final create = c[''];
    if (create == null) return;
    final v = create.value as Map;
    final state = (c['state']?.value as String?) ?? 'open';
    final have = db.select('SELECT id, state FROM proposals WHERE uid = ?', [
      uid,
    ]);
    if (state != 'open' && have.isEmpty) return;
    final songUid = v['song'] as String;
    final s = _localSong(songUid, merges);
    if (s.dead) {
      if (have.isNotEmpty) {
        db.execute('DELETE FROM proposals WHERE id = ?', [have.first['id']]);
      }
      return;
    }
    if (s.id == null) {
      _wait('proposal', uid, songUid);
      return;
    }
    final fileKey = v['file'] as String?;
    int? fileId;
    if (fileKey != null) {
      fileId = _fileId(fileKey);
      if (fileId == null && !_fileDead(fileKey, merges)) {
        _wait('proposal', uid, fileKey);
      }
    }
    if (have.isEmpty) {
      db.execute(
        'INSERT INTO proposals (uid, song_id, file_id, at, source, field, value, state) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
        [
          uid,
          s.id,
          fileId,
          v['at'],
          v['source'],
          v['field'],
          v['value'],
          state,
        ],
      );
      return;
    }
    db.execute(
      'UPDATE proposals SET song_id = ?, file_id = ?, state = ? WHERE id = ?',
      [s.id, fileId, state, have.first['id']],
    );
    if (state == 'rejected' &&
        have.first['state'] != 'rejected' &&
        fileId != null &&
        db.select(
          'SELECT 1 FROM files f JOIN locations l ON l.id = f.location_id '
          'WHERE f.id = ? AND l.device = ?',
          [fileId, deviceUid],
        ).isNotEmpty) {
      db.execute('UPDATE files SET written_rev = 0 WHERE id = ?', [fileId]);
    }
  }

  /// A match to look at (this file may be that song), as the log says. It
  /// needs both its song and its file here; it is gone with either.
  void _review(String uid, _Merges merges) {
    final c = _cells('review', uid);
    final create = c[''];
    if (create == null) return;
    final v = create.value as Map;
    final state = (c['state']?.value as String?) ?? 'open';
    final have = db.select('SELECT id FROM match_review WHERE uid = ?', [uid]);
    void drop() {
      if (have.isNotEmpty) {
        db.execute('DELETE FROM match_review WHERE id = ?', [have.first['id']]);
      }
    }

    if (state != 'open') {
      if (have.isNotEmpty) {
        db.execute('UPDATE match_review SET state = ? WHERE id = ?', [
          state,
          have.first['id'],
        ]);
      }
      return;
    }
    final songUid = v['song'] as String, fileKey = v['file'] as String?;
    if (fileKey == null || _fileDead(fileKey, merges)) return drop();
    final s = _localSong(songUid, merges);
    if (s.dead) return drop();
    if (s.id == null) {
      _wait('review', uid, songUid);
      return;
    }
    final fileId = _fileId(fileKey);
    if (fileId == null) {
      _wait('review', uid, fileKey);
      return;
    }
    if (have.isEmpty) {
      db.execute(
        'INSERT INTO match_review (uid, file_id, song_id, at, reason) '
        'VALUES (?, ?, ?, ?, ?)',
        [uid, fileId, s.id, v['at'], v['reason']],
      );
    } else {
      db.execute(
        'UPDATE match_review SET file_id = ?, song_id = ? WHERE id = ?',
        [fileId, s.id, have.first['id']],
      );
    }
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
    // A path with a `..` part is never stored: on the device holding the
    // location it would name a file outside it, to be read, tagged or sent.
    // (Whether a path is relative is checked where it meets the disk:
    // [safePathAt].)
    if (hasUnsafeParts(path)) return;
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
      sha256: base['sha256'] as String?,
    );
    // Proposals and reviews that waited for this file.
    for (final r in db.select(
      'SELECT entity, key FROM sync_pending WHERE ref = ?',
      [key],
    ).toList()) {
      _dependent(r['entity'] as String, r['key'] as String, merges);
    }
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
  Map<String, Set<int>> songsByHash() {
    final files = <String, ({String? song, String? sha})>{};
    for (final r in db.select(
      "SELECT key, field, value FROM sync_log WHERE entity = 'file' "
      "AND field IN ('', 'song', 'sha256') AND value IS NOT NULL "
      // What a file was made as comes first; what was said later is newer.
      'ORDER BY key, clock',
    )) {
      final key = r['key'] as String;
      final v = jsonDecode(r['value'] as String);
      final was = files[key];
      files[key] = switch (r['field']) {
        '' when v is Map => (
          song: v['song'] as String?,
          sha: v['sha256'] as String?,
        ),
        'song' => (song: v as String?, sha: was?.sha),
        'sha256' => (song: was?.song, sha: v as String?),
        _ => was ?? (song: null, sha: null),
      };
    }
    final merges = _merges();
    final ids = <String, int?>{};
    final out = <String, Set<int>>{};
    for (final f in files.values) {
      if (f.song == null || f.sha == null) continue;
      final id = ids.putIfAbsent(f.song!, () => _localSong(f.song!, merges).id);
      if (id != null) (out[f.sha!] ??= {}).add(id);
    }
    return out;
  }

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
    void say(String f) => db.execute(
      log(
        'song',
        's.uid',
        f,
        'json_quote(s.$f)',
        from: 'FROM songs s WHERE s.id = ?',
      ),
      [keepId],
    );
    final now = db.select('SELECT * FROM songs WHERE id = ?', [keepId]).first;
    for (final f in songSyncFields) {
      if (now[f] != null || f == 'duration') say(f);
    }
    // Blank is said only where one of the two was emptied, and at a time of
    // its own: that tells it from what older builds said of every field.
    final emptied = [
      for (final f in songSyncFields)
        if (now[f] == null &&
            f != 'duration' &&
            db.select(
              "SELECT 1 FROM sync_log WHERE entity = 'song' "
              'AND key IN (?, ?) AND field = ?',
              [dropUid, keepUid, f],
            ).isNotEmpty)
          f,
    ];
    if (emptied.isNotEmpty) {
      db.execute(syncTickSql);
      emptied.forEach(say);
    }
    db.execute("UPDATE sync_state SET v = v + $i WHERE k = 'seq'");
    // The merged song has the newest analysis either had, as every other
    // device will make it.
    _set('applying', 1);
    try {
      _features(survivor, _merges());
      _lyrics(survivor, _merges());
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
      for (final r in db.select('SELECT * FROM devices WHERE uid = ?', [dev])) {
        put('device', dev, {
          for (final f in deviceSyncFields) f: r[f],
        }, stamp(r['created'] as num?));
      }
      for (final r in db.select("SELECT * FROM artwork WHERE type != ''")) {
        put('artwork', r['hash'] as String, {
          for (final f in artworkSyncFields)
            f: f == 'thumb' ? (r['thumb'] is Uint8List ? true : null) : r[f],
        }, stamp(0));
      }
      for (final r in db.select(
        'SELECT a.*, ar.name AS canonical FROM artist_aliases a '
        'JOIN artists ar ON ar.id = a.artist_id',
      )) {
        put('alias', r['alias_key'] as String, {
          for (final f in aliasSyncFields) f: r[f],
        }, stamp(r['created'] as num?));
      }
      for (final (entity, table, cols) in [
        ('artist', 'artists', artistSyncFields),
        ('album', 'albums', albumSyncFields),
      ]) {
        for (final r in db.select('SELECT * FROM $table')) {
          for (final f in cols) {
            if (r[f] == null) continue;
            ins.execute([
              dev,
              ++seq,
              entity,
              r['uid'],
              f,
              jsonEncode(r[f]),
              stamp(0),
            ]);
          }
        }
      }
      // A song another device holds (the Mac's copy of the phone's) is that
      // device's to say: its own log has it, and a copy's stamp is the time of
      // the copying, which would win over the edits it missed.
      for (final r in db.select('SELECT * FROM songs WHERE owner IS NULL')) {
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
      for (final (entity, table, extra) in [
        ('proposal', 'proposals', ['source', 'field', 'value']),
        ('review', 'match_review', ['reason']),
      ]) {
        for (final r in db.select(
          'SELECT x.*, s.uid AS suid, (SELECT l.uid || \'|\' || f.path FROM files f '
          'JOIN locations l ON l.id = f.location_id WHERE f.id = x.file_id) AS fkey '
          "FROM $table x JOIN songs s ON s.id = x.song_id WHERE x.state = 'open'",
        )) {
          put(entity, r['uid'] as String, {
            'song': r['suid'],
            'file': r['fkey'],
            'at': r['at'],
            for (final f in extra) f: r[f],
          }, stamp(r['at'] as num?));
        }
      }
      for (final r in db.select(
        'SELECT p.*, s.uid AS suid FROM plays p JOIN songs s ON s.id = p.song_id '
        "WHERE p.device IN ('', 'mac')",
      )) {
        put(
          'play',
          '$dev|${r['suid']}|${((r['at'] as num) * 1000).round()}|${r['event']}',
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
        if (a != b) {
          _parent[a.compareTo(b) < 0 ? b : a] = a.compareTo(b) < 0 ? a : b;
        }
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

/// Gives the disk back what the catalogue in [db] no longer uses, when that
/// is a good part of the file (small copies of covers were once in it twice).
/// Call when it has just been opened. Not now (another connection is at it, no
/// room for the copy it makes): the next time. Returns whether it did.
bool compactCatalogue(Database db) {
  int n(String pragma) => db.select('PRAGMA $pragma').first.columnAt(0) as int;
  final free = n('freelist_count');
  if (!db.autocommit ||
      free * n('page_size') < 4 << 20 ||
      free * 4 < n('page_count')) {
    return false;
  }
  try {
    // A phone may have no folder for temporary files. (Setting this drops
    // temporary tables: not where there are some.)
    if (db.select('SELECT 1 FROM sqlite_temp_master LIMIT 1').isEmpty) {
      db.execute('PRAGMA temp_store = MEMORY');
    }
    db.execute('VACUUM');
    // Rows without a number of their own were given new ones: the old play
    // history is read once more (a play it has is ignored).
    db.execute("DELETE FROM catalogue_meta WHERE key = 'history_rowid'");
    db.select('PRAGMA wal_checkpoint(TRUNCATE)');
    return true;
  } on SqliteException {
    return false;
  } finally {
    db.execute('PRAGMA temp_store = DEFAULT');
  }
}
