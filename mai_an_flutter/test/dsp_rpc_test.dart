import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/player/dsp.dart';
import 'package:mai_an_lab/player/punch.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/sync/dsp_rpc.dart';
import 'package:mai_an_lab/sync/rpc.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late ConfigController config;
  late RpcRegistry rpc;
  late RemoteDspService service;
  late List<PunchConfig> appliedPunches;
  late (int, int) coverage;
  late int meterCalls;

  Future<Map<String, Object?>> callRpc(
    String method, [
    Map<String, Object?> params = const {},
    List<Map<String, Object?>>? allFrames,
  ]) async {
    final sent = allFrames ?? <Map<String, Object?>>[];
    final startLen = sent.length;
    rpc.handleCall({
      't': 'call',
      'id': 'r1',
      'm': method,
      'p': params,
    }, sent.add);
    for (var i = 0; i < 100; i++) {
      final results = sent
          .skip(startLen)
          .where((f) => f['t'] == 'result')
          .toList();
      if (results.isNotEmpty) return results.first;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    throw StateError('RPC $method did not reply');
  }

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('maian_dsp_rpc_');
    File('${tmp.path}/config.toml').writeAsStringSync('''
[dsp]
equalizer_enabled = false
dynamism_enabled = false
auto_analyse = true
active_preset = "Flat"

[punch]
enabled = false
preset = "Punchy"
''');
    config = await ConfigController.load(ConfigStore(tmp.path));
    rpc = RpcRegistry();
    appliedPunches = [];
    coverage = (10, 0);
    meterCalls = 0;
    service = RemoteDspService(
      config: config,
      featureCoverage: () async => coverage,
      onApplyPunch: (c) async => appliedPunches.add(c),
      readPunchMeter: (_) async {
        meterCalls++;
        return (
          bands: [1.2, 0.4, -0.1, 0.0],
          levels: [-12.0, -20.0, -25.0, -40.0],
          averages: [-14.0, -21.0, -25.0, -40.0],
          limiterDb: -0.5,
          headroomDb: -2.0,
          active: true,
        );
      },
      meterInterval: const Duration(milliseconds: 25),
    )..registerRpc(rpc);
  });

  tearDown(() {
    rpc.cancelAll();
    service.dispose();
    tmp.deleteSync(recursive: true);
  });

  test(
    'dsp.state returns EQ, Dynamism, and Punch defaults and metadata',
    () async {
      final res = await callRpc('dsp.state');
      expect(res['ok'], isTrue);
      final data = res['data']! as Map<String, Object?>;
      final eq = data['eq']! as Map<String, Object?>;
      final dyn = data['dynamism']! as Map<String, Object?>;
      final punch = data['punch']! as Map<String, Object?>;

      expect(eq['enabled'], isFalse);
      expect(eq['activePreset'], 'Flat');
      expect(eq['presetType'], 'system');
      expect(eq['gains'], List.filled(kEqBands, 0.0));
      expect(eq['centresHz'], kEqCentresHz);
      expect(eq['minDb'], kEqMinDb);
      expect(eq['maxDb'], kEqMaxDb);

      expect(dyn['enabled'], isFalse);
      expect(dyn['available'], isTrue);
      expect(dyn['autoAnalyse'], isTrue);

      expect(punch['enabled'], isFalse);
      expect(punch['preset'], 'Punchy');
      expect(
        punch['presets'],
        containsAll(['Subtle', 'Punchy', 'Heavy', 'Drop', 'Tame']),
      );
      expect((punch['ranges']! as Map).containsKey('attack_ms'), isTrue);
    },
  );

  test(
    'dsp.set validates EQ gains and supports live vs persisted writes',
    () async {
      // Reject wrong band count
      final badLen = await callRpc('dsp.set', {
        'eq': {
          'gains': [1, 2, 3],
        },
      });
      expect(badLen['ok'], isFalse);
      expect((badLen['err']! as Map)['code'], RpcException.badArgs);

      // Reject out-of-range gain
      final badRange = await callRpc('dsp.set', {
        'eq': {
          'gains': [15, 0, 0, 0, 0, 0, 0, 0, 0, 0],
        },
      });
      expect(badRange['ok'], isFalse);
      expect((badRange['err']! as Map)['code'], RpcException.badArgs);

      // Live update (persist: false) does not touch config.toml yet
      final liveGains = [2.0, 1.5, 0.0, -1.0, 0.5, 0.0, 1.0, 2.0, 3.0, 1.5];
      final liveRes = await callRpc('dsp.set', {
        'persist': false,
        'eq': {'gains': liveGains},
      });
      expect(liveRes['ok'], isTrue);
      final liveEq = (liveRes['data']! as Map)['eq']! as Map;
      expect(liveEq['gains'], liveGains);
      expect(liveEq['activePreset'], 'Custom');
      expect(DspConfig.fromToml(config.raw['dsp']).activePreset, 'Flat');

      // Persisted update writes to config.toml and enables EQ
      final saveRes = await callRpc('dsp.set', {
        'persist': true,
        'eq': {'enabled': true, 'gains': liveGains},
      });
      expect(saveRes['ok'], isTrue);
      final persisted = DspConfig.fromToml(config.raw['dsp']);
      expect(persisted.equalizerEnabled, isTrue);
      expect(persisted.activePreset, 'Custom');
      expect(persisted.customPresets['Custom'], liveGains);
    },
  );

  test(
    'dsp.preset saves, applies, and deletes custom EQ presets with phone rules',
    () async {
      // Reject empty or reserved names
      for (final bad in ['', '   ', 'Flat', 'Rock', 'Custom']) {
        final r = await callRpc('dsp.preset', {
          'target': 'eq',
          'action': 'save',
          'name': bad,
        });
        expect(r['ok'], isFalse, reason: 'should reject "$bad"');
        expect((r['err']! as Map)['code'], RpcException.badArgs);
      }

      // Save custom preset
      final customGains = [3.0, 2.5, 1.0, 0.0, -1.0, -1.5, 0.0, 1.5, 2.5, 3.0];
      final saved = await callRpc('dsp.preset', {
        'target': 'eq',
        'action': 'save',
        'name': 'Late Night',
        'gains': customGains,
      });
      expect(saved['ok'], isTrue);
      final savedEq = (saved['data']! as Map)['eq']! as Map;
      expect(savedEq['activePreset'], 'Late Night');
      expect(savedEq['presetType'], 'custom');
      expect((savedEq['customPresets']! as Map)['Late Night'], customGains);

      // Apply system preset
      final rock = await callRpc('dsp.preset', {
        'target': 'eq',
        'action': 'apply',
        'name': 'Rock',
      });
      expect(rock['ok'], isTrue);
      final rockEq = (rock['data']! as Map)['eq']! as Map;
      expect(rockEq['activePreset'], 'Rock');
      expect(rockEq['gains'], kEqPresets['Rock']);

      // Re-apply custom preset, then delete it → active resets to Flat
      await callRpc('dsp.preset', {
        'target': 'eq',
        'action': 'apply',
        'name': 'Late Night',
      });
      final del = await callRpc('dsp.preset', {
        'target': 'eq',
        'action': 'delete',
        'name': 'Late Night',
      });
      expect(del['ok'], isTrue);
      final delEq = (del['data']! as Map)['eq']! as Map;
      expect(delEq['activePreset'], 'Flat');
      expect(
        (delEq['customPresets']! as Map).containsKey('Late Night'),
        isFalse,
      );

      // Cannot delete default preset
      final delBad = await callRpc('dsp.preset', {
        'target': 'eq',
        'action': 'delete',
        'name': 'Flat',
      });
      expect(delBad['ok'], isFalse);
    },
  );

  test('dsp.set enforces Dynamism feature coverage gate', () async {
    coverage = (5, 5); // all missing
    final refused = await callRpc('dsp.set', {
      'dynamism': {'enabled': true},
    });
    expect(refused['ok'], isFalse);
    expect((refused['err']! as Map)['code'], RpcException.badArgs);

    coverage = (5, 2); // 3 analysed
    final ok = await callRpc('dsp.set', {
      'dynamism': {'enabled': true, 'auto_analyse': false},
    });
    expect(ok['ok'], isTrue);
    final dyn = (ok['data']! as Map)['dynamism']! as Map;
    expect(dyn['enabled'], isTrue);
    expect(dyn['autoAnalyse'], isFalse);
  });

  test('dsp.preset saves, applies and deletes own Punch presets', () async {
    Map<Object?, Object?> punchOf(Map<String, Object?> r) =>
        (r['data']! as Map)['punch']! as Map;

    final saved = await callRpc('dsp.preset', {
      'target': 'punch',
      'action': 'save',
      'name': 'Gym',
      'punch': {'max_boost_db': 11, 'ease': 0.4},
    });
    expect(saved['ok'], isTrue);
    expect(punchOf(saved)['preset'], 'Gym');
    expect(
      ((punchOf(saved)['customPresets']! as Map)['Gym'] as Map)['ease'],
      0.4,
    );

    await callRpc('dsp.preset', {
      'target': 'punch',
      'action': 'apply',
      'name': 'Subtle',
    });
    expect(appliedPunches.last.maxBoostDb, 5);
    final back = await callRpc('dsp.preset', {
      'target': 'punch',
      'action': 'apply',
      'name': 'Gym',
    });
    expect(punchOf(back)['max_boost_db'], 11);
    expect(appliedPunches.last.ease, 0.4);

    for (final name in ['Heavy', 'Custom', ' ']) {
      final bad = await callRpc('dsp.preset', {
        'target': 'punch',
        'action': 'save',
        'name': name,
      });
      expect(bad['ok'], isFalse, reason: '"$name"');
    }

    final gone = await callRpc('dsp.preset', {
      'target': 'punch',
      'action': 'delete',
      'name': 'Gym',
    });
    expect(punchOf(gone)['customPresets'], isEmpty);
    expect(punchOf(gone)['preset'], 'Custom');
    expect(punchOf(gone)['max_boost_db'], 11, reason: 'what plays stays');
  });

  test('dsp.set and dsp.preset validate and apply Punch parameters', () async {
    // Invalid crossover gap
    final badCross = await callRpc('dsp.set', {
      'punch': {
        'crossovers_hz': [120, 130, 3000],
      },
    });
    expect(badCross['ok'], isFalse);
    expect((badCross['err']! as Map)['code'], RpcException.badArgs);

    // Invalid amounts length
    final badAmt = await callRpc('dsp.set', {
      'punch': {
        'amounts': [0.5, 0.2],
      },
    });
    expect(badAmt['ok'], isFalse);

    // Out-of-range attack
    final badAtk = await callRpc('dsp.set', {
      'punch': {'attack_ms': 999},
    });
    expect(badAtk['ok'], isFalse);

    // Apply Punch preset
    final heavy = await callRpc('dsp.preset', {
      'target': 'punch',
      'action': 'apply',
      'name': 'Heavy',
    });
    expect(heavy['ok'], isTrue);
    final hp = (heavy['data']! as Map)['punch']! as Map;
    expect(hp['preset'], 'Heavy');
    expect(hp['max_boost_db'], 12.0);
    expect(appliedPunches.last.maxBoostDb, 12.0);

    // Live hand edit switches preset to Custom without persisting yet
    final live = await callRpc('dsp.set', {
      'persist': false,
      'punch': {'enabled': true, 'attack_ms': 12.0},
    });
    expect(live['ok'], isTrue);
    final lp = (live['data']! as Map)['punch']! as Map;
    expect(lp['enabled'], isTrue);
    expect(lp['preset'], 'Custom');
    expect(lp['attack_ms'], 12.0);
    expect(PunchConfig.fromToml(config.raw['punch']).preset, 'Heavy');

    // Commit persists to config.toml
    final committed = await callRpc('dsp.set', {
      'persist': true,
      'punch': {'enabled': true, 'attack_ms': 12.0},
    });
    expect(committed['ok'], isTrue);
    final savedPunch = PunchConfig.fromToml(config.raw['punch']);
    expect(savedPunch.enabled, isTrue);
    expect(savedPunch.preset, 'Custom');
    expect(savedPunch.attackMs, 12.0);
  });

  test('dsp.meter_sub streams meter events until cancelled', () async {
    final frames = <Map<String, Object?>>[];
    final res = await callRpc('dsp.meter_sub', {}, frames);
    expect(res['ok'], isTrue);
    final subId = (res['data']! as Map)['sub']! as String;

    await Future<void>.delayed(const Duration(milliseconds: 80));
    final events = frames
        .where((f) => f['t'] == 'event' && f['sub'] == subId)
        .toList();
    expect(events, isNotEmpty);
    final sample = events.first['data']! as Map;
    expect(sample['bands'], [1.2, 0.4, -0.1, 0.0]);
    expect(sample['limiterDb'], -0.5);
    expect(sample['active'], isTrue);

    // Cancel stops polling
    rpc.handleCancel({'t': 'cancel', 'id': subId}, frames.add);
    final before = meterCalls;
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(meterCalls, before);
  });
}
