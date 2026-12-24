import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/download_workflow.dart' show JobCancelled;
import 'package:mai_an_core/formats.dart' show FormatProfile;
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/downloads/download_queue.dart';
import 'package:mai_an_lab/downloads/downloads_page.dart';
import 'package:mai_an_lab/ui/source_capsule.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/search/local_search.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:mai_an_lab/ui/choice_menu.dart';
import 'package:mai_an_lab/ui/expandable_tile.dart';
import 'package:mai_an_lab/ui/format_badge.dart';
import 'package:mai_an_lab/ui/media_row.dart';
import 'package:mai_an_lab/ui/selection_bar.dart';
import 'package:mai_an_lab/library/browse_view.dart' show ViewBar;
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/search/search_refine.dart';
import 'package:mai_an_lab/search/search_cards.dart';
import 'package:mai_an_lab/search/search_result_menu.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/soulseek/companion_lab_engine.dart';
import 'package:mai_an_lab/soulseek/companion_lab_page.dart';
import 'package:mai_an_lab/soulseek/iphone_direct_search.dart';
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

class _NoProviderDownloads implements DownloadHost {
  int successes = 0;
  @override
  void downloadSucceeded() => successes++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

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
      case 'queueClearFinished':
        final targets = args['targets'] as Map? ?? const {};
        queue.removeWhere(
          (row) =>
              targets.containsKey(row['key']) &&
              targets[row['key']] == row['batch'] &&
              !['pending', 'active'].contains(row['queueState']),
        );
        return snapshot();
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

