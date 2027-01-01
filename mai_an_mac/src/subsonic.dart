import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_match.dart' show artThumb;
import 'package:mai_an_core/text_fold.dart';

import 'ffmpeg.dart';
import 'music_apps.dart';
import 'playback.dart';
import 'subsonic_library.dart';

/// Why a call is refused, as Subsonic numbers it.
class SubsonicError implements Exception {
  const SubsonicError(this.code, this.message);
  const SubsonicError.missing(String what)
    : this(10, 'Required parameter "$what" is missing');
  const SubsonicError.gone() : this(70, 'Not in the library');
  const SubsonicError.readOnly() : this(50, 'Change this in Mai An');
  final int code;
  final String message;
}

/// The library for other music apps, over the Subsonic API (1.16.1) with
/// OpenSubsonic's additions: https://opensubsonic.netlify.app.
///
/// It plays, browses, searches and counts what was heard. It changes nothing
/// else: playlists, ratings and details belong to Mai An, which syncs them.
class Subsonic {
  Subsonic({
    required this.apps,
    required this.library,
    required this.catalogue,
    required this.version,
    required this.coverDir,
    required this.sendSong,
    this.ffmpeg,
    this.onHeard,
    this.log,
  });

  final MusicApps apps;
  final SubsonicLibrary library;
  final Catalogue Function() catalogue;
  final String version;

  /// Larger covers, made from the songs' files.
  final Directory coverDir;
  final Ffmpeg? Function()? ffmpeg;

  /// Answers [req] with a song's file, in the quality `as` or as it is.
  final Future<void> Function(
    HttpRequest req,
    SubSong song, {
    String? as,
    required String to,
  })
  sendSong;

  /// Something changed that this computer's page shows.
  final void Function()? onHeard;
  final void Function(String)? log;

  static const _api = '1.16.1';
  static const _maxBody = 1 << 20;

  static const _extensions = {
    'apiKeyAuthentication': [1],
    'formPost': [1],
    'songLyrics': [1],
    'sonicSimilarity': [1],
    'topSongsByArtistId': [1],
  };

  static bool claims(String path) =>
      path == '/rest' || path.startsWith('/rest/');

  Future<void> handle(HttpRequest req) async {
    final near = req.connectionInfo?.remoteAddress;
    if (near == null || !isNearAddress(near)) {
      req.response.statusCode = HttpStatus.forbidden;
      return req.response.close();
    }
    // Players that are web pages: they need the password like any other.
    req.response.headers
      ..set('access-control-allow-origin', '*')
      ..set('access-control-allow-headers', '*');
    if (req.method == 'OPTIONS') {
      req.response.statusCode = HttpStatus.noContent;
      return req.response.close();
    }
    var q = _Query(req.uri.queryParametersAll);
    var method = req.uri.path.replaceFirst(RegExp('^/rest/?'), '');
    if (method.endsWith('.view')) {
      method = method.substring(0, method.length - 5);
    }
    try {
      if (req.method == 'POST') {
        q = q.and(await _form(req));
      } else if (req.method != 'GET' && req.method != 'HEAD') {
        throw const SubsonicError(0, 'GET or POST');
      }
      // The one call that says how to sign in answers without it.
      if (method == 'getOpenSubsonicExtensions') {
        return await _answer(req, q, _extensionList());
      }
      final app = _signIn(q);
      final first = app['seen'] == null;
      final rev = apps.rev;
      apps.heard(app, q['c']);
      if (first) log?.call('The music app "${app['name']}" connected');
      if (apps.rev != rev) onHeard?.call();
      library.refresh();
      switch (method) {
        case 'stream':
        case 'download':
          return await sendSong(
            req,
            _song(q),
            as: method == 'stream' ? quality(q, _song(q)) : null,
            to: '${app['name']}',
          );
        case 'getCoverArt':
          return await _cover(req, q);
      }
      await _answer(req, q, _call(method, q, app));
    } on SubsonicError catch (e) {
      // A player asking for bytes looks at the status first.
      final bytes = const {
        'stream',
        'download',
        'getCoverArt',
      }.contains(method);
      await _answer(
        req,
        q,
        {
          'error': {'code': e.code, 'message': e.message},
        },
        ok: false,
        status: bytes && e.code == 70 ? 404 : 200,
      );
    }
  }

