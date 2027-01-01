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
      ConfigStore(dir.path, template: () async => ''),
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
}
