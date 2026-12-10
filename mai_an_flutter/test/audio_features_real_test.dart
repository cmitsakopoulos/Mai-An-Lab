import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/analysis/audio_features.dart';

import 'audio_features_test.dart' show expectFeatures;
import 'support/flet_reference.dart';

/// Compare Flet's own ffmpeg decode and Python features on real recordings.
void main() {
  final cache = preparedFletPath('dsp') ?? 'tool/.dsp_cache';
  final manifest = File('$cache/manifest.json');
  if (preparedFletPath('dsp') == null && !manifest.existsSync()) {
    test(
      'real-audio DSP parity',
      () {},
      skip: 'run tool/prepare_flet_reference.py first',
    );
    return;
  }
  final entries = (jsonDecode(manifest.readAsStringSync()) as List)
      .cast<Map<String, Object?>>();
  if (entries.isEmpty) {
    throw StateError('The DSP export contains no recordings');
  }
  for (final (i, e) in entries.indexed) {
    final pcm = File('$cache/${e['pcm']}');
    test('real recording ${i + 1}', () {
      final sw = Stopwatch()..start();
      final f = extractFeaturesFromPcmBytes(
        pcm.readAsBytesSync(),
        e['sample_rate']! as int,
      );
      final want = e['features']! as Map<String, Object?>;
      var worst = 0.0;
      void track(double got, Object? w) {
        final d = (got - (w! as num)).abs() / math.max(1, (w as num).abs());
        if (d > worst) worst = d;
      }

      for (final (k, v) in [
        ('energy', f.energy),
        ('brightness', f.brightness),
        ('rolloff', f.rolloff),
        ('beat_strength', f.beatStrength),
        ('spectral_flatness', f.spectralFlatness),
        ('spectral_contrast', f.spectralContrast),
      ]) {
        track(v, want[k]);
      }
      for (final (k, v) in [
        ('mfcc_mean', f.mfccMean),
        ('mfcc_std', f.mfccStd),
        ('chroma', f.chroma),
        ('rhythm', f.rhythm),
      ]) {
        final w = want[k]! as List;
        for (var i = 0; i < v.length; i++) {
          track(v[i], w[i]);
        }
      }
      // ignore: avoid_print
      print(
        'Recording ${i + 1}: ${sw.elapsedMilliseconds} ms, worst rel Δ '
        '${worst.toStringAsExponential(2)}',
      );
      expectFeatures('recording ${i + 1}', f, want);
    }, timeout: const Timeout(Duration(minutes: 2)));
  }
}