  static Future<Map<String, List<String>>> _form(HttpRequest req) async {
    final type = req.headers.contentType?.mimeType;
    if (type != null && type != 'application/x-www-form-urlencoded') {
      throw const SubsonicError(0, 'Send a form');
    }
    final out = <int>[];
    await for (final part in req.timeout(const Duration(seconds: 20))) {
      out.addAll(part);
      if (out.length > _maxBody) throw const SubsonicError(0, 'Too long');
    }
    try {
      return Uri(query: utf8.decode(out)).queryParametersAll;
    } on FormatException {
      throw const SubsonicError(0, 'Not a form');
    }
  }

  Map<String, Object?> _signIn(_Query q) {
    if (q['apiKey'] case final key?) {
      if (['u', 'p', 't', 's'].any((k) => q[k] != null)) {
        throw const SubsonicError(43, 'An API key goes alone');
      }
      return apps.byPassword(key) ??
          (throw const SubsonicError(44, 'Invalid API key'));
    }
    if (q['u'] == null) throw const SubsonicError.missing('u');
    final t = q['t'], s = q['s'], p = q['p'];
    if (t == null && p == null) throw const SubsonicError.missing('p');
    if (t != null && s == null) throw const SubsonicError.missing('s');
    return (t != null ? apps.byToken(t, s!) : apps.byPassword(p!)) ??
        (throw const SubsonicError(40, 'Wrong username or password'));
  }

  // ── what is asked for ──

  SubSong _song(_Query q, [String key = 'id']) =>
      library.songs[q.need(key)] ?? (throw const SubsonicError.gone());

  SubAlbum _album(String id) =>
      library.albums[_bare(id, 'al-')] ?? (throw const SubsonicError.gone());

  SubArtist _artist(String id) =>
      library.artists[_bare(id, 'ar-')] ?? (throw const SubsonicError.gone());

  static String? _bare(String id, String kind) =>
      id.startsWith(kind) ? id.substring(kind.length) : null;

  /// The quality a stream is made in (`as` of this computer's own files), or
  /// null for the file as it is. The nearest of ours to what was asked.
  static String? quality(_Query q, SubSong song) {
    final format = q['format']?.toLowerCase(), most = q.number('maxBitRate', 0);
    if (format == 'raw' || (format == null && most == 0)) return null;
    final has = (song.file['bitrate'] as num?)?.toInt() ?? 0;
    final codec = audioFormatOf(song.file);
    if (format == null || format == codec) {
      if (most == 0 || (has > 0 && has <= most)) return null;
    }
    if (format == 'flac' && isLosslessFile(song.file) && most == 0) {
      return null;
    }
    final kbps = most == 0 ? 256 : most;
    return (format == 'opus' || format == 'ogg'
            ? kbps >= 256
                  ? FormatProfile.opus256
                  : kbps >= 192
                  ? FormatProfile.opus192
                  : FormatProfile.opus160
            : format == 'mp3'
            ? kbps >= 320
                  ? FormatProfile.mp3At320
                  : kbps >= 256
                  ? FormatProfile.mp3At256
                  : FormatProfile.mp3At192
            : kbps >= 320
            ? FormatProfile.high
            : kbps >= 256
            ? FormatProfile.aac256
            : FormatProfile.aac192)
        .wire;
  }

