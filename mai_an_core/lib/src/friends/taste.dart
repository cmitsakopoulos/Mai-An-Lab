import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../catalogue.dart';
import 'match.dart';
import 'protocol.dart';
import 'service.dart';
import 'store.dart';

/// Taste (Friends plan, F6): how a friend's listening and yours match,
/// walks seeded from what they play, and the circle's shared favourites.
/// Built from counts and song identities only: a friend who allows it
/// sends their top artists (with play counts), their most played songs
/// (as identities) and short hashes of their songs' artist + title, never
/// a file, a path or when anything was played.

/// The window the counts cover: the last year.
const kTasteDays = 365;

/// At most this many song hashes in one summary (keeps it well under the
/// message limit).
const kTasteMaxKeys = 12000;

/// Without the whole-list grant, only the songs played in the window, and
/// at most this many.
const kTastePlayedKeys = 2000;
const kTasteTopArtists = 50;
const kTasteTopSongs = 30;

/// A friend's summary is asked again after this long.
const kTasteFreshMs = 10 * 60 * 1000;

final _keyRe = RegExp(r'^[A-Za-z0-9_-]{11}$');

/// A song's artist + title as a short hash: equal songs give equal hashes,
/// so overlap can be counted without sending the list in words.
String tasteKey(String matchKey) => base64Url
    .encode(sha256.convert(utf8.encode(matchKey)).bytes.sublist(0, 8))
    .replaceAll('=', '');

/// One artist and how often they were played.
typedef TasteArtist = ({String name, int plays});

/// One of the most played songs.
typedef TasteSong = ({ForeignSong song, int plays});

/// What one household says about its taste.
class TasteSummary {
  const TasteSummary({
    required this.artists,
    required this.top,
    required this.keys,
    this.library = false,
    this.songs,
    this.plays = 0,
  });

  /// The top artists, most played first.
  final List<TasteArtist> artists;

  /// The most played songs, most played first.
  final List<TasteSong> top;

  /// [tasteKey]s: the whole list when [library], else the songs played.
  final Set<String> keys;

  /// Whether [keys] is the whole list of songs.
  final bool library;

  /// How many songs the library has (only with [library]).
  final int? songs;

  /// Plays counted in the window.
  final int plays;

  Map<String, Object?> toJson() => {
    'v': 1,
    'library': library,
    'songs': ?songs,
    'plays': plays,
    'artists': [
      for (final a in artists) {'name': a.name, 'plays': a.plays},
    ],
    'top': [
      for (final t in top) {...t.song.toJson(), 'plays': t.plays},
    ],
    'keys': keys.toList(),
  };

  /// Strict: sizes capped, anything odd dropped.
  static TasteSummary? fromJson(Object? v) {
    if (v is! Map) return null;
    int n(Object? x) => x is num && x.isFinite ? max(0, x.toInt()) : 0;
    final artists = <TasteArtist>[];
    if (v['artists'] case final List l) {
      for (final a in l.take(kTasteTopArtists)) {
        if (a is! Map || a['name'] is! String) continue;
        final name = (a['name'] as String).trim();
        if (name.isEmpty || name.length > 300) continue;
        artists.add((name: name, plays: n(a['plays'])));
      }
    }
    final top = <TasteSong>[];
    if (v['top'] case final List l) {
      for (final t in l.take(kTasteTopSongs)) {
        final s = ForeignSong.fromJson(t);
        if (s == null || t is! Map) continue;
        top.add((song: s, plays: n(t['plays'])));
      }
    }
    final keys = <String>{
      if (v['keys'] case final List l)
        for (final k in l.take(kTasteMaxKeys))
          if (k is String && _keyRe.hasMatch(k)) k,
    };
    return TasteSummary(
      artists: artists,
      top: top,
      keys: keys,
      library: v['library'] == true,
      songs: v['songs'] is num ? n(v['songs']) : null,
      plays: n(v['plays']),
    );
  }
}

