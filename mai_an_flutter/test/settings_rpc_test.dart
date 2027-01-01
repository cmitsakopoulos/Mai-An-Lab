import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile, KeepMode;
import 'package:mai_an_lab/assistant/llm_engine.dart';
import 'package:mai_an_lab/assistant/personality_presets.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/sync/keep_here.dart';
import 'package:mai_an_lab/sync/rpc.dart';
import 'package:mai_an_lab/sync/settings_meta.dart';
import 'package:mai_an_lab/sync/settings_rpc.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';

import 'sync_fakes.dart';

class _FakeEngine extends LlmEngine {
  _FakeEngine(this.answer, {super.apiKey}) : super(provider: 'gemini');
  final LlmResponse answer;
  @override
  Future<LlmResponse> chatCompletion(
    List<Map<String, Object?>> messages, {
    List<Map<String, Object?>>? tools,
  }) async => answer;
}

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
}

void main() {
  late Directory tmp;
  late ConfigController config;
  late CompanionSyncManager sync;
  late RemoteSettingsService service;
  late RpcRegistry rpc;
  var engineAnswer = LlmResponse(content: 'OK');
  var keys = <String>[];

  Future<Map<String, Object?>> callRpc(
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    final sent = <Map<String, Object?>>[];
    rpc.handleCall({
      't': 'call',
      'id': 'r1',
      'm': method,
      'p': params,
    }, sent.add);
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
    engineAnswer = LlmResponse(content: 'OK');
    keys = [];
    service = RemoteSettingsService(
      config: config,
      sync: sync,
      engineFor: (a) => _FakeEngine(engineAnswer, apiKey: a.geminiApiKey),
      listModels: (key) async {
        keys.add(key);
        return [
          (id: defaultGeminiModel, name: 'Lite'),
          (id: 'gemini-3.5-pro', name: 'Pro'),
        ];
      },
    )..registerRpc(rpc);
  });

  test('paired iPhone settings constrain both visibility and writes', () async {
    final iphone = RemoteSettingsService(
      config: config,
      sync: sync,
      isIPhone: true,
      hasIPhoneSoulseek: true,
    );
    addTearDown(iphone.dispose);
    final manifest = jsonEncode(iphone.manifest());
    expect(manifest, contains('permissions.ios'));
    expect(manifest, contains('soulseek.on_device'));
    expect(
      manifest,
      contains('Soulseek accounts stay on the device that connects.'),
    );
    expect(manifest, contains('general.default_quality'));
    expect(manifest, contains('haptics.haptic_feedback_enabled'));
    expect(manifest, contains('haptics.strength'));
    expect(manifest, contains('haptics.swipe_queue_pattern'));
    for (final key in [
      'permissions.android',
      'soulseek.password',
      'soulseek.username',
      'soulseek.listen_port',
      'soulseek.share_folder',
      'general.check_updates',
      'companion.stay_reachable',
    ]) {
      expect(manifest, isNot(contains(key)));
      await expectLater(
        iphone.applySet({
          'key': key,
          'value': 'changed',
          'baseRev': iphone.rev,
        }),
        throwsA(isA<RpcException>()),
      );
    }
    expect(manifest, isNot(contains('slsk_user')));
    expect(manifest, isNot(contains('soulseek-secret-password')));
    expect(manifest, isNot(contains('Android')));
    final hapticSet = await iphone.applySet({
      'key': 'haptics.swipe_queue_pattern',
      'value': 'heartbeat',
      'baseRev': iphone.rev,
    });
    expect(hapticSet['key'], 'haptics.swipe_queue_pattern');
    expect(config.config.haptics.choiceFor('swipe_queue'), 'heartbeat');
    await expectLater(
      iphone.applySet({
        'key': 'soulseek.on_device',
        'value': true,
        'baseRev': iphone.rev,
      }),
      throwsA(isA<RpcException>()),
    );
  });

  tearDown(() async {
    service.dispose();
    await sync.stop();
    sync.dispose();
    tmp.deleteSync(recursive: true);
  });

  test(
    'manifest advertises sections, phoneOnly reasons, and NEVER leaks secrets',
    () async {
      expect(rpc.can['settings.manifest'], 1);
      expect(rpc.can['settings.set'], 1);

      final res = await callRpc('settings.manifest');
      expect(res['ok'], isTrue, reason: '$res');
      final wire = jsonEncode(res);

      // None of the stored secret values may ever appear in the manifest payload.
      expect(wire, isNot(contains('super-secret-qobuz-token')));
      expect(wire, isNot(contains('user123')));
      expect(wire, isNot(contains('qobuz-app-secret-xyz')));
      expect(wire, isNot(contains('deezer-secret-arl-cookie')));
      expect(wire, isNot(contains('soulseek-secret-password')));
      expect(wire, isNot(contains('AIza-super-secret-gemini-key')));

      final data = res['data'] as Map<String, Object?>;
      expect(data['rev'], isA<int>());
      final sections = (data['sections'] as List).cast<Map<String, Object?>>();
      final allFields = [
        for (final s in sections)
          ...(s['fields'] as List).cast<Map<String, Object?>>(),
      ];

      // Secrets report isSet: true without value.
      final gemini = allFields.firstWhere(
        (f) => f['key'] == 'assistant.gemini_api_key',
      );
      expect(gemini['type'], 'secret');
      expect(gemini['isSet'], isTrue);
      expect(gemini.containsKey('value'), isFalse);

      // Phone-only entries carry explicit reasons.
      final downloads = allFields.firstWhere(
        (f) => f['key'] == 'storage.downloads_folder',
      );
      expect(downloads['phoneOnly'], isTrue);
      expect('${downloads['phoneOnlyReason']}', contains('on the phone'));

      final perms = allFields.firstWhere(
        (f) => f['key'] == 'permissions.android',
      );
      expect(perms['phoneOnly'], isTrue);
      expect('${perms['phoneOnlyReason']}', contains('Android'));
    },
  );

  test('settings.set enforces baseRev optimistic concurrency', () async {
    final m1 =
        (await callRpc('settings.manifest'))['data'] as Map<String, Object?>;
    final rev1 = m1['rev'] as int;

    // Valid write succeeds and bumps rev.
    final ok = await callRpc('settings.set', {
      'key': 'general.default_quality',
      'value': 'hires',
      'baseRev': rev1,
    });
    expect(ok['ok'], isTrue);
    final rev2 = (ok['data'] as Map)['rev'] as int;
    expect(rev2, greaterThan(rev1));
    expect(config.string('general', 'default_quality', ''), 'hires');

    // Reusing stale rev1 is refused with conflict and current rev.
    final stale = await callRpc('settings.set', {
      'key': 'general.default_quality',
      'value': 'mp3',
      'baseRev': rev1,
    });
    expect(stale['ok'], isFalse);
    expect((stale['err'] as Map)['code'], RpcException.conflict);
    expect(((stale['err'] as Map)['details'] as Map)['rev'], rev2);
    expect(config.string('general', 'default_quality', ''), 'hires');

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

  test(
    'secrets are write-only: can be set and cleared, never returned or audited',
    () async {
      final rev1 =
          ((await callRpc('settings.manifest'))['data'] as Map)['rev'] as int;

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

      // Qobuz and Deezer logins were removed in 5.3: their keys are refused.
      final rev2 = (setRes['data'] as Map)['rev'] as int;
      final clearRes = await callRpc('settings.set', {
        'key': 'deezer.arl',
        'value': null,
        'baseRev': rev2,
      });
      expect(clearRes['ok'], isFalse);
      expect(
        config.config.sources.soulseek.password,
        'soulseek-secret-password',
      );

      // Audit log recorded the keys, never the secret values.
      final auditWire = jsonEncode(rpc.audit.recent());
      expect(auditWire, contains('key=assistant.gemini_api_key'));
      expect(auditWire, contains('key=deezer.arl'));
      expect(auditWire, isNot(contains('new-brand-secret-999')));
    },
  );

  test(
    'enforces phoneOnly denial, validation constraints, and Companion prefs',
    () async {
      var rev =
          ((await callRpc('settings.manifest'))['data'] as Map)['rev'] as int;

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

      // Settings removed in 5.3 (C4, C5) are no longer offered.
      final man = await callRpc('settings.manifest');
      final keys = [
        for (final sec in (man['data'] as Map)['sections'] as List)
          for (final f in (sec as Map)['fields'] as List) (f as Map)['key'],
      ];
      expect(keys, isNot(contains('companion.ask_before_download')));
      expect(keys, isNot(contains('companion.heavy_away')));
    },
  );

  test('the Mac sets Sync this phone, as on the phone (5.3 H2)', () async {
    final man = await callRpc('settings.manifest');
    final data = man['data'] as Map;
    final fields = [
      for (final sec in data['sections'] as List)
        for (final f in (sec as Map)['fields'] as List) f as Map,
    ];
    final choice = fields.firstWhere((f) => f['key'] == 'companion.sync');
    expect(choice['value'], 'independent');
    expect(
      [for (final o in choice['options'] as List) (o as Map)['value']],
      ['independent', 'mirror'],
    );
    var rev = data['rev'] as int;

    Future<void> set(String key, Object value) async {
      final res = await callRpc('settings.set', {
        'key': key,
        'value': value,
        'baseRev': rev,
      });
      expect(res['ok'], isTrue, reason: '$res');
      rev = (res['data'] as Map)['rev'] as int;
    }

    // It does already, in the household's default.
    await set('companion.sync', 'independent');
    expect(sync.keepHere.automatic, isTrue);
    await set('companion.sync', 'mirror');
    expect(sync.keepHere.choice, SyncChoice.mirror);
    // The quality in use stays in use.
    expect(sync.keepHere.format, FormatProfile.opus192);
    await set('companion.sync_quality', 'original');
    expect(sync.keepHere.format, FormatProfile.original);
    await set('companion.sync_quality', 'opus_192k');
    expect(sync.keepHere.format, FormatProfile.opus192);
    // The quality is its own: it stays whatever is kept.
    await set('companion.sync', 'independent');
    expect(sync.keepHere.mode, KeepMode.picked);
    expect(sync.keepHere.format, FormatProfile.opus192);
    // Another quality is this phone's own; the default is followed again.
    await set('companion.sync_quality', 'aac_256k');
    expect(sync.keepHere.automatic, isFalse);
    expect(sync.keepHere.format, FormatProfile.aac256);
    await set('companion.sync_quality', 'opus_192k');
    expect(sync.keepHere.automatic, isTrue);

    final bad = await callRpc('settings.set', {
      'key': 'companion.sync',
      'value': 'everywhere',
      'baseRev': rev,
    });
    expect(bad['ok'], isFalse);
  });

  test('haptic pickers, AI actions and directive presets (Pack 4)', () async {
    final data = (await callRpc('settings.manifest'))['data'] as Map;
    final fields = {
      for (final sec in (data['sections'] as List).cast<Map<String, Object?>>())
        for (final f in (sec['fields'] as List).cast<Map<String, Object?>>())
          f['key']: f,
    };
    final swipe = fields['haptics.swipe_queue_pattern']!;
    expect(swipe['type'], 'enum');
    expect(swipe['value'], 'double');
    expect([
      for (final o in swipe['options'] as List) (o as Map)['value'],
    ], containsAll(['none', 'heartbeat', 'success']));
    expect(fields['haptics.route_take_pattern']!['value'], 'click');
    expect(fields['haptics.strength']!['type'], 'slider');

    final res = await callRpc('settings.set', {
      'key': 'haptics.swipe_queue_pattern',
      'value': 'thud',
      'baseRev': data['rev'],
    });
    expect(res['ok'], isTrue, reason: '${res['err']}');
    expect(config.string('haptics', 'swipe_queue_pattern', ''), 'thud');
    final bad = await callRpc('settings.set', {
      'key': 'haptics.swipe_queue_pattern',
      'value': 'heavy',
      'baseRev': (res['data'] as Map)['rev'],
    });
    expect((bad['err'] as Map)['code'], RpcException.badArgs);

    expect(fields['assistant.test_connection']!['rpc'], 'settings.ai_test');
    expect(fields['assistant.load_models']!['rpc'], 'settings.ai_models');
    final directive = fields['assistant.personality_prompt']!;
    expect(directive['multiline'], isTrue);
    expect((directive['presets'] as List).length, kPersonalityPresets.length);

    final models = (await callRpc('settings.ai_models'))['data'] as Map;
    expect(keys.single, 'AIza-super-secret-gemini-key');
    expect(models['current'], 'gemini-2.5-flash');
    final values = [
      for (final o in models['models'] as List) (o as Map)['value'],
    ];
    expect(values, [defaultGeminiModel, 'gemini-3.5-pro', 'gemini-2.5-flash']);
    // The key never comes back.
    expect(jsonEncode(models), isNot(contains('AIza')));

    final good = (await callRpc('settings.ai_test'))['data'] as Map;
    expect(good['ok'], isTrue);
    expect(good['message'], '✓ gemini connection OK.');
    expect(good['models'], isA<List<Object?>>());

    engineAnswer = LlmResponse.failure('403 forbidden');
    final failed = (await callRpc('settings.ai_test'))['data'] as Map;
    expect(failed['ok'], isFalse);
    expect(failed['message'], '✗ Connection failed: 403 forbidden');
  });

  test(
    'every manifest field has a rail group; defaults match a fresh install',
    () async {
      final data =
          (await callRpc('settings.manifest'))['data'] as Map<String, Object?>;
      expect(data['groups'], kSettingGroups);
      final fields = [
        for (final s in (data['sections'] as List).cast<Map<String, Object?>>())
          ...(s['fields'] as List).cast<Map<String, Object?>>(),
      ];
      for (final f in fields) {
        expect(
          kSettingGroups,
          contains(f['group']),
          reason: '${f['key']} has no rail group',
        );
      }
      // Every table entry is a real field (the reachability rows only appear
      // when the phone has Stay reachable, which this test doesn't build).
      final keys = {for (final f in fields) f['key']};
      final stray = kSettingMeta.keys.where((k) => !keys.contains(k)).toSet();
      expect(stray, {
        'permissions.ios',
        'soulseek.on_device',
        'companion.reachable_timer',
        'companion.reachable_battery',
        // Only with a streamer, which this test doesn't build.
        'companion.stream_songs',
        'companion.stream_wifi',
        'companion.stream_mobile',
      });

      // A fresh install's values are the advertised defaults.
      final fresh = Directory.systemTemp.createTempSync(
        'maian_settings_fresh_',
      );
      final freshConfig = await ConfigController.load(
        ConfigStore(fresh.path, template: () async => ''),
      );
      final freshService = RemoteSettingsService(
        config: freshConfig,
        sync: sync,
      );
      try {
        final secs =
            freshService.manifest()['sections'] as List<Map<String, Object?>>;
        for (final s in secs) {
          for (final f in s['fields'] as List<Map<String, Object?>>) {
            if (!f.containsKey('default') || !f.containsKey('value')) continue;
            expect(f['value'], f['default'], reason: '${f['key']} default');
          }
        }
      } finally {
        freshService.dispose();
        fresh.deleteSync(recursive: true);
      }
    },
  );
}
