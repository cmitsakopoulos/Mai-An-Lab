// iPhone 5.2.1 build 35: "Soulseek connects, then drops before I can search"
// from the regular Search tab. The real NativeSoulseekEngine decodes the
// iPhone engine's raw events (as soulseek_ios/DirectSession.cs emits them);
// the regular Search controller is the entry point. Each way a Direct
// session can end between Start session and the first query is replayed:
// a real second login, a VPN route revocation, an engine or server end and
// leaving the app. Each must keep its own behaviour and leave a journal
// entry that says which it was, with codes only. Since build 39 a search the
// user submits logs in again on the selected route (the Android trigger),
// except after a second login elsewhere. Synthetic account and peers.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/soulseek/iphone_soulseek_account.dart';
import 'package:mai_an_lab/soulseek/soulseek_native_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/sources/source_config.dart';

import 'support/fake_soulseek_platform.dart';

class _Account extends IPhoneSoulseekAccount {
  const _Account();
  @override
  Future<({String username, String password})?> read() async =>
      (username: 'fixture-user', password: 'fixture-pass');
}

/// The iPhone engine's wire: answers like DirectSession and lets the test
/// play its raw events.
class _Wire implements EngineWire {
  final native = StreamController<Map<String, Object?>>.broadcast();
  int connects = 0;
  final searches = <(int, String)>[];
  final calls = <String>[];

  @override
  Stream<Map<String, Object?>> get events => native.stream;

  @override
  Future<Object?> call(String method, [Map<String, Object?>? a]) async {
    calls.add(method);
    switch (method) {
      case 'soulseekEngineBind':
        return {'apiVersion': NativeSoulseekEngine.apiVersion};
      case 'soulseekEngineConnect':
        connects++;
        return null;
      case 'soulseekEngineInspectQueue':
        return {'state': 'none', 'items': <Object?>[]};
      case 'soulseekEngineSearch':
        searches.add((a!['id'] as int, a['query'] as String));
        return null;
      case 'soulseekEngineCall':
        final name = a!['method']! as String;
        return switch (name) {
          'communityInfo' => jsonEncode({'version': 1}),
          'savedDownloads' => jsonEncode({'rows': <Object?>[]}),
          'queueStatus' || 'queueClearFinished' => jsonEncode({
            'version': 1,
            'state': 'finished',
            'items': <Object?>[],
            'policy': 'disconnect',
          }),
          _ => '{}',
        };
    }
    return null;
  }

  /// One peer answers the newest search, then the search window closes.
  void answer(String file) {
    final (id, _) = searches.last;
    native
      ..add({
        'kind': 'searchResponse',
        'id': id,
        'json': jsonEncode({
          'username': 'fixture-peer',
          'hasFreeUploadSlot': true,
          'uploadSpeed': 4096,
          'queueLength': 0,
          'files': [
            {'filename': '@@x\\Fixture\\$file', 'size': 4000, 'bitDepth': 16},
          ],
        }),
      })
      ..add({'kind': 'searchDone', 'id': id});
  }
}

// Raw ends as DirectSession.cs emits them (Ended(reason, message, code)).
const _kick = {
  'kind': 'ended',
  'reason': 'kicked',
  'message':
      'Another client signed in with this account. Start a session here to '
      'reconnect.',
};
const _routeLost = {
  'kind': 'ended',
  'reason': 'network',
  'code': 'vpnLost',
  'message': 'The VPN dropped, so Mai-An stopped the album at once.',
};
// As build 37's RouteGuard ends it: the user text, plus quiet diagnostics.
const _routeUnverified = {
  'kind': 'ended',
  'reason': 'network',
  'code': 'vpnUnverified',
  'message':
      'Mai-An could not verify the VPN route to Soulseek. Check that your '
      'VPN is connected, then start the session again.',
  'check': {'cause': 'noSource', 'samples': 4, 'ms': 802},
};
const _serverEnd = {
  'kind': 'ended',
  'reason': 'died',
  'message':
      'The Soulseek connection ended. Check the iPhone’s connection and start '
      'a session again.',
};
// IPhoneDirectWire's poll timer, when the native handle is gone.
const _pollFailed = {
  'kind': 'ended',
  'message': 'iPhone engine stopped: Session ended.',
};