  Map<String, Object?> _call(
    String method,
    _Query q,
    Map<String, Object?> app,
  ) {
    switch (method) {
      case 'ping':
        return const {};
      case 'getLicense':
        return const {
          'license': {'valid': true},
        };
      case 'tokenInfo':
        return const {
          'tokenInfo': {'username': MusicApps.user},
        };
      case 'getUser':
        return const {
          'user': {
            'username': MusicApps.user,
            'scrobblingEnabled': true,
            'adminRole': false,
            'settingsRole': false,
            'downloadRole': true,
            'uploadRole': false,
            'playlistRole': false,
            'coverArtRole': false,
            'commentRole': false,
            'podcastRole': false,
            'streamRole': true,
            'jukeboxRole': false,
            'shareRole': false,
            'videoConversionRole': false,
            'folder': [1],
          },
        };
      case 'getScanStatus':
        return {
          'scanStatus': {'scanning': false, 'count': library.songs.length},
        };

      // ── browsing ──
      case 'getMusicFolders':
        return const {
          'musicFolders': {
            'musicFolder': [
              {'id': 1, 'name': 'Mai An'},
            ],
          },
        };
      case 'getArtists':
        return {
          'artists': {
            'ignoredArticles': _articles,
            'index': _index(_artistJson),
          },
        };
      case 'getIndexes':
        return {
          'indexes': {
            'ignoredArticles': _articles,
            'lastModified': _ms(
              library.songs.values.fold<double>(0, (n, s) => max(n, s.added)),
            ),
            'index': _index((a) => {'id': 'ar-${a.uid}', 'name': a.name}),
          },
        };
      case 'getArtist':
        final a = _artist(q.need('id'));
        return {
          'artist': {
            ..._artistJson(a),
            'album': [for (final x in _byYear(a.albums)) _albumJson(x)],
          },
        };
      case 'getAlbum':
        final a = _album(q.need('id'));
        return {
          'album': {
            ..._albumJson(a),
            'song': [for (final s in a.songs) _songJson(s)],
          },
        };
      case 'getSong':
        return {'song': _songJson(_song(q))};
      case 'getMusicDirectory':
        return {'directory': _directory(q.need('id'))};
      case 'getGenres':
        return {
          'genres': {'genre': _genres()},
        };
      case 'getArtistInfo' || 'getArtistInfo2':
        return {method.replaceFirst('getA', 'a'): const <String, Object?>{}};
      case 'getAlbumInfo' || 'getAlbumInfo2':
        return const {'albumInfo': <String, Object?>{}};

      // ── lists ──
      case 'getAlbumList':
        return {
          'albumList': {
            'album': [for (final a in _albumList(q)) _albumDir(a)],
          },
        };
      case 'getAlbumList2':
        return {
          'albumList2': {
            'album': [for (final a in _albumList(q)) _albumJson(a)],
          },
        };
      case 'getRandomSongs':
        final from = q.number('fromYear', 0), to = q.number('toYear', 9999);
        final genre = q['genre'];
        return {
          'randomSongs': _songs(
            library
                .shuffled(
                  library.songs.values.where(
                    (s) =>
                        (genre == null ||
                            SubsonicLibrary.hasGenre(s.genre, genre)) &&
                        ((from == 0 && to == 9999) ||
                            (s.year != null &&
                                s.year! >= from &&
                                s.year! <= to)),
                  ),
                )
                .take(q.number('size', 10, max: 500)),
          ),
        };
      case 'getSongsByGenre':
        final genre = q.need('genre');
        return {
          'songsByGenre': _songs(
            library.songs.values
                .where((s) => SubsonicLibrary.hasGenre(s.genre, genre))
                .skip(q.number('offset', 0))
                .take(q.number('count', 10, max: 500)),
          ),
        };
      case 'getTopSongs':
        final id = q['id'];
        final name = id == null ? fold(q.need('artist')) : '';
        final a = id != null
            ? _artist(id)
            : library.artists.values.where((a) => a.hay == name).firstOrNull;
        return {
          'topSongs': _songs(
            _mostPlayed(
              a?.songs ?? const [],
            ).where((s) => s.plays > 0).take(q.number('count', 50, max: 500)),
          ),
        };
      case 'search2' || 'search3':
        final query = q['query'] ?? '';
        List<Map<String, Object?>> some<T>(
          String kind,
          Iterable<T> all,
          String Function(T) hay,
          Map<String, Object?> Function(T) json,
        ) => [
          for (final x
              in SubsonicLibrary.matching(all, query, hay)
                  .skip(q.number('${kind}Offset', 0))
                  .take(q.number('${kind}Count', 20)))
            json(x),
        ];
        final old = method == 'search2';
        return {
          old ? 'searchResult2' : 'searchResult3': {
            'artist': some(
              'artist',
              _filed,
              (a) => a.hay,
              old
                  ? (SubArtist a) => {'id': 'ar-${a.uid}', 'name': a.name}
                  : _artistJson,
            ),
            'album': some(
              'album',
              library.albums.values,
              (a) => a.hay,
              old ? _albumDir : _albumJson,
            ),
            'song': some('song', library.songs.values, (s) => s.hay, _songJson),
          },
        };
      case 'getPlaylists':
        return {
          'playlists': {
            'playlist': [
              for (final p in library.playlists.values) _playlistJson(p),
            ],
          },
        };
      case 'getPlaylist':
        final p =
            library.playlists[_bare(q.need('id'), 'pl-')] ??
            (throw const SubsonicError.gone());
        return {
          'playlist': {
            ..._playlistJson(p),
            'entry': [for (final s in p.songs) _songJson(s)],
          },
        };

      // ── by sound ──
      case 'getSonicSimilarTracks':
        return {
          'sonicMatch': _matches(
            library.similar(_song(q), q.number('count', 10, max: 500)),
          ),
        };
      case 'findSonicPath':
        return {
          'sonicMatch': _matches(
            library.path(
              _song(q, 'startSongId'),
              _song(q, 'endSongId'),
              q.number('count', 25, max: 200),
            ),
          ),
        };
      case 'getSimilarSongs' || 'getSimilarSongs2':
        return {
          method.replaceFirst('getS', 's'): _songs(
            _like(q.need('id'), q.number('count', 50, max: 500)),
          ),
        };

      // ── lyrics ──
      case 'getLyricsBySongId':
        return {
          'lyricsList': {'structuredLyrics': _lyrics(_song(q))},
        };
      case 'getLyrics':
        final title = fold(q['title'] ?? ''), by = fold(q['artist'] ?? '');
        final s = library.songs.values
            .where((s) => fold(s.title) == title && fold(s.artist).contains(by))
            .firstOrNull;
        final l = s == null ? null : storedLyrics(catalogue().db, s.id);
        return {
          'lyrics': {
            if (s != null && l != null) ...{
              'artist': s.artist,
              'title': s.title,
              'value': l.synced
                  ? l.lines.map((x) => x.text).join('\n')
                  : l.text,
            },
          },
        };

      // ── what was heard ──
      case 'scrobble':
        _heard(q);
        return const {};

      // ── nothing of these here ──
      case 'getStarred':
        return const {'starred': <String, Object?>{}};
      case 'getStarred2':
        return const {'starred2': <String, Object?>{}};
      case 'getNowPlaying':
        return const {
          'nowPlaying': {'entry': <Object?>[]},
        };
      case 'getBookmarks':
        return const {'bookmarks': <String, Object?>{}};
      case 'getPlayQueue':
        return const {};
      case 'getInternetRadioStations':
        return const {'internetRadioStations': <String, Object?>{}};
      case 'getPodcasts':
        return const {'podcasts': <String, Object?>{}};
      case 'getShares':
        return const {'shares': <String, Object?>{}};
      case 'star' ||
          'unstar' ||
          'setRating' ||
          'createPlaylist' ||
          'updatePlaylist' ||
          'deletePlaylist' ||
          'startScan':
        throw const SubsonicError.readOnly();
    }
    throw SubsonicError(0, 'Mai An does not do "$method"');
  }

