import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'page.dart';
import 'room.dart';

/// The party's guest page and its small API, on the host's LAN port
/// (PLAN_FRIENDS F5). Everything sits under `/party/<token>`; a wrong or
/// old token gets the same plain "no party here" as no party at all.
///
///     GET  /party/<t>             the page
///     GET  /party/<t>/api/state?g=<guest>
///     GET  /party/<t>/api/search?g=<guest>&q=<words>
///     POST /party/<t>/api/hello   {g, name}
///     POST /party/<t>/api/add     {g, id}
///     POST /party/<t>/api/skip    {g}
class PartyWeb {
  PartyWeb(this.room, {int Function()? nowMs})
    : _now = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// The party on now, if any.
  final PartyRoom? Function() room;
  final int Function() _now;

  final _hits = <String, (int, int)>{};

  /// Whether [path] is the party's to answer.
  static bool claims(String path) =>
      path == '/party' || path.startsWith('/party/');

  Future<void> handle(HttpRequest req) async {
    final r = req.response;
    r.headers
      ..set('Cache-Control', 'no-store')
      ..set('Referrer-Policy', 'no-referrer')
      ..set('X-Content-Type-Options', 'nosniff')
      ..set('X-Frame-Options', 'DENY');
    try {
      if (!_allow(req)) {
        return await _send(req, 429, {'error': 'Too many requests'});
      }
      final parts = req.uri.pathSegments;
      final room = this.room();
      if (parts.length < 2 || room == null || !_same(parts[1], room.token)) {
        await _drain(req);
        return await _text(req, 404, 'There is no party here.');
      }
      if (room.ended) {
        await _drain(req);
        if (parts.length == 2) return await _page(req, 410);
        return await _send(req, 410, {'error': 'The party is over'});
      }
      final rest = parts.skip(2).join('/');
      final key = '${req.method} $rest';
      final q = req.uri.queryParameters;
      switch (key) {
        case 'GET ':
          return await _page(req, 200);
        case 'GET api/state':
          return await _send(req, 200, await room.state(q['g']));
        case 'GET api/search':
          return await _send(req, 200, await room.search(q['g'], q['q']));
        case 'POST api/hello':
          final b = await _body(req);
          return await _send(
            req,
            200,
            room.hello(b['g'] as String?, b['name']),
          );
        case 'POST api/add':
          final b = await _body(req);
          return await _send(
            req,
            200,
            await room.add(b['g'] as String?, b['id']),
          );
        case 'POST api/skip':
          final b = await _body(req);
          return await _send(req, 200, room.vote(b['g'] as String?));
      }
      await _drain(req);
      return await _text(req, 404, 'Not found.');
    } on PartyRefused catch (e) {
      return _send(req, e.status, {'error': e.message});
    } on FormatException {
      return _send(req, 400, {'error': 'That request wasn\'t understood'});
    } catch (_) {
      try {
        return await _send(req, 500, {'error': 'Something went wrong'});
      } catch (_) {}
    }
  }

  /// At most 150 requests in 10 seconds from one address.
  bool _allow(HttpRequest req) {
    final ip = req.connectionInfo?.remoteAddress.address ?? '?';
    final t = _now();
    if (_hits.length > 500) _hits.removeWhere((_, v) => t - v.$1 > 10000);
    final (start, n) = _hits[ip] ?? (t, 0);
    if (t - start > 10000) {
      _hits[ip] = (t, 1);
      return true;
    }
    _hits[ip] = (start, n + 1);
    return n < 150;
  }

  static bool _same(String a, String b) {
    if (a.length != b.length) return false;
    var d = 0;
    for (var i = 0; i < a.length; i++) {
      d |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return d == 0;
  }

  static Future<void> _drain(HttpRequest req) async {
    try {
      await req.drain<void>().timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  static Future<Map<String, Object?>> _body(HttpRequest req) async {
    final bytes = <int>[];
    await for (final c in req.timeout(const Duration(seconds: 10))) {
      bytes.addAll(c);
      if (bytes.length > 4096) {
        throw const PartyRefused('That request is too big', 413);
      }
    }
    final j = jsonDecode(utf8.decode(bytes));
    if (j is! Map) throw const FormatException();
    return j.cast<String, Object?>();
  }

  static Future<void> _send(
    HttpRequest req,
    int status,
    Map<String, Object?> body,
  ) {
    final r = req.response
      ..statusCode = status
      ..headers.contentType = ContentType.json;
    r.write(jsonEncode(body));
    return r.close();
  }

  static Future<void> _text(HttpRequest req, int status, String s) {
    final r = req.response
      ..statusCode = status
      ..headers.contentType = ContentType.text;
    r.write(s);
    return r.close();
  }

  static Future<void> _page(HttpRequest req, int status) {
    final r = req.response
      ..statusCode = status
      ..headers.contentType = ContentType.html
      ..headers.set(
        'Content-Security-Policy',
        "default-src 'none'; script-src 'unsafe-inline'; "
            "style-src 'unsafe-inline'; connect-src 'self'; "
            "base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
      );
    r.write(kPartyPage);
    return r.close();
  }
}
