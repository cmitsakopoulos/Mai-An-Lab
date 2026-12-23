/// The equalizer: its settings, presets and curve. Port of the EQ half of
/// utils/audio_engine.py `reapply_dsp`.
library;

import 'dart:math' as math;

/// The `[dsp]` table of config.toml (written by Flet's Settings → Sound).
class DspConfig {
  const DspConfig({
    this.equalizerEnabled = false,
    this.autoAnalyse = true,
    this.activePreset = 'Flat',
    this.customPresets = const {},
  });

  final bool equalizerEnabled;
  final bool autoAnalyse;
  final String activePreset;
  final Map<String, List<double>> customPresets;

  /// `bool(dsp.get(...))` and friends, from the parsed TOML table.
  static DspConfig fromToml(Object? table) {
    if (table is! Map) return const DspConfig();
    final custom = <String, List<double>>{};
    final raw = table['custom_presets'];
    if (raw is Map) {
      raw.forEach((name, gains) {
        if (gains is List && gains.every((g) => g is num)) {
          custom['$name'] = [for (final g in gains) (g as num).toDouble()];
        }
      });
    }
    final preset = table['active_preset'];
    return DspConfig(
      equalizerEnabled: _truthy(table['equalizer_enabled']),
      autoAnalyse: table.containsKey('auto_analyse')
          ? _truthy(table['auto_analyse'])
          : true,
      activePreset: preset is String ? preset : 'Flat',
      customPresets: custom,
    );
  }

  static bool _truthy(Object? v) => switch (v) {
    null => false,
    bool b => b,
    num n => n != 0,
    String s => s.isNotEmpty,
    _ => true,
  };
}

/// The graphic EQ: ten octave bands (ISO centres, Hz). Played through
/// Android's DynamicsProcessing, which takes any band layout, instead of
/// the stock Equalizer's five device-chosen bands.
const kEqCentresHz = <double>[
  31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000, //
];
const kEqBands = 10;
const kEqMinDb = -12.0;
const kEqMaxDb = 12.0;
const _flat = [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];

/// Where Flet's five bands sat (Android's stock Equalizer): presets saved
/// with five gains are read through these.
const kLegacyCentresHz = <double>[60, 230, 910, 3600, 14000];

/// Flet's five-band presets resampled to [kEqCentresHz] ([eqToBands]), so
/// each sounds as it did.
const kEqPresets = <String, List<double>>{
  'Flat': _flat,
  'Rock': [4.0, 4.0, 2.9, 2.0, -0.4, -1.9, 0.4, 2.0, 3.3, 4.0],
  'Pop': [2.0, 2.0, 2.6, 3.0, 1.8, 1.0, -0.2, -0.9, 0.9, 2.0],
  'Jazz': [3.0, 3.0, 2.4, 2.0, 1.4, 1.0, 1.6, 2.0, 2.6, 3.0],
  'Classical': [3.0, 3.0, 2.4, 2.0, 0.2, -1.0, 0.8, 2.0, 2.6, 3.0],
  'Electronic': [4.0, 4.0, 2.9, 2.0, 0.8, 0.0, 1.2, 2.0, 2.6, 3.0],
  'Bass Booster': [5.0, 5.0, 3.9, 3.0, 1.2, 0.0, 0.0, 0.0, 0.0, 0.0],
  'Vocal Booster': [-2.0, -2.0, -1.4, -1.0, 1.4, 3.0, 2.4, 1.9, 0.1, -1.0],
};

/// The EQ curve's gain at [hz]: smoothstep between neighbouring bands on a
/// log-frequency axis (flat-topped at each band, like the drawn curve),
/// held level past the outer bands.
double eqCurveAt(List<double> centresHz, List<double> gains, double hz) {
  final n = math.min(centresHz.length, gains.length);
  if (n == 0) return 0;
  if (hz <= centresHz.first) return gains.first;
  if (hz >= centresHz[n - 1]) return gains[n - 1];
  for (var i = 0; i < n - 1; i++) {
    if (hz <= centresHz[i + 1]) {
      final u =
          (math.log(hz) - math.log(centresHz[i])) /
          (math.log(centresHz[i + 1]) - math.log(centresHz[i]));
      final s = u * u * (3 - 2 * u);
      return gains[i] + (gains[i + 1] - gains[i]) * s;
    }
  }
  return gains[n - 1];
}

/// A stored preset as [kEqBands] gains. Five gains are Flet's bands
/// ([kLegacyCentresHz]), resampled; any other length is read band by band
/// (missing ones flat).
List<double> eqToBands(List<double> gains) {
  if (gains.length == kLegacyCentresHz.length) {
    return [
      for (final hz in kEqCentresHz) eqCurveAt(kLegacyCentresHz, gains, hz),
    ];
  }
  return [for (var i = 0; i < kEqBands; i++) i < gains.length ? gains[i] : 0.0];
}

/// The filter the player runs: third-octave bands from 20 Hz up, each
/// given the curve's gain at its centre, so what plays follows the smooth
/// curve rather than ten steps. Each band covers frequencies up to its
/// cutoff (DynamicsProcessing's EqBand); the last runs past Nyquist.
final List<double> kEqFilterCutoffsHz = [
  for (var k = -17; k <= 13; k++)
    k == 13 ? 24000.0 : 1000.0 * math.pow(2, (k + 0.5) / 3),
];

List<double> eqFilterGains(List<double> bands) => [
  for (var k = -17; k <= 13; k++)
    eqCurveAt(kEqCentresHz, bands, 1000.0 * math.pow(2, k / 3)),
];

/// The base EQ: the active preset's gains when the EQ is on, else flat.
List<double> baseEq(DspConfig cfg) {
  if (!cfg.equalizerEnabled) return _flat;
  return eqPresetBands(cfg.activePreset, cfg.customPresets);
}

/// The named preset (built-in, else custom) as [kEqBands] gains; flat when
/// there is none.
List<double> eqPresetBands(String name, Map<String, List<double>> custom) {
  final gains = kEqPresets[name] ?? custom[name];
  if (gains == null || gains.isEmpty) return _flat;
  return eqToBands(gains);
}
