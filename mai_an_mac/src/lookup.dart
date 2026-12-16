import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:mai_an_core/catalogue.dart';

/// Look things up (4.1, step 3.3): a song's facts from MusicBrainz, fetched
/// by `maian` when the listener asks on the song page, so it works without
/// the phone. (Lyrics moved to their own table in 5.1: lyrics_service.dart.) What comes back is a list of
/// facts beside the song's own values; the listener picks which to use. A
/// song this Mac holds takes them as an edit (undoable, author
/// `musicbrainz` / `lrclib`); a song the phone holds gets them as
/// suggestions in To review, as the plan asks ("pulls facts back in as
/// proposals").
///
/// Discogs has no lookup here: its API needs a personal token. The page
/// links out to it (and to MusicBrainz and a lyrics search) instead.
class Lookups {
  Lookups(
    this.cat, {
    required String version,
    this.mbBase = 'https://musicbrainz.org/ws/2',
    this.lrcBase = 'https://lrclib.net/api',
    this.gap = const Duration(milliseconds: 1100),
  }) : _ua = 'MaiAnCompanion/$version';

  final Catalogue cat;
  final String mbBase;
  final String lrcBase;

  /// MusicBrainz asks for at most one request a second.
  final Duration gap;
  final String _ua;
  final _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..idleTimeout = const Duration(seconds: 5);
  var _mbQueue = Future<void>.value();
  DateTime _mbLast = DateTime.fromMillisecondsSinceEpoch(0);

  static const sources = {'musicbrainz': 'MusicBrainz', 'lrclib': 'LRCLIB'};

  Map<String, Object?> _song(int id) {
    final s = cat.song(id);
    if (s == null) throw ArgumentError.value(id, 'id', 'no such song');
    return s;
  }

  Future<Object?> _get(Uri u) async {
    final req = await _http.getUrl(u);
    req.headers
      ..set('user-agent', _ua)
      ..set('accept', 'application/json');
    final resp = await req.close().timeout(const Duration(seconds: 20));
    final text = await utf8.decodeStream(resp);
    if (resp.statusCode == 404) return null;
    if (resp.statusCode == 503 || resp.statusCode == 429) {
      throw const LookupError(
        'busy right now: try again in a moment',
        busy: true,
      );
    }
    if (resp.statusCode != 200) {
      throw LookupError('answered ${resp.statusCode}');
    }
    return jsonDecode(text);
  }

  /// One MusicBrainz request at a time, [gap] apart.
  Future<Object?> _mb(String path, Map<String, String> q) {
    final done = Completer<Object?>();
    _mbQueue = _mbQueue.then((_) async {
      final wait = gap - DateTime.now().difference(_mbLast);
      if (wait > Duration.zero) await Future<void>.delayed(wait);
      final u = Uri.parse(
        '$mbBase/$path',
      ).replace(queryParameters: {...q, 'fmt': 'json'});
      try {
        Object? r;
        try {
          r = await _get(u);
        } on LookupError catch (e) {
          // Its rate limit: once more, a little later.
          if (!e.busy) rethrow;
          await Future<void>.delayed(gap * 2);
          r = await _get(u);
        }
        done.complete(r);
      } catch (e, st) {
        done.completeError(e, st);
      } finally {
        _mbLast = DateTime.now();
      }
    });
    return done.future;
  }

  /// The song's length in seconds, or null when it isn't known (0 is
  /// what a file that couldn't be read says).
  static double? _length(Map<String, Object?> s) {
    final d = (s['duration'] as num?)?.toDouble();
    return d == null || d <= 0 ? null : d;
  }

  static String _lucene(String s) => s.replaceAllMapped(
    RegExp(r'[+\-&|!(){}\[\]^"~*?:\\/]'),
    (m) => '\\${m[0]}',
  );

  static String _credit(Object? ac) {
    if (ac is! List) return '';
    return ac
        .map(
          (c) => c is Map ? '${c['name'] ?? ''}${c['joinphrase'] ?? ''}' : '',
        )
        .join();
  }

