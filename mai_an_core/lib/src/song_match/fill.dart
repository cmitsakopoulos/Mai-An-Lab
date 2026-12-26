import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../catalogue.dart';
import '../household.dart' show DeviceCan, DeviceRecord, factsPick;
import '../roles.dart' show DeviceRole;
import 'art.dart';
import 'artists.dart';
import 'engine.dart';
import 'judge.dart';
import 'offers.dart';
import 'sources.dart';

/// Filling in what the matcher proved (5.3), the same on the phone and the
/// Companion. Only blanks are filled, each as an edit by [kFillAuthor], so it
/// syncs and can be undone. It stays in the library ([Catalogue.fillSong]):
/// no music file is written. What a song already says is never questioned.
const kFillAuthor = 'auto';

/// The author of what a person picked from what wasn't proven ([takeOffer]).
/// It stays in the library too, and one Undo takes it back; "Undo all"
/// doesn't, as it was a person's choice.
const kPickAuthor = 'picked';
const _found = "('$kFillAuthor', '$kPickAuthor')";

/// The fields the matcher may fill.
const kFactFields = {'mb_recording', 'isrc', 'track_no', 'year', 'genre'};

/// Those people see; the others are ids that make the next lookup surer.
const kShownFields = {'track_no', 'year', 'genre'};

/// Raised when the matcher learns to tell songs it couldn't before: those it
/// left open with a gap people see are asked about once more.
const kMatchRules = 2;

/// How long a song is left alone after it was looked up with this result, for
/// a source that was away the [fails]th time in a row: that costs as much as
/// any other lookup, so it is tried less and less often.
Duration restAfter(Verdict v, {int fails = 1}) => switch (v) {
  Verdict.later => switch (fails) {
    <= 1 => const Duration(hours: 6),
    2 => const Duration(days: 1),
    3 => const Duration(days: 3),
    _ => const Duration(days: 7),
  },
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
    this.offers = const {},
    this.art = const [],
    this.artists = const [],
    this.parts = const {},
    this.away = false,
  });

  factory FillPlan.of(
    SongFinding f, {
    List<ArtAnswer> art = const [],
    List<ArtistAnswer> artists = const [],
  }) => FillPlan(
    art: art,
    artists: artists,
    parts: {for (final n in f.query.joint) n: f.parts[n]},
    away: f.unavailable.isNotEmpty,
    id: f.query.id,
    key: lookupKey(f.query),
    verdict: f.verdict,
    fills: {
      for (final x in f.fields)
        if (x.action == FieldAction.fill) x.field: x.value,
    },
    offers: offersOf(f, fields: kShownFields),
  );

  final int id;

  /// [lookupKey] of the song as it was asked about.
  final String key;
  final Verdict verdict;
  final Map<String, Object> fills;

  /// What sources say of the blanks people see, proven or not ([offersOf]).
  final Map<String, List<FactOffer>> offers;

  /// Pictures looked for on the way.
  final List<ArtAnswer> art;

  /// Those the song is by, where that was asked too.
  final List<ArtistAnswer> artists;

  /// The acts that joint names stand for ([SongFinding.parts]); null where
  /// nobody said.
  final Map<String, List<String>?> parts;

  /// Some source couldn't be asked.
  final bool away;
}

/// What a lookup's answer hangs on: when one of these changes, the song is
/// looked up again.
String lookupKey(SongQuery q) => [
  Catalogue.fold(q.title),
  Catalogue.fold(q.artist),
  Catalogue.fold(q.album),
  q.seconds?.round() ?? '',
].join('\u0000');

