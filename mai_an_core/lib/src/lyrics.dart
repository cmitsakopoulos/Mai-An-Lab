import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'song_match/names.dart';
import 'song_match/numbered.dart';

/// Lyrics (5.1): kept in the catalogue, never in the files. One row per song
/// in `song_lyrics`, synced whole like a song's analysis, so a device that
/// looked them up once (the Companion, as a rule) hands every other device
/// a ready row.
///
/// A row says what was found: `synced` (LRC, a time on each line), `plain`
/// (text without times), `instrumental` (nothing to sing), or `missing`
/// (nobody had them; asked again after [kLyricsRetryAfter]). A song with no
/// row may still have lyrics in its tags (`songs.lyrics`, read by the
/// scanner); [storedLyrics] falls back to those.

/// The states a row can have.
const kLyricsStatuses = ['synced', 'plain', 'instrumental', 'missing'];

/// A miss is asked again after this long: LRCLIB grows.
const kLyricsRetryAfter = Duration(days: 30);

/// The source of a miss since 5.3, when lookups began to clean the names they
/// send. A miss from before (`lrclib`) is asked about once more right away.
const kLyricsMissSource = 'lrclib+names';

/// When a word of a line is sung: at [ms], from character [at] of the line's
/// text up to the next word. One at the very end says when the line is over.
typedef LyricWord = ({int ms, int at});

/// One line of timed lyrics: when it starts (ms) and what it says ('' for
/// a gap).
class LyricLine {
  const LyricLine(this.ms, this.text, {this.words = const []});
  final int ms;
  final String text;

  /// The times of its words; empty for most files, which only time lines.
  final List<LyricWord> words;

  Map<String, Object?> toJson() => {'ms': ms, 'text': text};
}

/// What is known about a song's lyrics.
class SongLyrics {
  const SongLyrics({
    required this.status,
    this.text = '',
    this.source = '',
    this.fetched = 0,
  });

  /// One of [kLyricsStatuses].
  final String status;

  /// LRC when [status] is `synced`, plain text when `plain`, else ''.
  final String text;

  /// Where they came from: `lrclib`, `tags` or `manual`.
  final String source;

  /// When they were looked up or set (seconds since the epoch).
  final double fetched;

  bool get found => status == 'synced' || status == 'plain';
  bool get synced => status == 'synced';

  /// A miss old enough to ask about again.
  bool get stale =>
      status == 'missing' &&
      source != 'manual' &&
      (source == 'lrclib' ||
          DateTime.now().millisecondsSinceEpoch / 1000 - fetched >
              kLyricsRetryAfter.inSeconds);

  /// The timed lines (empty unless [synced]).
  List<LyricLine> get lines => synced ? (parseLrc(text) ?? const []) : const [];

  /// The words alone, one line each.
  String get plain => synced ? lrcToPlain(text) : text;

  Map<String, Object?> toJson({bool withLines = false}) => {
    'status': status,
    'text': text,
    'source': source,
    'fetched': fetched,
    if (withLines) 'lines': [for (final l in lines) l.toJson()],
    if (withLines) 'plain': plain,
  };

  static SongLyrics? fromJson(Object? j) {
    if (j is! Map) return null;
    final status = j['status'];
    if (status is! String || !kLyricsStatuses.contains(status)) return null;
    return SongLyrics(
      status: status,
      text: j['text'] is String ? j['text'] as String : '',
      source: j['source'] is String ? j['source'] as String : '',
      fetched: j['fetched'] is num ? (j['fetched'] as num).toDouble() : 0,
    );
  }

  /// Lyrics as text: LRC if it has times, plain otherwise ('' is none).
  static SongLyrics fromText(String text, {required String source}) {
    final t = text.trim();
    final now = DateTime.now().millisecondsSinceEpoch / 1000;
    if (t.isEmpty) {
      return SongLyrics(status: 'missing', source: source, fetched: now);
    }
    final timed = parseLrc(t);
    return SongLyrics(
      status: timed != null && timed.isNotEmpty ? 'synced' : 'plain',
      text: t,
      source: source,
      fetched: now,
    );
  }
}

