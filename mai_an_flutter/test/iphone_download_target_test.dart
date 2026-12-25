// S14: on iPhone, Settings and Search result menus do not offer or display an
// ineffective "Download on" choice; the household default and Android stay
// unchanged.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show DeviceRecord, DeviceRole;
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/downloads/household_downloads.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/settings/auth_settings.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/settings_page.dart';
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

Future<SettingsDeps> _makeDeps(WidgetTester tester, Directory dir) async {
  final config = (await tester.runAsync(
    () => ConfigController.load(
      ConfigStore(
        dir.path,
        template: () => File('assets/config_template.toml').readAsString(),
      ),
    ),
  ))!;
  final dbPath = '${dir.path}/library.db';
  await tester.runAsync(() async {
    final repo = await LibraryRepository.open(dbPath, writable: true);
    await repo.close();
  });
  final lib = LibraryController(() => LibraryRepository.open(dbPath));
  final player = ValueNotifier<PlayerController?>(null);
  final haptics = Haptics(const HapticsConfig(enabled: false));
  final host = _Host();
  final sync = host.manager = CompanionSyncManager(
    host,
    listenerFactory: (f) => FakeListener(f, []),
    deviceName: () async => 'Invented Phone',
  );
  sync.household = const [
    DeviceRecord(
      uid: 'mac',
      name: 'Studio Mac',
      kind: 'computer',
      role: DeviceRole.companion,
      can: {'download:soulseek'},
    ),
  ];
  final household = HouseholdDownloads(sync, () => null, null)
    ..defaults = {'soulseek': 'mac'};
  sync.householdDownloads = household;
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    lib.dispose();
    player.dispose();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  });
  return SettingsDeps(
    dataDir: dir.path,
    config: config,
    library: lib,
    player: player,
    haptics: haptics,
    sync: sync,
  );
}

void main() {
  testWidgets(
    'S14: iPhone hides Download on in Services and Settings search without changing the household default',
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('mai_an_s14_ios_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final deps = await _makeDeps(tester, dir);

      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(brightness: Brightness.dark),
          home: Scaffold(body: AuthGroup(deps: deps)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Default quality'), findsOneWidget);
      expect(find.text('Download on'), findsNothing);
      expect(deps.sync!.householdDownloads!.defaults['soulseek'], 'mac');

      // Also hidden from Settings search on iPhone.
      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(brightness: Brightness.dark),
          home: SettingsScreen(deps: deps),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'download on');
      await tester.pumpAndSettle();
      expect(find.text('Download on'), findsNothing);
    },
  );

  testWidgets(
    'S14: Android keeps Download on in Services and Settings search',
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('mai_an_s14_android_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final deps = await _makeDeps(tester, dir);

      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(brightness: Brightness.dark),
          home: Scaffold(body: AuthGroup(deps: deps)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Download on'), findsOneWidget);
      expect(find.text('Studio Mac'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(brightness: Brightness.dark),
          home: SettingsScreen(deps: deps),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'download on');
      await tester.pumpAndSettle();
      expect(find.text('Download on'), findsOneWidget);
    },
  );

  test(
    'S14: Search result Get label ignores household default on iPhone Direct',
    () {
      final item = <String, Object?>{
        'source': 'soulseek',
        'media_type': 'track',
        'title': 'Song',
        'artist': 'Artist',
        'quality': 'FLAC 16-bit',
        'format': 'flac',
        'bit_depth': 16,
      };

      expect(
        searchResultGetLabel(
          item,
          defaultQuality: 'cd',
          householdDestination: 'Studio Mac',
          isIPhone: true,
        ),
        'Get · CD Quality · on This phone',
      );
      // Searching through an online Mac Companion still names the Mac.
      expect(
        searchResultGetLabel(
          item,
          defaultQuality: 'cd',
          soulseekThrough: 'Studio Mac',
          householdDestination: 'Studio Mac',
          isIPhone: true,
        ),
        'Get · CD Quality · on Studio Mac',
      );
      // Android keeps the household destination.
      expect(
        searchResultGetLabel(
          item,
          defaultQuality: 'cd',
          householdDestination: 'Studio Mac',
          isIPhone: false,
        ),
        'Get · CD Quality · on Studio Mac',
      );
    },
  );
}
