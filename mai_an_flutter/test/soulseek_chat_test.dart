import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/soulseek/soulseek_chat_ui.dart';
import 'package:mai_an_lab/soulseek/soulseek_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_store.dart';
import 'package:mai_an_lab/sources/source_config.dart';

import 'support/fake_soulseek_platform.dart';

/// M4 (docs/SOULSEEK_M3_M4_PLAN.md): messages stored before they're
/// acknowledged, the wishlist sent at login and its hits counted, one room
/// at a time, browse results, and everything session-bound ending with the
/// session.

/// An engine that answers calls from [answers] and records them.
class ChatEngine implements SoulseekEngine {
  EngineSetup? lastSetup;
  Completer<void>? hold;
  final calls = <(String, Map<String, Object?>)>[];
  final answers =
      <String, Map<String, Object?> Function(Map<String, Object?>)>{};
  final eventsCtl = StreamController<EngineEvent>.broadcast();
  final endedCtl = StreamController<EngineEnd>.broadcast();

  List<String> get methods => [for (final (m, _) in calls) m];

  void emit(String type, Map<String, Object?> data) =>
      eventsCtl.add(EngineEvent(type, data));

  @override
  Future<void> connect({
    required String username,
    required String password,
    required int listenPort,
    required String networkId,
    EngineSetup setup = const EngineSetup(),
  }) async {
    lastSetup = setup;
    await hold?.future;
  }

  @override
  Future<void> disconnect() async {}

  @override
  Stream<EngineEnd> get ended => endedCtl.stream;

  @override
  Future<void> setDraining(bool on) async {}

  @override
  Stream<SoulseekResponse> search(String query) => const Stream.empty();

  @override
  Stream<TransferUpdate> download(String username, SoulseekFile file) =>
      const Stream.empty();

  @override
  Future<Map<String, Object?>> call(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    calls.add((method, args));
    final a = answers[method];
    return a == null ? const {} : a(args);
  }

  @override
  Stream<EngineEvent> get events => eventsCtl.stream;
}

const _on = SoulseekConfig(
  enabled: true,
  username: 'me',
  password: 'secret',
  listenPort: 50300,
);

Future<void> pump() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Map<String, Object?> _response(
  String user,
  List<String> names, [
  Map<String, Object?> extra = const {},
]) => {
  ...extra,
  'username': user,
  'hasFreeUploadSlot': true,
  'uploadSpeed': 0,
  'queueLength': 0,
  'files': [
    for (final n in names) {'filename': 'Music\\Album\\$n', 'size': 100},
  ],
};