/// This household's [TasteSummary]: the whole list of songs as hashes
/// when [library], else only the songs played in the last year.
TasteSummary tasteSummary(
  Catalogue cat, {
  required bool library,
  required int nowMs,
}) {
  final db = cat.db;
  final since = nowMs / 1000 - kTasteDays * 86400;
  const counted = "p.at >= ? AND p.event != 'skipped_early'";
  // Artists by folded name; the name shown is the most played spelling.
  final byKey = <String, ({String name, int plays, int best})>{};
  for (final r in db.select(
    'SELECT s.artist AS a, COUNT(*) AS n FROM plays p '
    'JOIN songs s ON s.id = p.song_id '
    "WHERE $counted AND s.artist IS NOT NULL AND s.artist != '' "
    'GROUP BY s.artist ORDER BY n DESC LIMIT 400',
    [since],
  )) {
    final name = r['a'] as String;
    final k = Catalogue.fold(name);
    if (k.isEmpty) continue;
    final count = r['n'] as int;
    final had = byKey[k];
    byKey[k] = had == null
        ? (name: name, plays: count, best: count)
        : (
            name: count > had.best ? name : had.name,
            plays: had.plays + count,
            best: max(had.best, count),
          );
  }
  final artists = [for (final a in byKey.values) (name: a.name, plays: a.plays)]
    ..sort((a, b) => b.plays.compareTo(a.plays));

  final top = <TasteSong>[];
  for (final r in db.select(
    'SELECT s.uid AS uid, COUNT(*) AS n FROM plays p '
    'JOIN songs s ON s.id = p.song_id WHERE $counted '
    'GROUP BY s.id ORDER BY n DESC, MAX(p.at) DESC LIMIT ?',
    [since, kTasteTopSongs],
  )) {
    final s = ForeignSong.fromCatalogue(cat, r['uid'] as String);
    if (s != null) top.add((song: s, plays: r['n'] as int));
  }

  final plays =
      db.select('SELECT COUNT(*) AS n FROM plays p WHERE $counted', [
            since,
          ]).first['n']
          as int;

  const hasFile = 'EXISTS (SELECT 1 FROM files f WHERE f.song_id = s.id)';
  final keyRows = library
      ? db.select(
          "SELECT s.match_key AS k FROM songs s WHERE s.match_key != '' "
          'AND $hasFile ORDER BY s.id DESC LIMIT ?',
          [kTasteMaxKeys],
        )
      : db.select(
          "SELECT s.match_key AS k FROM songs s WHERE s.match_key != '' "
          'AND s.id IN (SELECT p.song_id FROM plays p WHERE $counted) '
          'ORDER BY s.id DESC LIMIT ?',
          [since, kTastePlayedKeys],
        );
  final songs = library
      ? db.select('SELECT COUNT(*) AS n FROM songs s WHERE $hasFile').first['n']
            as int
      : null;
  return TasteSummary(
    artists: artists.take(kTasteTopArtists).toList(),
    top: top,
    keys: {for (final r in keyRows) tasteKey(r['k'] as String)},
    library: library,
    songs: songs,
    plays: plays,
  );
}

/// Every song of this library with a file somewhere, as [tasteKey]s.
Set<String> tasteKeysHere(Catalogue cat) => {
  for (final r in cat.db.select(
    "SELECT DISTINCT s.match_key AS k FROM songs s WHERE s.match_key != '' "
    'AND EXISTS (SELECT 1 FROM files f WHERE f.song_id = s.id)',
  ))
    tasteKey(r['k'] as String),
};

/// Shares of plays by folded artist name.
Map<String, double> _shares(List<TasteArtist> artists) {
  final total = artists.fold<int>(0, (s, a) => s + a.plays);
  if (total == 0) return const {};
  final out = <String, double>{};
  for (final a in artists) {
    final k = Catalogue.fold(a.name);
    out[k] = (out[k] ?? 0) + a.plays / total;
  }
  return out;
}

