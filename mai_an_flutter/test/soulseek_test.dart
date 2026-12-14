import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/search/local_search.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/sources/streamrip_search.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/search/search_refine.dart';
import 'package:mai_an_lab/search/search_cards.dart';
import 'package:mai_an_lab/search/search_result_menu.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/soulseek/companion_lab_engine.dart';
import 'package:mai_an_lab/soulseek/companion_lab_page.dart';
import 'package:mai_an_lab/soulseek/iphone_direct_search.dart';
import 'package:mai_an_lab/soulseek/iphone_direct_wire.dart';
import 'package:mai_an_lab/soulseek/iphone_soulseek_account.dart';
import 'package:mai_an_lab/soulseek/iphone_soulseek_preference.dart';
import 'package:mai_an_lab/soulseek/soulseek_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_platform.dart';
import 'package:mai_an_lab/soulseek/soulseek_results.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_ui.dart';
import 'package:mai_an_lab/sources/source_config.dart';

import 'support/fake_soulseek_platform.dart';
import 'support/simulated_soulseek_engine.dart';

/// An engine whose downloads the test drives by hand.
class ManualEngine implements SoulseekEngine {
  bool connected = false;
  int connects = 0;
  String? boundTo;
  String? passwordSeen;
  EngineSetup? lastSetup;
  final drainCalls = <bool>[];
  final endedCtl = StreamController<EngineEnd>.broadcast();
  final downloads = <String, StreamController<TransferUpdate>>{};

  /// Holds connect() open until completed, when set.
  Completer<void>? hold;

  /// The iPhone engine's refusal of an unverified VPN route, when set.
  String? routeRefusal;

  @override
  Future<void> connect({
    required String username,
    required String password,
    required int listenPort,
    required String networkId,
    EngineSetup setup = const EngineSetup(),
  }) async {
    if (routeRefusal case final why?) throw DirectRouteException(why);
    connects++;
    lastSetup = setup;
    boundTo = networkId;
    passwordSeen = password;
    await hold?.future;
    connected = true;
  }

  @override
  Future<void> disconnect() async {
    connected = false;
    // The engine saves and pauses a running album when its session stops.
    if (queueState == 'running') _pause('sessionEnded', 'The session ended.');
  }

  @override
  Stream<EngineEnd> get ended => endedCtl.stream;

  @override
  Future<void> setDraining(bool on) async => drainCalls.add(on);

  /// What a search answers (null: one peer with `01 - One.flac`).
  List<SoulseekResponse>? responses;
  StreamController<SoulseekResponse>? liveSearch;

  @override
  Stream<SoulseekResponse> search(String query) {
    queries.add(query);
    if (liveSearch case final live?) return live.stream;
    return Stream.fromIterable(
      responses ??
          [
            SoulseekResponse(
              username: 'peer',
              files: [file('01 - One.flac')],
              hasFreeUploadSlot: true,
              uploadSpeed: 1,
              queueLength: 0,
            ),
          ],
    );
  }

  final queries = <String>[];

  @override
  Stream<TransferUpdate> download(String username, SoulseekFile file) {
    final c = StreamController<TransferUpdate>();
    downloads[file.filename] = c;
    return c.stream;
  }

  final engineCalls = <(String, Map<String, Object?>)>[];
  final eventsCtl = StreamController<EngineEvent>.broadcast();

  @override
  Future<Map<String, Object?>> call(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    engineCalls.add((method, args));
    switch (method) {
      case 'queueAdd':
        var added = 0;
        for (final f in (args['files'] as List).cast<Map<String, Object?>>()) {
          final key = '${f['username']}|${f['filename']}';
          final old = queue.where((i) => i['key'] == key).firstOrNull;
          if (old != null && old['queueState'] != 'cancelled') continue;
          queue.remove(old);
          queue.add({...f, 'key': key, 'queueState': 'pending', 'bytes': 0});
          added++;
        }
        if (added > 0) {
          queueState = 'running';
          pause = null;
        }
        _activate();
        return {...snapshot(), 'added': added};
      case 'queueStatus' || 'inspectQueue':
        return snapshot();
      case 'queueResume':
        if (routeRefusal case final why?) throw DirectRouteException(why);
        if (queue.any((i) => i['queueState'] == 'pending')) {
          queueState = 'running';
          pause = null;
          _activate();
        }
        return snapshot();
      case 'queuePause':
        _pause('user', 'You paused the album.');
        return snapshot();
      case 'queueCancel':
        final item = queue.firstWhere((i) => i['key'] == args['key']);
        final wasActive = item['queueState'] == 'active';
        item['queueState'] = 'cancelled';
        if (wasActive) {
          unawaited(downloads[item['filename']]?.close());
          _activate();
        }
        _emit();
        return snapshot();
      case 'queueExecution':
        return {'granted': executionGranted};
      case 'routeStatus':
        return {'verified': routeRefusal == null, 'lost': routeRefusal};
    }
    return const {};
  }

  // ── A stand-in for the iPhone engine's album queue ────────────────────
  final queue = <Map<String, Object?>>[];
  String queueState = 'none';
  Map<String, Object?>? pause;
  bool executionGranted = true;

  Map<String, Object?> snapshot() => {
    'state': queueState,
    'pause': pause,
    'items': [for (final i in queue) Map.of(i)],
    'bytesDone': 0,
    'bytesTotal': queue.fold<int>(0, (a, i) => a + (i['size'] as int)),
  };

  void _emit() => eventsCtl.add(EngineEvent('queue', snapshot()));

  void _pause(String reason, String message) {
    queueState = 'paused';
    pause = {'reason': reason, 'message': message};
    for (final i in queue.where((i) => i['queueState'] == 'active')) {
      i['queueState'] = 'pending';
    }
    _emit();
  }

  /// One active peer file: the next pending item, its updates driven by
  /// the test through [downloads] like any other download.
  void _activate() {
    if (queueState != 'running' ||
        queue.any((i) => i['queueState'] == 'active')) {
      return;
    }
    final next = queue.where((i) => i['queueState'] == 'pending').firstOrNull;
    if (next == null) {
      if (queue.isNotEmpty) queueState = 'finished';
      _emit();
      return;
    }
    next['queueState'] = 'active';
    final c = StreamController<TransferUpdate>();
    downloads[next['filename'] as String] = c;
    c.stream.listen((u) {
      if (next['queueState'] != 'active') return;
      next['bytes'] = u.bytes;
      next['transfer'] = u.state.name;
      switch (u.state) {
        case TransferState.completed:
          next['queueState'] = 'completed';
          next['localPath'] = u.localPath ?? '/fixture/${next['filename']}';
        case TransferState.failed:
          next['queueState'] = 'refused';
          next['queueMessage'] = u.message;
        case TransferState.paused:
          _pause('connection', u.message ?? 'Interrupted.');
          return;
        default:
          _emit();
          return;
      }
      _activate();
      _emit();
    });
    _emit();
  }

  /// The engine's guard firing: pause and save, then end the session.
  void loseRoute(String why) {
    routeRefusal = why;
    _pause('vpnLost', why);
    eventsCtl.add(EngineEvent('route', {'verified': false, 'message': why}));
    endedCtl.add(EngineEnd(EngineEndReason.network, why));
  }

  @override
  Stream<EngineEvent> get events => eventsCtl.stream;
}

SoulseekFile file(String name, {int size = 1000}) =>
    SoulseekFile(filename: '@@m\\Artist\\Album (2001)\\$name', size: size);

const _on = SoulseekConfig(
  enabled: true,
  username: 'me',
  password: 'secret',
  listenPort: 50300,
);

Future<void> pump() => Future<void>.delayed(Duration.zero);

class _SavedAccount extends IPhoneSoulseekAccount {
  const _SavedAccount();
  @override
  Future<({String username, String password})?> read() async =>
      (username: 'me', password: 'secret');
}

class _CommunityEngine extends ManualEngine implements CompanionCommunity {
  _CommunityEngine(this.communityScope);
  @override
  final String? communityScope;
}