/// Which songs were looked up here, by uid, with what sources offered
/// (`offers`, null before they were kept), the fields someone said to leave
/// blank (`passed`), the [kMatchRules] it was asked by and how many times in a
/// row a source was away (`fails`). Each device keeps its own.
void _ensureLookups(Database db) {
  db.execute('''
  CREATE TABLE IF NOT EXISTS song_lookups (
    uid     TEXT PRIMARY KEY,
    key     TEXT NOT NULL,
    verdict TEXT NOT NULL,
    at      REAL NOT NULL,
    offers  TEXT,
    passed  TEXT,
    rules   INTEGER,
    fails   INTEGER
  ) WITHOUT ROWID''');
  final has = {
    for (final r in db.select(
      "SELECT name FROM pragma_table_info('song_lookups')",
    ))
      r['name'],
  };
  for (final (c, type) in const [
    ('offers', 'TEXT'),
    ('passed', 'TEXT'),
    ('rules', 'INTEGER'),
    ('fails', 'INTEGER'),
  ]) {
    if (!has.contains(c)) {
      db.execute('ALTER TABLE song_lookups ADD COLUMN $c $type');
    }
  }
}

Set<String> _passed(Object? json) {
  if (json is! String) return const {};
  try {
    return {for (final f in jsonDecode(json) as List) '$f'};
  } catch (_) {
    return const {};
  }
}

double _secs(DateTime t) => t.millisecondsSinceEpoch / 1000;

Set<String> _lacks(SongQuery q) => {
  if (q.mbRecording == null) 'mb_recording',
  if (q.isrc == null) 'isrc',
  if (q.trackNo == null) 'track_no',
  if (q.year == null) 'year',
  if (q.genre == null) 'genre',
}.difference(q.locked);