/// How [theirs] and [mine] match, with [here] as this library's
/// [tasteKeysHere]:
///
/// - `match`: 0–100, how alike the top artists are (cosine of the play
///   shares), null when either side has no plays;
/// - `artists`: artists both play, the most shared first;
/// - `common` / `of`: how many of their songs this library has too;
/// - `top`: their most played songs, each matched here.
Map<String, Object?> tasteOverlap(
  Catalogue cat,
  TasteSummary theirs,
  TasteSummary mine, {
  Set<String>? here,
}) {
  final a = _shares(theirs.artists), b = _shares(mine.artists);
  double dot = 0, na = 0, nb = 0;
  for (final e in a.entries) {
    na += e.value * e.value;
    dot += e.value * (b[e.key] ?? 0);
  }
  for (final v in b.values) {
    nb += v * v;
  }
  final match = na == 0 || nb == 0
      ? null
      : (100 * dot / (sqrt(na) * sqrt(nb))).round();
  final names = {
    for (final x in theirs.artists) Catalogue.fold(x.name): x.name,
  };
  final both = [
    for (final k in a.keys)
      if (b.containsKey(k)) k,
  ]..sort((x, y) => min(b[y]!, a[y]!).compareTo(min(b[x]!, a[x]!)));
  final keys = here ?? tasteKeysHere(cat);
  final common = theirs.keys.where(keys.contains).length;
  return {
    'match': match,
    'artists': [for (final k in both.take(10)) names[k]],
    'common': common,
    'of': theirs.keys.length,
    'whole_list': theirs.library,
    'songs': ?theirs.songs,
    'top': [
      for (final t in theirs.top)
        {
          ...t.song.toJson()..remove('fingerprint'),
          'plays': t.plays,
          ...switch (matchForeign(cat, t.song)) {
            final m when m.found => {
              'where': m.where.name,
              'song_uid': m.songUid,
            },
            _ => {'where': 'none'},
          },
        },
    ],
  };
}

/// The circle's shared favourites: artists weighted by each person's play
/// share, so a big listener doesn't drown the rest. [people] pairs a name
/// ('You' for this household) with a summary.
List<Map<String, Object?>> tasteCircle(
  List<(String, TasteSummary)> people, {
  int limit = 10,
}) {
  final weight = <String, double>{};
  final who = <String, List<String>>{};
  final names = <String, String>{};
  for (final (name, s) in people) {
    final shares = _shares(s.artists);
    for (final x in s.artists) {
      names.putIfAbsent(Catalogue.fold(x.name), () => x.name);
    }
    for (final e in shares.entries) {
      weight[e.key] = (weight[e.key] ?? 0) + e.value;
      (who[e.key] ??= []).add(name);
    }
  }
  final keys = weight.keys.toList()
    ..sort((x, y) {
      final c = who[y]!.length.compareTo(who[x]!.length);
      return c != 0 ? c : weight[y]!.compareTo(weight[x]!);
    });
  return [
    for (final k in keys.take(limit))
      {'name': names[k], 'people': who[k]!.length, 'who': who[k]},
  ];
}

/// The taste side of the friend runtime: answers friends who may see it,
/// and asks friends for theirs when the Taste page opens.
class FriendTaste {
  FriendTaste(this.store, this.service);

  final FriendStore store;
  final FriendService service;

  final _held = <String, ({TasteSummary summary, int at})>{};
  final _state = <String, String>{};

  /// A friend asks for this household's taste: allowed only with the taste
  /// grant; the whole list of songs only with the library grant too.
  Future<FriendMessage> takeTaste(
    FriendRecord f,
    FriendMessage m,
    String peer,
  ) async {
    if (!f.grants.taste) throw const FriendProtocolError('not_allowed');
    var s = tasteSummary(
      store.catalogue,
      library: f.grants.library,
      nowMs: store.nowMs,
    );
    // Keep under the message limit, whatever the library's size.
    while (true) {
      final reply = FriendMessage.ok(s.toJson());
      try {
        reply.encode();
        return reply;
      } on FriendProtocolError {
        if (s.keys.isEmpty) rethrow;
        s = TasteSummary(
          artists: s.artists,
          top: s.top,
          keys: s.keys.take(s.keys.length ~/ 2).toSet(),
          library: s.library,
          songs: s.songs,
          plays: s.plays,
        );
      }
    }
  }

