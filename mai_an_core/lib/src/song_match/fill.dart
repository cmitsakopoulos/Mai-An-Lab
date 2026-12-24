import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../catalogue.dart';
import '../household.dart' show DeviceCan, DeviceRecord;
import '../roles.dart' show DeviceRole;
import 'art.dart';
import 'engine.dart';
import 'judge.dart';
import 'sources.dart';

/// Filling in what the matcher proved (5.3), the same on the phone and the
/// Companion. Only blanks are filled, each as an edit by [kFillAuthor], so it
/// syncs and can be undone. It stays in the library ([Catalogue.fillSong]):
/// no music file is written. What a song already says is never questioned.
const kFillAuthor = 'auto';

/// The fields the matcher may fill.
const kFactFields = {'mb_recording', 'isrc', 'track_no', 'year', 'genre'};

/// How long a song is left alone after it was looked up with this result.
Duration restAfter(Verdict v) => switch (v) {
  Verdict.later => const Duration(hours: 6),
  Verdict.sure => const Duration(days: 180),
  _ => const Duration(days: 60),
};

/// What a finding comes to: small enough to hand to the isolate that has the
/// database.
class FillPlan {
  const FillPlan({
    required this.id,
    required this.key,
    required this.verdict,
    this.fills = const {},
    this.art = const [],
  });

  factory FillPlan.of(SongFinding f, {List<ArtAnswer> art = const []}) =>
      FillPlan(
        art: art,
        id: f.query.id,
        key: lookupKey(f.query),
        verdict: f.verdict,
        fills: {
          for (final x in f.fields)
            if (x.action == FieldAction.fill) x.field: x.value,
        },
      );

  final int id;

  /// [lookupKey] of the song as it was asked about.
  final String key;
  final Verdict verdict;
  final Map<String, Object> fills;

  /// Pictures looked for on the way.
  final List<ArtAnswer> art;
}

/// What a lookup's answer hangs on: when one of these changes, the song is
/// looked up again.
String lookupKey(SongQuery q) => [
  Catalogue.fold(q.title),
  Catalogue.fold(q.artist),
  Catalogue.fold(q.album),
  q.seconds?.round() ?? '',
].join('\u0000');

/// Which songs were looked up here, by uid. Each device keeps its own.
void _ensureLookups(Database db) => db.execute('''
  CREATE TABLE IF NOT EXISTS song_lookups (
    uid     TEXT PRIMARY KEY,
    key     TEXT NOT NULL,
    verdict TEXT NOT NULL,
    at      REAL NOT NULL
  ) WITHOUT ROWID''');

double _secs(DateTime t) => t.millisecondsSinceEpoch / 1000;

bool _lacks(SongQuery q) => {
  if (q.mbRecording == null) 'mb_recording',
  if (q.isrc == null) 'isrc',
  if (q.trackNo == null) 'track_no',
  if (q.year == null) 'year',
  if (q.genre == null) 'genre',
}.difference(q.locked).isNotEmpty;

/// The songs to look up now, newest first: those that lack something and
/// weren't looked up lately, and one for each album without a cover and
/// artist without a picture (unless [art] is false).
List<SongQuery> songsToFill(
  Database db, {
  int? limit,
  DateTime? now,
  bool art = true,
}) {
  _ensureLookups(db);
  final t = _secs(now ?? DateTime.now());
  final seen = {
    for (final r in db.select(
      'SELECT s.id, l.key, l.verdict, l.at FROM song_lookups l '
      'JOIN songs s ON s.uid = l.uid',
    ))
      r['id'] as int: r,
  };
  bool due(SongQuery q) {
    final l = seen[q.id];
    if (l == null || l['key'] != lookupKey(q)) return true;
    final v = Verdict.values.asNameMap()[l['verdict']] ?? Verdict.later;
    final age = t - (l['at'] as num);
    // A clock set back must not put a lookup off for years.
    return age < 0 || age >= restAfter(v).inSeconds;
  }

  final wants = art ? artWants(db, now: now) : const <int, ArtWants>{};
  final tries = artTries(db, now: now);
  final passed = <String, int>{};
  // The song to try for [uid] is the one after those that led to nothing.
  bool turn(String? uid) {
    if (uid == null) return false;
    final i = passed[uid] ?? 0;
    passed[uid] = i + 1;
    return i == (tries[uid] ?? 0);
  }

  final out = <SongQuery>[];
  for (final q in songsToMatch(db, all: true).reversed) {
    final w = wants[q.id];
    final cover = turn(w?.cover), picture = turn(w?.picture);
    if (!cover && !picture && !(_lacks(q) && due(q))) continue;
    out.add(w == null ? q : q.wanting(cover: w.cover, picture: w.picture));
    if (out.length == limit) break;
  }
  return out;
}

