import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:maian_native/maian_native.dart';

import '../player/punch.dart';
import '../ui/tokens.dart';
import 'settings_kit.dart';
import 'settings_page.dart';

/// Settings → Audio & DSP → Punch (experimental): the switch, presets, a
/// live meter, and every PunchProcessor parameter as a slider. Moves reach
/// the player as they happen and config.toml `[punch]` when the drag ends.
class PunchSection extends StatefulWidget {
  const PunchSection({super.key, required this.deps});

  final SettingsDeps deps;

  @override
  State<PunchSection> createState() => _PunchSectionState();
}

class _PunchSectionState extends State<PunchSection> {
  late PunchConfig _c = PunchConfig.fromToml(widget.deps.config.raw['punch']);

  void _live(PunchConfig c) {
    setState(() => _c = c);
    unawaited(applyPunch(c));
  }

  Future<void> _save() => widget.deps.config.update({'punch': _c.toToml()});

  void _set(PunchConfig c) {
    _live(c);
    unawaited(_save());
  }

  /// A hand edit: live now, saved on release, preset becomes Custom.
  void _edit(PunchConfig c) => _live(c.copyWith(preset: 'Custom'));

  static String _hz(double f) => f >= 1000
      ? '${(f / 1000).toStringAsFixed(f % 1000 == 0 ? 0 : 1)} kHz'
      : '${f.round()} Hz';

  String _bandLabel(int b) {
    final x = _c.crossoversHz;
    if (b == 0) return '< ${_hz(x.first)}';
    if (b == x.length) return '> ${_hz(x.last)}';
    return '${_hz(x[b - 1])}–${_hz(x[b])}';
  }

