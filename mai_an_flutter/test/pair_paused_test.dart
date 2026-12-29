import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/companion_client.dart';

/// Too many wrong PINs: the computer says how long pairing is paused, and
/// the phone passes that on.
void main() {
  test('a paused computer says for how long', () async {
    const said =
        'Too many wrong PINs. Pairing opens again in 4 minutes, or at '
        'once with a new PIN from the computer.';
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    server.listen((r) async {
      await r.drain<void>();
      r.response
        ..statusCode = 429
        ..headers.contentType = ContentType.json
        ..write('{"error": "$said"}');
      await r.response.close();
    });
    await expectLater(
      CompanionClient('127.0.0.1', port: server.port).pair('0000'),
      throwsA(
        isA<CompanionHttpError>()
            .having((e) => e.status, 'status', 429)
            .having((e) => e.message, 'message', said),
      ),
    );
  });
}