/// Does what [p] says to its song, unless the song changed since it was
/// asked about (it is looked up again then). Checked again here, field by
/// field: only what is still blank, and not emptied on purpose, is filled.
/// Returns how many fields and pictures were filled.
int applyFill(Catalogue cat, FillPlan p, {DateTime? now}) {
  final db = cat.db;
  _ensureLookups(db);
  db.execute('SAVEPOINT fill');
  try {
    final q = songsToMatch(db, all: true, id: p.id).firstOrNull;
    final s = cat.song(p.id);
    if (q == null || s == null || lookupKey(q) != p.key) {
      db.execute('RELEASE fill');
      return 0;
    }
    bool blank(String f) => '${s[f] ?? ''}'.trim().isEmpty;
    final fills = <String, Object?>{
      for (final e in p.fills.entries)
        if (kFactFields.contains(e.key) &&
            blank(e.key) &&
            !q.locked.contains(e.key) &&
            !(e.key == 'year' && !_yearFits(db, s, '${e.value}')))
          e.key: e.value,
    };
    if (fills.isNotEmpty) cat.fillSong(p.id, fills, author: kFillAuthor);
    var got = 0;
    if (p.art.isNotEmpty) {
      got = applyArt(
        db,
        artWants(db, now: now, song: p.id)[p.id] ?? const ArtWants(),
        p.art,
        now: now,
      );
    }
    db.execute(
      'INSERT OR REPLACE INTO song_lookups (uid, key, verdict, at) '
      'VALUES (?, ?, ?, ?)',
      [s['uid'], p.key, p.verdict.name, _secs(now ?? DateTime.now())],
    );
    db.execute('RELEASE fill');
    return fills.length + got;
  } catch (_) {
    db.execute('ROLLBACK TO fill');
    db.execute('RELEASE fill');
    rethrow;
  }
}

/// Whether [year] goes with the rest of the album: songs beside it that all
/// say another year are the edition the listener has.
bool _yearFits(Database db, Map<String, Object?> song, String year) {
  final album = '${song['album'] ?? ''}'.trim();
  if (album.isEmpty || song['album_id'] == null) return true;
  final others = {
    for (final r in db.select(
      'SELECT DISTINCT year FROM songs WHERE album_id = ? AND id != ? '
      "AND COALESCE(TRIM(year), '') != ''",
      [song['album_id'], song['id']],
    ))
      '${r['year']}'.trim(),
  };
  return others.isEmpty || others.any((y) => y.startsWith(year));
}

/// What was filled in on this device and still stands, newest first:
/// `{song, uid, title, artist, album, rev, at, fields: {field: value}}`.
List<Map<String, Object?>> recentFills(Database db, {int limit = 100}) => [
  for (final r in db.select(
    'SELECT r.song_id, r.rev, MAX(r.at) AS at, s.uid, s.title, s.artist, '
    's.album, json_group_object(r.field, r.after) AS fields '
    'FROM song_revisions r JOIN songs s ON s.id = r.song_id '
    'WHERE r.author = ? AND $_stands '
    'GROUP BY r.song_id, r.rev ORDER BY MAX(r.id) DESC LIMIT ?',
    [kFillAuthor, limit],
  ))
    {
      'song': r['song_id'],
      'uid': r['uid'],
      'title': r['title'],
      'artist': r['artist'],
      'album': r['album'],
      'rev': r['rev'],
      'at': r['at'],
      'fields': jsonDecode(r['fields'] as String),
    },
];

/// The revision `r` was not changed again since, on song `s`.
const _stands =
    'NOT EXISTS (SELECT 1 FROM song_revisions n WHERE n.song_id = r.song_id '
    'AND n.field = r.field AND n.id > r.id)';

