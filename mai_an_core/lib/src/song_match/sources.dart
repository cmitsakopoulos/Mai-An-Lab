import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'names.dart';

/// Under which names a source's artist is the one of the library that is
/// looked for: its [own], or else that of the [lead], who then stands in for
/// a joint name ("Ann & Bo") without being it.
class ArtistNames {
  const ArtistNames(this.own, {this.lead});
  final List<String> own;
  final String? lead;
}

/// What the library knows of a song before anyone is asked.
class SongQuery {
  const SongQuery({
    required this.id,
    required this.title,
    required this.artist,
    this.album = '',
    this.seconds,
    this.isrc,
    this.year,
    this.trackNo,
    this.genre,
    this.mbRecording,
    this.locked = const {},
    this.coverFor,
    this.pictureFor,
    this.factsFor,
    this.pictureAs,
    this.factsAs,
  });

  final int id;
  final String title, artist, album;
  final double? seconds;
  final String? isrc, year, genre, mbRecording;
  final int? trackNo;

  /// Fields someone emptied on purpose: they stay empty.
  final Set<String> locked;

  /// The album that lacks a cover and the artist that lacks a picture, by
  /// uid, when this song's lookup should bring them too (art.dart).
  final String? coverFor, pictureFor;

  /// The artist whose genres and country aren't known, by uid (artists.dart).
  final String? factsFor;

  /// What [pictureFor] and [factsFor] are called; null for the song's [artist].
  final ArtistNames? pictureAs, factsAs;

  SongQuery wanting({
    String? cover,
    String? picture,
    String? facts,
    ArtistNames? pictureAs,
    ArtistNames? factsAs,
  }) => SongQuery(
    id: id,
    title: title,
    artist: artist,
    album: album,
    seconds: seconds,
    isrc: isrc,
    year: year,
    trackNo: trackNo,
    genre: genre,
    mbRecording: mbRecording,
    locked: locked,
    coverFor: cover,
    pictureFor: picture,
    factsFor: facts,
    pictureAs: pictureAs,
    factsAs: factsAs,
  );
}

/// Who stands behind what a source says. Shops all repeat what the label sent
/// them, so two shops agreeing is one witness, not two.
enum Witness { label, community }

/// A song as a source knows it.
class Candidate {
  const Candidate({
    required this.source,
    required this.witness,
    required this.id,
    required this.title,
    required this.artist,
    this.album = '',
    this.albumId,
    this.seconds,
    this.isrcs = const {},
    this.albumDate,
    this.firstDate,
    this.trackNo,
    this.genres = const [],
    this.credits = const [],
    this.albumGroup,
    this.cover,
    this.artistPicture,
    this.note = '',
  });

  final String source, id, title, artist, album, note;
  final Witness witness;
  final String? albumId, albumDate, firstDate, cover, artistPicture;

  /// The likeliest first.
  final List<String> genres;

  /// Whom the song is by, the lead first; and what all editions of the album
  /// have in common. By MusicBrainz's ids.
  final List<({String id, String name})> credits;
  final String? albumGroup;
  final double? seconds;
  final Set<String> isrcs;
  final int? trackNo;
}

