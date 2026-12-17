// Build 44 review, blocker 1: the remote link's once-per-engine sweep
// (maian_p2p_stop_all) must leave the friend endpoint running, and an
// endpoint the library dropped anyway must say so instead of wedging.
import 'dart:ffi';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/friend_link.dart';
import 'package:mai_an_lab/sync/p2p_link.dart';

import 'support/p2p_test_library.dart';

// A relay nobody runs: nothing here needs the network.
const _relay = 'http://127.0.0.1:9';

void main() {
  late P2pLib p2p;
  late FriendLib lib;

  setUp(() {
    p2p = P2pLib.open([p2pTestLibrary])!;
    lib = FriendLib.of(p2p)!;
  });

  Future<FriendEndpoint> start() async {
    final ep = await lib.start(
      secret: p2p.keygen()['secret'] as String,
      relay: _relay,
      relayOnly: false,
    );
    ep.serve((peer, body) async => body);
    addTearDown(ep.stop);
    return ep;
  }

  test(
    'the remote link\'s sweep leaves the friend endpoint running',
    () async {
      final ep = await start();
      await p2p.stopAll();
      // Give the serve loop the chance to see a stop, if there were one.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(ep.stopped, isFalse);
      expect(ep.status().containsKey('error'), isFalse);
      ep.set({'allow': <String>[], 'open': true});
      await ep.networkChanged();
      expect(ep.stopped, isFalse);
    },
    skip: p2pTestSkip(),
  );

  test('an endpoint dropped underneath reports stopped', () async {
    final ep = await start();
    final stop = DynamicLibrary.open(p2pTestLibrary)
        .lookupFunction<Int32 Function(Int64), int Function(int)>(
          'maian_friends_stop',
        );
    expect(stop(ep.handle), 0);
    for (var i = 0; i < 100 && !ep.stopped; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(ep.stopped, isTrue, reason: 'the serve loop saw it');
    expect(
      () => ep.set({'allow': <String>[], 'open': false}),
      throwsA(isA<FriendHandleLost>()),
    );
    await expectLater(
      ep.request(p2p.keygen()['id'] as String, [1]),
      throwsA(isA<FriendHandleLost>()),
    );
  }, skip: p2pTestSkip());

  test('an unknown handle on set marks the endpoint stopped', () async {
    final ep = await start();
    // Dropped without the serve loop's help: the first call finds out.
    final stop = DynamicLibrary.open(p2pTestLibrary)
        .lookupFunction<Int32 Function(Int64), int Function(int)>(
          'maian_friends_stop',
        );
    stop(ep.handle);
    // Whether or not the serve loop noticed first, the call refuses as
    // lost (nothing sent) and the endpoint reports stopped.
    expect(
      () => ep.set({'allow': <String>[], 'open': false}),
      throwsA(isA<FriendHandleLost>()),
    );
    expect(ep.stopped, isTrue);
  }, skip: p2pTestSkip());
}
