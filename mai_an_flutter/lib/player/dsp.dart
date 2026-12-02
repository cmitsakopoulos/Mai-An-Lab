/// Per-track sound settings: the EQ preset and "Dynamism" (a loudness boost
/// and EQ contour scaled by the track's own energy). Port of
/// utils/audio_engine.py `reapply_dsp`, `_compute_dynamism_scaler` and
/// `apply_combined_dsp`, which the Flet engine runs on every track change.
library;

import 'dart:math' as math;

/// The `[dsp]` table of config.toml (written by Flet's Settings → Sound).
class DspConfig {
  const DspConfig({
    this.equalizerEnabled = false,
    this.dynamismEnabled = false,
    this.autoAnalyse = true,
    this.activePreset = 'Flat',
    this.customPresets = const {},
  });

  final bool equalizerEnabled;
  final bool dynamismEnabled;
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
      dynamismEnabled: _truthy(table['dynamism_enabled']),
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

/// The audio features `reapply_dsp` reads (play_counts columns).
typedef DspFeatures = ({
  double? energy,
  double? beatStrength,
  double? spectralContrast,
});

/// What the player applies: the loudness boost (dB, as sent to
/// `set_loudness_boost`; the handler clamps to ≥ 0) and the [kEqBands] EQ
/// band gains.
typedef DspSettings = ({double boostDb, List<double> bands});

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

/// The EQ contour Dynamism applies (scaled by the score) when the manual EQ
/// is off: Flet's [3, 1.5, 0, 1, 2.5] resampled.
const _dynContour = [3.0, 3.0, 2.1, 1.5, 0.6, 0.0, 0.6, 1.0, 1.9, 2.5];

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

/// Nothing applied: what Flet sets with no current track, or on any failure.
const DspSettings kNeutralDsp = (boostDb: 0.0, bands: _flat);

/// `_compute_dynamism_scaler`: a per-track score in [0, 1], rounded to 2 dp.
double dynamismScaler(double? energy, double? beat, double? contrast) {
  final e = energy ?? 0.5;
  final b = beat ?? 0.5;
  final c = contrast ?? 0.3;
  final normContrast = ((c - 0.2) / 0.2).clamp(0.0, 1.0);
  final score = (0.4 * e + 0.3 * b + 0.3 * normContrast).clamp(0.0, 1.0);
  return pyRound2(score);
}

/// Python's `round(x, 2)`: correctly rounded on the exact binary value, ties
/// to even. `toStringAsFixed` is also exact but breaks ties away from zero;
/// an exact tie needs x·200 odd, which in [0, 1] means x is a multiple of
/// 1/8 (0.125, 0.375, …), tested exactly via x·8 (a power-of-two scale).
double pyRound2(double x) {
  final x8 = x * 8;
  if (x8 == x8.roundToDouble() && (x * 200).round().isOdd) {
    final lo = (x * 100).floor();
    return (lo.isEven ? lo : lo + 1) / 100;
  }
  return double.parse(x.toStringAsFixed(2));
}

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

/// True when [features] is enough to score the track: `reapply_dsp` needs
/// energy and beat strength (contrast falls back to 0.3).
bool hasDspFeatures(DspFeatures? f) =>
    f != null && f.energy != null && f.beatStrength != null;

/// `reapply_dsp` for one track. [features] null = the track has no
/// play_counts row (Flet then applies the base EQ with no boost).
DspSettings computeDsp(DspConfig cfg, DspFeatures? features) {
  final base = baseEq(cfg);
  if (!cfg.dynamismEnabled || features == null) {
    return (boostDb: 0.0, bands: base);
  }
  final score = dynamismScaler(
    features.energy,
    features.beatStrength,
    features.spectralContrast,
  );
  final boost = 1.0 + 3.0 * score;
  // Manual EQ has exclusive control of the bands; otherwise Dynamism shapes
  // them.
  final bands = cfg.equalizerEnabled
      ? base
      : [for (final g in _dynContour) score * g];
  return (boostDb: boost, bands: bands);
}