/// A source that couldn't answer. That says nothing about the song: it is
/// asked again later, never counted as "not found".
class SourceUnavailable implements Exception {
  const SourceUnavailable(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract interface class SongSource {
  String get name;
  Witness get witness;

  /// Songs that may be [q]. Throws [SourceUnavailable].
  Future<List<Candidate>> find(SongQuery q);

  /// [c] with the facts a search leaves out, as far as [q] lacks them. Throws
  /// [SourceUnavailable].
  Future<Candidate> complete(Candidate c, SongQuery q);

  void close();
}

/// What is known about an artist.
class ArtistFacts {
  const ArtistFacts({
    required this.id,
    this.country,
    this.area,
    this.genres = const [],
  });

  /// MusicBrainz's.
  final String id;

  /// Two letters ("GR"), and the place as it is called.
  final String? country, area;

  /// By how many say so, the most first.
  final List<({String name, int count})> genres;
}

/// A source that knows artists too.
abstract interface class ArtistSource {
  /// The artist with this id, or null. Throws [SourceUnavailable].
  Future<ArtistFacts?> artist(String id);
}

typedef WebFetch =
    Future<({int status, String body})> Function(
      Uri uri,
      Map<String, String> headers,
    );

/// JSON from one service, one request at a time, [gap] apart. A busy answer is
/// tried again [retries] times; after [patience] questions in a row that got
/// none, the service is left alone for [rest].
class PacedJson {
  PacedJson({
    required this.name,
    required this.gap,
    required this.userAgent,
    this.retries = 3,
    this.backoff = const Duration(seconds: 2),
    this.patience = 5,
    this.rest = const Duration(minutes: 2),
    WebFetch? fetch,
  }) : _fetch = fetch;

  final String name, userAgent;
  final Duration gap, backoff, rest;
  final int retries, patience;
  final WebFetch? _fetch;
  HttpClient? _http;
  Future<void> _tail = Future.value();
  final _clock = Stopwatch()..start();
  Duration? _last, _restUntil;
  int _failed = 0;
  bool _closed = false;

  Future<({int status, String body})> _send(Uri u) async {
    final headers = {
      'user-agent': userAgent,
      'accept': 'application/json',
      // Genre names come in the asker's language otherwise.
      'accept-language': 'en',
    };
    final fetch = _fetch;
    if (fetch != null) return fetch(u, headers);
    final http = _http ??= HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..idleTimeout = const Duration(seconds: 5);
    Future<({int status, String body})> ask() async {
      final req = await http.getUrl(u);
      headers.forEach(req.headers.set);
      final resp = await req.close();
      return (status: resp.statusCode, body: await utf8.decodeStream(resp));
    }

    return ask().timeout(const Duration(seconds: 20));
  }

  /// The answer to [u]; null when there is nothing there (404). [busy] tells
  /// an answer that means "slow down" although it came with a 200.
  Future<Object?> get(Uri u, {bool Function(Object? json)? busy}) {
    final done = Completer<Object?>();
    _tail = _tail.then((_) async {
      try {
        final until = _restUntil;
        if (until != null && _clock.elapsed < until) {
          throw SourceUnavailable('$name is being left alone for a while');
        }
        final json = await _get(u, busy);
        _failed = 0;
        done.complete(json);
      } on SourceUnavailable catch (e, st) {
        if ((_restUntil == null || _clock.elapsed >= _restUntil!) &&
            ++_failed >= patience) {
          _failed = 0;
          _restUntil = _clock.elapsed + rest;
        }
        done.completeError(e, st);
      } catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }

  Future<Object?> _get(Uri u, bool Function(Object? json)? busy) async {
    for (var attempt = 0; ; attempt++) {
      if (_closed) throw SourceUnavailable('$name was closed');
      final last = _last;
      if (last != null) {
        final wait = gap - (_clock.elapsed - last);
        if (wait > Duration.zero) await Future<void>.delayed(wait);
      }
      _last = _clock.elapsed;
      String why;
      try {
        final r = await _send(u);
        if (r.status == 404) return null;
        if (r.status == 200) {
          final json = jsonDecode(r.body);
          if (busy == null || !busy(json)) return json;
          why = 'is busy';
        } else if (r.status == 429 || r.status == 403 || r.status >= 500) {
          why = 'is busy (${r.status})';
        } else {
          throw SourceUnavailable('$name answered ${r.status}');
        }
      } on StateError {
        throw SourceUnavailable('$name was closed'); // while it was asked
      } on IOException {
        why = 'could not be reached';
      } on TimeoutException {
        why = 'took too long';
      } on FormatException {
        why = 'sent something unreadable';
      }
      if (attempt >= retries) throw SourceUnavailable('$name $why');
      await Future<void>.delayed(backoff * (attempt + 1));
    }
  }

  void close() {
    _closed = true;
    _http?.close(force: true);
  }
}

String _s(Object? v) => v is String ? v.trim() : '';
double? _n(Object? v) => v is num && v > 0 ? v.toDouble() : null;
int? _i(Object? v) => v is num && v > 0 ? v.toInt() : null;
Map _m(Object? v) => v is Map ? v : const {};
List<Map> _l(Object? v) => v is List ? v.whereType<Map>().toList() : const [];

/// Named things, by how many say so; as they came where nobody counted.
List<Map> _byCount(Object? v) {
  final all = _l(v).where((g) => _s(g['name']).isNotEmpty).indexed.toList();
  int n(Map g) => _i(g['count']) ?? 0;
  all.sort((a, b) {
    final c = n(b.$2).compareTo(n(a.$2));
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  return [for (final (_, g) in all) g];
}

/// Their names, the first few: a genre one person gave says little.
List<String> _names(Object? v) => [
  for (final g in _byCount(v).take(5)) _s(g['name']),
];
String? _date(Object? v) {
  final s = _s(v);
  return RegExp(r'^[12]\d{3}').hasMatch(s) && !s.startsWith('1000') ? s : null;
}

/// Deezer's public catalogue (`api.deezer.com`): no account and no audio.
class DeezerSource implements SongSource {
  DeezerSource({required String userAgent, WebFetch? fetch, Duration? gap})
    : _web = PacedJson(
        name: 'Deezer',
        gap: gap ?? const Duration(milliseconds: 130),
        userAgent: userAgent,
        fetch: fetch,
      );

  static const _base = 'https://api.deezer.com';
  final PacedJson _web;
  final _albums = <String, Future<Map>>{};

  @override
  String get name => 'deezer';
  @override
  Witness get witness => Witness.label;

  static final _noPicture = RegExp(
    '/(cover|artist)/(d41d8cd98f00b204e9800998ecf8427e)?/',
  );

  /// Errors come with a 200: 4 is its quota, 700 "busy"; 800 is "no data".
  Future<Map> _get(String path, [Map<String, String>? q]) async {
    final j = await _web.get(
      Uri.parse('$_base/$path').replace(queryParameters: q),
      busy: (j) => const {4, 700}.contains(_m(_m(j)['error'])['code']),
    );
    return _m(j).containsKey('error') ? const {} : _m(j);
  }

  Candidate _of(Map t) {
    final album = _m(t['album']), artist = _m(t['artist']);
    // Without a picture it sends a grey figure, whose address has no hash
    // (".../cover//1000x1000...") or the hash of nothing.
    String? image(Object? v) {
      final s = _s(v);
      return s.isEmpty || _noPicture.hasMatch(s) ? null : s;
    }

    final isrc = _s(t['isrc']).toUpperCase();
    return Candidate(
      source: name,
      witness: witness,
      id: '${t['id']}',
      title: _s(t['title']),
      artist: _s(artist['name']),
      album: _s(album['title']),
      albumId: album['id'] == null ? null : '${album['id']}',
      seconds: _n(t['duration']),
      isrcs: {if (isrc.isNotEmpty) isrc},
      trackNo: _i(t['track_position']),
      albumDate: _date(album['release_date']),
      cover: image(album['cover_xl']),
      artistPicture: image(artist['picture_xl']),
    );
  }

  @override
  Future<List<Candidate>> find(SongQuery q) async {
    final out = <Candidate>[];
    if (q.isrc case final isrc?) {
      final t = await _get('track/isrc:${Uri.encodeComponent(isrc)}');
      if (t['id'] != null) {
        final c = _of(t);
        out.add(c);
        if (albumAgrees(q.album, c.album) &&
            titleAgreement(q.title, c.title) == 2) {
          return out;
        }
      }
    }
    // Under the second name only when the first led nowhere: "Ann & Bo" may
    // be sold as Bo's.
    for (final artist in creditedArtists(q.artist).take(2)) {
      final r = await _get('search', {
        'q': '$artist ${cleanTitle(q.title)}',
        'limit': '25',
      });
      out.addAll(_l(r['data']).map(_of));
      if (out.any(
        (c) =>
            titleAgreement(q.title, c.title) > 0 &&
            artistAgrees(q.artist, c.artist),
      )) {
        break;
      }
    }
    return out;
  }

  @override
  Future<Candidate> complete(Candidate c, SongQuery q) async {
    final t = c.isrcs.isEmpty || c.trackNo == null
        ? await _get('track/${c.id}')
        : const {};
    final full = t['id'] == null ? c : _of(t);
    final al = c.albumId == null
        ? const {}
        : await (_albums[c.albumId!] ??= _get('album/${c.albumId}'));
    return Candidate(
      source: name,
      witness: witness,
      id: c.id,
      title: c.title,
      artist: c.artist,
      album: c.album,
      albumId: c.albumId,
      seconds: c.seconds,
      isrcs: full.isrcs,
      trackNo: full.trackNo,
      albumDate: _date(al['release_date']) ?? full.albumDate,
      genres: _names(_m(al['genres'])['data']),
      cover: full.cover ?? c.cover,
      artistPicture: full.artistPicture ?? c.artistPicture,
    );
  }

  @override
  void close() => _web.close();
}

/// MusicBrainz: kept by people, so a second witness beside the shops. One
/// request a second, by its rules, with a [userAgent] that says who asks.
class MusicBrainzSource implements SongSource, ArtistSource {
  MusicBrainzSource({required String userAgent, WebFetch? fetch, Duration? gap})
    : _web = PacedJson(
        name: 'MusicBrainz',
        gap: gap ?? const Duration(milliseconds: 1100),
        userAgent: userAgent,
        fetch: fetch,
        // At busy hours it turns most searches away, at once: asking again a
        // little later is what works.
        retries: 6,
        backoff: const Duration(seconds: 1),
      );

  static const _base = 'https://musicbrainz.org/ws/2';
  final PacedJson _web;
  final _groups = <String, Future<List<String>>>{};

  @override
  String get name => 'musicbrainz';
  @override
  Witness get witness => Witness.community;

  static String _phrase(String s) =>
      '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';

  /// Ask by ISRC and by name at once, under every name it may be by: one
  /// request a song.
  static String queryFor(SongQuery q) {
    final names = {q.artist.trim(), ...creditedArtists(q.artist).take(3)};
    final title = cleanTitle(q.title), words = wordsBesideStars(title);
    final byName =
        'recording:'
        '${words.isEmpty ? _phrase(title) : '(${words.join(' AND ')})'} AND '
        '(${names.map((n) => 'artist:${_phrase(n)}').join(' OR ')})';
    final isrc = q.isrc;
    return isrc == null ? byName : 'isrc:$isrc OR ($byName)';
  }

  @override
  Future<List<Candidate>> find(SongQuery q) async {
    final j = _m(
      await _web.get(
        Uri.parse('$_base/recording').replace(
          queryParameters: {'query': queryFor(q), 'limit': '50', 'fmt': 'json'},
        ),
      ),
    );
    return [for (final r in _l(j['recordings'])) _of(r, q.album)];
  }

  Candidate _of(Map r, String wantAlbum) {
    final credits = _l(r['artist-credit']);
    final credit = credits
        .map((c) => '${c['name'] ?? ''}${c['joinphrase'] ?? ''}')
        .join();
    final rels = _l(r['releases']);
    final mine =
        rels.where((x) => albumAgrees(wantAlbum, _s(x['title']))).toList()
          ..sort(
            (a, b) =>
                (_date(a['date']) ?? '9').compareTo(_date(b['date']) ?? '9'),
          );
    final rel = mine.firstOrNull ?? rels.firstOrNull;
    final group = _s(_m(mine.firstOrNull?['release-group'])['id']);
    int? no;
    for (final md in _l(rel?['media'])) {
      final t = _l(md['track'] ?? md['tracks']).firstOrNull;
      if (t != null) no ??= int.tryParse('${t['number']}');
    }
    return Candidate(
      source: name,
      witness: witness,
      id: _s(r['id']),
      title: _s(r['title']),
      artist: credit,
      album: _s(rel?['title']),
      albumId: rel == null ? null : _s(rel['id']),
      seconds: switch (_n(r['length'])) {
        final ms? => ms / 1000,
        null => null,
      },
      isrcs: {
        for (final x in r['isrcs'] is List ? r['isrcs'] as List : const [])
          if (_s(x is Map ? x['id'] : x) case final i when i.isNotEmpty) i,
      },
      albumDate: mine.isEmpty ? null : _date(mine.first['date']),
      firstDate: _date(r['first-release-date']),
      trackNo: no,
      // Whichever edition of the album has one.
      cover: group.isEmpty
          ? null
          : 'https://coverartarchive.org/release-group/$group/front-1200',
      albumGroup: group.isEmpty ? null : group,
      credits: [
        for (final c in credits)
          (id: _s(_m(c['artist'])['id']), name: _s(c['name'])),
      ],
      genres: _names(r['tags']),
      note: _s(r['disambiguation']),
    );
  }

  /// The search says all that is used, but for the album's genres: those are
  /// asked for only when the song has none.
  @override
  Future<Candidate> complete(Candidate c, SongQuery q) async {
    final group = c.albumGroup;
    if (group == null || q.genre != null || q.locked.contains('genre')) {
      return c;
    }
    final List<String> more;
    try {
      more = await (_groups[group] ??= _genresOf('release-group/$group'));
    } on SourceUnavailable {
      _groups.remove(group)?.ignore();
      return c; // it still is a witness to the rest
    }
    return Candidate(
      source: name,
      witness: witness,
      id: c.id,
      title: c.title,
      artist: c.artist,
      album: c.album,
      albumId: c.albumId,
      seconds: c.seconds,
      isrcs: c.isrcs,
      albumDate: c.albumDate,
      firstDate: c.firstDate,
      trackNo: c.trackNo,
      genres: [...more, ...c.genres],
      credits: c.credits,
      albumGroup: group,
      cover: c.cover,
      note: c.note,
    );
  }

  Future<Map> _about(String path) async => _m(
    await _web.get(
      Uri.parse(
        '$_base/$path',
      ).replace(queryParameters: const {'inc': 'genres', 'fmt': 'json'}),
    ),
  );

  Future<List<String>> _genresOf(String path) async =>
      _names((await _about(path))['genres']);

  @override
  Future<ArtistFacts?> artist(String id) async {
    final a = await _about('artist/$id');
    if (_s(a['id']).isEmpty) return null;
    final area = _m(a['area']);
    final codes = area['iso-3166-1-codes'];
    final code = _s(a['country']).isNotEmpty
        ? _s(a['country'])
        : codes is List
        ? _s(codes.firstOrNull)
        : '';
    return ArtistFacts(
      id: id,
      country: RegExp(r'^[A-Z]{2}$').hasMatch(code) && !code.startsWith('X')
          ? code
          : null,
      area: _s(area['name']).isEmpty ? null : _s(area['name']),
      genres: [
        for (final g in _byCount(a['genres']).take(8))
          (name: _s(g['name']), count: _i(g['count']) ?? 1),
      ],
    );
  }

  @override
  void close() => _web.close();
}

/// Apple's public search: slow (some 20 requests a minute), so it is only
/// asked about songs the others leave open. Facts only: its pictures may not
/// be used outside a shop link.
class ItunesSource implements SongSource {
  ItunesSource({required String userAgent, WebFetch? fetch, Duration? gap})
    : _web = PacedJson(
        name: 'iTunes',
        gap: gap ?? const Duration(milliseconds: 3200),
        userAgent: userAgent,
        fetch: fetch,
        retries: 1,
      );

  final PacedJson _web;

  @override
  String get name => 'itunes';
  @override
  Witness get witness => Witness.label;

  @override
  Future<List<Candidate>> find(SongQuery q) async {
    final j = _m(
      await _web.get(
        Uri.parse('https://itunes.apple.com/search').replace(
          queryParameters: {
            'term': '${leadArtist(q.artist)} ${cleanTitle(q.title)}',
            'entity': 'song',
            'limit': '25',
          },
        ),
      ),
    );
    return [
      for (final t in _l(j['results']))
        Candidate(
          source: name,
          witness: witness,
          id: '${t['trackId']}',
          title: _s(t['trackName']),
          artist: _s(t['artistName']),
          album: _s(t['collectionName']),
          albumId: '${t['collectionId']}',
          seconds: switch (_n(t['trackTimeMillis'])) {
            final ms? => ms / 1000,
            null => null,
          },
          albumDate: _date(t['releaseDate']),
          trackNo: _i(t['trackNumber']),
          genres: [
            if (_s(t['primaryGenreName']) case final g when g.isNotEmpty) g,
          ],
        ),
    ];
  }

  @override
  Future<Candidate> complete(Candidate c, SongQuery q) async => c;

  @override
  void close() => _web.close();
}
