// The friend endpoint (Friends F0) through the real library: two endpoints
// with their own keys, the gate letting only friends in, a request and its
// reply crossing, and a stranger refused.
//
// Needs the built library (maian_p2p/build.sh --mac) and the internet
// (n0's discovery and relays), so it runs only with MAIAN_P2P_TEST=1.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/friend_link.dart';
import 'package:mai_an_lab/sync/p2p_link.dart';

import 'support/p2p_test_library.dart';

void main() {
  final skip = p2pTestSkip(needsInternet: true);

  test(
    'friends reach each other and strangers do not',
    () async {
      final p2p = P2pLib.open([p2pTestLibrary])!;
      final lib = FriendLib.of(p2p)!;
      String secret() => p2p.keygen()['secret']! as String;

      final a = await lib.start(secret: secret());
      final b = await lib.start(secret: secret());
      final stranger = await lib.start(secret: secret());
      addTearDown(() async {
        await a.stop();
        await b.stop();
        await stranger.stop();
      });

      final seen = <String>[];
      a.serve((peer, body) async {
        seen.add(peer);
        return utf8.encode('got ${utf8.decode(body)}');
      });

      a.set({
        'allow': [b.id],
        'open': false,
      });
      final r = await b.request(a.id, utf8.encode('hi'));
      expect(utf8.decode(r), 'got hi');
      expect(seen, [b.id]);

      await expectLater(
        stranger.request(
          a.id,
          utf8.encode('hi'),
          timeout: const Duration(seconds: 8),
        ),
        throwsA(isA<P2pError>()),
      );
      expect(seen, [b.id]);

      // Removing the friend cuts them off.
      a.set({'allow': <String>[], 'open': false});
      await expectLater(
        b.request(
          a.id,
          utf8.encode('again'),
          timeout: const Duration(seconds: 8),
        ),
        throwsA(isA<P2pError>()),
      );
      expect(a.status()['stopped'], isNot(true));
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
