import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Covers to choose from by hand, in the tag editor: MusicBrainz releases
/// with a front cover in the Cover Art Archive. What songs lack is found by
/// itself elsewhere (facts.dart); this is only for someone who wants another
/// cover than that.
class CoverSearch {
  CoverSearch({
    required String version,
    this.base = 'https://musicbrainz.org/ws/2',
    this.gap = const Duration(milliseconds: 1100),
  }) : _ua = 'MaiAnCompanion/$version';

  final String base;

  /// MusicBrainz asks for at most one request a second.
  final Duration gap;
  final String _ua;
  final _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..idleTimeout = const Duration(seconds: 5);
  var _mbQueue = Future<void>.value();
  DateTime _mbLast = DateTime.fromMillisecondsSinceEpoch(0);

  Future<Object?> _get(Uri u) async {
    final req = await _http.getUrl(u);
    req.headers
      ..set('user-agent', _ua)
      ..set('accept', 'application/json');
    final resp = await req.close().timeout(const Duration(seconds: 20));
    final text = await utf8.decodeStream(resp);
    if (resp.statusCode == 404) return null;
    if (resp.statusCode == 503 || resp.statusCode == 429) {
      throw const CoverSearchError(
        'busy right now: try again in a moment',
        busy: true,
      );
    }
    if (resp.statusCode != 200) {
      throw CoverSearchError('answered ${resp.statusCode}');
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
        '$base/$path',
      ).replace(queryParameters: {...q, 'fmt': 'json'});
      try {
        Object? r;
        try {
          r = await _get(u);
        } on CoverSearchError catch (e) {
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

  /// Searches MusicBrainz releases with Cover Art Archive front covers for
  /// [album] (and optional [artist]).
  Future<List<Map<String, Object?>>> options({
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
  Future<({String type, List<int> bytes})?> image(String url) async {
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

class CoverSearchError implements Exception {
  const CoverSearchError(this.message, {this.busy = false});
  final String message;
  final bool busy;
  @override
  String toString() => message;
}
