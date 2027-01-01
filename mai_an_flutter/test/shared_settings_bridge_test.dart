// 5.3: accent colour, library sort and default quality, the same on the
// phone and on every other device.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;
import 'package:mai_an_core/shared_settings.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/sync/keep_here.dart';
import 'package:mai_an_lab/sync/shared_settings_bridge.dart';

void main() {
  late Directory dir;
  late LibraryRepository repo;
  late ConfigController settings;
  late Map<String, Object?> prefs;
  late List<String> sorts;
  late SharedSettingsBridge bridge;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('shared_settings');
    repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
    );
    settings = await ConfigController.load(
      ConfigStore(
        dir.path,
        // As the app's own template has it.
        template: () async => '[appearance]\npill_style = "category"\n',
      ),
    );
    prefs = {};
    sorts = [];
    bridge = SharedSettingsBridge(
      repository: () => repo,
      settings: settings,
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
      onSort: sorts.add,
    );
  });
  tearDown(() async {
    await repo.close();
    dir.deleteSync(recursive: true);
  });

  Future<String?> household(SharedSetting s) async =>
      (await repo.sharedSettings())[s.key]?.value;

  test('a new phone resets nothing and takes what the household has', () async {
    await bridge.reconcile();
    expect(await repo.sharedSettings(), isEmpty);

    await repo.shareSetting('accent', '#2EC4B6');
    await repo.shareSetting('library_sort', 'album');
    await bridge.reconcile();
    expect(settings.string('appearance', 'accent_color', ''), '#2EC4B6');
    expect(settings.string('general', 'library_sort', ''), 'album');
    expect(sorts, ['album']);
  });

  test('the default format, chosen on a computer, comes in', () async {
    var told = 0;
    final b = SharedSettingsBridge(
      repository: () => repo,
      settings: settings,
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
      onSmaller: () => told++,
    );
    await b.reconcile();
    expect(await household(SharedSetting.smallerFormat), isNull);
    await repo.shareSetting('smaller_format', 'mp3_256k');
    await b.reconcile();
    await b.reconcile();
    expect((prefs['smaller_format'], told), ('mp3_256k', 1));
    final keep = KeepHere.reading((k) => prefs[k]);
    expect((keep.automatic, keep.format), (true, FormatProfile.mp3At256));
  });

  test('a choice here goes out, a later one elsewhere comes in', () async {
    await settings.update({
      'appearance': {'accent_color': '#0a84ff'},
      'general': {'default_quality': 'cd'},
    });
    await bridge.reconcile();
    expect(await household(SharedSetting.accent), '#0A84FF');
    expect(await household(SharedSetting.defaultQuality), 'cd');
    expect(await household(SharedSetting.librarySort), isNull);

    await repo.shareSetting('default_quality', '');
    await bridge.reconcile();
    expect(settings.string('general', 'default_quality', 'x'), '');

    // Back to the first value here: a choice like any other.
    await settings.update({
      'appearance': {'accent_color': '#FFD60A'},
    });
    await bridge.reconcile();
    expect(await household(SharedSetting.accent), '#FFD60A');
    await bridge.reconcile();
    expect(settings.string('appearance', 'accent_color', ''), '#FFD60A');
  });

  group('with another device that has the accent', () {
    String? elsewhere;
    setUp(() async {
      // Another computer, heard of just now, that keeps its own sort.
      final now = DateTime.now().millisecondsSinceEpoch / 1000;
      await repo.debugExecute([
        (
          'INSERT OR REPLACE INTO devices '
              '(uid, name, kind, role, seen, created) VALUES (?, ?, ?, ?, ?, ?)',
          ['desk', 'Desk', 'mac', 'companion', now, now],
        ),
      ]);
      await repo.shareSetting('accent', '#FFD60A');
      await repo.shareSetting('jarvis_instructions', 'Be brief.');
      await bridge.reconcile();
      elsewhere = await household(SharedSetting.accent);
    });

    Future<void> pick(String hex) async {
      bridge.changing(SharedSetting.accent);
      await settings.update({
        'appearance': {'accent_color': hex},
      });
      await bridge.reconcile();
    }

    String here() => settings.string('appearance', 'accent_color', '');

    test('a change waits, and goes to the household when told to', () async {
      await pick('#FF453A');
      expect(bridge.pending, {SharedSetting.accent});
      expect(await household(SharedSetting.accent), elsewhere);
      await bridge.save(household: true);
      expect(bridge.pending, isEmpty);
      expect(await household(SharedSetting.accent), '#FF453A');
      expect(bridge.across.isOwn('accent'), isFalse);
    });

    test('kept for this phone: it stays, whatever the others pick', () async {
      await pick('#FF453A');
      await bridge.save(household: false);
      expect(await household(SharedSetting.accent), elsewhere);
      expect(bridge.across.isOwn('accent'), isTrue);
      await repo.shareSetting('accent', '#2EC4B6');
      await bridge.reconcile();
      expect(here(), '#FF453A');
      expect(
        [
          for (final (d, v) in bridge.across.apart('accent', here()))
            (d.name, v),
        ],
        [('Desk', '#2EC4B6')],
      );

      // Changed again and left without a word: still this phone's own.
      await pick('#0A84FF');
      await bridge.settle();
      expect(await household(SharedSetting.accent), '#2EC4B6');
      expect(bridge.across.here!.own['accent'], '#0A84FF');

      // Back with the others.
      await bridge.follow(SharedSetting.accent);
      expect(here(), '#2EC4B6');
      expect(bridge.across.isOwn('accent'), isFalse);
      await bridge.reconcile();
      expect(await household(SharedSetting.accent), '#2EC4B6');
    });

    test('left without a word, a shared one is shared', () async {
      await pick('#FF453A');
      await bridge.settle();
      expect(await household(SharedSetting.accent), '#FF453A');
    });

    test('changed and changed back: nothing to ask', () async {
      await pick('#FF453A');
      await pick('#FFD60A');
      expect(bridge.pending, isEmpty);
    });

    test('an icon is the same on every device', () async {
      await bridge.pickIcon('desk', 'star');
      expect(
        bridge.across.devices.firstWhere((d) => d.uid == 'desk').icon,
        'star',
      );
    });
  });

  test('lists, style and Jarvis go out and come in', () async {
    await settings.update({
      'appearance': {'show_genres': false, 'pill_style': 'harmonised'},
      'landing': {'show_top_genres': false},
      'assistant': {'personality_prompt': 'Be brief.', 'llm_enabled': false},
    });
    await bridge.reconcile();
    expect(
      await household(SharedSetting.libraryViews),
      'tracks,artists,playlists',
    );
    expect(
      await household(SharedSetting.searchLanding),
      'most_listened,top_artists,library_stats',
    );
    expect(await household(SharedSetting.colorStyle), 'harmonised');
    expect(await household(SharedSetting.jarvis), 'off');
    expect(await household(SharedSetting.jarvisInstructions), 'Be brief.');

    await repo.shareSetting('library_views', 'tracks,albums');
    await repo.shareSetting('search_landing', 'new_releases');
    await repo.shareSetting('color_style', 'multi');
    await repo.shareSetting('jarvis', 'on');
    await repo.shareSetting('jarvis_instructions', '');
    await bridge.reconcile();
    expect(settings.config.libraryTabs.visible, ['albums', 'tracks']);
    expect(settings.value('landing', 'new_releases'), true);
    expect(settings.value('landing', 'show_library_stats'), false);
    expect(settings.config.assistant.llmEnabled, isTrue);
    expect(settings.config.assistant.personalityPrompt, '');
    final marks = '${prefs[SharedSettingsBridge.markPref]}';
    await bridge.reconcile();
    expect('${prefs[SharedSettingsBridge.markPref]}', marks);
  });
}
