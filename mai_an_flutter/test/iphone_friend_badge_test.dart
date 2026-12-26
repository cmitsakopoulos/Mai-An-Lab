// N5: the iPhone app icon badge reflects unread friend messages and clears
// when they are read; Android does not touch the iOS badge.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/friends.dart' show FriendMessageRecord, FriendType;
import 'package:mai_an_lab/app_shell.dart';
import 'package:mai_an_lab/core/app_config.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/core/notification_health.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/settings_page.dart';
import 'package:mai_an_lab/sync/friends_phone.dart';
import 'package:mai_an_lab/sync/household_login_bridge.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'sync_fakes.dart';

class _Host implements SyncHost {
  final prefs = <String, Object?>{};
  late CompanionSyncManager manager;

  @override
  Object? pref(String key) => prefs[key];
  @override
  Future<void> savePref(String key, Object? value) async => prefs[key] = value;
  @override
  bool inBackground = false;
  @override
  void snack(String text, {SyncIcon? icon, bool red = false}) {}
  @override
  void showPinPrompt(PinPrompt prompt) {}
  @override
  void dismissPinPrompt(PinPrompt prompt) => manager.pinPromptClosed(prompt);
  @override
  void showTransferPrompt(TransferPrompt prompt) {}
  @override
  void dismissTransferPrompt(TransferPrompt prompt) =>
      manager.transferPromptClosed(prompt);
  @override
  TransferQueue? get queue => null;
}

class _FakeFriends extends PhoneFriends {
  _FakeFriends(ConfigController config)
    : super(
        repository: () => null,
        logins: HouseholdLoginBridge(
          repository: () => null,
          settings: config,
          pref: (_) => null,
          savePref: (_, _) async {},
        ),
        pref: (_) => null,
        savePref: (_, _) async {},
      );

  void emit(Map<String, Object?> next) {
    state = next;
    notifyListeners();
  }
}

