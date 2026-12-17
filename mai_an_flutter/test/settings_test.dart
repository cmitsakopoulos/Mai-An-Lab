// Settings: the hub and its search, each group's writes into config.toml
// (the same params settings.py passes to update_config_params, whose output
// config_file_test pins), the changes reaching the running app, and the
// Database Management actions on a real database.
import 'dart:io';

import 'notice_log.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/app_version.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/track_query.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart' show Prefs;
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/settings_kit.dart';
import 'package:mai_an_lab/settings/settings_page.dart';
import 'package:mai_an_lab/soulseek/iphone_sharing.dart';
import 'package:mai_an_lab/soulseek/iphone_sharing_page.dart';
import 'package:mai_an_lab/soulseek/iphone_soulseek_preference.dart';
import 'package:mai_an_lab/soulseek/iphone_soulseek_transfer.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_shares.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import 'support/fake_soulseek_platform.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:toml/toml.dart';

void main() {
  late NoticeLog notices;
  setUp(() => notices = NoticeLog.start());

  late Directory dir;
  late String dbPath;
  final template = File('assets/config_template.toml').readAsStringSync();

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('mai_an_settings');
    dbPath = '${dir.path}/library.db';
    final repo = await LibraryRepository.open(
      dbPath,
      writable: true,
      fletSeed: [
        (
          "INSERT INTO artists (id, name, album_count, track_count) "
              "VALUES (1, 'A', 1, 2)",
          const [],
        ),
        (
          "INSERT INTO albums (id, artist_id, title, track_count) "
              "VALUES (1, 1, 'Al', 2)",
          const [],
        ),
        (
          "INSERT INTO tracks (id, album_id, title, path, added_date) VALUES "
              "(1, 1, 'One', '/m/1.flac', 1), (2, 1, 'Two', '/m/2.flac', 2)",
          const [],
        ),
        (
          "INSERT INTO play_counts (track_path, count, timbre, "
              "features_version, pca_coords) VALUES "
              "('/m/1.flac', 1, x'00', 5, x'00')",
          const [],
        ),
        ("INSERT INTO playlists (id, name) VALUES (1, 'P')", const []),
        (
          'INSERT INTO playlist_tracks (playlist_id, track_path, order_index) '
              "VALUES (1, '/m/1.flac', 0)",
          const [],
        ),
        (
          'INSERT INTO playback_history (track_path, played_at, event) '
              "VALUES ('/m/1.flac', 1, 'completed')",
          const [],
        ),
      ],
    );
    await repo.close();
  });

  tearDown(() => dir.deleteSync(recursive: true));

  int count(String table) {
    final db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
    try {
      return db.select('SELECT COUNT(*) AS n FROM $table').first['n'] as int;
    } finally {
      db.close();
    }
  }

  Map<String, Object?> fileToml() => TomlDocument.parse(
    File(ConfigStore(dir.path).path).readAsStringSync(),
  ).toMap();

  group('maintenance (main.py)', () {
    Future<void> run(Future<void> Function(LibraryRepository) job) async {
      final repo = await LibraryRepository.open(dbPath, writable: true);
      await job(repo);
      await repo.close();
    }

    test(
      'clear_library_index keeps the songs, play counts and history',
      () async {
        await run((r) => r.clearLibraryIndex());
        // This phone's files and the playlists go ...
        for (final t in ['tracks', 'files', 'playlists', 'playlist_entries']) {
          expect(count(t), 0, reason: t);
        }
        // ... the songs (with their albums and artists) and their plays stay:
        // the rest of the library lives on in them, and a rescan reattaches
        // the files.
        expect(count('songs'), 2);
        expect(count('albums'), 1);
        expect(count('artists'), 1);
        expect(count('plays'), 1);
      },
    );

    test('clear_dsp_features keeps the index', () async {
      await run((r) => r.clearDspFeatures());
      expect(count('tracks'), 2);
      final db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
      final row = db.select('SELECT * FROM play_counts').single;
      db.close();
      expect(row['timbre'], isNull);
      expect(row['features_version'], 0);
      expect(row['pca_coords'], isNull);
      expect(row['count'], 1);
    });

    test('wipe_database empties everything it lists', () async {
      await run((r) => r.wipeDatabase());
      for (final t in [
        'tracks',
        'albums',
        'artists',
        'playlists',
        'playlist_tracks',
        'play_counts',
        'playback_history',
      ]) {
        expect(count(t), 0, reason: t);
      }
    });
  });

  group('the Settings screens', () {
    late ConfigController config;
    late LibraryController library;

    Future<void> pumpSettings(
      WidgetTester tester, {
      SettingsPage? initial,
      SoulseekSession? iphoneSoulseek,
      IPhoneSharing? sharing,
      bool directAvailable = false,
      double height = 844,
    }) async {
      tester.view.physicalSize = Size(390 * 3, height * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        config = await ConfigController.load(
          ConfigStore(dir.path, template: () async => template),
        );
        library = LibraryController(
          () => LibraryRepository.open(dbPath, writable: true),
        );
        await library.load();
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(),
          home: SettingsScreen(
            initial: initial,
            deps: SettingsDeps(
              dataDir: dir.path,
              iphoneSoulseek: iphoneSoulseek,
              iphoneSharing: sharing,
              soulseekShares: directAvailable ? sharing?.shares : null,
              config: config,
              library: library,
              player: ValueNotifier<PlayerController?>(null),
              haptics: Haptics(const HapticsConfig(enabled: false)),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    /// Real time for file and database IO, until [done] holds (or ~3 s).
    Future<void> settle(WidgetTester tester, [bool Function()? done]) async {
      var after = 0;
      for (var i = 0; i < 300; i++) {
        // A few more rounds once it holds: what the UI does next.
        if (done != null && done() && ++after > 5) break;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 50));
        if (done == null && i >= 25) break;
      }
    }

    for (final direct in [false, true]) {
      testWidgets(
        'iPhone Sharing search requires Direct ($direct) and preserves Off',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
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
          )..pickFolder = (_) async => fail('Unexpected folder picker');
          await tester.runAsync(() async {
            File('${dir.path}/iphone-soulseek-share').writeAsStringSync('');
            await folder.load();
            await sharing.load();
          });
          sharing.attach(phone);
          await pumpSettings(
            tester,
            iphoneSoulseek: phone,
            sharing: sharing,
            directAvailable: direct,
            height: 1200,
          );
          for (final query in ['Sharing', 'Soulseek']) {
            await tester.enterText(find.byType(TextField), query);
            await tester.pumpAndSettle();
            final result = find.widgetWithText(SettingsTile, 'Sharing');
            expect(result, direct ? findsOneWidget : findsNothing);
            if (!direct) continue;
            expect(
              find.descendant(of: result, matching: find.text('Soulseek')),
              findsOneWidget,
            );
            await tester.tap(result);
            await tester.pumpAndSettle();
            expect(find.byType(IPhoneSharingPage), findsOneWidget);
            expect(sharing.source, IPhoneShareSource.off);
            expect(sharing.libraryStore.enabled, isFalse);
            expect(phone.isConnected, isFalse);
            await tester.tap(find.byTooltip('Back'));
            await tester.pumpAndSettle();
          }
          debugDefaultTargetPlatformOverride = null;
        },
      );
    }

    testWidgets('Soulseek settings restore confirmations after a relaunch', (
      tester,
    ) async {
      // Existing mode and a prior opt-out on this device.
      final pref = IPhoneSoulseekPreference(dir.path);
      await tester.runAsync(() => pref.save(IPhoneSoulseekMode.direct));
      expect(pref.askBeforeDownloading, isTrue);
      pref.saveAskBeforeDownloading(false);
      final restored = IPhoneSoulseekPreference(dir.path);
      final phone = SoulseekSession(
        platform: FakePlatform(),
        config: () => const SoulseekConfig(),
        engineFor: (_) => null,
        iphoneCompanion: IPhoneCompanionRoute(
          open: () async {},
          close: () async {},
        ),
        initialAskBeforeDownloading: restored.askBeforeDownloading,
        saveAskBeforeDownloading: restored.saveAskBeforeDownloading,
      );
      addTearDown(phone.dispose);
      await pumpSettings(tester, iphoneSoulseek: phone);
      await tester.enterText(find.byType(TextField), 'soulseek confirmation');
      await tester.pump();
      final label = find.text('Ask before downloading');
      await tester.tap(label);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        label,
        350,
        scrollable: find.byType(Scrollable).first,
      );
      final tile = find.widgetWithText(SettingsTile, 'Ask before downloading');
      final toggle = find.descendant(
        of: tile,
        matching: find.byType(AppSwitch),
      );
      expect(tester.widget<AppSwitch>(toggle).value, isFalse);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<AppSwitch>(toggle).value, isTrue);
      final nextLaunch = IPhoneSoulseekPreference(dir.path);
      expect(nextLaunch.askBeforeDownloading, isTrue);
      expect(await tester.runAsync(nextLaunch.read), IPhoneSoulseekMode.direct);
      expect(phone.transfers, isEmpty);
      final confirmation = confirmSoulseekDownload(
        tester.element(tile),
        phone,
        [const SoulseekFile(filename: 'example.flac', size: 1000)],
        'peer',
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CheckboxListTile>(
              find.widgetWithText(CheckboxListTile, 'Don’t ask again'),
            )
            .value,
        isFalse,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await confirmation, isFalse);
    });

    testWidgets('the hub, its search, a group and back', (tester) async {
      await pumpSettings(tester, height: 1400);
      // A missing config.toml starts as the template.
      expect(File(config.store.path).readAsStringSync(), template);
      for (final t in [
        'Storage & Paths',
        'Authentication',
        'Appearance',
        'Audio & DSP',
        'Haptic Feedback',
        'Permissions',
        'Database Management',
        'Advanced',
        'About',
      ]) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      await tester.enterText(find.byType(TextField), 'wipe');
      await tester.pump();
      expect(find.text('SEARCH RESULTS (2)'), findsOneWidget);
      expect(
        find.text('[LIBRARY] Wipe database, compute DSP & PCA'),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField), 'xyzzy');
      await tester.pump();
      expect(find.text("No settings found matching 'xyzzy'"), findsOneWidget);
      await tester.tap(find.text('CLEAR SEARCH'));
      await tester.pump();
      await tester.tap(find.text('About'));
      await tester.pumpAndSettle();
      expect(find.text('Version $kAppVersion'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
    });

    testWidgets(
      'Appearance saves immediately, plus library_sort & glass_opacity',
      (tester) async {
        await pumpSettings(tester, initial: SettingsPage.appearance);
        expect(find.text('SAVE APPEARANCE SETTINGS'), findsNothing);
        expect(find.text('Glass Opacity'), findsOneWidget);

        // Tap Green accent swatch (at top in Glass & Color card).
        await tester.tap(find.byTooltip('Green'));
        await tester.pumpAndSettle();

        // Open Default Library Sort frosted picker and pick Artist (A–Z).
        await tester.dragUntilVisible(
          find.text('Date Added'),
          find.byType(ListView).first,
          const Offset(0, -100),
        );
        await tester.tap(find.text('Date Added'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Artist (A–Z)').last);
        await tester.pumpAndSettle();

        // Toggle Albums chip in Library Views card.
        await tester.dragUntilVisible(
          find.text('Albums'),
          find.byType(ListView).first,
          const Offset(0, -100),
        );
        await tester.tap(find.text('Albums'));
        await settle(
          tester,
          () =>
              library.sort == LibrarySort.artist &&
              config.config.libraryTabs.visible.contains('albums') &&
              config.config.accent == const Color(0xFF30D158),
        );

        final t = fileToml();
        final app = t['appearance']! as Map;
        expect(app['show_albums'], true);
        expect(app['accent_color'], '#30D158');
        expect(app['show_jarvis'], true);
        expect(app['glass_opacity'], closeTo(Tokens.defaultGlassOpacity, 0.01));
        expect((t['landing']! as Map)['show_search_history'], true);
        expect(t['general'], {
          'startup_page': 'Library',
          'default_sort': 'artist',
          'library_sort': 'artist',
        });
        expect(config.config.libraryTabs.visible, contains('albums'));
        expect(config.config.accent, const Color(0xFF30D158));
        expect(library.sort, LibrarySort.artist);
      },
    );

    testWidgets('Haptics writes every change at once', (tester) async {
      await pumpSettings(tester, initial: SettingsPage.haptics);
      await tester.tap(find.text('Enable Haptic Feedback'));
      await settle(tester);
      expect((fileToml()['haptics']! as Map)['haptic_feedback_enabled'], false);
      await tester.tap(find.text('Thud').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('None').last);
      await settle(tester);
      final h = fileToml()['haptics']! as Map;
      expect(h['long_press_pattern'], 'none');
      expect(h.containsKey('eq_drag_pattern'), isFalse);
      expect(config.config.haptics.patternFor('long_press'), isNull);
    });

    testWidgets('Audio & DSP: EQ switch, custom preset save and delete', (
      tester,
    ) async {
      await pumpSettings(tester, initial: SettingsPage.audio, height: 2600);
      await tester.tap(find.text('Enable 10-Band Equalizer'));
      await settle(
        tester,
        () => (fileToml()['dsp']! as Map)['equalizer_enabled'] == true,
      );
      expect((fileToml()['dsp']! as Map)['equalizer_enabled'], true);

      await tester.tap(find.text('Custom Presets'));
      await settle(
        tester,
        () => (fileToml()['dsp']! as Map)['active_preset'] == 'Custom',
      );
      expect((fileToml()['dsp']! as Map)['active_preset'], 'Custom');

      // A gain typed into the 62 Hz field: one decimal, into Custom.
      await tester.enterText(find.text('+0.0 dB').at(1), '2.26 dB');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester, () => fileToml().toString().contains('2.3'));
      expect(((fileToml()['dsp']! as Map)['custom_presets'] as Map)['Custom'], [
        0.0,
        2.3,
        ...List.filled(8, 0.0),
      ]);
      await tester.enterText(
        find.widgetWithText(TextField, 'Save Custom Preset'),
        'Rock',
      );
      await tester.tap(find.text('Save Preset'));
      await settle(tester);
      expect(notices, noticed('Cannot overwrite default presets.'));

      await tester.enterText(
        find.widgetWithText(TextField, 'Save Custom Preset'),
        'Night',
      );
      await tester.tap(find.text('Save Preset'));
      // The file, then the screen re-read from it (the Delete button shows
      // for a custom preset): under a loaded test run the second can lag.
      await settle(
        tester,
        () =>
            (fileToml()['dsp']! as Map)['active_preset'] == 'Night' &&
            find.byTooltip('Delete Preset').evaluate().isNotEmpty,
      );
      var dsp = fileToml()['dsp']! as Map;
      expect(dsp['active_preset'], 'Night');
      expect((dsp['custom_presets'] as Map)['Night'], [
        0.0,
        2.3,
        ...List.filled(8, 0.0),
      ]);
      expect(
        File(config.store.path).readAsStringSync(),
        contains(
          'custom_presets = {Custom = [0.0, 2.3, 0.0, 0.0, 0.0, 0.0, 0.0, '
          '0.0, 0.0, 0.0],Night = [0.0, 2.3, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, '
          '0.0, 0.0]}',
        ),
      );
      await tester.tap(find.byTooltip('Delete Preset'));
      await tester.pumpAndSettle();
      expect(find.text("Delete 'Night'?"), findsOneWidget);
      await tester.tap(find.text('Delete'));
      await settle(
        tester,
        () => (fileToml()['dsp']! as Map)['active_preset'] == 'Flat',
      );
      dsp = fileToml()['dsp']! as Map;
      expect(dsp['active_preset'], 'Flat');
      expect((dsp['custom_presets'] as Map).keys, ['Custom']);
    });

    testWidgets('Audio & DSP: Punch writes its own [punch] table', (
      tester,
    ) async {
      await pumpSettings(tester, initial: SettingsPage.audio, height: 4200);
      await tester.tap(find.text('Enable Punch'));
      await settle(
        tester,
        () => (fileToml()['punch'] as Map?)?['enabled'] == true,
      );
      var punch = fileToml()['punch']! as Map;
      expect(punch['enabled'], true);
      expect(punch['preset'], 'Punchy');
      expect(punch['amounts'], [0.6, 0.3, 0.1, 0.0]);
      // The tuning sections open with it.
      expect(find.text('PUNCH · BAND AMOUNTS'), findsOneWidget);
      expect(find.text('< 120 Hz'), findsWidgets);

      await tester.tap(find.text('Reset to Punchy'));
      await settle(tester);
      punch = fileToml()['punch']! as Map;
      expect(punch['memory_ms'], 400.0);
      expect(fileToml()['dsp'], isNot(contains('punch')));
    });

    for (final (name, table) in [
      ('crossovers too close', 'crossovers_hz = [500.0, 510.0, 520.0]'),
      ('no crossovers', 'crossovers_hz = []\namounts = []'),
      (
        'non-finite and out of range',
        'memory_ms = nan\nmax_boost_db = -5.0\nattack_ms = inf\n'
            'amounts = [9.0, -9.0, nan, 0.0]\nfloor_db = 100.0',
      ),
      ('wrong types', 'crossovers_hz = "x"\namounts = [true]\npreset = 3'),
      (
        'nine crossovers',
        'crossovers_hz = [40, 80, 160, 320, 640, 1280, 2560, 5120, 10240]',
      ),
    ]) {
      testWidgets('Audio & DSP: a hand-edited [punch] ($name) still opens', (
        tester,
      ) async {
        File(ConfigStore(dir.path).path)
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('$template\n[punch]\nenabled = true\n$table\n');
        await pumpSettings(tester, initial: SettingsPage.audio, height: 4200);
        await settle(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('PUNCH · BAND AMOUNTS'), findsOneWidget);
      });
    }

    testWidgets('Audio & DSP: Rebuild All asks before recomputing', (
      tester,
    ) async {
      await pumpSettings(tester, initial: SettingsPage.audio, height: 1200);
      await settle(
        tester,
        () => find.text('Rebuild All').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Rebuild All'));
      await tester.pumpAndSettle();
      expect(find.text('Rebuild Acoustic Index?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Rebuild Acoustic Index?'), findsNothing);
      expect(library.analysis.running, isFalse);
      // Canceling leaves existing DSP features intact.
      final db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
      final row = db.select('SELECT timbre FROM play_counts').single;
      db.close();
      expect(row['timbre'], isNotNull);
    });

    testWidgets('a row result opens its page and scrolls to the row', (
      tester,
    ) async {
      await pumpSettings(tester);
      await tester.enterText(find.byType(TextField), 'flac');
      await tester.pump();
      expect(find.text('SETTINGS (1)'), findsOneWidget);
      await tester.tap(find.text('Default Download Quality'));
      await tester.pumpAndSettle();
      expect(find.text('Storage'), findsOneWidget);
      final anchor = find.byWidgetPredicate(
        (w) => w is SettingsAnchor && w.id == 'storage.quality',
      );
      expect(anchor, findsOneWidget);
      // On screen: the page scrolled to it.
      final screen =
          Offset.zero &
          (tester.view.physicalSize / tester.view.devicePixelRatio);
      expect(screen.overlaps(tester.getRect(anchor)), isTrue);
    });

    testWidgets('Database Management clears the index after asking', (
      tester,
    ) async {
      await pumpSettings(tester, initial: SettingsPage.database);
      await tester.tap(find.text('Library Index'));
      await tester.pumpAndSettle();
      expect(find.text('Clear Library Index?'), findsOneWidget);
      await tester.tap(find.text('Clear Index'));
      await settle(
        tester,
        () => find
            .text('Library index cleared successfully.')
            .evaluate()
            .isNotEmpty,
      );
      expect(notices, noticed('Library index cleared successfully.'));
      expect(library.total, 0);
      expect(count('plays'), 1); // the history stays with the songs
    });

    testWidgets('Advanced shows the file and saves it as typed', (
      tester,
    ) async {
      await pumpSettings(tester, initial: SettingsPage.advanced);
      await settle(
        tester,
        () => find.textContaining('[downloads]').evaluate().isNotEmpty,
      );
      expect(find.textContaining('[downloads]'), findsOneWidget);
      await tester.enterText(
        find.byType(TextField),
        '[general]\nstartup_page = "Search"\n',
      );
      await tester.dragUntilVisible(
        find.text('Save Configuration'),
        find.byType(ListView).first,
        const Offset(0, -200),
      );
      await tester.ensureVisible(find.text('Save Configuration'));
      await tester.pump();
      await tester.tap(find.text('Save Configuration'));
      await settle(tester, () => config.config.startupPage == 'Search');
      expect(
        File(config.store.path).readAsStringSync(),
        '[general]\nstartup_page = "Search"\n',
      );
      expect(config.config.startupPage, 'Search');
    });

    testWidgets(
      'Authentication saves Qobuz and Deezer credentials independently',
      (tester) async {
        // Tall enough that the Qobuz rows stay built while the test
        // scrolls to Deezer (Soulseek sits below it).
        await pumpSettings(tester, initial: SettingsPage.account, height: 2400);
        expect(find.text('QOBUZ ACCOUNT'), findsOneWidget);
        SettingsTile row(String t) =>
            tester.widget<SettingsTile>(find.widgetWithText(SettingsTile, t));
        // Nothing typed: both Save rows are off.
        expect(row('Save Qobuz').onTap, isNull);
        expect(row('Save Deezer').onTap, isNull);

        // Save Deezer ARL alone (without needing Qobuz credentials)
        await tester.enterText(
          find.byKey(const ValueKey('deezer_arl')),
          'arl_secret_cookie_123',
        );
        await tester.pump();
        expect(row('Save Deezer').onTap, isNotNull);
        expect(row('Save Qobuz').onTap, isNull);
        await tester.ensureVisible(find.text('Save Deezer'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save Deezer'));
        await settle(
          tester,
          () => config.config.sources.deezer.arl == 'arl_secret_cookie_123',
        );
        expect((fileToml()['deezer']! as Map)['arl'], 'arl_secret_cookie_123');
        expect(notices, noticed('Deezer credentials updated.'));
        expect(row('Save Deezer').onTap, isNull);

        ScaffoldMessenger.of(
          tester.element(find.byType(SettingsScreen)),
        ).clearSnackBars();
        await tester.pumpAndSettle();

        // The token switch applies at once.
        await tester.ensureVisible(
          find.text('Use Session Token Authentication'),
        );
        await tester.pumpAndSettle();
        bool? useToken() =>
            (fileToml()['qobuz'] as Map?)?['use_auth_token'] as bool?;
        final before = useToken() ?? true;
        await tester.tap(find.text('Use Session Token Authentication'));
        await settle(tester, () => useToken() == !before);
        expect(useToken(), !before);
        await tester.tap(find.text('Use Session Token Authentication'));
        await settle(tester, () => useToken() == before);

        // Qobuz credentials, saved on their own.
        await tester.enterText(
          find.byKey(const ValueKey('qobuz_uid')),
          '987654',
        );
        await tester.enterText(
          find.byKey(const ValueKey('qobuz_token')),
          'tok_abc',
        );
        await tester.pump();
        await tester.ensureVisible(find.text('Save Qobuz'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save Qobuz'));
        await settle(
          tester,
          () =>
              config.config.sources.qobuz.emailOrUserid == '987654' &&
              find.text('Qobuz credentials updated.').evaluate().isNotEmpty,
        );
        final q = fileToml()['qobuz']! as Map;
        expect(q['email_or_userid'], '987654');
        expect(q['password_or_token'], 'tok_abc');
        expect(q['use_auth_token'], before);
        expect(q['app_id'], '312369995');
        expect(q['secrets'], ['e79f8b9be485692b0e5f9dd895826368']);
        expect(notices, noticed('Qobuz credentials updated.'));
        expect((fileToml()['deezer']! as Map)['arl'], 'arl_secret_cookie_123');
      },
    );

    testWidgets(
      'iPhone Storage picks both Files folders and preserves them on cancel or denial',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const provider = MethodChannel('plugins.flutter.io/path_provider');
        const folders = MethodChannel('mai_an/files_folders');
        final docs = Directory('${dir.path}/Documents')..createSync();
        final external = Directory('${dir.path}/External')..createSync();
        messenger.setMockMethodCallHandler(
          provider,
          (call) async => call.method == 'getApplicationDocumentsDirectory'
              ? docs.path
              : dir.path,
        );
        Object? choice;
        final picks = <bool>[];
        final roots = {
          'ios-files:music': external.path,
          'ios-files:download': '${external.path}/Saved',
        };
        messenger.setMockMethodCallHandler(folders, (call) async {
          if (call.method == 'pick') {
            picks.add(call.arguments as bool);
            if (choice is PlatformException) throw choice;
            return choice;
          }
          final ids = (call.arguments as Map)['ids'] as List;
          return {
            for (final id in ids)
              if (roots.containsKey(id)) id: roots[id],
          };
        });
        try {
          await pumpSettings(
            tester,
            initial: SettingsPage.storage,
            height: 1200,
          );
          await settle(tester);
          choice = 'ios-files:music';
          await tester.tap(find.text('Local Music Library'));
          await settle(
            tester,
            () => find.text(external.path).evaluate().isNotEmpty,
          );
          choice = 'ios-files:download';
          await tester.tap(find.text('Downloads Directory'));
          await settle(tester, () => config.config.downloadsFolder == choice);
          choice = null;
          await tester.tap(find.text('Local Music Library'));
          await settle(tester);
          choice = PlatformException(
            code: 'denied',
            message: 'private-provider-details',
          );
          await tester.tap(find.text('Downloads Directory'));
          await settle(tester);
          final prefs = Prefs(dir.path);
          await tester.runAsync(prefs.load);
          expect(prefs['library_path'], 'ios-files:music');
          expect(config.config.downloadsFolder, 'ios-files:download');
          expect(picks, [false, true, false, true]);
          expect(find.textContaining('private-provider-details'), findsNothing);
        } finally {
          debugDefaultTargetPlatformOverride = null;
          messenger.setMockMethodCallHandler(folders, null);
          messenger.setMockMethodCallHandler(provider, null);
        }
      },
    );

    testWidgets(
      'Storage Default Download Quality writes general.default_quality',
      (tester) async {
        final musicDir = Directory.systemTemp.createTempSync('mai_an_music');
        addTearDown(() => musicDir.deleteSync(recursive: true));
        const channel = MethodChannel('plugins.flutter.io/path_provider');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'getApplicationSupportDirectory') {
                return '${dir.path}/support';
              }
              if (call.method == 'getApplicationDocumentsDirectory') {
                return musicDir.path;
              }
              return musicDir.path;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        await pumpSettings(tester, initial: SettingsPage.storage, height: 1200);
        await settle(
          tester,
          () => find.textContaining(musicDir.path).evaluate().isNotEmpty,
        );
        expect(find.text('Default Download Quality'), findsOneWidget);
        expect(find.text('Ask every time'), findsOneWidget);

        await tester.tap(find.text('Ask every time'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('CD Quality').last);
        await tester.pumpAndSettle();
        // Applied at once: no Save button.
        expect(find.text('CD Quality'), findsOneWidget);
        await settle(
          tester,
          () => config.config.sources.defaultQuality == 'cd',
        );
        expect((fileToml()['general']! as Map)['default_quality'], 'cd');
      },
    );
  });
}
