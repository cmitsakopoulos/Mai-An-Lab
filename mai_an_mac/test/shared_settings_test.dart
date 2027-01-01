// 5.3: accent colour, library sort and default quality, chosen on the page
// or on another device, are the same for the household.
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/shared_settings.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/home.dart';
import '../src/server.dart';
import '../src/ui_server.dart';

void main() {
  test('chosen on the page or on a phone, a setting is the same', () async {
    final dir = Directory.systemTemp.createTempSync('shared_settings_');
    final home = MaiAnHome(dir.path, deviceName: 'Computer');
    final server = CompanionServer(
      home: home,
      settings: Settings.load(home),
      deviceName: 'Computer',
    );
    final ui = UiServer(server, port: 0);
    await ui.start();
    final phone = SyncEngine.attach(Catalogue(sqlite3.openInMemory()));
    final client = HttpClient();
    addTearDown(() async {
      client.close(force: true);
      await ui.stop();
      phone.cat.db.close();
      home.catalogue.db.close();
      home.store.close();
      dir.deleteSync(recursive: true);
    });

    Future<(int, Map)> post(String path, Map<String, Object?> body) async {
      final req = await client.postUrl(Uri.parse('${ui.url}$path'));
      req.headers
        ..set('x-maian', '1')
        ..contentType = ContentType.json;
      req.write(jsonEncode(body));
      final res = await req.close();
      return (res.statusCode, jsonDecode(await utf8.decodeStream(res)) as Map);
    }

    Future<(int, Map)> share(Object? key, Object? value, [String? to]) =>
        post('/api/settings/share', {'key': key, 'value': value, 'to': ?to});

    expect(server.sharedSettings(), isNull, reason: 'not open yet');
    home.sync;
    expect(server.sharedSettings(), {
      for (final s in SharedSetting.values) s.key: null,
    });
    final (code, reply) = await share('accent', '#2ec4b6');
    expect(code, 200);
    expect((reply['shared'] as Map)['accent'], '#2EC4B6');
    expect((await share('accent', 'teal')).$1, 400);
    expect((await share('theme', 'dark')).$1, 400);
    expect(server.smallerFormat.wire, 'opus_192k');
    expect((await share('smaller_format', 'mp3_256k')).$1, 200);
    expect((await share('smaller_format', 'flac_16')).$1, 400);
    expect(server.smallerFormat.wire, 'mp3_256k');
    expect(server.streamQuality.smaller.wire, 'mp3_256k');
    expect((await share('library_sort', 'album')).$1, 200);

    // The phone has it after a round, and what it chooses comes back.
    phone.apply(home.sync.pull(phone.vector()));
    final there = SharedSettings(phone.cat);
    expect(there.read(SharedSetting.accent), '#2EC4B6');
    expect(there.read(SharedSetting.librarySort), 'album');
    there.write(SharedSetting.accent, '#0A84FF');
    home.sync.apply(phone.pull(home.sync.vector()));
    expect(server.sharedSettings()!['accent'], '#0A84FF');

    // Kept for this computer alone: the others keep theirs, and see it.
    String? household() =>
        SharedSettings(home.catalogue).read(SharedSetting.accent);
    SettingsAcross seen(Catalogue cat) => settingsAcross(cat);
    await server.sayRecord(force: true);
    expect((await share('accent', '#FF453A', 'everyone')).$1, 400);
    expect((await share('accent', '#FF453A', 'device')).$1, 200);
    expect(server.sharedSettings()!['accent'], '#FF453A');
    expect(household(), '#0A84FF');
    phone.apply(home.sync.pull(phone.vector()));
    expect(there.read(SharedSetting.accent), '#0A84FF');
    expect(seen(phone.cat).apart('accent', '#0A84FF').map((a) => a.$2), [
      '#FF453A',
    ]);
    expect(
      seen(phone.cat).devices.last.own.keys,
      containsAll(['keep_quality', 'stream_wifi', 'stream_metered']),
    );
    // Without a word it goes where it was; for the household, to them all.
    expect((await share('accent', '#FF9F0A')).$1, 200);
    expect(household(), '#0A84FF');
    expect((await share('accent', '#30D158', 'household')).$1, 200);
    expect(household(), '#30D158');
    expect(seen(home.catalogue).isOwn('accent'), isFalse);
    // Its own default format counts here, and is let go of again.
    expect((await share('smaller_format', 'aac_256k', 'device')).$1, 200);
    expect(server.smallerFormat.wire, 'aac_256k');
    expect((await share('smaller_format', null)).$1, 200);
    expect(server.smallerFormat.wire, 'mp3_256k');

    final me = home.sync.deviceUid;
    expect((await post('/api/devices/icon', {'uid': me, 'icon': 'x'})).$1, 400);
    expect(
      (await post('/api/devices/icon', {'uid': me, 'icon': 'star'})).$1,
      200,
    );
    expect(seen(home.catalogue).here!.icon, 'star');
  });
}
