import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'greek.dart';
import 'names.dart';

/// An artist of the library a song's lookup should bring a [picture] of, or
/// [facts] (genres and a country; artists.dart), and what they are called.
class ArtistWant {
  const ArtistWant(
    this.uid,
    this.names, {
    this.picture = false,
    this.facts = false,
  });
  final String uid;
  final List<String> names;
  final bool picture, facts;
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
    this.artists = const [],
    this.joint = const [],
  });

  final int id;
  final String title, artist, album;
  final double? seconds;
  final String? isrc, year, genre, mbRecording;
  final int? trackNo;

  /// Fields someone emptied on purpose: they stay empty.
  final Set<String> locked;

  /// The album that lacks a cover, by uid, when this song's lookup should
  /// bring it too (art.dart).
  final String? coverFor;

  /// The song's artists of whom something is missing.
  final List<ArtistWant> artists;

  /// The names in its credit that may be several people's, while nobody knows (credits.dart).
  final List<String> joint;

  SongQuery wanting({
    String? cover,
    List<ArtistWant> artists = const [],
    List<String> joint = const [],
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
    artists: artists,
    joint: joint,
  );
}

/// Who stands behind what a source says. Shops all repeat what the label sent
/// them, so two shops agreeing is one witness, not two.
enum Witness { label, community }

/// One of those a song is by, as a source has them: its [id] where that is
/// MusicBrainz's, and a [picture] where there is one.
typedef Act = ({String id, String name, String? picture});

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

  /// Whom the song is by, guests too, the lead first: each as one act.
  final List<Act> credits;

  /// What all editions of the album have in common, by MusicBrainz's id.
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

/// A picture somebody can choose by hand: the address of the whole one, and
/// what it is of.
class PictureOffer {
  const PictureOffer(this.url, this.title, {this.by = '', this.year = ''});
  final String url, title, by, year;

  Map<String, Object?> toJson() => {
    'url': url,
    'title': title,
    if (by.isNotEmpty) 'by': by,
    if (year.isNotEmpty) 'year': year,
  };
}

/// A service that has pictures of artists by name, and covers.
abstract interface class PictureSource {
  String get name;
  Future<List<PictureOffer>> pictures(String artist);
  Future<List<PictureOffer>> covers(String album, String artist);
}