void main() {
  late FakePlatform platform;
  late ManualEngine engine;
  late SoulseekConfig cfg;
  late DateTime now;
  late SoulseekSession session;

  setUp(() {
    platform = FakePlatform();
    engine = ManualEngine();
    cfg = _on;
    now = DateTime(2026, 11, 28, 12);
    session = SoulseekSession(
      platform: platform,
      config: () => cfg,
      engineFor: (_) => engine,
      now: () => now,
    );
  });

  tearDown(() => session.dispose());

  Future<SoulseekBlock?> tryOnline() async {
    try {
      await session.goOnline();
      return null;
    } on SoulseekBlockedException catch (e) {
      return e.block;
    }
  }

  group('explicit iPhone foreground sessions', () {
    late ManualEngine direct;
    late ManualEngine companion;
    late SoulseekSession phone;
    late Completer<void> controllerClosed;
    late Directory phoneDir;
    var phoneConfigReads = 0;
    setUp(() {
      phoneDir = Directory.systemTemp.createTempSync('iphone_preferences');
      addTearDown(() => phoneDir.deleteSync(recursive: true));
      final preference = IPhoneSoulseekPreference(phoneDir.path);
      controllerClosed = Completer<void>();
      phoneConfigReads = 0;
      direct = ManualEngine();
      companion = ManualEngine();
      platform.net = NetworkStatus.unknown;
      phone = SoulseekSession(
        platform: platform,
        config: () {
          phoneConfigReads++;
          return cfg;
        },
        engineFor: (_) => throw StateError('Android engine requested'),
        initialAskBeforeDownloading: preference.askBeforeDownloading,
        saveAskBeforeDownloading: preference.saveAskBeforeDownloading,
        iphoneDirectEngine: () => direct,
        iphoneCompanion: IPhoneCompanionRoute(
          open: () async {
            await companion.connect(
              username: 'mac-fixture',
              password: 'mac-only',
              listenPort: 32668,
              networkId: 'private-test-tunnel',
            );
            try {
              await controllerClosed.future;
            } finally {
              await companion.disconnect();
            }
          },
          close: () async => controllerClosed.complete(),
        ),
        reconnectFloor: Duration.zero,
      );
    });
    tearDown(() => phone.dispose());

    test(
      'iPhone inboxes and wishlists follow the authenticated account and route',
      () async {
        await phone.chooseIPhoneMode(IPhoneSoulseekMode.companion);
        final first = _CommunityEngine('paired/account-a');
        await phone.startCompanion(first, publicNetwork: true);
        expect(phone.communityAvailable, isTrue);
        final old = phone.chat;
        await old.addWishlist('first account');
        await old.sendMessage('fixture', 'local draft sent');
        await phone.goOffline(OfflineReason.user);
        final second = _CommunityEngine('paired/account-b');
        await phone.startCompanion(second, publicNetwork: true);
        expect(phone.chat.store.wishlist, isEmpty);
        expect(phone.chat.store.thread('fixture'), isEmpty);
        await expectLater(
          old.sendMessage('fixture', 'stale'),
          throwsA(isA<SoulseekEngineException>()),
        );
        await phone.goOffline(OfflineReason.user);
        await phone.startCompanion(first, publicNetwork: true);
        expect(phone.chat.store.wishlist, ['first account']);
        expect(first.engineCalls.last.$2['terms'], ['first account']);
        await phone.goOffline(OfflineReason.user);
        await phone.startCompanion(first, publicNetwork: false);
        expect(phone.communityAvailable, isFalse);
        await phone.goOffline(OfflineReason.user);
        await phone.startCompanion(companion, publicNetwork: true);
        expect(phone.communityAvailable, isFalse);
        await phone.chooseIPhoneMode(IPhoneSoulseekMode.direct);
        expect(phone.chat.store.wishlist, isEmpty);
      },
    );

    test(
      'search requires a choice and an explicit start; hiding ends all transfers',
      () async {
        await expectLater(
          phone.goOnline(explicitStart: true),
          throwsA(isA<SoulseekBlockedException>()),
        );
        await phone.chooseIPhoneMode(IPhoneSoulseekMode.direct);
        await expectLater(
          phone.search('tone'),
          throwsA(isA<SoulseekBlockedException>()),
        );
        expect(direct.connects, 0);
        await phone.goOnline(explicitStart: true);
        expect(direct.connected, isTrue);
        expect(phone.statusLine, contains('this iPhone'));
        phone.setStayOnline(true);
        expect(phone.stayOnline, isFalse);
        phone.appHidden();
        await pump();
        expect(direct.connected, isFalse);
        await phone.appShown();
        expect(phone.phase, SoulseekPhase.offline);
        expect(companion.connects, 0);
      },
    );

    test(
      'Disconnect when leaving pauses the album; one Resume album recovers it',
      () async {
        await phone.chooseIPhoneMode(IPhoneSoulseekMode.direct);
        await phone.goOnline(explicitStart: true);
        expect(direct.boundTo, isNot(directVerifiedVpnNetwork));
        final files = [for (var i = 0; i < 3; i++) file('track-$i.flac')];
        expect(
          await phone.queueDirectSelection(
            files.map((f) => (peer: 'peer', file: f)),
          ),
          3,
        );
        await pump();
        expect(phone.directQueue!.running, isTrue);
        expect(phone.directQueue!.active!.file, files[0]);
        expect(phone.activeCount + phone.waitingCount, 3);
        // No continued-processing request without Continue over VPN.
        expect(
          direct.engineCalls.map((c) => c.$1),
          isNot(contains('queueExecution')),
        );
        direct.downloads[files[0].filename]!.add(
          const TransferUpdate(TransferState.transferring, bytes: 280),
        );
        await pump();
        phone.appHidden();
        await pump();
        expect(direct.connected, isFalse);
        expect(phone.directQueue!.paused, isTrue);
        expect(phone.pausedCount, 3);
        await phone.appShown();
        await phone.resumeDirectQueue();
        await pump();
        expect(direct.connects, 2);
        expect(phone.directQueue!.running, isTrue);
        expect(phone.directQueue!.active!.file, files[0]);
      },
    );

    test(
      'Continue over VPN keeps an explicitly started album while hidden, then drains',
      () async {
        phone.setDirectLeavePolicy(DirectLeavePolicy.continueOverVpn);
        await phone.chooseIPhoneMode(IPhoneSoulseekMode.direct);
        await phone.goOnline(explicitStart: true);
        expect(direct.boundTo, directVerifiedVpnNetwork);
        expect(phone.directSessionPolicy, DirectLeavePolicy.continueOverVpn);
        final files = [file('a.flac'), file('b.flac')];
        await phone.queueDirectSelection(
          files.map((f) => (peer: 'peer', file: f)),
        );
        await pump();
        expect(
          direct.engineCalls.singleWhere((c) => c.$1 == 'queueExecution').$2,
          {'size': 2000},
        );
        expect(phone.directExecutionGranted, isTrue);
        phone.appHidden();
        await pump();
        expect(direct.connected, isTrue);
        for (final f in files) {
          direct.downloads[f.filename]!.add(
            const TransferUpdate(TransferState.completed, bytes: 1000),
          );
          await pump();
        }
        expect(phone.directQueue!.state, 'finished');
        expect(direct.connected, isFalse);
        await phone.appShown();
        expect(direct.connects, 1);
      },
    );

    test(
      'one active file; refused and cancelled tracks are never resumed',
      () async {
        await phone.chooseIPhoneMode(IPhoneSoulseekMode.direct);
        await phone.goOnline(explicitStart: true);
        final files = [for (var i = 0; i < 5; i++) file('track-$i.flac')];
        final selection = files.map((f) => (peer: 'fixture', file: f));
        expect(await phone.queueDirectSelection(selection), 5);
        final added =
            direct.engineCalls
                    .singleWhere((c) => c.$1 == 'queueAdd')
                    .$2['files']
                as List;
        expect(added.map((m) => m['filename']), files.map((f) => f.filename));
        expect(direct.downloads.keys, [files[0].filename]);
        direct.downloads[files[0].filename]!.add(
          const TransferUpdate(
            TransferState.completed,
            bytes: 1000,
            localPath: '/fixture/0',
          ),
        );
        await pump();
        direct.downloads[files[1].filename]!.add(
          const TransferUpdate(
            TransferState.failed,
            message: 'fixture declined the download. File not shared.',
          ),
        );
        await pump();
        final pending = phone.transfers.singleWhere((t) => t.file == files[4]);
        phone.cancel(pending);
        await pump();
        expect(
          direct.engineCalls.last.$2['key'],
          'fixture|${files[4].filename}',
        );
        direct.downloads[files[2].filename]!.add(
          const TransferUpdate(
            TransferState.paused,
            bytes: 640,
            message: 'Connection interrupted.',
          ),
        );
        await pump();
        final queue = phone.directQueue!;
        expect(queue.pause, DirectQueuePause.connection);
        expect(queue.remaining, 2);
        final byFile = {for (final t in queue.items) t.file: t};
        expect(byFile[files[0]]!.state, TransferState.completed);
        expect(byFile[files[1]]!.refused, isTrue);
        expect(byFile[files[1]]!.message, contains('declined'));
        expect(byFile[files[4]]!.state, TransferState.cancelled);
        expect(byFile[files[2]]!.state, TransferState.paused);
        // Re-confirming the same rows adds nothing to the queue.
        expect(await phone.queueDirectSelection(selection.take(3)), 0);
        final interrupted = direct.downloads[files[2].filename];
        await phone.resumeDirectQueue();
        await pump();
        expect(direct.downloads[files[2].filename], isNot(same(interrupted)));
        expect(phone.directQueue!.active!.file, files[2]);
        expect(direct.downloads.keys, isNot(contains(files[4].filename)));
      },
    );

    test(
      'an unverified VPN refuses the start; a lost route pauses until one Resume',
      () async {
        await phone.chooseIPhoneMode(IPhoneSoulseekMode.direct);
        direct.routeRefusal =
            'This iPhone’s traffic does not go through a VPN tunnel.';
        await expectLater(
          phone.goOnline(explicitStart: true),
          throwsA(
            isA<SoulseekBlockedException>().having(
              (e) => e.block,
              'block',
              SoulseekBlock.noVpn,
            ),
          ),
        );
        expect(phone.phase, SoulseekPhase.offline);
        expect(direct.connects, 0);
        direct.routeRefusal = null;
        await phone.goOnline(explicitStart: true);
        final files = [file('a.flac'), file('b.flac')];
        await phone.queueDirectSelection(
          files.map((f) => (peer: 'peer', file: f)),
        );
        await pump();
        direct.loseRoute(
          'The VPN dropped, so Mai-An stopped the album at once.',
        );
        await pump();
        await pump();
        expect(phone.phase, SoulseekPhase.offline);
        expect(phone.directQueue!.pause, DirectQueuePause.vpnLost);
        expect(phone.note, contains('VPN'));
        await expectLater(
          phone.resumeDirectQueue(),
          throwsA(isA<SoulseekBlockedException>()),
        );
        direct.routeRefusal = null;
        await phone.resumeDirectQueue();
        await pump();
        expect(phone.directQueue!.running, isTrue);
        expect(phone.directQueue!.active!.file, files[0]);
      },
    );

    testWidgets('Resume album is one tap from offline after a VPN loss', (
      tester,
    ) async {
      await phone.chooseIPhoneMode(IPhoneSoulseekMode.direct);
      await tester.runAsync(() => phone.goOnline(explicitStart: true));
      final files = [file('a.flac'), file('b.flac')];
      await tester.runAsync(() async {
        await phone.queueDirectSelection(
          files.map((f) => (peer: 'peer', file: f)),
        );
        await pump();
        direct.loseRoute(
          'The VPN dropped, so Mai-An stopped the album at once.',
        );
        await pump();
        await pump();
      });
      direct.routeRefusal = null;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: phone,
              builder: (_, _) => ResumeDirectDownloads(session: phone),
            ),
          ),
        ),
      );
      expect(phone.phase, SoulseekPhase.offline);
      expect(find.text('Resume album (2 tracks)'), findsOneWidget);
      await tester.tap(find.text('Resume album (2 tracks)'));
      await tester.runAsync(pump);
      await tester.runAsync(pump);
      await tester.pump();
      expect(direct.connects, 2);
      expect(phone.directQueue!.running, isTrue);
      expect(find.textContaining('Resume album'), findsNothing);
    });

    test('a saved album is shown on cold launch before any login', () async {
      direct.queue.add({
        'username': 'peer',
        'filename': file('saved.flac').filename,
        'size': 1000,
        'key': 'k',
        'queueState': 'pending',
        'bytes': 400,
      });
      direct.queueState = 'paused';
      direct.pause = {'reason': 'relaunch', 'message': 'Mai-An was closed.'};
      final relaunched = SoulseekSession(
        platform: platform,
        config: () => cfg,
        engineFor: (_) => null,
        initialIPhoneMode: IPhoneSoulseekMode.direct,
        iphoneAccount: const _SavedAccount(),
        iphoneDirectEngine: () => direct,
        reconnectFloor: Duration.zero,
      );
      addTearDown(relaunched.dispose);
      await pump();
      await pump();
      expect(direct.connects, 0);
      expect(relaunched.directQueue!.pause, DirectQueuePause.relaunch);
      expect(relaunched.pausedCount, 1);
      expect(relaunched.directQueue!.items.single.bytes, 400);
      await relaunched.resumeDirectQueue();
      await pump();
      expect(direct.connects, 1);
      expect(relaunched.directQueue!.running, isTrue);
    });

    testWidgets('the selector explains IP exposure before an explicit start', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showSoulseekSheet(context, phone),
                child: const Text('Open session'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open session'));
      await tester.pumpAndSettle();
      final start = find.widgetWithText(FilledButton, 'Start session');
      expect(tester.widget<FilledButton>(start).onPressed, isNull);
      await tester.tap(find.text('On this iPhone'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Peers may see the public IP'),
        findsOneWidget,
      );
      expect(direct.connects, 0);
      await tester.ensureVisible(start);
      await tester.tap(start);
      await tester.runAsync(pump);
      await tester.pumpAndSettle();
      expect(direct.connected, isTrue);
      expect(companion.connects, 0);
      await tester.tap(find.text('Via Mac Companion'));
      await tester.runAsync(pump);
      await tester.pumpAndSettle();
      expect(direct.connected, isFalse);
      expect(companion.connects, 0);
      await tester.tap(find.text('Open Mac Companion'));
      await tester.runAsync(pump);
      expect(companion.connected, isTrue);
      controllerClosed.complete();
      await tester.runAsync(pump);
      expect(companion.connected, isFalse);
    });

    test(
      'regular Search uses only the submitted query and connected route',
      () async {
        final ctrl = SearchTabController(
          repository: () => null,
          soulseek: phone,
        );
        addTearDown(ctrl.dispose);
        await phone.chooseIPhoneMode(IPhoneSoulseekMode.companion);
        await ctrl.setSource('qobuz');
        await ctrl.search('offline');
        expect(companion.queries, isEmpty);
        await phone.startCompanion(companion, publicNetwork: true);
        await ctrl.editQuery('draft');
        expect(companion.queries, isEmpty);
        await ctrl.search('submitted');
        await pump();
        expect(companion.queries, ['submitted']);
        expect(ctrl.iphoneMatches, hasLength(1));
        await ctrl.editQuery('replacement');
        expect(ctrl.iphoneMatches, isEmpty);
        await phone.chooseIPhoneMode(IPhoneSoulseekMode.direct);
        expect(companion.connected, isFalse);
        expect(direct.queries, isEmpty);
        await phone.goOnline(explicitStart: true);
        await ctrl.search('direct term');
        await pump();
        expect(direct.queries, ['direct term']);
        expect(companion.queries, ['submitted']);
        await phone.chooseIPhoneMode(null);
        expect(ctrl.iphoneMatches, isEmpty);
        await ctrl.search('private');
        expect(direct.queries, ['direct term']);
      },
    );

    testWidgets(
      'regular folder queues exactly the files shown at confirmation',
      (tester) async {
        await phone.chooseIPhoneMode(IPhoneSoulseekMode.direct);
        await phone.goOnline(explicitStart: true);
        final library = LibraryController(
          () async => throw UnimplementedError(),
        );
        final landing = LandingController(library);
        final ctrl = SearchTabController(
          repository: () => null,
          soulseek: phone,
        );
        addTearDown(library.dispose);
        addTearDown(landing.dispose);
        addTearDown(ctrl.dispose);
        direct.liveSearch = StreamController<SoulseekResponse>();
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
        await ctrl.setSource('soulseek');
        ctrl.setViewMode(SearchViewMode.albums);
        unawaited(ctrl.search('folder'));
        Future<void> offer(List<String> names) async {
          direct.liveSearch!.add(
            SoulseekResponse(
              username: 'peer',
              files: names.map(file).toList(),
              hasFreeUploadSlot: true,
              uploadSpeed: 1,
              queueLength: 0,
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
        }

        await tester.pump();
        await offer(['01.flac', '02.flac']);
        final folder = find.byWidgetPredicate(
          (w) => w is SearchResultRow && w.item['media_type'] == 'album',
        );
        final download = find.descendant(
          of: folder,
          matching: find.byType(IconButton),
        );
        await tester.ensureVisible(download);
        await tester.tap(download);
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.textContaining('2 files from peer'), findsOneWidget);
        await offer(['03.flac']);
        expect(ctrl.iphoneMatches.length, 3);
        await tester.tap(find.widgetWithText(FilledButton, 'Download'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        ctrl.clearSearch();
        unawaited(direct.liveSearch!.close());
        await tester.pumpWidget(const SizedBox.shrink());
        expect(phone.transfers.map((t) => t.file.basename).toSet(), {
          '01.flac',
          '02.flac',
        });
      },
    );

    for (final mode in IPhoneSoulseekMode.values) {
      testWidgets(
        'download confirmation in regular and dedicated Search on ${mode.name}',
        (tester) async {
          final library = LibraryController(
            () async => throw UnimplementedError(),
          );
          final landing = LandingController(library);
          final ctrl = SearchTabController(
            repository: () => null,
            soulseek: phone,
          );
          addTearDown(library.dispose);
          addTearDown(landing.dispose);
          addTearDown(ctrl.dispose);
          await phone.chooseIPhoneMode(mode);
          if (mode == IPhoneSoulseekMode.direct) {
            await phone.goOnline(explicitStart: true);
          } else {
            await phone.startCompanion(companion, publicNetwork: true);
          }
          final pairing = CompanionLabPairing(
            '127.0.0.1',
            Uint8List.fromList([1]),
            pairedDeviceKey: 'fixture',
          );
          addTearDown(pairing.dispose);

          Future<void> page(Widget body) => tester.pumpWidget(
            MaterialApp(
              theme: Tokens.theme(),
              home: Scaffold(body: body),
            ),
          );
          Future<void> tap(Finder target) async {
            await tester.ensureVisible(target);
            await tester.tap(target);
            await tester.pumpAndSettle();
          }

          final peer = mode == IPhoneSoulseekMode.direct ? direct : companion;
          void offer(List<String> names) {
            peer.responses = [
              SoulseekResponse(
                username: 'peer',
                files: names.map(file).toList(),
                hasFreeUploadSlot: true,
                uploadSpeed: 1,
                queueLength: 0,
              ),
            ];
          }

          Future<void> finishTransfer() async {
            peer.downloads.values.last.add(
              const TransferUpdate(TransferState.completed, bytes: 1000),
            );
            await tester.pumpAndSettle();
          }

          Future<void> dedicated(String query) async {
            await page(
              mode == IPhoneSoulseekMode.direct
                  ? IPhoneDirectSearch(
                      session: phone,
                      library: library,
                      play: (_) {},
                    )
                  : CompanionLabPage(
                      music: () async => Directory.systemTemp,
                      pairing: pairing,
                      session: phone,
                      library: library,
                      play: (_) async {},
                    ),
            );
            await tester.pumpAndSettle();
            await tester.enterText(find.byType(TextField), query);
            await tester.testTextInput.receiveAction(TextInputAction.search);
            await tester.pumpAndSettle();
          }

          bool asksOnRestart() =>
              IPhoneSoulseekPreference(phoneDir.path).askBeforeDownloading;
          await dedicated('One');
          final row = find.byType(SearchResultRow);
          final checkbox = find.widgetWithText(
            CheckboxListTile,
            'Don’t ask again',
          );
          expect(phone.transfers, isEmpty);
          await tap(row);
          expect(find.text('Download from Soulseek?'), findsOneWidget);
          expect(checkbox, findsOneWidget);
          expect(tester.widget<CheckboxListTile>(checkbox).value, false);
          await tap(checkbox);
          await tap(find.text('Cancel'));
          expect(phone.transfers, isEmpty);
          expect(asksOnRestart(), isTrue);

          await tap(row);
          expect(tester.widget<CheckboxListTile>(checkbox).value, false);
          await tap(checkbox);
          await tester.tapAt(const Offset(2, 2));
          await tester.pumpAndSettle();
          expect(asksOnRestart(), isTrue);
          expect(phone.transfers, isEmpty);
          await tap(row);
          expect(tester.widget<CheckboxListTile>(checkbox).value, false);
          await tap(find.widgetWithText(FilledButton, 'Download'));
          expect(phone.transfers, hasLength(1));
          expect(asksOnRestart(), isTrue);
          await finishTransfer();

          await page(
            SearchScreen(
              landing: landing,
              controller: ctrl,
              onPlayTrack: (_) {},
              onOpenInLibrary: (_, _) {},
            ),
          );
          offer(['02 - Two.flac', '03 - Three.flac']);
          await ctrl.search('new tracks');
          await tester.pumpAndSettle();
          expect(phone.transfers, hasLength(1));
          await tap(find.widgetWithText(SearchResultRow, 'Two'));
          expect(tester.widget<CheckboxListTile>(checkbox).value, false);
          await tap(checkbox);
          await tap(find.widgetWithText(FilledButton, 'Download'));
          expect(phone.transfers, hasLength(2));
          expect(asksOnRestart(), isFalse);
          await finishTransfer();
          await tap(find.widgetWithText(SearchResultRow, 'Three'));
          expect(find.text('Download from Soulseek?'), findsNothing);
          expect(phone.transfers, hasLength(3));

          await finishTransfer();
          offer(['04 - Four.flac']);
          await dedicated('Four');
          expect(phone.transfers, hasLength(3));
          await tap(row);
          expect(find.text('Download from Soulseek?'), findsNothing);
          expect(phone.transfers, hasLength(4));
        },
      );
    }

    test('switching closes either route and isolates credentials', () async {
      await phone.chooseIPhoneMode(IPhoneSoulseekMode.direct);
      await phone.goOnline(explicitStart: true);
      expect(direct.passwordSeen, 'secret');
      expect(direct.boundTo, isEmpty);
      await phone.chooseIPhoneMode(IPhoneSoulseekMode.companion);
      expect(direct.connected, isFalse);
      expect(companion.connects, 0);
      final previousReads = phoneConfigReads;
      final visit = phone.goOnline(explicitStart: true);
      await pump();
      expect(companion.passwordSeen, 'mac-only');
      expect(companion.boundTo, 'private-test-tunnel');
      expect(phoneConfigReads, previousReads);
      await phone.chooseIPhoneMode(IPhoneSoulseekMode.direct);
      await visit;
      expect(companion.connected, isFalse);
      expect(direct.connects, 1);
      expect(phone.phase, SoulseekPhase.offline);
      await expectLater(
        phone.search('tone'),
        throwsA(isA<SoulseekBlockedException>()),
      );
      await phone.goOnline(explicitStart: true);
      expect(direct.connected, isTrue);
    });

    test(
      'losing the Mac controller never starts direct or reads phone credentials',
      () async {
        await phone.chooseIPhoneMode(IPhoneSoulseekMode.companion);
        final visit = phone.goOnline(explicitStart: true);
        final ended = expectLater(
          visit,
          throwsA(isA<SoulseekBlockedException>()),
        );
        controllerClosed.completeError(StateError('fixture link lost'));
        await ended;
        expect(phone.phase, SoulseekPhase.offline);
        expect(phone.iphoneMode, IPhoneSoulseekMode.companion);
        await expectLater(
          phone.search('tone'),
          throwsA(isA<SoulseekBlockedException>()),
        );
        await phone.appShown();
        expect(direct.connects, 0);
        expect(phoneConfigReads, 0);
      },
    );

    test(
      'switching during login waits for the late connection to close',
      () async {
        await phone.chooseIPhoneMode(IPhoneSoulseekMode.direct);
        direct.hold = Completer<void>();
        final login = expectLater(
          phone.goOnline(explicitStart: true),
          throwsA(isA<SoulseekBlockedException>()),
        );
        await pump();
        expect(direct.connects, 1);
        final change = phone.chooseIPhoneMode(IPhoneSoulseekMode.companion);
        await expectLater(
          phone.goOnline(explicitStart: true),
          throwsA(isA<SoulseekBlockedException>()),
        );
        direct.hold!.complete();
        await login;
        await change;
        expect(direct.connected, isFalse);
        expect(companion.connects, 0);
        expect(phone.iphoneMode, IPhoneSoulseekMode.companion);
      },
    );
  });

  group('gates (fail closed)', () {
    test(
      'Pixel cannot select direct routing even with an explicit start',
      () async {
        platform.net = NetworkStatus.unknown;
        await session.chooseIPhoneMode(IPhoneSoulseekMode.direct);
        expect(session.isIPhone, isFalse);
        expect(session.iphoneMode, isNull);
        await expectLater(
          session.goOnline(explicitStart: true),
          throwsA(
            isA<SoulseekBlockedException>().having(
              (e) => e.block,
              'gate',
              SoulseekBlock.noVpn,
            ),
          ),
        );
        expect(engine.connects, 0);
      },
    );

    test('no VPN: refused, nothing connects', () async {
      platform.net = const NetworkStatus(
        known: true,
        vpn: false,
        internet: true,
        networkId: '7',
      );
      expect(await tryOnline(), SoulseekBlock.noVpn);
      expect(engine.connects, 0);
      expect(session.phase, SoulseekPhase.offline);
      expect(platform.status, isNull);
    });

    test('unknown network (off Android) counts as no VPN', () async {
      platform.net = NetworkStatus.unknown;
      expect(await tryOnline(), SoulseekBlock.noVpn);
      expect(engine.connects, 0);
    });

    test('notifications hidden: refused', () async {
      platform.health = const NotificationHealth(
        enabled: true,
        statusChannelOk: false,
        alertsChannelOk: true,
      );
      expect(await tryOnline(), SoulseekBlock.notifications);
      expect(engine.connects, 0);
    });

    test('turned off, or no engine: refused', () async {
      cfg = const SoulseekConfig(enabled: false);
      expect(await tryOnline(), SoulseekBlock.disabled);
      final none = SoulseekSession(
        platform: platform,
        config: () => _on,
        engineFor: (_) => null,
      );
      await expectLater(
        none.goOnline(),
        throwsA(
          isA<SoulseekBlockedException>().having(
            (e) => e.block,
            'block',
            SoulseekBlock.engineMissing,
          ),
        ),
      );
      none.dispose();
      expect(engine.connects, 0);
    });

    test('a real engine needs credentials and a forwarded port', () async {
      final real = SoulseekSession(
        platform: platform,
        config: () => const SoulseekConfig(enabled: true),
        engineFor: (_) => ManualEngine(),
      );
      await expectLater(
        real.goOnline(),
        throwsA(
          isA<SoulseekBlockedException>().having(
            (e) => e.block,
            'block',
            SoulseekBlock.credentials,
          ),
        ),
      );
      real.dispose();
    });
  });

  group('online', () {
    test('goes online through the VPN, card up and alert sent', () async {
      expect(await tryOnline(), isNull);
      expect(session.phase, SoulseekPhase.online);
      expect(platform.status, contains('Soulseek is online'));
      expect(platform.alerts.last, contains('online'));
      expect(platform.watching, isTrue);
    });

    test('VPN drops: offline at once, downloads paused, user told', () async {
      await session.goOnline();
      await session.download('peer', file('01 - One.flac'));
      engine.downloads.values.first.add(
        const TransferUpdate(TransferState.transferring, bytes: 10),
      );
      await pump();
      platform.changeNetwork(
        const NetworkStatus(known: true, vpn: false, internet: true),
      );
      await pump();
      await pump();
      expect(session.phase, SoulseekPhase.offline);
      expect(engine.connected, isFalse);
      expect(session.transfers.single.state, TransferState.paused);
      expect(platform.status, isNull);
      expect(platform.alerts.last, contains('VPN lost'));
      expect(session.endedUnseen, isTrue);
    });

    test('VPN comes back as a new network: offline, no reconnect', () async {
      await session.goOnline();
      platform.changeNetwork(
        const NetworkStatus(
          known: true,
          vpn: true,
          internet: true,
          networkId: '101',
        ),
      );
      await pump();
      await pump();
      expect(session.phase, SoulseekPhase.offline);
      expect(engine.connects, 1);
      expect(platform.alerts.last, contains('VPN changed'));
    });

    test('Go offline button on the card ends the session', () async {
      await session.goOnline();
      platform.actionsCtl.add('offline');
      await pump();
      await pump();
      expect(session.phase, SoulseekPhase.offline);
      expect(session.endedUnseen, isFalse);
    });

    test('reconnecting inside 30 s is refused (anti-ban)', () async {
      await session.goOnline();
      await session.goOffline(OfflineReason.user);
      now = now.add(const Duration(seconds: 10));
      expect(await tryOnline(), SoulseekBlock.cooldown);
      now = now.add(const Duration(seconds: 21));
      expect(await tryOnline(), isNull);
    });
  });

  group('no linger', () {
    test('leaving with nothing moving: offline immediately', () async {
      await session.goOnline();
      session.appHidden();
      await pump();
      await pump();
      expect(session.phase, SoulseekPhase.offline);
      expect(engine.connected, isFalse);
    });

    test('leaving mid-download: drains, then offline; queued paused', () async {
      await session.goOnline();
      await session.download('peer', file('01 - One.flac'));
      await session.download('slow', file('02 - Two.flac'));
      final moving =
          engine.downloads['@@m\\Artist\\Album (2001)\\01 - One.flac']!;
      final queued =
          engine.downloads['@@m\\Artist\\Album (2001)\\02 - Two.flac']!;
      moving.add(const TransferUpdate(TransferState.transferring, bytes: 1));
      queued.add(
        const TransferUpdate(TransferState.queuedRemotely, queuePosition: 9),
      );
      await pump();

      session.appHidden();
      await pump();
      expect(session.phase, SoulseekPhase.draining);
      final byName = {for (final t in session.transfers) t.file.basename: t};
      expect(byName['02 - Two.flac']!.state, TransferState.paused);
      expect(platform.status, contains('finishing'));

      moving.add(const TransferUpdate(TransferState.completed, bytes: 1000));
      await pump();
      await pump();
      expect(session.phase, SoulseekPhase.offline);
      expect(byName['01 - One.flac']!.state, TransferState.completed);
      expect(platform.alerts.last, 'Soulseek is offline');
    });

    test('coming back while draining stays online', () async {
      await session.goOnline();
      await session.download('peer', file('01 - One.flac'));
      engine.downloads.values.first.add(
        const TransferUpdate(TransferState.transferring, bytes: 1),
      );
      await pump();
      session.appHidden();
      await session.appShown();
      expect(session.phase, SoulseekPhase.online);
    });

    test('notifications turned off while away: offline on return', () async {
      await session.goOnline();
      await session.download('peer', file('01 - One.flac'));
      engine.downloads.values.first.add(
        const TransferUpdate(TransferState.transferring, bytes: 1),
      );
      await pump();
      session.appHidden();
      platform.health = NotificationHealth.blocked;
      await session.appShown();
      expect(session.phase, SoulseekPhase.offline);
    });

    test('stay online keeps the session when leaving, off by default', () {
      return () async {
        await session.goOnline();
        expect(session.stayOnline, isFalse);
        session.setStayOnline(true);
        session.appHidden();
        await pump();
        expect(session.phase, SoulseekPhase.online);
        session.setStayOnline(false);
        await pump();
        await pump();
        expect(session.phase, SoulseekPhase.offline);
      }();
    });
  });

  group('results', () {
    test('titles lose track numbers and extensions', () {
      expect(SoulseekResultSet.titleFromFilename('03 - Song.flac'), 'Song');
      expect(SoulseekResultSet.titleFromFilename('03. Song.mp3'), 'Song');
      expect(SoulseekResultSet.titleFromFilename('A1 Song.flac'), 'Song');
      expect(SoulseekResultSet.titleFromFilename('Song.flac'), 'Song');
      expect(SoulseekResultSet.titleFromFilename('1979.flac'), '1979');
    });

    test('files become tracks, folders become albums, free slots first', () {
      final set = SoulseekResultSet()
        ..add(
          SoulseekResponse(
            username: 'busy',
            files: [file('01 - A.flac'), file('cover.jpg')],
            hasFreeUploadSlot: false,
            uploadSpeed: 9,
            queueLength: 40,
          ),
        )
        ..add(
          SoulseekResponse(
            username: 'free',
            files: [file('01 - A.mp3'), file('02 - B.mp3')],
            hasFreeUploadSlot: true,
            uploadSpeed: 1,
            queueLength: 0,
          ),
        );
      expect(set.fileCount, 3); // the jpg is dropped
      expect(set.albums.length, 2);
      expect(set.albums.first['username'], 'free');
      expect(set.tracks.first['username'], 'free');
      final folder = set.albums.first;
      expect(folder['ui_title'], 'Album (2001)');
      expect(folder['ui_subtitle'], 'Artist');
      expect(set.filesOf(folder).map((t) => t['ui_title']), ['A', 'B']);
      expect(set.tracks.every((t) => t['previewable'] == false), isTrue);
    });
  });

  testWidgets('dock pill and sheet: online, Go offline, then why', (
    tester,
  ) async {
    await tester.runAsync(session.goOnline);
    await tester.runAsync(
      () => session.download('peer', file('01 - One.flac', size: 4000)),
    );
    engine.downloads.values.first.add(
      const TransferUpdate(TransferState.transferring, bytes: 1000),
    );
    await tester.runAsync(pump);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                SoulseekDockPill(session: session),
                TextButton(
                  onPressed: () => showSoulseekSheet(context, session),
                  child: const Text('open'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    expect(find.text('Soulseek'), findsOneWidget);
    expect(find.textContaining('1 downloading'), findsOneWidget);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Stay online when I leave'), findsOneWidget);
    expect(find.text('25% of 4 KB'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Go offline'));
    await tester.runAsync(pump);
    await tester.pumpAndSettle();
    expect(session.phase, SoulseekPhase.offline);
    expect(find.textContaining('Paused'), findsOneWidget);
    expect(find.textContaining('Go online and resume 1'), findsOneWidget);
  });

  test('simulated engine: streams responses then closes', () async {
    final sim = SimulatedSoulseekEngine(speed: 0.001);
    await sim.connect(
      username: 'x',
      password: 'y',
      listenPort: 0,
      networkId: '1',
    );
    final responses = await sim.search('test query').toList();
    expect(responses, isNotEmpty);
    expect(responses.every((r) => r.username.startsWith('sim_')), isTrue);
    final updates = await sim
        .download('sim_peer_01', responses.first.files.first)
        .toList();
    expect(updates.last.state, TransferState.completed);
    await sim.disconnect();
  });
  group('search switch', () {
    late Directory dir;
    late ConfigController config;
    late SearchTabController ctrl;
    final snacks = <String>[];

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('slsk');
      config = await ConfigController.load(
        ConfigStore(dir.path, template: () async => ''),
      );
      ctrl = SearchTabController(
        repository: () => null,
        config: config,
        soulseek: session,
        onSnack: snacks.add,
      );
    });

    tearDown(() async {
      ctrl.dispose();
      await dir.delete(recursive: true);
    });

    test('Soulseek joins the switch only once turned on', () async {
      expect(ctrl.switchSources, ['qobuz', 'deezer']);
      await config.update({
        'soulseek': {'enabled': true},
      });
      expect(ctrl.switchSources, ['qobuz', 'deezer', 'soulseek']);
      await ctrl.setSource('soulseek');
      expect(ctrl.isSoulseek, isTrue);
      expect(ctrl.sourceLabel, 'Soulseek');
      await config.update({
        'soulseek': {'enabled': false},
      });
      expect(ctrl.isSoulseek, isFalse);
    });

    test('no account yet: Soulseek stays in the switch and says why', () async {
      await config.update({
        'soulseek': {'enabled': true},
      });
      expect(ctrl.switchSources, contains('soulseek'));
      await ctrl.setSource('soulseek');
      expect(ctrl.isSoulseek, isTrue);
    });

    test(
      'a Soulseek search goes online, then fills the existing views',
      () async {
        await config.update({
          'soulseek': {'enabled': true},
        });
        await ctrl.setSource('soulseek');
        await ctrl.search('album');
        expect(session.phase, SoulseekPhase.online);
        expect(ctrl.remoteError, isNull);
        expect(ctrl.tracks.single['ui_title'], 'One');
        expect(ctrl.albums.single['ui_title'], 'Album (2001)');
        // No overview page: the tabs are Folders and Tracks.
        expect(ctrl.viewModes, [SearchViewMode.albums, SearchViewMode.tracks]);

        // Folders expand locally, without another request.
        await ctrl.toggleNode(ctrl.albums.single);
        expect(ctrl.isNodeExpanded(ctrl.albums.single), isTrue);

        await ctrl.downloadSoulseek([ctrl.albums.single]);
        expect(session.transfers, hasLength(1));
        expect(snacks.last, contains('Queued 1 file from peer'));
      },
    );

    test('sort and filters narrow Soulseek results and folders', () async {
      engine.responses = [
        SoulseekResponse(
          username: 'slow',
          files: [
            const SoulseekFile(
              filename: '@@a\\Art\\Lossy\\01 - Low.mp3',
              size: 3000,
              bitRate: 128,
            ),
            const SoulseekFile(
              filename: '@@a\\Art\\Lossy\\02 - High.mp3',
              size: 5000,
              bitRate: 320,
            ),
          ],
          hasFreeUploadSlot: false,
          uploadSpeed: 10,
          queueLength: 4,
        ),
        SoulseekResponse(
          username: 'fast',
          files: [
            const SoulseekFile(
              filename: '@@b\\Art\\Mixed\\01 - Song.flac',
              size: 9000,
              bitDepth: 24,
              sampleRate: 96000,
            ),
            const SoulseekFile(
              filename: '@@b\\Art\\Mixed\\02 - Extra.mp3',
              size: 1000,
              bitRate: 320,
            ),
          ],
          hasFreeUploadSlot: true,
          uploadSpeed: 900,
          queueLength: 0,
        ),
      ];
      await config.update({
        'soulseek': {'enabled': true},
      });
      await ctrl.setSource('soulseek');
      expect(ctrl.viewModes, isNot(contains(SearchViewMode.artists)));
      expect(ctrl.viewModeLabel(SearchViewMode.albums), 'Folders');
      await ctrl.search('art');
      expect(ctrl.tracks, hasLength(4));
      expect(ctrl.albums, hasLength(2));

      ctrl.setSort(SearchSort.size);
      expect(ctrl.tracks.first['ui_title'], 'Song');
      ctrl.setSort(SearchSort.quality);
      expect(ctrl.albums.first['username'], 'fast');

      ctrl.setRefine(ctrl.refine.copyWith(minBitrate: 256));
      expect(ctrl.tracks.map((t) => t['ui_title']), isNot(contains('Low')));
      expect(ctrl.resultCounts, (shown: 3, total: 4)); // the Tracks tab

      ctrl.setRefine(ctrl.refine.copyWith(losslessOnly: true));
      expect(ctrl.tracks.single['ui_title'], 'Song');
      expect(ctrl.albums.single['username'], 'fast');
      // Opening or downloading the folder gives only what passes.
      await ctrl.toggleNode(ctrl.albums.single);
      expect(ctrl.soulseekFolderFiles(ctrl.albums.single), hasLength(1));
      await ctrl.downloadSoulseek([ctrl.albums.single]);
      expect(session.transfers.single.file.extension, 'flac');

      ctrl.setRefine(
        ctrl.refine.copyWith(losslessOnly: false, minBitrate: 0, text: 'slow'),
      );
      expect(ctrl.tracks.every((t) => t['username'] == 'slow'), isTrue);
      ctrl.setRefine(ctrl.refine.copyWith(text: 'nothing like it'));
      expect(ctrl.filteredToNothing, isTrue);
      ctrl.clearFilters();
      expect(ctrl.tracks, hasLength(4));
      expect(ctrl.refine.sort, SearchSort.quality, reason: 'sort is kept');

      // A new search drops the text filter, not the standing ones.
      ctrl.setRefine(ctrl.refine.copyWith(text: 'x', freeSlotOnly: true));
      await ctrl.search('art');
      expect(ctrl.refine.text, isEmpty);
      expect(ctrl.refine.freeSlotOnly, isTrue);
      expect(ctrl.tracks.every((t) => t['username'] == 'fast'), isTrue);
    });

    test('a Soulseek search can be stopped with what has arrived', () async {
      final slow = _SlowSearchEngine();
      final s2 = SoulseekSession(
        platform: platform,
        config: () => cfg,
        engineFor: (_) => slow,
      );
      final c2 = SearchTabController(
        repository: () => null,
        config: config,
        soulseek: s2,
      );
      await config.update({
        'soulseek': {'enabled': true},
      });
      await c2.setSource('soulseek');
      final running = c2.search('album');
      for (var i = 0; i < 5 && !c2.soulseekSearching; i++) {
        await pump();
      }
      expect(c2.soulseekSearching, isTrue);
      c2.stopSoulseekSearch();
      await running.timeout(const Duration(seconds: 2));
      expect(c2.soulseekSearching, isFalse);
      expect(c2.remotePending, isFalse);
      expect(c2.searchProgressVisible, isFalse);
      c2.dispose();
      s2.dispose();
    });

    test('VPN drops mid-search: the search ends and says why', () async {
      final slow = _SlowSearchEngine();
      final s2 = SoulseekSession(
        platform: platform,
        config: () => cfg,
        engineFor: (_) => slow,
      );
      final c2 = SearchTabController(
        repository: () => null,
        config: config,
        soulseek: s2,
      );
      await config.update({
        'soulseek': {'enabled': true},
      });
      await c2.setSource('soulseek');
      final running = c2.search('album');
      await pump();
      await pump();
      expect(s2.phase, SoulseekPhase.online);
      platform.changeNetwork(const NetworkStatus(known: true, vpn: false));
      await running.timeout(const Duration(seconds: 2));
      expect(s2.phase, SoulseekPhase.offline);
      expect(c2.remotePending, isFalse);
      expect(c2.searchProgressVisible, isFalse);
      expect(c2.remoteError, contains('offline'));
      c2.dispose();
      s2.dispose();
    });

    test('no VPN: the search shows why and nothing connects', () async {
      platform.net = const NetworkStatus(known: true, vpn: false);
      await config.update({
        'soulseek': {'enabled': true},
      });
      await ctrl.setSource('soulseek');
      await ctrl.search('album');
      expect(engine.connects, 0);
      expect(ctrl.remoteError, contains('VPN'));
      expect(ctrl.remotePending, isFalse);
      expect(ctrl.hasRemoteResults, isFalse);
    });
  });
  test('a Soulseek row is Library-style; the long press has the details', () {
    final set = SoulseekResultSet()
      ..add(
        const SoulseekResponse(
          username: 'peer',
          files: [
            SoulseekFile(
              filename: '@@x\\Artist\\Album\\01 - One.flac',
              size: 3 << 20,
              bitDepth: 24,
              sampleRate: 96000,
              lengthSeconds: 245,
            ),
          ],
          hasFreeUploadSlot: false,
          uploadSpeed: 2 << 20,
          queueLength: 4,
        ),
      );
    final track = set.tracks.single;
    expect(resultFormat(track), 'FLAC');
    expect(resultSeconds(track), 245);
    expect(resultSubtitle(track), 'Artist  ·  Album');
    expect(resultSubtitle(set.albums.single), 'Artist  ·  1 file');
    final details = {
      for (final (k, v) in SearchResultCard.details(track)) k: v,
    };
    expect(details['Quality'], 'FLAC · 24-bit · 96 kHz');
    expect(details['Size'], '3.0 MB');
    expect(details['Length'], '4:05');
    expect(details['Shared by'], 'peer');
    expect(details['Their queue'], '4 waiting');
    expect(details['Speed'], '2.0 MB/s');
    expect(details['Folder'], '@@x\\Artist\\Album');
  });

  testWidgets('Search on a narrow phone: toolbar, sort menu, filter sheet', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(340 * 3, 760 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    engine.responses = [
      for (final (i, name) in ['a.flac', 'b.mp3', 'c.mp3'].indexed)
        SoulseekResponse(
          username: 'someone_with_a_long_name_$i',
          files: [
            SoulseekFile(
              filename: '@@x\\Artist\\Album $i\\$name',
              size: 1000 * (i + 1),
              bitRate: name.endsWith('mp3') ? 320 : null,
            ),
          ],
          hasFreeUploadSlot: i == 0,
          uploadSpeed: 10,
          queueLength: i,
        ),
    ];
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('slsk_ui'),
    ))!;
    addTearDown(() => dir.deleteSync(recursive: true));
    final config = (await tester.runAsync(
      () => ConfigController.load(
        ConfigStore(dir.path, template: () async => ''),
      ),
    ))!;
    final ctrl = SearchTabController(
      repository: () => null,
      config: config,
      soulseek: session,
      searcher: StreamripSearcher(
        readConfig: () async => const SourceConfig(),
        clientFactory: (_, _) => throw UnimplementedError(),
      ),
    );
    addTearDown(ctrl.dispose);
    final lib = LibraryController(() async => throw UnimplementedError());
    await tester.runAsync(() async {
      await config.update({
        'soulseek': {'enabled': true},
      });
      await ctrl.setSource('soulseek');
      await ctrl.search('album');
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: SearchScreen(
            landing: LandingController(lib),
            controller: ctrl,
            onPlayTrack: (_) {},
            onOpenInLibrary: (_, _) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Folders'), findsWidgets);
    expect(find.text('Artists'), findsNothing);

    await tester.tap(find.byTooltip('Sort'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Size'));
    await tester.pumpAndSettle();
    expect(ctrl.refine.sort, SearchSort.size);
    expect(ctrl.tracks.first['size'], 3000);

    await tester.tap(find.byTooltip('Filter results'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lossless only'));
    await tester.pumpAndSettle();
    expect(ctrl.tracks.single['filename'], contains('a.flac'));
    expect(find.text('Show 1 result'), findsOneWidget); // the Tracks tab
    await tester.tap(find.text('Show 1 result'));
    await tester.pumpAndSettle();
    expect(find.text('1 of 3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('hardening', () {
    test('two taps at once log in once, and both go online', () async {
      engine.hold = Completer<void>();
      final a = session.goOnline();
      final b = session.goOnline();
      await pump();
      engine.hold!.complete();
      await Future.wait([a, b]);
      expect(engine.connects, 1);
      expect(session.phase, SoulseekPhase.online);
    });

    test(
      'a refused attempt refuses its waiters with the same reason',
      () async {
        platform.net = const NetworkStatus(known: true, vpn: false);
        final a = tryOnline();
        final b = tryOnline();
        expect(await a, SoulseekBlock.noVpn);
        expect(await b, SoulseekBlock.noVpn);
        expect(engine.connects, 0);
      },
    );

    test('VPN gone between the check and the watch: no login at all', () async {
      platform.scripted.addAll([
        platform.net, // the gate
        const NetworkStatus(known: true, vpn: false, internet: true),
      ]);
      expect(await tryOnline(), SoulseekBlock.vpnChangedWhileConnecting);
      expect(engine.connects, 0);
      expect(session.phase, SoulseekPhase.offline);
      expect(platform.watching, isFalse);
    });

    test('VPN changes during login: the late login is undone', () async {
      platform.scripted.addAll([
        platform.net,
        platform.net,
        const NetworkStatus(
          known: true,
          vpn: true,
          internet: true,
          networkId: '200',
        ),
      ]);
      expect(await tryOnline(), SoulseekBlock.vpnChangedWhileConnecting);
      expect(engine.connects, 1);
      expect(engine.connected, isFalse);
      expect(session.phase, SoulseekPhase.offline);
    });

    test('the engine is told which VPN network to bind to', () async {
      await session.goOnline();
      expect(engine.boundTo, '100');
    });

    test('engine process dies: offline, user told', () async {
      await session.goOnline();
      engine.endedCtl.add(
        const EngineEnd(EngineEndReason.died, 'engine process died'),
      );
      await pump();
      await pump();
      expect(session.phase, SoulseekPhase.offline);
      expect(session.endedUnseen, isTrue);
      expect(session.note, contains('engine stopped'));
      expect(platform.alerts.last, 'Soulseek engine stopped');
    });

    test('engine saw the VPN go: offline as VPN lost', () async {
      await session.goOnline();
      engine.endedCtl.add(const EngineEnd(EngineEndReason.network));
      await pump();
      await pump();
      expect(session.phase, SoulseekPhase.offline);
      expect(platform.alerts.last, contains('VPN lost'));
    });

    test('an engine not signed with our key never gets the password', () async {
      platform.identity = const EngineIdentity(installed: true, trusted: false);
      final impostor = ManualEngine();
      final real = SoulseekSession(
        platform: platform,
        config: () => const SoulseekConfig(
          enabled: true,
          username: 'me',
          password: 'secret',
          listenPort: 50300,
        ),
        engineFor: (_) => impostor,
      );
      await expectLater(
        real.goOnline(),
        throwsA(
          isA<SoulseekBlockedException>().having(
            (e) => e.block,
            'block',
            SoulseekBlock.engineUntrusted,
          ),
        ),
      );
      expect(impostor.connects, 0);
      expect(impostor.passwordSeen, isNull);
      real.dispose();
    });

    test('draining is handed to the engine, and taken back', () async {
      await session.goOnline();
      await session.download('peer', file('01 - One.flac'));
      engine.downloads.values.first.add(
        const TransferUpdate(TransferState.transferring, bytes: 1),
      );
      await pump();
      session.appHidden();
      await pump();
      expect(engine.drainCalls, [true]);
      await session.appShown();
      expect(engine.drainCalls, [true, false]);
    });

    test('VPN changed while Mai-An was frozen: offline on return', () async {
      await session.goOnline();
      await session.download('peer', file('01 - One.flac'));
      engine.downloads.values.first.add(
        const TransferUpdate(TransferState.transferring, bytes: 1),
      );
      await pump();
      session.appHidden();
      // No callback arrived (frozen); the live answer has moved on.
      platform.net = const NetworkStatus(
        known: true,
        vpn: true,
        internet: true,
        networkId: '300',
      );
      await session.appShown();
      expect(session.phase, SoulseekPhase.offline);
      expect(platform.alerts.last, contains('VPN changed'));
    });

    test('byte-only progress redraws at most a few times a second', () async {
      await session.goOnline();
      await session.download('peer', file('01 - One.flac', size: 1 << 20));
      final c = engine.downloads.values.first;
      c.add(const TransferUpdate(TransferState.transferring, bytes: 1));
      await pump();
      var redraws = 0;
      session.addListener(() => redraws++);
      for (var i = 2; i < 200; i++) {
        c.add(TransferUpdate(TransferState.transferring, bytes: i));
      }
      await pump();
      expect(redraws, 0);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(redraws, 1);
      expect(session.transfers.single.bytes, 199);
    });

    test('same network news twice is not a redraw', () async {
      await session.goOnline();
      var redraws = 0;
      session.addListener(() => redraws++);
      platform.changeNetwork(platform.net);
      platform.changeNetwork(platform.net);
      await pump();
      expect(redraws, 0);
      expect(session.phase, SoulseekPhase.online);
    });

    test('peer filenames cannot climb out of the download folder', () {
      SoulseekFile f(String name) => SoulseekFile(filename: name, size: 1);
      expect(f(r'..\..\..\data\app\evil.so').safeRelativePath, 'app/evil.so');
      expect(f(r'@@m\Album\..').safeRelativePath, isNull);
      expect(f(r'@@m\..\..').safeRelativePath, isNull);
      expect(
        f('@@m\\A:b\\c<d>e|f?g*h"\x01.flac').safeRelativePath,
        'A_b/c_d_e_f_g_h__.flac',
      );
      expect(
        f(r'@@m\Album\.hidden.flac').safeRelativePath,
        'Album/hidden.flac',
      );
      final long = f('@@m\\Album\\${'x' * 400}.flac').safeRelativePath!;
      expect(long.split('/').last.length, 120);
      expect(long, endsWith('.flac'));
      // A right-to-left override can't disguise the name.
      expect(
        f('@@m\\Album\\evil\u202Ecalf.mp3').safeRelativePath,
        'Album/evilcalf.mp3',
      );
      // The cap never leaves half a character behind.
      final emoji = f(
        '@@m\\A\\${'x' * 114}\u{1F3B5}\u{1F3B5}.flac',
      ).safeRelativePath!.split('/').last;
      expect(emoji, '${'x' * 114}.flac');
    });

    test('hostile responses are dropped from results', () {
      final set = SoulseekResultSet()
        ..add(
          SoulseekResponse(
            username: 'u' * 100,
            files: [file('01 - One.flac')],
            hasFreeUploadSlot: true,
            uploadSpeed: 1,
            queueLength: 0,
          ),
        )
        ..add(
          SoulseekResponse(
            username: 'peer',
            files: [file('${'y' * 2000}.flac'), file('02 - Two.flac')],
            hasFreeUploadSlot: true,
            uploadSpeed: 1,
            queueLength: 0,
          ),
        );
      expect(set.fileCount, 1);
      expect(set.tracks.single['ui_title'], 'Two');
    });

    test('a file repeated by a peer is listed once', () {
      final r = SoulseekResponse(
        username: 'peer',
        files: [for (var i = 0; i < 1000; i++) file('01 - One.flac')],
        hasFreeUploadSlot: true,
        uploadSpeed: 1,
        queueLength: 0,
      );
      final set = SoulseekResultSet()
        ..add(r)
        ..add(r);
      expect(set.fileCount, 1);
      expect(set.albums.single['num_tracks'], 1);
      expect(set.filesOf(set.albums.single), hasLength(1));
      // Each read is the caller's own list.
      set.tracks.clear();
      expect(set.tracks, hasLength(1));
    });

    test('simulated engine refuses to connect without a network', () async {
      final sim = SimulatedSoulseekEngine(speed: 0.001);
      await expectLater(
        sim.connect(username: 'x', password: 'y', listenPort: 0, networkId: ''),
        throwsA(isA<SoulseekEngineException>()),
      );
    });

    test('simulated engine stops itself once drained', () async {
      final sim = SimulatedSoulseekEngine(speed: 0.001);
      await sim.connect(
        username: 'x',
        password: 'y',
        listenPort: 0,
        networkId: '1',
      );
      final ends = <EngineEnd>[];
      sim.ended.listen(ends.add);
      final updates = sim.download(
        'sim_peer_01',
        file('01 - One.flac', size: 1 << 24),
      );
      final done = updates.toList();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await sim.setDraining(true);
      await done;
      await pump();
      await pump();
      expect(ends.single.reason, EngineEndReason.drained);
    });
  });

  group('sharing (M3)', () {
    test('the setup is built per login and handed to connect', () async {
      final seen = <SoulseekConfig>[];
      session.dispose();
      session = SoulseekSession(
        platform: platform,
        config: () => cfg,
        engineFor: (_) => engine,
        now: () => now,
        setup: (c) async {
          seen.add(c);
          return const EngineSetup(
            shareParts: [
              {'part': 0, 'parts': 1, 'root': '/s', 'files': <Object>[]},
            ],
            uploadSlotsWifi: 5,
          );
        },
      );
      await session.goOnline();
      expect(seen.single, cfg);
      expect(engine.lastSetup!.uploadSlotsWifi, 5);
      expect(engine.lastSetup!.shareParts.single['root'], '/s');
    });

    test('a failing share scan still goes online, sharing nothing', () async {
      session.dispose();
      session = SoulseekSession(
        platform: platform,
        config: () => cfg,
        engineFor: (_) => engine,
        now: () => now,
        setup: (_) async => throw const FileSystemException('gone'),
      );
      await session.goOnline();
      expect(session.phase, SoulseekPhase.online);
      expect(engine.lastSetup!.shareParts, isEmpty);
    });

    test('going offline while the share is read: no login', () async {
      final gate = Completer<EngineSetup>();
      session.dispose();
      session = SoulseekSession(
        platform: platform,
        config: () => cfg,
        engineFor: (_) => engine,
        now: () => now,
        setup: (_) => gate.future,
      );
      final online = tryOnline();
      await pump();
      await session.goOffline(OfflineReason.user);
      gate.complete(const EngineSetup());
      expect(await online, isNotNull);
      expect(engine.connects, 0);
    });

    test('uploads: tracked from events, cancel reaches the engine, '
        'dropped with the session', () async {
      await session.goOnline();
      void up(Map<String, Object?> m) =>
          engine.eventsCtl.add(EngineEvent('upload', m));
      up({
        'id': 1,
        'username': 'peer',
        'filename': r'@@maian\A\B\01 - One.flac',
        'size': 1000,
        'state': 'queued',
      });
      up({
        'id': 1,
        'username': 'peer',
        'filename': r'@@maian\A\B\01 - One.flac',
        'size': 1000,
        'bytes': 500,
        'state': 'transferring',
      });
      up({'id': 2, 'state': 'transferring'}); // not an upload: dropped
      engine.eventsCtl.add(const EngineEvent('message', {'id': 3}));
      await pump();
      final u = session.uploads.single;
      expect(u.basename, '01 - One.flac');
      expect(u.progress, 0.5);
      expect(session.uploadingCount, 1);
      expect(session.statusLine, contains('1 uploading'));

      await session.cancelUpload(u);
      expect(engine.engineCalls.last.$1, 'cancelUpload');
      expect(engine.engineCalls.last.$2, {'id': 1});

      // Uploads don't keep the session (Q4): leaving ends it.
      session.appHidden();
      await pump();
      expect(session.phase, SoulseekPhase.offline);
      expect(session.uploads, isEmpty);
    });
  });
}

/// A search that never ends by itself.
class _SlowSearchEngine extends ManualEngine {
  @override
  Stream<SoulseekResponse> search(String query) =>
      StreamController<SoulseekResponse>().stream;
}
