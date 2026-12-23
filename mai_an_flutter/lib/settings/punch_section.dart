import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../player/punch.dart';
import '../ui/tokens.dart';
import 'settings_kit.dart';

/// Settings → Audio & DSP → Punch fine tuning: everything PunchProcessor
/// takes that the graph doesn't show, each with what it does. [onChanged] as
/// a slider moves, [onEnd] when it is let go.
class PunchTuning extends StatelessWidget {
  const PunchTuning({
    super.key,
    required this.config,
    required this.onChanged,
    required this.onEnd,
  });

  final PunchConfig config;
  final ValueChanged<PunchConfig> onChanged;
  final VoidCallback onEnd;

  static String _ms(double v) => v >= 1000
      ? '${(v / 1000).toStringAsFixed(2)} s'
      : '${v.toStringAsFixed(v < 10 ? 1 : 0)} ms';

  static String _db(double v) =>
      '${v > 0 ? '+' : ''}${v.toStringAsFixed(1)} dB';

  @override
  Widget build(BuildContext context) {
    final c = config;
    final rows = <Widget>[
      _Tune(
        'Most boost',
        'The furthest a hit is lifted',
        c.maxBoostDb,
        'max_boost_db',
        step: 0.5,
        format: _db,
        set: (v) => c.copyWith(maxBoostDb: v),
        tuning: this,
      ),
      // The iPhone's engine doesn't have these two yet.
      if (!Platform.isIOS) ...[
        _Tune(
          'Headroom',
          'How far a loud song may be turned down to make room for its hits',
          c.headroomDb,
          'headroom_db',
          step: 0.5,
          format: (v) => v == 0 ? 'Off' : '${v.toStringAsFixed(1)} dB',
          set: (v) => c.copyWith(headroomDb: v),
          tuning: this,
        ),
        _Tune(
          'Between hits',
          'How far a boosted band dips between hits, so they stand out more',
          c.ease,
          'ease',
          step: 0.05,
          format: (v) => v == 0 ? 'Off' : '${(v * 100).round()}%',
          set: (v) => c.copyWith(ease: v),
          tuning: this,
        ),
      ],
      _Tune(
        'Memory',
        'What a hit is measured against: short for single hits, long for '
            'whole sections',
        c.memoryMs,
        'memory_ms',
        format: _ms,
        set: (v) => c.copyWith(memoryMs: v),
        tuning: this,
      ),
      _Tune(
        'Attack',
        'How fast a rise counts as a hit',
        c.attackMs,
        'attack_ms',
        format: _ms,
        set: (v) => c.copyWith(attackMs: v),
        tuning: this,
      ),
      _Tune(
        'Release',
        'How long the lift lasts after a hit',
        c.releaseMs,
        'release_ms',
        format: _ms,
        set: (v) => c.copyWith(releaseMs: v),
        tuning: this,
      ),
      _Tune(
        'Smoothing',
        'How gently the gain moves; too short can sound rough in the bass',
        c.smoothMs,
        'smooth_ms',
        format: _ms,
        set: (v) => c.copyWith(smoothMs: v),
        tuning: this,
      ),
      _Tune(
        'Floor',
        'Anything quieter than this is left alone',
        c.floorDb,
        'floor_db',
        step: 1,
        format: _db,
        set: (v) => c.copyWith(floorDb: v),
        tuning: this,
      ),
      _Tune(
        'Output',
        'Louder or quieter overall',
        c.outputDb,
        'output_db',
        step: 0.5,
        format: _db,
        set: (v) => c.copyWith(outputDb: v),
        tuning: this,
      ),
      _Tune(
        'Ceiling',
        'The limiter lets nothing past this',
        c.ceilingDb,
        'ceiling_db',
        step: 0.1,
        format: _db,
        set: (v) => c.copyWith(ceilingDb: v),
        tuning: this,
      ),
      _Tune(
        'Limiter release',
        'How fast the limiter lets go',
        c.limiterReleaseMs,
        'limiter_release_ms',
        format: _ms,
        set: (v) => c.copyWith(limiterReleaseMs: v),
        tuning: this,
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, r) in rows.indexed) ...[
          if (i > 0)
            Divider(
              height: 0.5,
              thickness: 0.5,
              indent: SettingsStyle.hPad,
              color: context.tones.borderSubtle,
            ),
          r,
        ],
      ],
    );
  }
}

/// One number: linear in [step]s, or logarithmic without one. The range is
/// [kPunchRanges]' for [range].
class _Tune extends StatelessWidget {
  const _Tune(
    this.title,
    this.what,
    this.value,
    this.range, {
    required this.format,
    required this.set,
    required this.tuning,
    this.step,
  });

  final String title, what, range;
  final double value;
  final double? step;
  final String Function(double) format;
  final PunchConfig Function(double) set;
  final PunchTuning tuning;

  @override
  Widget build(BuildContext context) {
    final (min, max) = kPunchRanges[range]!;
    final s = step;
    double toPos(double v) => s == null
        ? math.log(v / min) / math.log(max / min)
        : (v - min) / (max - min);
    double fromPos(double p) => s == null
        ? double.parse(
            (min * math.pow(max / min, p)).toStringAsPrecision(3),
          ).clamp(min, max).toDouble()
        // Rounded again, or 0.1 steps come out as 0.30000000000000004.
        : double.parse(
            (((min + p * (max - min)) / s).round() * s).toStringAsFixed(3),
          ).clamp(min, max).toDouble();
    return SettingsSliderTile(
      title: title,
      subtitle: what,
      value: toPos(value.clamp(min, max)).clamp(0.0, 1.0),
      valueLabel: format(value),
      onChanged: (p) {
        final v = fromPos(p);
        if (v != value) tuning.onChanged(set(v));
      },
      onChangeEnd: (_) => tuning.onEnd(),
    );
  }
}
