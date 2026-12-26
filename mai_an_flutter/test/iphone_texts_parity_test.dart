// T1 (iPhone): delete permission error, Speech Recognition row on Permissions,
// Permission access row in Settings search, reason on greyed-out Via Mac
// Companion, and Punch help matching iPhone controls.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/settings/audio_dsp.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/groups.dart';
import 'package:mai_an_lab/settings/settings_kit.dart';
import 'package:mai_an_lab/settings/settings_page.dart';
import 'package:mai_an_lab/settings/settings_search.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_ui.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'support/fake_soulseek_platform.dart';
import 'support/simulated_soulseek_engine.dart';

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
  );
}

Finder _info(String title) =>
    find.byWidgetPredicate((w) => w is SettingsInfoButton && w.title == title);

void main() {
  test(
    'T1/F25: _deleteFile maps EPERM/EACCES using platform-specific wording',
    () async {
      final iosMsg = LibraryController.deletePermissionError(ios: true);
      expect(iosMsg, isNot(contains('Android')));
      expect(iosMsg, isNot(contains('Manage All Files')));
      expect(iosMsg, contains('Permission denied'));

      final androidMsg = LibraryController.deletePermissionError(ios: false);
      expect(androidMsg, contains("Android requires 'Manage All Files'"));

      final dir = Directory.systemTemp.createTempSync('mai_an_del_test_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final dbPath = '${dir.path}/library.db';
      final repo = await LibraryRepository.open(dbPath, writable: true);
      await repo.close();
      final lib = LibraryController(() => LibraryRepository.open(dbPath));
      addTearDown(lib.dispose);

      final iosErr = await lib.deleteFileForTesting(
        '/invented/song.flac',
        ios: true,
        delete: (p) => throw FileSystemException(
          'Cannot delete file',
          p,
          const OSError('Permission denied', 13),
        ),
      );
      expect(iosErr, iosMsg);

      final androidErr = await lib.deleteFileForTesting(
        '/invented/song.flac',
        ios: false,
        delete: (p) => throw FileSystemException(
          'Cannot delete file',
          p,
          const OSError('Operation not permitted', 1),
        ),
      );
      expect(androidErr, androidMsg);
    },
  );

  test('F17/F23: Settings row keywords are scoped by platform', () {
    List<String> ids(String q, {required bool ios}) => [
      for (final r in searchSettingRows(q, kSettingRows, ios)) r.id,
    ];

    // iOS-only permission keywords do not leak onto Android.
    expect(ids('speech', ios: false), isNot(contains('permissions.access')));
    expect(ids('camera', ios: false), isNot(contains('permissions.access')));
    expect(
      ids('local network', ios: false),
      isNot(contains('permissions.access')),
    );
    expect(ids('storage', ios: false), contains('permissions.access'));

    // iOS finds speech/camera/local network under Permission access, not storage.
    expect(ids('speech', ios: true), contains('permissions.access'));
    expect(ids('camera', ios: true), contains('permissions.access'));
    expect(ids('local network', ios: true), contains('permissions.access'));
    expect(ids('storage', ios: true), isNot(contains('permissions.access')));

    // Update row uses ipa on iOS and apk/install on Android.
    expect(ids('ipa', ios: true), contains('updates.check'));
    expect(ids('ipa', ios: false), isNot(contains('updates.check')));
    expect(ids('apk', ios: false), contains('updates.check'));
    expect(ids('apk', ios: true), isNot(contains('updates.check')));
    expect(ids('install', ios: true), isNot(contains('updates.check')));
  });

  testWidgets('T1: Permissions page on iPhone shows Speech Recognition row', (
    tester,
  ) async {
    final requested = <String>[];
    final perms = ApplePermissions(
      read: () async => {
        'notifications': 'granted',
        'microphone': 'granted',
        'speechRecognition': 'notDetermined',
        'camera': 'granted',
        'localNetwork': 'granted',
      },
      request: (name) async {
        requested.add(name);
        return 'granted';
      },
      openSettings: () async => null,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(brightness: Brightness.dark),
        home: Scaffold(body: PermissionsGroup(apple: perms)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Speech Recognition'), findsOneWidget);
    expect(find.text('Not Asked'), findsOneWidget);
    await tester.tap(find.text('Speech Recognition'));
    await tester.pumpAndSettle();
    expect(requested, ['speechRecognition']);
    expect(find.text('Not Asked'), findsNothing);
  });

  testWidgets(
    'T1: Settings search on iPhone finds Permission access',
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('mai_an_t1_search_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final deps = await _makeDeps(tester, dir);

      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(brightness: Brightness.dark),
          home: SettingsScreen(deps: deps),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'speech');
      await tester.pumpAndSettle();
      expect(find.text('Permission access'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'permission');
      await tester.pumpAndSettle();
      expect(find.text('Permission access'), findsOneWidget);
    },
  );

  testWidgets(
    'T1: greyed-out Via Mac Companion explains why it cannot be picked',
    (tester) async {
      final session = SoulseekSession(
        platform: FakePlatform(),
        config: () => const SoulseekConfig(),
        engineFor: (_) => null,
        iphoneDirectEngine: SimulatedSoulseekEngine.new,
      );
      addTearDown(session.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(brightness: Brightness.dark),
          home: Scaffold(body: IPhoneSoulseekChoices(session: session)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Via Mac Companion'), findsOneWidget);
      expect(find.text('Not available in this build.'), findsOneWidget);
      expect(
        find.text(
          'Uses your paired Mac and its VPN. Your Mac must be reachable.',
        ),
        findsNothing,
      );
    },
  );

  testWidgets(
    'T1: Punch help on iPhone omits headroom and bottom level bars',
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('mai_an_t1_punch_ios_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final deps = await _makeDeps(tester, dir);

      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(brightness: Brightness.dark),
          home: Scaffold(body: AudioDspGroup(deps: deps)),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(_info('Equalizer & Punch'));
      await tester.pumpAndSettle();
      expect(find.textContaining('small bars at the bottom'), findsNothing);
      expect(find.textContaining('headroom first'), findsNothing);
      expect(
        find.textContaining('what the limiter takes back'),
        findsOneWidget,
      );
      Navigator.of(tester.element(find.text('Equalizer & Punch').first)).pop();
      await tester.pumpAndSettle();

      await tester.tap(_info('Punch'));
      await tester.pumpAndSettle();
      expect(find.textContaining('loud song is turned down'), findsNothing);
      expect(find.textContaining('Pull a band below the line'), findsOneWidget);
      Navigator.of(tester.element(find.text('Punch').first)).pop();
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Punch fine tuning'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Timing and the limiter'), findsOneWidget);
      expect(find.text('Timing, headroom and the limiter'), findsNothing);
    },
  );

  testWidgets(
    'T1: Punch help on Android keeps headroom and bottom level bars',
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('mai_an_t1_punch_and_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final deps = await _makeDeps(tester, dir);

      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(brightness: Brightness.dark),
          home: Scaffold(body: AudioDspGroup(deps: deps)),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(_info('Equalizer & Punch'));
      await tester.pumpAndSettle();
      expect(find.textContaining('small bars at the bottom'), findsOneWidget);
      expect(find.textContaining('headroom first'), findsOneWidget);
      Navigator.of(tester.element(find.text('Equalizer & Punch').first)).pop();
      await tester.pumpAndSettle();

      await tester.tap(_info('Punch'));
      await tester.pumpAndSettle();
      expect(find.textContaining('loud song is turned down'), findsOneWidget);
      Navigator.of(tester.element(find.text('Punch').first)).pop();
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Punch fine tuning'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Timing, headroom and the limiter'), findsOneWidget);
    },
  );
}
