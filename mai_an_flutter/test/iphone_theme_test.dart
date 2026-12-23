import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/app_shell.dart';
import 'package:mai_an_lab/assistant/assistant_controller.dart';
import 'package:mai_an_lab/assistant/chat_memory.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/downloads/download_queue.dart';
import 'package:mai_an_lab/downloads/downloads_page.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/library_screen.dart';
import 'package:mai_an_lab/main.dart' show MaiAnApp;
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/ui/mini_player.dart';
import 'package:mai_an_lab/player/ui/now_playing.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/settings_page.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'package:mai_an_lab/together/hub_activity.dart';
import 'package:mai_an_lab/ui/frost.dart';
import 'package:mai_an_lab/ui/sliding_segmented.dart';
import 'package:mai_an_lab/ui/source_capsule.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'fake_backend.dart';
import 'support/fake_soulseek_platform.dart';

class _NoTransfers extends Fake implements DownloadHost {}

void main() {
  testWidgets(
    'Android keeps the existing dark shell and local Search theme',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final dir = Directory.systemTemp.createTempSync('mai_an_android_theme');
      addTearDown(() => dir.deleteSync(recursive: true));
      final config = ConfigController(ConfigStore(dir.path));
      final library = LibraryController(() async => throw UnimplementedError());
      final landing = LandingController(library);
      final browse = BrowseController(library, views: LibraryView.values);
      final player = ValueNotifier<PlayerController?>(null);
      final haptics = Haptics(const HapticsConfig(enabled: false));
      addTearDown(() {
        config.dispose();
        landing.dispose();
        browse.dispose();
        library.dispose();
        player.dispose();
      });
      final deps = SettingsDeps(
        dataDir: dir.path,
        config: config,
        library: library,
        player: player,
        haptics: haptics,
      );
      await tester.pumpWidget(
        MaiAnApp(
          library: library,
          browse: browse,
          landing: landing,
          player: player,
          config: config,
          haptics: haptics,
          settings: deps,
          startTab: AppTab.search,
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(tester.element(find.byType(AppShell)).tones, SurfaceTones.dark);
      expect(
        tester.element(find.byType(SearchScreen)).tones,
        SurfaceTones.light,
      );
      final search = Theme.of(tester.element(find.byType(SearchScreen)));
      // Pixel's local light theme uses Material defaults for these controls.
      final defaults = ThemeData(colorScheme: search.colorScheme);
      expect(search.bottomSheetTheme, defaults.bottomSheetTheme);
      expect(search.dialogTheme, defaults.dialogTheme);
      expect(search.sliderTheme, defaults.sliderTheme);
      expect(search.switchTheme, defaults.switchTheme);
      openSettings(
        tester.element(find.byType(AppShell)),
        deps,
        initial: SettingsPage.appearance,
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Glass opacity'), findsOneWidget);
      expect(find.text('Theme'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  for (final (label, mode, fixed) in [
    ('Light', 'light', Brightness.light),
    ('Dark', 'dark', Brightness.dark),
    ('Follow device', 'system', null),
  ]) {
    testWidgets(
      'iPhone appearance: $label across routes, resume and restart',
      (tester) async {
        final dispatcher = tester.platformDispatcher;
        dispatcher.platformBrightnessTestValue = Brightness.light;
        addTearDown(dispatcher.clearPlatformBrightnessTestValue);
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final dir = Directory.systemTemp.createTempSync('mai_an_appearance');
        addTearDown(() => dir.deleteSync(recursive: true));
        ConfigStore store() => ConfigStore(
          dir.path,
          template: () async =>
              '[appearance]\ntheme = "dark"\naccent_color = "#37CAD0"\npill_style = "category"\n',
        );
        final library = LibraryController(
          () => LibraryRepository.open(
            '${dir.path}/library.db',
            writable: true,
            fletSeed: const [
              ("INSERT INTO artists (id, name) VALUES (1, 'Test Artist')", []),
              (
                "INSERT INTO albums (id, artist_id, title) VALUES (1, 1, 'Test Album')",
                [],
              ),
              (
                "INSERT INTO tracks (album_id, title, path, added_date, duration) VALUES (1, 'Local Song', '/m/local.mp3', 100, 200)",
                [],
              ),
            ],
          ),
        );
        late PlayerController controller;
        await tester.runAsync(() async {
          controller = PlayerController(
            backend: FakeBackend(),
            store: QueueStore(dir.path),
            prefs: Prefs(dir.path),
            libraryTracks: () async => const [],
          );
          await library.load();
          await controller.init();
          const track = Track(
            id: 2,
            path: '/m/test.mp3',
            title: 'Mini Song',
            artist: 'Demo',
            album: 'Test Album',
            duration: 100,
            format: 'mp3',
          );
          await controller.playTrack(track, context: const [track]);
          await controller.settled;
          controller.pause();
          await controller.flush();
        });
        final player = ValueNotifier<PlayerController?>(controller);
        final assistant = AssistantController(memory: ChatMemory(dir.path));
        final landing = LandingController(library);
        final browse = BrowseController(library, views: LibraryView.values);
        final haptics = Haptics(const HapticsConfig(enabled: false));
        final session = SoulseekSession(
          platform: FakePlatform(),
          config: () => const SoulseekConfig(),
          engineFor: (_) => null,
          iphoneCompanion: IPhoneCompanionRoute(
            open: () async {},
            close: () async {},
          ),
          initialIPhoneMode: IPhoneSoulseekMode.companion,
        );
        final search = SearchTabController(
          repository: () => null,
          soulseek: session,
        );
        final downloads = DownloadQueue(_NoTransfers());
        addTearDown(() {
          search.dispose();
          session.dispose();
          landing.dispose();
          browse.dispose();
          assistant.dispose();
          player.dispose();
          controller.dispose();
          library.dispose();
        });
        late ConfigController config;
        late SettingsDeps deps;
        Future<void> launch() async {
          config = (await tester.runAsync(
            () => ConfigController.load(store()),
          ))!;
          addTearDown(config.dispose);
          deps = SettingsDeps(
            dataDir: dir.path,
            config: config,
            library: library,
            player: player,
            haptics: haptics,
          );
          await tester.pumpWidget(
            MaiAnApp(
              library: library,
              browse: browse,
              landing: landing,
              player: player,
              config: config,
              haptics: haptics,
              settings: deps,
              assistant: assistant,
              searchController: search,
              downloads: downloads,
            ),
          );
          await tester.pumpAndSettle();
        }

        final nav = find.byType(SlidingSegmented<AppTab>);
        Future<void> tab(String name) async {
          await tester.tap(find.descendant(of: nav, matching: find.text(name)));
          await tester.pumpAndSettle();
        }

        void check(Finder at, Brightness expected) {
          final context = tester.element(at);
          expect(Theme.of(context).brightness, expected, reason: '$at');
          expect(context.tones.isLight, expected == Brightness.light);
          expect(context.palette.style, CategoryStyle.multi);
          expect(
            context.palette.accent,
            expected == Brightness.light
                ? Tokens.lightAccent(const Color(0xff37cad0))
                : const Color(0xff37cad0),
          );
        }

        void shell(Brightness expected) {
          check(nav, expected);
          check(find.byType(MiniPlayer), expected);
          expect(
            tester.widget<Text>(find.text('Mini Song')).style!.color,
            expected == Brightness.light
                ? SurfaceTones.light.text
                : Tokens.text,
          );
        }

        // Legacy fixed choice wins over the opposite system brightness.
        await launch();
        shell(Brightness.dark);
        openSettings(
          tester.element(nav),
          deps,
          initial: SettingsPage.appearance,
        );
        await tester.pumpAndSettle();
        expect(find.text('Dark'), findsOneWidget);
        await tester.tap(find.text('Theme'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
        for (
          var i = 0;
          i < 100 && config.value('appearance', 'theme_mode') != mode;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(config.value('appearance', 'theme_mode'), mode);
        check(find.byType(GlassCard).first, fixed ?? Brightness.light);
        // The menu stays open and follows the same preference as its route.
        await tester.tap(find.text('Theme'));
        await tester.pumpAndSettle();
        dispatcher.platformBrightnessTestValue = Brightness.dark;
        await tester.pumpAndSettle();
        check(
          find.byKey(const ValueKey('anchored-menu-glass')),
          fixed ?? Brightness.dark,
        );
        dispatcher.platformBrightnessTestValue = Brightness.light;
        await tester.pumpAndSettle();
        // Recreate the app and reload config.toml from disk.
        await tester.pumpWidget(const SizedBox.shrink());
        await launch();
        expect(config.value('appearance', 'theme_mode'), mode);
        expect(config.value('appearance', 'theme'), 'dark');
        expect(config.value('appearance', 'accent_color'), '#37CAD0');
        final first = fixed ?? Brightness.light;
        final second = fixed ?? Brightness.dark;
        check(find.byType(LibraryScreen), first);
        shell(first);
        await tester.tap(find.text('Mini Song'));
        await tester.pumpAndSettle();
        check(find.byType(NowPlaying), first);
        Navigator.pop(tester.element(find.byType(NowPlaying)));
        await tester.pumpAndSettle();
        await tab('Hub');
        check(find.byType(HubShortcut).first, first);
        expect(
          tester.widget<Text>(find.text('Messages')).style!.color,
          first == Brightness.light ? SurfaceTones.light.text : Tokens.text,
        );
        await tab('Search');
        expect(search.isSoulseek, isTrue);
        search.debugShowResults('Demo', {
          'track': [
            {
              'source': 'soulseek',
              'media_type': 'track',
              'id': 'demo',
              'slsk_file': const SoulseekFile(
                filename: 'Peer Song.flac',
                size: 1024,
              ),
              'ui_title': 'Peer Song',
              'artist': 'Demo',
              'album': 'Remote',
            },
          ],
        });
        await tester.pumpAndSettle();
        check(find.byType(SearchScreen), first);
        check(find.byType(SourceCapsule), first);
        shell(first);
        expect(find.text('Peer Song'), findsOneWidget);
        await tester.tap(
          find.descendant(
            of: find.byType(SourceCapsule),
            matching: find.text('Soulseek · Mac'),
          ),
        );
        await tester.pumpAndSettle();
        final sheet = find.byType(BottomSheet);
        check(sheet, first);
        dispatcher.platformBrightnessTestValue = Brightness.dark;
        await tester.pumpAndSettle();
        check(sheet, second);
        final title = find.descendant(
          of: sheet,
          matching: find.text('Soulseek'),
        );
        expect(
          tester.widget<Text>(title).style!.color,
          second == Brightness.light ? SurfaceTones.light.text : Tokens.text,
        );
        Navigator.pop(tester.element(sheet));
        await tester.pumpAndSettle();
        shell(second);
        check(find.byType(SearchScreen), second);
        openDownloadsPage(
          tester.element(nav),
          queue: downloads,
          onSnack: (_) {},
        );
        await tester.pumpAndSettle();
        check(find.byType(DownloadsPage), second);
        // Simulate iOS changing appearance while suspended without notifying Flutter.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        final callback = dispatcher.onPlatformBrightnessChanged;
        try {
          dispatcher.onPlatformBrightnessChanged = null;
          dispatcher.platformBrightnessTestValue = Brightness.light;
        } finally {
          dispatcher.onPlatformBrightnessChanged = callback;
        }
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        check(find.byType(DownloadsPage), first);
        Navigator.pop(tester.element(find.byType(DownloadsPage)));
        await tester.pumpAndSettle();
        await tab('Library');
        shell(first);
        await tab('Search');
        expect(find.text('Peer Song'), findsOneWidget);
        check(find.byType(SearchScreen), first);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }
}
