import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/settings_page.dart';
import 'package:mai_an_lab/soulseek/iphone_sharing.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_shares.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'support/fake_soulseek_platform.dart';
import 'package:mai_an_lab/sync/friends_phone.dart';
import 'package:mai_an_lab/sync/household_login_bridge.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/together/together_screen.dart';
import 'package:mai_an_lab/ui/tokens.dart';

class _SpyPhoneFriends extends PhoneFriends {
  _SpyPhoneFriends({
    required super.repository,
    required super.logins,
    required super.pref,
    required super.savePref,
    Map<String, Object?>? initialState,
  }) {
    if (initialState != null) state = initialState;
  }

  final List<bool> networkOnline = [];

  @override
  Future<void> tick() async {}

  @override
  Future<Map<String, Object?>> act(
    String action, [
    Map<String, Object?> body = const {},
  ]) async {
    if (action == 'chats') return const {'chats': <Object?>[]};
    return super.act(action, body);
  }

  @override
  Future<void> networkChanged({bool online = true}) async {
    networkOnline.add(online);
  }
}

class _MinHost implements SyncHost {
  final prefs = <String, Object?>{};
  @override
  Object? pref(String key) => prefs[key];
  @override
  Future<void> savePref(String key, Object? value) async => prefs[key] = value;
  @override
  bool get inBackground => false;
  @override
  void snack(String text, {SyncIcon? icon, bool red = false}) {}
  @override
  void showPinPrompt(PinPrompt prompt) {}
  @override
  void dismissPinPrompt(PinPrompt prompt) {}
  @override
  void showTransferPrompt(TransferPrompt prompt) {}
  @override
  void dismissTransferPrompt(TransferPrompt prompt) {}
  @override
  TransferQueue? get queue => null;
}