/// Pictures to choose from in the Edit: of the artist called [artist], or with
/// [album] covers of that. Somebody waits for them, so what one of the
/// [sources] has is given out as soon as it answers, its closest first, and
/// what the others have is added after it: nothing on screen moves. One that
/// takes longer than [patience] is left out. Ends with [SourceUnavailable]
/// when nobody could be asked.
Stream<List<PictureOffer>> findPictures(
  Iterable<PictureSource> sources, {
  required String artist,
  String? album,
  int each = 12,
  Duration patience = const Duration(seconds: 12),
}) {
  int far(PictureOffer o) => album == null
      ? (artistAgrees(artist, o.title) ? 0 : 1)
      : (albumAgrees(album, o.title) ? 0 : 2) +
            (artist.isEmpty || artistAgrees(artist, o.by) ? 0 : 1);
  final out = StreamController<List<PictureOffer>>();
  final found = <PictureOffer>[], seen = <String>{};
  var answered = false;
  SourceUnavailable? away;

  Future<void> ask(PictureSource s) async {
    final List<PictureOffer> got;
    try {
      got = await (album == null ? s.pictures(artist) : s.covers(album, artist))
          .timeout(patience);
    } on SourceUnavailable catch (e) {
      away = e;
      return;
    } on TimeoutException {
      away = SourceUnavailable('${s.name} took too long');
      return;
    }
    answered = true;
    final near = [
      for (final o in got)
        if (seen.add(o.url)) o,
    ].indexed.toList();
    near.sort((a, b) {
      final c = far(a.$2).compareTo(far(b.$2));
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
    found.addAll([for (final (_, o) in near.take(each)) o]);
    if (!out.isClosed) out.add(List.of(found));
  }

  out.onListen = () async {
    try {
      await Future.wait([for (final s in sources) ask(s)]);
      if (away case final e? when !answered) out.addError(e);
    } catch (e, st) {
      out.addError(e, st);
    } finally {
      unawaited(out.close());
    }
  };
  return out.stream;
}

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
class DeezerSource implements SongSource, PictureSource {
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

  /// Without a picture it sends a grey figure, whose address has no hash
  /// (".../cover//1000x1000...") or the hash of nothing.
  static String? _image(Object? v) {
    final s = _s(v);
    return s.isEmpty || _noPicture.hasMatch(s) ? null : s;
  }

  @override
  Future<List<PictureOffer>> pictures(String name) async {
    final r = await _get('search/artist', {'q': name, 'limit': '12'});
    return [
      for (final a in _l(r['data']))
        if (_image(a['picture_xl']) case final url?)
          PictureOffer(url, _s(a['name'])),
    ];
  }

  @override
  Future<List<PictureOffer>> covers(String album, String artist) async {
    final r = await _get('search/album', {
      'q': '$artist $album'.trim(),
      'limit': '15',
    });
    return [
      for (final a in _l(r['data']))
        if (_image(a['cover_xl']) case final url?)
          PictureOffer(url, _s(a['title']), by: _s(_m(a['artist'])['name'])),
    ];
  }

  Candidate _of(Map t) {
    final album = _m(t['album']), artist = _m(t['artist']);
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
      cover: _image(album['cover_xl']),
      artistPicture: _image(artist['picture_xl']),
      credits: [
        for (final c in _l(t['contributors']))
          if (_s(c['name']) case final n when n.isNotEmpty)
            (id: '', name: n, picture: _image(c['picture_xl'])),
      ],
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
    for (final term in searchTerms(q)) {
      final r = await _get('search', {'q': term, 'limit': '25'});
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
    // Only the song by itself names all it is by.
    final t = c.isrcs.isEmpty || c.trackNo == null || c.credits.isEmpty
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
      credits: full.credits,
    );
  }

  @override
  void close() => _web.close();
}

/// What to search a shop for, one after the other until it has the song: its
/// artist and title, then with the second name of the credit, then a Greek
/// one in Latin letters.
List<String> searchTerms(SongQuery q) {
  final title = cleanTitle(q.title);
  final terms = [
    for (final artist in creditedArtists(q.artist).take(2)) '$artist $title',
  ];
  return [...terms, if (hasGreek(terms.first)) latinOf(terms.first)];
}

/// MusicBrainz: kept by people, so a second witness beside the shops. One
/// request a second, by its rules, with a [userAgent] that says who asks.
class MusicBrainzSource implements SongSource, ArtistSource, PictureSource {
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
          (id: _s(_m(c['artist'])['id']), name: _s(c['name']), picture: null),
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

  /// It has no pictures of artists.
  @override
  Future<List<PictureOffer>> pictures(String artist) async => const [];

  @override
  Future<List<PictureOffer>> covers(String album, String artist) async {
    final r = _m(
      await _web.get(
        Uri.parse('$_base/release').replace(
          queryParameters: {
            'query': [
              'release:${_phrase(album)}',
              if (artist.isNotEmpty) 'artist:${_phrase(artist)}',
            ].join(' AND '),
            'limit': '30',
            'fmt': 'json',
          },
        ),
      ),
    );
    final seen = <String>{};
    return [
      for (final x in _l(r['releases']))
        if (_s(_m(x['release-group'])['id']) case final group
            when group.isNotEmpty)
          if (seen.add(group))
            PictureOffer(
              // Whichever edition of the album has one.
              'https://coverartarchive.org/release-group/$group/front-1200',
              _s(x['title']),
              by: [
                for (final c in _l(x['artist-credit']))
                  '${_s(c['name'])}${c['joinphrase'] ?? ''}',
              ].join(),
              year: _date(x['date'])?.substring(0, 4) ?? '',
            ),
    ].take(8).toList();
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
    final term = '${leadArtist(q.artist)} ${cleanTitle(q.title)}';
    final out = await _search(term);
    final has = out.any(
      (c) =>
          titleAgreement(q.title, c.title) > 0 &&
          artistAgrees(q.artist, c.artist),
    );
    if (hasGreek(term) && !has) out.addAll(await _search(latinOf(term)));
    return out;
  }

  Future<List<Candidate>> _search(String term) async {
    final j = _m(
      await _web.get(
        Uri.parse('https://itunes.apple.com/search').replace(
          queryParameters: {'term': term, 'entity': 'song', 'limit': '25'},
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