final _stamp = RegExp(r'\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]');
final _word = RegExp(r'<(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?>');
final _offset = RegExp(r'^\[offset:\s*([+-]?\d+)\s*\]', caseSensitive: false);
final _meta = RegExp(r'^\[[a-z]+:.*\]$', caseSensitive: false);

/// A stamp's groups (minutes, seconds, fraction) as milliseconds.
int _stampMs(Match m) {
  final frac = m.group(3) ?? '0';
  final ms = switch (frac.length) {
    1 => int.parse(frac) * 100,
    2 => int.parse(frac) * 10,
    _ => int.parse(frac),
  };
  return int.parse(m.group(1)!) * 60000 + int.parse(m.group(2)!) * 1000 + ms;
}

/// The words of a line without their times, and the times. Times that don't
/// run forward from the line's own are worth nothing and are left out.
(String, List<LyricWord>) _wordsOf(String line, int lineMs) {
  final text = StringBuffer();
  final words = <LyricWord>[];
  var spaced = true;
  void add(String piece, int? ms) {
    final t = piece.replaceAll(RegExp(r'\s+'), ' ');
    final body = spaced ? t.trimLeft() : t;
    if (ms != null) {
      words.add((
        ms: ms,
        at: text.length + (body.length - body.trimLeft().length),
      ));
    }
    text.write(body);
    if (body.isNotEmpty) spaced = body.endsWith(' ');
  }

  int? ms;
  var from = 0;
  for (final m in _word.allMatches(line)) {
    add(line.substring(from, m.start), ms);
    ms = _stampMs(m);
    from = m.end;
  }
  add(line.substring(from), ms);
  final out = text.toString().trim();
  var last = lineMs;
  for (final w in words) {
    if (w.ms < last) return (out, const []);
    last = w.ms;
  }
  // Words before the first time start with the line.
  if (words.isNotEmpty && words.first.at > 0) {
    words.insert(0, (ms: lineMs, at: 0));
  }
  final kept = [
    for (final w in words) (ms: w.ms, at: w.at.clamp(0, out.length)),
  ];
  // A single time for the whole line says no more than the line's own.
  return (
    out,
    kept.where((w) => w.at < out.length).length < 2 ? const [] : kept,
  );
}

/// The timed lines of LRC [text], in order; null when no line has a time.
/// A line may carry several times (a chorus); word times (`<00:12.34>`) are
/// kept beside the text, unless the line has several; `[offset:±ms]` moves every line (a positive offset makes the
/// lyrics come earlier, as LRC has it).
List<LyricLine>? parseLrc(String text) {
  var offset = 0;
  final out = <LyricLine>[];
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final o = _offset.firstMatch(line);
    if (o != null) {
      offset = int.tryParse(o.group(1)!) ?? 0;
      continue;
    }
    final times = <int>[];
    var rest = line;
    while (true) {
      final m = _stamp.matchAsPrefix(rest);
      if (m == null) break;
      times.add(_stampMs(m));
      rest = rest.substring(m.end).trimLeft();
    }
    if (times.isEmpty) continue;
    final (words, at) = _wordsOf(rest, times.first);
    int shifted(int ms) => (ms - offset).clamp(0, 1 << 31);
    for (final t in times) {
      out.add(
        LyricLine(
          shifted(t),
          words,
          words: times.length > 1
              ? const []
              : [for (final w in at) (ms: shifted(w.ms), at: w.at)],
        ),
      );
    }
  }
  if (out.isEmpty) return null;
  out.sort((a, b) => a.ms.compareTo(b.ms));
  return out;
}

/// LRC as plain text: the words of each line, without times or tags.
String lrcToPlain(String text) {
  final lines = parseLrc(text);
  if (lines == null) {
    return const LineSplitter()
        .convert(text)
        .where((l) => !_meta.hasMatch(l.trim()))
        .join('\n')
        .trim();
  }
  final b = <String>[];
  for (final l in lines) {
    if (l.text.isEmpty && (b.isEmpty || b.last.isEmpty)) continue;
    b.add(l.text);
  }
  return b.join('\n').trim();
}