  @override
  Widget build(BuildContext context) {
    final on = _c.enabled;
    final presets = [...kPunchPresets.keys, 'Custom'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSection(
          header: 'Punch · Experimental',
          info:
              'Makes kicks and bass attacks hit harder. Each frequency band '
              'gets extra gain while it rises above its own recent level, so '
              'onsets and drops stand out; a limiter keeps it from clipping. '
              'Long memory reacts to sections, short memory to single hits. '
              'Negative amounts soften attacks instead.',
          children: [
            SettingsAnchor(
              id: 'audio.punch',
              child: SettingsTile.toggle(
                title: 'Enable Punch',
                value: on,
                onChanged: (v) => _set(_c.copyWith(enabled: v)),
              ),
            ),
            SettingsPickerTile<String>(
              title: 'Preset',
              value: presets.contains(_c.preset) ? _c.preset : 'Custom',
              options: [for (final p in presets) SettingsOption(p, p)],
              onChanged: (p) {
                if (p != 'Custom') _set(_c.withPreset(p));
              },
            ),
            if (on)
              SettingsCustomTile(
                child: _PunchMeter(
                  labels: [for (var b = 0; b < _c.bands; b++) _bandLabel(b)],
                  maxDb: _c.maxBoostDb,
                ),
              ),
          ],
        ),
        if (on) ...[
          const SizedBox(height: 26),
          SettingsSection(
            header: 'Punch · Band Amounts',
            info:
                'dB of extra gain per dB a band rises above its average. '
                'Negative values tame that band\'s attacks.',
            children: [
              for (var b = 0; b < _c.bands; b++)
                _slider(
                  _bandLabel(b),
                  _c.amounts[b],
                  'amounts',
                  (v) =>
                      _edit(_c.copyWith(amounts: List.of(_c.amounts)..[b] = v)),
                  step: 0.05,
                  format: (v) => '${v >= 0 ? '+' : ''}${v.toStringAsFixed(2)}×',
                ),
            ],
          ),
          const SizedBox(height: 26),
          SettingsSection(
            header: 'Punch · Timing',
            children: [
              _slider(
                'Attack',
                _c.attackMs,
                'attack_ms',
                (v) => _edit(_c.copyWith(attackMs: v)),
                log: true,
                format: _ms,
              ),
              _slider(
                'Release',
                _c.releaseMs,
                'release_ms',
                (v) => _edit(_c.copyWith(releaseMs: v)),
                log: true,
                format: _ms,
              ),
              _slider(
                'Memory',
                _c.memoryMs,
                'memory_ms',
                (v) => _edit(_c.copyWith(memoryMs: v)),
                log: true,
                format: _ms,
              ),
              _slider(
                'Smoothing',
                _c.smoothMs,
                'smooth_ms',
                (v) => _edit(_c.copyWith(smoothMs: v)),
                log: true,
                format: _ms,
              ),
            ],
          ),
          const SizedBox(height: 26),
          SettingsSection(
            header: 'Punch · Range & Output',
            children: [
              _slider(
                'Max boost',
                _c.maxBoostDb,
                'max_boost_db',
                (v) => _edit(_c.copyWith(maxBoostDb: v)),
                step: 0.5,
                format: _db,
              ),
              _slider(
                'Floor',
                _c.floorDb,
                'floor_db',
                (v) => _edit(_c.copyWith(floorDb: v)),
                step: 1,
                format: _db,
              ),
              _slider(
                'Output',
                _c.outputDb,
                'output_db',
                (v) => _edit(_c.copyWith(outputDb: v)),
                step: 0.5,
                format: _db,
              ),
              _slider(
                'Ceiling',
                _c.ceilingDb,
                'ceiling_db',
                (v) => _edit(_c.copyWith(ceilingDb: v)),
                step: 0.1,
                format: _db,
              ),
              _slider(
                'Limiter release',
                _c.limiterReleaseMs,
                'limiter_release_ms',
                (v) => _edit(_c.copyWith(limiterReleaseMs: v)),
                log: true,
                format: _ms,
              ),
            ],
          ),
          const SizedBox(height: 26),
          SettingsSection(
            header: 'Punch · Crossovers',
            info: 'Where the bands split. Each stays between its neighbours.',
            children: [
              for (var k = 0; k < _c.crossoversHz.length; k++)
                _slider(
                  'Split ${k + 1}',
                  _c.crossoversHz[k],
                  'crossovers_hz',
                  lo: k == 0
                      ? null
                      : _c.crossoversHz[k - 1] * kPunchCrossoverGap,
                  hi: k == _c.crossoversHz.length - 1
                      ? null
                      : _c.crossoversHz[k + 1] / kPunchCrossoverGap,
                  (v) => _edit(
                    _c.copyWith(
                      crossoversHz: List.of(_c.crossoversHz)..[k] = v,
                    ),
                  ),
                  log: true,
                  format: _hz,
                ),
            ],
          ),
          const SizedBox(height: 12),
          SettingsSection(
            children: [
              SettingsTile.action(
                title:
                    'Reset to ${kPunchPresets.containsKey(_c.preset) ? _c.preset : 'Punchy'}',
                onTap: () => _set(
                  _c.withPreset(
                    kPunchPresets.containsKey(_c.preset) ? _c.preset : 'Punchy',
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  static String _ms(double v) => v >= 1000
      ? '${(v / 1000).toStringAsFixed(2)} s'
      : '${v.toStringAsFixed(v < 10 ? 1 : 0)} ms';

  static String _db(double v) =>
      '${v > 0 ? '+' : ''}${v.toStringAsFixed(1)} dB';

  /// One parameter: label, slider (linear in [step]s, or logarithmic), value.
  /// The range is [kPunchRanges]' for [key], narrowed by [lo] / [hi].
  Widget _slider(
    String label,
    double value,
    String key,
    ValueChanged<double> onChanged, {
    double? lo,
    double? hi,
    double? step,
    bool log = false,
    required String Function(double) format,
  }) {
    final accent = Theme.of(context).colorScheme.primary;
    final (rMin, rMax) = kPunchRanges[key]!;
    final min = math.max(rMin, lo ?? rMin);
    final max = math.min(rMax, hi ?? rMax);
    // No room to move (only a hand-edited config gets here): shown, fixed.
    final room = max > min;
    double toPos(double v) => log
        ? (math.log(v) - math.log(min)) / (math.log(max) - math.log(min))
        : (v - min) / (max - min);
    double fromPos(double p) {
      var v = log
          ? math.exp(math.log(min) + p * (math.log(max) - math.log(min)))
          : min + p * (max - min);
      if (step != null) v = (v / step).round() * step;
      if (log) v = double.parse(v.toStringAsPrecision(3));
      return v.clamp(min, max).toDouble();
    }

    return SettingsCustomTile(
      padding: const EdgeInsets.symmetric(
        horizontal: SettingsStyle.hPad,
        vertical: 4,
      ),
      child: Row(
        children: [
          SizedBox(
            width: 104,
            child: Text(
              label,
              style: SettingsStyle.title(context).copyWith(fontSize: 13),
            ),
          ),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: accent,
                inactiveTrackColor: context.tones.surfaceElevated,
                thumbColor: context.tones.text,
                trackHeight: 3,
              ),
              child: Slider(
                value: room
                    ? toPos(value.clamp(min, max).toDouble()).clamp(0.0, 1.0)
                    : 0.0,
                onChanged: room ? (p) => onChanged(fromPos(p)) : null,
                onChangeEnd: (_) => unawaited(_save()),
              ),
            ),
          ),
          SizedBox(
            width: 72,
            child: Text(
              format(value),
              textAlign: TextAlign.right,
              style: TextStyle(
                color: context.tones.dim,
                fontSize: 12,
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Each band's gain right now, and the limiter's reduction: polled from
/// the Kotlin ten times a second while shown.
class _PunchMeter extends StatefulWidget {
  const _PunchMeter({required this.labels, required this.maxDb});

  final List<String> labels;
  final double maxDb;

  @override
  State<_PunchMeter> createState() => _PunchMeterState();
}

class _PunchMeterState extends State<_PunchMeter> {
  Timer? _timer;
  List<double> _bands = const [];
  double _limiter = 0;
  bool _active = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 100), (_) async {
      final m = await MaianNative.punchMeter();
      if (!mounted || m == null) return;
      setState(() {
        _bands = m.bands;
        _limiter = m.limiterDb;
        _active = m.active;
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final range = math.max(widget.maxDb, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 64,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var b = 0; b < widget.labels.length; b++)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: _bar(
                      b < _bands.length ? _bands[b] : 0,
                      range,
                      accent,
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            for (final l in widget.labels)
              Expanded(
                child: Text(
                  l,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: context.tones.dim, fontSize: 10),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          !_active
              ? 'Idle: start playback to see it work.'
              : 'Limiter ${_limiter < -0.05 ? '${_limiter.toStringAsFixed(1)} dB' : 'idle'}',
          style: SettingsStyle.subtitle(context),
        ),
      ],
    );
  }

  /// A bar from the centre line: up for boost, down for cut.
  Widget _bar(double db, double range, Color accent) => LayoutBuilder(
    builder: (context, box) {
      final half = box.maxHeight / 2;
      final h = (db.abs() / range).clamp(0.0, 1.0) * half;
      return Stack(
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: half - 0.5,
            child: Container(height: 1, color: context.tones.edge),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: db >= 0 ? half - h : half,
            height: h,
            child: Container(
              decoration: BoxDecoration(
                color: db >= 0 ? accent : context.warning,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
        ],
      );
    },
  );
}
