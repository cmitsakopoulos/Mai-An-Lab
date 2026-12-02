import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/player/punch.dart';
import 'package:toml/toml.dart';

void main() {
  test('defaults: off, four bands', () {
    const c = PunchConfig();
    expect(c.enabled, isFalse);
    expect(c.bands, 4);
    expect(c.amounts.length, 4);
    expect(PunchConfig.fromToml(null).enabled, isFalse);
  });

  test('[punch] round-trips through config.toml', () {
    final c = const PunchConfig(enabled: true)
        .withPreset('Drop')
        .copyWith(crossoversHz: [90, 400, 2500], amounts: [0.8, 0.2, 0, -0.1]);
    final text = updateConfigText('[dsp]\nequalizer_enabled = true\n', {
      'punch': c.toToml(),
    });
    final back = PunchConfig.fromToml(
      TomlDocument.parse(text).toMap()['punch'],
    );
    expect(back.enabled, isTrue);
    expect(back.preset, 'Drop');
    expect(back.crossoversHz, [90, 400, 2500]);
    expect(back.amounts, [0.8, 0.2, 0, -0.1]);
    expect(back.memoryMs, 2500);
    expect(back.toNative(), c.toNative());
  });

  test('presets keep the switch; amounts pad to the band count', () {
    const on = PunchConfig(enabled: true, preset: 'Custom');
    final heavy = on.withPreset('Heavy');
    expect(heavy.enabled, isTrue);
    expect(heavy.preset, 'Heavy');
    expect(heavy.maxBoostDb, 12);
    expect(on.withPreset('Nope'), same(on));

    final c = PunchConfig.fromToml({
      'crossovers_hz': [3000, 120],
      'amounts': [0.5],
    });
    expect(c.crossoversHz, [120, 3000]);
    expect(c.amounts, [0.5, 0.0, 0.0]);
  });

  test('every preset has an amount per band', () {
    kPunchPresets.forEach((name, p) {
      expect(p.amounts.length, p.bands, reason: name);
    });
  });

  group('a hand-edited [punch]', () {
    test('numbers land in their slider ranges', () {
      final c = PunchConfig.fromToml({
        'memory_ms': double.nan,
        'attack_ms': double.infinity,
        'max_boost_db': -5,
        'floor_db': 100,
        'output_db': -99,
        'amounts': [9, -9, double.nan],
      });
      expect(c.memoryMs, const PunchConfig().memoryMs);
      expect(c.attackMs, const PunchConfig().attackMs);
      expect(c.maxBoostDb, 0);
      expect(c.floorDb, -20);
      expect(c.outputDb, -12);
      expect(c.amounts, [1.5, -1, 0, 0]);
    });

    test('crossovers that the sliders cannot show fall back', () {
      const def = [120.0, 500.0, 3000.0];
      for (final bad in [
        <double>[],
        [500, 510],
        [10, 500],
        [100, 50000],
        List<double>.generate(8, (i) => 40.0 * (1 << i)),
      ]) {
        expect(
          PunchConfig.fromToml({'crossovers_hz': bad}).crossoversHz,
          def,
          reason: '$bad',
        );
      }
      // Exactly the sliders' gap is fine, and so is a single split.
      expect(
        PunchConfig.fromToml({
          'crossovers_hz': [100, 125, 156.25],
        }).crossoversHz,
        [100, 125, 156.25],
      );
      final one = PunchConfig.fromToml({
        'crossovers_hz': [200],
        'amounts': [1],
      });
      expect(one.crossoversHz, [200]);
      expect(one.amounts, [1, 0]);
    });

    test('every preset is already within range', () {
      kPunchPresets.forEach((name, p) {
        expect(
          PunchConfig.fromToml(p.toToml()).toNative(),
          p.toNative(),
          reason: name,
        );
      });
    });
  });
}
