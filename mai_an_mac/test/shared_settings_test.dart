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

    Future<(int, Map)> share(Object? key, Object? value) async {
      final req = await client.postUrl(
        Uri.parse('${ui.url}/api/settings/share'),
      );
      req.headers
        ..set('x-maian', '1')
        ..contentType = ContentType.json;
      req.write(jsonEncode({'key': key, 'value': value}));
      final res = await req.close();
      return (res.statusCode, jsonDecode(await utf8.decodeStream(res)) as Map);
    }

    expect(server.sharedSettings(), isNull, reason: 'not open yet');
    home.sync;
    expect(server.sharedSettings(), {
      'accent': null,
      'library_sort': null,
      'default_quality': null,
      'smaller_format': null,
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
  });
}