  /// Friends' summaries as held, by identity.
  TasteSummary? held(String identity) => _held[identity]?.summary;

  /// Forgets what [identity] sent (they were removed).
  void forget(String identity) {
    _held.remove(identity);
    _state.remove(identity);
  }

  /// Asks each friend for their taste when what's held is older than
  /// [kTasteFreshMs] (or always with [refresh]).
  Future<void> fetch({bool refresh = false}) async {
    final now = store.nowMs;
    await Future.wait([
      for (final f in store.friends)
        if (f.isFriend &&
            (refresh ||
                now - (_held[f.identity]?.at ?? -kTasteFreshMs) >=
                    kTasteFreshMs))
          _ask(f, now),
    ]);
  }

  Future<void> _ask(FriendRecord f, int now) async {
    try {
      var fr = f;
      if (fr.caps.isEmpty) fr = await service.hello(fr);
      if (!fr.caps.contains(FriendCap.taste)) {
        _state[f.identity] = 'old';
        return;
      }
      final reply = await service.send(fr, FriendMessage(FriendType.taste));
      if (reply.type != FriendType.ok) {
        _state[f.identity] = reply.body['reason'] == 'not_allowed'
            ? 'not_shared'
            : 'error';
        if (_state[f.identity] == 'not_shared') _held.remove(f.identity);
        return;
      }
      final s = TasteSummary.fromJson(reply.body);
      if (s == null) {
        _state[f.identity] = 'error';
        return;
      }
      _held[f.identity] = (summary: s, at: now);
      _state[f.identity] = 'ok';
    } on FriendUnreachable {
      _state[f.identity] = 'offline';
    } catch (_) {
      _state[f.identity] = 'error';
    }
  }

  /// What the Taste page shows: per friend, how your tastes match; the
  /// circle's shared favourites; your own top artists.
  Map<String, Object?> view() {
    final cat = store.catalogue;
    final mine = tasteSummary(cat, library: true, nowMs: store.nowMs);
    final here = tasteKeysHere(cat);
    final people = <(String, TasteSummary)>[('You', mine)];
    final friends = <Map<String, Object?>>[];
    for (final f in store.friends.where((f) => f.isFriend)) {
      final h = _held[f.identity];
      if (h != null) people.add((f.name, h.summary));
      friends.add({
        'identity': f.identity,
        'name': f.name,
        'state': _state[f.identity] ?? (h == null ? 'waiting' : 'ok'),
        'at': ?h?.at,
        'you_share': f.grants.taste,
        if (h != null) ...tasteOverlap(cat, h.summary, mine, here: here),
      });
    }
    return {
      'you': [
        for (final a in mine.artists.take(10))
          {'name': a.name, 'plays': a.plays},
      ],
      'plays': mine.plays,
      'friends': friends,
      'circle': people.length < 2 ? const [] : tasteCircle(people),
    };
  }

  /// The songs to walk [identity]'s taste from: their most played songs
  /// that have a file in this household, most played first. Auto-Play
  /// carries on from them; songs not here stay suggestions.
  List<String> walk(String identity) {
    final h = _held[identity];
    if (h == null) {
      throw StateError("Their taste isn't here yet: open Taste again soon");
    }
    final out = <String>[];
    for (final t in h.summary.top) {
      final m = matchForeign(store.catalogue, t.song);
      if (m.found && m.songUid != null && !out.contains(m.songUid)) {
        out.add(m.songUid!);
      }
    }
    if (out.isEmpty) {
      throw StateError('None of their most played songs are in your library');
    }
    return out;
  }
}
