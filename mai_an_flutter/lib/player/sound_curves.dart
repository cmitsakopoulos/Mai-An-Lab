/// The maths behind Settings → Audio & DSP's graph and its Compare button:
/// what Punch's bands do across the spectrum, and how loud a setting is.
library;

import 'dart:math' as math;

import 'package:maian_native/maian_native.dart' show PunchMeter;

import 'dsp.dart';
import 'punch.dart';

/// How far a band of amount 1 rises on the graph: what a typical hit, 8 dB
/// above the band's recent level, gets.
const kPunchReachDb = 8.0;

/// What Punch adds to band [b] on a typical hit (dB; negative for a tamed
/// band), never past the most it may add.
double punchReachDb(PunchConfig c, int b) =>
    (c.amounts[b] * kPunchReachDb).clamp(-c.maxBoostDb, c.maxBoostDb);

/// Each band's share of the sound at [hz]: the splits' 24 dB/octave slopes,
/// which add up to 1 everywhere (PunchProcessor.kt).
List<double> punchBandShares(List<double> crossoversHz, double hz) {
  final out = <double>[];
  var rest = 1.0;
  for (final fc in crossoversHz) {
    final low = 1 / (1 + math.pow(hz / fc, 4));
    out.add(rest * low);
    rest *= 1 - low;
  }
  return out..add(rest);
}

/// The gain (dB) at a frequency whose bands have [shares], with the bands at
/// [gainsDb]. Missing gains count as 0.
double punchGainAt(List<double> shares, List<double> gainsDb) {
  var sum = 0.0;
  for (var b = 0; b < shares.length; b++) {
    final g = b < gainsDb.length ? gainsDb[b] : 0.0;
    sum += shares[b] * math.pow(10, g / 20);
  }
  return 20 * math.log(math.max(sum, 1e-6)) / math.ln10;
}

/// How much a frequency counts towards loudness (power, 1 at 1 kHz):
/// broadcast metering's curve, less bass and a little more treble.
double loudnessWeight(double hz) {
  final low = hz * hz / (hz * hz + 38.0 * 38.0);
  final high = hz * hz / (hz * hz + 1700.0 * 1700.0);
  return low * low * (1 + 1.5 * high * high);
}

/// How much louder the EQ makes music (dB): the bands weighted as they are
/// heard, taking a song to have equal power in every octave.
double eqLoudnessDb(List<double> bands) {
  var before = 0.0, after = 0.0;
  for (var i = 0; i < kEqBands; i++) {
    final w = loudnessWeight(kEqCentresHz[i]);
    before += w;
    after += w * math.pow(10, bands[i] / 10);
  }
  return 10 * math.log(after / before) / math.ln10;
}

/// How much louder Punch makes what is playing (dB), from its meter: the
/// last few seconds, so Compare can play the plain song just as loud.
class PunchLoudness {
  double _before = 0, _after = 0;

  /// Each reading's weight against the ones before: about 5 s at the
  /// graph's rate.
  static const _keep = 0.99;

  void add(PunchMeter m, PunchConfig c) {
    if (!m.active || m.levels.length != c.bands) return;
    final after = c.outputDb + m.headroomDb + m.limiterDb;
    var i = 0.0, o = 0.0;
    for (var b = 0; b < c.bands; b++) {
      final lo = b == 0 ? 40.0 : c.crossoversHz[b - 1];
      final hi = b == c.bands - 1 ? 12000.0 : c.crossoversHz[b];
      final p =
          loudnessWeight(math.sqrt(lo * math.max(hi, lo))) *
          math.pow(10, m.levels[b] / 10);
      i += p;
      o += p * math.pow(10, (m.bands[b] + after) / 10);
    }
    if (i < 1e-8) return; // Silence says nothing.
    _before = _before * _keep + i;
    _after = _after * _keep + o;
  }

  void clear() => _before = _after = 0;

  /// 0 before anything was heard.
  double get db =>
      _before <= 0 ? 0 : 10 * math.log(_after / _before) / math.ln10;
}
