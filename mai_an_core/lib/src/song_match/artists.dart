import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../entities.dart';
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
  });

  final String uid;
  final ArtistFacts? facts;

  /// The song led to the artist: no other song need be tried.
  final bool known;

  /// It couldn't be asked: tried again in a few hours.
  final bool later;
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

/// Writes [facts] where the artist [uid] has nothing. Returns whether genres
/// or a country came with it.
bool fillArtist(Database db, String uid, ArtistFacts facts) {
  final a = db.select('SELECT * FROM artists WHERE uid = ?', [uid]).firstOrNull;
  if (a == null) return false;
  final emptied = emptiedArtistFacts(db);
  final fills = <String, String>{
    for (final (f, v) in [
      ('mbid', facts.id),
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
  db.execute(
    'UPDATE artists SET genres = ?, country = ?, area = ?, found = ? '
    'WHERE id = ?',
    [
      genres == null
          ? a['genres']
          : names.isEmpty
          ? null
          : jsonEncode([
              for (final n in names) {'name': n, 'count': 1},
            ]),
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

/// Takes back what was found of artist [uid], or of all: it stays empty.
/// Returns how many artists changed.
int undoArtists(Database db, {String? uid}) {
  var n = 0;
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
