// The iPhone's Direct route on the shared 5.2.1 session (D22–D24): one login
// per account with the paired Mac, the user's Use it there / Take over
// choice, no reconnect after a kick, the Mac taking over, and an interrupted
// album that resumes from its saved partials. Synthetic peers and accounts.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/search/search_cards.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/soulseek/iphone_soulseek_account.dart';
import 'package:mai_an_lab/soulseek/soulseek_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_native_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_through_mac.dart';
import 'package:mai_an_lab/soulseek/soulseek_ui.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'soulseek_test.dart' show ManualEngine, file;
import 'support/fake_soulseek_platform.dart';

class _FixtureAccount extends IPhoneSoulseekAccount {
  const _FixtureAccount();
  @override
  Future<({String username, String password})?> read() async =>
      (username: 'fixture-user', password: 'fixture-pass');
}

Future<void> settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late ManualEngine direct;
  late SoulseekSession phone;
  late bool macOnline;
  late List<(String, Map<String, Object?>)> macCalls;
  late SoulseekThroughMac mac;

  setUp(() {
    direct = ManualEngine();
    macOnline = true;
    macCalls = [];
    phone = SoulseekSession(
      platform: FakePlatform(),
      config: () => const SoulseekConfig(enabled: true, listenPort: 50300),
      engineFor: (_) => throw StateError('Android engine requested'),
      initialIPhoneMode: IPhoneSoulseekMode.direct,
      iphoneAccount: const _FixtureAccount(),
      iphoneDirectEngine: () => direct,
      reconnectFloor: const Duration(milliseconds: 5),
    );
    mac = SoulseekThroughMac(
      name: 'Studio Mac',
      askFor: const Duration(milliseconds: 50),
      pollEvery: const Duration(milliseconds: 1),
      call: (method, params) async {
        macCalls.add((method, params));
        switch (method) {
          case 'state':
            return {'connected': macOnline};
          case 'release':
            macOnline = false;
            return {};
          case 'search':
            return {'searchId': 'm1'};
          case 'poll':
            return {
              'responses': [
                {
                  'username': 'mac-peer',
                  'hasFreeUploadSlot': true,
                  'uploadSpeed': 10,
                  'queueLength': 0,
                  'files': [
                    {'filename': '@@m\\A\\01 - Via Mac.flac', 'size': 100},
                  ],
                },
              ],
              'next': 1,
              'done': true,
            };
          case 'download':
            return {'queued': (params['files'] as List).length};
        }
        return {};
      },
    );
    // As main.dart wires it: ask the paired Mac before logging in here.
    phone.beforeLogin = () => mac.checkBeforeLogin(phone, by: 'iPhone');
  });
  tearDown(() => phone.dispose());

  test('Mac online: Start session asks, logs nothing in, and offers the '
      'choice', () async {
    await expectLater(
      phone.goOnline(explicitStart: true),
      throwsA(
        isA<SoulseekBlockedException>()
            .having((e) => e.block, 'block', SoulseekBlock.inUseElsewhere)
            .having((e) => e.message, 'message', contains('take over')),
      ),
    );
    expect(direct.connects, 0);
    expect(macCalls.map((c) => c.$1), ['state']);
    expect(phone.isConnected, isFalse);
  });

  test('Use it there: a search while the Mac is online runs on the Mac and '
      'Get queues there, with no login on the iPhone', () async {
    final ctrl = SearchTabController(repository: () => null, soulseek: phone)
      ..throughMac = () => mac;
    addTearDown(ctrl.dispose);
    await ctrl.setSource('soulseek');
    unawaited(ctrl.search('via mac'));
    await Future<void>.delayed(const Duration(milliseconds: 5));
    for (var i = 0; i < 50 && ctrl.soulseekSearching; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(ctrl.soulseekThrough, 'Studio Mac');
    expect(direct.connects, 0);
    expect(direct.queries, isEmpty);
    expect(macCalls.map((c) => c.$1), containsAllInOrder(['state', 'search']));
    // Get queues the job on the Mac; nothing downloads on the iPhone.
    final rows = ctrl.iphoneMatches;
    expect(rows, isNotEmpty);
    await ctrl.downloadSoulseek([rows.first]);
    expect(macCalls.last.$1, 'download');
    expect(macCalls.last.$2['username'], 'mac-peer');
    expect(direct.connects, 0);
    expect(phone.transfers, isEmpty);
  });

  test('Take over: the Mac logs out first, the iPhone waits out the floor '
      'and logs in', () async {
    await phone.goOnline(explicitStart: true, takeOver: true);
    expect(macCalls.map((c) => c.$1), ['state', 'release']);
    expect(macCalls.last.$2['by'], 'iPhone');
    expect(direct.connects, 1);
    expect(phone.isConnected, isTrue);
    expect(phone.takingOver, isFalse);
  });

  test('kicked: offline with its own reason, a job never logs back in, '
      'Start session does', () async {
    macOnline = false;
    await phone.goOnline(explicitStart: true);
    expect(phone.isConnected, isTrue);
    direct.endedCtl.add(
      const EngineEnd(EngineEndReason.kicked, 'Logged in elsewhere'),
    );
    await settle();
    expect(phone.isConnected, isFalse);
    expect(phone.kicked, isTrue);
    expect(phone.lastOffline, OfflineReason.kicked);
    expect(phone.note, contains('does not reconnect by itself'));
    // A job by itself (resume: false) is refused: no automatic reconnect.
    await expectLater(
      phone.download('peer', file('01 - One.flac'), resume: false),
      throwsA(
        isA<SoulseekBlockedException>().having(
          (e) => e.block,
          'block',
          SoulseekBlock.kicked,
        ),
      ),
    );
    expect(direct.connects, 1);
    // The user's Start session is deliberate: it logs in again (after the
    // reconnect floor, which protects the account either way).
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await phone.goOnline(explicitStart: true);
    expect(direct.connects, 2);
    expect(phone.kicked, isFalse);
  });

  test('the Mac takes over: the iPhone logs out, the album pauses with its '
      'partials and Resume album continues it', () async {
    macOnline = false;
    await phone.goOnline(explicitStart: true);
    await phone.queueDirectSelection([
      (peer: 'peer', file: file('01 - One.flac')),
      (peer: 'peer', file: file('02 - Two.flac')),
    ]);
    await settle();
    direct.downloads[file('01 - One.flac').filename]!.add(
      const TransferUpdate(TransferState.transferring, bytes: 400),
    );
    await settle();
    expect(phone.directQueue!.running, isTrue);

    // soulseek.release from the Mac (D22, the other direction).
    await phone.goOffline(OfflineReason.tookOver, detail: 'Studio Mac');
    await settle();
    expect(phone.isConnected, isFalse);
    expect(phone.lastOffline, OfflineReason.tookOver);
    expect(phone.kicked, isFalse);
    expect(phone.note, contains('Studio Mac took over Soulseek'));
    expect(phone.directQueue!.paused, isTrue);
    expect(phone.directQueue!.items.first.bytes, 400);
    expect(direct.queue.first['queueState'], 'pending');

    await Future<void>.delayed(const Duration(milliseconds: 10));
    await phone.resumeDirectQueue();
    await settle();
    expect(direct.connects, 2);
    expect(phone.directQueue!.running, isTrue);
  });

  test('an interrupted Direct transfer is a paused one, not a failure', () {
    final u = NativeSoulseekEngine.parseTransfer({
      'state': 'interrupted',
      'bytes': 512,
      'message': 'The peer went away.',
    });
    expect(u!.state, TransferState.paused);
    expect(u.bytes, 512);
    final r = NativeSoulseekEngine.parseResponse({
      'username': 'p',
      'files': [
        {'filename': 'Café.flac', 'size': 1, 'latin1Filename': true},
      ],
    });
    expect(r!.files.single.latin1Filename, isTrue);
  });

  testWidgets('iPhone sheet keeps Downloads readable above Sharing at 3.1×', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(
          brightness: Brightness.light,
        ).copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(3.1)),
          child: child!,
        ),
        home: const Scaffold(),
      ),
    );
    unawaited(showSoulseekSheet(tester.element(find.byType(Scaffold)), phone));
    await tester.pumpAndSettle();
    final heading = find.text('Downloads (0)');
    await tester.scrollUntilVisible(
      heading,
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(heading).right, lessThanOrEqualTo(300));
    expect(tester.takeException(), isNull);
  });

  testWidgets('UI sheet: Mac online dialog offers Use it there and Take over', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412 * 2, 900 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => unawaited(showSoulseekSheet(context, phone)),
              child: const Text('Open sheet'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open sheet'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start session'));
    await tester.pumpAndSettle();

    expect(find.text('Soulseek is online elsewhere'), findsOneWidget);
    expect(find.text('Use it there'), findsOneWidget);
    expect(find.text('Take over'), findsOneWidget);

    await tester.tap(find.text('Use it there'));
    await tester.pumpAndSettle();

    expect(find.text('Soulseek is online elsewhere'), findsNothing);
    expect(find.text('Start session'), findsNothing);
    expect(direct.connects, 0);
    expect(phone.isConnected, isFalse);
    expect(macCalls.map((c) => c.$1), ['state']);

    await tester.tap(find.text('Open sheet'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start session'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Take over'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();

    expect(macCalls.map((c) => c.$1), ['state', 'state', 'state', 'release']);
    expect(direct.connects, 1);
    expect(phone.isConnected, isTrue);
  });

  testWidgets(
    'UI SearchScreen: Use it there shows online Mac results and Get queues on the Mac',
    (tester) async {
      tester.view.physicalSize = const Size(412 * 2, 900 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);

      final lib = LibraryController(() async => throw UnimplementedError());
      final landing = LandingController(lib);
      final ctrl = SearchTabController(repository: () => null, soulseek: phone)
        ..throughMac = () => mac;
      addTearDown(ctrl.dispose);
      await ctrl.setSource('soulseek');

      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(),
          home: Scaffold(
            body: SearchScreen(
              landing: landing,
              controller: ctrl,
              onPlayTrack: (_) {},
              onOpenInLibrary: (_, _) {},
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.runAsync(() async {
        await ctrl.search('via mac');
        for (var i = 0; i < 50 && ctrl.soulseekSearching; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
      });
      await tester.pumpAndSettle();

      expect(ctrl.soulseekThrough, 'Studio Mac');
      expect(find.byType(SearchResultRow), findsOneWidget);
      expect(find.text('Offline'), findsNothing);
      expect(find.textContaining('Studio Mac'), findsOneWidget);

      await tester.tap(find.byType(SearchResultRow));
      await tester.pumpAndSettle();

      expect(macCalls.last.$1, 'download');
      expect(macCalls.last.$2['username'], 'mac-peer');
      expect(direct.connects, 0);
      expect(phone.transfers, isEmpty);
    },
  );
}