/// The songs to look up now: those that lack something and weren't looked up
/// lately, and one for each album without a cover, artist without a picture or
/// genres and a country, and joint name nobody took apart yet (unless [art] is
/// false). First those with
/// a gap people see, then those that only lack an id (none of these without
/// [ids]); newest first. With [fresh], only those never looked up as they are
/// now: the rest can wait for a better moment. With [since], only songs added
/// after that: for a phone that stands in for a computer that is away.
List<SongQuery> songsToFill(
  Database db, {
  int? limit,
  DateTime? now,
  bool art = true,
  bool ids = true,
  bool fresh = false,
  DateTime? since,
}) {
  _ensureLookups(db);
  final t = _secs(now ?? DateTime.now());
  final looked = {
    for (final r in db.select(
      'SELECT s.id, l.key, l.verdict, l.at, l.passed, '
      'l.offers IS NULL AS old, COALESCE(l.rules, 0) AS rules, '
      'COALESCE(l.fails, 1) AS fails FROM song_lookups l '
      'JOIN songs s ON s.uid = l.uid',
    ))
      r['id'] as int: r,
  };
  bool isNew(SongQuery q) => looked[q.id]?['key'] != lookupKey(q);
  bool due(SongQuery q) {
    if (isNew(q)) return true;
    final l = looked[q.id]!;
    final v = Verdict.values.asNameMap()[l['verdict']] ?? Verdict.later;
    // From before what isn't sure was kept, or before the matcher knew
    // better: once more, for that.
    if ((v == Verdict.sure
            ? l['old'] == 1
            : v != Verdict.later && (l['rules'] as int) < kMatchRules) &&
        _lacks(q).any(kShownFields.contains)) {
      return true;
    }
    final age = t - (l['at'] as num);
    // A clock set back must not put a lookup off for years.
    return age < 0 || age >= restAfter(v, fails: l['fails'] as int).inSeconds;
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

  final added = since == null
      ? null
      : {
          for (final r in db.select('SELECT id FROM songs WHERE created > ?', [
            _secs(since),
          ]))
            r['id'] as int,
        };

  final out = <SongQuery>[], unseen = <SongQuery>[];
  for (final q in songsToMatch(db, all: true).reversed) {
    final w = wants[q.id];
    // Each is counted, whichever of them it is for.
    final asks = [
      if (w != null) ...[
        turn(w.cover),
        for (final a in w.artists) ...[
          turn(a.picture ? a.uid : null),
          turn(a.facts ? artistFactsKey(a.uid) : null),
        ],
        for (final n in w.joint) turn(jointKey(n)),
      ],
    ].contains(true);
    final lacks = _lacks(q).difference(_passed(looked[q.id]?['passed']));
    if (!asks && !(lacks.isNotEmpty && due(q))) continue;
    final seen = asks || lacks.any(kShownFields.contains);
    if (!seen && !ids || fresh && !isNew(q)) continue;
    if (added != null && !added.contains(q.id)) continue;
    (seen ? out : unseen).add(
      w == null
          ? q
          : q.wanting(cover: w.cover, artists: w.artists, joint: w.joint),
    );
    if (out.length == limit) return out;
  }
  out.addAll(unseen);
  return limit == null || out.length <= limit ? out : out.sublist(0, limit);
}

/// Does what [p] says to its song, unless the song changed since it was
/// asked about (it is looked up again then). Checked again here, field by
/// field: only what is still blank, and not emptied on purpose, is filled.
/// Returns how many things were filled in.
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
    final passed = _passed(
      db.select('SELECT passed FROM song_lookups WHERE uid = ?', [
        s['uid'],
      ]).firstOrNull?['passed'],
    );
    final fills = <String, Object?>{
      for (final e in p.fills.entries)
        if (kFactFields.contains(e.key) &&
            blank(e.key) &&
            !q.locked.contains(e.key) &&
            !passed.contains(e.key) &&
            !(e.key == 'year' && !_yearFits(db, s, '${e.value}')))
          e.key: e.value,
    };
    if (fills.isNotEmpty) cat.fillSong(p.id, fills, author: kFillAuthor);
    var got = 0;
    if (p.art.isNotEmpty || p.artists.isNotEmpty || p.parts.isNotEmpty) {
      final wants =
          artWants(db, now: now, song: p.id)[p.id] ?? const ArtWants();
      got = applyArt(db, wants, p.art, now: now);
      for (final a in p.artists) {
        if (applyArtist(db, wants, a, now: now)) got++;
      }
      got += applyParts(cat, wants, p.parts, later: p.away, now: now);
    }
    db.execute(
      'INSERT INTO song_lookups (uid, key, verdict, at, offers, rules, fails) '
      'VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT (uid) DO UPDATE SET '
      'fails = CASE WHEN excluded.fails = 0 THEN 0 '
      'WHEN key = excluded.key THEN COALESCE(fails, 0) + 1 ELSE 1 END, '
      'key = excluded.key, verdict = excluded.verdict, at = excluded.at, '
      'offers = excluded.offers, rules = excluded.rules',
      [
        s['uid'],
        p.key,
        p.verdict.name,
        _secs(now ?? DateTime.now()),
        encodeOffers(p.offers),
        kMatchRules,
        p.verdict == Verdict.later ? 1 : 0,
      ],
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

/// The songs with a blank that sources offered something for and that wasn't
/// proven, newest first: nothing is done with it until someone says so
/// ([takeOffer], [leaveOffer]). `{song, uid, title, artist, album, verdict,
/// fields: {field: [{value, from}]}}`.
List<Map<String, Object?>> factOffers(Database db, {int? limit}) {
  _ensureLookups(db);
  final rows = db.select(
    'SELECT s.id, l.* FROM song_lookups l JOIN songs s ON s.uid = l.uid '
    "WHERE COALESCE(l.offers, '{}') != '{}' ORDER BY l.at DESC, s.id DESC",
  );
  if (rows.isEmpty) return [];
  final songs = {for (final q in songsToMatch(db)) q.id: q};
  final out = <Map<String, Object?>>[];
  for (final r in rows) {
    final q = songs[r['id']];
    // Changed since: it is looked up again.
    if (q == null || r['key'] != lookupKey(q)) continue;
    final open = _lacks(q).difference(_passed(r['passed']));
    final fields = {
      for (final e in decodeOffers(r['offers']).entries)
        if (open.contains(e.key) && e.value.isNotEmpty)
          e.key: [for (final o in e.value) o.toJson()],
    };
    if (fields.isEmpty) continue;
    out.add({
      'song': q.id,
      'uid': r['uid'],
      'title': q.title,
      'artist': q.artist,
      'album': q.album,
      'verdict': r['verdict'],
      'fields': fields,
    });
    if (out.length == limit) break;
  }
  return out;
}

/// Fills [field] of song [uid] with [value], which must be one that was
/// offered ([factOffers]). False when it isn't, or the field was filled since.
bool takeOffer(Catalogue cat, String uid, String field, Object? value) {
  for (final o in factOffers(cat.db)) {
    if (o['uid'] != uid) continue;
    final offers = (o['fields'] as Map)[field] as List? ?? const [];
    for (final x in offers.cast<Map<String, Object?>>()) {
      if ('${x['value']}' != '$value') continue;
      cat.fillSong(o['song'] as int, {field: x['value']}, author: kPickAuthor);
      return true;
    }
  }
  return false;
}

/// [field] of song [uid] stays blank: it is neither offered nor filled in
/// again here.
bool leaveOffer(Database db, String uid, String field) {
  _ensureLookups(db);
  final r = db.select('SELECT passed FROM song_lookups WHERE uid = ?', [uid]);
  if (r.isEmpty || !kShownFields.contains(field)) return false;
  db.execute('UPDATE song_lookups SET passed = ? WHERE uid = ?', [
    jsonEncode([
      ...{..._passed(r.first['passed']), field},
    ]),
    uid,
  ]);
  return true;
}

/// What was filled in on this device and still stands: songs that got
/// something people see ([kShownFields]) before those with only an ID, newest
/// first:
/// `{song, uid, title, artist, album, rev, at, fields: {field: value}}`, with
/// `picked` when a person chose some of it ([takeOffer]).
List<Map<String, Object?>> recentFills(Database db, {int limit = 100}) => [
  for (final r in db.select(
    'SELECT r.song_id, MAX(r.rev) AS rev, MAX(r.at) AS at, s.uid, s.title, '
    's.artist, s.album, MAX(r.author = ?) AS picked, json_group_object(r.field, r.after) AS fields '
    'FROM song_revisions r JOIN songs s ON s.id = r.song_id '
    'WHERE r.author IN $_found AND $_stands '
    'GROUP BY r.song_id ORDER BY '
    "MAX(r.field IN (${kShownFields.map((f) => "'$f'").join(', ')})) DESC, "
    'MAX(r.id) DESC LIMIT ?',
    [kPickAuthor, limit],
  ))
    {
      'song': r['song_id'],
      'uid': r['uid'],
      'title': r['title'],
      'artist': r['artist'],
      'album': r['album'],
      'rev': r['rev'],
      'at': r['at'],
      if (r['picked'] == 1) 'picked': true,
      'fields': jsonDecode(r['fields'] as String),
    },
];

/// The revision `r` was not changed again since, on song `s`.
const _stands =
    'NOT EXISTS (SELECT 1 FROM song_revisions n WHERE n.song_id = r.song_id '
    'AND n.field = r.field AND n.id > r.id)';

/// Takes back what was filled in: of the song, album or artist [uid], or
/// everything but what a person picked, pictures too. It stays empty from then on (it counts as
/// emptied on purpose). [of] keeps it to `pictures` (covers and artists'
/// pictures), `artists` (their genres and countries) or `songs`. Returns how
/// many changed.
int undoFills(Catalogue cat, {String? uid, String? of}) {
  final other = uid == null || uid.startsWith('a:') || uid.startsWith('b:');
  final art =
      (other && (of ?? 'pictures') == 'pictures' ? undoArt(cat, uid: uid) : 0) +
      (other && (of ?? 'artists') == 'artists'
          ? undoArtists(cat.db, uid: uid)
          : 0);
  if ((of ?? 'songs') != 'songs') return art;
  final songs = <int>{};
  cat.db.execute('SAVEPOINT unfill');
  try {
    for (final r in cat.db.select(
      'SELECT DISTINCT r.song_id, r.rev FROM song_revisions r '
      'JOIN songs s ON s.id = r.song_id '
      'WHERE r.author ${uid == null ? "= '$kFillAuthor'" : 'IN $_found'} '
      'AND $_stands ${uid == null ? '' : 'AND s.uid = ?'} '
      'ORDER BY r.rev DESC',
      [?uid],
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

/// What a page asks to take back ([undoFills]): `{undo: uid}` or `{undo:
/// [uid, …]}`, with `of` for only that of it, or `{undoAll: true}` or
/// `{undoAll: 'songs'}` for all of one kind. Null when it asks for nothing.
int? undoAsked(Catalogue cat, Map<String, Object?> b) {
  final of = b['of'] as String?;
  return switch ((b['undo'], b['undoAll'])) {
    (final String uid, _) when uid.isNotEmpty => undoFills(
      cat,
      uid: uid,
      of: of,
    ),
    (final List<Object?> uids, _) => [
      for (final uid in uids)
        if (uid is String && uid.isNotEmpty) undoFills(cat, uid: uid, of: of),
    ].fold<int>(0, (n, x) => n + x),
    (_, true) => undoFills(cat),
    (_, final String kind) => undoFills(cat, of: kind),
    _ => null,
  };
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
/// many were `looked` up here ([songsLooked]) and `filled` here with something
/// people see ([kShownFields]; `ids` got only the rest), the `covers`,
/// artists' `pictures` and `artists` found online, and the covers `left` to
/// other devices for now, `leftTo` those ([coversLeft]), and the songs with
/// something `unsure` for a person to look at ([factOffers]). [ids] as for
/// [songsToFill].
Map<String, Object> fillCounts(Database db, {DateTime? now, bool ids = true}) {
  final art = artCounts(db), left = coversLeft(db, now: now);
  int n(String sql, [List<Object?> args = const []]) =>
      db.select(sql, args).first.columnAt(0) as int;
  int songsWith(Set<String> fields) => n(
    'SELECT COUNT(DISTINCT r.song_id) FROM song_revisions r '
    'JOIN songs s ON s.id = r.song_id WHERE r.author IN $_found '
    'AND $_stands '
    "AND r.field IN (${fields.map((f) => "'$f'").join(', ')})",
  );
  final all = songsWith(kFactFields), shown = songsWith(kShownFields);
  return {
    'songs': n(
      "SELECT COUNT(*) FROM songs WHERE COALESCE(TRIM(title), '') != '' "
      "AND COALESCE(TRIM(artist), '') != ''",
    ),
    'waiting': songsToFill(db, now: now, ids: ids).length,
    'looked': songsLooked(db),
    'filled': shown,
    'ids': all - shown,
    'covers': art.covers,
    'pictures': art.pictures,
    'artists': foundArtistCount(db),
    'left': left.covers,
    'leftTo': left.devices,
    'unsure': factOffers(db).length,
  };
}

/// How long a computer that was not there still counts, to the phones.
const kComputerAway = Duration(days: 30);

/// The other device that fills in facts for the household, so [self] needn't:
/// the one that was picked ([pickFacts]), also where it is switched off or not
/// there. Nobody picked: a computer that says it does and was there in the
/// last week. Of several, the one with the smallest uid does it ([self] too,
/// when [willing]).
///
/// To a device that is not [willing] (a phone), a computer where it is
/// switched off counts too ([DeviceCan.factsOff]), if no other does it: off
/// at the computer is off, not left to the phones. And one that does it counts
/// for [kComputerAway]: the phone stands in for it until it is back.
DeviceRecord? fillsInstead(
  Database db, {
  required String self,
  required bool willing,
  DateTime? now,
}) {
  final pick = factsPick(db).uid;
  if (pick == self) return null;
  final t = now ?? DateTime.now();
  DeviceRecord? off;
  for (final r in db.select('SELECT * FROM devices ORDER BY uid')) {
    final d = DeviceRecord.fromRow(r);
    if (pick != null) {
      if (d.uid == pick) return d;
      continue;
    }
    if (d.uid == self) {
      if (willing) return null;
      continue;
    }
    if (d.isPhone) continue;
    final does = d.can.contains(DeviceCan.facts);
    if (!does && !d.can.contains(DeviceCan.factsOff)) continue;
    final seen = d.seen;
    final long = does && !willing ? kComputerAway : const Duration(days: 7);
    if (seen == null || t.difference(seen) >= long) continue;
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
        t.difference(d.seen!) < kComputerAway,
  );
}