Future<void> settle() async {
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late _Wire wire;
  late SoulseekSession phone;
  late SearchTabController search;
  late List<(String, Map<String, Object?>)> journal;

  setUp(() async {
    wire = _Wire();
    journal = [];
    phone = SoulseekSession(
      platform: FakePlatform(),
      config: () => const SoulseekConfig(enabled: true, listenPort: 50300),
      engineFor: (_) => throw StateError('Android engine requested'),
      initialIPhoneMode: IPhoneSoulseekMode.direct,
      iphoneAccount: const _Account(),
      iphoneDirectEngine: () => NativeSoulseekEngine(wire: wire),
      reconnectFloor: Duration.zero,
    )..onSessionEvent = (kind, data) => journal.add((kind, data));
    search = SearchTabController(repository: () => null, soulseek: phone);
    await search.setSource('soulseek');
  });
  tearDown(() {
    search.dispose();
    phone.dispose();
  });

  /// The session sheet's Start session.
  Future<void> startSession() async {
    await phone.goOnline(explicitStart: true, resume: true);
    await settle();
    expect(phone.isConnected, isTrue);
    expect(phone.connectedRoute, isNotNull);
  }

  /// Types and submits in the regular Search field; true when a peer's
  /// answer reached the results.
  Future<bool> submit(String query) async {
    final before = wire.searches.length;
    final done = search.search(query);
    // A submitted search may log in first (the Android trigger).
    for (var i = 0; i < 20 && wire.searches.length == before; i++) {
      await settle();
    }
    if (wire.searches.length > before) wire.answer('$query.flac');
    await done;
    await settle();
    return search.iphoneMatches.any(
      (m) => '${m['title'] ?? m['filename'] ?? m}'.contains(query),
    );
  }

  Map<String, Object?> lastOffline() =>
      journal.lastWhere((e) => e.$1 == 'slsk.offline').$2;

  test('baseline: Start session, Clear finished, then a regular Search '
      'reaches Soulseek and shows the answer', () async {
    await startSession();
    // 15:48:52 on the phone: Clear finished while the session was up.
    phone.clearFinished();
    await settle();
    expect(phone.isConnected, isTrue);
    expect(await submit('fixture tone'), isTrue);
    expect(wire.searches.single.$2, 'fixture tone');
    expect(journal.where((e) => e.$1 == 'slsk.offline'), isEmpty);
    expect(
      journal.map((e) => (e.$1, e.$2['phase'])),
      containsAllInOrder([
        ('slsk.phase', 'connecting'),
        ('slsk.phase', 'online'),
      ]),
    );
  });

  test('a real second login: offline before the query, stays offline, '
      'journal says kicked', () async {
    await startSession();
    wire.native.add(_kick);
    await settle();
    expect(phone.phase, SoulseekPhase.offline);
    expect(phone.kicked, isTrue);
    expect(phone.note, contains('somewhere else'));
    // The query the user then submits never reaches Soulseek.
    expect(await submit('fixture tone'), isFalse);
    expect(wire.searches, isEmpty);
    expect(wire.connects, 1, reason: 'a kick never signs in again by itself');
    expect(lastOffline(), {
      'mode': 'direct',
      'visible': true,
      'reason': 'kicked',
      'wasOnline': true,
      'onlineMs': isA<int>(),
      'engine': 'kicked',
    });
    // Start session is the user acting: the next query works.
    await startSession();
    expect(await submit('after kick'), isTrue);
  });

  for (final (label, end, code, note) in [
    ('VPN dropped', _routeLost, 'vpnLost', 'The VPN dropped'),
    (
      'VPN route unverified',
      _routeUnverified,
      'vpnUnverified',
      'could not verify the VPN route to Soulseek',
    ),
  ]) {
    test('route revocation ($label): offline at once, not a kick, journal '
        'carries the guard code', () async {
      await startSession();
      wire.native.add(end);
      await settle();
      expect(phone.phase, SoulseekPhase.offline);
      expect(phone.kicked, isFalse);
      expect(phone.note, contains(note));
      expect(phone.note, isNot(contains('somewhere else')));
      final off = lastOffline();
      expect(off['reason'], 'vpnLost');
      expect(off['engine'], 'network');
      expect(off['code'], code);
      expect(off['visible'], isTrue);
      expect(off['engineMessage'], end['message']);
      expect(off['check'], end['check']);
      expect(wire.connects, 1, reason: 'nothing logs in by itself');
      // The next search the user submits is consent, as on Android: one
      // login over the verified route, then the query once.
      expect(await submit('after route'), isTrue);
      expect(wire.connects, 2);
      expect(wire.searches.map((s) => s.$2), ['after route']);
    });
  }

  for (final (label, end) in [
    ('server connection ended', _serverEnd),
    ('native handle gone (poll failed)', _pollFailed),
  ]) {
    test(
      'engine end ($label): offline, not a kick, journal says died',
      () async {
        await startSession();
        wire.native.add(end);
        await settle();
        expect(phone.phase, SoulseekPhase.offline);
        expect(phone.kicked, isFalse);
        final off = lastOffline();
        expect(off['reason'], 'engine');
        expect(off['engine'], 'died');
        expect(off.containsKey('code'), isFalse);
        expect(off['engineMessage'], end['message']);
        expect(wire.connects, 1, reason: 'nothing logs in by itself');
        expect(await submit('after end'), isTrue);
        expect(wire.connects, 2);
        expect(wire.searches.map((s) => s.$2), ['after end']);
      },
    );
  }

  test('leaving the app ends a Direct session (disconnect policy); the '
      'journal says the app was hidden, not an engine end', () async {
    await startSession();
    phone.appHidden();
    await settle();
    expect(phone.phase, SoulseekPhase.offline);
    final off = lastOffline();
    expect(off['reason'], 'appClosed');
    expect(off['visible'], isFalse);
    expect(off.containsKey('engine'), isFalse);
    expect(journal.any((e) => e.$1 == 'slsk.app'), isTrue);
    // The engine's own "drained" for this leave is not news.
    wire.native.add({
      'kind': 'ended',
      'reason': 'drained',
      'message': 'No download is running in the background.',
    });
    await settle();
    expect(journal.where((e) => e.$1 == 'slsk.offline'), hasLength(1));
    await phone.appShown();
    await startSession();
    expect(await submit('after return'), isTrue);
  });

  test(
    'after a route end the login floor refuses an immediate retry before '
    'any engine work; the first retry after it connects and searches',
    () async {
      final floored = SoulseekSession(
        platform: FakePlatform(),
        config: () => const SoulseekConfig(enabled: true, listenPort: 50300),
        engineFor: (_) => throw StateError('Android engine requested'),
        initialIPhoneMode: IPhoneSoulseekMode.direct,
        iphoneAccount: const _Account(),
        iphoneDirectEngine: () => NativeSoulseekEngine(wire: wire),
        reconnectFloor: const Duration(milliseconds: 300),
      )..onSessionEvent = (kind, data) => journal.add((kind, data));
      addTearDown(floored.dispose);
      final ctrl = SearchTabController(
        repository: () => null,
        soulseek: floored,
      );
      addTearDown(ctrl.dispose);
      await ctrl.setSource('soulseek');
      await floored.goOnline(explicitStart: true, resume: true);
      await settle();
      wire.native.add(_routeUnverified);
      await settle();
      expect(floored.phase, SoulseekPhase.offline);
      final binds = wire.calls.where((c) => c == 'soulseekEngineBind').length;
      await expectLater(
        floored.goOnline(explicitStart: true, resume: true),
        throwsA(
          isA<SoulseekBlockedException>().having(
            (e) => e.block,
            'block',
            SoulseekBlock.cooldown,
          ),
        ),
      );
      expect(
        wire.calls.where((c) => c == 'soulseekEngineBind').length,
        binds,
        reason: 'the floor is checked before the engine is touched',
      );
      expect(wire.connects, 1);
      expect(
        journal.last,
        isA<(String, Map<String, Object?>)>()
            .having((e) => e.$1, 'kind', 'slsk.connect.failed')
            .having((e) => e.$2['block'], 'block', 'cooldown'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 350));
      await floored.goOnline(explicitStart: true, resume: true);
      await settle();
      expect(floored.isConnected, isTrue);
      expect(wire.connects, 2, reason: 'one login after the floor');
      final done = ctrl.search('after floor');
      await settle();
      wire.answer('after floor.flac');
      await done;
      await settle();
      expect(ctrl.iphoneMatches, isNotEmpty);
    },
  );

  test('journal entries carry no account, peer, query or file', () async {
    await startSession();
    expect(await submit('private words'), isTrue);
    wire.native.add(_kick);
    await settle();
    final text = jsonEncode([for (final e in journal) e.$2]);
    for (final secret in [
      'fixture-user',
      'fixture-pass',
      'fixture-peer',
      'private words',
      '.flac',
      'signed in with this account',
    ]) {
      expect(text, isNot(contains(secret)), reason: secret);
    }
  });
}
