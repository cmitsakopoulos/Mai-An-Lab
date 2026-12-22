import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/ui/frost.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/soulseek/iphone_soulseek_account.dart';
import 'package:mai_an_lab/soulseek/soulseek_chat_ui.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_ui.dart';
import 'package:mai_an_lab/sources/source_config.dart';

import 'soulseek_test.dart' show file;
import 'support/iphone_peer_engine.dart';
import 'support/fake_soulseek_platform.dart';

Widget fixture(
  Widget child, {
  Brightness brightness = Brightness.dark,
  double size = 2,
  double keyboard = 0,
  bool reduce = true,
}) => MaterialApp(
  theme: Tokens.theme(
    brightness: brightness,
  ).copyWith(platform: TargetPlatform.iOS),
  builder: (context, route) => GlassScope(
    opacity: reduce ? 1 : .15,
    child: MediaQuery(
      data: MediaQuery.of(context).copyWith(
        disableAnimations: reduce,
        highContrast: reduce,
        textScaler: TextScaler.linear(size),
        viewPadding: const EdgeInsets.fromLTRB(0, 40, 0, 20),
        viewInsets: EdgeInsets.only(bottom: keyboard),
      ),
      child: route!,
    ),
  ),
  home: Scaffold(body: child),
);

class _Account extends IPhoneSoulseekAccount {
  const _Account();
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
  late IPhonePeerEngine engine;
  late SoulseekSession phone;
  late SearchTabController ctrl;
  late List<String> notes;
  setUp(() {
    engine = IPhonePeerEngine();
    notes = [];
    phone = SoulseekSession(
      platform: FakePlatform(),
      config: () => const SoulseekConfig(enabled: true, listenPort: 50300),
      engineFor: (_) => null,
      iphoneCompanion: IPhoneCompanionRoute(
        open: () async {},
        close: () async {},
      ),
      initialIPhoneMode: IPhoneSoulseekMode.direct,
      iphoneAccount: const _Account(),
      iphoneDirectEngine: () => engine,
    );
    ctrl = SearchTabController(
      repository: () => null,
      soulseek: phone,
      onSnack: notes.add,
    );
  });
  tearDown(() {
    ctrl.dispose();
    phone.dispose();
  });

  Future<void> start({bool single = false, bool album = false}) async {
    await phone.goOnline(explicitStart: true);
    await ctrl.setSource('soulseek');
    engine.responses = [
      for (final peer in ['first', if (!single) 'second'])
        SoulseekResponse(
          username: peer,
          hasFreeUploadSlot: true,
          uploadSpeed: peer == 'first' ? 1000 : 100,
          queueLength: 0,
          files: [file('01 - One.flac'), if (album) file('02 - Two.flac')],
        ),
    ];
    await ctrl.search('one');
    await settle();
    final tracks = ctrl.iphoneMatches
        .where((t) => t['username'] == 'first')
        .toList();
    await ctrl.downloadSoulseek(tracks, tier: 'cd');
    await settle();
  }

  test('Paused album retains received bytes and waiting tracks', () async {
    await start(album: true);
    final first = engine.downloads.values.first;
    first.add(const TransferUpdate(TransferState.queuedRemotely));
    await settle();
    first.add(const TransferUpdate(TransferState.transferring, bytes: 205));
    await settle();
    await phone.pauseDirectQueue();
    await settle();
    final rows = phone.directQueue!.items;
    expect(rows.first.message, 'Paused at 205 bytes of 1000 bytes.');
    expect(rows.first.bytes, 205);
    expect(rows.last.message, 'Paused before the download started.');
  });

  test('Direct failed replacement leaves the first file resumable', () async {
    await start();
    final first = phone.transfers.first;
    engine.reject = true;
    phone.trySomeoneElse!(first);
    await settle();
    expect(first.sourceNote, contains('Saving failed'));
    expect(engine.queue.first['queueState'], 'active');
  });
  test('A single source does not cancel the original', () async {
    await start(single: true);
    phone.trySomeoneElse!(phone.transfers.first);
    await settle();
    expect(
      phone.transfers.single.sourceNote,
      contains('No new matching source'),
    );
    expect(engine.queries, ['one', 'One']);
    expect(engine.queue.single['queueState'], 'active');
  });
  test('Direct changes peer without jumping to the end of an album', () async {
    await start(album: true);
    expect(engine.queue, hasLength(2));
    phone.trySomeoneElse!(phone.directQueue!.items.last);
    expect(engine.engineCalls.where((e) => e.$1 == 'queueReplace'), isEmpty);
    final active = phone.directQueue!.active!;
    phone.trySomeoneElse!(active);
    phone.trySomeoneElse!(active);
    await settle();
    expect(engine.queue.map((item) => item['username']), ['second', 'first']);
    expect(engine.queue.first['queueState'], 'active');
    expect(
      engine.engineCalls.where((e) => e.$1 == 'queueReplace'),
      hasLength(1),
    );
    expect(phone.transfers, hasLength(2));
    expect(phone.directQueue!.active!.username, 'second');
    expect(phone.directQueue!.active!.requestedTier?.wire, 'flac_16');
    expect(phone.directQueue!.active!.triedPeers, {'first', 'second'});
    expect(engine.queries, ['one']);
  });

