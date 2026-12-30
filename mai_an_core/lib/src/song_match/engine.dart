import 'package:sqlite3/sqlite3.dart';

import 'judge.dart';
import 'numbered.dart';
import 'sources.dart';

/// Where a source is with a song: `asking`, `found` (it knows it), `none` (it
/// doesn't, or not surely) or `away` (it can't be asked).
typedef OnStep = void Function(SongQuery q, String source, String step);

/// Asks the sources about songs and says what it would do (5.3). It writes
/// nothing itself: fill.dart does that.
class SongMatcher {
  /// [first] are asked about every song, at the same time; [tieBreakers] one
  /// after the other, only while it isn't settled.
  SongMatcher({required this.first, this.tieBreakers = const []});

  /// The sources both apps use. [userAgent] names the app and its version,
  /// and nobody in person.
  factory SongMatcher.standard({required String userAgent, WebFetch? fetch}) =>
      SongMatcher(
        first: [
          DeezerSource(userAgent: userAgent, fetch: fetch),
          MusicBrainzSource(userAgent: userAgent, fetch: fetch),
        ],
        tieBreakers: [ItunesSource(userAgent: userAgent, fetch: fetch)],
      );

  final List<SongSource> first, tieBreakers;

  Future<SongFinding> match(SongQuery q, {OnStep? onStep}) async {
    final best = <String, Graded>{};
    final unavailable = <String, String>{};
    Future<void> ask(SongSource s) async {
      onStep?.call(q, s.name, 'asking');
      try {
        final b = bestOf(q, await s.find(q));
        if (b == null) return onStep?.call(q, s.name, 'none');
        final g = best[s.name] = grade(q, await s.complete(b.candidate, q));
        onStep?.call(
          q,
          s.name,
          g.fit.index >= Fit.good.index ? 'found' : 'none',
        );
      } on SourceUnavailable catch (e) {
        best.remove(s.name);
        unavailable[s.name] = e.message;
        onStep?.call(q, s.name, 'away');
      }
    }

    await Future.wait(first.map(ask));
    for (final s in tieBreakers) {
      final v = verdictOf(best, allAnswered: true);
      if (v == Verdict.sure || v == Verdict.oneWitness) break;
      await ask(s);
    }
    return judge(q, best, unavailable: unavailable);
  }

  /// What is known about the artist with this id ([SongFinding.artistId]), or
  /// null. Throws [SourceUnavailable].
  Future<ArtistFacts?> artist(String id) async {
    for (final s in [...first, ...tieBreakers]) {
      if (s case final ArtistSource a) return a.artist(id);
    }
    return null;
  }

  /// [songs] in turn, a few under way at once (each source still gets one
  /// request at a time). Stop listening to stop.
  Stream<SongFinding> matchAll(
    Iterable<SongQuery> songs, {
    int ahead = 4,
    OnStep? onStep,
  }) async* {
    final going = <Future<SongFinding>>[];
    for (final q in songs) {
      going.add(match(q, onStep: onStep));
      if (going.length >= ahead) yield await going.removeAt(0);
    }
    for (final f in going) {
      yield await f;
    }
  }

  void close() {
    for (final s in [...first, ...tieBreakers]) {
      s.close();
    }
  }
}

/// Songs that lack a fact the matcher can find; [all] for every song that can
/// be looked up, [id] for one song. Reads the catalogue tables, which every
/// device has.
List<SongQuery> songsToMatch(Database db, {bool all = false, int? id}) {
  final emptied = <int, Set<String>>{};
  // Emptied on another device before this one heard of the song: only the
  // change log knows.
  if (db
      .select("SELECT 1 FROM sqlite_master WHERE name = 'sync_log'")
      .isNotEmpty) {
    for (final r in db.select(
      'SELECT s.id, l.field FROM sync_log l JOIN songs s ON s.uid = l.key '
      "WHERE l.entity = 'song' AND l.field NOT IN ('', '!') "
      "AND l.value IN ('null', '\"\"') "
      // Merging two songs used to say every field, blank ones too.
      "AND NOT EXISTS (SELECT 1 FROM sync_log m WHERE m.entity = 'song' "
      "AND m.key = l.key AND m.field = 'duration' AND m.clock = l.clock)",
    )) {
      (emptied[r['id'] as int] ??= {}).add(r['field'] as String);
    }
  }
  for (final r in db.select(
    // The last word on a field, where that was to empty it.
    'SELECT song_id, field, after, MAX(rev) FROM song_revisions '
    'GROUP BY song_id, field',
  )) {
    if (r['after'] == null || r['after'] == '') {
      (emptied[r['song_id'] as int] ??= {}).add(r['field'] as String);
    }
  }
  String? text(Object? v) {
    final s = '${v ?? ''}'.trim();
    return s.isEmpty ? null : s;
  }

  final numbered = numberedTitles(db);
  return [
    for (final r in db.select(
      'SELECT s.id, s.title, s.artist, s.album, s.isrc, s.year, s.track_no, '
      's.genre, s.mb_recording, COALESCE(NULLIF(s.duration, 0), '
      '(SELECT MAX(f.duration) FROM files f WHERE f.song_id = s.id)) AS d '
      "FROM songs s WHERE COALESCE(TRIM(s.title), '') != '' "
      "AND COALESCE(TRIM(s.artist), '') != '' "
      "${all ? '' : "AND (COALESCE(s.isrc, '') = '' OR COALESCE(s.year, '') = '' "
                "OR COALESCE(s.genre, '') = '' OR s.track_no IS NULL "
                "OR COALESCE(s.mb_recording, '') = '') "}"
      '${id == null ? '' : 'AND s.id = ? '}ORDER BY s.id',
      [?id],
    ))
      SongQuery(
        id: r['id'] as int,
        title: numbered[r['id']] ?? text(r['title'])!,
        artist: text(r['artist'])!,
        album: text(r['album']) ?? '',
        seconds: switch (r['d']) {
          final num d when d > 0 => d.toDouble(),
          _ => null,
        },
        isrc: isrcOf(text(r['isrc'])),
        year: text(r['year']),
        trackNo: r['track_no'] as int?,
        genre: text(r['genre']),
        mbRecording: text(r['mb_recording']),
        locked: emptied[r['id']] ?? const {},
      ),
  ];
}

/// The first ISRC in [tag] ("US-RC1-76-07839", or several with ";").
String? isrcOf(String? tag) => tag == null
    ? null
    : RegExp(
        r'[A-Z]{2}[A-Z0-9]{3}\d{7}',
      ).firstMatch(tag.toUpperCase().replaceAll(RegExp(r'[\s-]'), ''))?[0];