  static Map<String, Object?> _extensionList() => {
    'openSubsonicExtensions': [
      for (final e in _extensions.entries) {'name': e.key, 'versions': e.value},
    ],
  };

  static final _articles = SubsonicLibrary.articles
      .map((a) => a[0].toUpperCase() + a.substring(1))
      .join(' ');

  /// The artists with an album to open, as a list files them. Someone who
  /// is only ever a guest is found from the song.
  List<SubArtist> get _filed => [
    for (final a in library.artists.values)
      if (a.albums.isNotEmpty) a,
  ]..sort((a, b) => a.sort.compareTo(b.sort));

  List<Map<String, Object?>> _index(
    Map<String, Object?> Function(SubArtist) json,
  ) {
    final out = <String, List<Map<String, Object?>>>{};
    for (final a in _filed) {
      final c = a.sort.isEmpty ? '#' : a.sort.substring(0, 1).toUpperCase();
      final letter = RegExp(r'\p{L}', unicode: true).hasMatch(c) ? c : '#';
      (out[letter] ??= []).add(json(a));
    }
    return [
      for (final e in out.entries) {'name': e.key, 'artist': e.value},
    ];
  }

  static List<SubAlbum> _byYear(Iterable<SubAlbum> all) =>
      all.toList()..sort((a, b) {
        final y = (a.year ?? 9999).compareTo(b.year ?? 9999);
        return y != 0 ? y : a.title.compareTo(b.title);
      });

