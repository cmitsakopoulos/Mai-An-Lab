// The phone's calls to the computer's player (5.0 D2.9).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/companion_client.dart';

void main() {
  test(
    'the client: the computer\'s player, its refusal in its words',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final got = <Object?>[];
      server.listen((req) async {
        final body = await utf8.decodeStream(req);
        got.add('${req.method} ${req.uri.path}');
        if (body.isNotEmpty) got.add(jsonDecode(body));
        final refuse = body.contains('toggle');
        req.response
          ..statusCode = refuse ? 409 : 200
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode(
              refuse
                  ? {'error': 'Open Mai An on Studio Mac to play there'}
                  : {'open': true, 'now': null, 'role': 'companion'},
            ),
          );
        await req.response.close();
      });
      final c = CompanionClient('127.0.0.1', port: server.port, authToken: 't');
      expect((await c.getPlayer())['open'], true);
      await c.sendPlayer({'op': 'next'});
      await expectLater(
        c.sendPlayer({'op': 'toggle'}),
        throwsA(
          isA<ComputerPlayerRefused>().having(
            (e) => e.message,
            'message',
            'Open Mai An on Studio Mac to play there',
          ),
        ),
      );
      expect(got.take(3), [
        'GET /api/v1/player',
        'POST /api/v1/player',
        {'op': 'next'},
      ]);
    },
  );
}
