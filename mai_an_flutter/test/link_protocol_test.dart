// The phone ↔ Mac link protocol (lib/sync/link_protocol.dart): which Macs
// this app works with, and that a mismatch stops everything but the
// update path.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/link_protocol.dart';

void main() {
  group('linkMismatch', () {
    test('a computer that says nothing is protocol 1: too old since 4.5', () {
      expect(linkMismatch({'status': 'ok'}), contains('too old'));
    });

    test('the same protocol works', () {
      expect(
        linkMismatch({'link': kLinkProtocol, 'min_phone_link': kLinkProtocol}),
        isNull,
      );
    });

    test(
      'a computer older than this app supports asks to update the computer',
      () {
        final m = linkMismatch({
          'link': kMinMacLink - 1,
          'companion_version': '2.9.0',
        });
        expect(m, contains('Mai An Companion (2.9.0) is too old'));
      },
    );

    test('a computer that needs a newer phone asks to update the phone', () {
      final m = linkMismatch({
        'link': kLinkProtocol,
        'min_phone_link': kLinkProtocol + 1,
      });
      expect(m, contains('This app is too old'));
    });
  });

  group('CompanionClient', () {
    late HttpServer server;
    final seen = <String>[];
    final linkHeaders = <String?>[];
    var minPhone = 1;

    setUp(() async {
      seen.clear();
      linkHeaders.clear();
      minPhone = 1;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        seen.add(req.uri.path);
        linkHeaders.add(req.headers.value('x-link-protocol'));
        await req.drain<void>();
        final body = req.uri.path == '/api/v1/ping'
            ? {
                'status': 'ok',
                'authorized': true,
                'link': kLinkProtocol,
                'min_phone_link': minPhone,
              }
            : {'transfers': <Object>[]};
        req.response
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(body));
        await req.response.close();
      });
    });

    tearDown(() => server.close(force: true));

    CompanionClient client() =>
        CompanionClient('127.0.0.1', port: server.port, authToken: 't');

    test('every request says which protocol this app speaks', () async {
      final c = client();
      await c.ping();
      await c.getPendingTransfers();
      expect(linkHeaders, everyElement('$kLinkProtocol'));
      expect(c.linkBlocked, isNull);
    });

    test(
      'a mismatch keeps ping and updates, refuses the rest locally',
      () async {
        minPhone = kLinkProtocol + 1;
        final c = client();
        await c.ping();
        expect(c.linkBlocked, contains('too old'));
        await expectLater(
          c.getPendingTransfers(),
          throwsA(isA<CompanionLinkMismatch>()),
        );
        await expectLater(
          c.syncCall('hello', {'device': 'x'}),
          throwsA(isA<CompanionLinkMismatch>()),
        );
        // Never sent: the Mac only saw the pings.
        await c.ping();
        expect(seen, ['/api/v1/ping', '/api/v1/ping']);
      },
    );

    test('fixed on the next ping once the versions agree', () async {
      minPhone = kLinkProtocol + 1;
      final c = client();
      await c.ping();
      expect(c.linkBlocked, isNotNull);
      minPhone = 1;
      await c.ping();
      expect(c.linkBlocked, isNull);
      await c.getPendingTransfers();
      expect(seen.last, '/api/v1/transfers/pending');
    });
  });
}