  int nextSnapshot = 0;
  Map<String, Object?> snapshot() => {
    'snapshotId': ++nextSnapshot,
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
      leaveGrace: Duration.zero,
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

  test(
    'failed filing retries offline from the original and keeps the tier',
    () async {
      final incoming = file('Track.flac');
      final raw = File('test/goldens/tags/untagged.flac');
      final host = _NoProviderDownloads();
      final queue = DownloadQueue(host)..soulseek = session;
      var attempts = 0;
      session.onCompleted = (transfer, progress) async {
        expect(transfer.localPath, raw.path);
        expect(transfer.requestedTier, FormatProfile.high);
        if (++attempts == 1) throw StateError('Codec unavailable');
        return 'Library/Track.m4a';
      };
      await session.download(
        'peer',
        incoming,
        requestedTier: FormatProfile.high,
      );
      final stream = engine.downloads[incoming.filename]!;
      stream.add(TransferUpdate(TransferState.completed, localPath: raw.path));
      await stream.close();
      await pump();
      final transfer = session.transfers.single;
      expect(transfer.state, TransferState.failed);
      expect(transfer.message, contains('Codec unavailable'));
      expect(queue.completion, isNull);
      expect(host.successes, 0);
      await session.goOffline(OfflineReason.user);
      expect(await session.retry(transfer), isTrue);
      await pump();
      expect(transfer.localPath, 'Library/Track.m4a');
      expect(transfer.state, TransferState.completed);
      expect(attempts, 2);
      expect(host.successes, 1);
      expect(queue.completion, isNotNull);
      expect(engine.connects, 1);
      expect(session.phase, SoulseekPhase.offline);
    },
  );

  test(
    'Stop during filing cancels before a download can show as saved',
    () async {
      final incoming = file('Track.flac');
      final started = Completer<void>();
      final release = Completer<void>();
      session.onCompleted = (transfer, progress) async {
        progress('Converting', 12, 'Converting to AAC');
        started.complete();
        await release.future;
        if (transfer.state == TransferState.cancelled) {
          throw const JobCancelled();
        }
        return 'Library/Track.m4a';
      };
      await session.download('peer', incoming);
      final stream = engine.downloads[incoming.filename]!;
      stream.add(
        const TransferUpdate(TransferState.completed, localPath: 'Track.flac'),
      );
      await started.future;
      await stream.close();
      final transfer = session.transfers.single;
      expect(transfer.state.isFinished, isFalse);
      session.cancel(transfer);
      release.complete();
      await pump();
      expect(transfer.state, TransferState.cancelled);
      expect(transfer.localPath, 'Track.flac');
    },
  );
  group('explicit iPhone foreground sessions', () {
    late ManualEngine direct;
    late ManualEngine companion;
    late SoulseekSession phone;
    late Completer<void> controllerClosed;
    late Directory phoneDir;
    final macActivity = <bool>[];
    var phoneConfigReads = 0;
    setUp(() {
      phoneDir = Directory.systemTemp.createTempSync('iphone_preferences');
      addTearDown(() => phoneDir.deleteSync(recursive: true));
      final preference = IPhoneSoulseekPreference(phoneDir.path);
      controllerClosed = Completer<void>();
      phoneConfigReads = 0;
      macActivity.clear();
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
        keepMacSession: preference.keepMacSession,
        saveKeepMacSession: preference.saveKeepMacSession,
        macDownloadActivity: (active) async => macActivity.add(active),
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
      'Mac lock preference survives relaunch and defaults to disconnect',
      () async {
        final prefs = IPhoneSoulseekPreference(phoneDir.path);
        expect(prefs.keepMacSession, isFalse);
        await phone.chooseIPhoneMode(IPhoneSoulseekMode.companion);
        await phone.startCompanion(
          companion,
          publicNetwork: true,
          reopen: () => companion,
        );
        phone.appHidden();
        await pump();
        await phone.appShown();
        expect(phone.phase, SoulseekPhase.offline);
        expect(companion.connects, 1);
        phone.setKeepMacSession(true);
        expect(IPhoneSoulseekPreference(phoneDir.path).keepMacSession, isTrue);
        phone.setKeepMacSession(false);
        expect(prefs.keepMacSession, isFalse);
      },
    );

    test(
      'Mac download survives hiding; idle timing follows the transfer',
      () async {
        await phone.chooseIPhoneMode(IPhoneSoulseekMode.companion);
        phone.setKeepMacSession(true);
        await phone.startCompanion(companion, publicNetwork: true);
        final search = SearchTabController(
          repository: () => null,
          soulseek: phone,
        );
        addTearDown(search.dispose);
        await search.setSource('qobuz');
        await search.search('controlled');
        await pump();
        expect(search.iphoneMatches, hasLength(1));
        const name = 'controlled.flac';
        await phone.download('fixture', file(name));
        expect(macActivity, [true]);
        phone.appHidden();
        await pump();
        expect(phone.isConnected, isTrue);
        expect(phone.connectedRoute, isNull);
        companion.downloads[file(name).filename]!.add(
          const TransferUpdate(TransferState.completed, bytes: 1000),
        );
        await pump();
        expect(phone.transfers.single.state, TransferState.completed);
        expect(macActivity, [true, false]);
        await phone.appShown();
        expect(phone.connectedRoute, isNotNull);
        expect(companion.connects, 1);
        expect(search.iphoneMatches, hasLength(1));
        expect(companion.queries, ['controlled']);
      },
    );

    test(
      'turning off reconnection cancels an already pending LAN login',
      () async {
        await phone.chooseIPhoneMode(IPhoneSoulseekMode.companion);
        phone.setKeepMacSession(true);
        final next = ManualEngine()..hold = Completer<void>();
        await phone.startCompanion(
          companion,
          publicNetwork: true,
          reopen: () => next,
        );
        companion.endedCtl.add(const EngineEnd(EngineEndReason.network));
        await pump();
        await pump();
        expect(next.connects, 1);
        phone.setKeepMacSession(false);
        next.hold!.complete();
        await pump();
        expect(next.connected, isFalse);
        expect(phone.macReconnectPending, isFalse);
        expect(phone.phase, SoulseekPhase.offline);
      },
    );

    test(
      'lost Mac link retries only in foreground; a partial file can be restarted',
      () async {
        await phone.chooseIPhoneMode(IPhoneSoulseekMode.companion);
        phone.setKeepMacSession(true);
        final next = ManualEngine();
        await phone.startCompanion(
          companion,
          publicNetwork: true,
          reopen: () => next,
        );
        const name = 'fixture.flac';
        await phone.download('fixture', file(name));
        companion.downloads[file(name).filename]!.add(
          const TransferUpdate(TransferState.transferring, bytes: 271),
        );
        await pump();
        phone.appHidden();
        companion.endedCtl.add(const EngineEnd(EngineEndReason.network));
        await pump();
        expect(next.connects, 0);
        expect(phone.macReconnectPending, isTrue);
        final paused = phone.transfers.single;
        expect(paused.state, TransferState.paused);
        expect(paused.bytes, 271);
        expect(macActivity, [true, false]);
        await phone.appShown();
        await phone.appShown();
        await pump();
        expect(next.connects, 1);
        expect(next.downloads, isEmpty);
        phone.resume(paused);
        expect(next.downloads.keys, contains(file(name).filename));
        expect(paused.bytes, 0);
        phone.cancel(paused);
        expect(macActivity, [true, false, true, false]);
        next.endedCtl.add(const EngineEnd(EngineEndReason.kicked, 'VPN lost'));
        await pump();
        await phone.appShown();
        await pump();
        expect(next.connects, 1);
        expect(phone.macReconnectPending, isFalse);
      },
    );

    test(
      'going offline or changing mode cancels a pending Mac reconnect',
      () async {
        await phone.chooseIPhoneMode(IPhoneSoulseekMode.companion);
        phone.setKeepMacSession(true);
        for (final changeMode in [false, true]) {
          await phone.startCompanion(
            companion,
            publicNetwork: true,
            reopen: () => fail('stale retry'),
          );
          phone.appHidden();
          companion.endedCtl.add(const EngineEnd(EngineEndReason.network));
          await pump();
          expect(phone.macReconnectPending, isTrue);
          if (changeMode) {
            await phone.chooseIPhoneMode(IPhoneSoulseekMode.direct);
          } else {
            await phone.goOffline(OfflineReason.user);
          }
          await phone.appShown();
          await pump();
          expect(phone.macReconnectPending, isFalse);
          expect(phone.phase, SoulseekPhase.offline);
        }
      },
    );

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
              listenable: phone.listenable,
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

    SoulseekSession savedPhone() {
      final device = SoulseekSession(
        platform: platform,
        config: () => cfg,
        engineFor: (_) => null,
        initialIPhoneMode: IPhoneSoulseekMode.direct,
        iphoneAccount: const _SavedAccount(),
        iphoneDirectEngine: () => direct,
        reconnectFloor: Duration.zero,
      );
      addTearDown(device.dispose);
      return device;
    }

    Map<String, Object?> savedTrack(int n) => {
      'username': 'peer',
      'filename': file('song-$n.flac').filename,
      'size': 1000,
      'key': 'track-$n',
      'batch': 1,
      'queueState': 'completed',
      'localPath': '/fixture/song-$n.flac',
      'imported': true,
      'bytes': 1000,
    };

    test('hidden VPN loss beats drain and cannot trigger a kick', () async {
      final device = savedPhone();
      device.setDirectLeavePolicy(DirectLeavePolicy.continueOverVpn);
      await device.goOnline(explicitStart: true);
      await device.download('peer', file('background.flac'));
      device.appHidden();
      direct.loseRoute('VPN lost');
      await pump();
      await pump();
      expect(device.lastOffline, OfflineReason.vpnLost);
      expect(device.kicked, isFalse);
      expect(device.transfers.single.state, TransferState.paused);
      await device.appShown();
      expect(direct.connects, 1);
    });

    testWidgets('Direct Done starts after filing and expires once', (
      tester,
    ) async {
      final device = savedPhone();
      final host = _NoProviderDownloads();
      final queue = DownloadQueue(host)..soulseek = device;
      final filed = Completer<String>();
      device.onCompleted = (_, _) => filed.future;
      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(),
          home: Scaffold(
            body: SourceCapsule(
              downloads: queue,
              soulseek: device,
              onSearchTab: true,
              onOpenDownloads: () {},
            ),
          ),
        ),
      );
      await device.goOnline(explicitStart: true);
      final track = file('progress.flac');
      await device.download('peer', track);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      await device.pauseDirectQueue();
      await tester.pumpAndSettle();
      expect(find.text('Done'), findsNothing);
      expect(host.successes, 0);
      await device.resumeDirectQueue();
      await tester.pump();
      final stale = direct.snapshot();
      direct.downloads[track.filename]!.add(
        const TransferUpdate(TransferState.completed, bytes: 1000),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      expect(device.transfers.single.state, TransferState.transferring);
      expect(find.text('Saving…'), findsOneWidget);
      expect(find.text('Done'), findsNothing);
      expect(host.successes, 0);
      filed.complete('/fixture/published.m4a');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(device.transfers.single.state, TransferState.completed);
      expect(host.successes, 1);
      expect(find.text('Done'), findsOneWidget);
      direct.eventsCtl.add(EngineEvent('queue', stale));
      direct._emit();
      await tester.pump(const Duration(milliseconds: 2450));
      expect(device.transfers.single.localPath, '/fixture/published.m4a');
      expect(find.text('Done'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 101));
      await tester.pumpAndSettle();
      expect(find.text('Done'), findsNothing);
      device.clearFinished();
      await tester.pumpAndSettle();
      expect(device.transfers, isEmpty);
      expect(host.successes, 1);
      expect(find.text('Done'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    test(
      'Direct Stop while filing wins over an uncancellable result',
      () async {
        final device = savedPhone();
        final host = _NoProviderDownloads();
        final queue = DownloadQueue(host)..soulseek = device;
        final filed = Completer<String>();
        device.onCompleted = (_, _) => filed.future;
        await device.goOnline(explicitStart: true);
        final track = file('cancel.flac');
        await device.download('peer', track);
        direct.downloads[track.filename]!.add(
          const TransferUpdate(TransferState.completed, bytes: 1000),
        );
        await pump();
        final transfer = device.transfers.single;
        device.cancel(transfer);
        filed.complete('/fixture/late.flac');
        await pump();
        direct._emit();
        await pump();
        expect(transfer.state, TransferState.cancelled);
        expect(queue.completion, isNull);
        expect(host.successes, 0);
        expect(
          direct.engineCalls.where((c) => c.$1 == 'downloadImported'),
          isEmpty,
        );
      },
    );

    test(
      'Direct restore, partial receipt and mixed album never confirm the batch',
      () async {
        direct.queueState = 'finished';
        direct.queue.add(savedTrack(0));
        final device = savedPhone();
        final host = _NoProviderDownloads();
        final queue = DownloadQueue(host)..soulseek = device;
        await pump();
        await device.goOnline(explicitStart: true);
        expect(host.successes, 0);
        final tracks = [file('bad.flac'), file('good.flac')];
        await device.queueDirectSelection(
          tracks.map((f) => (peer: 'peer', file: f)),
        );
        direct.downloads[tracks.first.filename]!.add(
          const TransferUpdate(TransferState.completed, bytes: 123),
        );
        await pump();
        expect(
          device.transfers.singleWhere((t) => t.file == tracks.first).state,
          TransferState.failed,
        );
        expect(host.successes, 0);
        direct.downloads[tracks.last.filename]!.add(
          const TransferUpdate(TransferState.completed, bytes: 1000),
        );
        await pump();
        expect(queue.completion, isNull);
        expect(host.successes, 1);
        direct._emit();
        await pump();
        expect(host.successes, 1);
      },
    );

    testWidgets(
      'Clear finished stays cleared on offline sheet reopen and cold start',
      (tester) async {
        direct.queueState = 'finished';
        direct.queue.addAll(List.generate(22, savedTrack));
        final device = savedPhone();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showSoulseekSheet(context, device),
                  child: const Text('Open session'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open session'));
        await tester.pumpAndSettle();
        final clear = find.text('Clear finished');
        await tester.scrollUntilVisible(
          clear,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Downloads (22)'), findsOneWidget);
        await tester.tap(clear);
        await tester.pumpAndSettle();
        expect(find.text('Downloads (0)'), findsOneWidget);
        Navigator.pop(tester.element(find.text('Downloads (0)')));
        await tester.pumpAndSettle();
        await device.loadSavedDirectQueue();
        await tester.tap(find.text('Open session'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.textContaining('Downloads ('),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Downloads (0)'), findsOneWidget);
        expect(clear, findsNothing);
        final restarted = savedPhone();
        await tester.pump();
        expect(restarted.transfers, isEmpty);
        expect(direct.connects, 0);
      },
    );

    test(
      'clear keeps partials and new completions across delayed queue events',
      () async {
        direct.queueState = 'paused';
        direct.queue.addAll([
          savedTrack(1),
          savedTrack(2)..addAll({'queueState': 'pending', 'bytes': 400}),
        ]);
        final device = savedPhone();
        await pump();
        await device.goOnline(explicitStart: true);
        final stale = direct.snapshot();
        device.clearFinished();
        await pump();
        expect(device.directQueue!.items.single.bytes, 400);
        expect(device.directQueue!.remaining, 1);
        final afterClear = direct.snapshot();
        direct.queue.last.addAll({'queueState': 'completed', 'bytes': 1000});
        direct.queue.add(savedTrack(1)..['batch'] = 2);
        direct.queueState = 'finished';
        direct._emit();
        direct.eventsCtl.add(EngineEvent('queue', stale));
        direct.eventsCtl.add(EngineEvent('queue', afterClear));
        await pump();
        expect(device.transfers, hasLength(2));
        expect(device.directQueue!.remaining, 0);
        expect(
          device.transfers.every((t) => t.state == TransferState.completed),
          isTrue,
        );
      },
    );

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
        await tester.ensureVisible(folder);
        await tester.tap(folder);
        await tester.pump(const Duration(milliseconds: 400));
        final download = find.byType(FilledButton).last;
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
            final el = target.evaluate().first;
            await Scrollable.ensureVisible(el, alignment: 0.5);
            await tester.pumpAndSettle();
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
          expect(phone.transfers, isEmpty);
          await tap(find.text('High'));
          expect(phone.transfers, hasLength(1));
          expect(phone.transfers.single.requestedTier, FormatProfile.high);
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
          // Keep the production 5.2 streaming banner live until Stop.
          final search = ctrl.search('new tracks');
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(ctrl.iphoneMatches, hasLength(2));
          ctrl.stopSoulseekSearch();
          await tester.pump();
          await search;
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
          await tap(find.text('Hi-Res'));
          expect(phone.transfers, hasLength(4));
          expect(phone.transfers.first.requestedTier, FormatProfile.hiRes);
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

  group('failing loudly (D9, M1)', () {
    test('a dismissed or retried failure cannot send a late alert', () async {
      await session.goOnline();
      await session.download('alice', file('One.flac'));
      await session.download('alice', file('Two.flac'));
      for (final c in engine.downloads.values) {
        c.add(const TransferUpdate(TransferState.failed));
      }
      await pump();
      final before = platform.alerts.length;
      session.dismiss(session.transfers.first);
      expect(await session.retry(session.transfers.single), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      expect(platform.alerts.length, before);
    });

    test(
      'two failures from one peer: one notification, nothing retried',
      () async {
        await session.goOnline();
        await session.download('alice', file('01 - One.flac'));
        await session.download('alice', file('02 - Two.flac'));
        final asked = engine.downloads.length;
        for (final c in engine.downloads.values) {
          c.add(
            const TransferUpdate(
              TransferState.failed,
              message: 'The peer is offline.',
            ),
          );
        }
        await pump();
        final before = platform.alerts.length;
        await Future<void>.delayed(const Duration(milliseconds: 2100));
        expect(platform.alerts.length, before + 1);
        expect(platform.alerts.last, "Couldn't get 2 files from alice");
        expect(engine.downloads.length, asked, reason: 'no retry on its own');
        final failed = session.transfers.first;
        expect(failed.state, TransferState.failed);

        // Get again is the user's tap.
        expect(await session.retry(failed), isTrue);
        expect(failed.state, TransferState.requested);
        session.cancel(failed);
        session.dismiss(failed);
        expect(session.transfers.map((t) => t.id), isNot(contains(failed.id)));
      },
    );

    test('bytes and the start of moving stamp lastBytesAt', () async {
      await session.goOnline();
      await session.download('peer', file('01 - One.flac'));
      final c = engine.downloads.values.single;
      c.add(const TransferUpdate(TransferState.transferring, bytes: 0));
      await pump();
      final t = session.transfers.single;
      expect(t.lastBytesAt, now);
      now = now.add(const Duration(seconds: 30));
      c.add(const TransferUpdate(TransferState.transferring, bytes: 100));
      await pump();
      expect(t.lastBytesAt, now);
    });
  });

  group('one login per account (5.2 F10: D21, D22, D24)', () {
    test(
      'a kick is its own reason: offline, loud, never back by itself',
      () async {
        await session.goOnline();
        await session.download('peer', file('01 - One.flac'));
        engine.endedCtl.add(
          const EngineEnd(EngineEndReason.kicked, 'Logged in elsewhere.'),
        );
        await pump();
        await pump();
        expect(session.phase, SoulseekPhase.offline);
        expect(session.kicked, isTrue);
        expect(session.lastOffline, OfflineReason.kicked);
        expect(session.note, contains('signed this account in somewhere else'));
        expect(session.note, contains('Logged in elsewhere.'));
        expect(session.note, isNot(contains('engine')));
        expect(platform.alerts.last, 'Soulseek signed in somewhere else');
        expect(session.endedUnseen, isTrue);
        expect(session.transfers.single.state, TransferState.paused);

        // Past the floor, a job asking for the session still gets nothing.
        now = now.add(const Duration(minutes: 5));
        final connects = engine.connects;
        await expectLater(
          session.goOnline(),
          throwsA(
            isA<SoulseekBlockedException>().having(
              (e) => e.block,
              'block',
              SoulseekBlock.kicked,
            ),
          ),
        );
        await expectLater(
          session.download('peer', file('02 - Two.flac'), resume: false),
          throwsA(isA<SoulseekBlockedException>()),
        );
        expect(engine.connects, connects, reason: 'no login after a kick');

        // The user's Go online (or a search they typed) is the Resume.
        await session.goOnline(resume: true);
        expect(session.isConnected, isTrue);
        expect(session.kicked, isFalse);
        expect(engine.connects, connects + 1);
      },
    );

    test('a kick within the floor still waits the floor on Resume', () async {
      await session.goOnline();
      engine.endedCtl.add(const EngineEnd(EngineEndReason.kicked));
      await pump();
      await pump();
      expect(session.kicked, isTrue);
      await expectLater(
        session.goOnline(resume: true),
        throwsA(
          isA<SoulseekBlockedException>().having(
            (e) => e.block,
            'block',
            SoulseekBlock.cooldown,
          ),
        ),
      );
      expect(session.kicked, isTrue, reason: 'still waiting for the user');
    });

    test(
      'quiet wind-downs (idle, window closed, took over) raise no alert',
      () async {
        for (final reason in [
          OfflineReason.idle,
          OfflineReason.windowClosed,
          OfflineReason.tookOver,
        ]) {
          await session.goOnline();
          final alerts = platform.alerts.length;
          await session.goOffline(reason, detail: 'Pixel');
          expect(session.phase, SoulseekPhase.offline, reason: reason.name);
          expect(platform.alerts.length, alerts, reason: reason.name);
          expect(session.endedUnseen, isFalse, reason: reason.name);
          expect(session.lastOffline, reason);
          expect(session.kicked, isFalse);
          now = now.add(const Duration(minutes: 1));
        }
        expect(session.note, contains('Pixel took over Soulseek'));
      },
    );

    test('the computer going away is loud and says why', () async {
      await session.goOnline();
      await session.goOffline(OfflineReason.computerAway);
      expect(session.note, contains('slept, locked or switched user'));
      expect(session.endedUnseen, isTrue);
    });

    test('before login: the other app online refuses, take over waits the '
        'floor', () async {
      var otherOnline = true;
      final asked = <bool>[];
      session.dispose();
      session = SoulseekSession(
        platform: platform,
        config: () => cfg,
        engineFor: (_) => engine,
        now: () => now,
        reconnectFloor: const Duration(milliseconds: 20),
      );
      session.beforeLogin = () async {
        asked.add(session.takingOver);
        if (!otherOnline) return;
        if (!session.takingOver) {
          throw SoulseekBlockedException(
            SoulseekBlock.inUseElsewhere,
            'Soulseek is online on Mac.',
          );
        }
        otherOnline = false;
        final waited = Stopwatch()..start();
        await session.waitOutFloor();
        expect(waited.elapsedMilliseconds, greaterThanOrEqualTo(15));
      };
      await expectLater(
        session.goOnline(resume: true),
        throwsA(
          isA<SoulseekBlockedException>().having(
            (e) => e.block,
            'block',
            SoulseekBlock.inUseElsewhere,
          ),
        ),
      );
      expect(engine.connects, 0);
      await session.goOnline(resume: true, takeOver: true);
      expect(session.isConnected, isTrue);
      expect(asked, [false, true]);
      expect(session.takingOver, isFalse);
      expect(engine.connects, 1);
    });
  });

  group('no linger', () {
    test('gone past the grace with nothing moving: offline', () async {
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
      await pump();
      expect(session.phase, SoulseekPhase.draining);
      await session.appShown();
      expect(session.phase, SoulseekPhase.online);
    });

    group('a short look elsewhere', () {
      // Long enough that only coming back can explain what these see.
      late SoulseekSession patient;
      setUp(() {
        patient = SoulseekSession(
          platform: platform,
          config: () => cfg,
          engineFor: (_) => engine,
          now: () => now,
          leaveGrace: const Duration(hours: 1),
        );
        addTearDown(patient.dispose);
      });

      test('while online: nothing changes', () async {
        await patient.goOnline();
        await patient.download('slow', file('02 - Two.flac'));
        engine.downloads.values.first.add(
          const TransferUpdate(TransferState.queuedRemotely, queuePosition: 9),
        );
        await pump();
        patient.appHidden();
        await pump();
        expect(patient.phase, SoulseekPhase.online);
        expect(patient.transfers.single.state, TransferState.queuedRemotely);
        await patient.appShown();
        await pump();
        expect(patient.phase, SoulseekPhase.online);
        expect(engine.connects, 1);
        expect(engine.drainCalls, isEmpty);
      });

      test('while logging in: the login goes through', () async {
        final gate = engine.hold = Completer<void>();
        final login = patient.goOnline();
        await pump();
        expect(patient.phase, SoulseekPhase.connecting);
        patient.appHidden();
        await pump();
        gate.complete();
        await login;
        expect(patient.phase, SoulseekPhase.online);
        await patient.appShown();
        expect(patient.phase, SoulseekPhase.online);
      });

      test('the VPN going still ends it at once', () async {
        await patient.goOnline();
        patient.appHidden();
        platform.changeNetwork(
          const NetworkStatus(known: true, internet: true),
        );
        await pump();
        await pump();
        expect(patient.phase, SoulseekPhase.offline);
        expect(patient.lastOffline, OfflineReason.vpnLost);
      });
    });

    test('coming back stops the clock', () async {
      await session.goOnline();
      session.appHidden();
      await session.appShown();
      await pump();
      await pump();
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
                SourceCapsule(
                  soulseek: session,
                  onSearchTab: false,
                  onOpenDownloads: () {},
                ),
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
    expect(find.text('25% of 4 KB from peer'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Go offline'));
    await tester.runAsync(pump);
    await tester.pumpAndSettle();
    expect(session.phase, SoulseekPhase.offline);
    expect(find.textContaining('Go online and resume 1'), findsOneWidget);
    final queue = DownloadQueue(_NoProviderDownloads())..soulseek = session;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DownloadsPage(queue: queue, onSnack: (_) {}),
        ),
      ),
    );
    expect(find.textContaining('Paused'), findsOneWidget);
    expect(find.textContaining('Soulseek · One'), findsOneWidget);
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
      expect(ctrl.switchSources, isEmpty);
      await config.update({
        'soulseek': {'enabled': true},
      });
      expect(ctrl.switchSources, ['soulseek']);
      await ctrl.setSource('soulseek');
      expect(ctrl.isSoulseek, isTrue);
      expect(ctrl.sourceLabel, 'Soulseek');
      await config.update({
        'soulseek': {'enabled': false},
      });
      // Soulseek is the only online source left (5.3): turned off, the
      // switch is empty and Search keeps to the library.
      expect(ctrl.switchSources, isEmpty);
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
      expect(
        ctrl.refine.sort,
        SearchSort.relevance,
        reason: 'Clear resets sort to Best match (E3)',
      );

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

    test('answers streaming in never move shown rows (P3)', () async {
      final eng = _StreamingEngine();
      final s2 = SoulseekSession(
        platform: platform,
        config: () => cfg,
        engineFor: (_) => eng,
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
      c2.setViewMode(SearchViewMode.tracks);
      SoulseekResponse peer(String user, String name, {bool free = true}) =>
          SoulseekResponse(
            username: user,
            files: [file(name)],
            hasFreeUploadSlot: free,
            uploadSpeed: 1,
            queueLength: free ? 0 : 9,
          );
      Future<void> settle() async {
        // The page publishes at most every 350 ms.
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }

      final running = c2.search('album');
      for (var i = 0; i < 5 && !c2.soulseekSearching; i++) {
        await pump();
      }
      eng.answers.add(peer('queued', '01 - Slow.mp3', free: false));
      await settle();
      expect(c2.tracks.map((t) => t['username']), ['queued']);

      // A better answer (free slot, lossless) arrives: it waits.
      eng.answers.add(peer('free', '01 - Best.flac'));
      await settle();
      expect(c2.tracks.map((t) => t['username']), ['queued']);
      expect(c2.betterMatches, 1);
      // The header banner counts who answered (M2), with Stop.
      expect(c2.searchBanner!.line, 'Asking Soulseek… 2 people, 2 files');
      expect(c2.searchSummary, isNull);

      // The user scrolled: the end of the search doesn't re-sort.
      c2.noteScrolled(true);
      await eng.answers.close();
      await running.timeout(const Duration(seconds: 2));
      expect(c2.tracks.map((t) => t['username']), ['queued']);
      expect(c2.betterMatches, 1);
      expect(c2.searchBanner, isNull);
      expect(c2.searchSummary!.line, 'Done: 2 people answered');

      // "1 better match — show".
      c2.showBetterMatches();
      expect(c2.tracks.map((t) => t['username']), ['free', 'queued']);
      expect(c2.betterMatches, 0);
      c2.dispose();
      s2.dispose();
    });

    test('not scrolled: one re-sort when the search ends (P3)', () async {
      final eng = _StreamingEngine();
      final s2 = SoulseekSession(
        platform: platform,
        config: () => cfg,
        engineFor: (_) => eng,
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
      c2.setViewMode(SearchViewMode.tracks);
      final running = c2.search('album');
      for (var i = 0; i < 5 && !c2.soulseekSearching; i++) {
        await pump();
      }
      eng.answers.add(
        SoulseekResponse(
          username: 'queued',
          files: [file('01 - Slow.mp3')],
          hasFreeUploadSlot: false,
          uploadSpeed: 1,
          queueLength: 9,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));
      // The page draws what has come (rows count as shown once drawn).
      expect(c2.tracks.single['username'], 'queued');
      eng.answers.add(
        SoulseekResponse(
          username: 'free',
          files: [file('01 - Best.flac')],
          hasFreeUploadSlot: true,
          uploadSpeed: 1,
          queueLength: 0,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(c2.tracks.first['username'], 'queued');
      await eng.answers.close();
      await running.timeout(const Duration(seconds: 2));
      expect(c2.tracks.map((t) => t['username']), ['free', 'queued']);
      expect(c2.betterMatches, 0);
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
      // The empty state names the VPN and offers Try again (M3).
      expect(ctrl.remoteBlock, SoulseekBlock.noVpn);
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
    expect(
      resultSubtitle(track),
      'Artist  ·  Album  ·  1 source  ·  FLAC  ·  3.0 MB',
    );
    expect(resultSubtitle(set.albums.single), 'Artist  ·  1 file  ·  1 source');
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

  Future<SearchTabController> pumpSearch(WidgetTester tester) async {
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
            onOpenSettings: ([_]) {},
            onPlayTrack: (_) {},
            onOpenInLibrary: (_, _) {},
          ),
        ),
      ),
    );
    await tester.pump();
    return ctrl;
  }

  testWidgets(
    'matching releases share a tile and the chosen peer supplies Get',
    (tester) async {
      tester.view.physicalSize = const Size(340, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      engine.responses = [
        for (final (user, depth, free) in [
          ('archive', 16, true),
          ('alternate', 16, false),
          ('studio', 24, false),
        ])
          SoulseekResponse(
            username: user,
            files: [
              SoulseekFile(
                filename: '$user/Artist/Studies/01 - Sine.flac',
                size: 10000,
                bitDepth: depth,
                sampleRate: depth == 16 ? 44100 : 96000,
                lengthSeconds: 125,
              ),
            ],
            hasFreeUploadSlot: free,
            uploadSpeed: 1000,
            queueLength: free ? 0 : 3,
          ),
      ];
      final ctrl = await pumpSearch(tester);
      expect(find.text('2 results'), findsNothing);
      expect(find.byType(ViewBar), findsOneWidget);
      expect(find.byType(MediaRow), findsNWidgets(2));
      expect(
        tester
            .widgetList<FormatBadge>(find.byType(FormatBadge))
            .map((b) => b.tone),
        [FormatBadgeTone.lossless, FormatBadgeTone.hiRes],
      );
      expect(find.textContaining('2 sources'), findsOneWidget);
      expect(find.byTooltip('Free slot'), findsOneWidget);
      await tester.tap(find.text('Folders'));
      await tester.pumpAndSettle();
      expect(find.byType(ExpandableTile), findsNWidgets(2));
      await tester.tap(find.text('Studies').first);
      await tester.pumpAndSettle();
      expect(find.byType(MediaRow), findsOneWidget);
      expect(find.text('Get · CD Quality · on This phone'), findsOneWidget);
      await tester.longPress(find.text('Studies').first);
      await tester.pumpAndSettle();
      expect(find.byType(MediaMenuCard), findsOneWidget);
      expect(find.widgetWithText(MenuRow, 'Save to wishlist'), findsOneWidget);
      await tester.tap(find.widgetWithText(MenuRow, 'Choose source…'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('alternate'));
      await tester.pumpAndSettle();
      expect(ctrl.albums.first['username'], 'alternate');
      expect(ctrl.visibleRows()[1].item['username'], 'alternate');
      await tester.tap(find.text('Get · CD Quality · on This phone'));
      await tester.pumpAndSettle();
      expect(engine.downloads.keys.single, startsWith('alternate/'));
      engine.downloads.values.single.add(
        const TransferUpdate(TransferState.transferring, bytes: 4200),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Downloading · 42%'), findsOneWidget);
      engine.downloads.values.single.add(
        const TransferUpdate(TransferState.failed, message: 'Declined'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Try someone else'));
      await tester.pumpAndSettle();
      expect(engine.downloads, hasLength(1), reason: 'retry requires a choice');
      await tester.tap(find.text('Get from archive'));
      await tester.pumpAndSettle();
      expect(engine.downloads.keys.last, startsWith('archive/'));
      await tester.tap(find.text('Tracks'));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('Sine').first);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Select…'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Select…'));
      await tester.pumpAndSettle();
      expect(find.byType(SelectionBar), findsOneWidget);
      expect(find.byType(Checkbox), findsNWidgets(2));
      expect(find.text('1 selected'), findsOneWidget);
      await tester.tap(find.text('All'));
      await tester.pumpAndSettle();
      expect(find.text('2 selected'), findsOneWidget);
    },
  );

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
    final ctrl = await pumpSearch(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Folders'), findsWidgets);
    expect(find.text('Artists'), findsNothing);
    expect(find.byTooltip('Sort'), findsNothing);

    await tester.tap(find.byTooltip('Filter results'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Size'));
    await tester.pumpAndSettle();
    expect(ctrl.refine.sort, SearchSort.size);
    expect(ctrl.tracks.first['size'], 3000);

    await tester.tap(find.text('Lossless only'));
    await tester.pumpAndSettle();
    expect(ctrl.tracks.single['filename'], contains('a.flac'));
    expect(find.text('Show 1 result'), findsOneWidget); // the Tracks tab
    await tester.tap(find.text('Show 1 result'));
    await tester.pumpAndSettle();
    expect(find.text('1 of 3 results'), findsNothing);
    expect(find.text('Filters hide 2'), findsOneWidget);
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
/// Answers arrive when the test adds them.
class _StreamingEngine extends ManualEngine {
  final answers = StreamController<SoulseekResponse>();
  @override
  Stream<SoulseekResponse> search(String query) => answers.stream;
}

class _SlowSearchEngine extends ManualEngine {
  @override
  Stream<SoulseekResponse> search(String query) =>
      StreamController<SoulseekResponse>().stream;
}
