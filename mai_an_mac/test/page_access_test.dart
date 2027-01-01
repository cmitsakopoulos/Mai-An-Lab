// The page from another device (5.0 B2): codes and sessions, and the page
// on the phone port behind its sign-in.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:test/test.dart';

import '../src/home.dart';
import '../src/page_access.dart';
import '../src/server.dart';
import '../src/ui_server.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('page_access'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('PageAccess', () {
    late DateTime now;
    PageAccess make() => PageAccess(
      File('${tmp.path}/s.json'),
      clock: () => now,
      random: Random(1),
    );
    setUp(() => now = DateTime.utc(2026, 12, 7, 12));

    test('a code works once, typed any way', () {
      final a = make();
      final code = a.newCode();
      expect(code, matches(RegExp(r'^[A-HJ-NP-Z]{8}$')));
      final typed =
          '${code.substring(0, 4).toLowerCase()}-${code.substring(4)}';
      final token = a.redeem(
        typed,
        name: 'Mozilla/5.0 (X11; Linux) Firefox/130',
      );
      expect(token, isNotNull);
      expect(a.check(token), isTrue);
      expect(a.redeem(code), isNull, reason: 'used');
      expect(a.sessions().single['name'], 'Firefox on Linux');
    });

    test('codes end after five minutes; five at most', () {
      final a = make();
      final old = a.newCode();
      now = now.add(const Duration(minutes: 6));
      expect(a.redeem(old), isNull);
      final codes = [for (var i = 0; i < 6; i++) a.newCode()];
      expect(a.redeem(codes.first), isNull, reason: 'the sixth dropped it');
      expect(a.redeem(codes.last), isNotNull);
    });

    test('twenty wrong codes drop every open code', () {
      final a = make();
      final code = a.newCode();
      for (var i = 0; i < 20; i++) {
        expect(a.redeem('WRONGONE'), isNull);
      }
      expect(a.redeem(code), isNull);
    });

    test('only hashes on disk; sessions survive a restart, end unused', () {
      final a = make();
      final token = a.redeem(a.newCode())!;
      final disk = File('${tmp.path}/s.json').readAsStringSync();
      expect(disk, isNot(contains(token)));
      if (!Platform.isWindows) {
        expect(
          File('${tmp.path}/s.json').statSync().mode & 0x3f,
          0,
          reason: 'this user only',
        );
      }
      final b = make();
      expect(b.check(token), isTrue);
      expect(b.check('nope'), isFalse);
      now = now.add(const Duration(days: 31));
      expect(b.check(token), isFalse);
      expect(b.sessions(), isEmpty);
    });

    test('sign out one, or all', () {
      final a = make();
      final t1 = a.redeem(a.newCode())!;
      final t2 = a.redeem(a.newCode())!;
      a.signOut(PageAccess.idOf(t1)!);
      expect(a.check(t1), isFalse);
      expect(a.check(t2), isTrue);
      a.signOut('short');
      expect(a.check(t2), isTrue);
      a.signOutAll();
      expect(a.check(t2), isFalse);
    });
  });

  group('on the phone port', () {
    late CompanionServer srv;
    late UiServer ui;
    late HttpClient c;

    Future<CompanionServer> start({required bool headless}) async {
      final home = MaiAnHome('${tmp.path}/home');
      final settings = Settings.load(home)..set('receive_dir', '${tmp.path}/r');
      srv = CompanionServer(
        home: home,
        settings: settings,
        port: 0,
        pin: '4821',
        deviceName: 'Server',
        trustLoopback: false,
        beaconUdpPort: 0,
        beaconTargets: const [],
        headless: headless,
      )..notifier = (_, _) {};
      await srv.start();
      addTearDown(srv.stop);
      ui = UiServer(srv, port: 0);
      await ui.start();
      addTearDown(ui.stop);
      c = HttpClient();
      addTearDown(() => c.close(force: true));
      return srv;
    }

    Future<(int, String, HttpClientResponse)> call(
      int port,
      String method,
      String path, {
      Map<String, String> headers = const {},
      Object? body,
    }) async {
      final r = await c.openUrl(
        method,
        Uri.parse('http://127.0.0.1:$port$path'),
      );
      r.followRedirects = false;
      headers.forEach(r.headers.set);
      if (body != null) {
        final b = utf8.encode(body is String ? body : jsonEncode(body));
        r.headers.contentLength = b.length;
        r.add(b);
      }
      final resp = await r.close();
      return (resp.statusCode, await utf8.decodeStream(resp), resp);
    }

    Future<String> localCode() async {
      final (status, body, _) = await call(
        ui.port,
        'POST',
        '/api/page/code',
        headers: {'x-maian': '1'},
      );
      expect(status, 200, reason: body);
      return (jsonDecode(body) as Map)['code'] as String;
    }

    test('closed off a server until switched on', () async {
      await start(headless: false);
      expect(ui.remoteOn, isFalse);
      final (status, _, _) = await call(srv.port, 'GET', '/');
      expect(status, 404);
      final (s2, b2, _) = await call(
        ui.port,
        'POST',
        '/api/page/remote',
        headers: {'x-maian': '1'},
        body: {'on': true},
      );
      expect(s2, 200);
      expect((jsonDecode(b2) as Map)['on'], isTrue);
      final (s3, b3, _) = await call(srv.port, 'GET', '/');
      expect(s3, 200);
      expect(b3, contains('Sign-in code'));
    });

    test('signs in with a code, then works as the page', () async {
      await start(headless: true);
      final p = srv.port;
      final (s0, b0, r0) = await call(p, 'GET', '/');
      expect(s0, 200);
      expect(b0, contains('Sign-in code'));
      expect(b0, isNot(contains('<script')));
      expect(r0.headers.value('content-security-policy'), contains("'none'"));
      expect((await call(p, 'GET', '/api/state')).$1, 401);
      expect((await call(p, 'GET', '/app.js')).$1, 401);
      expect((await call(p, 'GET', '/signin?code=ABCDEFGH')).$1, 401);

      // The phone's own API is unchanged beside it.
      final (sp, bp, _) = await call(p, 'GET', '/api/v1/ping');
      expect(sp, 200, reason: bp);

      final code = await localCode();
      final (s1, _, r1) = await call(p, 'GET', '/signin?code=$code');
      expect(s1, 303);
      final cookie = r1.headers.value('set-cookie')!;
      expect(cookie, contains('HttpOnly'));
      expect(cookie, contains('SameSite=Strict'));
      final jar = {'cookie': cookie.split(';').first};
      expect(
        (await call(p, 'GET', '/signin?code=$code')).$1,
        401,
        reason: 'used',
      );

      final (s2, b2, _) = await call(p, 'GET', '/', headers: jar);
      expect(s2, 200);
      expect(b2, contains('maian-remote'));
      final (s3, b3, _) = await call(p, 'GET', '/api/state', headers: jar);
      expect(s3, 200);
      expect((jsonDecode(b3) as Map)['page'], containsPair('on', true));
      final (s4, b4, _) = await call(p, 'GET', '/api/page', headers: jar);
      expect(s4, 200);
      final info = jsonDecode(b4) as Map;
      expect(
        info['mine'],
        PageAccess.idOf(cookie.split(';').first.split('=')[1]),
      );
      expect((info['sessions'] as List).single['id'], info['mine']);

      // POSTs: x-maian and the page's own origin.
      final origin = 'http://127.0.0.1:$p';
      final post = {...jar, 'x-maian': '1', 'content-type': 'application/json'};
      expect(
        (await call(p, 'POST', '/api/page/code', headers: post)).$1,
        403,
        reason: 'no Origin',
      );
      expect(
        (await call(
          p,
          'POST',
          '/api/page/code',
          headers: {...post, 'origin': 'http://evil.example'},
        )).$1,
        403,
      );
      expect(
        (await call(
          p,
          'POST',
          '/api/page/code',
          headers: {...jar, 'origin': origin},
        )).$1,
        403,
        reason: 'no x-maian',
      );
      final (s5, b5, _) = await call(
        p,
        'POST',
        '/api/page/code',
        headers: {...post, 'origin': origin},
      );
      expect(s5, 200, reason: b5);

      // What only this computer may do.
      expect(
        (await call(
          p,
          'POST',
          '/api/quit',
          headers: {...post, 'origin': origin},
        )).$1,
        403,
      );
      expect((await call(p, 'POST', '/mcp', headers: jar)).$1, 403);

      // The local page still wants its own Host.
      expect(
        (await call(
          ui.port,
          'GET',
          '/api/state',
          headers: {'host': 'evil.example'},
        )).$1,
        403,
      );

      // Signed out from the computer: the cookie stops working.
      final (s6, _, _) = await call(
        ui.port,
        'POST',
        '/api/page/signout',
        headers: {'x-maian': '1'},
        body: {'all': true},
      );
      expect(s6, 200);
      expect((await call(p, 'GET', '/api/state', headers: jar)).$1, 401);
    });

    test('the sign-in form posts the code', () async {
      await start(headless: true);
      final code = await localCode();
      final (s, _, r) = await call(
        srv.port,
        'POST',
        '/signin',
        headers: {'content-type': 'application/x-www-form-urlencoded'},
        body: 'code=${code.substring(0, 4)}+${code.substring(4)}',
      );
      expect(s, 303);
      expect(r.headers.value('set-cookie'), contains(PageAccess.cookieName));
    });

    test('a paired phone gets a code', () async {
      await start(headless: true);
      Future<Map> ask(String? token) async {
        final (s, b, _) = await call(
          srv.port,
          'POST',
          '/api/v1/page/code',
          headers: {
            'x-link-protocol': '99',
            'authorization': ?(token == null ? null : 'Bearer $token'),
          },
        );
        return {'status': s, ...jsonDecode(b) as Map};
      }

      expect((await ask(null))['status'], 401);
      final r = await ask(srv.token);
      expect(r['on'], isTrue);
      final (_, only, _) = await call(
        srv.port,
        'POST',
        '/api/v1/page/code?ask=1',
        headers: {
          'x-link-protocol': '99',
          'authorization': 'Bearer ${srv.token}',
        },
      );
      expect(jsonDecode(only), {'on': true}, reason: 'asking makes no code');
      final (s, _, _) = await call(
        srv.port,
        'GET',
        '/signin?code=${r['code']}',
      );
      expect(s, 303);
    });
  });
}