Future<void> _pumpShell(
  WidgetTester tester, {
  required _FakeFriends friends,
  required ConfigController config,
  required Directory dir,
  required List<int> badges,
  bool Function(int count)? acceptBadge,
}) async {
  final host = _Host();
  final sync = host.manager = CompanionSyncManager(
    host,
    listenerFactory: (f) => FakeListener(f, []),
    deviceName: () async => 'Invented Phone',
  );
  sync.friends = friends;
  final dbPath = '${dir.path}/library.db';
  await tester.runAsync(() async {
    final repo = await LibraryRepository.open(dbPath, writable: true);
    await repo.close();
  });
  final lib = LibraryController(() => LibraryRepository.open(dbPath));
  final browse = BrowseController(
    lib,
    views: LibraryView.fromConfig(const LibraryTabs().visible),
  );
  final landing = LandingController(lib);
  final player = ValueNotifier<PlayerController?>(null);
  final haptics = Haptics(const HapticsConfig(enabled: false));
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    landing.dispose();
    browse.dispose();
    lib.dispose();
    player.dispose();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: Tokens.theme(brightness: Brightness.dark),
      home: AppShell(
        library: lib,
        browse: browse,
        landing: landing,
        player: player,
        haptics: haptics,
        startTab: AppTab.library,
        settings: SettingsDeps(
          dataDir: dir.path,
          config: config,
          library: lib,
          player: player,
          haptics: haptics,
          sync: sync,
        ),
        setAppBadge: (n) async {
          badges.add(n);
          return acceptBadge?.call(n) ?? true;
        },
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets(
    'N5: iPhone updates app icon badge and clears when read',
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('mai_an_badge_ios_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final config = (await tester.runAsync(
        () => ConfigController.load(
          ConfigStore(
            dir.path,
            template: () => File('assets/config_template.toml').readAsString(),
          ),
        ),
      ))!;
      final friends = _FakeFriends(config);
      addTearDown(friends.dispose);
      final badges = <int>[];

      await _pumpShell(
        tester,
        friends: friends,
        config: config,
        dir: dir,
        badges: badges,
      );
      // Initial {'starting': true} does not overwrite the badge prematurely.
      expect(badges, isEmpty);

      friends.emit({'available': true, 'chat_unread': 2});
      await tester.pump();
      expect(badges, [2]);

      // Unrelated update with the same unread count does not re-send.
      friends.emit({'available': true, 'chat_unread': 2, 'now': []});
      await tester.pump();
      expect(badges, [2]);

      // Another message arrives.
      friends.emit({'available': true, 'chat_unread': 3});
      await tester.pump();
      expect(badges, [2, 3]);

      // Messages are read: badge clears to 0.
      friends.emit({'available': true, 'chat_unread': 0});
      await tester.pump();
      expect(badges, [2, 3, 0]);
    },
  );

  test(
    'F3: alertableUnreadOf excludes muted friends and switched-off kinds',
    () {
      FriendMessageRecord msg(
        String key,
        String friend,
        String type, {
        bool read = false,
        bool outgoing = false,
      }) => FriendMessageRecord(
        key: key,
        id: key,
        friend: friend,
        outgoing: outgoing,
        type: type,
        body: const {},
        at: 1,
        read: read,
      );

      final inbox = [
        msg('1', 'alice', FriendType.message),
        msg('2', 'alice', FriendType.songCard),
        msg('3', 'bob', FriendType.message),
        msg('4', 'bob', FriendType.songCard),
        msg('5', 'alice', FriendType.message, read: true),
        msg('6', 'alice', FriendType.message, outgoing: true),
      ];

      expect(alertableUnreadOf(inbox, const {}), 4);
      // Muting Bob excludes Bob's unread messages and song cards.
      expect(
        alertableUnreadOf(inbox, {
          'notify': {
            'off': <String>[],
            'muted': ['bob'],
          },
        }),
        2,
      );
      // Turning off song alerts leaves only text messages.
      expect(
        alertableUnreadOf(inbox, {
          'notify': {
            'off': ['song'],
            'muted': <String>[],
          },
        }),
        2,
      );
      // Turning off both message and song alerts drops the badge to 0.
      expect(
        alertableUnreadOf(inbox, {
          'notify': {
            'off': ['message', 'song'],
            'muted': <String>[],
          },
        }),
        0,
      );
    },
  );

  testWidgets(
    'F3/F7/F15: badge filters alerts, retries after permission refusal, and clears when unavailable',
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('mai_an_badge_fixes_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final config = (await tester.runAsync(
        () => ConfigController.load(
          ConfigStore(
            dir.path,
            template: () => File('assets/config_template.toml').readAsString(),
          ),
        ),
      ))!;
      final friends = _FakeFriends(config);
      addTearDown(friends.dispose);
      final badges = <int>[];
      var allowed = false;

      final prevNotifications = AppNotifications.instance;
      var enabled = false;
      final notifications = AppNotifications(
        read: () async => (enabled: enabled, off: const <String>[]),
      );
      AppNotifications.instance = notifications;
      addTearDown(() {
        AppNotifications.instance = prevNotifications;
        notifications.dispose();
      });
      await notifications.check();

      await _pumpShell(
        tester,
        friends: friends,
        config: config,
        dir: dir,
        badges: badges,
        acceptBadge: (_) => allowed,
      );

      // F3: alert_unread takes precedence over raw chat_unread.
      friends.emit({'available': true, 'chat_unread': 5, 'alert_unread': 2});
      await tester.pump();
      expect(badges, [2]);

      // F7: because setBadgeCount failed (returned false), _lastBadgeCount was
      // not cached; when permission is later granted (AppNotifications.check
      // observes enabled=true), the badge retries and succeeds.
      allowed = true;
      enabled = true;
      await notifications.check();
      await tester.pump();
      expect(badges, [2, 2]);

      // Once accepted, an identical update is not resent.
      friends.emit({
        'available': true,
        'chat_unread': 5,
        'alert_unread': 2,
        'now': [],
      });
      await tester.pump();
      expect(badges, [2, 2]);

      // F15: transitioning to unavailable clears the stale badge to 0.
      friends.emit({'available': false});
      await tester.pump();
      expect(badges, [2, 2, 0]);
    },
  );

  testWidgets(
    'N5: Android does not call the iOS app badge hook',
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('mai_an_badge_android_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final config = (await tester.runAsync(
        () => ConfigController.load(
          ConfigStore(
            dir.path,
            template: () => File('assets/config_template.toml').readAsString(),
          ),
        ),
      ))!;
      final friends = _FakeFriends(config);
      addTearDown(friends.dispose);
      final badges = <int>[];

      await _pumpShell(
        tester,
        friends: friends,
        config: config,
        dir: dir,
        badges: badges,
      );
      friends.emit({'available': true, 'chat_unread': 4});
      friends.emit({'available': true, 'chat_unread': 0});
      expect(badges, isEmpty);
    },
  );
}
