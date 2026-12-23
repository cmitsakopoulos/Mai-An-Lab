import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:mai_an_core/catalogue.dart'
    show
        DeviceRole,
        StreamQuality,
        FormatProfile,
        KeepMode,
        LyricsLookupError,
        freeUpOrder,
        isInside,
        isPlainName,
        musicHere,
        projectSongsArtwork,
        songIdForRef,
        storedLyrics;
import 'package:mai_an_core/party.dart';
import 'net.dart' show lanIp;
import 'package:mai_an_core/friends.dart'
    show PlayerNow, FriendActionRefused, friendAction;
import 'package:mai_an_core/song_graph.dart';
import 'package:mai_an_core/song_road.dart';
import 'package:mai_an_core/provider_credentials.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import 'home.dart';
import 'folder_browser.dart';
import 'layout_here.dart' show LibraryLayout;
import 'library_link.dart';
import 'library_where.dart';
import 'lookup.dart';
import 'os/os.dart';
import 'page_access.dart';
import 'peers.dart';
import 'multipart.dart';
import 'notices.dart';
import 'playback.dart';
import 'rpc.dart' show RpcBlob;
import 'server.dart';
import 'shared.dart';
import 'ui_page.dart';
import 'updates.dart';

const defaultUiPort = 8946;

/// The local control page and its small JSON API, on loopback only: the
/// phone never sees it, and other machines can't reach it.
///
/// A web page in any tab could otherwise POST to localhost, so every request
/// must carry a localhost Host header (defeats DNS rebinding) and every POST
/// the custom `x-maian` header (a cross-site page can't add it without a
/// CORS preflight, which we never answer).
/// Only this Companion: no outside images, sounds, scripts or requests.
const pageCsp =
    "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
    "img-src 'self' data: blob:; media-src 'self' data: blob:; "
    "font-src 'self' data:; connect-src 'self'; frame-src 'none'; "
    "object-src 'none'; base-uri 'none'; form-action 'none'";

class UiServer {
  UiServer(this.server, {this.port = defaultUiPort, this.log, this.onQuit});

  final CompanionServer server;
  int port;
  final void Function(String)? log;

  /// A Free up space run is going (5.0 D.5).
  bool _freeing = false;

  /// "Quit" on the page: stop the whole program.
  final void Function()? onQuit;
  HttpServer? _http;

  String get url => 'http://localhost:$port';

  Future<int> start() async {
    HttpServer? s;
    var p = port;
    for (var i = 0; i < 5 && s == null; i++, p++) {
      try {
        s = await HttpServer.bind(InternetAddress.loopbackIPv4, p);
      } on SocketException {
        // busy: try the next
      }
    }
    if (s == null) throw StateError('No free UI port from $port');
    _http = s;
    port = s.port;
    server.pageUrl = url;
    s.listen(_dispatch);
    applyRemote();
    return port;
  }

  // ── the page from other devices (5.0 B2) ──

  /// Whether the page is open to other devices, through the phone port:
  /// on by itself on a computer with no screen, off elsewhere until
  /// switched on.
  bool get remoteOn =>
      (server.settings.get('page_remote') as bool?) ?? server.headless;

  void applyRemote() => server.pageHandler = remoteOn ? remote : null;

  /// Asked through the phone port from another device. Nothing but the
  /// sign-in answers without a session; with one, the page works as here,
  /// except what only makes sense on this computer.
  Future<void> remote(HttpRequest req) async {
    try {
      final path = req.uri.path;
      final access = server.pageAccess;
      if (path == '/signin') return await _signIn(req);
      if (!access.check(PageAccess.tokenIn(req.cookies))) {
        if (req.method == 'GET' && (path == '/' || path == '/index.html')) {
          return await _signInPage(req);
        }
        await _drain(req);
        return await _send(req, 401, 'text/plain', 'Sign in first');
      }
      if (path == '/mcp' || path == '/api/quit') {
        await _drain(req);
        return await _send(
          req,
          403,
          'text/plain',
          'Only on the computer itself',
        );
      }
      await _dispatch(req, remote: true);
    } catch (e) {
      log?.call('Page request ${req.uri.path} failed: $e');
      abortResponse(req);
    }
  }