/// Takes back what was filled in: of the song, album or artist [uid], or
/// everything, pictures too. It stays empty from then on (it counts as
/// emptied on purpose). Returns how many changed.
int undoFills(Catalogue cat, {String? uid}) {
  final art = uid == null || uid.startsWith('a:') || uid.startsWith('b:')
      ? undoArt(cat, uid: uid)
      : 0;
  final songs = <int>{};
  cat.db.execute('SAVEPOINT unfill');
  try {
    for (final r in cat.db.select(
      'SELECT DISTINCT r.song_id, r.rev FROM song_revisions r '
      'JOIN songs s ON s.id = r.song_id '
      'WHERE r.author = ? AND $_stands ${uid == null ? '' : 'AND s.uid = ?'} '
      'ORDER BY r.rev DESC',
      [kFillAuthor, ?uid],
    )) {
      cat.revert(r['song_id'] as int, r['rev'] as int);
      songs.add(r['song_id'] as int);
    }
    cat.db.execute('RELEASE unfill');
  } catch (_) {
    cat.db.execute('ROLLBACK TO unfill');
    cat.db.execute('RELEASE unfill');
    rethrow;
  }
  return songs.length + art;
}

/// After so many songs it stops once and shows what they brought, so people
/// judge real results before it goes on.
const firstLook = 20;

/// How many songs were looked up here and answered for.
int songsLooked(Database db) {
  _ensureLookups(db);
  return db
          .select('SELECT COUNT(*) FROM song_lookups WHERE verdict != ?', [
            Verdict.later.name,
          ])
          .first
          .columnAt(0)
      as int;
}

/// How far it is: `songs` that can be looked up, how many are `waiting`, how
/// many were `looked` up here ([songsLooked]) and `filled` here, and the
/// `covers` and artists' `pictures` found online.
Map<String, int> fillCounts(Database db, {DateTime? now}) {
  final art = artCounts(db);
  int n(String sql, [List<Object?> args = const []]) =>
      db.select(sql, args).first.columnAt(0) as int;
  return {
    'songs': n(
      "SELECT COUNT(*) FROM songs WHERE COALESCE(TRIM(title), '') != '' "
      "AND COALESCE(TRIM(artist), '') != ''",
    ),
    'waiting': songsToFill(db, now: now).length,
    'looked': songsLooked(db),
    'filled': n(
      'SELECT COUNT(DISTINCT r.song_id) FROM song_revisions r '
      'JOIN songs s ON s.id = r.song_id WHERE r.author = ? AND $_stands',
      [kFillAuthor],
    ),
    'covers': art.covers,
    'pictures': art.pictures,
  };
}

/// The other device that fills in facts for the household, so [self] needn't:
/// a computer that says it does and was there in the last week. Of several,
/// the one with the smallest uid does it ([self] too, when [willing]).
///
/// To a device that is not [willing] (a phone), a computer where it is
/// switched off counts too ([DeviceCan.factsOff]), if no other does it: off
/// at the computer is off, not left to the phones.
DeviceRecord? fillsInstead(
  Database db, {
  required String self,
  required bool willing,
  DateTime? now,
}) {
  final t = now ?? DateTime.now();
  DeviceRecord? off;
  for (final r in db.select('SELECT * FROM devices ORDER BY uid')) {
    final d = DeviceRecord.fromRow(r);
    if (d.uid == self) {
      if (willing) return null;
      continue;
    }
    final does = d.can.contains(DeviceCan.facts);
    if (!does && !d.can.contains(DeviceCan.factsOff)) continue;
    final seen = d.seen;
    if (seen == null || t.difference(seen) >= const Duration(days: 7)) continue;
    if (does) return d;
    off ??= d;
  }
  return willing ? null : off;
}

/// Whether the household has a computer that was there in the last month: it
/// is asked there, then, not on the phones.
bool computerAsks(Database db, {required String self, DateTime? now}) {
  final t = now ?? DateTime.now();
  return [
    for (final r in db.select('SELECT * FROM devices')) DeviceRecord.fromRow(r),
  ].any(
    (d) =>
        d.uid != self &&
        d.role != DeviceRole.phone &&
        d.seen != null &&
        t.difference(d.seen!) < const Duration(days: 30),
  );
}
