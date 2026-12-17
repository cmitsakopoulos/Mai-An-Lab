// iPhone Direct: Android-style automatic Soulseek connection. On Android a
// Soulseek search is consent (SoulseekSession.search → goOnline). On the
// iPhone, a search the user submits in the regular Search with a route
// configured now starts that route (SoulseekSession.startForSearch) and
// sends the query once, after login, with no Start session tap. A kick still
// takes Start session; Go offline holds until the user's next submitted
// search, after the reconnect floor; switching source, a stale query or the
// app coming back never sign in. Driven through the real NativeSoulseekEngine
// decoder (the iPhone engine's raw events) and the regular Search
// controller. Synthetic account and peers.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/soulseek/iphone_direct_search.dart';
import 'package:mai_an_lab/soulseek/iphone_soulseek_account.dart';
import 'package:mai_an_lab/soulseek/soulseek_native_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'package:mai_an_lab/sources/streamrip_search.dart';
import 'package:mai_an_lab/ui/frost.dart';
import 'package:mai_an_lab/ui/page_header.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'support/fake_soulseek_platform.dart';

class _Account extends IPhoneSoulseekAccount {
  const _Account({this.saved = true});
  final bool saved;
  @override
  Future<({String username, String password})?> read() async =>
      saved ? (username: 'fixture-user', password: 'fixture-pass') : null;
}

/// The iPhone engine's wire, as DirectSession answers it.
class _Wire implements EngineWire {
  final native = StreamController<Map<String, Object?>>.broadcast();
  int connects = 0;
  final cancels = <(int, String?)>[];
  int savedTransfers = 0;
  final searches = <(int, String)>[];

  /// Holds the login until completed (a slow server or route check).
  Completer<void>? holdLogin;

  /// Refuses the login the way DirectSession's route guard does.
  String? refuseRoute;

  @override
  Stream<Map<String, Object?>> get events => native.stream;

