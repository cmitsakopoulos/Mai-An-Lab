import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/sync/link_cost.dart';
import 'package:mai_an_lab/sync/rpc.dart';
import 'package:mai_an_lab/sync/settings_rpc.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';

import 'sync_fakes.dart';

class _MemHost implements SyncHost {
  final prefs = <String, Object?>{};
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
  void dismissPinPrompt(PinPrompt prompt) {}
  @override
  void showTransferPrompt(TransferPrompt prompt) {}
  @override
  void dismissTransferPrompt(TransferPrompt prompt) {}
  @override
  TransferQueue? get queue => null;
  @override
  Future<Map<String, Object?>?> storedFeatures(String path) async => null;
}

void main() {
  late Directory tmp;
  late ConfigController config;
  late CompanionSyncManager sync;
  late RemoteSettingsService service;
  late RpcRegistry rpc;

  Future<Map<String, Object?>> callRpc(
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    final sent = <Map<String, Object?>>[];
    rpc.handleCall({'t': 'call', 'id': 'r1', 'm': method, 'p': params}, sent.add);
    for (var i = 0; i < 100 && sent.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return sent.single;
  }

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('maian_settings_rpc_');
    const seedToml = '''
[general]
default_quality = "cd"
startup_page = "Library"
library_sort = "date"
auto_enrich_metadata = true

[appearance]
glass_opacity = 0.5
accent_color = "#FFD60A"
pill_style = "harmonised"
show_jarvis = true
show_playlists = true
show_genres = true
show_artists = true
show_albums = false
show_tracks = true

[qobuz]
use_auth_token = true
email_or_userid = "user123"
password_or_token = "super-secret-qobuz-token"
app_id = "12345"
secrets = ["qobuz-app-secret-xyz"]

[deezer]
arl = "deezer-secret-arl-cookie"

[soulseek]
enabled = false
username = "slsk_user"
password = "soulseek-secret-password"
listen_port = 50300
require_vpn = true
max_upload_slots = 3

[assistant]
llm_enabled = true
llm_provider = "gemini"
gemini_api_key = "AIza-super-secret-gemini-key"
gemini_model = "gemini-2.5-flash"
research_mode = "hybrid"
''';
    config = await ConfigController.load(
      ConfigStore(tmp.path, template: () async => seedToml),
    );
    final host = _MemHost();
    sync = CompanionSyncManager(
      host,
      listenerFactory: (f) => FakeListener(f, []),
      deviceName: () async => 'Pixel 8',
    );
    rpc = sync.rpc;
    service = RemoteSettingsService(config: config, sync: sync)
      ..registerRpc(rpc);
  });

  tearDown(() async {
    service.dispose();
    await sync.stop();
    sync.dispose();
    tmp.deleteSync(recursive: true);
  });

  test('manifest advertises sections, phoneOnly reasons, and NEVER leaks secrets', () async {
    expect(rpc.can['settings.manifest'], 1);
    expect(rpc.can['settings.set'], 1);

    final res = await callRpc('settings.manifest');
    expect(res['ok'], isTrue);
    final wire = jsonEncode(res);

    // None of the stored secret values may ever appear in the manifest payload.
    expect(wire, isNot(contains('super-secret-qobuz-token')));
    expect(wire, isNot(contains('qobuz-app-secret-xyz')));
    expect(wire, isNot(contains('deezer-secret-arl-cookie')));
    expect(wire, isNot(contains('soulseek-secret-password')));
    expect(wire, isNot(contains('AIza-super-secret-gemini-key')));

    final data = res['data'] as Map<String, Object?>;
    expect(data['rev'], isA<int>());
    final sections = (data['sections'] as List).cast<Map<String, Object?>>();
    final allFields = [
      for (final s in sections) ...(s['fields'] as List).cast<Map<String, Object?>>(),
    ];

    // Secrets report isSet: true without value.
    final gemini = allFields.firstWhere((f) => f['key'] == 'assistant.gemini_api_key');
    expect(gemini['type'], 'secret');
    expect(gemini['isSet'], isTrue);
    expect(gemini.containsKey('value'), isFalse);

    // Phone-only entries carry explicit reasons.
    final downloads = allFields.firstWhere((f) => f['key'] == 'storage.downloads_folder');
    expect(downloads['phoneOnly'], isTrue);
    expect('${downloads['phoneOnlyReason']}', contains('SAF'));

    final perms = allFields.firstWhere((f) => f['key'] == 'permissions.android');
    expect(perms['phoneOnly'], isTrue);
    expect('${perms['phoneOnlyReason']}', contains('Android'));
  });

  test('settings.set enforces baseRev optimistic concurrency', () async {
    final m1 = (await callRpc('settings.manifest'))['data'] as Map<String, Object?>;
    final rev1 = m1['rev'] as int;

    // Valid write succeeds and bumps rev.
    final ok = await callRpc('settings.set', {
      'key': 'general.default_quality',
      'value': 'hires_96',
      'baseRev': rev1,
    });
    expect(ok['ok'], isTrue);
    final rev2 = (ok['data'] as Map)['rev'] as int;
    expect(rev2, greaterThan(rev1));
    expect(config.string('general', 'default_quality', ''), 'hires_96');

    // Reusing stale rev1 is refused with conflict and current rev.
    final stale = await callRpc('settings.set', {
      'key': 'general.default_quality',
      'value': 'mp3',
      'baseRev': rev1,
    });
    expect(stale['ok'], isFalse);
    expect((stale['err'] as Map)['code'], RpcException.conflict);
    expect(((stale['err'] as Map)['details'] as Map)['rev'], rev2);
    expect(config.string('general', 'default_quality', ''), 'hires_96');

    // A local edit on the phone also bumps rev and causes conflict for stale Mac.
    await config.update({
      'general': {'startup_page': 'Search'},
    });
    final staleAfterLocal = await callRpc('settings.set', {
      'key': 'general.startup_page',
      'value': 'Jarvis',
      'baseRev': rev2,
    });
    expect(staleAfterLocal['ok'], isFalse);
    expect((staleAfterLocal['err'] as Map)['code'], RpcException.conflict);
    expect(config.config.startupPage, 'Search');
  });

  test('secrets are write-only: can be set and cleared, never returned or audited', () async {
    final rev1 = ((await callRpc('settings.manifest'))['data'] as Map)['rev'] as int;

    // Update Gemini API key.
    final setRes = await callRpc('settings.set', {
      'key': 'assistant.gemini_api_key',
      'value': 'new-brand-secret-999',
      'baseRev': rev1,
    });
    expect(setRes['ok'], isTrue);
    expect(jsonEncode(setRes), isNot(contains('new-brand-secret-999')));
    expect((setRes['data'] as Map)['isSet'], isTrue);
    expect(config.config.assistant.geminiApiKey, 'new-brand-secret-999');

    // Clear Deezer ARL.
    final rev2 = (setRes['data'] as Map)['rev'] as int;
    final clearRes = await callRpc('settings.set', {
      'key': 'deezer.arl',
      'value': null,
      'baseRev': rev2,
    });
    expect(clearRes['ok'], isTrue);
    expect((clearRes['data'] as Map)['isSet'], isFalse);
    expect(config.config.sources.deezer.arl, isEmpty);

    // Audit log recorded the keys, never the secret values.
    final auditWire = jsonEncode(rpc.audit.recent());
    expect(auditWire, contains('key=assistant.gemini_api_key'));
    expect(auditWire, contains('key=deezer.arl'));
    expect(auditWire, isNot(contains('new-brand-secret-999')));
  });

  test('enforces phoneOnly denial, validation constraints, and Companion prefs', () async {
    var rev = ((await callRpc('settings.manifest'))['data'] as Map)['rev'] as int;

    // Phone-only setting is denied.
    final denied = await callRpc('settings.set', {
      'key': 'storage.downloads_folder',
      'value': '/tmp/hack',
      'baseRev': rev,
    });
    expect(denied['ok'], isFalse);
    expect((denied['err'] as Map)['code'], RpcException.denied);

    // Bad hex accent is rejected.
    final badAccent = await callRpc('settings.set', {
      'key': 'appearance.accent_color',
      'value': 'not-a-color',
      'baseRev': rev,
    });
    expect(badAccent['ok'], isFalse);
    expect((badAccent['err'] as Map)['code'], RpcException.badArgs);

    // Out-of-range port is rejected.
    final badPort = await callRpc('settings.set', {
      'key': 'soulseek.listen_port',
      'value': 80,
      'baseRev': rev,
    });
    expect(badPort['ok'], isFalse);
    expect((badPort['err'] as Map)['code'], RpcException.badArgs);

    // Companion prefs write cleanly through CompanionSyncManager.
    final askRes = await callRpc('settings.set', {
      'key': 'companion.ask_before_download',
      'value': true,
      'baseRev': rev,
    });
    expect(askRes['ok'], isTrue);
    expect(sync.askBeforeDownload, isTrue);
    rev = (askRes['data'] as Map)['rev'] as int;

    final heavyRes = await callRpc('settings.set', {
      'key': 'companion.heavy_away',
      'value': 'home',
      'baseRev': rev,
    });
    expect(heavyRes['ok'], isTrue);
    expect(sync.heavyAway, HeavyAway.homeOnly);
  });
}