  SoulseekResponse offer(
    String peer, {
    String name = '01 - One.flac',
    int size = 1000,
  }) => SoulseekResponse(
    username: peer,
    hasFreeUploadSlot: true,
    uploadSpeed: 100,
    queueLength: 0,
    files: [file(name, size: size)],
  );
  test(
    'A fresh single-track lookup ignores old peers and unrelated recordings',
    () async {
      await start(single: true);
      final active = phone.directQueue!.active!
        ..triedPeers = {'first', 'second'};
      engine.responses = [
        offer('SECOND'),
        offer('wrong', name: '02 - Two.flac'),
        offer('size', size: 3000),
        offer('third'),
      ];
      phone.trySomeoneElse!(active);
      await settle();
      expect(engine.queries, ['one', 'One']);
      expect(phone.directQueue!.active!.username, 'third');
      expect(ctrl.iphoneMatches.single['username'], 'first');
    },
  );

  test(
    'Stopped or moving downloads cannot be switched by a late answer',
    () async {
      await start(single: true);
      final live = engine.liveSearch = StreamController<SoulseekResponse>();
      final active = phone.directQueue!.active!;
      phone.trySomeoneElse!(active);
      phone.trySomeoneElse!(active);
      await settle();
      expect(active.sourceNote, contains('Looking for another copy'));
      expect(engine.queries, ['one', 'One']);
      engine.downloads.values.first.add(
        const TransferUpdate(TransferState.transferring, bytes: 205),
      );
      await settle();
      live.add(offer('second'));
      await live.close();
      await settle();
      expect(phone.directQueue!.active!.username, 'first');
      expect(phone.directQueue!.active!.bytes, 205);
      expect(engine.engineCalls.where((e) => e.$1 == 'queueReplace'), isEmpty);
    },
  );

