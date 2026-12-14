import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:mai_an_core/soulseek.dart' show RankedSearches, refineFromWire;
import 'package:mai_an_core/sources.dart';

import 'rpc.dart';

/// The Companion searching Qobuz and Deezer itself (5.2 F11, D20, D26):
/// the phone's `search.online`, `search.album_tracks`,
/// `search.artist_albums`, `search.preview_audio`, `search.image`,
/// `search.vpn` and `search.rows`, answered here with the household's
/// logins and only while this computer's VPN check passes. The page sends
/// them with `device: 'this'`; the phone stays optional.
class MacOnlineSearchRpc {
  MacOnlineSearchRpc({
    required this.login,
    required this.blocked,
    required this.vpnUp,
    required this.emit,
    this.defaultTier,
    StreamripSearcher? searcher,
    this.fetch = fetchLimited,
    this.deezerPreview = fetchDeezerPreview,
  }) {
    this.searcher = searcher ?? StreamripSearcher(readConfig: _config);
  }

  /// The household's login for `qobuz` or `deezer`, or null.
  final Map<String, Object?>? Function(String source) login;

  /// Why this computer can't search the services (its role), or null.
  final String? Function() blocked;

  /// Whether this computer's VPN covers it right now.
  final Future<bool> Function() vpnUp;

  /// Sends one streamed `event {sub, data}` to the page.
  final void Function(String sub, Object? data) emit;
  final String Function()? defaultTier;
  late final StreamripSearcher searcher;
  final Future<({List<int> bytes, String type})?> Function(
    Uri url, {
    required int maxBytes,
    required bool Function(Uri) allow,
  })
  fetch;
  final Future<String?> Function(String trackId) deezerPreview;

  static const methods = {
    'search.online',
    'search.album_tracks',
    'search.artist_albums',
    'search.preview_audio',
    'search.image',
    'search.vpn',
    'search.rows',
  };

  static const vpnMessage =
      'Turn on the VPN on this computer to search Qobuz or Deezer.';
  static const maxPreviewBytes = 1500000;
  static const maxCoverBytes = 2500000;
  static const _validMediaTypes = {'track', 'album', 'artist', 'playlist'};

  final ranked = RankedSearches();
  final _cancelled = <String>{};
  final _running = <String>{};

  /// Which services have a login here (for the page's state).
  Map<String, Object?> state() => {
    'available': blocked() == null,
    'unavailable': blocked(),
    for (final s in const ['qobuz', 'deezer']) s: login(s) != null,
  };

  bool owns(String id) => ranked.has(id) || _running.contains(id);

  bool cancel(String id) {
    if (!_running.contains(id)) return false;
    _cancelled.add(id);
    return true;
  }

  Future<SourceConfig> _config() async => SourceConfig.fromTomlMap({
    for (final s in const ['qobuz', 'deezer']) s: ?login(s),
  });

  DateTime _vpnAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _vpnWas = false;

  /// [vpnUp], remembered for a few seconds so a page of covers checks once.
  Future<bool> _vpn({bool fresh = false}) async {
    if (!fresh && DateTime.now().difference(_vpnAt) < _vpnFor) return _vpnWas;
    _vpnWas = await vpnUp();
    _vpnAt = DateTime.now();
    return _vpnWas;
  }

  static const _vpnFor = Duration(seconds: 8);

  Future<void> _requireVpn() async {
    if (!await _vpn()) throw const _Fail('denied', vpnMessage);
  }

  Future<RpcResult> call(
    String method,
    Map<String, Object?> params, {
    String? id,
  }) async {
    try {
      return RpcResult.ok(await _dispatch(method, params, id));
    } on _Fail catch (e) {
      return RpcResult.err(e.code, e.message);
    } catch (e) {
      return RpcResult.err('unavailable', '$e');
    }
  }

