// U2: iPhone checks GitHub's latest release for a newer iPhone IPA using
// Android's schedule and pref key, announces it once, and opens the existing
// GitHub releases page. Uses a loopback 127.0.0.1 server only.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/releases.dart';
import 'package:mai_an_lab/app_shell.dart';
import 'package:mai_an_lab/core/app_config.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/core/notification_router.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/settings_page.dart';
import 'package:mai_an_lab/settings/updates_page.dart';
import 'package:mai_an_lab/sync/iphone_update.dart';
import 'package:mai_an_lab/sync/update_check.dart';
import 'package:mai_an_lab/ui/tokens.dart';

void main() {
  late HttpServer gh;
  late String base;
  late Map<String, Object?> prefs;
  late DateTime now;
  var checkUpdates = true;
  var checks = 0;
  late Map<String, Object?> Function() releasePayload;

  Map<String, Object?> releaseJson(
    String tag, {
    int? iosBuild,
    bool includeApk = true,
  }) {
    final v = tag.substring(1);
    return {
      'tag_name': tag,
      'name': 'Mai An $v',
      'body': '## Changes\n\n- **Cleaner** iPhone alerts',
      'html_url': 'https://github.com/o/r/releases/tag/$tag',
      'published_at': '2026-12-24T12:00:00Z',
      'assets': [
        if (includeApk)
          {
            'name': phoneApkName(v),
            'size': 1024,
            'browser_download_url': '$base/dl/app.apk',
          },
        if (iosBuild != null)
          {
            'name': 'Mai-An-$v-$iosBuild-ios-arm64-unsigned.ipa',
            'size': 2048,
            'browser_download_url': '$base/dl/app.ipa',
          },
      ],
    };
  }

  setUp(() async {
    HttpOverrides.global = null;
    prefs = {};
    now = DateTime.utc(2026, 12, 24, 12);
    checkUpdates = true;
    checks = 0;
    releasePayload = () => releaseJson('v5.3.1', iosBuild: 85);
    gh = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${gh.port}';
    gh.listen((req) async {
      final res = req.response;
      if (req.uri.path == '/repos/o/r/releases/latest') {
        checks++;
        res.write(jsonEncode(releasePayload()));
      } else {
        res.statusCode = 404;
      }
      await res.close();
    });
  });

  tearDown(() async {
    await gh.close(force: true);
  });

  IPhoneUpdateChecker makeChecker({
    String version = '5.3.0',
    int build = 78,
    List<IPhoneUpdateChecker>? prompted,
  }) {
    final checker = IPhoneUpdateChecker(
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
      enabled: () => checkUpdates,
      github: GithubReleases(
        repo: 'o/r',
        api: Uri.parse('$base/'),
        allowHost: (u) => u.host == '127.0.0.1',
      ),
      currentVersion: version,
      currentBuild: build,
      clock: () => now,
    );
    if (prompted != null) checker.onAvailable = prompted.add;
    return checker;
  }

  test(
    'U2: newer iPhone release is announced once and respects timing',
    () async {
      final prompted = <IPhoneUpdateChecker>[];
      final checker = makeChecker(prompted: prompted);
      addTearDown(checker.dispose);

      expect(checker.due, isTrue);
      await checker.checkIfDue();
      expect(checks, 1);
      expect(checker.state, IPhoneUpdateState.available);
      expect(checker.offerVersion, '5.3.1');
      expect(checker.offerBuild, 85);
      expect(checker.notes, 'Changes\n\n• Cleaner iPhone alerts');
      expect(prompted, [checker]);
      expect(prefs[UpdateChecker.lastCheckPref], now.toIso8601String());

      // Not due again before Android's 23-hour interval.
      now = now.add(const Duration(hours: 22));
      await checker.checkIfDue();
      expect(checks, 1);

      // Due after 23 hours, but the same release does not prompt twice.
      now = now.add(const Duration(hours: 2));
      await checker.checkIfDue();
      expect(checks, 2);
      expect(prompted, hasLength(1));

      // Respects general.check_updates = false.
      checkUpdates = false;
      now = now.add(const Duration(hours: 24));
      await checker.checkIfDue();
      expect(checks, 2);

      // "Not now" defers to the Settings reminder card until dismissed.
      await checker.decline();
      expect(checker.deferred, isTrue);
      await checker.dismissReminder();
      expect(checker.deferred, isFalse);
    },
  );

  test(
    'U2: ignores releases without an iPhone IPA and detects higher build numbers',
    () async {
      final prompted = <IPhoneUpdateChecker>[];
      final checker = makeChecker(prompted: prompted);
      addTearDown(checker.dispose);

      // Android-only release with no iPhone IPA does not falsely notify.
      releasePayload = () => releaseJson('v5.4.0', iosBuild: null);
      await checker.check();
      expect(checker.state, IPhoneUpdateState.none);
      expect(prompted, isEmpty);

      // Same version and same build is up to date.
      releasePayload = () => releaseJson('v5.3.0', iosBuild: 78);
      await checker.check();
      expect(checker.state, IPhoneUpdateState.upToDate);
      expect(prompted, isEmpty);

      // Same version with a higher iPhone build number is available.
      releasePayload = () => releaseJson('v5.3.0', iosBuild: 82);
      await checker.check();
      expect(checker.state, IPhoneUpdateState.available);
      expect(checker.isRebuild, isTrue);
      expect(checker.offerLabel, '5.3.0 (82)');
      expect(iphoneUpdateTitle(checker), 'New iPhone build of Mai An 5.3.0');
      expect(prompted, [checker]);
    },
  );

  testWidgets(
    'U2: Updates page, dialog and Settings reminder open the releases page',
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('mai_an_u2_ui_');
      addTearDown(() => dir.deleteSync(recursive: true));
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
      final checker = makeChecker();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        checker.dispose();
        lib.dispose();
        player.dispose();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
      });

      var opened = 0;
      await tester.runAsync(() {
        HttpOverrides.global = null;
        return checker.check();
      });
      expect(checker.available, isTrue);

      // Updates page shows the newer version and opens the releases page.
      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(brightness: Brightness.dark),
          home: Scaffold(
            body: IPhoneUpdatesGroup(
              checker: checker,
              config: config,
              openReleases: () async => opened++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Mai An 5.3.1 is out'), findsOneWidget);
      expect(find.text('Check now'), findsOneWidget);
      expect(find.text('Check daily'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('iphone-open-releases')));
      await tester.pumpAndSettle();
      expect(opened, 1);

      // Dialog opens releases or defers via Not now.
      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(brightness: Brightness.dark),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => IPhoneUpdateDialog(
                    checker: checker,
                    openReleases: () async => opened++,
                  ),
                ),
                child: const Text('Show dialog'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Show dialog'));
      await tester.pumpAndSettle();
      expect(find.text('Mai An 5.3.1 is out'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('iphone-update-open')));
      await tester.pumpAndSettle();
      expect(opened, 2);

      // Opening again and tapping Not now defers to the Settings reminder card.
      await tester.tap(find.text('Show dialog'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(checker.deferred, isTrue);

      final deps = SettingsDeps(
        dataDir: dir.path,
        config: config,
        library: lib,
        player: player,
        haptics: haptics,
        iphoneUpdates: checker,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(brightness: Brightness.dark),
          home: SettingsScreen(deps: deps),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('iphone-update-reminder')),
        findsOneWidget,
      );

      await tester.enterText(find.byType(TextField), 'check for updates');
      await tester.pumpAndSettle();
      expect(find.text('Check for updates'), findsOneWidget);
    },
  );

  test(
    'F4/F10: persisted offer survives restart without re-prompting, and clears after upgrade',
    () async {
      final prompted1 = <IPhoneUpdateChecker>[];
      final checker1 = makeChecker(prompted: prompted1);
      addTearDown(checker1.dispose);

      await checker1.check();
      expect(checker1.available, isTrue);
      expect(prompted1, hasLength(1));

      // User taps "Not now" -> reminder card should survive restart.
      await checker1.decline();
      expect(checker1.deferred, isTrue);

      // Simulate cold restart with the same prefs (no network call yet).
      final prompted2 = <IPhoneUpdateChecker>[];
      final checker2 = makeChecker(prompted: prompted2);
      addTearDown(checker2.dispose);
      expect(checker2.available, isTrue);
      expect(checker2.offerVersion, '5.3.1');
      expect(checker2.offerBuild, 85);
      expect(checker2.notes, 'Changes\n\n• Cleaner iPhone alerts');
      expect(checker2.deferred, isTrue);
      // Hydrating from cache never re-fires the prompt.
      expect(prompted2, isEmpty);

      // Even after 23 h on a restarted instance where the user dismissed without
      // tapping "Not now" (only prompted pref set), the same release does not
      // pop the dialog again.
      prefs.remove('iphone_update_declined');
      now = now.add(const Duration(hours: 24));
      await checker2.checkIfDue();
      expect(prompted2, isEmpty);

      // Manual check(prompt: false) on a brand-new release updates state
      // without firing onAvailable.
      releasePayload = () => releaseJson('v5.3.2', iosBuild: 90);
      await checker2.check(prompt: false);
      expect(checker2.offerVersion, '5.3.2');
      expect(prompted2, isEmpty);

      // Once the phone upgrades to 5.3.2 (90), the cached offer is ignored.
      final upgraded = makeChecker(version: '5.3.2', build: 90);
      addTearDown(upgraded.dispose);
      expect(upgraded.available, isFalse);
      expect(upgraded.state, IPhoneUpdateState.none);
    },
  );

  testWidgets(
    'F6: IPhoneUpdateDialog scrolls without overflow in landscape at large text scale',
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final longNotes = List.generate(
        20,
        (i) => '- Fix item $i with a detailed description for testing scroll',
      ).join('\n');
      releasePayload = () => {
        ...releaseJson('v5.3.1', iosBuild: 85),
        'body': longNotes,
      };
      final checker = makeChecker();
      addTearDown(checker.dispose);
      await tester.runAsync(() {
        HttpOverrides.global = null;
        return checker.check(prompt: false);
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(brightness: Brightness.dark),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2.2)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => IPhoneUpdateDialog(
                    checker: checker,
                    openReleases: () async {},
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.byType(IPhoneUpdateDialog), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'F11: Updates page shows clear status when no iPhone IPA or on newer private build',
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    (tester) async {
      final prompted = <IPhoneUpdateChecker>[];
      final checker = makeChecker(
        version: '5.3.0',
        build: 99,
        prompted: prompted,
      );
      addTearDown(checker.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(brightness: Brightness.dark),
          home: Scaffold(
            body: IPhoneUpdatesGroup(
              checker: checker,
              openReleases: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Release with no iPhone IPA reports clearly.
      releasePayload = () => releaseJson('v5.4.0', iosBuild: null);
      await tester.runAsync(() {
        HttpOverrides.global = null;
        return checker.check(prompt: false);
      });
      await tester.pumpAndSettle();
      expect(find.text('No iPhone build in 5.4.0'), findsOneWidget);

      // Running a newer private build than the latest public release.
      releasePayload = () => releaseJson('v5.3.0', iosBuild: 78);
      await tester.runAsync(() {
        HttpOverrides.global = null;
        return checker.check(prompt: false);
      });
      await tester.pumpAndSettle();
      expect(find.text('The latest release is 5.3.0'), findsOneWidget);

      // Tapping Check now when an update is available does not pop a dialog.
      releasePayload = () => releaseJson('v5.3.1', iosBuild: 105);
      await tester.runAsync(() async {
        HttpOverrides.global = null;
        await tester.tap(find.byKey(const ValueKey('updates-check-now')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(find.text('Mai An 5.3.1 is out'), findsOneWidget);
      expect(prompted, isEmpty);
    },
  );

  testWidgets(
    'F19: AppShell unregisters update route on dispose when sync is null',
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('mai_an_u2_dispose_');
      addTearDown(() => dir.deleteSync(recursive: true));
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
      final browse = BrowseController(
        lib,
        views: LibraryView.fromConfig(const LibraryTabs().visible),
      );
      final landing = LandingController(lib);
      final player = ValueNotifier<PlayerController?>(null);
      final haptics = Haptics(const HapticsConfig(enabled: false));
      final checker = makeChecker();
      final router = NotificationRouter();
      addTearDown(() async {
        checker.dispose();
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
            router: router,
            settings: SettingsDeps(
              dataDir: dir.path,
              config: config,
              library: lib,
              player: player,
              haptics: haptics,
              iphoneUpdates: checker,
            ),
          ),
        ),
      );
      await tester.pump();

      // Dispose the shell: the 'update' handler must be unregistered so a
      // subsequent route is held for the next shell rather than calling a
      // disposed State.
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      router.route('update');
      var rehandled = false;
      router.register('update', (_) => rehandled = true);
      expect(rehandled, isTrue);
    },
  );
}