  testWidgets(
    'The action reports progress and a missing candidate inline at 200%',
    (t) async {
      await t.runAsync(() => start(single: true));
      final live = engine.liveSearch = StreamController<SoulseekResponse>();
      t.view.physicalSize = const Size(320, 640);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        fixture(
          ListenableBuilder(
            listenable: phone.listenable,
            builder: (_, _) => SoulseekDownloadRow(
              transfer: phone.transfers.single,
              session: phone,
            ),
          ),
        ),
      );
      await t.tap(find.text('Try someone else'));
      await t.pump();
      expect(find.textContaining('Looking for another copy'), findsOneWidget);
      expect(find.text('Try someone else'), findsNothing);
      unawaited(live.close());
      await t.pump();
      await t.runAsync(settle);
      await t.pumpAndSettle();
      expect(
        phone.transfers.single.sourceNote,
        contains('No new matching source'),
      );
      expect(find.textContaining('No new matching source'), findsOneWidget);
      expect(find.text('Try someone else'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );

  test('Companion does not wait for itself or restart a partial', () async {
    await phone.chooseIPhoneMode(IPhoneSoulseekMode.companion);
    await phone.startCompanion(engine, publicNetwork: true);
    await ctrl.setSource('soulseek');
    engine.responses = [offer('first'), offer('second')];
    await ctrl.search('one');
    final track = ctrl.iphoneMatches.firstWhere(
      (t) => t['username'] == 'first',
    );
    await ctrl.downloadSoulseek([track]);
    final first = phone.transfers.single;
    first.bytes = 202;
    phone.trySomeoneElse!(first);
    await settle();
    expect(first.sourceNote, contains('restart'));
    expect(phone.transfers.single.state, TransferState.requested);
    first.bytes = 0;
    phone.trySomeoneElse!(first);
    await settle();
    expect(first.state, TransferState.cancelled);
    expect(phone.transfers.first.username, 'second');
    expect(phone.transfers.first.triedPeers, {'first', 'second'});
  });

  test(
    'A restored queue can find a fully tagged exact copy without revisiting old peers',
    () async {
      final saved = file('01 - One.flac');
      engine.queueState = 'running';
      engine.queue.add({
        'key': 'saved',
        'username': 'first',
        'filename': saved.filename,
        'size': saved.size,
        'bytes': 306,
        'queueState': 'active',
        'triedPeers': ['first', 'old'],
      });
      await phone.goOnline(explicitStart: true);
      expect(phone.directQueue!.active!.bytes, 306);
      engine.responses = [
        offer('old'),
        offer('different', size: 1001),
        for (final (peer, path) in [
          ('unrelated', saved.filename.replaceFirst('Artist', 'Someone Else')),
          ('new', saved.filename),
        ])
          SoulseekResponse(
            username: peer,
            hasFreeUploadSlot: true,
            uploadSpeed: 1200,
            queueLength: 0,
            files: [
              SoulseekFile(
                filename: path,
                size: 1000,
                bitDepth: 16,
                sampleRate: 44100,
              ),
            ],
          ),
      ];
      phone.trySomeoneElse!(phone.directQueue!.active!);
      await settle();
      expect(engine.queries, ['One']);
      expect(phone.directQueue!.active!.username, 'new');
      expect(phone.directQueue!.active!.bytes, 0);
      expect(phone.directQueue!.active!.hasOriginal, isTrue);
    },
  );

  for (final companion in [false, true]) {
    Future<void> openThread(WidgetTester t) async {
      t.view.physicalSize = const Size(320, 540);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      if (companion) {
        await phone.chooseIPhoneMode(IPhoneSoulseekMode.companion);
        await phone.startCompanion(engine, publicNetwork: true);
      } else {
        await phone.goOnline(explicitStart: true);
      }
      expect(phone.communityAvailable, isTrue);
      await t.pumpWidget(
        fixture(
          SoulseekThreadPage(session: phone, username: 'peer'),
          size: 1.8,
          brightness: companion ? Brightness.light : Brightness.dark,
        ),
      );
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'my draft');
      await t.pumpAndSettle();
    }

    for (final about in [false, true]) {
      testWidgets(
        'Browse files, first folder opens and draft survives, About=$about Companion=$companion',
        (t) async {
          await openThread(t);
          expect(
            t.getSize(find.byTooltip('Browse files')).height,
            greaterThanOrEqualTo(44),
          );
          if (about) {
            await t.tap(find.byTooltip('About peer'));
            await t.pumpAndSettle();
            await t.ensureVisible(find.text('Browse files'));
            await t.pumpAndSettle();
            await t.tap(find.text('Browse files'));
          } else {
            await t.tap(find.byTooltip('Browse files'));
          }
          await t.pumpAndSettle();
          expect(
            engine.engineCalls
                .where((e) => e.$1 == 'browse')
                .single
                .$2['username'],
            'peer',
          );
          expect(find.byType(SoulseekFilesPage), findsOneWidget);
          expect(find.text('Album').hitTestable(), findsOneWidget);
          await t.tap(find.text('Album'));
          await t.pumpAndSettle();
          expect(find.text('01 - One.flac').hitTestable(), findsOneWidget);
          await t.tap(find.byTooltip('Back'));
          await t.pumpAndSettle();
          expect(find.byType(SoulseekThreadPage), findsOneWidget);
          expect(find.text('my draft'), findsOneWidget);
          expect(
            engine.engineCalls.where((e) => e.$1 == 'sendMessage'),
            isEmpty,
          );
          await t.pumpWidget(const SizedBox());
        },
      );
    }
    testWidgets(
      'Offline, refusal and empty shares are distinct, Companion=$companion',
      (t) async {
        engine.offline = true;
        await openThread(t);
        await t.tap(find.byTooltip('About peer'));
        await t.pumpAndSettle();
        expect(find.text('Offline'), findsOneWidget);
        expect(
          t
              .widget<OutlinedButton>(
                find.widgetWithText(OutlinedButton, 'Browse files'),
              )
              .onPressed,
          isNull,
        );
        Navigator.of(t.element(find.text('Offline'))).pop();
        await t.pumpAndSettle();
        for (final error in ['Peer offline', 'Access denied', null]) {
          engine.empty = true;
          engine.browseError = error;
          await t.tap(find.byTooltip('Browse files'));
          await t.pumpAndSettle();
          expect(
            find.text(error ?? 'peer shares no music Mai-An can play.'),
            findsOneWidget,
          );
          if (error != null) {
            expect(find.textContaining('shares no music'), findsNothing);
          }
          await t.tap(find.byTooltip('Back'));
          await t.pumpAndSettle();
        }
        await t.pumpWidget(const SizedBox());
      },
    );
  }
}