  Future<Object?> _dispatch(
    String method,
    Map<String, Object?> p,
    String? id,
  ) async {
    if (method == 'search.rows') return _rows(p);
    if (method == 'search.vpn') {
      final up = await _vpn(fresh: true);
      return {'known': true, 'vpnUp': up};
    }
    final why = blocked();
    if (why != null) throw _Fail('unavailable', why);
    switch (method) {
      case 'search.online':
        return _search(p, id ?? 'online-${DateTime.now().microsecondsSinceEpoch}');
      case 'search.album_tracks':
        final albumId = '${p['albumId'] ?? ''}'.trim();
        if (albumId.isEmpty) throw const _Fail('bad_args', 'Missing albumId');
        final source = _source(p);
        await _requireVpn();
        final items = await searcher.getAlbumTracks(albumId, source: source);
        return {'source': source, 'albumId': albumId, 'items': items};
      case 'search.artist_albums':
        final artistId = '${p['artistId'] ?? ''}'.trim();
        if (artistId.isEmpty) throw const _Fail('bad_args', 'Missing artistId');
        final source = _source(p);
        await _requireVpn();
        final items = await searcher.getArtistAlbums(
          artistId,
          source: source,
          limit: _int(p['limit'], 30, 1, 100),
          offset: _int(p['offset'], 0, 0, 5000),
        );
        return {'source': source, 'artistId': artistId, 'items': items};
      case 'search.preview_audio':
        return _preview(p);
      case 'search.image':
        return _image(p);
    }
    throw _Fail('not_found', 'Unknown method $method');
  }

  String _source(Map<String, Object?> p) {
    final source = '${p['source'] ?? 'qobuz'}'.trim().toLowerCase();
    if (!kSupportedSources.contains(source)) {
      throw _Fail('bad_args', 'Unsupported source "$source"');
    }
    if (login(source) == null) {
      throw _Fail(
        'unavailable',
        'Add the ${source == 'qobuz' ? 'Qobuz' : 'Deezer'} login in Settings '
            '(on any phone or computer) to search it here.',
      );
    }
    return source;
  }

  static int _int(Object? v, int fallback, int min, int max) =>
      ((v as num?)?.toInt() ?? fallback).clamp(min, max);

  Future<Map<String, Object?>> _search(Map<String, Object?> p, String id) async {
    final query = '${p['query'] ?? ''}'.trim();
    if (query.isEmpty) throw const _Fail('bad_args', 'Missing search query');
    final source = _source(p);
    final raw = p['mediaTypes'];
    final mediaTypes = raw is List && raw.isNotEmpty
        ? [
            for (final t in raw)
              if (t is String && _validMediaTypes.contains(t)) t,
          ]
        : const ['track', 'album', 'artist'];
    if (mediaTypes.isEmpty) throw const _Fail('bad_args', 'Invalid mediaTypes');
    final limit = _int(p['limit'], 40, 1, 100);
    final offset = _int(p['offset'], 0, 0, 5000);
    await _requireVpn();
    _running.add(id);
    try {
      bool stopped() => _cancelled.contains(id);
      final res = await searcher.search(
        query,
        source: source,
        mediaTypes: mediaTypes,
        limit: limit,
        offset: offset,
        progressCallback: (stage, detail) {
          if (!stopped()) {
            emit(id, {'kind': 'progress', 'stage': stage, 'detail': detail});
          }
        },
      );
      if (stopped()) throw const _Fail('cancelled', 'Search cancelled');
      if (res.error != null && res.items.isEmpty) {
        throw _Fail('unavailable', res.error!);
      }
      const chunk = 25;
      for (var i = 0; i < res.items.length; i += chunk) {
        if (stopped()) break;
        final end = (i + chunk).clamp(0, res.items.length);
        emit(id, {'kind': 'items', 'items': res.items.sublist(i, end)});
      }
      final appendTo = p['appendTo'];
      if (appendTo is String && ranked.has(appendTo)) {
        final added = ranked.appendOnline(appendTo, res.items);
        return {
          'source': source,
          'query': query,
          'items': res.items,
          'error': res.error,
          'searchId': appendTo,
          'added': added,
        };
      }
      ranked.putOnline(id, source, res.items);
      return {
        'source': source,
        'query': query,
        'items': res.items,
        'error': res.error,
        'searchId': id,
        'added': res.items.length,
      };
    } finally {
      _running.remove(id);
      _cancelled.remove(id);
    }
  }

  Map<String, Object?> _rows(Map<String, Object?> p) {
    final id = '${p['searchId'] ?? ''}';
    final source = '${p['source'] ?? ''}';
    final requested = p['tier'];
    final rows = ranked.rows(
      id,
      refineFromWire(p['refine'], source: source),
      view: '${p['view'] ?? 'all'}',
      tier: requested is String ? requested : defaultTier?.call() ?? '',
    );
    if (rows == null) {
      throw const _Fail(
        'not_found',
        'That search is no longer on this computer. Search again.',
      );
    }
    return rows;
  }

