import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/app_config.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/dsp.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';

import 'fake_backend.dart';

void expectBands(List<double> got, List<double> want) {
  expect(got.length, want.length);
  for (var i = 0; i < want.length; i++) {
    expect(got[i], closeTo(want[i], 1e-9), reason: 'band $i');
  }
}

void main() {
  test('the active preset: built-in, custom, unknown, and off', () {
    expectBands(
      baseEq(const DspConfig(equalizerEnabled: true, activePreset: 'Rock')),
      kEqPresets['Rock']!,
    );
    final custom = DspConfig.fromToml({
      'equalizer_enabled': true,
      'active_preset': 'My Custom Setup',
      'custom_presets': {
        'My Custom Setup': [1, 2.0, 3, 4, 5],
      },
    });
    // Five gains are Flet's bands, resampled onto the ten.
    expectBands(baseEq(custom), [
      1,
      1.001757312899959,
      1.5691263034669738,
      2.0105805526735567,
      2.596358196487275,
      3.01346355556172,
      3.608127046161019,
      4.0171212595420025,
      4.6305633008556555,
      5,
    ]);
    final flat = List.filled(10, 0.0);
    expectBands(
      baseEq(const DspConfig(equalizerEnabled: true, activePreset: 'Custom')),
      flat,
    );
    expectBands(baseEq(const DspConfig(activePreset: 'Rock')), flat);
  });

  group('10-band EQ', () {
    test('Flet\'s five-band presets resample to the stored ten', () {
      const legacy = {
        'Rock': [4.0, 2.0, -2.0, 2.0, 4.0],
        'Pop': [2.0, 3.0, 1.0, -1.0, 2.0],
        'Jazz': [3.0, 2.0, 1.0, 2.0, 3.0],
        'Classical': [3.0, 2.0, -1.0, 2.0, 3.0],
        'Electronic': [4.0, 2.0, 0.0, 2.0, 3.0],
        'Bass Booster': [5.0, 3.0, 0.0, 0.0, 0.0],
        'Vocal Booster': [-2.0, -1.0, 3.0, 2.0, -1.0],
      };
      legacy.forEach((name, five) {
        final ten = eqToBands(five);
        for (var i = 0; i < kEqBands; i++) {
          expect(ten[i], closeTo(kEqPresets[name]![i], 0.051), reason: name);
        }
      });
    });

    test('ten gains pass through; other lengths pad flat', () {
      final ten = [for (var i = 0; i < 10; i++) i.toDouble()];
      expect(eqToBands(ten), ten);
      expect(eqToBands([1, 2]), [1, 2, 0, 0, 0, 0, 0, 0, 0, 0]);
    });

    test('the curve meets each band and holds past the ends', () {
      final g = kEqPresets['Rock']!;
      for (var i = 0; i < kEqBands; i++) {
        expect(
          eqCurveAt(kEqCentresHz, g, kEqCentresHz[i]),
          closeTo(g[i], 1e-9),
        );
      }
      expect(eqCurveAt(kEqCentresHz, g, 10), g.first);
      expect(eqCurveAt(kEqCentresHz, g, 20000), g.last);
      // Halfway (log) between two bands: the midpoint gain.
      expect(
        eqCurveAt(kEqCentresHz, [
          0,
          0,
          0,
          0,
          0,
          6,
          0,
          0,
          0,
          0,
        ], 1000 * 1.4142135623730951),
        closeTo(3, 1e-9),
      );
    });

    test('the filter: third-octave bands rising to past Nyquist', () {
      expect(kEqFilterCutoffsHz.length, 31);
      for (var i = 1; i < kEqFilterCutoffsHz.length; i++) {
        expect(kEqFilterCutoffsHz[i], greaterThan(kEqFilterCutoffsHz[i - 1]));
      }
      expect(kEqFilterCutoffsHz.first, closeTo(22.1, 0.1));
      expect(kEqFilterCutoffsHz.last, 24000);
      final g = [for (var i = 0; i < 10; i++) i.toDouble()];
      final filter = eqFilterGains(g);
      expect(filter.length, kEqFilterCutoffsHz.length);
      // 1 kHz is filter band 17 and EQ band 5.
      expect(filter[17], closeTo(5, 1e-9));
    });
  });

  group('config.toml', () {
    test('[dsp] and [haptics] parse', () {
      final c = AppConfig.parse('''
[dsp]
equalizer_enabled = true
dynamism_enabled = true
active_preset = "Jazz"

[haptics]
haptic_feedback_enabled = true
long_press_intensity = "light"
swipe_queue_intensity = "none"
''');
      expect(c.dsp.equalizerEnabled, isTrue);
      expect(c.dsp.activePreset, 'Jazz');
      // 5.3: a stored intensity only counts when it is none.
      expect(c.haptics.patternFor('long_press')?.id, 'thud');
      expect(c.haptics.patternFor('swipe_queue'), isNull);
      expect(c.haptics.patternFor('route_take')?.id, 'click');
      expect(c.haptics.patternFor('unknown_action')?.id, 'click');
    });

    test('[haptics] patterns and strength', () {
      final c = HapticsConfig.fromToml({
        'long_press_pattern': 'heartbeat',
        'swipe_queue_pattern': 'none',
        'swipe_queue_intensity': 'heavy',
        'select_pattern': 'bogus',
        'strength': 0.05,
      });
      expect(c.patternFor('long_press')?.id, 'heartbeat');
      expect(c.patternFor('swipe_queue'), isNull);
      expect(c.patternFor('select')?.id, 'tick');
      expect(c.strength, HapticsConfig.minStrength);

      // The road took over the song map's two settings.
      final old = HapticsConfig.fromToml({
        'network_tap_pattern': 'thud',
        'network_walk_pattern': 'none',
      });
      expect(old.patternFor('route_take')?.id, 'thud');
      expect(old.patternFor('route_pick'), isNull);
      final now = HapticsConfig.fromToml({
        'network_tap_pattern': 'thud',
        'route_take_pattern': 'rise',
      });
      expect(now.patternFor('route_take')?.id, 'rise');
      expect(HapticsConfig.fromToml({'strength': 'x'}).strength, 1);
      // Every default is a real pattern.
      for (final (k, _, _, def) in HapticsConfig.actions) {
        expect(HapticPattern.byId(def), isNotNull, reason: k);
      }
    });

    test('haptics off silences everything; absent tables are defaults', () {
      expect(
        HapticsConfig.fromToml({
          'haptic_feedback_enabled': false,
        }).patternFor('long_press'),
        isNull,
      );
      final c = AppConfig.parse('[general]\nlibrary_sort = "artist"\n');
      expect(c.haptics.patternFor('long_press')?.id, 'thud');
    });
  });

  test('the player reads the EQ again as each song starts', () async {
    final dir = Directory.systemTemp.createTempSync('mai_an_dsp');
    final backend = FakeBackend();
    var cfg = const DspConfig(equalizerEnabled: true, activePreset: 'Rock');
    final c = PlayerController(
      backend: backend,
      store: QueueStore(dir.path),
      prefs: Prefs(dir.path),
      libraryTracks: () async => const [],
      dspConfig: () async => cfg,
    );
    await c.init();
    Track t(String name) => Track(
      id: name.hashCode,
      path: '/m/$name.mp3',
      title: name,
      artist: 'X',
      album: 'Y',
      duration: 100,
      format: 'mp3',
    );
    final list = [t('a'), t('b'), t('c')];
    await c.playTrack(list[0], context: list);
    await c.settled;
    await Future<void>.delayed(Duration.zero);
    expectBands(backend.eq, kEqPresets['Rock']!);

    cfg = const DspConfig(equalizerEnabled: true, activePreset: 'Pop');
    c.next();
    await c.settled;
    await Future<void>.delayed(Duration.zero);
    expectBands(backend.eq, kEqPresets['Pop']!);

    // The player moving on by itself too.
    cfg = const DspConfig();
    backend.advance();
    await Future<void>.delayed(Duration.zero);
    expectBands(backend.eq, List.filled(10, 0));

    await c.flush();
    c.dispose();
    dir.deleteSync(recursive: true);
  });
}