  static List<SubSong> _mostPlayed(Iterable<SubSong> all) =>
      all.toList()..sort((a, b) => b.plays.compareTo(a.plays));

  List<Map<String, Object?>> _genres() {
    final name = <String, String>{};
    final songs = <String, int>{}, albums = <String, Set<SubAlbum>>{};
    for (final s in library.songs.values) {
      for (final g in SubsonicLibrary.genresOf(s.genre)) {
        final k = g.toLowerCase();
        name[k] ??= g;
        songs[k] = (songs[k] ?? 0) + 1;
        (albums[k] ??= {}).add(s.album);
      }
    }
    return [
      for (final k in name.keys.toList()..sort())
        {
          'value': name[k],
          'songCount': songs[k],
          'albumCount': albums[k]!.length,
        },
    ];
  }

  Iterable<SubAlbum> _albumList(_Query q) {
    final all = library.albums.values.toList();
    int text(String a, String b) => a.compareTo(b);
    final type = q.need('type');
    final Iterable<SubAlbum> out;
    switch (type) {
      case 'random':
        out = library.shuffled(all);
      case 'newest':
        out = all..sort((a, b) => b.added.compareTo(a.added));
      case 'frequent':
        out = all.where((a) => a.plays > 0).toList()
          ..sort((a, b) => b.plays.compareTo(a.plays));
      case 'recent':
        out = all.where((a) => a.played > 0).toList()
          ..sort((a, b) => b.played.compareTo(a.played));
      case 'alphabeticalByName':
        out = all..sort((a, b) => text(a.hay, b.hay));
      case 'alphabeticalByArtist':
        out = all
          ..sort((a, b) {
            final c = text(a.artist.sort, b.artist.sort);
            return c != 0 ? c : text(a.hay, b.hay);
          });
      case 'byYear':
        final from = q.number('fromYear', 0), to = q.number('toYear', 9999);
        final lo = min(from, to), hi = max(from, to);
        final some = _byYear(
          all.where((a) => a.year != null && a.year! >= lo && a.year! <= hi),
        );
        out = from > to ? some.reversed : some;
      case 'byGenre':
        final g = q.need('genre');
        out = all.where(
          (a) => a.songs.any((s) => SubsonicLibrary.hasGenre(s.genre, g)),
        );
      // Mai An has no stars and no ratings.
      case 'starred' || 'highest':
        out = const [];
      default:
        throw SubsonicError(0, 'Mai An has no "$type" list');
    }
    return out.skip(q.number('offset', 0)).take(q.number('size', 10, max: 500));
  }

  /// Songs like a song, an album or an artist: by sound, a few from each of
  /// its songs that are played most.
  Iterable<SubSong> _like(String id, int count) {
    final song = library.songs[id];
    if (song != null) return library.similar(song, count).map((x) => x.song);
    final own = id.startsWith('al-') ? _album(id).songs : _artist(id).songs;
    final lists = [
      for (final s in _mostPlayed(own).take(5))
        library.similar(s, count + own.length),
    ];
    final out = <SubSong>{};
    for (var i = 0; out.length < count; i++) {
      final row = [
        for (final l in lists)
          if (i < l.length) l[i].song,
      ];
      if (row.isEmpty) break;
      out.addAll(row.where((s) => !own.contains(s)));
    }
    return out.take(count);
  }

  /// `submission=false` only says that a song began.
  void _heard(_Query q) {
    final ids = q.all('id'), times = q.all('time');
    if (ids.isEmpty) throw const SubsonicError.missing('id');
    if (q['submission'] == 'false') return;
    final now = Catalogue.now();
    for (final (i, id) in ids.indexed) {
      final s = library.songs[id];
      if (s == null) continue;
      final ms = i < times.length ? int.tryParse(times[i]) : null;
      // A clock that is off must not put a play in the future.
      final at = ms == null || ms <= 0 ? now : min(ms / 1000, now);
      catalogue().recordPlay(
        s.id,
        at: at,
        event: 'completed',
        source: 'you',
        device: 'mac',
      );
    }
    onHeard?.call();
  }

