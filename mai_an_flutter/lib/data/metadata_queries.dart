import 'dart:convert';

import 'package:mai_an_core/catalogue.dart' show Entities;
import 'package:mai_an_core/song_match.dart'
    show artistBlank, emptiedArtistFacts, setArtist;
import 'package:sqlite3/sqlite3.dart';

import '../core/db_worker.dart';
import '../core/py_json.dart';
import '../core/py_text.dart';
import '../core/py_values.dart';
import '../stations/genre_taxonomy.dart';
import 'assistant_queries.dart' show artistEnrichmentJob, cleanSourceTags;
import 'catalogue_sync.dart' show catalogueOf;

/// Phase 7a: the artist-metadata writes and reads of `db_manager.py` behind
/// the metadata audit, artist aliases and the workbench — as DB isolate jobs.
/// What is known of an artist is in the library's `artists` (5.3) and written
/// there only; `artist_enrichment` is a view of it with the old columns.

Map<String, Object?> _rowMap(Row r) => {for (final c in r.keys) c: r[c]};

Object? _decode(Object? raw, Object fallback) {
  if (raw is! String || raw.isEmpty) return fallback;
  try {
    return jsonDecode(raw);
  } catch (_) {
    return fallback;
  }
}

/// Python's `(g.get("name") if isinstance(g, dict) else str(g))`.
String? genreName(Object? g) => g is Map
    ? (g['name'] is String ? g['name'] as String : null)
    : (g == null ? 'None' : pyStr(g));