void main() {
  group('SoulseekStore', () {
    test('a replayed message is stored once, in time order', () async {
      final s = SoulseekStore(null);
      final t0 = DateTime(2026, 11, 30, 12);
      expect(
        await s.addIncoming(
          SoulseekMessage(
            username: 'a',
            text: 'later',
            time: t0.add(const Duration(minutes: 5)),
            incoming: true,
            serverId: 2,
          ),
        ),
        isTrue,
      );
      expect(
        await s.addIncoming(
          SoulseekMessage(
            username: 'a',
            text: 'first',
            time: t0,
            incoming: true,
            serverId: 1,
          ),
        ),
        isTrue,
      );
      expect(
        await s.addIncoming(
          SoulseekMessage(
            username: 'a',
            text: 'first',
            time: t0,
            incoming: true,
            serverId: 1,
          ),
        ),
        isFalse,
      );
      expect(s.thread('a').map((m) => m.text), ['first', 'later']);
      expect(s.unreadCount, 2);
      await s.markRead('a', t0.add(const Duration(hours: 1)));
      expect(s.unreadCount, 0);
    });

    test(
      'survives a restart, and keeps at most 500 per conversation',
      () async {
        final dir = await Directory.systemTemp.createTemp('slsk_store');
        addTearDown(() => dir.delete(recursive: true));
        final path = '${dir.path}/chat.json';
        final s = SoulseekStore(path);
        final t0 = DateTime(2026, 11, 30);
        for (var i = 0; i < 510; i++) {
          await s.addOutgoing('b', 'm$i', t0.add(Duration(seconds: i)));
        }
        await s.addIncoming(
          SoulseekMessage(
            username: 'c',
            text: 'hi',
            time: t0,
            incoming: true,
            serverId: 7,
          ),
        );
        expect(await s.addWishlist('aphex twin'), isNull);
        final again = SoulseekStore(path);
        await again.load();
        expect(again.thread('b').length, 500);
        expect(again.thread('b').first.text, 'm10');
        expect(again.thread('c').single.serverId, 7);
        expect(again.unreadCount, 1);
        expect(again.wishlist, ['aphex twin']);
        expect(again.conversations.first.username, 'b'); // newest first
      },
    );

    test('wishlist rules', () async {
      final s = SoulseekStore(null);
      expect(await s.addWishlist('  '), isNotNull);
      expect(await s.addWishlist('Boards of Canada'), isNull);
      expect(
        await s.addWishlist('boards of canada'),
        'Already on your wishlist.',
      );
      expect(await s.addWishlist('x' * 101), isNotNull);
      await s.removeWishlist('Boards of Canada');
      expect(s.wishlist, isEmpty);
    });
  });

  group('session chat', () {
    late FakePlatform platform;
    late ChatEngine engine;
    late SoulseekStore store;
    late SoulseekSession session;
    final now = DateTime(2026, 11, 30, 12);

    setUp(() {
      platform = FakePlatform();
      engine = ChatEngine();
      store = SoulseekStore(null);
      session = SoulseekSession(
        platform: platform,
        config: () => _on,
        engineFor: (_) => engine,
        store: store,
        now: () => now,
      );
    });

    tearDown(() => session.dispose());

    test('the wishlist goes to the engine with the login', () async {
      await store.addWishlist('autechre');
      await session.goOnline();
      expect(engine.lastSetup?.wishlist, ['autechre']);
      // Added while online: sent at once.
      await session.chat.addWishlist('plaid');
      expect(engine.calls.last.$1, 'setWishlist');
      expect(engine.calls.last.$2, {
        'terms': ['autechre', 'plaid'],
      });
    });

    test('a message is stored, then acknowledged', () async {
      await session.goOnline();
      engine.emit('message', {
        'id': 41,
        'username': 'peer',
        'message': 'hello',
        'timestamp': now.millisecondsSinceEpoch,
        'replayed': false,
      });
      await pump();
      expect(store.thread('peer').single.text, 'hello');
      expect(engine.calls.where((c) => c.$1 == 'ackMessage').single.$2, {
        'id': 41,
      });
      expect(session.chat.badgeCount, 1);
    });

    test(
      'messages replayed during the login are acknowledged once online',
      () async {
        engine.hold = Completer<void>();
        final online = session.goOnline();
        await pump();
        expect(session.phase, SoulseekPhase.connecting);
        engine.emit('message', {
          'id': 5,
          'username': 'peer',
          'message': 'while away',
          'timestamp': 0,
          'replayed': true,
        });
        await pump();
        expect(store.thread('peer'), hasLength(1));
        expect(engine.methods, isNot(contains('ackMessage')));
        engine.hold!.complete();
        await online;
        await pump();
        expect(engine.calls.where((c) => c.$1 == 'ackMessage').single.$2, {
          'id': 5,
        });
      },
    );

    test('sending stores the message only once the engine took it', () async {
      await session.goOnline();
      await session.chat.sendMessage('peer', '  hi  ');
      expect(engine.calls.last.$1, 'sendMessage');
      expect(engine.calls.last.$2, {'username': 'peer', 'message': 'hi'});
      expect(store.thread('peer').single.incoming, isFalse);
      // Soulseek messages are one line.
      await session.chat.sendMessage('peer', 'two\n  lines');
      expect(engine.calls.last.$2['message'], 'two lines');
      expect(store.thread('peer'), hasLength(2));

      engine.answers['sendMessage'] = (_) =>
          throw SoulseekEngineException('That user is offline.');
      await expectLater(
        session.chat.sendMessage('peer', 'again'),
        throwsA(isA<SoulseekEngineException>()),
      );
      expect(store.thread('peer'), hasLength(2));
    });

    test('offline: chat calls refuse, stored messages stay readable', () async {
      await store.addOutgoing('peer', 'old', now);
      await expectLater(
        session.chat.sendMessage('peer', 'x'),
        throwsA(isA<SoulseekEngineException>()),
      );
      expect(engine.calls, isEmpty);
      expect(store.thread('peer'), hasLength(1));
    });

    test(
      'one room: lines only from it, and it ends with the session',
      () async {
        engine.answers['joinRoom'] = (a) => {
          'room': a['room'],
          'userCount': 2,
          'users': ['me', 'peer'],
        };
        await session.goOnline();
        await session.chat.joinRoom('indie');
        expect(session.chat.joinedRoom, 'indie');
        expect(session.chat.roomUserCount, 2);

        engine.emit('roomMessage', {
          'room': 'indie',
          'username': 'peer',
          'message': 'yo',
          'timestamp': 0,
        });
        engine.emit('roomMessage', {
          'room': 'other',
          'username': 'x',
          'message': 'not ours',
        });
        engine.emit('roomUser', {
          'room': 'indie',
          'username': 'new',
          'joined': true,
        });
        await pump();
        expect(
          session.chat.roomLines.map((l) => l.text ?? 'join:${l.username}'),
          ['yo', 'join:new'],
        );
        expect(session.chat.roomUserCount, 3);
        expect(session.chat.roomUnread, 1);
        session.chat.roomPageOpen(true);
        expect(session.chat.roomUnread, 0);

        await session.goOffline(OfflineReason.user);
        expect(session.chat.joinedRoom, isNull);
        expect(session.chat.roomLines, isEmpty);
      },
    );

    test('wishlist hits: new files counted once, cleared when seen', () async {
      await store.addWishlist('plaid');
      await session.goOnline();
      engine.emit(
        'wishlistResult',
        _response('peer', ['01.flac', '02.flac'], {'term': 'plaid'}),
      );
      engine.emit(
        'wishlistResult',
        _response('peer', ['02.flac', '03.flac'], {'term': 'plaid'}),
      );
      engine.emit(
        'wishlistResult',
        _response('peer', ['x.flac'], {'term': 'not on the list'}),
      );
      await pump();
      expect(session.chat.newHitsFor('plaid'), 3);
      expect(session.chat.hitsFor('plaid').expand((r) => r.files).length, 3);
      expect(session.chat.badgeCount, 3);
      session.chat.sawHits('plaid');
      expect(session.chat.badgeCount, 0);
      // Hits outlive the session; the term's removal drops them.
      await session.goOffline(OfflineReason.user);
      expect(session.chat.hitsFor('plaid'), isNotEmpty);
      await session.chat.removeWishlist('plaid');
      expect(session.chat.hitsFor('plaid'), isEmpty);
    });

    test(
      'browse: parts by id, then done; offline ends it with an error',
      () async {
        await session.goOnline();
        final got = <SoulseekResponse>[];
        final done = Completer<Object?>();
        session.chat
            .browse('peer')
            .listen(
              got.add,
              onError: done.complete,
              onDone: () => done.isCompleted ? null : done.complete(null),
            );
        await pump();
        final id = engine.calls.lastWhere((c) => c.$1 == 'browse').$2['id'];
        engine.emit('browse', _response('peer', ['a.flac'], {'id': id}));
        engine.emit('browse', _response('peer', ['b.flac'], {'id': 999}));
        engine.emit('browseDone', {'id': id, 'error': null});
        expect(await done.future, isNull);
        expect(got.single.files.single.filename, 'Music\\Album\\a.flac');

        final err = Completer<Object?>();
        session.chat.browse('peer').listen((_) {}, onError: err.complete);
        await pump();
        await session.goOffline(OfflineReason.user);
        expect(await err.future, isA<SoulseekEngineException>());
      },
    );

    test('privileges arrive as an event', () async {
      await session.goOnline();
      engine.emit('privileges', {'days': 12});
      await pump();
      expect(session.chat.privilegeDays, 12);
    });
  });

  group('pages', () {
    testWidgets('sheet section, messages, thread, wishlist and files', (
      t,
    ) async {
      final store = SoulseekStore(null);
      final session = SoulseekSession(
        platform: FakePlatform(),
        config: () => _on,
        engineFor: (_) => ChatEngine(),
        store: store,
      );
      addTearDown(session.dispose);
      await store.addIncoming(
        SoulseekMessage(
          username: 'peer',
          text: 'hello there',
          time: DateTime(2026),
          incoming: true,
          serverId: 1,
        ),
      );
      await store.addWishlist('plaid');
      Future<void> show(Widget w) async {
        await t.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            home: Scaffold(body: w),
          ),
        );
        await t.pump();
      }

      await show(
        SingleChildScrollView(child: SoulseekChatSection(session: session)),
      );
      expect(find.text('Messages'), findsOneWidget);
      expect(find.text('Rooms'), findsOneWidget);
      expect(find.text('Wishlist'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);

      await show(SoulseekMessagesPage(session: session));
      expect(find.text('peer'), findsOneWidget);

      // Opened over the Messages list, as in the app: marking read must not
      // rebuild the list mid-build.
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SoulseekMessagesPage(session: session)),
        ),
      );
      await t.tap(find.text('peer'));
      await t.pumpAndSettle();
      expect(find.text('hello there'), findsOneWidget);
      expect(find.text('Go online in Soulseek to send'), findsOneWidget);
      await t.pump();
      expect(store.unreadCount, 0); // open = read

      await show(SoulseekWishlistPage(session: session));
      expect(find.text('plaid'), findsOneWidget);

      await show(SoulseekRoomsPage(session: session));
      expect(
        find.textContaining('Go online in Soulseek to see the rooms'),
        findsOneWidget,
      );

      await show(
        SoulseekFilesPage(
          session: session,
          title: 'peer',
          responses: const [
            SoulseekResponse(
              username: 'peer',
              files: [
                SoulseekFile(
                  filename: 'Music\\Album\\01 - One.flac',
                  size: 1 << 20,
                ),
              ],
              hasFreeUploadSlot: true,
              uploadSpeed: 0,
              queueLength: 0,
            ),
          ],
        ),
      );
      expect(find.text('Album'), findsOneWidget);
      expect(
        find.text('01 - One.flac'),
        findsOneWidget,
      ); // one folder starts open
      expect(t.takeException(), isNull);
    });
  });
}