  @override
  Future<Object?> call(String method, [Map<String, Object?>? a]) async {
    switch (method) {
      case 'soulseekEngineBind':
        return {'apiVersion': NativeSoulseekEngine.apiVersion};
      case 'soulseekEngineConnect':
        connects++;
        if (refuseRoute case final why?) throw DirectRouteException(why);
        await holdLogin?.future;
        return null;
      case 'soulseekEngineCancelSearch':
        cancels.add((a!['id'] as int, a['reason'] as String?));
        return null;
      case 'soulseekEngineSearch':
        searches.add((a!['id'] as int, a['query'] as String));
        return null;
      case 'soulseekEngineInspectQueue':
        return {'state': 'none', 'items': <Object?>[]};
      case 'soulseekEngineCall':
        return switch (a!['method']! as String) {
          'communityInfo' => jsonEncode({'version': 1}),
          'savedDownloads' => jsonEncode({
            'rows': [
              for (int i = 0; i < savedTransfers; i++)
                {
                  'username': 'fixture',
                  'filename': 'saved $i.flac',
                  'size': 4096,
                  'bytes': 1800,
                },
            ],
          }),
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

  /// [peers] answer the newest search, then it ends with the engine's
  /// per-search counts ([refused] peers turned away).
  void answer(
    String file, {
    int peers = 1,
    int refused = 0,
    int? id,
    bool finish = true,
    bool locked = false,
  }) {
    id ??= searches.last.$1;
    for (var i = 0; i < peers; i++) {
      native.add({
        'kind': 'searchResponse',
        'id': id,
        'json': jsonEncode({
          'username': 'fixture-peer-$i',
          'hasFreeUploadSlot': true,
          'uploadSpeed': 4096,
          'queueLength': 0,
          'files': locked
              ? <Object?>[]
              : [
                  {
                    'filename': '@@x\\Fixture\\$file',
                    'size': 4000,
                    'bitDepth': 16,
                  },
                ],
        }),
      });
    }
    if (!finish) return;
    final stats = {
      'refused': refused,
      'routeRefused': 0,
      'reclaimed': 0,
      'peak': peers,
      'live': peers,
      'bound': 3584,
      'responses': peers,
      'outcome': 'completed',
    };
    this.finish(stats, id: id);
  }

  void finish(Map<String, Object?> stats, {int? id, String? error}) {
    id ??= searches.last.$1;
    native
      ..add({'kind': 'event', 'type': 'searchStats', 'json': jsonEncode(stats)})
      ..add({'kind': 'searchDone', 'id': id, 'error': error, 'stats': stats});
  }
}

const _kick = {
  'kind': 'ended',
  'reason': 'kicked',
  'message':
      'Another client signed in with this account. Start a session here to '
      'reconnect.',
};

Future<void> settle([int turns = 10]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late _Wire wire;
  late SoulseekSession phone;
  late SearchTabController search;
  late List<(String, Map<String, Object?>)> journal;
  late DateTime now;

  SoulseekSession direct({
    IPhoneSoulseekMode? mode = IPhoneSoulseekMode.direct,
    bool saved = true,
  }) => SoulseekSession(
    platform: FakePlatform(),
    config: () => const SoulseekConfig(enabled: true, listenPort: 50300),
    engineFor: (_) => throw StateError('Android engine requested'),
    initialIPhoneMode: mode,
    iphoneAccount: _Account(saved: saved),
    iphoneDirectEngine: () => NativeSoulseekEngine(wire: wire),
    now: () => now,
  )..onSessionEvent = (kind, data) => journal.add((kind, data));

  setUp(() async {
    wire = _Wire();
    journal = [];
    now = DateTime(2026, 12, 16, 12);
    phone = direct();
    search = SearchTabController(
      repository: () => null,
      soulseek: phone,
      searcher: StreamripSearcher(
        readConfig: () async => const SourceConfig(),
        clientFactory: (_, _) => throw StateError('unexpected provider call'),
      ),
    );
    await search.setSource('soulseek');
  });
  tearDown(() {
    search.dispose();
    phone.dispose();
  });

  /// Waits until the query reached the engine (after any login).
  Future<void> sent(int count) async {
    for (var i = 0; i < 30 && wire.searches.length < count; i++) {
      await settle();
    }
  }

  List<String> queries() => [for (final (_, q) in wire.searches) q];

  test(
    'Downloads history sends just the selected title on the requested route',
    () async {
      await search.setSource('qobuz');
      search.debugShowResults('old words', {});
      final done = search.searchFromHistory('fixture title', 'soulseek');
      await sent(1);
      expect(queries(), ['fixture title']);
      wire.answer('fixture.flac');
      expect(await done, isTrue);
      expect(wire.connects, 1);
      expect(
        await search.searchFromHistory('unavailable', 'companion'),
        isFalse,
      );
      expect(queries(), ['fixture title']);
    },
  );

  test('Downloads history cannot submit to an unconfigured session', () async {
    final unconfigured = direct(mode: null);
    addTearDown(unconfigured.dispose);
    final ctrl = SearchTabController(
      repository: () => null,
      soulseek: unconfigured,
    );
    addTearDown(ctrl.dispose);
    expect(await ctrl.searchFromHistory('fixture title', 'soulseek'), isFalse);
    expect(wire.connects, 0);
    expect(queries(), isEmpty);
  });

  test('initially offline with a configured Direct account: one submitted '
      'search logs in once, then sends the query once and shows its '
      'answers; no Start session tap', () async {
    expect(phone.phase, SoulseekPhase.offline);
    expect(search.sourceStatus('soulseek'), (
      text: 'Connects when you search',
      ready: true,
    ));
    final done = search.search('fixture tone');
    await settle();
    expect(search.remotePending, isTrue);
    await sent(1);
    expect(phone.isConnected, isTrue);
    expect(wire.connects, 1);
    expect(queries(), ['fixture tone']);
    wire.answer('fixture tone.flac', peers: 3);
    await done;
    await settle();
    expect(search.iphoneMatches, hasLength(3));
    expect(search.remoteError, isNull);
    expect(search.searchSummary?.line, contains('3'));
    expect(wire.connects, 1, reason: 'one login');
    expect(queries(), ['fixture tone'], reason: 'the query once');
    expect(
      journal.map((e) => e.$1),
      containsAllInOrder(['slsk.connect.search', 'slsk.search']),
    );
    final counts = journal.lastWhere((e) => e.$1 == 'slsk.search').$2;
    expect(counts['responses'], 3);
    expect(counts['outcome'], 'completed');
    // The journal holds counts and codes only.
    final text = jsonEncode([for (final e in journal) e.$2]);
    for (final secret in ['fixture-user', 'fixture-pass', 'fixture tone']) {
      expect(text, isNot(contains(secret)), reason: secret);
    }
  });

  test('concurrent submits while logging in: one login; only the newest '
      'query goes out, once; a double tap of it adds nothing', () async {
    wire.holdLogin = Completer<void>();
    final first = search.search('first words');
    await settle();
    final second = search.search('second words');
    await settle();
    final again = search.search('second words');
    await settle();
    // Start session tapped in the sheet at the same moment.
    final tapped = phone.goOnline(explicitStart: true, resume: true);
    await settle();
    expect(wire.connects, 1, reason: 'one attempt at a time');
    wire.holdLogin!.complete();
    await tapped;
    await sent(1);
    await settle(30);
    expect(wire.connects, 1);
    expect(queries(), ['second words']);
    wire.answer('second words.flac');
    await Future.wait([first, second, again]);
    await settle();
    expect(search.iphoneMatches, hasLength(1));
    expect(queries(), ['second words'], reason: 'no duplicate query');
  });

  test('lifecycle while logging in: leaving the app sends nothing and '
      'coming back does not sign in', () async {
    wire.holdLogin = Completer<void>();
    final done = search.search('fixture tone');
    await settle();
    phone.appHidden();
    wire.holdLogin!.complete();
    await done;
    await settle(30);
    expect(wire.searches, isEmpty);
    expect(phone.isConnected, isFalse);
    expect(search.remotePending, isFalse);
    await phone.appShown();
    await settle(30);
    expect(wire.connects, 1, reason: 'no login when the app comes back');
    expect(wire.searches, isEmpty);
  });

  test('Go offline cancels a pending login: no query, no sign-in by '
      'itself; the next submitted search waits out the floor, then logs '
      'in once', () async {
    wire.holdLogin = Completer<void>();
    final done = search.search('fixture tone');
    await settle();
    expect(phone.phase, SoulseekPhase.connecting);
    final off = phone.goOffline(OfflineReason.user);
    wire.holdLogin!.complete();
    await off;
    await done;
    await settle(30);
    expect(wire.searches, isEmpty, reason: 'the pending query is dropped');
    expect(phone.isConnected, isFalse);
    expect(search.remoteError, isNotNull);
    final logins = wire.connects;

    // A source switch re-running the stale query, typing, the screen
    // coming back: none of them signs in.
    await search.setSource('qobuz');
    await search.setSource('soulseek');
    await settle(30);
    expect(wire.connects, logins);
    expect(search.remoteError, 'Not connected. Search again to connect.');
    await search.editQuery('fixture to');
    await phone.appShown();
    await settle(30);
    expect(wire.connects, logins);

    // A new submitted search within the floor: refused with the wait.
    now = now.add(const Duration(seconds: 10));
    await search.search('fixture tone');
    await settle();
    expect(wire.connects, logins);
    expect(search.remoteBlock, SoulseekBlock.cooldown);
    expect(search.remoteError, contains('Try again in'));

    // After the floor: one login, the query once.
    now = now.add(const Duration(seconds: 25));
    final later = search.search('fixture tone');
    await sent(1);
    expect(wire.connects, logins + 1);
    wire.answer('fixture tone.flac');
    await later;
    await settle();
    expect(queries(), ['fixture tone']);
    expect(search.iphoneMatches, hasLength(1));
  });

  test('Go offline from an open session: the next submitted search after '
      'the floor logs in once, as on Android', () async {
    final first = search.search('one');
    await sent(1);
    wire.answer('one.flac');
    await first;
    await phone.goOffline(OfflineReason.user);
    await settle();
    expect(phone.isConnected, isFalse);
    now = now.add(const Duration(seconds: 31));
    final next = search.search('two');
    await sent(2);
    wire.answer('two.flac');
    await next;
    await settle();
    expect(wire.connects, 2);
    expect(queries(), ['one', 'two']);
  });

  test('a second login elsewhere: a submitted search does not take the '
      'account back; Start session (with its choice) does', () async {
    final first = search.search('one');
    await sent(1);
    wire.answer('one.flac');
    await first;
    wire.native.add(_kick);
    await settle();
    expect(phone.kicked, isTrue);
    now = now.add(const Duration(minutes: 5));
    await search.search('two');
    await settle(30);
    expect(wire.connects, 1, reason: 'no automatic account takeover');
    expect(queries(), ['one']);
    expect(search.remoteBlock, SoulseekBlock.kicked);
    expect(search.remoteError, contains('Start session'));
    expect(search.sourceStatus('soulseek'), (
      text: 'Start session',
      ready: false,
    ));
    // The user's own Start session signs in; the next search works.
    await phone.goOnline(explicitStart: true, resume: true);
    final next = search.search('two');
    await sent(2);
    wire.answer('two.flac');
    await next;
    expect(wire.connects, 2);
    expect(queries(), ['one', 'two']);
  });

  test('the route is unavailable: one refused login, the reason shown, '
      'nothing retried or sent', () async {
    wire.refuseRoute =
        'Mai-An could not verify the VPN route to Soulseek. Check that '
        'your VPN is connected, then start the session again.';
    await search.search('fixture tone');
    await settle(40);
    expect(wire.connects, 1);
    expect(wire.searches, isEmpty);
    expect(phone.isConnected, isFalse);
    expect(search.remoteBlock, SoulseekBlock.noVpn);
    expect(search.remoteError, contains('VPN'));
    await settle(40);
    expect(wire.connects, 1, reason: 'no login loop');
  });

  test('no account saved: the submitted search says where to add it and '
      'never reaches the engine', () async {
    final none = direct(saved: false);
    addTearDown(none.dispose);
    final ctrl = SearchTabController(repository: () => null, soulseek: none);
    addTearDown(ctrl.dispose);
    await ctrl.setSource('soulseek');
    await ctrl.search('fixture tone');
    await settle(30);
    expect(wire.connects, 0);
    expect(ctrl.remoteBlock, SoulseekBlock.credentials);
  });

  test('no route chosen: Soulseek stays out of Search and nothing signs '
      'in', () async {
    final unset = direct(mode: null);
    addTearDown(unset.dispose);
    final ctrl = SearchTabController(repository: () => null, soulseek: unset);
    addTearDown(ctrl.dispose);
    await ctrl.setSource('soulseek');
    expect(ctrl.isSoulseek, isFalse);
    expect(ctrl.sourceStatus('soulseek').text, 'Start session');
    await expectLater(
      unset.startForSearch(),
      throwsA(
        isA<SoulseekBlockedException>().having(
          (e) => e.block,
          'block',
          SoulseekBlock.chooseMode,
        ),
      ),
    );
    expect(wire.connects, 0);
  });

  test(
    'Via Mac Companion: a submitted search opens the Companion where the '
    'user picks the network; once started there, the query goes once',
    () async {
      final companionWire = _Wire();
      late SoulseekSession mac;
      var opens = 0;
      mac = SoulseekSession(
        platform: FakePlatform(),
        config: () => throw StateError('unexpected direct login'),
        engineFor: (_) => null,
        initialIPhoneMode: IPhoneSoulseekMode.companion,
        iphoneCompanion: IPhoneCompanionRoute(
          open: () async {
            opens++;
            // The user chooses the network and starts it in the controller.
            await mac.startCompanion(
              NativeSoulseekEngine(wire: companionWire),
              publicNetwork: true,
            );
          },
          close: () async {},
        ),
      );
      addTearDown(mac.dispose);
      final ctrl = SearchTabController(repository: () => null, soulseek: mac);
      addTearDown(ctrl.dispose);
      await ctrl.setSource('soulseek');
      final done = ctrl.search('mac words');
      for (var i = 0; i < 30 && companionWire.searches.isEmpty; i++) {
        await settle();
      }
      expect(opens, 1);
      expect(mac.isConnected, isTrue);
      expect([for (final (_, q) in companionWire.searches) q], ['mac words']);
      companionWire.answer('mac words.flac');
      await done;
      await settle();
      expect(ctrl.iphoneMatches, hasLength(1));
      expect(companionWire.connects, 1);
    },
  );

  test('Via Mac Companion closed without starting: nothing goes out, the '
      'search says it is not connected', () async {
    final mac = SoulseekSession(
      platform: FakePlatform(),
      config: () => throw StateError('unexpected direct login'),
      engineFor: (_) => null,
      initialIPhoneMode: IPhoneSoulseekMode.companion,
      iphoneCompanion: IPhoneCompanionRoute(
        open: () async {},
        close: () async {},
      ),
    );
    addTearDown(mac.dispose);
    final ctrl = SearchTabController(repository: () => null, soulseek: mac);
    addTearDown(ctrl.dispose);
    await ctrl.setSource('soulseek');
    await ctrl.search('mac words');
    await settle(30);
    expect(mac.isConnected, isFalse);
    expect(ctrl.remoteError, isNotNull);
    expect(ctrl.remotePending, isFalse);
  });

  group('busy versus empty (build 38: later searches showed nobody)', () {
    Future<void> online() async {
      final first = search.search('warm up');
      await sent(1);
      wire.answer('warm up.flac');
      await first;
      await settle();
    }

    test('no answer while peers were turned away: a retry, not "nobody '
        'shared"', () async {
      await online();
      final done = search.search('busy words');
      await sent(2);
      wire.answer('busy words.flac', peers: 0, refused: 12);
      await done;
      await settle();
      expect(search.soulseekIncomplete, isTrue);
      expect(search.remoteError, contains('Replies were incomplete'));
      expect(search.remoteError, contains('still busy'));
      expect(search.remoteError, isNot(contains('12')));
      expect(search.searchSummary, isNull);
      final counts = journal.lastWhere((e) => e.$1 == 'slsk.search').$2;
      expect(counts, containsPair('refused', 12));
      expect(counts, containsPair('responses', 0));
      // Search again: a new query, and this time it is answered.
      final retry = search.search('busy words');
      await sent(3);
      wire.answer('busy words.flac', peers: 2);
      await retry;
      await settle();
      expect(search.soulseekIncomplete, isFalse);
      expect(search.remoteError, isNull);
      expect(search.iphoneMatches, hasLength(2));
    });

    test('a genuine empty search is empty, not busy', () async {
      await online();
      final done = search.search('nothing shares this');
      await sent(2);
      wire.answer('x.flac', peers: 0);
      await done;
      await settle();
      expect(search.soulseekIncomplete, isFalse);
      expect(search.remoteError, isNull);
      expect(search.searchSummary?.line, contains('No replies received'));
      expect(search.soulseekPartial, isFalse);
    });

    test('answers with some peers turned away: the answers stand', () async {
      await online();
      final done = search.search('popular words');
      await sent(2);
      wire.answer('popular words.flac', peers: 4, refused: 30);
      await done;
      await settle();
      expect(search.soulseekIncomplete, isFalse);
      expect(search.soulseekPartial, isTrue);
      expect(search.remoteError, isNull);
      expect(search.iphoneMatches, hasLength(4));
      expect(search.searchSummary?.line, contains('4 people answered'));
      expect(search.searchSummary?.line, contains('search again for more'));
    });

    test('a late answer to an earlier search never reaches the current '
        'one', () async {
      await online();
      final first = search.search('first words');
      await sent(2);
      final (oldId, _) = wire.searches.last;
      final second = search.search('second words');
      await sent(3);
      await first;
      expect(wire.cancels, [(oldId, 'replaced')]);
      // The earlier search's peer answers late.
      wire.native.add({
        'kind': 'searchResponse',
        'id': oldId,
        'json': jsonEncode({
          'username': 'late-peer',
          'hasFreeUploadSlot': true,
          'uploadSpeed': 1,
          'queueLength': 0,
          'files': [
            {'filename': '@@x\\Late\\late.flac', 'size': 1, 'bitDepth': 16},
          ],
        }),
      });
      wire.answer('second words.flac', peers: 1);
      await second;
      await settle();
      expect(search.iphoneMatches, hasLength(1));
      expect(search.iphoneMatches.single['username'], isNot('late-peer'));
    });
  });
  test('Direct counts users even when a response spans many chunks', () async {
    final done = search.search('big folders');
    await sent(1);
    for (var part = 0; part < 10; part++) {
      wire.answer('track$part.flac', peers: 28, finish: false);
    }
    wire.finish({
      'outcome': 'completed',
      'reason': 'completed',
      'chunks': 280,
      'users': 28,
      'files': 280,
    });
    await done;
    expect(search.iphoneMatches, hasLength(280));
    expect(search.searchSummary?.line, contains('28 people'));
    expect(wire.cancels, isEmpty);
  });

  test(
    'a replacement while Stop drains discards the old terminal and replies',
    () async {
      final first = search.search('first');
      await sent(1);
      final old = wire.searches.single.$1;
      search.stopSoulseekSearch();
      final second = search.search('second');
      await sent(2);
      wire.answer('old.flac', peers: 28, id: old, refused: 88);
      wire.answer('fresh.flac', peers: 12);
      await Future.wait([first, second]);
      expect(wire.cancels.first, (old, 'stop'));
      expect(search.iphoneMatches, hasLength(12));
      expect(search.searchSummary?.line, contains('12 people'));
      expect(search.soulseekPartial, isFalse);
      expect(search.offerSearchRetry, isFalse);
      expect(wire.connects, 1);
    },
  );

  test(
    'fixed reason codes only, failure never reports nobody answered',
    () async {
      final done = search.search('secret term');
      await sent(1);
      wire.finish({
        'outcome': 'failed',
        'reason': 'failed',
        'users': 0,
        'file': 'secret.flac',
        'peer': 'private',
        'responses': 'private',
        'locked': -1,
      }, error: 'Search failed.');
      await done;
      await settle();
      expect(search.remoteError, contains('failed'));
      expect(search.searchSummary, isNull);
      expect(search.confirmedEmpty, isFalse);
      final counts = journal.lastWhere((e) => e.$1 == 'slsk.search').$2;
      expect(counts['reason'], 'failed');
      for (final key in ['file', 'peer', 'responses', 'locked']) {
        expect(counts.containsKey(key), isFalse);
      }
      wire.native.add({
        'kind': 'event',
        'type': 'searchStats',
        'json': jsonEncode({
          'reason': 'secret',
          'outcome': 'private',
          'id': 7,
          'users': 1,
        }),
      });
      await settle();
      final filtered = journal.lastWhere((e) => e.$1 == 'slsk.search').$2;
      expect(filtered['users'], 1);
      for (final key in ['reason', 'outcome', 'id']) {
        expect(filtered.containsKey(key), isFalse);
      }
    },
  );

  test(
    'only bounded window counts and fixed local stages reach the journal',
    () async {
      final done = search.search('private term');
      await sent(1);
      wire.finish({
        'phase': 'written',
        'reason': 'completed',
        'outcome': 'completed',
        'responses': 0,
        'users': 1 << 40,
        'window': {
          'overlap': true,
          'peerOffers': 3,
          'replyFrames': 2,
          'filtered': 1,
          'decodeFailed': 1,
          'serverFrames': 1 << 40,
          'pierceFailed': -1,
          'delivered': 'private',
          'identifier': 1,
          'error': 'private',
          'peer': 'private',
          'connected': {'file': 'private'},
        },
      });
      await done;
      await settle();
      final counts = journal.lastWhere((e) => e.$1 == 'slsk.search').$2;
      expect(counts['phase'], 'written');
      expect(counts['window'], {
        'overlap': true,
        'peerOffers': 3,
        'replyFrames': 2,
        'filtered': 1,
        'decodeFailed': 1,
      });
      expect(counts.containsKey('users'), isFalse);
      expect(jsonEncode(counts), isNot(contains('private')));
      wire.native.add({
        'kind': 'event',
        'type': 'searchStats',
        'json': jsonEncode({
          'phase': 'private',
          'window': {'overlap': 'private'},
        }),
      });
      await settle();
      final invalid = journal.lastWhere((e) => e.$1 == 'slsk.search').$2;
      expect(invalid.containsKey('phase'), isFalse);
      expect(invalid['window'], isEmpty);
    },
  );

  test(
    'write failure is recorded before a same-batch disconnect, with no retry',
    () async {
      final done = search.search('private term');
      await sent(1);
      wire.finish({
        'phase': 'writeFailed',
        'reason': 'failed',
        'outcome': 'failed',
        'window': {'overlap': false},
      }, error: 'Couldn’t send the search. Try again.');
      wire.native.add({'kind': 'ended', 'reason': 'died'});
      await done;
      await settle();
      final count = journal.singleWhere((e) => e.$1 == 'slsk.search').$2;
      expect(count['phase'], 'writeFailed');
      expect(count['reason'], 'failed');
      expect(phone.isConnected, isFalse);
      expect(search.confirmedEmpty, isFalse);
      expect(wire.searches, hasLength(1));
      expect(wire.connects, 1);
    },
  );

  test(
    'four stopped searches keep distinct answers on the same login',
    () async {
      for (final (i, n) in [28, 37, 16, 86].indexed) {
        final done = search.search('round $i');
        await sent(i + 1);
        wire.answer('round$i.flac', peers: n, finish: false);
        await settle();
        search.stopSoulseekSearch();
        wire.finish({
          'outcome': 'cancelled',
          'reason': 'stop',
          'responses': n,
          'refused': i == 0 ? 4791 : 0,
        });
        await done;
        expect(search.iphoneMatches, hasLength(n));
        expect(search.searchSummary?.line, contains('$n people answered'));
        expect(search.soulseekPartial, i == 0);
        expect(search.offerSearchRetry, isTrue);
      }
      expect(wire.connects, 1);
      expect(wire.searches, hasLength(4));
      expect(wire.cancels.map((c) => c.$2), everyElement('stop'));
    },
  );

  // Optional replay of SearchPressure/recovery.py output. The same decoder,
  // session and Search controller consume the real native event sequence.
  const traces = String.fromEnvironment('RECOVERY_TRACES');
  if (traces.isNotEmpty) {
    for (final (name, files, people) in [
      ('unpolled', 28, 28),
      ('interop alpha', 28, 28),
      ('chunks', 19600, 28),
      ('file cap', 25000, 5),
      ('backlog', 5627, 2),
      ('locked', 0, 3),
      ('fresh blocked', 12, 12),
      ('no matches', 0, 0),
    ]) {
      test('Direct loopback replay $name', () async {
        final done = search.search(name);
        await sent(1);
        final events = File('$traces/$name.jsonl').readAsLinesSync();
        if (name == 'unpolled') search.stopSoulseekSearch();
        for (final line in events) {
          final event = (jsonDecode(line) as Map).cast<String, Object?>();
          if (event.containsKey('id')) event['id'] = wire.searches.single.$1;
          wire.native.add(event);
        }
        await done;
        expect(search.iphoneMatches, hasLength(files));
        final summary = search.searchSummary!.line;
        expect(
          summary,
          contains(people == 0 ? 'No replies received' : '$people people'),
        );
        if (name == 'file cap' || name == 'backlog') {
          expect(summary, contains('Result limit'));
        }
        if (name == 'locked') expect(summary, contains('locked'));
        if (name == 'unpolled') expect(summary, contains('stopped'));
        if (name == 'interop alpha') expect(search.soulseekPartial, isTrue);
        if (name == 'chunks') expect(wire.cancels, isEmpty);
        expect(wire.searches, hasLength(1));
      });
    }
  }

  Future<void> frames(WidgetTester t) async {
    for (var i = 0; i < 12; i++) {
      await t.pump(const Duration(milliseconds: 100));
      if (i == 2 || i == 5 || i == 8) await t.runAsync(() => settle(4));
    }
  }

  Future<void> mount(
    WidgetTester t, {
    double width = 393,
    double height = 852,
    double safeTop = 59,
    double bottom = 100,
    double scale = 1.0,
  }) async {
    t.view.physicalSize = Size(width * 3, height * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final lib = LibraryController(() async => throw UnimplementedError());
    final landing = LandingController(lib);
    addTearDown(lib.dispose);
    addTearDown(landing.dispose);
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme().copyWith(platform: TargetPlatform.iOS),
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale),
              padding: EdgeInsets.only(top: safeTop),
            ),
            child: Scaffold(
              body: ShellInsets(
                bottom: bottom,
                child: SearchScreen(
                  landing: landing,
                  controller: search,
                  onPlayTrack: (_) {},
                  onOpenInLibrary: (_, _) {},
                  onOpenSettings: ([p]) {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pump();
  }

  Future<void> start(WidgetTester t, String q) async {
    unawaited(search.search(q));
    for (int i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 25));
    }
    expect(search.soulseekSearching, isTrue);
    expect(wire.searches.last.$2, q);
  }

  testWidgets(
    'Direct session page distinguishes locked-only and reuses one search button',
    (t) async {
      await t.runAsync(() => phone.goOnline(explicitStart: true));
      final library = LibraryController(() async => throw UnimplementedError());
      addTearDown(library.dispose);
      await t.pumpWidget(
        MaterialApp(
          theme: Tokens.theme().copyWith(platform: TargetPlatform.iOS),
          home: IPhoneDirectSearch(
            session: phone,
            library: library,
            play: (_) {},
          ),
        ),
      );
      await frames(t);
      await t.enterText(find.byType(TextField).first, 'fixture');
      await t.tap(find.text('Search').first);
      await frames(t);
      expect(wire.searches, hasLength(1));
      wire.answer('', peers: 3, locked: true, finish: false);
      wire.finish({'outcome': 'completed', 'locked': 3});
      await frames(t);
      expect(find.textContaining('Only locked'), findsOneWidget);
      await t.tap(find.text('Try again').hitTestable());
      await frames(t);
      expect(wire.searches, hasLength(2));
      wire.answer('new.flac');
      await frames(t);
      expect(find.textContaining('1 person answered'), findsOneWidget);
      expect(wire.connects, 1);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final delivered in [false, true]) {
    testWidgets(
      'Stop preserves 28 replies and partial warning, delivered=$delivered',
      (t) async {
        await mount(t);
        await start(t, 'fixture');
        if (delivered) {
          wire.answer('demo.flac', peers: 28, finish: false);
          await frames(t);
          expect(search.iphoneMatches, hasLength(28));
        }
        await t.tap(find.text('Stop').hitTestable());
        await t.pump();
        expect(search.stoppingSoulseek, isTrue);
        expect(wire.cancels, [(wire.searches.single.$1, 'stop')]);
        if (!delivered) wire.answer('demo.flac', peers: 28, finish: false);
        wire.finish({
          'reason': 'stop',
          'outcome': 'cancelled',
          'responses': 28,
          'refused': 4791,
        });
        await frames(t);
        expect(search.iphoneMatches, hasLength(28));
        expect(search.soulseekPartial, isTrue);
        expect(find.textContaining('Search stopped'), findsOneWidget);
        expect(find.textContaining('Replies were incomplete'), findsOneWidget);
        expect(find.textContaining('Save this search to check'), findsNothing);
        expect(find.text('Try again').hitTestable(), findsOneWidget);
        expect(wire.searches, hasLength(1));
        await t.pumpWidget(const SizedBox.shrink());
      },
    );
  }
  testWidgets(
    'Stop has a bounded drain even when the terminal event is missing',
    (t) async {
      await mount(t);
      await start(t, 'fixture');
      search.stopSoulseekSearch();
      await t.pump(const Duration(seconds: 4));
      await frames(t);
      expect(search.soulseekSearching, isFalse);
      expect(search.searchSummary?.line, contains('Search stopped'));
      expect(search.soulseekPartial, isTrue);
      expect(search.confirmedEmpty, isFalse);
      expect(wire.searches, hasLength(1));
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final state in ['busy', 'locked', 'empty', 'truncated', 'stopped']) {
    testWidgets(
      'Direct $state has one reachable retry at large text and small size',
      (t) async {
        wire.savedTransfers = 5;
        final extraSmall = state == 'busy';
        await mount(
          t,
          width: extraSmall ? 320 : 375,
          height: extraSmall ? 568 : 667,
          safeTop: 20,
          scale: extraSmall ? 2 : 1.7,
        );
        await start(t, 'fixture');
        if (state == 'locked') {
          wire.answer('', peers: 3, locked: true, finish: false);
        }
        if (state == 'stopped') {
          expect(find.text('Stop').hitTestable(), findsOneWidget);
          await t.tap(find.text('Stop'));
        }
        wire.finish({
          'reason': switch (state) {
            'truncated' => 'cap',
            'stopped' => 'stop',
            _ => 'completed',
          },
          'outcome': switch (state) {
            'truncated' => 'truncated',
            'stopped' => 'cancelled',
            _ => 'completed',
          },
          'locked': state == 'locked' ? 3 : 0,
          'refused': state == 'busy' ? 3 : 0,
        });
        await frames(t);
        final message = find.textContaining(switch (state) {
          'busy' => 'Replies were incomplete',
          'locked' => 'Only locked',
          'truncated' => 'Result limit',
          'stopped' => 'Search stopped',
          _ => 'No replies received',
        });
        final retry = find.text('Try again');
        expect(retry, findsOneWidget);
        expect(message, findsOneWidget);
        final scroll = find.byType(CustomScrollView).first;
        // With transfers the wishlist card is lazily built below the fold.
        final position = t
            .widget<CustomScrollView>(scroll)
            .controller!
            .position;
        for (var i = 0; i < 3; i++) {
          position.jumpTo(position.maxScrollExtent);
          await frames(t);
        }
        expect(
          find.textContaining('Save this search to check'),
          state == 'empty' ? findsOneWidget : findsNothing,
        );
        position.jumpTo(0);
        await frames(t);
        final header = HeaderInsets.topOf(t.element(scroll));
        expect(t.getRect(scroll).top, greaterThanOrEqualTo(header));
        await t.ensureVisible(message);
        await frames(t);
        expect(message.hitTestable(), findsOneWidget);
        await t.ensureVisible(retry);
        await frames(t);
        expect(t.getRect(retry).top, greaterThanOrEqualTo(header));
        expect(retry.hitTestable(), findsOneWidget);
        expect(wire.searches, hasLength(1));
        await t.tap(retry);
        await frames(t);
        expect(wire.searches, hasLength(2));
        wire.answer('fresh.flac');
        await frames(t);
        expect(search.iphoneMatches, hasLength(1));
        expect(wire.connects, 1);
        expect(retry, findsNothing);
        await t.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