  static bool _close(String? a, String? b) {
    final x = Catalogue.fold(a), y = Catalogue.fold(b);
    if (x.isEmpty || y.isEmpty) return false;
    return x == y || x.contains(y) || y.contains(x);
  }

  /// Finds [id] on MusicBrainz: by its recording id when it has one,
  /// else by title and artist (with album and length to choose). Returns
  /// `{match: {id, title, artist, year, url, score}, others: [...],
  /// facts: [{field, value, current, pick}]}`, or `{match: null, why}`.
  Future<Map<String, Object?>> musicbrainz(int id) async {
    final s = _song(id);
    final title = (s['title'] as String?)?.trim() ?? '';
    final artist = (s['artist'] as String?)?.trim() ?? '';
    final dur = _length(s);
    String? rid = s['mb_recording'] as String?;
    var others = <Map<String, Object?>>[];
    int? score;
    if (rid == null || rid.isEmpty) {
      if (title.isEmpty) {
        return {'match': null, 'why': 'The song has no title to look for.'};
      }
      final album = (s['album'] as String?)?.trim() ?? '';
      // A live take only when the song says it's one: searches by name
      // are full of them.
      final wantLive = RegExp(
        r'\blive\b',
      ).hasMatch(Catalogue.fold('$title $album'));
      List<Map<String, Object?>> fitsOf(Object? r) {
        final recs = r is Map
            ? (r['recordings'] as List? ?? const [])
            : const [];
        final out = <Map<String, Object?>>[];
        for (final x in recs.whereType<Map>()) {
          final sc = (x['score'] as num?)?.toInt() ?? 0;
          if (sc < 70) continue;
          if (!_close(x['title'] as String?, title)) continue;
          if (artist.isNotEmpty &&
              !_close(_credit(x['artist-credit']), artist)) {
            continue;
          }
          final len = (x['length'] as num?)?.toDouble();
          final off = len == null || dur == null
              ? null
              : (len / 1000 - dur).abs();
          if (off != null && off > 10) continue;
          final live = RegExp(
            r'\blive\b',
          ).hasMatch(Catalogue.fold('${x['disambiguation'] ?? ''}'));
          out.add({
            ...x.cast<String, Object?>(),
            '_off': off ?? 5.0,
            '_live': live != wantLive,
          });
        }
        return out;
      }

      String query({bool withAlbum = false}) => [
        'recording:"${_lucene(title)}"',
        if (artist.isNotEmpty) 'artist:"${_lucene(artist)}"',
        if (withAlbum) 'release:"${_lucene(album)}"',
      ].join(' AND ');
      var fits = <Map<String, Object?>>[];
      if (album.isNotEmpty) {
        fits = fitsOf(
          await _mb('recording', {
            'query': query(withAlbum: true),
            'limit': '25',
          }),
        );
      }
      if (fits.isEmpty) {
        fits = fitsOf(
          await _mb('recording', {'query': query(), 'limit': '25'}),
        );
      }
      if (fits.isEmpty) {
        return {
          'match': null,
          'why':
              'MusicBrainz has nothing that fits “$title”'
              '${artist.isEmpty ? '' : ' by $artist'}.',
        };
      }
      // Surest first, then the take the song is (studio or live), the
      // closest length, the earliest out.
      fits.sort((a, b) {
        var c = (b['score'] as num).compareTo(a['score'] as num);
        if (c != 0) return c;
        c = (a['_live'] == true ? 1 : 0) - (b['_live'] == true ? 1 : 0);
        if (c != 0) return c;
        c = (a['_off'] as num).compareTo(b['_off'] as num);
        if (c != 0) return c;
        return '${a['first-release-date'] ?? '9999'}'.compareTo(
          '${b['first-release-date'] ?? '9999'}',
        );
      });
      rid = fits.first['id'] as String;
      score = (fits.first['score'] as num).toInt();
      others = [for (final x in fits.skip(1).take(3)) _brief(x)];
    }
    final rec = await _mb('recording/$rid', {
      'inc': 'artist-credits+isrcs+genres+releases+release-groups+media',
    });
    if (rec is! Map) {
      return {
        'match': null,
        'why': 'MusicBrainz doesn\'t know recording $rid.',
      };
    }
    final m = rec.cast<String, Object?>();
    return {
      'match': {..._brief(m), if (score != null) 'score': score},
      'others': others,
      'facts': _facts(s, m),
    };
  }

