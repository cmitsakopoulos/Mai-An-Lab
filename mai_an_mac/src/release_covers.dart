import 'dart:io';
import 'dart:typed_data';

/// New-release covers the Companion fetches itself (public Deezer CDN and
/// Cover Art Archive; no login, no VPN). What remains of 5.2 F11's own
/// online search after Qobuz and Deezer downloads were removed in 5.3.

/// The largest cover kept, in bytes.
const maxReleaseCoverBytes = 2500000;

/// A release cover from an allowed host, or null.
Future<({String type, List<int> bytes})?> fetchReleaseCover(
  String url, {
  Future<({List<int> bytes, String type})?> Function(
        Uri url, {
        required int maxBytes,
        required bool Function(Uri) allow,
      })
      fetch =
      fetchLimited,
}) async {
  final u = Uri.tryParse(url);
  if (u == null || !isReleaseCoverHost(u)) return null;
  final got = await fetch(
    u,
    maxBytes: maxReleaseCoverBytes + 1,
    allow: isReleaseCoverHost,
  );
  if (got == null ||
      got.bytes.isEmpty ||
      got.bytes.length > maxReleaseCoverBytes ||
      !got.type.startsWith('image/')) {
    return null;
  }
  return (type: got.type, bytes: got.bytes);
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