void _transaction(Database db, void Function() body) {
  db.execute('BEGIN');
  try {
    body();
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
}

// ── an artist's genres and country ──────────────────────────────────────────

/// The user's own answer for one artist: nothing found online replaces it.
DbJob<bool> setManualArtistEnrichmentJob(
  String artistName, {
  String? country,
  List<String>? genres,
}) =>
    (db) => setArtist(
      db,
      artistName,
      genres: genres ?? const [],
      country: country ?? '',
    );

const _artistFacts = ['mbid', 'country', 'area', 'genres'];

/// Gives the artist called [name] what [facts] say (a row kept from
/// elsewhere: `source` 'manual' for a person's own word, or `found`) where
/// it has nothing.
void _giveArtist(Database db, String name, Map<String, Object?> facts) {
  final a = db.select('SELECT * FROM artists WHERE fold = ?', [
    Entities.keyOf(name),
  ]).firstOrNull;
  if (a == null) return;
  final emptied = emptiedArtistFacts(db);
  final gives = {
    for (final f in _artistFacts)
      if (facts[f] is String &&
          !artistBlank(facts[f]) &&
          artistBlank(a[f]) &&
          !emptied.contains('${a['uid']}|$f'))
        f: facts[f] as String,
  };
  // An area goes with the country it came with.
  if (!gives.containsKey('country')) gives.remove('area');
  if (gives.isEmpty) return;
  final was = facts.containsKey('found')
      ? '${facts['found'] ?? ''}'.split(',').toSet()
      : facts['source'] == 'manual'
      ? const {'mbid', 'area'}
      : _artistFacts.toSet();
  final found = {
    ...'${a['found'] ?? ''}'.split(','),
    for (final f in gives.keys)
      if (was.contains(f)) f,
  };
  db.execute(
    'UPDATE artists SET ${gives.keys.map((f) => '$f = ?').join(', ')}, '
    'found = ? WHERE id = ?',
    [
      ...gives.values,
      switch (_artistFacts.where(found.contains).join(',')) {
        '' => null,
        final l => l,
      },
      a['id'],
    ],
  );
}

/// Until 5.3 the phone kept what it knew of artists in a table of its own.
/// It moves into the library, where every device has it, once: the old table
/// stays on disk under another name. Matches nobody had confirmed are left
/// behind.
void moveArtistFacts(Database db) {
  const old = 'artist_enrichment';
  if (db.select(
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
    [old],
  ).isEmpty) {
    return;
  }
  _transaction(db, () {
    for (final r in db.select(
      "SELECT * FROM $old WHERE COALESCE(status, 'ok') = 'ok'",
    )) {
      _giveArtist(db, r['artist_name'] as String, {
        for (final f in [..._artistFacts, 'source']) f: r[f],
      });
    }
    db.execute('DROP TABLE IF EXISTS ${old}_before_5_3');
    db.execute('ALTER TABLE $old RENAME TO ${old}_before_5_3');
  });
}

/// `set_artists_genres` (refresh left to the caller): REPLACE many artists'
/// genres with one list; each keeps its country unless [country] is given.
DbJob<int> setArtistsGenresJob(
  List<String> names,
  List<String> genres, {
  String? country,
}) => (db) {
  final tags = <String>[];
  for (final g in genres) {
    final t = pyLower(pyStrip(g));
    if (t.isNotEmpty && !tags.contains(t)) tags.add(t);
  }
  final c = pyStrip(country ?? '');
  var n = 0;
  for (final name in names) {
    if (setArtist(db, name, genres: tags, country: c.isEmpty ? null : c)) n++;
  }
  return n;
};

/// `bulk_tag_artists` (refresh left to the caller): MERGE one genre (comma
/// pieces) and/or country into many artists, keeping what each has.
DbJob<int> bulkTagArtistsJob(
  List<String> names, {
  String? genre,
  String? country,
}) => (db) {
  final g = pyLower(pyStrip(genre ?? ''));
  final c = pyStrip(country ?? '');
  if (g.isEmpty && c.isEmpty) return 0;
  var n = 0;
  for (final name in names) {
    final cur = artistEnrichmentJob(name)(db) ?? const {};
    final merged = <String>[
      for (final x in (cur['genres'] as List?) ?? const [])
        if (genreName(x) case final String s) s,
    ];
    for (final piece in g.split(',')) {
      final p = pyLower(pyStrip(piece));
      if (p.isNotEmpty && !merged.any((s) => pyLower(s) == p)) merged.add(p);
    }
    if (setArtist(
      db,
      name,
      genres: g.isEmpty ? null : merged,
      country: c.isEmpty ? null : c,
    )) {
      n++;
    }
  }
  return n;
};

// ── reads ───────────────────────────────────────────────────────────────────

/// `get_genre_vocabulary`: the library's genre tokens, most-attested first,
/// as `[{'name', 'artists'}]`.
DbJob<List<Map<String, Object?>>> genreVocabularyJob([int limit = 60]) => (db) {
  final counts = <String, int>{};
  final display = <String, String>{};
  for (final r in db.select(
    'SELECT genres FROM artist_enrichment '
    "WHERE genres IS NOT NULL AND genres <> '' AND genres <> '[]'",
  )) {
    final Object? parsed;
    try {
      final raw = r.columnAt(0);
      parsed = jsonDecode(raw is String && raw.isNotEmpty ? raw : '[]');
    } catch (_) {
      continue;
    }
    if (parsed is! List) continue;
    final seen = <String>{};
    for (final g in parsed) {
      final name = pyStrip(genreName(g) ?? '');
      if (name.isEmpty) continue;
      final key = pyLower(name);
      if (!seen.add(key)) continue;
      counts[key] = (counts[key] ?? 0) + 1;
      display.putIfAbsent(key, () => name);
    }
  }
  final ordered = counts.entries.toList()
    ..sort((a, b) {
      final c = b.value.compareTo(a.value);
      return c != 0 ? c : pyStrCompare(a.key, b.key);
    });
  return [
    for (final e in ordered.take(limit))
      {'name': display[e.key], 'artists': e.value},
  ];
};

/// `get_library_countries`: `[{'code', 'artists'}]`, most-used first.
List<Map<String, Object?>> libraryCountriesJob(Database db) => [
  for (final r in db.select(
    'SELECT country, COUNT(*) FROM artist_enrichment '
    "WHERE country IS NOT NULL AND country <> '' "
    'GROUP BY country ORDER BY COUNT(*) DESC',
  ))
    if (pyTruthy(r.columnAt(0)))
      {'code': r.columnAt(0), 'artists': r.columnAt(1)},
];

/// `GAP_*` severities.
const kGapBlocking = 0, kGapSuggested = 1, kGapThin = 2, kGapNone = 3;

/// `get_artist_workbench_item`: one artist's workbench row.
DbJob<Map<String, Object?>?> artistWorkbenchItemJob(String name) => (db) {
  if (name.isEmpty) return null;
  final rows = db.select(
    'SELECT a.name AS artist_name, a.track_count AS track_count, '
    'e.country AS country, e.genres AS genres, e.source AS source, '
    'e.status AS status, e.provenance AS provenance, '
    "(SELECT group_concat(al.genre, '|') FROM albums al "
    "   WHERE al.artist_id = a.id AND al.genre IS NOT NULL AND al.genre <> '' "
    ') AS raw_file_genres '
    'FROM artists a LEFT JOIN artist_enrichment e ON e.artist_name = a.name '
    'WHERE a.name = ?',
    [name],
  );
  if (rows.isEmpty) return null;
  final d = _rowMap(rows.first);
  d['genres'] = _decode(d['genres'], <Object?>[]);
  d['provenance'] = _decode(d['provenance'], <String, Object?>{});
  final raw = d.remove('raw_file_genres') as String? ?? '';
  final source = cleanSourceTags(raw.split('|'));
  d['source_genres'] = source;
  final hasGenres = pyTruthy(d['genres']);
  final hasCountry = pyStrip((d['country'] as String?) ?? '').isNotEmpty;
  d['gap_severity'] = hasGenres || hasCountry
      ? kGapThin
      : source.isNotEmpty
      ? kGapSuggested
      : kGapBlocking;
  return d;
};

/// `get_artist_aliases(canonical)`.
DbJob<List<String>> artistAliasesForJob(String canonical) =>
    (db) => [
      for (final r in db.select(
        'SELECT l.alias FROM artist_aliases l '
        'JOIN artists a ON a.id = l.artist_id WHERE a.name = ? '
        'ORDER BY l.alias',
        [canonical],
      ))
        r.columnAt(0) as String,
    ];

/// `get_alias_rejections`: casefolded (a, b) pairs, a < b.
Set<(String, String)> aliasRejections(Database db) => {
  for (final r in db.select('SELECT a, b FROM artist_alias_rejections'))
    (r.columnAt(0) as String, r.columnAt(1) as String),
};

(String, String) _sortedPair(String x, String y) {
  final a = pyCasefold(x), b = pyCasefold(y);
  return pyStrCompare(a, b) <= 0 ? (a, b) : (b, a);
}

/// `reject_alias_pair`: 'not the same artist', never suggested again.
DbJob<void> rejectAliasPairJob(String nameA, String nameB) => (db) {
  final (a, b) = _sortedPair(nameA, nameB);
  db.execute(
    'INSERT OR IGNORE INTO artist_alias_rejections (a, b) VALUES (?, ?)',
    [a, b],
  );
};

/// `get_audit_dismissals`: {(artist casefolded, rule): confirmed country}.
Map<(String, String), String> auditDismissals(Database db) => {
  for (final r in db.select(
    'SELECT artist_name, rule, value FROM metadata_audit_dismissed',
  ))
    (pyCasefold(r.columnAt(0) as String), r.columnAt(1) as String):
        (r.columnAt(2) as String?) ?? '',
};

/// `dismiss_audit_flag`: hide this flag while the country stays [value].
DbJob<void> dismissAuditFlagJob(String artist, String rule, String value) =>
    (db) => db.execute(
      'INSERT OR REPLACE INTO metadata_audit_dismissed (artist_name, rule, value) '
      'VALUES (?, ?, ?)',
      [artist, rule, value],
    );

// ── artist aliases: merge & separate ────────────────────────────────────────

/// `merge_artists`: fold [alias] into [canonical], library-only. Throws a
/// [PyValueError] for two names that aren't two library artists.
DbJob<void> mergeArtistsJob(String alias0, String canonical0) => (db) {
  if (alias0.isEmpty ||
      canonical0.isEmpty ||
      pyCasefold(alias0) == pyCasefold(canonical0)) {
    throw PyValueError('Pick two different artists to merge.');
  }
  _transaction(db, () {
    final ids = <String, (int, String)>{};
    for (final n in [alias0, canonical0]) {
      final rows = db.select('SELECT id, name FROM artists WHERE name = ?', [
        n,
      ]);
      if (rows.isEmpty) {
        throw PyValueError("No artist named '$n' in the library.");
      }
      ids[n] = (
        rows.first.columnAt(0) as int,
        rows.first.columnAt(1) as String,
      );
    }
    final (aId, alias) = ids[alias0]!;
    final (_, canonical) = ids[canonical0]!;

    final row = db.select('SELECT * FROM artists WHERE id = ?', [aId]).first;
    final snapshot = _artistFacts.every((f) => artistBlank(row[f]))
        ? null
        : {
            for (final f in [..._artistFacts, 'found']) f: row[f],
          };

    // Its songs and albums move to the canonical artist; the songs keep
    // the artist their own tags say, which is how a merge is undone.
    catalogueOf(db).entities.setAlias(alias, canonical);

    if (snapshot != null) _giveArtist(db, canonical, snapshot);
    for (final table in const ['artist_releases', 'metadata_audit_dismissed']) {
      db.execute('DELETE FROM $table WHERE artist_name = ?', [alias]);
    }
    db.execute('UPDATE artist_aliases SET enrichment = ? WHERE alias_key = ?', [
      snapshot == null ? null : pyJsonDumps(snapshot),
      Entities.keyOf(alias),
    ]);
  });
};

/// `separate_artist`: undo a merge — the tracks tagged [alias0] go back to
/// an artist of that name with what was known of it, and the pair is never
/// suggested again.
DbJob<void> separateArtistJob(String alias0) => (db) {
  final rows = db.select(
    'SELECT l.alias, a.name AS canonical, l.enrichment FROM artist_aliases l '
    'JOIN artists a ON a.id = l.artist_id WHERE l.alias = ?',
    [alias0],
  );
  if (rows.isEmpty) {
    throw PyValueError("'$alias0' isn't merged into another artist.");
  }
  final alias = rows.first.columnAt(0) as String;
  final canonical = rows.first.columnAt(1) as String;
  final snapshot = rows.first.columnAt(2) as String?;
  _transaction(db, () {
    // The alias is its own artist again: the songs whose tags name it are
    // linked afresh, and an artist of that name is made for them.
    catalogueOf(db).entities.removeAlias(alias);

    final snap = pyTruthy(snapshot) ? jsonDecode(snapshot!) : null;
    if (snap is Map) _giveArtist(db, alias, Map<String, Object?>.from(snap));
    final (a, b) = _sortedPair(alias, canonical);
    db.execute(
      'INSERT OR IGNORE INTO artist_alias_rejections (a, b) VALUES (?, ?)',
      [a, b],
    );
  });
};

// ── album genre normalisation (fix_and_normalize_track_genres) ──────────────

const _placeholder = {
  '',
  'various',
  'various artists',
  'misc',
  'unknown',
  'other',
  'divers',
  'musique diverse',
  'special purpose artist',
  'autre',
};

bool _isPlaceholder(String tag) => _placeholder.contains(pyLower(pyStrip(tag)));

Set<String> _realTokens(String? tag) {
  if (tag == null || tag.isEmpty || _isPlaceholder(tag)) return {};
  return {
    for (final t in genreTokens(tag))
      if (t != 'Unknown' && t != 'Other') t,
  };
}

/// `Counter.most_common(1)[0][0]`, or null for an empty counter.
String? _top(Map<String, int> votes) {
  String? best;
  var bestN = 0;
  for (final MapEntry(:key, :value) in votes.entries) {
    if (best == null || value > bestN) {
      best = key;
      bestN = value;
    }
  }
  return best;
}

String _bucketCsv(Set<String> s) => (s.toList()..sort()).join(',');

/// `fix_and_normalize_track_genres`: album display genres re-derived where
/// they were placeholders or bucket labels, the multi-label `genre_bucket`
/// repaired against the artist's consensus, and a hand-set genre list
/// replacing both. Returns `{'scanned', 'genre_rederived', 'bucket_updated',
/// 'consensus_repaired'}`.
Map<String, Object?> fixAndNormalizeTrackGenresJob(Database db) {
  final rows = [
    for (final r in db.select(
      'SELECT al.id AS album_id, al.genre AS current_genre, '
      'al.genre_bucket AS current_bucket, ar.name AS artist_name, '
      'e.genres AS api_genres, e.status AS api_status, e.source AS api_source '
      'FROM albums al '
      'JOIN artists ar ON ar.id = al.artist_id '
      'LEFT JOIN artist_enrichment e ON e.artist_name = ar.name',
    ))
      _rowMap(r),
  ];

  final byArtist = <String, List<Map<String, Object?>>>{};
  for (final row in rows) {
    byArtist.putIfAbsent(row['artist_name']! as String, () => []).add(row);
  }
  final coreBy = <String, Set<String>>{};
  final unionBy = <String, Set<String>>{};
  final mbBy = <String, Set<String>>{};
  for (final MapEntry(key: artist, value: arows) in byArtist.entries) {
    final albumTokens = [
      for (final r in arows) _realTokens((r['current_genre'] as String?) ?? ''),
    ].where((t) => t.isNotEmpty).toList();
    final votes = <String, int>{};
    for (final toks in albumTokens) {
      for (final t in toks) {
        votes[t] = (votes[t] ?? 0) + 1;
      }
    }
    final n = albumTokens.length;
    final threshold = n > 0 ? (2 > (n + 1) ~/ 2 ? 2 : (n + 1) ~/ 2) : 0;
    coreBy[artist] = {
      for (final e in votes.entries)
        if (e.value >= threshold) e.key,
    };
    unionBy[artist] = votes.keys.toSet();
    final mb = <String>{};
    final first = arows.first;
    if ((first['api_status'] ?? '') == 'ok' && pyTruthy(first['api_genres'])) {
      try {
        for (final g in jsonDecode(first['api_genres']! as String) as List) {
          if (g is Map && pyTruthy(g['name'])) {
            mb.addAll(_realTokens(g['name'] as String));
          }
        }
      } catch (_) {}
    }
    mbBy[artist] = mb;
  }

  final genreUpdates = <(String, int)>[];
  final bucketUpdates = <(String?, int)>[];
  var consensusRepaired = 0;

  for (final row in rows) {
    final albumId = row['album_id']! as int;
    final artist = row['artist_name']! as String;
    final currGenre = pyStrip((row['current_genre'] as String?) ?? '');
    final currBucket = pyStrip((row['current_bucket'] as String?) ?? '');
    final apiStatus = (row['api_status'] as String?) ?? '';
    final apiRaw = row['api_genres'];

    final bucketVotes = <String, int>{};
    var tagsByCount = <String>[];
    if (pyTruthy(apiRaw) && apiStatus == 'ok') {
      try {
        final parsed = jsonDecode(apiRaw! as String);
        if (parsed is List) {
          final scored = <(int, String)>[];
          for (final g in parsed) {
            if (g is Map && pyTruthy(g['name'])) {
              final tagName = g['name'] as String;
              var cnt = _pyIntOr1(g['count']);
              if (cnt < 1) cnt = 1;
              scored.add((cnt, tagName));
              final b = genreBucket(tagName);
              if (b != 'Unknown' && b != 'Other') {
                bucketVotes[b] = (bucketVotes[b] ?? 0) + cnt;
              }
            }
          }
          final idx = [for (var i = 0; i < scored.length; i++) i]
            ..sort((a, b) {
              final c = scored[b].$1.compareTo(scored[a].$1);
              return c != 0 ? c : a.compareTo(b);
            });
          tagsByCount = [for (final i in idx) scored[i].$2];
        }
      } catch (_) {}
    }
    final apiConsensus = _top(bucketVotes);

    final rederivable =
        _isPlaceholder(currGenre) || genreBucketLabels.contains(currGenre);
    var display = currGenre;
    if (rederivable) {
      if (apiConsensus != null) {
        String? rep;
        for (final t in tagsByCount) {
          if (genreBucket(t) == apiConsensus) {
            rep = t;
            break;
          }
        }
        if (rep != null) display = pyTitle(rep);
      } else if (_isPlaceholder(currGenre) && tagsByCount.isNotEmpty) {
        display = genreDisplayLabel(tagsByCount.first);
      }
    }

    var manualTags = <String>[];
    if ((row['api_source'] ?? '') == 'manual' && pyTruthy(apiRaw)) {
      try {
        manualTags = [
          for (final g in jsonDecode(apiRaw! as String) as List)
            if (g is Map && pyTruthy(g['name'])) g['name'] as String,
        ];
      } catch (_) {
        manualTags = [];
      }
    }
    if (manualTags.isNotEmpty) {
      final fams = <String, int>{};
      for (final t in manualTags) {
        final b = genreBucket(t);
        if (b != 'Unknown' && b != 'Other') fams[b] = (fams[b] ?? 0) + 1;
      }
      final top = _top(fams);
      final rep = manualTags.firstWhere(
        (t) => genreBucket(t) == top,
        orElse: () => manualTags.first,
      );
      display = pyTitle(pyStrip(rep));
      final fin = <String>{};
      for (final t in manualTags) {
        fin.addAll(_realTokens(t));
      }
      if (display != currGenre) genreUpdates.add((display, albumId));
      final newBucket = fin.isNotEmpty ? _bucketCsv(fin) : null;
      if (newBucket != (currBucket.isEmpty ? null : currBucket)) {
        bucketUpdates.add((newBucket, albumId));
      }
      continue;
    }

    if (display != currGenre) genreUpdates.add((display, albumId));

    var own = _realTokens(currGenre);
    if (own.isEmpty) own = _realTokens(display);
    final mbTags = mbBy[artist] ?? const <String>{};
    Set<String> fin;
    if (own.isNotEmpty) {
      fin = {...own, ...?coreBy[artist], ...mbTags};
    } else {
      fin = {...?unionBy[artist], ...mbTags};
      if (fin.isEmpty && apiConsensus != null) fin = {apiConsensus};
      if (fin.isEmpty && display.isNotEmpty) {
        final b = genreBucket(display);
        if (b != 'Unknown' && b != 'Other') fin = {b};
      }
    }
    if (own.isNotEmpty && fin.length > own.length && fin.containsAll(own)) {
      consensusRepaired++;
    }
    final newBucket = fin.isNotEmpty ? _bucketCsv(fin) : null;
    if (newBucket != null && newBucket != currBucket) {
      bucketUpdates.add((newBucket, albumId));
    }
  }

  if (genreUpdates.isNotEmpty || bucketUpdates.isNotEmpty) {
    _transaction(db, () {
      for (final (g, id) in genreUpdates) {
        db.execute('UPDATE albums SET genre = ? WHERE id = ?', [g, id]);
      }
      for (final (b, id) in bucketUpdates) {
        db.execute('UPDATE albums SET genre_bucket = ? WHERE id = ?', [b, id]);
      }
    });
  }
  return {
    'scanned': rows.length,
    'genre_rederived': genreUpdates.length,
    'bucket_updated': bucketUpdates.length,
    'consensus_repaired': consensusRepaired,
  };
}

/// `int(g.get("count", 1) or 1)`.
int _pyIntOr1(Object? v) {
  if (v == null || v == false || v == 0 || v == '') return 1;
  if (v == true) return 1;
  if (v is int) return v;
  if (v is double) return v.isFinite ? v.truncate() : 1;
  if (v is String) return int.tryParse(pyStrip(v)) ?? 1;
  return 1;
}