  Future<Map<String, Object?>> _preview(Map<String, Object?> p) async {
    final source = _source(p);
    final id = '${p['id'] ?? ''}'.trim();
    if (id.isEmpty) throw const _Fail('bad_args', 'Missing track id');
    await _requireVpn();
    String? url;
    try {
      url = source == 'qobuz'
          ? await searcher.getTrackStreamUrl(id, quality: 1, source: source)
          : await deezerPreview(id);
    } catch (e) {
      throw _Fail('unavailable', 'Preview unavailable: $e');
    }
    if (url == null || url.isEmpty) {
      throw const _Fail('not_found', 'No preview for this track');
    }
    final got = await fetch(
      Uri.parse(url),
      maxBytes: maxPreviewBytes,
      allow: (u) => u.scheme == 'https',
    );
    if (got == null || got.bytes.isEmpty) {
      throw const _Fail('unavailable', 'The preview could not be fetched');
    }
    return {
      'source': source,
      'id': id,
      'type': got.type,
      'data': base64Encode(got.bytes),
      'maxSeconds': 30,
    };
  }

  /// A cover as bytes. Deezer's CDN and Cover Art Archive need no VPN (as
  /// on the phone); Qobuz's needs it like any Qobuz request.
  Future<Map<String, Object?>> _image(Map<String, Object?> p) async {
    final u = Uri.tryParse('${p['url'] ?? ''}');
    if (u == null) throw const _Fail('denied', 'Not a cover image');
    final bool Function(Uri) allow;
    if (isReleaseCoverHost(u)) {
      allow = isReleaseCoverHost;
    } else if (isQobuzImageHost(u)) {
      await _requireVpn();
      allow = isQobuzImageHost;
    } else {
      throw const _Fail('denied', 'Not a cover image');
    }
    final got = await fetch(u, maxBytes: maxCoverBytes + 1, allow: allow);
    if (got == null || got.bytes.isEmpty || !got.type.startsWith('image/')) {
      throw const _Fail('not_found', 'No cover');
    }
    if (got.bytes.length > maxCoverBytes) {
      throw const _Fail('unavailable', 'Cover is too large');
    }
    return {'type': got.type, 'data': base64Encode(got.bytes)};
  }

  Future<void> close() => searcher.closeAll();
}

/// Hosts of new-release covers (Deezer's CDN, Cover Art Archive): no VPN.
bool isReleaseCoverHost(Uri u) {
  if (u.scheme != 'https') return false;
  final h = u.host.toLowerCase();
  bool under(String d) => h == d || h.endsWith('.$d');
  return under('dzcdn.net') ||
      under('coverartarchive.org') ||
      under('archive.org');
}

/// Qobuz's image CDN: only through the VPN.
bool isQobuzImageHost(Uri u) =>
    u.scheme == 'https' && u.host.toLowerCase() == 'static.qobuz.com';

/// GETs [url] (redirects only to hosts [allow] accepts, at most three) and
/// reads at most [maxBytes].
Future<({List<int> bytes, String type})?> fetchLimited(
  Uri url, {
  required int maxBytes,
  required bool Function(Uri) allow,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    var at = url;
    for (var hop = 0; hop < 4; hop++) {
      if (!allow(at)) return null;
      final req = await client.getUrl(at);
      req.followRedirects = false;
      final resp = await req.close().timeout(const Duration(seconds: 15));
      if (resp.isRedirect) {
        final loc = resp.headers.value(HttpHeaders.locationHeader);
        await resp.drain<void>().catchError((_) {});
        if (loc == null) return null;
        at = at.resolve(loc);
        continue;
      }
      if (resp.statusCode != 200 && resp.statusCode != 206) {
        await resp.drain<void>().catchError((_) {});
        return null;
      }
      final out = BytesBuilder(copy: false);
      await for (final chunk in resp.timeout(const Duration(seconds: 20))) {
        final room = maxBytes - out.length;
        out.add(chunk.length > room ? chunk.sublist(0, room) : chunk);
        if (out.length >= maxBytes) break;
      }
      return (
        bytes: out.takeBytes() as List<int>,
        type: resp.headers.contentType?.mimeType ?? 'application/octet-stream',
      );
    }
    return null;
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

/// `api.deezer.com/track/<id>` → its public `preview` URL.
Future<String?> fetchDeezerPreview(String trackId) async {
  if (!RegExp(r'^\d+$').hasMatch(trackId)) return null;
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final req = await client.getUrl(
      Uri.parse('https://api.deezer.com/track/$trackId'),
    );
    final resp = await req.close().timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) return null;
    final j = jsonDecode(await resp.transform(utf8.decoder).join());
    final p = j is Map ? j['preview'] : null;
    return p is String && p.startsWith('https://') ? p : null;
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

class _Fail implements Exception {
  const _Fail(this.code, this.message);
  final String code;
  final String message;
}
