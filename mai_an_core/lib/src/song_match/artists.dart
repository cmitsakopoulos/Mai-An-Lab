import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../entities.dart';
import 'names.dart';
import 'sources.dart';

/// What is known about artists (5.3): genres and a country, in the library's
/// `artists` and nowhere else, so every device has the same. `found` names
/// the facts that were found online; the others a person set, or emptied, and
/// those are never touched.
const kArtistFacts = ['mbid', 'country', 'area', 'genres'];

/// What looking up one artist came to.
class ArtistAnswer {
  const ArtistAnswer(
    this.uid,
    this.facts, {
    this.known = false,
    this.later = false,
    this.own = true,
  });

  final String uid;
  final ArtistFacts? facts;

  /// The song led to the artist: no other song need be tried.
  final bool known;

  /// It couldn't be asked: tried again in a few hours.
  final bool later;

  /// False when [facts] are those of the lead of a joint name.
  final bool own;
}

/// The library's artists by name, to tell who leads a joint one.
class ArtistBook {
  ArtistBook(Database db) {
    for (final r in db.select(
      'SELECT a.*, EXISTS (SELECT 1 FROM song_artists s '
      'WHERE s.artist_id = a.id) OR EXISTS (SELECT 1 FROM albums b '
      'WHERE b.artist_id = a.id) AS used FROM artists a',
    )) {
      _byKey['${r['fold']}'] = _byId[r['id'] as int] = r;
    }
    for (final r in db.select(
      'SELECT alias_key, artist_id FROM artist_aliases',
    )) {
      if (_byId[r['artist_id']] case final a?) _byKey['${r['alias_key']}'] = a;
    }
  }
  final _byId = <int, Row>{}, _byKey = <String, Row>{};

  /// Those with a song or an album.
  Iterable<Row> get used => _byId.values.where((a) => a['used'] == 1);

  /// Whether [name] is what [a] is called, or an alias of it.
  bool isCalled(Row a, String name) =>
      _byKey[Entities.keyOf(name)]?['id'] == a['id'];

  /// Who leads "Ann & The Bobs, Cy": the artist of the library called "Ann &
  /// The Bobs", else "Ann", with songs or albums and, with [has], that. Null
  /// for a name in one piece, or when nobody of them is there.
  Row? lead(String name, {bool Function(Row a)? has}) {
    final self = _byKey[Entities.keyOf(name)];
    for (final n in namesBefore(name)) {
      final a = _byKey[Entities.keyOf(n)];
      if (a == null || a['used'] != 1 || a['id'] == self?['id']) continue;
      if (has == null || has(a)) return a;
    }
    return null;
  }
}

/// Gives artists with a joint name ("Ann & Bo") the genres and country of
/// their lead, where they have none. Returns which got some, by uid.
Set<String> lendFacts(Database db, ArtistBook book) {
  final emptied = emptiedArtistFacts(db);
  final out = <String>{};
  for (final a in book.used) {
    final uid = a['uid'] as String, name = '${a['name']}';
    if (namesBefore(name).isEmpty) continue;
    final fills = <String, Object?>{};
    for (final f in const ['genres', 'country']) {
      if (!artistBlank(a[f]) || emptied.contains('$uid|$f')) continue;
      final from = book.lead(name, has: (l) => !artistBlank(l[f]));
      if (from == null) continue;
      fills[f] = from[f];
      if (f == 'country' && !artistBlank(from['area'])) {
        fills['area'] = from['area'];
      }
    }
    if (fills.isEmpty) continue;
    db.execute(
      'UPDATE artists SET ${fills.keys.map((f) => '$f = ?').join(', ')}, '
      'found = ? WHERE uid = ?',
      [...fills.values, _list(_found(a['found'])..addAll(fills.keys)), uid],
    );
    out.add(uid);
  }
  return out;
}

/// The key of an artist's facts in `art_lookups`, beside the artist's picture.
String artistFactsKey(String uid) => 'f:$uid';

bool artistBlank(Object? v) => v == null || v == '' || v == '[]';

Set<String> _found(Object? v) =>
    '${v ?? ''}'.split(',').where((f) => f.isNotEmpty).toSet();

/// The artists' facts someone emptied on purpose, here or on another device:
/// `uid|field`.
Set<String> emptiedArtistFacts(Database db) =>
    db.select("SELECT 1 FROM sqlite_master WHERE name = 'sync_log'").isEmpty
    ? const {}
    : {
        for (final r in db.select(
          "SELECT key, field FROM sync_log WHERE entity = 'artist' "
          "AND field IN ('genres', 'country') AND value = 'null'",
        ))
          '${r['key']}|${r['field']}',
      };

/// Artist [a] (as it was) now says [now] of its genres or country: joint names
/// that had these from it ([lendFacts]) say the same.
void _lentFollow(Database db, Row a, Map<String, Object?> now) {
  if (now.isEmpty) return;
  final book = ArtistBook(db);
  for (final to in book.used) {
    final name = '${to['name']}', found = _found(to['found']);
    if (found.isEmpty || namesBefore(name).isEmpty) continue;
    final set = <String, Object?>{
      for (final MapEntry(key: f, value: v) in now.entries)
        if (found.contains(f) &&
            to[f] == a[f] &&
            to[f] != v &&
            book.lead(name, has: (l) => !artistBlank(l[f]))?['id'] == a['id'])
          f: v,
    };
    if (set.isEmpty) continue;
    if (set.containsKey('country')) set['area'] = null;
    db.execute(
      'UPDATE artists SET ${set.keys.map((f) => '$f = ?').join(', ')}, '
      'found = ? WHERE id = ?',
      [
        ...set.values,
        _list(
          found..removeAll({
            for (final e in set.entries)
              if (artistBlank(e.value)) e.key,
          }),
        ),
        to['id'],
      ],
    );
  }
}