  // ── how things are told ──

  static String _iso(double at) => DateTime.fromMillisecondsSinceEpoch(
    _ms(at),
    isUtc: true,
  ).toIso8601String();

  static int _ms(double at) => (at * 1000).round();

  static List<Map<String, Object?>> _names(Iterable<SubArtist> all) => [
    for (final a in all) {'id': 'ar-${a.uid}', 'name': a.name},
  ];

  static List<Map<String, Object?>>? _genreList(String genre) => genre.isEmpty
      ? null
      : [
          for (final g in SubsonicLibrary.genresOf(genre)) {'name': g},
        ];

  Map<String, Object?> _artistJson(SubArtist a) => {
    'id': 'ar-${a.uid}',
    'name': a.name,
    'coverArt':
        ?a.picture ??
        _byYear(a.albums).reversed.map((x) => x.cover).nonNulls.firstOrNull,
    'albumCount': a.albums.length,
    'sortName': a.sort,
  };

  Map<String, Object?> _albumJson(SubAlbum a) => {
    'id': 'al-${a.uid}',
    'name': a.title,
    'artist': a.artist.name,
    'artistId': 'ar-${a.artist.uid}',
    'displayArtist': a.artist.name,
    'artists': _names([a.artist]),
    'coverArt': ?a.cover,
    'songCount': a.songs.length,
    'duration': a.seconds,
    'playCount': a.plays,
    if (a.played > 0) 'played': _iso(a.played),
    'created': _iso(a.added),
    'year': ?a.year,
    if (a.genre.isNotEmpty) 'genre': a.genre,
    'genres': ?_genreList(a.genre),
  };

  /// An album as a folder, for apps from before albums had calls of their own.
  Map<String, Object?> _albumDir(SubAlbum a) => {
    'id': 'al-${a.uid}',
    'parent': 'ar-${a.artist.uid}',
    'isDir': true,
    'title': a.title,
    'album': a.title,
    'artist': a.artist.name,
    'coverArt': ?a.cover,
    'year': ?a.year,
    if (a.genre.isNotEmpty) 'genre': a.genre,
    'created': _iso(a.added),
    'playCount': a.plays,
  };

  Map<String, Object?> _directory(String id) {
    if (id.startsWith('al-')) {
      final a = _album(id);
      return {
        'id': id,
        'parent': 'ar-${a.artist.uid}',
        'name': a.title,
        'child': [for (final s in a.songs) _songJson(s)],
      };
    }
    final a = _artist(id);
    return {
      'id': id,
      'name': a.name,
      'child': [for (final x in _byYear(a.albums)) _albumDir(x)],
    };
  }

  Map<String, Object?> _songs(Iterable<SubSong> all) => {
    'song': [for (final s in all) _songJson(s)],
  };

  List<Map<String, Object?>> _matches(
    List<({SubSong song, double alike})> all,
  ) => [
    for (final x in all)
      {
        'entry': _songJson(x.song),
        'similarity': (x.alike * 1e4).roundToDouble() / 1e4,
      },
  ];

