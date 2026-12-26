import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/download_history.dart';
import 'package:mai_an_core/download_jobs.dart' as remote;
import 'package:mai_an_lab/downloads/download_queue.dart';
import 'package:mai_an_lab/downloads/downloads_page.dart';
import 'package:mai_an_lab/downloads/household_downloads.dart';
import 'package:mai_an_lab/soulseek/iphone_sharing.dart';
import 'package:mai_an_lab/soulseek/iphone_sharing_page.dart';
import 'package:mai_an_lab/soulseek/soulseek_chat_ui.dart';
import 'package:mai_an_lab/soulseek/soulseek_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_shares.dart';
import 'package:mai_an_lab/soulseek/soulseek_store.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'package:mai_an_lab/sync/p2p_link.dart';
import 'package:mai_an_lab/sync/qr_scan_page.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'support/fake_soulseek_platform.dart';

class _Host implements DownloadHost {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Household extends ChangeNotifier implements HouseholdDownloads {
  @override
  List<remote.DownloadJob> jobs = [];
  @override
  List<DownloadRecord> history = [
    for (var i = 0; i < 6; i++)
      DownloadRecord(
        id: 'r$i',
        title: 'Invented Song $i',
        artist: 'Invented Artist',
        kind: 'track',
        source: 'soulseek',
        deviceUid: 'd',
        startedAt: 1766480000000 + i,
        outcome: i.isOdd ? DownloadOutcome.failed : DownloadOutcome.done,
        reason: i.isOdd ? 'Invented reason' : null,
      ),
  ];
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// Answers rooms and messages from memory: nothing goes online.
class _Engine implements SoulseekEngine {
  final _events = StreamController<EngineEvent>.broadcast();
  @override
  Stream<EngineEvent> get events => _events.stream;
  @override
  Stream<EngineEnd> get ended => const Stream.empty();
  @override
  Future<Map<String, Object?>> call(
    String method, [
    Map<String, Object?> args = const {},
  ]) async => method == 'joinRoom'
      ? {
          'room': args['room'],
          'users': ['a', 'b'],
        }
      : const {};
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Lib implements P2pLib {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// IK10: the other pages opened over the shell keep clear of the island on
/// an iPhone on its side: Downloads, Sharing, the Soulseek pages and the QR
/// scanner (with an invented camera: the real one is never asked for).
void main() {
  const side = Size(874, 402);
  const upright = Size(402, 874);
  const uprightInsets = FakeViewPadding(top: 62, bottom: 34);
  // iOS gives both sides the same inset whichever way the phone is turned;
  // one side alone shows that each is respected.
  const turned = {
    'on its side': FakeViewPadding(left: 62, right: 62, bottom: 20),
    'island left': FakeViewPadding(left: 62, bottom: 20),
    'island right': FakeViewPadding(right: 62, bottom: 20),
  };

  void screen(WidgetTester t, Size size, FakeViewPadding inset) {
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = size
      ..padding = inset
      ..viewPadding = inset;
    addTearDown(t.view.reset);
  }

  Future<void> show(WidgetTester t, Widget page) async {
    await t.pumpWidget(MaterialApp(theme: Tokens.theme(), home: page));
    await t.pump();
    await t.pump(const Duration(seconds: 1));
  }

  Future<void> downloads(WidgetTester t) async {
    final queue = DownloadQueue(_Host())..household = _Household();
    await show(t, DownloadsPage(queue: queue, onSnack: (_) {}));
  }

  Future<void> sharing(WidgetTester t) async {
    final dir = Directory.systemTemp.createTempSync('iphone_sharing_page');
    addTearDown(() => dir.deleteSync(recursive: true));
    final docs = Directory('${dir.path}/Documents')..createSync();
    final s = IPhoneSharing(
      documents: docs,
      folder: IPhoneShareFolder(docs, dir.path),
      libraryStore: IPhoneLibraryShareStore(dir.path),
      ledger: IPhoneDownloadLedger(docs.path, dir.path),
      history: IPhoneUploadHistory(dir.path),
      music: () => '${docs.path}/Music',
      libraryFacts: () async => const LibraryFacts(paths: []),
      accountIdentity: () async => 'direct/fixture/invented',
    );
    await show(t, IPhoneSharingPage(sharing: s, pickFolder: (_) async => null));
  }

  Future<(SoulseekSession, SoulseekStore, _Engine)> soulseek() async {
    final store = SoulseekStore(null);
    final engine = _Engine();
    final session = SoulseekSession(
      platform: FakePlatform(),
      config: () => const SoulseekConfig(
        enabled: true,
        username: 'me',
        password: 'invented',
        listenPort: 50300,
      ),
      engineFor: (_) => engine,
      store: store,
    );
    addTearDown(session.dispose);
    for (var i = 0; i < 3; i++) {
      await store.addIncoming(
        SoulseekMessage(
          username: 'peer',
          text: 'invented words $i',
          time: DateTime(2026, 1, 1, 12, i),
          incoming: true,
          serverId: i,
        ),
      );
    }
    await store.addWishlist('invented wish');
    return (session, store, engine);
  }

  Future<void> messages(WidgetTester t) async =>
      show(t, SoulseekMessagesPage(session: (await soulseek()).$1));
  Future<void> thread(WidgetTester t) async => show(
    t,
    SoulseekThreadPage(session: (await soulseek()).$1, username: 'peer'),
  );
  Future<void> rooms(WidgetTester t) async =>
      show(t, SoulseekRoomsPage(session: (await soulseek()).$1));
  Future<void> wishlist(WidgetTester t) async =>
      show(t, SoulseekWishlistPage(session: (await soulseek()).$1));
  Future<void> files(WidgetTester t) async => show(
    t,
    SoulseekFilesPage(session: (await soulseek()).$1, title: 'Files'),
  );
  Future<void> room(WidgetTester t) async {
    final (session, _, engine) = await soulseek();
    await t.runAsync(() async {
      await session.goOnline();
      await session.chat.joinRoom('invented room');
      engine._events.add(
        const EngineEvent('roomMessage', {
          'room': 'invented room',
          'username': 'peer',
          'message': 'invented talk',
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await show(t, SoulseekRoomPage(session: session));
  }

  /// The scanner with [camera] answering in place of the phone's.
  Future<void> scanner(
    WidgetTester t,
    Future<Object?> Function(MethodCall) camera,
  ) async {
    final m = t.binding.defaultBinaryMessenger;
    const channel = MethodChannel('plugins.flutter.io/camera');
    m.setMockMethodCallHandler(channel, camera);
    addTearDown(() => m.setMockMethodCallHandler(channel, null));
    await show(t, QrScanPage(lib: _Lib()));
  }

  Future<void> denied(WidgetTester t) => scanner(
    t,
    (_) async => throw PlatformException(code: 'CameraAccessDenied'),
  );

  /// Every word and icon on screen: how far left and right they go.
  (double, double) edges(WidgetTester t) {
    var left = double.infinity, right = 0.0;
    for (final e
        in find
            .byWidgetPredicate((w) => w is RichText || w is EditableText)
            .hitTestable()
            .evaluate()) {
      final box = e.renderObject! as RenderBox;
      final r = box.localToGlobal(Offset.zero) & box.size;
      if (r.left < left) left = r.left;
      if (r.right > right) right = r.right;
    }
    return (left, right);
  }

  final pages = <String, (Future<void> Function(WidgetTester), String)>{
    'Downloads': (downloads, 'Now'),
    'Sharing': (sharing, 'Sharing'),
    'Messages': (messages, 'peer'),
    'a conversation': (thread, 'invented words 2'),
    'Rooms': (rooms, 'Rooms'),
    'a room': (room, 'invented room'),
    'Wishlist': (wishlist, 'invented wish'),
    'Files': (files, 'No files.'),
    'QR scanner': (denied, 'Open settings'),
  };

  for (final MapEntry(key: name, value: (open, shows)) in pages.entries) {
    for (final MapEntry(key: way, value: inset) in turned.entries) {
      testWidgets(
        '$name, $way: clear of the island',
        (t) async {
          screen(t, side, inset);
          await open(t);
          expect(find.text(shows), findsWidgets);
          final (left, right) = edges(t);
          expect(left, greaterThanOrEqualTo(inset.left));
          expect(right, lessThanOrEqualTo(side.width - inset.right));
          expect(find.byTooltip('Back').hitTestable(), findsOneWidget);
          expect(t.takeException(), isNull);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      );
    }

    testWidgets('$name upright: nothing moves', (t) async {
      screen(t, upright, uprightInsets);
      await open(t);
      expect(edges(t).$1, lessThan(30));
      expect(t.takeException(), isNull);
    }, variant: TargetPlatformVariant.mobile());

    // Sharing exists on an iPhone alone.
    if (name != 'Sharing') {
      testWidgets(
        '$name on its side: Android is left as it was',
        (t) async {
          screen(t, side, turned['on its side']!);
          await open(t);
          expect(edges(t).$1, lessThan(62));
        },
        variant: TargetPlatformVariant.only(TargetPlatform.android),
      );
    }
  }

  // The largest text an iPhone has, with the camera refused, then running.
  for (final (where, size, inset) in [
    ('upright', upright, uprightInsets),
    ('on its side', side, turned['on its side']!),
  ]) {
    testWidgets(
      'QR scanner $where, largest text: settings in reach',
      (t) async {
        screen(t, size, inset);
        t.platformDispatcher.textScaleFactorTestValue = 3.12;
        addTearDown(t.platformDispatcher.clearAllTestValues);
        await denied(t);
        expect(t.takeException(), isNull);
        final settings = find.text('Open settings');
        await t.dragUntilVisible(
          settings,
          find.textContaining('needs the camera'),
          const Offset(0, -40),
        );
        await t.pumpAndSettle();
        expect(settings.hitTestable(), findsOneWidget);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'QR scanner $where, largest text: the camera keeps its room',
      (t) async {
        screen(t, size, inset);
        t.platformDispatcher.textScaleFactorTestValue = 3.12;
        addTearDown(t.platformDispatcher.clearAllTestValues);
        await scanner(t, (_) => Completer<Object?>().future);
        expect(t.takeException(), isNull);
        // All that's above the words is the camera's.
        final words = find.ancestor(
          of: find.textContaining('On the computer'),
          matching: find.byType(SingleChildScrollView),
        );
        expect(t.getRect(words).top, greaterThan(size.height / 2));
        expect(t.getRect(words).bottom, lessThanOrEqualTo(size.height));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }
}