  static Map<String, Object?> _brief(Map x) {
    final d = x['first-release-date'] as String?;
    return {
      'id': x['id'],
      'title': x['title'],
      'artist': _credit(x['artist-credit']),
      if (d != null && d.length >= 4) 'year': d.substring(0, 4),
      if (x['length'] is num) 'length': (x['length'] as num) / 1000,
      'url': 'https://musicbrainz.org/recording/${x['id']}',
    };
  }

  /// The facts a recording offers, beside the song's values. Picked by
  /// default: gaps it fills and its ids; a different value already there
  /// is shown but left for the listener to choose.
  static List<Map<String, Object?>> _facts(
    Map<String, Object?> s,
    Map<String, Object?> m,
  ) {
    final out = <Map<String, Object?>>[];
    void fact(String field, Object? value, {bool fill = true}) {
      if (value == null || '$value'.trim().isEmpty) return;
      final cur = s[field];
      final empty = cur == null || '$cur'.trim().isEmpty;
      if (!empty && '$cur' == '$value') return;
      // A spelling of the same name isn't worth a change.
      if (!empty &&
          value is String &&
          cur is String &&
          const {'title', 'artist', 'album'}.contains(field) &&
          Catalogue.fold(cur) == Catalogue.fold(value)) {
        return;
      }
      out.add({
        'field': field,
        'value': value,
        'current': cur,
        'pick': empty && fill,
      });
    }

    fact('mb_recording', m['id']);
    fact('title', m['title']);
    fact('artist', _credit(m['artist-credit']));
    final isrcs = (m['isrcs'] as List?)?.whereType<String>().toList() ?? [];
    if (isrcs.isNotEmpty && !isrcs.contains(s['isrc'])) {
      fact('isrc', isrcs.first);
    }
    final d = m['first-release-date'] as String?;
    if (d != null && d.length >= 4) fact('year', d.substring(0, 4));
    final genres = [...(m['genres'] as List? ?? const []).whereType<Map>()]
      ..sort(
        (a, b) =>
            ((b['count'] as num?) ?? 0).compareTo((a['count'] as num?) ?? 0),
      );
    if (genres.isNotEmpty) fact('genre', _titleCase('${genres.first['name']}'));

    // The release: the song's album when it's there, else the earliest
    // official album it's on.
    final rels = (m['releases'] as List? ?? const []).whereType<Map>().toList();
    final album = s['album'] as String?;
    Map? rel;
    if (album != null && album.trim().isNotEmpty) {
      rel = rels.where((r) => _close(r['title'] as String?, album)).firstOrNull;
    } else {
      bool isAlbum(Map r) {
        final g = r['release-group'];
        return g is Map &&
            g['primary-type'] == 'Album' &&
            ((g['secondary-types'] as List?) ?? const []).isEmpty;
      }

      final ok =
          rels.where((r) => r['status'] == 'Official' && isAlbum(r)).toList()
            ..sort(
              (a, b) => ('${a['date'] ?? '9999'}').compareTo(
                '${b['date'] ?? '9999'}',
              ),
            );
      rel = ok.firstOrNull;
    }
    if (rel != null) {
      fact('album', rel['title']);
      final media = (rel['media'] as List? ?? const []).whereType<Map>();
      for (final md in media) {
        final ts = (md['tracks'] ?? md['track']) as List?;
        final t = ts?.whereType<Map>().firstOrNull;
        if (t == null) continue;
        fact(
          'track_no',
          (t['position'] as num?)?.toInt() ?? int.tryParse('${t['number']}'),
        );
        if (media.length > 1 || (md['position'] as num? ?? 1) > 1) {
          fact('disc_no', (md['position'] as num?)?.toInt());
        }
        break;
      }
    }
    return out;
  }