  Map<String, Object?> _songJson(SubSong s) {
    final f = s.file, path = '${f['path']}';
    final dot = path.lastIndexOf('.');
    int? n(String k) => (f[k] as num?)?.toInt();
    return {
      'id': s.uid,
      'parent': 'al-${s.album.uid}',
      'isDir': false,
      'title': s.title,
      'album': s.album.title,
      'albumId': 'al-${s.album.uid}',
      'artist': s.artist,
      'artistId': 'ar-${s.main.first.uid}',
      'displayArtist': s.artist,
      'artists': _names([...s.main, ...s.guests]),
      'albumArtists': _names([s.album.artist]),
      'displayAlbumArtist': s.album.artist.name,
      'coverArt': ?s.cover,
      'duration': s.seconds,
      'track': ?s.track,
      'discNumber': ?s.disc,
      'year': ?s.year,
      if (s.genre.isNotEmpty) 'genre': s.genre,
      'genres': ?_genreList(s.genre),
      'bpm': ?s.bpm,
      'size': ?n('size'),
      'suffix': dot < 0 ? '' : path.substring(dot + 1).toLowerCase(),
      'contentType': MacPlayback.typeOf(path),
      'bitRate': ?n('bitrate'),
      'bitDepth': ?n('bit_depth'),
      'samplingRate': ?n('sample_rate'),
      'channelCount': ?n('channels'),
      // A name to file it under; where it really is stays here.
      'path': [
        s.album.artist.name,
        s.album.title,
        path.split('/').last,
      ].map((x) => x.replaceAll('/', '_')).join('/'),
      'isVideo': false,
      'type': 'music',
      'mediaType': 'song',
      'playCount': s.plays,
      if (s.played > 0) 'played': _iso(s.played),
      'created': _iso(s.added),
    };
  }

  Map<String, Object?> _playlistJson(SubPlaylist p) => {
    'id': 'pl-${p.uid}',
    'name': p.name,
    'owner': MusicApps.user,
    'public': false,
    'readonly': true,
    'songCount': p.songs.length,
    'duration': p.songs.fold<int>(0, (n, s) => n + s.seconds),
    'created': _iso(p.created),
    'changed': _iso(p.created),
    'coverArt': ?p.songs.map((s) => s.cover).nonNulls.firstOrNull,
  };

  List<Map<String, Object?>> _lyrics(SubSong s) {
    final l = storedLyrics(catalogue().db, s.id);
    if (l == null || l.text.trim().isEmpty) return const [];
    return [
      {
        'displayArtist': s.artist,
        'displayTitle': s.title,
        'lang': 'xxx', // not known
        'synced': l.synced,
        'line': l.synced
            ? [
                for (final x in l.lines) {'start': x.ms, 'value': x.text},
              ]
            : [
                for (final x in const LineSplitter().convert(l.text))
                  {'value': x},
              ],
      },
    ];
  }

  // ── covers ──

  final _making = <String, Future<File?>>{};
  Future<void> _lastCover = Future.value();

  /// The id is a picture's hash as we give it out; an app may as well ask
  /// with what the picture is of.
  String? _coverOf(String id) {
    final bare = id.length > 3 ? id.substring(3) : '';
    return switch (id) {
      _ when id.startsWith('al-') => library.albums[bare]?.cover,
      _ when id.startsWith('ar-') => switch (library.artists[bare]) {
        null => null,
        final a => _artistJson(a)['coverArt'] as String?,
      },
      _ when id.startsWith('pl-') => switch (library.playlists[bare]) {
        null => null,
        final p => _playlistJson(p)['coverArt'] as String?,
      },
      _ => library.songs[id]?.cover ?? id,
    };
  }

  Future<void> _cover(HttpRequest req, _Query q) async {
    final hash = _coverOf(q.need('id'));
    final small = hash == null ? null : artThumb(catalogue().db, hash);
    if (small == null) throw const SubsonicError.gone();
    final size = q.number('size', 1200);
    // The library keeps small ones; a full screen gets one from the file.
    final large = size <= 320
        ? null
        : await _larger(
            hash!,
          ).timeout(const Duration(seconds: 6), onTimeout: () => null);
    final res = req.response
      ..headers.set('content-type', 'image/jpeg')
      ..headers.set(
        'cache-control',
        // One that couldn't be had larger in time is asked for again.
        large == null && size > 320 ? 'no-store' : 'private, max-age=604800',
      );
    final bytes = large == null ? small : await large.readAsBytes();
    res.contentLength = bytes.length;
    if (req.method != 'HEAD') res.add(bytes);
    await res.close();
  }

