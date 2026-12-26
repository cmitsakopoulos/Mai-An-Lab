import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/app_shell.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/onboarding/first_run.dart';
import 'package:mai_an_lab/onboarding/onboarding.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/scan/storage_paths.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/soulseek/iphone_soulseek_preference.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'support/fake_soulseek_platform.dart';
import 'support/simulated_soulseek_engine.dart';

/// The 5.3 first run (docs/archive/PLAN_ONBOARDING.md): the marker, what finishing
/// saves, and the flow walked through on a phone-sized screen.

const _android = StoragePaths(
  StoragePlatform(
    isAndroid: true,
    realHome: '/storage/emulated/0',
    appHome: '/data/user/0/x/files',
    privateRoots: ['/data/user/0/x/files'],
  ),
);

Future<ConfigController> _config(String dir) => ConfigController.load(
  ConfigStore(
    dir,
    template: () => File('assets/config_template.toml').readAsString(),
  ),
);

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('mai_an_first_run_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('the start pages: Library, Search and Hub', () {
    expect(
      [for (final (k, l) in kOnboardingStartups) (k, l)],
      [('Library', 'Library'), ('Search', 'Search'), ('Jarvis', 'Hub')],
    );
    expect(AppTab.fromStartupPage('Jarvis'), AppTab.together);
  });

  test('a fresh install and an older first run both see it once', () async {
    expect(await needsOnboarding(tmp.path), isTrue);
    // Before 5.3 the marker said '1': those users see the new one once.
    File(onboardedMarkerPath(tmp.path)).writeAsStringSync('1');
    expect(await needsOnboarding(tmp.path), isTrue);
    final config = await _config(tmp.path);
    await finishOnboarding(
      dataDir: tmp.path,
      config: config,
      storage: _android,
      choices: const OnboardingChoices(
        accent: '#64D2FF',
        startup: 'Jarvis',
        folder: '/storage/emulated/0/Music/Mine',
      ),
    );
    expect(await needsOnboarding(tmp.path), isFalse);
    expect(
      File(onboardedMarkerPath(tmp.path)).readAsStringSync(),
      kFirstRunMark,
    );
    expect(config.value('appearance', 'accent_color'), '#64D2FF');
    expect(config.value('general', 'startup_page'), 'Jarvis');
    expect(
      config.value('downloads', 'folder'),
      '/storage/emulated/0/Music/Mine',
    );
    final prefs = Prefs(tmp.path);
    await prefs.load();
    expect(prefs['folder_path'], '/storage/emulated/0/Music/Mine');
    expect(prefs['library_path'], '/storage/emulated/0/Music/Mine');
  });

  test('finishing touches nothing it did not ask about', () async {
    expect(
      onboardingConfigUpdate(
        const OnboardingChoices(
          accent: '#30D158',
          startup: 'Search',
          folder: '/m',
        ),
        '/m',
      ),
      {
        'appearance': {'accent_color': '#30D158'},
        'general': {'startup_page': 'Search'},
        'downloads': {'folder': '/m'},
      },
    );
  });

  test('a sandboxed folder falls back to the public Music folder', () async {
    final config = await _config(tmp.path);
    final saved = await finishOnboarding(
      dataDir: tmp.path,
      config: config,
      storage: _android,
      choices: const OnboardingChoices(folder: '/data/user/0/x/files/Music'),
    );
    expect(saved, StoragePlatform.androidMusicDirs.first);
    expect(config.value('downloads', 'folder'), saved);
  });

  Future<(String, String)?> walk(
    WidgetTester tester,
    FirstRunDeps deps,
    Future<void> Function() steps,
  ) async {
    tester.view.physicalSize = const Size(360 * 3, 720 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    (String, String)? result;
    var done = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async {
                  result = await showFirstRun(context, deps);
                  done = true;
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await steps();
    // The saves are real file I/O.
    for (var i = 0; i < 100 && !done; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(done, isTrue);
    return result;
  }

  Future<void> next(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('first-run-next')));
    await tester.pumpAndSettle();
  }

  testWidgets('walked through: welcome, music, make it yours', (tester) async {
    final config = (await tester.runAsync(() => _config(tmp.path)))!;
    final result = await walk(
      tester,
      FirstRunDeps(
        dataDir: tmp.path,
        config: config,
        storage: _android,
        folder: '/storage/emulated/0/Music/Mine',
        askMusicAccess: false,
        askNotifications: false,
      ),
      () async {
        expect(find.text('Welcome to Mai-An'), findsOneWidget);
        expect(find.text('Project page'), findsOneWidget);
        expect(find.text('GitHub'), findsOneWidget);
        expect(find.bySemanticsLabel('Step 1 of 3'), findsOneWidget);

        // Back can't dismiss it.
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Welcome to Mai-An'), findsOneWidget);

        await next(tester);
        expect(find.text('Your music'), findsOneWidget);
        expect(find.text('/storage/emulated/0/Music/Mine'), findsOneWidget);
        await next(tester);
        expect(find.text('Make it yours'), findsOneWidget);
        await tester.tap(find.bySemanticsLabel('Violet'));
        await tester.tap(find.byKey(const ValueKey('first-run-start-Search')));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('first-run-skip-all')), findsNothing);
        await tester.tap(find.text('Finish'));
      },
    );
    expect(result, ('Search', '/storage/emulated/0/Music/Mine'));
    expect(find.text('Make it yours'), findsNothing);
    expect(config.value('appearance', 'accent_color'), '#BF5AF2');
    expect(config.value('general', 'startup_page'), 'Search');
    expect(
      File(onboardedMarkerPath(tmp.path)).readAsStringSync(),
      kFirstRunMark,
    );
  });

  testWidgets('large text and a small phone: every step fits', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final config = (await tester.runAsync(() => _config(tmp.path)))!;
    await walk(
      tester,
      FirstRunDeps(
        dataDir: tmp.path,
        config: config,
        storage: _android,
        folder: '/storage/emulated/0/Music/A rather long folder name',
        askMusicAccess: false,
        askNotifications: false,
      ),
      () async {
        for (var i = 0; i < 3; i++) {
          expect(tester.takeException(), isNull, reason: 'step ${i + 1}');
          await tester.ensureVisible(
            find.byKey(const ValueKey('first-run-next')),
          );
          await next(tester);
        }
      },
    );
  });

  testWidgets('Skip set-up finishes at once, with what was pre-filled', (
    tester,
  ) async {
    final config = (await tester.runAsync(() => _config(tmp.path)))!;
    final result = await walk(
      tester,
      FirstRunDeps(
        dataDir: tmp.path,
        config: config,
        storage: _android,
        folder: '/storage/emulated/0/Music',
        accent: '#123456',
        startup: 'Jarvis',
        askMusicAccess: false,
        askNotifications: false,
      ),
      () async {
        await next(tester);
        await tester.tap(find.byKey(const ValueKey('first-run-skip-all')));
      },
    );
    expect(result, ('Jarvis', '/storage/emulated/0/Music'));
    // An existing user's own colour is kept, not reset to the default.
    expect(config.value('appearance', 'accent_color'), '#123456');
    expect(await tester.runAsync(() => needsOnboarding(tmp.path)), isFalse);
  });

  testWidgets('an existing custom colour is offered beside the five', (
    tester,
  ) async {
    final config = (await tester.runAsync(() => _config(tmp.path)))!;
    await walk(
      tester,
      FirstRunDeps(
        dataDir: tmp.path,
        config: config,
        storage: _android,
        folder: '/storage/emulated/0/Music',
        accent: '#123456',
        askMusicAccess: false,
        askNotifications: false,
      ),
      () async {
        await next(tester);
        await next(tester);
        expect(find.bySemanticsLabel('Your colour'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('first-run-next')));
      },
    );
  });

  for (final choice in [
    IPhoneSoulseekMode.direct,
    IPhoneSoulseekMode.companion,
    null,
  ]) {
    testWidgets(
      'iPhone: Soulseek is optional and ${choice?.name ?? 'off'} is saved '
      'without starting',
      (tester) async {
        final config = (await tester.runAsync(() => _config(tmp.path)))!;
        final pref = IPhoneSoulseekPreference(tmp.path);
        var directStarts = 0, macOpens = 0;
        SoulseekSession model(IPhoneSoulseekMode? mode) => SoulseekSession(
          platform: FakePlatform(),
          config: () => config.config.sources.soulseek,
          engineFor: (_) => null,
          initialIPhoneMode: mode,
          saveIPhoneMode: pref.save,
          iphoneDirectEngine: () {
            directStarts++;
            return SimulatedSoulseekEngine();
          },
          iphoneCompanion: IPhoneCompanionRoute(
            open: () async {
              macOpens++;
            },
            close: () async {},
          ),
        );
        final session = model(null);
        addTearDown(session.dispose);
        await walk(
          tester,
          FirstRunDeps(
            dataDir: tmp.path,
            config: config,
            storage: _android,
            folder: '/m',
            iphoneSoulseek: session,
            askMusicAccess: false,
            askNotifications: false,
          ),
          () async {
            await next(tester);
            await next(tester);
            expect(find.text('Soulseek'), findsOneWidget);
            expect(find.text('On this iPhone'), findsOneWidget);
            expect(find.text('Via Mac Companion'), findsOneWidget);
            expect(session.iphoneMode, isNull);
            if (choice == null) {
              await tester.tap(find.byKey(const ValueKey('first-run-later')));
            } else {
              await tester.tap(
                find.text(
                  choice == IPhoneSoulseekMode.direct
                      ? 'On this iPhone'
                      : 'Via Mac Companion',
                ),
              );
              for (var i = 0; i < 50 && session.iphoneMode != choice; i++) {
                await tester.runAsync(
                  () => Future<void>.delayed(const Duration(milliseconds: 10)),
                );
                await tester.pump();
              }
              expect(session.iphoneMode, choice);
              await tester.tap(find.byKey(const ValueKey('first-run-next')));
            }
            await tester.pumpAndSettle();
            expect(find.text('Make it yours'), findsOneWidget);
            await tester.tap(find.byKey(const ValueKey('first-run-next')));
          },
        );
        final saved = await tester.runAsync(pref.read);
        final relaunched = model(saved);
        expect(relaunched.iphoneMode, choice);
        expect(relaunched.phase, SoulseekPhase.offline);
        expect(directStarts, 0);
        expect(macOpens, 0);
        relaunched.dispose();
      },
    );
  }

  test('L1: finishOnboarding keeps an iOS Files folder reference', () async {
    final iosStorage = StoragePaths(
      StoragePlatform(
        isAndroid: false,
        realHome: tmp.path,
        documentsDir: '${tmp.path}/Documents',
      ),
    );
    final config = await _config(tmp.path);
    final saved = await finishOnboarding(
      dataDir: tmp.path,
      config: config,
      storage: iosStorage,
      choices: const OnboardingChoices(folder: 'ios-files:music-folder'),
    );
    expect(saved, 'ios-files:music-folder');
    expect(config.value('downloads', 'folder'), 'ios-files:music-folder');
    final prefs = Prefs(tmp.path);
    await prefs.load();
    expect(prefs['folder_path'], 'ios-files:music-folder');
    expect(prefs['library_path'], 'ios-files:music-folder');

    // Android still rejects non-path values.
    final androidSaved = await finishOnboarding(
      dataDir: tmp.path,
      config: config,
      storage: _android,
      choices: const OnboardingChoices(folder: 'ios-files:music-folder'),
    );
    expect(androidSaved, StoragePlatform.androidMusicDirs.first);
  });

  testWidgets(
    'L1: iPhone first start opens the Files picker and saves the chosen folder',
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    (tester) async {
      const channel = MethodChannel('mai_an/files_folders');
      final calls = <(String, Object?)>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add((call.method, call.arguments));
        return switch (call.method) {
          'pick' => 'ios-files:picked-1',
          'restore' => {'ios-files:picked-1': '/private/var/SharedMusic'},
          _ => null,
        };
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      final iosStorage = StoragePaths(
        StoragePlatform(
          isAndroid: false,
          realHome: tmp.path,
          documentsDir: '${tmp.path}/Documents',
        ),
      );
      final config = (await tester.runAsync(() => _config(tmp.path)))!;
      final result = await walk(
        tester,
        FirstRunDeps(
          dataDir: tmp.path,
          config: config,
          storage: iosStorage,
          folder: '${tmp.path}/Documents/Music',
          askMusicAccess: false,
          askNotifications: false,
        ),
        () async {
          await next(tester);
          expect(find.text('Your music'), findsOneWidget);
          await tester.tap(
            find.byKey(const ValueKey('first-run-folder-change')),
          );
          await tester.pumpAndSettle();
          expect(find.text('/private/var/SharedMusic'), findsOneWidget);
          await next(tester);
          await tester.tap(find.text('Finish'));
        },
      );
      expect(calls.first, ('pick', true));
      expect(result, ('Library', 'ios-files:picked-1'));
      expect(config.value('downloads', 'folder'), 'ios-files:picked-1');
    },
  );

  test(
    'F1: resolveOnboardingFolder preserves saved ios-files references even if moved',
    () async {
      final config = await _config(tmp.path);
      await config.update({
        'downloads': {'folder': 'ios-files:saved-1'},
      });
      final prefs = Prefs(tmp.path);
      await prefs.load();
      await prefs.set('library_path', 'ios-files:saved-1');
      await prefs.flush();

      // Resolved saved folder: preserves raw reference + resolved display path.
      final resolvedStorage = StoragePaths(
        StoragePlatform(
          isAndroid: false,
          realHome: tmp.path,
          documentsDir: '${tmp.path}/Documents',
        ),
        selectedFolders: const {'ios-files:saved-1': '/private/var/SavedMusic'},
      );
      final ok = await resolveOnboardingFolder(
        tmp.path,
        resolve: (_) async => (
          '/private/var/SavedMusic',
          '/private/var/SavedMusic',
          resolvedStorage,
        ),
      );
      expect(ok.folder, 'ios-files:saved-1');
      expect(ok.folderDisplay, '/private/var/SavedMusic');
      expect(ok.folderError, isNull);
      final savedOk = await finishOnboarding(
        dataDir: tmp.path,
        config: config,
        storage: ok.storage,
        choices: OnboardingChoices(folder: ok.folder),
      );
      expect(savedOk, 'ios-files:saved-1');

      // Moved/unavailable saved folder: does not throw and keeps reference + inline error.
      final missingStorage = StoragePaths(
        StoragePlatform(
          isAndroid: false,
          realHome: tmp.path,
          documentsDir: '${tmp.path}/Documents',
        ),
      );
      final missing = await resolveOnboardingFolder(
        tmp.path,
        resolve: (_) async =>
            ('ios-files:saved-1', 'ios-files:saved-1', missingStorage),
      );
      expect(missing.folder, 'ios-files:saved-1');
      expect(missing.folderError, isNotNull);
      final savedMissing = await finishOnboarding(
        dataDir: tmp.path,
        config: config,
        storage: missing.storage,
        choices: OnboardingChoices(folder: missing.folder),
      );
      expect(savedMissing, 'ios-files:saved-1');
    },
  );

  testWidgets(
    'F5, F12, F13: default Files label, inline refusal error, and unresolvable bookmark',
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    (tester) async {
      const channel = MethodChannel('mai_an/files_folders');
      var pickMode = 'refuse';
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'pick') {
          if (pickMode == 'refuse') {
            throw PlatformException(code: 'FOLDER_ACCESS', message: 'denied');
          }
          return 'ios-files:cloud-unresolvable';
        }
        if (call.method == 'restore') return <String, String>{};
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      final iosStorage = StoragePaths(
        StoragePlatform(
          isAndroid: false,
          realHome: tmp.path,
          documentsDir: '${tmp.path}/Documents',
        ),
      );
      final defaultDir = iosStorage.defaultMusicDir();
      final config = (await tester.runAsync(() => _config(tmp.path)))!;
      final result = await walk(
        tester,
        FirstRunDeps(
          dataDir: tmp.path,
          config: config,
          storage: iosStorage,
          folder: defaultDir,
          askMusicAccess: false,
          askNotifications: false,
        ),
        () async {
          await next(tester);
          // F12: shows friendly Files path and instructions instead of raw sandbox path.
          expect(find.text('On My iPhone → Mai An → Music'), findsOneWidget);
          expect(
            find.textContaining('On My iPhone → Mai An → Music in Files'),
            findsOneWidget,
          );

          // F5: refused folder shows an inline error on the Music card.
          await tester.tap(
            find.byKey(const ValueKey('first-run-folder-change')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('first-run-folder-error')),
            findsOneWidget,
          );

          // F13: unresolvable bookmark shows inline error and does not replace folder.
          pickMode = 'cloud';
          await tester.tap(
            find.byKey(const ValueKey('first-run-folder-change')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('first-run-folder-error')),
            findsOneWidget,
          );
          expect(find.text('On My iPhone → Mai An → Music'), findsOneWidget);

          await next(tester);
          await tester.tap(find.text('Finish'));
        },
      );
      expect(result, ('Library', defaultDir));
    },
  );
}