/// The index of the line playing at [ms] (-1 before the first).
int lyricIndexAt(List<LyricLine> lines, int ms) {
  var lo = 0, hi = lines.length - 1, at = -1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    if (lines[mid].ms <= ms) {
      at = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return at;
}

// ── The table ──

void createLyricsTable(Database db) {
  db.execute('''
    CREATE TABLE IF NOT EXISTS song_lyrics (
      song_id INTEGER PRIMARY KEY REFERENCES songs(id) ON DELETE CASCADE,
      status  TEXT NOT NULL
              CHECK (status IN ('synced', 'plain', 'instrumental', 'missing')),
      text    TEXT NOT NULL DEFAULT '',
      source  TEXT NOT NULL DEFAULT '',
      fetched REAL NOT NULL DEFAULT 0
    )''');
}

bool _hasTable(Database db) => db
    .select(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'song_lyrics'",
    )
    .isNotEmpty;

/// The lyrics of song [songId]: its row, or the lyrics in its tags, or null
/// (never looked up).
SongLyrics? storedLyrics(Database db, int songId) {
  if (_hasTable(db)) {
    final r = db.select(
      'SELECT status, text, source, fetched FROM song_lyrics WHERE song_id = ?',
      [songId],
    );
    if (r.isNotEmpty) {
      final row = r.first;
      final status = row['status'] as String;
      // A miss defers to lyrics the tags gained since.
      if (status != 'missing') {
        return SongLyrics(
          status: status,
          text: row['text'] as String,
          source: row['source'] as String,
          fetched: (row['fetched'] as num).toDouble(),
        );
      }
      final tags = _tagLyrics(db, songId);
      return tags ??
          SongLyrics(
            status: status,
            source: row['source'] as String,
            fetched: (row['fetched'] as num).toDouble(),
          );
    }
  }
  return _tagLyrics(db, songId);
}

SongLyrics? _tagLyrics(Database db, int songId) {
  final s = db.select('SELECT lyrics FROM songs WHERE id = ?', [songId]);
  final t = s.isEmpty ? null : s.first['lyrics'];
  if (t is! String || t.trim().isEmpty) return null;
  return SongLyrics.fromText(t, source: 'tags');
}

/// Keeps [l] as song [songId]'s lyrics (synced to every device).
void storeLyrics(Database db, int songId, SongLyrics l) {
  createLyricsTable(db);
  db.execute(
    'INSERT INTO song_lyrics (song_id, status, text, source, fetched) '
    'VALUES (?, ?, ?, ?, ?) ON CONFLICT (song_id) DO UPDATE SET '
    'status = excluded.status, text = excluded.text, '
    'source = excluded.source, fetched = excluded.fetched',
    [songId, l.status, l.text, l.source, l.fetched],
  );
}

/// The song [ref] names: `song:<id or uid>`, or a path of any device's file
/// of it.
int? songIdForRef(Database db, String ref) {
  if (ref.startsWith('song:')) {
    final k = ref.substring(5);
    final r = db.select(
      'SELECT id FROM songs WHERE uid = ? OR id = ? LIMIT 1',
      [k, int.tryParse(k) ?? -1],
    );
    return r.isEmpty ? null : r.first['id'] as int;
  }
  final r = db.select('SELECT song_id FROM files WHERE path = ? LIMIT 1', [
    ref,
  ]);
  return r.isEmpty ? null : r.first['song_id'] as int;
}

/// What a lookup needs to know of song [songId].
({String title, String artist, String album, double? seconds})? lyricsQueryOf(
  Database db,
  int songId,
) {
  final r = db.select(
    'SELECT s.title, s.artist, s.album, COALESCE(s.duration, '
    '(SELECT MAX(f.duration) FROM files f WHERE f.song_id = s.id)) AS d '
    'FROM songs s WHERE s.id = ?',
    [songId],
  );
  if (r.isEmpty) return null;
  final x = r.first;
  var title = (x['title'] as String?)?.trim() ?? '';
  if (title.startsWith(RegExp(r'\d'))) {
    title = numberedTitles(db)[songId] ?? title;
  }
  return (
    title: title,
    artist: (x['artist'] as String?)?.trim() ?? '',
    album: (x['album'] as String?)?.trim() ?? '',
    seconds: (x['d'] as num?)?.toDouble(),
  );
}

/// Songs with no lyrics row yet (or a stale miss), for a whole-library pass;
/// songs without a title or an artist can't be looked up and are skipped.
List<int> songsWantingLyrics(Database db, {int limit = 100000}) {
  createLyricsTable(db);
  final cutoff =
      DateTime.now().millisecondsSinceEpoch / 1000 -
      kLyricsRetryAfter.inSeconds;
  return [
    for (final r in db.select(
      'SELECT s.id FROM songs s LEFT JOIN song_lyrics l ON l.song_id = s.id '
      "WHERE COALESCE(TRIM(s.title), '') != '' AND COALESCE(TRIM(s.artist), '') != '' "
      "AND COALESCE(TRIM(s.lyrics), '') = '' "
      "AND (l.song_id IS NULL OR (l.status = 'missing' AND l.source != 'manual' "
      "AND (l.source = 'lrclib' OR l.fetched < ?))) "
      'ORDER BY s.id LIMIT ?',
      [cutoff, limit],
    ))
      r['id'] as int,
  ];
}

/// How many songs have lyrics, are known to have none, and are left.
Map<String, int> lyricsCoverage(Database db) {
  createLyricsTable(db);
  final r = db
      .select(
        "SELECT (SELECT COUNT(*) FROM song_lyrics WHERE status IN ('synced', 'plain')) AS found, "
        "(SELECT COUNT(*) FROM song_lyrics WHERE status = 'synced') AS synced, "
        "(SELECT COUNT(*) FROM song_lyrics WHERE status IN ('instrumental', 'missing')) AS none, "
        '(SELECT COUNT(*) FROM songs) AS songs',
      )
      .first;
  return {
    'found': r['found'] as int,
    'synced': r['synced'] as int,
    'none': r['none'] as int,
    'songs': r['songs'] as int,
  };
}

// ── LRCLIB ──

/// A lookup that couldn't be made (offline, LRCLIB busy): nothing is kept,
/// so it is asked again.
class LyricsLookupError implements Exception {
  const LyricsLookupError(this.message, {this.busy = false});
  final String message;
  final bool busy;
  @override
  String toString() => message;
}

/// LRCLIB (lrclib.net): free, no account, timed lyrics by title, artist,
/// album and length. Only those four are sent.
class LrcLib {
  LrcLib({
    required String userAgent,
    this.base = 'https://lrclib.net/api',
    HttpClient? http,
  }) : _ua = userAgent,
       _http =
           http ??
           (HttpClient()
             ..connectionTimeout = const Duration(seconds: 8)
             ..idleTimeout = const Duration(seconds: 5));

  final String base;
  final String _ua;
  final HttpClient _http;

  Future<Object?> _get(Uri u) async {
    try {
      final req = await _http.getUrl(u);
      req.headers
        ..set('user-agent', _ua)
        ..set('accept', 'application/json');
      final resp = await req.close().timeout(const Duration(seconds: 20));
      final text = await utf8.decodeStream(resp);
      if (resp.statusCode == 404) return null;
      if (resp.statusCode == 429 || resp.statusCode >= 500) {
        throw const LyricsLookupError(
          'LRCLIB is busy: try again in a moment',
          busy: true,
        );
      }
      if (resp.statusCode != 200) {
        throw LyricsLookupError('LRCLIB answered ${resp.statusCode}');
      }
      return jsonDecode(text);
    } on SocketException {
      throw const LyricsLookupError('LRCLIB could not be reached');
    } on TimeoutException {
      throw const LyricsLookupError('LRCLIB took too long');
    } on HandshakeException {
      throw const LyricsLookupError('LRCLIB could not be reached securely');
    } on HttpException {
      throw const LyricsLookupError('LRCLIB could not be reached');
    }
  }

  static String _fold(String? s) => (s ?? '')
      .toLowerCase()
      .replaceAll(RegExp(r'\(.*?\)|\[.*?\]'), ' ')
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();

  static bool _close(String? a, String? b) {
    final x = _fold(a), y = _fold(b);
    if (x.isEmpty || y.isEmpty) return false;
    return x == y || x.contains(y) || y.contains(x);
  }

  static SongLyrics _miss() => SongLyrics(
    status: 'missing',
    source: kLyricsMissSource,
    fetched: DateTime.now().millisecondsSinceEpoch / 1000,
  );

  static SongLyrics _of(Map hit, {bool timedOk = true}) {
    final now = DateTime.now().millisecondsSinceEpoch / 1000;
    final synced = hit['syncedLyrics'];
    final plain = hit['plainLyrics'];
    if (timedOk && synced is String && synced.trim().isNotEmpty) {
      return SongLyrics(
        status: 'synced',
        text: synced.trim(),
        source: 'lrclib',
        fetched: now,
      );
    }
    if (plain is String && plain.trim().isNotEmpty) {
      return SongLyrics(
        status: 'plain',
        text: plain.trim(),
        source: 'lrclib',
        fetched: now,
      );
    }
    if (hit['instrumental'] == true) {
      return SongLyrics(status: 'instrumental', source: 'lrclib', fetched: now);
    }
    return _miss();
  }

  /// The lyrics of a song: an exact match first (title, artist, album,
  /// length), then a search, preferring timed ones close in length. Where
  /// that finds no timed ones, the same with the names cleaned ("(Explicit)"
  /// and guests left out). A song LRCLIB doesn't know comes back `missing`; a
  /// failed lookup throws [LyricsLookupError].
  Future<SongLyrics> find({
    required String title,
    required String artist,
    String album = '',
    double? seconds,
  }) async {
    if (title.isEmpty || artist.isEmpty) return _miss();
    final dur = seconds?.round();
    final asIs = await _ask(title, artist, album, dur);
    if (asIs != null && (asIs.synced || asIs.status == 'instrumental')) {
      return asIs;
    }
    final t = cleanTitle(title), a = leadArtist(artist);
    if (t == title && a == artist) return asIs ?? _miss();
    final SongLyrics? cleaned;
    try {
      cleaned = await _ask(t, a, album, dur);
    } on LyricsLookupError {
      if (asIs != null) return asIs;
      rethrow;
    }
    // Plain words found for the song as it is named are kept over plain
    // words found for the cleaned name.
    return cleaned != null && (asIs == null || cleaned.synced)
        ? cleaned
        : asIs ?? _miss();
  }

  /// What LRCLIB has under just these names; null for nothing.
  Future<SongLyrics?> _ask(
    String title,
    String artist,
    String album,
    int? dur,
  ) async {
    final exact = await _get(
      Uri.parse('$base/get').replace(
        queryParameters: {
          'track_name': title,
          'artist_name': artist,
          if (album.isNotEmpty) 'album_name': album,
          if (dur != null) 'duration': '$dur',
        },
      ),
    );
    if (exact is Map) {
      final l = _of(exact);
      if (l.synced || l.status == 'instrumental') return l;
      // Plain only: a search may have a timed version of the same song.
      final better = await _search(title, artist, dur, timedOnly: true);
      return better ?? (l.found ? l : null);
    }
    return _search(title, artist, dur);
  }

  Future<SongLyrics?> _search(
    String title,
    String artist,
    int? dur, {
    bool timedOnly = false,
  }) async {
    final found = await _get(
      Uri.parse(
        '$base/search',
      ).replace(queryParameters: {'track_name': title, 'artist_name': artist}),
    );
    if (found is! List) return null;
    Map? best;
    var bestTimed = false;
    var bestScore = -1.0;
    for (final x in found.whereType<Map>()) {
      if (!_close(x['trackName'] as String?, title)) continue;
      if (!_close(x['artistName'] as String?, artist)) continue;
      final d = x['duration'] as num?;
      final gap = d == null || dur == null ? 5.0 : (d - dur).abs().toDouble();
      // Timed lyrics are only right if the recording is the same length.
      final timed =
          x['syncedLyrics'] is String &&
          (x['syncedLyrics'] as String).isNotEmpty &&
          gap <= 3;
      final words =
          x['plainLyrics'] is String && (x['plainLyrics'] as String).isNotEmpty;
      if (timedOnly && !timed) continue;
      if (!timed && !words && x['instrumental'] != true) continue;
      if (!timed && gap > 10) continue;
      final score = (timed ? 10 : 0) + (10 - gap);
      if (score > bestScore) {
        bestScore = score;
        best = x;
        bestTimed = timed;
      }
    }
    return best == null ? null : _of(best, timedOk: bestTimed);
  }

  void close() => _http.close(force: true);
}