  Future<File?> _larger(String hash) {
    final out = File('${coverDir.path}/$hash.jpg');
    if (out.existsSync()) return Future.value(out);
    final ff = ffmpeg?.call();
    if (ff == null) return Future.value(null);
    return _making[hash] ??= () async {
      // One at a time: a page of covers must not starve what plays.
      final before = _lastCover, done = Completer<void>();
      _lastCover = done.future;
      try {
        await before;
        final song = library.fileWith(hash);
        final c = song == null ? null : _fileOf(song);
        if (c == null) return null;
        coverDir.createSync(recursive: true);
        final part = '${out.path}.part';
        if (!await ff.coverJpeg(c.path, part, max: 1200)) return null;
        return File(part).renameSync(out.path);
      } catch (_) {
        return null;
      } finally {
        done.complete();
        // ignore: unawaited_futures
        _making.remove(hash);
      }
    }();
  }

  File? _fileOf(SubSong s) {
    final r = catalogue().db.select(
      'SELECT root FROM locations WHERE uid = ?',
      [s.file['loc']],
    );
    final root = r.isEmpty ? null : r.first['root'] as String?;
    final at = root == null ? null : safePathAt(root, '${s.file['path']}');
    return at == null || !File(at).existsSync() ? null : File(at);
  }

  // ── the answer ──

  Future<void> _answer(
    HttpRequest req,
    _Query q,
    Map<String, Object?> body, {
    bool ok = true,
    int status = 200,
  }) async {
    final all = {
      'status': ok ? 'ok' : 'failed',
      'version': _api,
      'type': 'Mai An',
      'serverVersion': version,
      'openSubsonic': true,
      ...body,
    };
    final json = q['f'] == 'json';
    List<int> bytes = utf8.encode(
      json ? jsonEncode({'subsonic-response': all}) : subsonicXml(all),
    );
    final res = req.response
      ..statusCode = status
      ..headers.set(
        'content-type',
        '${json ? 'application/json' : 'text/xml'}; charset=utf-8',
      )
      ..headers.set('cache-control', 'no-store');
    if (bytes.length > 1400 &&
        (req.headers.value('accept-encoding') ?? '').contains('gzip')) {
      bytes = gzip.encode(bytes);
      res.headers.set('content-encoding', 'gzip');
    }
    res.contentLength = bytes.length;
    if (req.method != 'HEAD') res.add(bytes);
    await res.close();
  }
}

/// The same answer as XML: what is a value becomes an attribute, what is a
/// list or has parts an element, and `value` the text inside.
String subsonicXml(Map<String, Object?> answer) {
  final out = StringBuffer('<?xml version="1.0" encoding="UTF-8"?>\n');
  _element(out, 'subsonic-response', {
    'xmlns': 'http://subsonic.org/restapi',
    ...answer,
  });
  return out.toString();
}

void _element(StringBuffer out, String name, Object? v) {
  if (v is List) {
    for (final x in v) {
      _element(out, name, x);
    }
    return;
  }
  out.write('<$name');
  if (v is Map<String, Object?>) {
    for (final e in v.entries) {
      if (e.value is Map || e.value is List || e.key == 'value') continue;
      if (e.value != null) out.write(' ${e.key}="${_escape('${e.value}')}"');
    }
    out.write('>');
    for (final e in v.entries) {
      if (e.key == 'value') {
        out.write(_escape('${e.value ?? ''}'));
      } else if (e.value is Map || e.value is List) {
        _element(out, e.key, e.value);
      }
    }
  } else {
    out.write('>${_escape('${v ?? ''}')}');
  }
  out.write('</$name>');
}

/// XML has no way to write most control characters, so they go.
String _escape(String s) => s
    .replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\uFFFE\uFFFF]'), '')
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll('\n', '&#10;')
    .replaceAll('\r', '&#13;');

/// A call's parameters, from the address and a form together.
class _Query {
  const _Query(this._all);
  final Map<String, List<String>> _all;

  _Query and(Map<String, List<String>> more) => _Query({
    for (final k in {..._all.keys, ...more.keys}) k: [...?_all[k], ...?more[k]],
  });

  String? operator [](String k) {
    final v = _all[k]?.firstOrNull;
    return v == null || v.isEmpty ? null : v;
  }

  List<String> all(String k) => _all[k] ?? const [];

  String need(String k) => this[k] ?? (throw SubsonicError.missing(k));

  int number(String k, int or, {int max = 1 << 30}) =>
      (int.tryParse(this[k] ?? '') ?? or).clamp(0, max);
}