  static String _titleCase(String g) => g
      .split(' ')
      .map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1))
      .join(' ');

  /// Uses the facts the listener picked, as one edit of the song (it reaches
  /// the other devices by sync). `{applied: rev}`.
  Map<String, Object?> use(
    int id,
    Map<String, Object?> changes,
    String source,
  ) {
    if (!sources.containsKey(source)) {
      throw ArgumentError.value(source, 'source', 'not a lookup');
    }
    if (changes.isEmpty) throw ArgumentError('Nothing was picked.');
    _song(id);
    return {'applied': cat.editSong(id, changes, author: source)};
  }

  /// Searches MusicBrainz releases with Cover Art Archive front covers for
  /// [album] (and optional [artist]).
  Future<List<Map<String, Object?>>> coverOptions({
    required String album,
    String artist = '',
    int limit = 10,
  }) async {
    final a = album.trim(), ar = artist.trim();
    if (a.isEmpty) return const [];
    final q = [
      'release:"${_lucene(a)}"',
      if (ar.isNotEmpty) 'artist:"${_lucene(ar)}"',
    ].join(' AND ');
    final r = await _mb('release', {
      'query': q,
      'limit': '${(limit * 3).clamp(10, 40)}',
    });
    final list = r is Map ? (r['releases'] as List? ?? const []) : const [];
    final seenRg = <String>{};
    final out = <Map<String, Object?>>[];
    for (final x in list.whereType<Map>()) {
      final id = '${x['id'] ?? ''}';
      if (id.isEmpty) continue;
      final caa = x['cover-art-archive'];
      if (caa is Map && caa['front'] == false) continue;
      final rg = x['release-group'];
      final rgId = rg is Map ? '${rg['id'] ?? id}' : id;
      if (!seenRg.add(rgId)) continue;
      final d = '${x['date'] ?? ''}';
      final pType = rg is Map ? '${rg['primary-type'] ?? ''}' : '';
      out.add({
        'source': 'musicbrainz',
        'id': id,
        'title': '${x['title'] ?? a}',
        'artist': _credit(x['artist-credit']),
        if (d.length >= 4) 'year': d.substring(0, 4),
        if (pType.isNotEmpty) 'type': pType,
        'thumb': 'https://coverartarchive.org/release/$id/front-250',
        'full': 'https://coverartarchive.org/release/$id/front',
      });
      if (out.length >= limit) break;
    }
    return out;
  }

  /// Fetches a public Cover Art Archive image URL over HTTPS (up to 8 MB).
  Future<({String type, List<int> bytes})?> fetchCoverImage(String url) async {
    final u = Uri.tryParse(url);
    if (u == null ||
        u.scheme != 'https' ||
        (u.host != 'coverartarchive.org' && !u.host.endsWith('.archive.org'))) {
      return null;
    }
    try {
      final req = await _http.getUrl(u);
      req.headers.set('user-agent', _ua);
      final resp = await req.close().timeout(const Duration(seconds: 20));
      if (resp.statusCode != 200) {
        await resp.drain<void>();
        return null;
      }
      final ct = resp.headers.contentType?.mimeType ?? '';
      if (!ct.startsWith('image/')) {
        await resp.drain<void>();
        return null;
      }
      final buf = BytesBuilder(copy: false);
      await for (final chunk in resp) {
        buf.add(chunk);
        if (buf.length > 8 << 20) return null;
      }
      return (type: ct, bytes: buf.takeBytes());
    } catch (_) {
      return null;
    }
  }

  void close() => _http.close(force: true);
}

class LookupError implements Exception {
  const LookupError(this.message, {this.busy = false});
  final String message;
  final bool busy;
  @override
  String toString() => message;
}