/// Writes [facts] where the artist [uid] has nothing. Returns whether genres
/// or a country came with it. Without its id when they aren't its [own].
bool fillArtist(Database db, String uid, ArtistFacts facts, {bool own = true}) {
  final a = db.select('SELECT * FROM artists WHERE uid = ?', [uid]).firstOrNull;
  if (a == null) return false;
  final emptied = emptiedArtistFacts(db);
  final fills = <String, String>{
    for (final (f, v) in [
      ('mbid', own ? facts.id : null),
      ('country', facts.country),
      ('area', facts.area),
      (
        'genres',
        facts.genres.isEmpty
            ? null
            : jsonEncode([
                for (final g in facts.genres)
                  {'name': g.name, 'count': g.count},
              ]),
      ),
    ])
      if (v != null && artistBlank(a[f]) && !emptied.contains('$uid|$f')) f: v,
  };
  // An area goes with the country it was found with.
  if (!artistBlank(a['country']) || emptied.contains('$uid|country')) {
    fills.remove('area');
  }
  if (!fills.containsKey('genres') && !fills.containsKey('country')) {
    return false;
  }
  final found = _found(a['found'])..addAll(fills.keys);
  db.execute(
    'UPDATE artists SET ${fills.keys.map((f) => '$f = ?').join(', ')}, '
    'found = ? WHERE uid = ?',
    [...fills.values, _list(found), uid],
  );
  return true;
}

String? _list(Set<String> found) {
  final l = [
    for (final f in kArtistFacts)
      if (found.contains(f)) f,
  ];
  return l.isEmpty ? null : l.join(',');
}

/// A person's own word on the artist called [name]: it replaces what was
/// there, and nothing found online takes its place. Null leaves a fact as it
/// is; an empty one is emptied. False when the library has no such artist.
bool setArtist(
  Database db,
  String name, {
  List<String>? genres,
  String? country,
}) {
  final a = db.select('SELECT * FROM artists WHERE fold = ?', [
    Entities.keyOf(name),
  ]).firstOrNull;
  if (a == null) return false;
  final cc = (country ?? '${a['country'] ?? ''}').trim().toUpperCase();
  final names = <String>{
    for (final g in genres ?? const <String>[])
      if (g.trim().isNotEmpty) g.trim(),
  };
  final keep = '${a['country'] ?? ''}' == cc;
  final found = _found(a['found'])
    ..removeAll({
      if (genres != null) 'genres',
      if (country != null) 'country',
      if (!keep) 'area',
    });
  final says = genres == null
      ? a['genres']
      : names.isEmpty
      ? null
      : jsonEncode([
          for (final n in names) {'name': n, 'count': 1},
        ]);
  _lentFollow(db, a, {
    if (genres != null) 'genres': says,
    if (country != null) 'country': cc.isEmpty ? null : cc,
  });
  db.execute(
    'UPDATE artists SET genres = ?, country = ?, area = ?, found = ? '
    'WHERE id = ?',
    [
      says,
      cc.isEmpty ? null : cc,
      keep ? a['area'] : null,
      _list(found),
      a['id'],
    ],
  );
  return true;
}

/// The artists whose genres or country were found online, newest first:
/// `{uid, artist, genres: [name], country}`.
List<Map<String, Object?>> foundArtists(Database db, {int limit = 100}) => [
  for (final r in db.select(
    'SELECT a.uid, a.name, a.genres, a.country, a.found FROM artists a '
    "LEFT JOIN sync_log l ON l.entity = 'artist' AND l.key = a.uid "
    "AND l.field = 'found' WHERE a.found IS NOT NULL "
    "AND (a.found LIKE '%genres%' OR a.found LIKE '%country%') "
    'ORDER BY l.clock DESC, a.id DESC LIMIT ?',
    [limit],
  ))
    {
      'uid': r['uid'],
      'artist': r['name'],
      if (_found(r['found']).contains('genres'))
        'genres': [
          for (final g in jsonDecode('${r['genres'] ?? '[]'}') as List)
            if (g is Map) '${g['name']}',
        ],
      if (_found(r['found']).contains('country')) 'country': r['country'],
    },
];

int foundArtistCount(Database db) =>
    db
            .select(
              "SELECT COUNT(*) FROM artists WHERE found LIKE '%genres%' "
              "OR found LIKE '%country%'",
            )
            .first
            .columnAt(0)
        as int;

/// Takes back what was found of artist [uid], or of all: it stays empty. What
/// it lent to joint names ([lendFacts]) goes with it. Returns how many artists
/// changed.
int undoArtists(Database db, {String? uid}) {
  var n = 0;
  if (uid != null) {
    final a = db.select('SELECT * FROM artists WHERE uid = ?', [
      uid,
    ]).firstOrNull;
    if (a != null) {
      final had = _found(a['found']);
      _lentFollow(db, a, {
        for (final f in const ['genres', 'country'])
          if (had.contains(f)) f: null,
      });
    }
  }
  for (final r in db.select(
    'SELECT id, found FROM artists WHERE found IS NOT NULL '
    '${uid == null ? '' : 'AND uid = ?'}',
    [?uid],
  )) {
    final f = _found(r['found']).intersection(kArtistFacts.toSet());
    db.execute(
      'UPDATE artists SET ${[for (final x in f) '$x = NULL', 'found = NULL'].join(', ')} '
      'WHERE id = ?',
      [r['id']],
    );
    if (f.contains('genres') || f.contains('country')) n++;
  }
  return n;
}