  static Future<void> _drain(HttpRequest req) async {
    try {
      await req.drain<void>().timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  /// `GET /signin?code=…` (a link from the phone or `maian page-link`) or
  /// the sign-in form's POST: a good code sets the session cookie.
  Future<void> _signIn(HttpRequest req) async {
    var code = req.uri.queryParameters['code'];
    if (req.method == 'POST') {
      final body = await utf8
          .decodeStream(req)
          .timeout(const Duration(seconds: 10));
      if (body.length > 1000) return _signInPage(req, wrong: true);
      code = Uri.splitQueryString(body)['code'];
    } else if (req.method != 'GET') {
      return _send(req, 405, 'text/plain', 'No');
    }
    final token = code == null
        ? null
        : server.pageAccess.redeem(code, name: req.headers.value('user-agent'));
    if (token == null) return _signInPage(req, wrong: code != null);
    log?.call('A browser signed in to the page from another device');
    server.changed();
    final r = req.response
      ..statusCode = 303
      ..headers.set('location', '/')
      ..headers.set('cache-control', 'no-store')
      ..headers.set(
        'set-cookie',
        '${PageAccess.cookieName}=$token; Path=/; HttpOnly; '
            'SameSite=Strict; Max-Age=${PageAccess.idle.inSeconds}',
      );
    await r.close();
  }

  Future<void> _signInPage(HttpRequest req, {bool wrong = false}) {
    req.response.headers
      ..set('content-security-policy', signInCsp)
      ..set('x-frame-options', 'DENY');
    return _send(
      req,
      wrong ? 401 : 200,
      'text/html; charset=utf-8',
      signInHtml(wrong: wrong),
    );
  }

  Future<void> stop() async {
    await _http?.close(force: true);
    _http = null;
    // Event streams own their sockets (see _events): close them too.
    for (final s in List.of(_streams)) {
      s.destroy();
    }
    _streams.clear();
  }

  final _streams = <Socket>{};

  bool _hostOk(HttpRequest req) {
    final h = req.headers.value('host') ?? '';
    return h == 'localhost:$port' || h == '127.0.0.1:$port';
  }

  /// [remote]: from another device through the phone port, signed in
  /// (see [remote]); its Host is whatever address it used, and its POSTs
  /// must come from the page at that address.
  Future<void> _dispatch(HttpRequest req, {bool remote = false}) async {
    try {
      if (!remote && !_hostOk(req)) {
        return await _send(req, 403, 'text/plain', 'Forbidden');
      }
      final path = req.uri.path;
      if (path == '/mcp') return await _mcp(req);
      // 5.0 D2.1: nothing plays on the server, whoever asks.
      if (path.startsWith('/api/play/') && server.role == DeviceRole.server) {
        await req.drain<void>().catchError((_) {});
        return await _send(
          req,
          409,
          'application/json',
          jsonEncode({'error': CompanionServer.serverNoPlay}),
        );
      }
      if (req.method == 'GET') {
        switch (path) {
          case '/':
            // The page never contacts an outside server itself (4.2.0):
            // covers and previews come from the phone, behind its VPN where
            // the service needs one. Links still open in the browser.
            req.response.headers
              ..set('content-security-policy', pageCsp)
              ..set('x-frame-options', 'DENY');
            return await _send(
              req,
              200,
              'text/html; charset=utf-8',
              remote ? remotePageHtml : uiHtml,
            );
          case '/api/link/journal':
            // The link journal (5.1 N0): ?since=<seq>, or the newest page.
            final q = req.uri.queryParameters;
            final since = int.tryParse(q['since'] ?? '') ?? 0;
            final limit = (int.tryParse(q['limit'] ?? '') ?? 500).clamp(
              1,
              5000,
            );
            final j = server.linkWatch.journal;
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode({
                'last': j.lastSeq,
                'events': [
                  for (final e in j.since(
                    since,
                    limit: limit,
                    newest: since == 0,
                  ))
                    e.toJson(),
                ],
              }),
            );
          case '/api/friends':
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode(server.friends.toJson()),
            );
          case '/api/household':
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode(await _household()),
            );
          case '/api/page':
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode(await _pageInfo(req, remote)),
            );
          case '/api/ext/cover':
            final c = await server.releaseCover(
              req.uri.queryParameters['u'] ?? '',
            );
            if (c == null) {
              return await _send(req, 404, 'text/plain', 'Not found');
            }
            final r = req.response
              ..statusCode = 200
              ..headers.set('content-type', c.type)
              ..headers.set('cache-control', 'private, max-age=86400')
              ..contentLength = c.bytes.length;
            r.add(c.bytes);
            return await r.close();
          case '/app.css':
            return await _send(req, 200, 'text/css; charset=utf-8', uiCss);
          case '/app.js':
            return await _send(
              req,
              200,
              'text/javascript; charset=utf-8',
              uiJs,
            );
          case final p when uiModules.containsKey(p):
            return await _send(
              req,
              200,
              'text/javascript; charset=utf-8',
              uiModules[p]!,
            );
          case '/api/health/history':
            final days =
                int.tryParse(req.uri.queryParameters['days'] ?? '') ?? 30;
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode({
                'samples': server.health.historyFor(days: days.clamp(1, 365)),
              }),
            );
          case '/api/library/playlist':
            final p = server.library.playlist(req.uri.queryParameters['id']);
            if (p == null) return await _bad(req, 'No such playlist', 404);
            return await _send(req, 200, 'application/json', jsonEncode(p));
          case '/api/library/search':
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode({
                'tracks': server.library.search(
                  req.uri.queryParameters['q'] ?? '',
                ),
              }),
            );
          case '/api/library/tracks':
            final q = req.uri.queryParameters;
            final sort = q['sort'] ?? 'artist';
            String? named(String k) => (q[k] ?? '').isEmpty ? null : q[k];
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode(
                server.library.browse(
                  query: q['q'] ?? '',
                  sort: LibraryLink.browseSorts.contains(sort)
                      ? sort
                      : 'artist',
                  desc: q['desc'] == '1',
                  artist: named('artist'),
                  album: named('album'),
                  genre: named('genre'),
                  offset: int.tryParse(q['offset'] ?? '') ?? 0,
                  limit: (int.tryParse(q['limit'] ?? '') ?? 200).clamp(1, 1000),
                  where: server.where,
                  filter: LibraryWhere.filters.contains(q['where'])
                      ? q['where']
                      : null,
                ),
              ),
            );
          case '/api/library/groups':
            final by = req.uri.queryParameters['by'] ?? 'artist';
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode(
                by == 'overview'
                    ? {'overview': server.library.overview(where: server.where)}
                    : {
                        'groups': server.library.groups(
                          by,
                          where: server.where,
                        ),
                      },
              ),
            );
          case '/api/library/stats':
            final q = req.uri.queryParameters;
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode(
                server.library.stats(
                  days: (int.tryParse(q['days'] ?? '') ?? 30).clamp(0, 3650),
                  where: server.where,
                ),
              ),
            );
          case '/api/library/history':
            final q = req.uri.queryParameters;
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode(
                server.library.history(
                  top: q['top'] == '1',
                  days: (int.tryParse(q['days'] ?? '') ?? 30).clamp(0, 3650),
                  where: server.where,
                ),
              ),
            );
          case '/api/backup':
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode(server.backups.status()),
            );
          case '/api/mcp':
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode(_mcpInfo()),
            );
          case '/api/locations':
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode(server.locations.list(downloads: server.receiveDir)),
            );
          case '/api/catalogue/reviews':
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode({'reviews': server.locations.reviews()}),
            );
          case '/api/play/file':
            final id = int.tryParse(req.uri.queryParameters['id'] ?? '');
            final f = id == null
                ? null
                : await server.playback.fileFor(
                    id,
                    asFlac: req.uri.queryParameters['as'] == 'flac',
                  );
            if (f == null) {
              return await _send(req, 404, 'text/plain', 'Not found');
            }
            return await MacPlayback.serve(req, f);
          case '/api/song':
            final d = server.songPage.describe(
              req.uri.queryParameters['ref'] ?? '',
            );
            if (d == null) {
              return await _send(
                req,
                404,
                'application/json',
                '{"error":"No such song"}',
              );
            }
            return await _send(req, 200, 'application/json', jsonEncode(d));
          case '/api/meta/songs':
            final q = req.uri.queryParameters;
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode(
                server.songPage.browse(
                  mode: q['mode'] == 'albums' ? 'albums' : 'tracks',
                  query: q['q'] ?? '',
                  filter: q['filter'] ?? 'all',
                  sort: q['sort'] ?? 'artist',
                  offset: int.tryParse(q['offset'] ?? '') ?? 0,
                  limit: (int.tryParse(q['limit'] ?? '') ?? 100).clamp(1, 500),
                ),
              ),
            );
          case '/api/play/sound':
            // What Dynamism reads for a song (2.9c): analysed here once,
            // as the phone does, and kept with the other features.
            final src = await server.playback.sourceOf(
              req.uri.queryParameters['ref'] ?? '',
            );
            final f = src == null ? null : await server.featuresFor(src.path);
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode({
                'features': f == null
                    ? null
                    : {
                        for (final k in const [
                          'energy',
                          'beat_strength',
                          'spectral_contrast',
                        ])
                          k: f[k],
                      },
              }),
            );
          case '/api/play/stream':
            return await server.playback.serveStream(
              req,
              req.uri.queryParameters['k'] ?? '',
            );
          case '/api/play/copies':
            // The quality button on the page's player (5.0 D2.7).
            final q = req.uri.queryParameters;
            final copies = server.playback.choices(
              q['ref'] ?? '',
              {
                for (final f in (q['can'] ?? '').split(','))
                  if (f.isNotEmpty) f,
              },
              loc: q['loc'],
              path: q['path'],
            );
            // A song streamed from the phone: the streaming quality too
            // (5.3); a copy chosen for this play ticks none.
            final phone = q['from'] == 'phone';
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode({
                'copies': [for (final c in copies) c.toJson()],
                'quality': phone
                    ? server.streamQualityMenu(pinned: q['chosen'] == '1')
                    : null,
              }),
            );
          case '/api/play/cached':
            final f = server.playback.cached(
              req.uri.queryParameters['k'] ?? '',
            );
            if (f == null) {
              return await _send(req, 404, 'text/plain', 'Not found');
            }
            return await MacPlayback.serve(req, f);
          case '/api/catalogue/proposals':
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode({'proposals': server.locations.proposals()}),
            );
          case '/api/state':
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode(await server.snapshot()),
            );
          case '/api/events':
            return await _events(req);
          case '/api/now/queue':
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode(server.nowQueue ?? {'rows': const []}),
            );
          case '/api/network/graph':
            return await _send(
              req,
              200,
              'application/json',
              jsonEncode(
                server.networkGraph(
                      w: double.tryParse(req.uri.queryParameters['w'] ?? ''),
                      h: double.tryParse(req.uri.queryParameters['h'] ?? ''),
                    ) ??
                    const {},
              ),
            );
          case '/api/now/art':
            final f = server.nowArt(req.uri.queryParameters['key'] ?? '');
            if (f == null) {
              return await _send(req, 404, 'text/plain', 'Not found');
            }
            final bytes = f.readAsBytesSync();
            final r = req.response
              ..statusCode = 200
              ..headers.set('content-type', 'image/jpeg')
              // Keyed by content: the page may keep it.
              ..headers.set('cache-control', 'private, max-age=86400')
              ..contentLength = bytes.length;
            r.add(bytes);
            return await r.close();
          case '/api/rpc/blob':
            final blob = server.blobs.get(
              req.uri.queryParameters['handle'] ?? '',
            );
            if (blob == null) {
              return await _send(req, 404, 'text/plain', 'Not found');
            }
            final r = req.response
              ..statusCode = 200
              ..headers.set(HttpHeaders.contentTypeHeader, blob.contentType)
              ..headers.set('cache-control', 'no-store')
              ..contentLength = blob.bytes.length;
            r.add(blob.bytes);
            return await r.close();
        }
        return await _send(req, 404, 'text/plain', 'Not found');
      }
      if (req.method != 'POST' || req.headers.value('x-maian') != '1') {
        return await _send(req, 403, 'text/plain', 'Forbidden');
      }
      final origin = req.headers.value('origin');
      if (remote) {
        // Browsers send Origin on every fetch POST: it must be the page
        // itself, at the address this request came to.
        final host = req.headers.value('host');
        if (origin == null || host == null || origin != 'http://$host') {
          return await _send(req, 403, 'text/plain', 'Forbidden');
        }
      } else if (origin != null &&
          origin != 'http://localhost:$port' &&
          origin != 'http://127.0.0.1:$port') {
        return await _send(req, 403, 'text/plain', 'Forbidden');
      }
      if (path.startsWith('/api/page/')) {
        return await _pagePost(req, path, remote);
      }
      // The page's messages become this computer's notifications (M2);
      // one opened from another device has nobody at this screen.
      if (path == '/api/notify') {
        final b = await _body(req);
        if (!remote) server.post(Notice.fromJson(b));
        return _ok(req);
      }
      // Home's "Notifications are off" card (M6).
      if (path == '/api/notifications/open') {
        if (!remote) await HostOs.current.openNotificationSettings();
        return _ok(req);
      }
      // The first run's Finish or Skip set-up (PLAN_ONBOARDING C1).
      if (path == '/api/firstrun/done') {
        server.finishFirstRun();
        return _ok(req);
      }
      if (path == '/api/notifications/close') {
        server.closeNotificationsCard();
        return _ok(req);
      }
      await _post(req, path);
    } catch (e) {
      log?.call('UI request ${req.uri.path} failed: $e');
      try {
        await _send(req, 500, 'application/json', jsonEncode({'error': '$e'}));
      } catch (_) {
        abortResponse(req);
      }
    }
  }

  Future<void> _send(
    HttpRequest req,
    int status,
    String type,
    String body,
  ) async {
    // Bytes, not write(): a response without a charset is Latin-1, and a
    // Greek file name in the JSON would throw.
    final bytes = utf8.encode(body);
    final r = req.response
      ..statusCode = status
      ..headers.set(
        'content-type',
        type.contains('json') ? '$type; charset=utf-8' : type,
      )
      ..headers.set('cache-control', 'no-store')
      ..contentLength = bytes.length;
    r.add(bytes);
    await r.close();
  }

  /// What Settings → Household shows (5.0 C): this computer, the other
  /// computers it syncs with, and every paired device.
  Future<Map<String, Object?>> _household() async => {
    'me': {
      'name': server.deviceName,
      'uid': server.home.catalogueOpen ? server.home.sync.deviceUid : null,
      'addresses': [
        for (final u in await pageUrls(server.port)) u.substring(7),
      ],
      'pin': server.pin,
    },
    'computers': [for (final p in server.peers.all) p.toPage()],
    'devices': server.keys.list(),
  };

  /// What Settings → Other devices shows: `urls` are this computer's
  /// addresses on its networks (not VPNs), `mine` the asking browser's
  /// session.
  Future<Map<String, Object?>> _pageInfo(
    HttpRequest req,
    bool remote,
  ) async => {
    'on': remoteOn,
    'here': !remote,
    'urls': await pageUrls(server.port),
    'mine': remote ? PageAccess.idOf(PageAccess.tokenIn(req.cookies)) : null,
    'sessions': server.pageAccess.sessions(),
  };

  Future<void> _pagePost(HttpRequest req, String path, bool remote) async {
    final b = await _body(req);
    switch (path) {
      // A code for another browser: from this computer's page, or a
      // signed-in one (it could do anything the code gives anyway).
      case '/api/page/code':
        if (!remoteOn) return _bad(req, 'Open the page to other devices first');
        return _send(
          req,
          200,
          'application/json',
          jsonEncode({
            'code': server.pageAccess.newCode(),
            'minutes': PageAccess.codeLife.inMinutes,
          }),
        );
      case '/api/page/remote':
        if (b['on'] is! bool) return _bad(req, 'On or off?');
        server.settings.set('page_remote', b['on']);
        applyRemote();
        server.changed();
      case '/api/page/signout':
        final id = b['id'];
        if (b['all'] == true) {
          server.pageAccess.signOutAll();
        } else if (id is String) {
          server.pageAccess.signOut(id);
        } else {
          return _bad(req, 'Which browser?');
        }
        server.changed();
      default:
        return _send(req, 404, 'text/plain', 'Not found');
    }
    return _send(
      req,
      200,
      'application/json',
      jsonEncode(await _pageInfo(req, remote)),
    );
  }

  /// What Settings → Other apps shows: on or off, how to connect a
  /// client, and who used the library lately.
  Map<String, Object?> _mcpInfo() {
    final exe = Platform.resolvedExecutable;
    // The built program, or `dart run` while developing.
    final compiled = !exe.endsWith('/dart') && !exe.endsWith('dart.exe');
    // `maian mcp` finds this run's files by itself unless they're
    // elsewhere (--home, or the demo).
    final root = server.home.root.path;
    final args = [
      if (!compiled) ...[
        'run',
        File.fromUri(Platform.script.resolve('../bin/maian.dart')).path,
      ],
      'mcp',
      if (root != MaiAnHome.defaultPath()) ...['--home', root],
    ];
    return {
      'on': server.mcpKey.on,
      'command': exe,
      'args': args,
      'url': 'http://127.0.0.1:$port/mcp',
      'keyFile': server.home.mcpKeyFile.path,
      'clients': [
        for (final e in server.mcp.used.entries) {'name': e.key, ...e.value},
      ],
    };
  }

  /// MCP over HTTP (4.1): for other apps on this Mac, with the key from
  /// Settings (`Authorization: Bearer …`); `maian mcp` forwards here. A
  /// browser page can't send that header cross-site without a preflight we
  /// never answer, and doesn't know the key.
  Future<void> _mcp(HttpRequest req) async {
    Future<void> no(int status, String why) =>
        _send(req, status, 'application/json', jsonEncode({'error': why}));
    final origin = req.headers.value('origin');
    if (origin != null &&
        origin != 'http://localhost:$port' &&
        origin != 'http://127.0.0.1:$port') {
      return no(403, 'Forbidden');
    }
    if (!server.mcpKey.on) {
      return no(
        403,
        'Other apps are turned off: turn them on in Mai An → Settings → '
        'Other apps.',
      );
    }
    if (!server.mcpKey.accepts(req.headers.value('authorization'))) {
      return no(401, 'The key is missing or out of date.');
    }
    if (req.method == 'DELETE')
      return _send(req, 200, 'application/json', '{}');
    if (req.method != 'POST') {
      req.response.headers.set('allow', 'POST, DELETE');
      return no(405, 'POST JSON-RPC messages here.');
    }
    final bytes = <int>[];
    await for (final chunk in req) {
      bytes.addAll(chunk);
      if (bytes.length > 4 << 20) return no(413, 'Too large');
    }
    Object? msg;
    try {
      msg = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      return _send(
        req,
        400,
        'application/json',
        jsonEncode({
          'jsonrpc': '2.0',
          'id': null,
          'error': {'code': -32700, 'message': 'Not JSON'},
        }),
      );
    }
    var session = req.headers.value('mcp-session-id');
    Object? out;
    if (msg is List) {
      final replies = [];
      for (final m in msg) {
        final r = server.mcp.handle(m, session: session);
        session = r.session;
        if (r.reply != null) replies.add(r.reply);
      }
      out = replies.isEmpty ? null : replies;
    } else {
      final r = server.mcp.handle(msg, session: session);
      session = r.session;
      out = r.reply;
    }
    if (session != null) req.response.headers.set('mcp-session-id', session);
    if (out == null) {
      req.response.statusCode = 202;
      return req.response.close();
    }
    return _send(req, 200, 'application/json', jsonEncode(out));
  }

  /// What the song graph was last built from ([songGraphStamp]).
  String? _graphStamp;

  /// The Friends card's actions (PLAN_FRIENDS F1). Each answers with the
  /// card's new state, or an error in the card's words.
  Future<void> _friends(HttpRequest req, String action) async {
    final host = server.friends;
    if (action == 'player') return _friendPlayer(req);
    await host.tick();
    final rt = host.runtime;
    if (rt == null) {
      return _bad(
        req,
        host.libraryMissing
            ? "Friends can't run here: the link library is missing"
            : 'Friends are still starting: try again in a moment',
        503,
      );
    }
    final body = await _body(req);
    // The pages name a song by its reference (a phone path or song:<id>).
    if (action == 'send' && body['song_uid'] == null && body['ref'] is String) {
      final sid = server.playback.songOf(body['ref']! as String);
      final song = sid == null ? null : rt.store.cells.catalogue.song(sid);
      body['song_uid'] = song?['uid'];
      if (body['song_uid'] == null) {
        return _bad(req, 'That song is no longer in the library', 409);
      }
    }
    // Same for a song added to a friend's shared playlist.
    final change = body['change'];
    if (action == 'shared/edit' &&
        change is Map &&
        change['op'] == 'add' &&
        change['song_uid'] == null &&
        change['ref'] is String) {
      final sid = server.playback.songOf(change['ref']! as String);
      final song = sid == null ? null : rt.store.cells.catalogue.song(sid);
      if (song?['uid'] == null) {
        return _bad(req, 'That song is no longer in the library', 409);
      }
      body['change'] = {
        ...change.cast<String, Object?>(),
        'song_uid': song!['uid'],
      }..remove('ref');
    }
    final Map<String, Object?> extra;
    try {
      extra = await friendAction(
        rt,
        action,
        body,
        // A Companion that never had the household key makes it now.
        makeKey: () async {
          if (server.role != DeviceRole.server) {
            server.downloadCredentials.ensureKey();
          }
        },
        qrSvg: host.p2p?.qrSvg,
      );
    } on FriendActionRefused catch (e) {
      return _bad(req, e.message, e.status);
    }
    return _ok(req, {...host.toJson(), ...extra});
  }

  /// The page player's report for listening along (F4), several times a
  /// second at most: no tick, no state, just the order back. Songs go by
  /// reference both ways (`song:<id>` or a path).
  Future<void> _friendPlayer(HttpRequest req) async {
    final rt = server.friends.runtime;
    final body = await _body(req);
    if (rt == null || server.role == DeviceRole.server) {
      return _ok(req, {'order': null, 'every_ms': null});
    }
    final cat = rt.store.cells.catalogue;
    final ref = body['ref'];
    final sid = ref is String ? server.playback.songOf(ref) : null;
    final uid = sid == null ? null : cat.song(sid)?['uid'] as String?;
    final step = rt.listen.report(
      PlayerNow(
        songUid: uid,
        posMs: (body['pos'] as num?)?.toInt() ?? 0,
        playing: body['playing'] == true && uid != null,
      ),
    );
    final o = step.order;
    Map<String, Object?>? order;
    if (o != null) {
      final id = o.songUid == null
          ? null
          : cat.db.select('SELECT id FROM songs WHERE uid = ?', [
              o.songUid,
            ]).firstOrNull?['id'];
      final t = rt.store.nowMs;
      order = {
        'op': o.kind.name,
        if (id != null) 'ref': 'song:$id',
        // Where it should be now, not when it was worked out.
        'pos': o.posMs + (o.playing ? t - o.at : 0),
        'playing': o.playing,
      };
    }
    return _ok(req, {'order': order, 'every_ms': step.everyMs});
  }

  /// The party queue (PLAN_FRIENDS F5): `state` (with the QR code),
  /// `player` (the page player's report), and [PartyHost.action]s.
  Future<void> _party(HttpRequest req, String action) async {
    final party = server.party;
    final body = await _body(req);
    if (party == null) {
      if (action == 'player') return _ok(req, {'add': const [], 'skip': false});
      return _bad(
        req,
        'The server doesn\'t play, so it can\'t host a party',
        409,
      );
    }
    if (action == 'player') return _partyPlayer(req, party, body);
    if (action == 'state') return _ok(req, party.toJson());
    if (action == 'start' && !server.lanOpen) {
      return _bad(
        req,
        'Switch on Phone connection in Settings → Other devices first: '
        'guests reach the party through it',
        409,
      );
    }
    final Map<String, Object?> out;
    try {
      out = party.action(action, body);
    } on PartyRefused catch (e) {
      return _bad(req, e.message, e.status);
    }
    if (action == 'start') {
      final url =
          'http://${await lanIp()}:${server.port}'
          '/party/${party.room!.token}';
      party.url = url;
      try {
        party.svg = server.friends.p2p?.qrSvg(url);
      } catch (_) {}
      return _ok(req, party.toJson());
    }
    return _ok(req, out);
  }

  /// The page player says what plays and what's queued; the answer has the
  /// guests' songs to add (as refs) and whether they voted to skip.
  Future<void> _partyPlayer(
    HttpRequest req,
    PartyHost party,
    Map<String, Object?> body,
  ) async {
    final room = party.room;
    if (room == null || !server.home.catalogueOpen) {
      return _ok(req, {'add': const [], 'skip': false});
    }
    final cat = server.home.catalogue;
    String? uidOf(Object? ref) {
      final sid = ref is String ? server.playback.songOf(ref) : null;
      return sid == null ? null : cat.song(sid)?['uid'] as String?;
    }

    final next = body['next'];
    final uid = uidOf(body['ref']);
    final step = room.report(
      PartyNow(
        songUid: uid,
        posMs: (body['pos'] as num?)?.toInt() ?? 0,
        durMs: (body['dur'] as num?)?.toInt(),
        playing: body['playing'] == true && uid != null,
        upcoming: [
          if (next is List)
            for (final r in next.take(200)) ?uidOf(r),
        ],
      ),
    );
    final add = <Map<String, Object?>>[];
    for (final a in step.add) {
      final id = cat.db.select('SELECT id FROM songs WHERE uid = ?', [
        a.songUid,
      ]).firstOrNull?['id'];
      if (id == null) {
        room.notAdded(a.songUid);
      } else {
        add.add({'ref': 'song:$id', 'uid': a.songUid, 'by': a.guest});
      }
    }
    return _ok(req, {'add': add, 'skip': step.skip});
  }

  Future<Map<String, Object?>> _body(HttpRequest req) async {
    try {
      final v = jsonDecode(await utf8.decodeStream(req));
      return v is Map<String, Object?> ? v : {};
    } catch (_) {
      return {};
    }
  }

  Future<void> _bad(HttpRequest req, String message, [int status = 400]) =>
      _send(req, status, 'application/json', jsonEncode({'error': message}));

  Future<void> _ok(HttpRequest req, [Map<String, Object?> extra = const {}]) =>
      _send(req, 200, 'application/json', jsonEncode({'ok': true, ...extra}));

  Future<void> _post(HttpRequest req, String path) async {
    switch (path) {
      // Album covers by track path (step 1e): known ones at once, the rest
      // asked of the phone. POST because a page sends up to 200 paths.
      case '/api/covers':
        final b = await _body(req);
        final raw = b['paths'];
        if (raw is! List) return _bad(req, 'Missing paths');
        final paths = [
          for (final p in raw.take(200))
            if (p is String && p.isNotEmpty) p,
        ];
        return _send(
          req,
          200,
          'application/json',
          jsonEncode({'covers': await server.covers.lookup(paths)}),
        );
      // Artist pictures by name (4.2.0), the same way.
      case '/api/artists':
        final b = await _body(req);
        // Off (the default): nothing is asked of the phone.
        if (!server.settings.artistPictures) {
          return _send(
            req,
            200,
            'application/json',
            '{"covers":{},"off":true}',
          );
        }
        final raw = b['names'];
        if (raw is! List) return _bad(req, 'Missing names');
        final names = [
          for (final n in raw.take(60))
            if (n is String && n.trim().isNotEmpty && n.length <= 300) n,
        ];
        return _send(
          req,
          200,
          'application/json',
          jsonEncode({'covers': await server.artistPics.lookup(names)}),
        );
      // A cover was edited on these tracks: ask the phone again next time.
      case '/api/covers/forget':
        final b = await _body(req);
        final raw = b['paths'];
        if (raw is! List) return _bad(req, 'Missing paths');
        server.covers.forget([
          for (final p in raw.take(2000))
            if (p is String && p.isNotEmpty) p,
        ]);
        return _ok(req);
      case '/api/rotate-pin':
        server.rotatePin();
        return _ok(req);
      case '/api/unpair':
        server.resetPairing();
        return _ok(req);
      case '/api/remote/pair':
        final Map<String, Object?> pairing;
        try {
          pairing = await server.remote.openPairing(server.deviceName);
        } on StateError catch (e) {
          return _bad(req, e.message, 503);
        }
        return _ok(req, pairing);
      case '/api/remote/relay':
        final b = await _body(req);
        try {
          await server.remote.setRelay(
            b['url'] is String ? b['url']! as String : null,
          );
        } on FormatException catch (e) {
          return _bad(req, e.message);
        } on StateError catch (e) {
          return _bad(req, e.message, 502);
        }
        return _ok(req);
      case '/api/remote/port':
        final b = await _body(req);
        final v = b['port'];
        try {
          await server.remote.setUdpPort(v is num ? v.toInt() : -1);
        } on FormatException catch (e) {
          return _bad(req, e.message);
        }
        return _ok(req);
      case '/api/remote/pair/cancel':
        await server.remote.closePairing();
        return _ok(req);
      case '/api/cancel-send':
        server.cancelPreparing();
        return _ok(req);
      case '/api/clear-queue':
        server.clearQueue();
        return _ok(req);
      case '/api/remove':
        final b = await _body(req);
        server.removeTransfers(['${b['id']}']);
        return _ok(req);
      case '/api/quality':
        final b = await _body(req);
        server.settings.set('quality', '${b['quality']}');
        return _ok(req);
      case '/api/open-folder':
        final d = Directory(server.receiveDir)..createSync(recursive: true);
        await HostOs.current.open(d.path);
        return _ok(req);
      case '/api/reveal':
        final b = await _body(req);
        final p = '${b['path']}';
        // Only files we handed out: this is not a general file opener.
        final known =
            server.received.any((r) => r['path'] == p) ||
            isInside(server.home.backups.path, p);
        if (!known || !File(p).existsSync()) {
          return _send(
            req,
            404,
            'application/json',
            '{"error":"Unknown file"}',
          );
        }
        await HostOs.current.reveal(p);
        return _ok(req);
      case '/api/upload':
        return await _upload(req);
      // ── the phone's playlists ──
      case '/api/library/import_m3u':
        final b = await _body(req);
        final Map<String, Object?> result;
        try {
          result = server.library.importM3u(
            '${b['name'] ?? 'Imported.m3u'}',
            '${b['text'] ?? ''}',
          );
          server.changed();
        } on FormatException catch (e) {
          return _bad(req, e.message);
        }
        return _ok(req, result);
      case '/api/library/op':
        final b = await _body(req);
        final Map<String, Object?> op;
        try {
          op = server.library.enqueue(b);
          server.changed();
        } on FormatException catch (e) {
          return _bad(req, e.message);
        }
        return _ok(req, {'op': op});
      // Companion or the server (5.0 D2.1).
      case '/api/role':
        final b = await _body(req);
        final r = b['role'];
        if (r != 'companion' && r != 'server') {
          return _bad(req, 'Pick a Companion or the server');
        }
        try {
          server.role = DeviceRole.parse(r);
        } on StateError catch (e) {
          return _bad(req, e.message, 409);
        }
        return _ok(req, {'role': server.role.name});
      // Sync this computer (5.0 D.3, 5.2 C7, 5.3 H2): `choice` is mirror,
      // lower (with `format`, the quality) or independent. `mode` and a
      // `format` alone stay for older pages.
      case '/api/layout':
        final b = await _body(req);
        final c = b['choice'];
        final m = b['mode'];
        final rawFmt = b['format'];
        if (c == null && m == null && rawFmt == null) {
          return _bad(req, 'Pick how this computer syncs');
        }
        FormatProfile? fmt;
        if (rawFmt != null) {
          fmt = FormatProfile.tryParse(rawFmt);
          if (fmt == null || !FormatProfile.deviceFormats.contains(fmt)) {
            return _bad(req, 'Pick a valid storage format');
          }
        }
        if (c != null) {
          if (c is! String || !LibraryLayout.choices.contains(c)) {
            return _bad(req, 'Pick Mirror, Mirror at lower res or Independent');
          }
          if (c == 'lower' && fmt == FormatProfile.original) {
            return _bad(req, 'Pick a lower quality');
          }
          server.layout.setChoice(c, lower: c == 'lower' ? fmt : null);
        } else {
          if (m != null) {
            if (m is! String || !KeepMode.values.any((k) => k.name == m)) {
              return _bad(req, 'Pick how this computer syncs');
            }
            server.layout.mode = KeepMode.parse(m);
          }
          if (fmt != null) server.layout.format = fmt;
        }
        await server.sayRecord(force: true);
        return _ok(req, server.layout.toPage());
      // A quality picked: Mirror at lower res in it; Original is Mirror.
      case '/api/layout/format':
        final b = await _body(req);
        final parsed = FormatProfile.tryParse(b['format']);
        if (parsed == null || !FormatProfile.deviceFormats.contains(parsed)) {
          return _bad(req, 'Pick a valid storage format');
        }
        if (parsed == FormatProfile.original) {
          server.layout.setChoice('mirror');
        } else {
          server.layout.setChoice('lower', lower: parsed);
        }
        await server.sayRecord(force: true);
        return _ok(req, server.layout.toPage());
      // This computer's stream cache limit and Clear (5.0 D2.10).
      case '/api/stream-cache/limit':
        final b = await _body(req);
        final bytes = b['bytes'];
        if (bytes is! int || bytes < (100 << 20) || bytes > (500 << 30)) {
          return _bad(req, 'Pick a cache size between 100 MB and 500 GB');
        }
        final freed = await server.setStreamCacheLimit(bytes);
        return _ok(req, {
          'freed': freed,
          'used': await server.playback.streamUsage(),
          'limit': server.playback.streamLimit,
        });
      // Stream from first and On slow connections (5.3 R10).
      case '/api/stream-prefs':
        final b = await _body(req);
        final first = b['first'];
        final orig = b['originals_metered'];
        final metered = b['metered'];
        if (first == null && orig == null && metered == null) {
          return _bad(req, 'Pick how songs stream here');
        }
        if (first != null) {
          if (first is! String || first.isEmpty) {
            return _bad(req, 'Pick a device to stream from first');
          }
          server.settings.set('stream_first', first);
        }
        if (orig != null && orig is! bool) {
          return _bad(
            req,
            'Turn Stream originals on metered networks on or off',
          );
        }
        final tier = metered == null ? null : StreamQuality.tier(metered);
        if (metered != null && tier == null) {
          return _bad(req, 'Pick CD, AAC 320, AAC 256 or AAC 192');
        }
        if (orig != null || tier != null) {
          server.setStreamQuality(
            originalsMetered: orig as bool?,
            metered: tier,
          );
        }
        return _ok(req, {
          'first': server.streamFirst,
          ...server.streamQualityJson(),
        });
      case '/api/play/quality':
        // The page player's streaming quality pick (5.3).
        final v = (await _body(req))['quality'];
        final f = v == null ? null : StreamQuality.pickOf(v);
        if (v != null && f == null) {
          return _bad(req, 'Pick Original, CD, AAC 320, AAC 256 or AAC 192');
        }
        server.setStreamPick(f);
        return _ok(req, server.streamQualityMenu());
      case '/api/stream-cache/clear':
        final freed = await server.clearStreamCache();
        return _ok(req, {
          'freed': freed,
          'used': await server.playback.streamUsage(),
          'limit': server.playback.streamLimit,
        });
      case '/api/library/keep':
        final b = await _body(req);
        final uids = <String>[
          for (final p in (b['paths'] as List? ?? const []))
            if (server.where.songIdOfRow('$p') case final int id)
              if (server.home.catalogue.song(id)?['uid'] case final String u) u,
        ];
        if (uids.isEmpty) return _bad(req, 'Pick at least one song');
        final n = server.layout.mark(uids, on: b['on'] != false);
        return _ok(req, {'changed': n, ...server.layout.toPage()});
      // Stops the songs coming here (the fill's fetches).
      case '/api/library/fetch/cancel':
        server.fetches.cancel();
        return _ok(req);
      // Free up space (5.0 D.5): `check` says how much music is here and
      // how much could go; otherwise files go, longest unplayed first,
      // until `bytes` are freed, each under the last-copy rule.
      case '/api/library/free_up':
        final b = await _body(req);
        if (server.layout.mode == KeepMode.all) {
          return _bad(
            req,
            'This computer mirrors the library, so what goes would come '
            'back. Choose Independent under Sync this computer first.',
          );
        }
        final me = server.home.sync.deviceUid;
        final keep = server.layout.keep;
        if (b['check'] == true) {
          final here = musicHere(server.home.catalogue, device: me);
          final could = freeUpOrder(
            server.home.catalogue,
            device: me,
            keep: keep,
            limit: 100000,
          );
          return _ok(req, {
            'here': here.bytes,
            'files': here.files,
            'could': could.fold<int>(0, (t, f) => t + f.size),
            'couldFiles': could.length,
          });
        }
        final want = b['bytes'];
        if (want is! num || want <= 0) {
          return _bad(req, 'Choose how much space to free');
        }
        if (_freeing) return _bad(req, 'Already freeing up space');
        _freeing = true;
        final Map<String, Object?> result;
        try {
          final r = await server.locations.freeUp(
            want.toInt(),
            device: me,
            keep: keep,
            learn: server.phoneHashesFor,
          );
          if (r.files > 0) server.changed();
          result = {
            'bytes': r.bytes,
            'files': r.files,
            'kept': r.kept,
            'failed': r.failed,
          };
        } finally {
          _freeing = false;
        }
        return _ok(req, result);
      case '/api/library/convert':
        final args = await _body(req);
        final songs = <String>{
          for (final p in (args['paths'] as List? ?? const []))
            if (server.where.songIdOfRow('$p') case final int id)
              if (server.home.catalogue.song(id)?['uid'] case final String uid)
                uid,
        };
        try {
          return _ok(req, server.convertLibrary(songs, args));
        } on StateError catch (e) {
          return _bad(req, e.message);
        } on ArgumentError {
          return _bad(req, 'Select a conversion format.');
        }
      case '/api/library/remove_here':
      case '/api/library/delete_songs':
        // Remove from this Mac (the files go, the songs stay) and Delete
        // from library (the songs go on every device): the Library rows
        // are named by their paths.
        final b = await _body(req);
        final ids = <int>{
          for (final p in (b['paths'] as List? ?? const []))
            if (server.where.songIdOfRow('$p') case final int id) id,
        };
        if (ids.isEmpty) return _bad(req, 'Pick at least one song');
        if (req.uri.path == '/api/library/remove_here') {
          // The last-copy rule (5.0 D.4): a file goes only when another
          // device holds the same bytes; `check` says what would go.
          final check = b['check'] == true;
          final r = await server.locations.removeHere(
            ids,
            device: server.home.sync.deviceUid,
            known: await server.phoneHashesFor(ids),
            dryRun: check,
          );
          if (!check) server.changed();
          final rowOf = <int, String>{
            for (final p in (b['paths'] as List))
              if (server.where.songIdOfRow('$p') case final int id) id: '$p',
          };
          return _ok(req, {
            'files': r.files,
            'failed': r.failed,
            'kept': [
              for (final MapEntry(key: id, value: c) in r.kept.entries)
                {'p': rowOf[id], ...c.toJson()},
            ],
          });
        }
        final r = server.locations.deleteSongs(ids);
        server.changed();
        return _ok(req, {
          'songs': r.songs,
          'files': r.files,
          'failed': r.failed,
        });
      // ── now playing (v3): remote control of the phone ──
      case '/api/now/cmd':
        final b = await _body(req);
        final Map<String, Object?> r;
        try {
          r = await server.nowCommand(b);
        } on FormatException catch (e) {
          return _bad(req, e.message);
        }
        return r['ok'] == true
            ? _ok(req)
            : _bad(req, '${r['error'] ?? 'The phone refused'}', 409);
      case '/api/download-jobs/stop':
        final body = await _body(req);
        final id = body['jobId'];
        if (id is! String || id.trim().isEmpty) {
          return _bad(req, 'Missing download job ID');
        }
        return server.stopAddressedDownload(id)
            ? _ok(req)
            : _bad(req, 'No such download job', 404);
      // ── RPC over live link (link protocol 2) ──
      case '/api/rpc/call':
        final b = await _body(req);
        final method = b['method'];
        if (method is! String || method.isEmpty) {
          return _bad(req, 'Missing method');
        }
        final rawParams = b['params'];
        if (rawParams != null && rawParams is! Map) {
          return _bad(req, 'params must be an object');
        }
        final params = rawParams == null
            ? const <String, Object?>{}
            : {for (final e in (rawParams as Map).entries) '${e.key}': e.value};
        final timeoutMs = b['timeout_ms'];
        final timeout = Duration(
          milliseconds: (timeoutMs is num ? timeoutMs.toInt() : 15000).clamp(
            500,
            120000,
          ),
        );
        final id = b['id'] is String && (b['id'] as String).length <= 64
            ? b['id'] as String
            : null;
        final device = b['device'] is String ? b['device'] as String : null;
        final r = await server.rpcCall(method, params, timeout, device, id);
        return _send(
          req,
          r.httpStatus,
          'application/json',
          jsonEncode(r.toJson()),
        );
      case '/api/phone/wake':
        final name = await server.phoneBack('woken from the page');
        return name == null
            ? _bad(req, 'The phone didn\'t answer', 409)
            : _ok(req, {'name': name});
      case '/api/rpc/cancel':
        final b = await _body(req);
        final id = b['id'];
        if (id is! String || id.isEmpty) return _bad(req, 'Missing id');
        final device = b['device'] is String ? b['device'] as String : null;
        final sent = server.rpcCancel(id, device: device);
        return _ok(req, {'sent': sent});
      case '/api/rpc/blob':
        final buf = BytesBuilder(copy: false);
        await for (final chunk in req) {
          buf.add(chunk);
          if (buf.length > server.blobs.maxBlobBytes) {
            await req.drain<void>().catchError((_) {});
            return _bad(req, 'Payload too large', 413);
          }
        }
        final ct =
            req.headers.value(HttpHeaders.contentTypeHeader) ??
            'application/octet-stream';
        final RpcBlob blob;
        try {
          blob = server.blobs.put(
            buf.takeBytes(),
            contentType: ct,
            handle: req.uri.queryParameters['handle'],
          );
        } on FormatException catch (e) {
          return _bad(req, e.message);
        }
        return _ok(req, {
          'handle': blob.handle,
          'bytes': blob.bytes.length,
          'content_type': blob.contentType,
        });
      case '/api/library/cancel':
        final b = await _body(req);
        server.library.cancel('${b['id']}');
        server.changed();
        return _ok(req);
      case '/api/library/dismiss':
        server.library.dismissFailures();
        server.changed();
        return _ok(req);
      case '/api/network/hide':
        if (!server.hideHubPhone(await _body(req))) {
          return _bad(req, 'Device changed. Check the Hub again.', 409);
        }
        return _ok(req);
      // Remove one paired device (5.0 C.1): its key stops working here.
      case '/api/household/remove':
        final b = await _body(req);
        final id = b['id'];
        // A computer with no key here any more: forget it all the same.
        final uid = b['uid'];
        if (id is! String && uid is String && server.peers.remove(uid)) {
          server.friends.forgetDevice(uid);
          return _send(
            req,
            200,
            'application/json',
            jsonEncode(await _household()),
          );
        }
        if (id is! String) return _bad(req, 'Which device?');
        final gone = server.keys.list().where((d) => d['id'] == id).firstOrNull;
        if (gone == null || !server.keys.remove(id)) {
          return _bad(req, 'No such device', 404);
        }
        if (gone['kind'] == 'computer' && gone['uid'] is String) {
          server.peers.remove(gone['uid'] as String);
        }
        if (gone['uid'] is String) {
          server.friends.forgetDevice(gone['uid'] as String);
        }
        await server.forgetClient(gone);
        server.changed();
        return _send(
          req,
          200,
          'application/json',
          jsonEncode(await _household()),
        );
      // Pair with another computer by its address and PIN (5.0 C.2).
      case '/api/household/add':
        final b = await _body(req);
        try {
          await server.peers.add('${b['address'] ?? ''}', '${b['pin'] ?? ''}');
        } on PeerError catch (e) {
          return _bad(req, e.message);
        }
        return _send(
          req,
          200,
          'application/json',
          jsonEncode(await _household()),
        );
      // A computer's role, this one's or another's (5.0 D2.2).
      case '/api/household/role':
        final b = await _body(req);
        final r = b['role'], uid = b['uid'];
        if (r != 'companion' && r != 'server') {
          return _bad(req, 'Pick a Companion or the server');
        }
        final mine =
            uid == null ||
            (server.home.catalogueOpen && uid == server.home.sync.deviceUid);
        if (mine) {
          try {
            server.role = DeviceRole.parse(r);
          } on StateError catch (e) {
            return _bad(req, e.message, 409);
          }
        } else {
          final p = server.peers.byUid('$uid');
          if (p == null) return _bad(req, 'No such computer', 404);
          try {
            await server.peers.setRole(p, DeviceRole.parse(r));
          } on PeerError catch (e) {
            return _bad(req, e.message);
          }
          server.changed();
        }
        return _send(
          req,
          200,
          'application/json',
          jsonEncode(await _household()),
        );
      // Low power on this computer or another (5.3).
      case '/api/household/low-power':
        final b = await _body(req);
        final uid = b['uid'], on = b['on'];
        if (on is! bool) return _bad(req, 'Say on or off');
        if (uid == null ||
            (server.home.catalogueOpen && uid == server.home.sync.deviceUid)) {
          await server.setService('low_power', on);
        } else {
          final p = server.peers.byUid('$uid');
          if (p == null) return _bad(req, 'No such computer', 404);
          try {
            await server.peers.setLowPower(p, on);
          } on PeerError catch (e) {
            return _bad(req, e.message);
          }
          server.changed();
        }
        return _ok(req);
      // The household's logins (5.2 F11): one per service, set here and
      // the same on every phone and Companion.
      case '/api/logins/set':
        final b = await _body(req);
        final source = b['source'];
        if (!server.providersAllowed) {
          return _bad(req, CompanionServer.serverNoDownload, 403);
        }
        if (source is! String || source != 'soulseek') {
          return _bad(req, 'Unknown service');
        }
        final login = b['login'];
        try {
          server.downloadCredentials.save(
            source,
            login == null ? null : _completeLogin(source, login),
          );
        } on FormatException {
          return _bad(req, 'Fill in every field');
        } on StateError catch (e) {
          return _bad(req, e.message, 409);
        }
        server.changed();
        return _send(
          req,
          200,
          'application/json',
          jsonEncode({'logins': server.loginStatus()}),
        );
      case final p when p.startsWith('/api/friends/'):
        return _friends(req, p.substring('/api/friends/'.length));
      case final p when p.startsWith('/api/party/'):
        return _party(req, p.substring('/api/party/'.length));
      case '/api/household/sync':
        await server.peers.syncAll();
        return _send(
          req,
          200,
          'application/json',
          jsonEncode(await _household()),
        );
      case '/api/quit':
        // Also when whoever asked is gone before the answer.
        try {
          await _ok(req);
        } finally {
          onQuit?.call();
        }
        return;
      // `maian open` (the app icon) is about to open a page here.
      case '/api/page/expect':
        server.pageExpected();
        return _ok(req);
      // This Companion's own updates from GitHub (4.3).
      case '/api/companion-update/check':
        final u = server.selfUpdate;
        if (u != null) await u.check();
        return _ok(req);
      case '/api/companion-update/install':
        final u = server.selfUpdate;
        await _ok(req);
        if (u != null) unawaited(u.install());
        return;
      case '/api/companion-update/cancel':
        server.selfUpdate?.cancel();
        return _ok(req);
      case '/api/companion-update/auto':
        final b = await _body(req);
        server.selfUpdate?.auto = b['on'] == true;
        server.note(
          'Daily Companion update check ${b['on'] == true ? 'on' : 'off'}',
        );
        return _ok(req);
      case '/api/artist-pictures':
        final b = await _body(req);
        server.settings.set('artist_pictures', b['on'] == true);
        server.note('Artist pictures ${b['on'] == true ? 'on' : 'off'}');
        return _ok(req);
      case '/api/notify':
        final b = await _body(req);
        server.settings.set('notify', b['on'] == true);
        server.note('Notifications ${b['on'] == true ? 'on' : 'off'}');
        return _ok(req);
      // ── the Mac's folders and drives (4.0 step 2.6) ──
      case '/api/locations/add':
        final b = await _body(req);
        final path = existingFolder(b['path']);
        if (path == null) return _bad(req, 'There is no folder there');
        final int id;
        try {
          id = server.locations.add(path, writeTags: b['write_tags'] == true);
        } on ArgumentError catch (e) {
          return _bad(req, '${e.message}');
        }
        return _ok(req, {'id': id});
      case '/api/locations/scan':
      case '/api/locations/cancel':
      case '/api/locations/remove':
        final b = await _body(req);
        final id = b['id'];
        if (id is! int) return _bad(req, 'Missing id');
        try {
          switch (path) {
            case '/api/locations/scan':
              unawaited(server.locations.scan(id));
            case '/api/locations/cancel':
              server.locations.cancel(id);
            default:
              server.locations.remove(id);
          }
        } on ArgumentError catch (e) {
          return _bad(req, '${e.message}');
        }
        return _ok(req);
      case '/api/locations/downloads':
        final b = await _body(req);
        final id = b['id'];
        if (id is! int) return _bad(req, 'Missing id');
        try {
          final root = server.locations.downloadsTo(id);
          server.settings.set('receive_dir', root);
          server.note('Songs from the phone now go to $root');
        } on ArgumentError catch (e) {
          return _bad(req, '${e.message}');
        }
        return _ok(req);
      case '/api/locations/write_tags':
        final b = await _body(req);
        final id = b['id'];
        if (id is! int || b['on'] is! bool) return _bad(req, 'Missing id');
        try {
          server.locations.setWriteTags(id, b['on'] as bool);
        } on ArgumentError catch (e) {
          return _bad(req, '${e.message}');
        }
        return _ok(req);
      case '/api/catalogue/review':
        final b = await _body(req);
        final id = b['id'];
        if (id is! int || b['same'] is! bool) return _bad(req, 'Missing id');
        try {
          server.locations.decide(id, same: b['same'] as bool);
        } on ArgumentError catch (e) {
          return _bad(req, '${e.message}');
        }
        return _ok(req);
      case '/api/play/prepare':
        final b = await _body(req);
        final path = b['ref'];
        if (path is! String || path.isEmpty) return _bad(req, 'Which song?');
        return _send(
          req,
          200,
          'application/json',
          jsonEncode(
            await server.playback.prepare(
              path,
              can: {
                for (final c in (b['can'] as List?) ?? const [])
                  if (c is String) c,
              },
              loc: b['loc'] is String ? b['loc'] as String : null,
              path: b['path'] is String ? b['path'] as String : null,
            ),
          ),
        );
      case '/api/backup/settings':
        final b = await _body(req);
        String? dir;
        if (b['dir'] != null) {
          dir = existingFolder(b['dir']);
          if (dir == null) return _bad(req, 'There is no folder there');
        }
        try {
          server.backups.configure(
            dir: dir,
            every: b['every'] as String?,
            keep: b['keep'] as int?,
          );
        } on ArgumentError catch (e) {
          return _bad(req, '${e.message}');
        }
        return _send(
          req,
          200,
          'application/json',
          jsonEncode(server.backups.status()),
        );
      case '/api/backup/now':
        final Map<String, Object?> backup;
        try {
          backup = await server.backups.now();
        } on StateError catch (e) {
          return _bad(req, e.message);
        } on FileSystemException catch (e) {
          return _bad(
            req,
            'Couldn\'t write the backup: ${e.osError?.message ?? e.message}',
          );
        }
        return _send(req, 200, 'application/json', jsonEncode(backup));
      case '/api/backup/restore':
        final b = await _body(req);
        final path = b['path'];
        if (path is! String) return _bad(req, 'Which backup?');
        try {
          server.backups.stageRestore(path);
        } on ArgumentError catch (e) {
          return _bad(req, 'That backup can\'t be used: ${e.message}');
        } on SqliteException catch (e) {
          return _bad(req, 'That backup can\'t be read: ${e.message}');
        }
        return _ok(req);
      case '/api/backup/cancel_restore':
        server.backups.cancelRestore();
        return _ok(req);
      case '/api/mcp':
        final b = await _body(req);
        if (b['on'] is! bool) return _bad(req, 'On or off?');
        server.mcpKey.set(b['on'] as bool);
        return _send(req, 200, 'application/json', jsonEncode(_mcpInfo()));
      case '/api/lookup/musicbrainz':
        final b = await _body(req);
        final id = b['id'];
        if (id is! int) return _bad(req, 'Which song?');
        const who = 'MusicBrainz';
        final Map<String, Object?> out;
        try {
          out = await server.lookups.musicbrainz(id);
        } on ArgumentError catch (e) {
          return _bad(req, '${e.message}');
        } on LookupError catch (e) {
          return _bad(req, '$who is $e');
        } on SocketException {
          return _bad(req, 'Couldn\'t reach $who: is this computer online?');
        } on TimeoutException {
          return _bad(req, '$who didn\'t answer in time.');
        } on HandshakeException {
          return _bad(req, 'Couldn\'t reach $who securely.');
        } on FormatException {
          return _bad(req, '$who sent something unexpected.');
        }
        return _send(req, 200, 'application/json', jsonEncode(out));
      case '/api/lyrics':
        // A song's lyrics (5.1): kept ones, or looked up now (`fetch`), or
        // asked again (`force`). `ref` is `song:<id|uid>` or a file's path.
        final b = await _body(req);
        final db = server.home.catalogue.db;
        final ref = b['ref'];
        var id = ref is int
            ? ref
            : ref is String
            ? songIdForRef(db, ref)
            : null;
        // A file this catalogue hasn't heard of yet: the song by its name.
        if (id == null && b['title'] is String && b['artist'] is String) {
          final r = db.select(
            'SELECT id FROM songs WHERE title = ? COLLATE NOCASE '
            'AND artist = ? COLLATE NOCASE LIMIT 1',
            [b['title'], b['artist']],
          );
          if (r.isNotEmpty) id = r.first['id'] as int;
        }
        final s = id == null ? null : server.home.catalogue.song(id);
        if (id == null || s == null) {
          return _send(
            req,
            200,
            'application/json',
            jsonEncode({'song': null}),
          );
        }
        final head = {'id': id, 'title': s['title'], 'artist': s['artist']};
        try {
          final l = await server.lyrics.forSong(
            id,
            fetch: b['fetch'] != false,
            force: b['force'] == true,
          );
          return _send(
            req,
            200,
            'application/json',
            jsonEncode({'song': head, 'lyrics': l?.toJson(withLines: true)}),
          );
        } on LyricsLookupError catch (e) {
          return _send(
            req,
            200,
            'application/json',
            jsonEncode({
              'song': head,
              'lyrics': storedLyrics(db, id)?.toJson(withLines: true),
              'error': e.message,
            }),
          );
        }
      case '/api/lyrics/set':
        final b = await _body(req);
        final id = b['id'], text = b['text'], st = b['status'];
        if (id is! int || (text is! String && st != 'instrumental')) {
          return _bad(req, 'Which song, and what words?');
        }
        if (server.home.catalogue.song(id) == null) {
          return _bad(req, 'No such song');
        }
        final l = server.lyrics.set(
          id,
          text is String ? text : '',
          status: st is String ? st : null,
        );
        return _send(
          req,
          200,
          'application/json',
          jsonEncode({'lyrics': l.toJson(withLines: true)}),
        );
      case '/api/lyrics/library':
        final b = await _body(req);
        if (b['run'] == true) server.lyrics.startLibrary();
        if (b['run'] == false) server.lyrics.stopLibrary();
        return _send(
          req,
          200,
          'application/json',
          jsonEncode(server.lyrics.status()),
        );
      case '/api/lookup/use':
        final b = await _body(req);
        final id = b['id'], ch = b['changes'], src = b['source'];
        if (id is! int || ch is! Map || src is! String) {
          return _bad(req, 'Which song, and what to use?');
        }
        final Map<String, Object?> out;
        try {
          out = server.lookups.use(id, ch.cast<String, Object?>(), src);
          // A change here reaches the files, and the page.
          server.locations.changed();
        } on ArgumentError catch (e) {
          return _bad(req, '${e.message}');
        } on StateError catch (e) {
          return _bad(req, e.message);
        }
        return _send(req, 200, 'application/json', jsonEncode(out));
      case '/api/song/edit':
      case '/api/song/undo':
        final b = await _body(req);
        final id = b['id'];
        if (id is! int) return _bad(req, 'Which song?');
        final edit = path == '/api/song/edit';
        final changes = b['changes'], rev = b['rev'];
        if (edit && changes is! Map) return _bad(req, 'What changed?');
        if (!edit && rev is! int) return _bad(req, 'Which change?');
        final Map<String, Object?> out;
        try {
          if (edit) {
            out = {
              'rev': server.songPage.edit(
                id,
                (changes as Map).cast<String, Object?>(),
              ),
            };
          } else {
            final r = server.songPage.undo(id, rev as int);
            out = {'rev': r.rev, 'skipped': r.skipped};
          }
          // The files follow (only where tags are written).
          server.locations.projectSoon(after: const Duration(seconds: 1));
        } on ArgumentError catch (e) {
          return _bad(req, '${e.message}: ${e.invalidValue}');
        } on StateError catch (e) {
          return _bad(req, e.message);
        }
        return _send(req, 200, 'application/json', jsonEncode(out));
      case '/api/meta/song/batch':
        final b = await _body(req);
        final rawIds = b['ids'];
        final changes = b['changes'];
        if (rawIds is! List || changes is! Map) {
          return _bad(req, 'Missing ids or changes');
        }
        final ids = [
          for (final x in rawIds.take(500))
            if (x is int) x,
        ];
        if (ids.isEmpty) return _bad(req, 'Select at least one song');
        final Map<String, Object?> out;
        try {
          out = server.songPage.batchEdit(
            ids,
            changes.cast<String, Object?>(),
            renumber: b['renumber'] == true,
            startTrack: b['startTrack'] is int
                ? (b['startTrack'] as int).clamp(1, 9999)
                : 1,
          );
          server.locations.projectSoon(after: const Duration(seconds: 1));
        } on ArgumentError catch (e) {
          return _bad(req, '${e.message}: ${e.invalidValue}');
        } on StateError catch (e) {
          return _bad(req, e.message);
        }
        return _send(req, 200, 'application/json', jsonEncode(out));
      case '/api/meta/covers/search':
        final b = await _body(req);
        final album = '${b['album'] ?? ''}'.trim();
        final artist = '${b['artist'] ?? ''}'.trim();
        if (album.isEmpty) return _bad(req, 'Fill in an album name first');
        try {
          final opts = await server.lookups.coverOptions(
            album: album,
            artist: artist,
          );
          return _send(
            req,
            200,
            'application/json',
            jsonEncode({'options': opts}),
          );
        } on LookupError catch (e) {
          return _bad(req, e.message);
        }
      case '/api/meta/artwork':
        final b = await _body(req);
        final rawIds = b['songIds'];
        if (rawIds is! List) return _bad(req, 'Missing songIds');
        final songIds = [
          for (final x in rawIds.take(500))
            if (x is int) x,
        ];
        if (songIds.isEmpty) return _bad(req, 'Select at least one song');
        final remove = b['remove'] == true;
        final handle = b['blobHandle'] as String?;
        String? artKey;
        File? tmpCover;
        try {
          if (!remove) {
            final blob = handle == null ? null : server.blobs.get(handle);
            if (blob == null) return _bad(req, 'Missing cover image blob');
            artKey = await server.storeArtBytes(blob.bytes);
            if (artKey == null) return _bad(req, 'Image must be JPEG or PNG');
            server.home.tmp.createSync(recursive: true);
            tmpCover = File(
              '${server.home.tmp.path}/cov_${DateTime.now().microsecondsSinceEpoch}.jpg',
            )..writeAsBytesSync(blob.bytes);
          }
          final proj = projectSongsArtwork(
            server.home.catalogue,
            songIds,
            coverPath: tmpCover?.path,
            removeCover: remove,
          );
          final ph = List.filled(songIds.length, '?').join(',');
          final phonePaths = <String>[
            for (final r in server.home.catalogue.db.select(
              "SELECT f.path FROM files f JOIN locations l ON l.id = f.location_id "
              "WHERE f.song_id IN ($ph) AND l.kind = 'phone'",
              songIds,
            ))
              if (r['path'] is String && (r['path'] as String).isNotEmpty)
                r['path'] as String,
          ];
          final refs = [...phonePaths, for (final id in songIds) 'song:$id'];
          if (remove) {
            server.covers.forget(refs);
          } else if (artKey != null) {
            server.covers.remember(refs, artKey);
          }
          return _ok(req, {
            'key': artKey,
            'written': proj.written,
            'unsupported': proj.unsupported,
            'failed': proj.failed.length,
            if (proj.failed.isNotEmpty)
              'errors': proj.failed.entries
                  .take(10)
                  .map((e) => '${e.key}: ${e.value}')
                  .toList(),
            'phonePaths': phonePaths,
            'refs': refs,
          });
        } finally {
          if (tmpCover != null && tmpCover.existsSync()) {
            try {
              tmpCover.deleteSync();
            } catch (_) {}
          }
        }
      case '/api/road':
        // Where everything on the drawer's road sits, by the phone's own
        // geometry, and the phone's file of a song playing here ([ref]).
        final b = await _body(req);
        double side(Object? v) =>
            (v is num ? v.toDouble() : 0.0).clamp(0.0, 4000.0);
        int count(Object? v, int most) =>
            (v is num ? v.toInt() : 0).clamp(0, most);
        final w = side(b['w']), h = side(b['h']);
        final ref = b['ref'];
        return _send(
          req,
          200,
          'application/json',
          jsonEncode({
            if (w >= 160 && h >= 120)
              'road': SongRoad.lay(
                width: w,
                height: h,
                stops: count(b['stops'], 20),
                turns: count(b['turns'], 2),
                preview: count(b['preview'], 4),
              ).toJson(),
            if (ref is String) 'phone': server.where.phoneFileOf(ref),
          }),
        );
      case '/api/roadmap':
        // The Queue Roadmap from this catalogue (5.1), whoever plays.
        final b = await _body(req);
        Map<String, Object?>? row(Object? v) => v is Map && v['path'] is String
            ? {
                'path': v['path'],
                'title': v['title'],
                'artist': v['artist'],
                'autoplay': v['autoplay'] == true,
              }
            : null;
        final db = server.home.catalogue.db;
        final stamp = songGraphStamp(db);
        if (stamp != _graphStamp) {
          rebuildSongGraph(db);
          _graphStamp = stamp;
        }
        num n(Object? v, num d) => v is num ? v : d;
        return _send(
          req,
          200,
          'application/json',
          jsonEncode(
            songRoadmap(
              db,
              current: row(b['current']),
              upcoming: [
                for (final u in (b['upcoming'] as List?) ?? const []) ?row(u),
              ],
              distance: n(b['distance'], 0.35).toDouble().clamp(0, 1),
              maxNeighbors: n(b['maxNeighbors'], 16).toInt().clamp(0, 64),
              maxClusters: n(b['maxClusters'], 10).toInt().clamp(0, 30),
            ),
          ),
        );
      case '/api/play/keep':
        // The page's queue from the song playing on: songs only the phone
        // holds are fetched whole while it answers (MacPlayback.keepAhead).
        final b = await _body(req);
        server.playback.keepAhead(
          [
            for (final r in (b['refs'] as List?) ?? const [])
              if (r is String && r.isNotEmpty) r,
          ],
          can: {
            for (final c in (b['can'] as List?) ?? const [])
              if (c is String) c,
          },
        );
        return _send(
          req,
          200,
          'application/json',
          jsonEncode(server.playback.keepStatus),
        );
      case '/api/play/now':
        // What the page's player plays, for the phone (D2.9).
        final b = await _body(req);
        final now = b['now'];
        server.pagePlayer.report(
          now is Map ? now.cast<String, Object?>() : null,
        );
        return _send(req, 200, 'application/json', '{"ok":true}');
      case '/api/play/played':
        final b = await _body(req);
        final ref = b['ref'], secs = b['seconds'], dur = b['dur'];
        if (ref is! String || secs is! num) return _bad(req, 'Which song?');
        final src = b['source'];
        return _send(
          req,
          200,
          'application/json',
          jsonEncode({
            'event': server.playback.played(
              ref,
              seconds: secs.toDouble(),
              dur: dur is num ? dur / 1000 : null,
              source: src is String && src.length < 20 ? src : 'you',
            ),
          }),
        );
      case '/api/play/resolve':
        final b = await _body(req);
        final refs = b['refs'];
        if (refs is! List) return _bad(req, 'Missing refs');
        return _send(
          req,
          200,
          'application/json',
          jsonEncode({
            'items': server.playback.resolve(
              [
                for (final r in refs.take(1000))
                  if (r is String && r.isNotEmpty) r,
              ],
              {
                for (final c in (b['can'] as List?) ?? const [])
                  if (c is String) c,
              },
            ),
          }),
        );
      case '/api/catalogue/proposal':
        final b = await _body(req);
        final ids = b['ids'];
        if (ids is! List || ids.any((i) => i is! int) || b['accept'] is! bool) {
          return _bad(req, 'Missing ids');
        }
        final int settled;
        try {
          settled = server.locations.settle(
            ids.cast<int>(),
            accept: b['accept'] as bool,
            appliedThere: b['applied_there'] == true,
          );
        } on StateError catch (e) {
          return _bad(req, e.message);
        }
        return _ok(req, {'settled': settled});
      case '/api/login-item':
        final b = await _body(req);
        await HostOs.current.setLoginItem(b['on'] == true);
        server.note(
          b['on'] == true ? 'Will start at login' : 'Won\'t start at login',
        );
        return _ok(req);
      // ── the page's own chooser (5.0 A5) ──
      case '/api/fs/list':
        final b = await _body(req);
        return _ok(
          req,
          browse(
            b['path'] as String?,
            files: b['files'] == true,
            ext: [for (final e in (b['ext'] as List?) ?? const []) '$e'],
          ),
        );
      case '/api/choose-receive-dir':
        final b = await _body(req);
        final d = existingFolder(b['path']);
        if (d == null) return _bad(req, 'There is no folder there');
        server.settings.set('receive_dir', d);
        server.note('Tracks from the phone now go to $d');
        return _ok(req, {'path': d});
      case '/api/choose-send':
        final b = await _body(req);
        // Audio only, as the chooser shows.
        final picked = [
          for (final x in (b['paths'] as List?) ?? const [])
            if (existingFile(x) case final f?)
              if (sendableAudio.contains(f.split('.').last.toLowerCase())) f,
        ];
        if (picked.isNotEmpty) {
          unawaited(
            server.queueTracks(
              [
                for (final p in picked) {'path': p},
              ],
              quality: '${b['quality'] ?? server.settings.quality}',
              precomputeDsp: b['dsp'] != false,
            ),
          );
        }
        return _ok(req, {'queued': picked.length});
      // ── phone app updates ──
      case '/api/update/choose':
        final b = await _body(req);
        final apk = existingFile(b['path']);
        if (apk == null) return _bad(req, 'There is no file there');
        return await _publish(req, apk);
      case '/api/update/upload':
        final tmp = File('${server.home.tmp.path}/upload_${pid}.apk');
        try {
          await saveStream(req, tmp);
          return await _publish(
            req,
            tmp.path,
            name: req.uri.queryParameters['name'],
            source: 'dropped on the page',
          );
        } finally {
          try {
            tmp.deleteSync();
          } catch (_) {}
        }
      case '/api/update/publish':
        // `maian publish`: a path on this Mac.
        final b = await _body(req);
        final path = '${b['path'] ?? ''}';
        if (!path.startsWith('/') || !File(path).existsSync()) {
          return _send(
            req,
            400,
            'application/json',
            '{"error":"No such file"}',
          );
        }
        return await _publish(req, path, source: 'maian publish');
      case '/api/update/resend':
        final b = await _body(req);
        try {
          server.updates.resend(target: '${b['target'] ?? 'app'}');
        } on FormatException catch (e) {
          return _send(
            req,
            400,
            'application/json',
            jsonEncode({'error': e.message}),
          );
        }
        return _ok(req);
      case '/api/update/withdraw':
        final b = await _body(req);
        server.updates.withdraw(target: '${b['target'] ?? 'app'}');
        return _ok(req);
      case '/api/update/auto':
        final b = await _body(req);
        server.updates.setAuto(b['on'] == true);
        return _ok(req);
      case '/api/update/watch-dir':
        final b = await _body(req);
        if (b['clear'] == true) {
          server.updates.setWatchDir(null);
          return _ok(req);
        }
        final d = existingFolder(b['path']);
        if (d == null) return _bad(req, 'There is no folder there');
        server.updates.setWatchDir(d);
        return _ok(req, {'path': d});
      case '/api/update/engine-watch-dir':
        final b = await _body(req);
        if (b['clear'] == true) {
          server.updates.setEngineWatchDir(null);
          return _ok(req);
        }
        final d = existingFolder(b['path']);
        if (d == null) return _bad(req, 'There is no folder there');
        server.updates.setEngineWatchDir(d);
        return _ok(req, {'path': d});
      // ── release notes ──
      case '/api/update/draft-notes':
        final b = await _body(req);
        server.updates.setDraftNotes('${b['text'] ?? ''}');
        return _ok(req);
      case '/api/update/notes':
        final b = await _body(req);
        try {
          server.updates.setNotes('${b['text'] ?? ''}');
        } on FormatException catch (e) {
          return _bad(req, e.message);
        }
        return _ok(req);
      case '/api/update/git-notes':
        final String notes;
        try {
          notes = await server.builder.gitNotes();
        } on FormatException catch (e) {
          return _bad(req, e.message);
        }
        return _ok(req, {'text': notes});
      // ── problem reports ──
      case '/api/report/text':
        final b = await _body(req);
        final t = server.reports.textOf('${b['id']}');
        if (t == null) return _bad(req, 'Unknown report', 404);
        return _ok(req, {'text': t});
      case '/api/report/reveal':
        final b = await _body(req);
        final p = server.reports.pathOf('${b['id']}');
        if (p == null) return _bad(req, 'Unknown report', 404);
        await HostOs.current.reveal(p);
        return _ok(req);
      case '/api/report/delete':
        final b = await _body(req);
        server.reports.delete('${b['id']}');
        server.changed();
        return _ok(req);
      case '/api/report/clear':
        server.reports.clear();
        server.changed();
        return _ok(req);
      case '/api/downloads/history/remove':
        final b = await _body(req);
        server.removeDownloadHistory('${b['id'] ?? ''}');
        return _ok(req);
      case '/api/downloads/history/clear':
        server.clearDownloadHistory();
        return _ok(req);
      case '/api/mac/refresh':
        server.refreshMac();
        return _ok(req);
      case '/api/phone/refresh':
        return _ok(req, {'asked': server.refreshPhone()});
      case '/api/report/seen':
        server.reports.markSeen();
        server.changed();
        return _ok(req);
      // ── background services ──
      case '/api/service':
        final b = await _body(req);
        try {
          await server.setService('${b['name']}', b['on'] == true);
        } on FormatException catch (e) {
          return _send(
            req,
            400,
            'application/json',
            jsonEncode({'error': e.message}),
          );
        }
        return _ok(req);
      // ── building the phone app ──
      case '/api/build/start':
        if (server.builder.running) return _ok(req, {'started': false});
        final sb = await _body(req);
        unawaited(
          server.builder
              .build(bumpNow: sb['bump'] is bool ? sb['bump'] as bool : null)
              .then((_) {
                final b = server.builder;
                if (b.phase == 'done') {
                  server.notify(
                    'Phone app built',
                    '${b.built} is offered to the phone',
                  );
                } else if (b.phase == 'failed') {
                  server.notify('Build failed', b.error);
                }
              }),
        );
        return _ok(req, {'started': true});
      case '/api/build/cancel':
        server.builder.cancel();
        return _ok(req);
      case '/api/build/option':
        final b = await _body(req);
        try {
          server.builder.setOption('${b['name']}', b['on'] == true);
        } on FormatException catch (e) {
          return _send(
            req,
            400,
            'application/json',
            jsonEncode({'error': e.message}),
          );
        }
        return _ok(req);
      case '/api/build/project':
        final d = existingFolder((await _body(req))['path']);
        if (d == null) return _bad(req, 'There is no folder there');
        if (!File('$d/pubspec.yaml').existsSync()) {
          return _send(
            req,
            400,
            'application/json',
            jsonEncode({'error': 'No pubspec.yaml in $d'}),
          );
        }
        server.builder.setProject(d);
        server.note('Builds come from $d');
        return _ok(req, {'path': d});
      case '/api/update/reveal':
        final b = await _body(req);
        final slot = server.updates.slot('${b['target'] ?? 'app'}');
        if (slot.current == null) return _ok(req);
        await HostOs.current.reveal(slot.apk.path);
        return _ok(req);
      case '/api/send':
        final b = await _body(req);
        final paths = [
          for (final p in (b['paths'] as List? ?? const []))
            if (p is String && p.startsWith('/')) p,
        ];
        final missing = [
          for (final p in paths)
            if (!File(p).existsSync()) p,
        ];
        if (paths.isEmpty || missing.isNotEmpty) {
          return _send(
            req,
            400,
            'application/json',
            jsonEncode({
              'error': paths.isEmpty
                  ? 'No files'
                  : 'Not found: ${missing.join(', ')}',
            }),
          );
        }
        final quality = '${b['quality'] ?? server.settings.quality}';
        final dsp = b['dsp'] != false;
        if (b['wait'] == true) {
          final q = await server.queueTracks(
            [
              for (final p in paths) {'path': p},
            ],
            quality: quality,
            precomputeDsp: dsp,
          );
          return _ok(req, {'queued': q.length});
        }
        // The page watches progress over the event stream.
        unawaited(
          server.queueTracks(
            [
              for (final p in paths) {'path': p},
            ],
            quality: quality,
            precomputeDsp: dsp,
          ),
        );
        return _ok(req, {'queued': paths.length});
    }
    return _send(req, 404, 'application/json', '{"error":"Not found"}');
  }

  Future<void> _publish(
    HttpRequest req,
    String path, {
    String? name,
    String source = 'chosen',
  }) async {
    final Map<String, Object?> meta;
    try {
      meta = await server.updates.publish(path, source: source);
      if (name != null && name.isNotEmpty) meta['file_name'] = _cleanName(name);
    } on FormatException catch (e) {
      return _send(
        req,
        400,
        'application/json',
        jsonEncode({
          'error': e is EngineKeyError
              ? e.message
              : 'Not an Android app: ${e.message}',
        }),
      );
    }
    return _ok(req, {'update': meta});
  }

  /// A file dropped on the page: the browser can't give us its path, so it
  /// sends the bytes, and we keep them in the outbox until the phone has them.
  Future<void> _upload(HttpRequest req) async {
    var name = _cleanName(req.uri.queryParameters['name'] ?? '');
    if (name.isEmpty) name = 'track';
    var dest = File('${server.home.outbox.path}/$name');
    var n = 2;
    while (dest.existsSync()) {
      final dot = name.lastIndexOf('.');
      final stem = dot <= 0 ? name : name.substring(0, dot);
      final ext = dot <= 0 ? '' : name.substring(dot);
      dest = File('${server.home.outbox.path}/$stem ($n)$ext');
      n++;
    }
    await saveStream(req, dest);
    return _ok(req, {'path': dest.path});
  }

  String _cleanName(String s) {
    final base = s.split('/').last;
    final c = cleanFilename(base);
    return isPlainName(c) ? c : '';
  }

  /// The event stream's keep-alive (comments the page ignores).
  Duration eventPing = const Duration(seconds: 15);

  Future<void> _events(HttpRequest req) async {
    // The socket is taken over after the headers: a page that goes away is
    // noticed at once by its socket closing. (Through HttpResponse a flush
    // to a closed page never finished, so nothing noticed, and every closed
    // page left a stream behind, building snapshots for no one.)
    final r = req.response
      ..statusCode = 200
      ..headers.set('content-type', 'text/event-stream; charset=utf-8')
      ..headers.set('cache-control', 'no-store')
      ..headers.chunkedTransferEncoding = false
      ..headers.persistentConnection = false;
    final Socket sock;
    try {
      sock = await r.detachSocket(writeHeaders: true);
    } catch (e) {
      log?.call('Event stream failed: $e');
      return;
    }
    _streams.add(sock);
    var closed = false;
    final gone = Completer<void>();
    void end() {
      closed = true;
      if (!gone.isCompleted) gone.complete();
    }

    sock.listen(
      (_) {},
      onDone: end,
      onError: (_) => end(),
      cancelOnError: true,
    );
    Timer? debounce;
    // One write at a time.
    var chain = Future<void>.value();
    var lastSnap = '';
    Future<void> send(Future<String?> Function() text) =>
        chain = chain.then((_) async {
          if (closed) return;
          try {
            final t = await text();
            if (closed || t == null) return;
            sock.add(utf8.encode(t));
            await sock.flush();
          } catch (e) {
            log?.call('Event stream ended: $e');
            end();
          }
        });
    // Unchanged snapshots aren't sent again.
    Future<String?> snapshot() async {
      final snap = jsonEncode(await server.snapshot());
      if (snap == lastSnap) return null;
      lastSnap = snap;
      return 'data: $snap\n\n';
    }

    var preparing = false, refreshAgain = false;
    Future<void> push({bool first = false}) async {
      if (preparing) {
        refreshAgain = true;
        return;
      }
      preparing = true;
      try {
        do {
          refreshAgain = false;
          if (first) {
            // The first frame initializes the page before any commands.
            await send(snapshot);
            first = false;
          } else {
            // Disk or network probes may take time. Keep the socket free
            // for player and RPC frames while this snapshot is prepared.
            final frame = await snapshot();
            if (!closed && frame != null) await send(() async => frame);
          }
        } while (refreshAgain && !closed);
      } catch (e) {
        log?.call('Event stream ended: $e');
        end();
      } finally {
        preparing = false;
      }
    }

    final sub = server.changes.stream.listen((_) {
      // Coalesce bursts (an offload fires several changes a second).
      debounce ??= Timer(const Duration(milliseconds: 250), () {
        debounce = null;
        push();
      });
    });
    final rpcSub = server.rpcEvents.listen((ev) {
      unawaited(send(() async => 'event: rpc\ndata: ${jsonEncode(ev)}\n\n'));
    });
    final keepAlive = Timer.periodic(
      eventPing,
      (_) => send(() async => ': ping\n\n'),
    );
    // A device that left without closing its page: 60 s, not the system's
    // 15 minutes, or its page would keep this computer's Companion running.
    if (Platform.isLinux && !sock.remoteAddress.isLoopback) {
      try {
        sock.setRawOption(
          RawSocketOption.fromInt(RawSocketOption.levelTcp, 18, 60000),
        );
      } catch (_) {}
    }
    server.pageOpened();
    // The phone's Plays on reaches the page's player through here (D2.9);
    // a server plays nothing, so its pages take no commands.
    final leave = server.role == DeviceRole.server
        ? null
        : server.pagePlayer.attach(
            (cmd) => unawaited(
              send(() async => 'event: player\ndata: ${jsonEncode(cmd)}\n\n'),
            ),
          );
    unawaited(push(first: true));
    await gone.future;
    leave?.call();
    server.pageClosed();
    keepAlive.cancel();
    debounce?.cancel();
    await sub.cancel();
    await rpcSub.cancel();
    _streams.remove(sock);
    sock.destroy();
  }

  /// A login from the page, completed with what the page doesn't ask for:
  /// Soulseek keeps the port and upload slots it had (else the usual ones).
  Map<String, Object?> _completeLogin(String source, Object? login) {
    if (login is! Map) throw const FormatException('Invalid login');
    final had = server.downloadCredentials.read(source) ?? const {};
    final out = switch (source) {
      _ => <String, Object?>{
        'username': '${login['username'] ?? ''}'.trim(),
        'password': '${login['password'] ?? ''}',
        'listen_port': had['listen_port'] ?? 50300,
        'upload_slots_wifi': had['upload_slots_wifi'] ?? 3,
        'upload_slots_cellular': had['upload_slots_cellular'] ?? 1,
      },
    };
    if (parseProviderCredentials(source, out) == null) {
      throw const FormatException('Invalid login');
    }
    return out;
  }
}

/// Drop a connection whose response can no longer be completed, so the
/// client sees an error instead of waiting forever.
void abortResponse(HttpRequest req) {
  try {
    req.response
        .detachSocket(writeHeaders: false)
        .then((s) => s.destroy(), onError: (_) {});
  } catch (_) {}
}

/// Open [url] in the default browser.
Future<void> openBrowser(String url) => HostOs.current.open(url);

/// `http://<address>:<port>` on each network this computer is on, VPNs
/// left out: where another device opens the page.
Future<List<String>> pageUrls(int port) async => [
  for (final i in await HostOs.current.interfaces() ?? const <Iface>[])
    if (!i.vpn) 'http://${i.ip}:$port',
];