void main() {
  testWidgets(
    'Hub pending friend request stays overflow-free at 320pt and 2x text',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('hub_320_test');
      addTearDown(() => dir.deleteSync(recursive: true));
      final repo = (await tester.runAsync(
        () => LibraryRepository.open('${dir.path}/library.db', writable: true),
      ))!;
      addTearDown(() => tester.runAsync(repo.close));
      final prefs = <String, Object?>{};
      final cfg = (await tester.runAsync(
        () => ConfigController.load(
          ConfigStore(dir.path, template: () async => ''),
        ),
      ))!;
      final logins = HouseholdLoginBridge(
        repository: () => repo,
        settings: cfg,
        pref: (k) => prefs[k],
        savePref: (k, v) async => prefs[k] = v,
      );
      final friends = _SpyPhoneFriends(
        repository: () => repo,
        logins: logins,
        pref: (k) => prefs[k],
        savePref: (k, v) async => prefs[k] = v,
        initialState: {
          'available': true,
          'name': 'Fixture Home',
          'friends': [
            {
              'identity': 'a' * 64,
              'name': 'Very Long Friend Household Name',
              'household': 'Another Household',
              'state': 'pendingIn',
              'grants': const {'cards': true},
            },
          ],
        },
      );
      addTearDown(friends.dispose);

      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2.0)),
            child: child!,
          ),
          home: Scaffold(body: TogetherScreen(friends: friends)),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Accept'), findsOneWidget);
      expect(find.byTooltip('Decline'), findsOneWidget);
    },
  );

  testWidgets('Fresh Hub without friends keeps PhoneFriends read-only', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('hub_readonly_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    final repo = (await tester.runAsync(
      () => LibraryRepository.open('${dir.path}/library.db', writable: true),
    ))!;
    addTearDown(() => tester.runAsync(repo.close));
    final prefs = <String, Object?>{};
    final cfg = (await tester.runAsync(
      () => ConfigController.load(
        ConfigStore(dir.path, template: () async => ''),
      ),
    ))!;
    final logins = HouseholdLoginBridge(
      repository: () => repo,
      settings: cfg,
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
    );
    final friends = _SpyPhoneFriends(
      repository: () => repo,
      logins: logins,
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
      initialState: const {'available': true, 'name': null, 'friends': <Object?>[]},
    );
    addTearDown(friends.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(body: TogetherScreen(friends: friends)),
      ),
    );
    await tester.pumpAndSettle();

    expect(await friends.act('chats'), {'chats': <Object?>[]});
    expect(prefs, isEmpty);
  });

  testWidgets(
    'Regrouped Settings surfaces iPhone Soulseek Sharing (OFF by default) under Services',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final dir = Directory.systemTemp.createTempSync('settings_sharing_test');
      addTearDown(() => dir.deleteSync(recursive: true));
      final cfg = (await tester.runAsync(
        () => ConfigController.load(
          ConfigStore(dir.path, template: () async => ''),
        ),
      ))!;
      final library = LibraryController(
        () => LibraryRepository.open('${dir.path}/library.db', writable: true),
      );
      addTearDown(library.dispose);
      final player = ValueNotifier<PlayerController?>(null);
      addTearDown(player.dispose);
      final phone = SoulseekSession(
        platform: FakePlatform(),
        config: () => const SoulseekConfig(),
        engineFor: (_) => null,
        initialIPhoneMode: IPhoneSoulseekMode.direct,
      );
      addTearDown(phone.dispose);
      final folder = IPhoneShareFolder(dir, dir.path);
      final sharing = IPhoneSharing(
        documents: dir,
        folder: folder,
        libraryStore: IPhoneLibraryShareStore(dir.path),
        ledger: IPhoneDownloadLedger(dir.path, dir.path),
        history: IPhoneUploadHistory(dir.path),
        music: () => '${dir.path}/Music',
        libraryFacts: () async => const LibraryFacts(paths: []),
        accountIdentity: () async => null,
      )..pickFolder = (_) async => null;
      await tester.runAsync(() async {
        await folder.load();
        await sharing.load();
      });
      addTearDown(sharing.dispose);

      tester.view.physicalSize = const Size(390, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(),
          home: SettingsScreen(
            deps: SettingsDeps(
              dataDir: dir.path,
              config: cfg,
              library: library,
              player: player,
              haptics: Haptics(const HapticsConfig()),
              soulseekShares: sharing.shares,
              iphoneSoulseek: phone,
              iphoneSharing: sharing,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('LISTENING'), findsOneWidget);
      expect(find.text('LIBRARY'), findsOneWidget);
      expect(find.text('SERVICES'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'sharing');
      await tester.pumpAndSettle();
      expect(find.text('Soulseek sharing'), findsOneWidget);
      expect(sharing.source, IPhoneShareSource.off);
      expect(sharing.libraryStore.enabled, isFalse);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  test('SyncPaths.networkChanged notifies PhoneFriends with online state', () async {
    final dir = Directory.systemTemp.createTempSync('sync_paths_friends_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    final repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
    );
    addTearDown(repo.close);
    final prefs = <String, Object?>{};
    final cfg = await ConfigController.load(
      ConfigStore(dir.path, template: () async => ''),
    );
    final logins = HouseholdLoginBridge(
      repository: () => repo,
      settings: cfg,
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
    );
    final friends = _SpyPhoneFriends(
      repository: () => repo,
      logins: logins,
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
      initialState: const {'available': true, 'running': true},
    );
    addTearDown(friends.dispose);

    final sync = CompanionSyncManager(_MinHost())..friends = friends;
    addTearDown(() async {
      await sync.stop();
      sync.dispose();
    });

    sync.networkChanged({
      'transport': 'none',
      'iface': '',
      'validated': false,
    });
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(friends.networkOnline, [false]);

    sync.networkChanged({
      'transport': 'cell',
      'iface': 'pdp_ip0',
      'validated': true,
    });
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(friends.networkOnline, [false, true]);
  });
}
