// The demo phone's equalizer and Punch (`dsp.*`), with a made-up beat for
// the meter. Shapes and numbers follow the phone's
// `mai_an_flutter/lib/sync/dsp_rpc.dart` and `lib/player/punch.dart`.
import 'dart:async';
import 'dart:math';

typedef _Json = Map<String, Object?>;

class DemoSound {
  /// `DEMO_OLD_SOUND=1`: a phone from before own Punch presets, Headroom
  /// and Between hits.
  DemoSound({this.old = false});

  final bool old;

  static const can = {
    'dsp.state': 1,
    'dsp.set': 1,
    'dsp.preset': 1,
    'dsp.meter_sub': 1,
  };

  static const _eqPresets = <String, List<double>>{
    'Flat': [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    'Rock': [4.0, 4.0, 2.9, 2.0, -0.4, -1.9, 0.4, 2.0, 3.3, 4.0],
    'Jazz': [3.0, 3.0, 2.4, 2.0, 1.4, 1.0, 1.6, 2.0, 2.6, 3.0],
    'Bass Booster': [5.0, 5.0, 3.9, 3.0, 1.2, 0.0, 0.0, 0.0, 0.0, 0.0],
  };
  static const _punchBase = <String, Object>{
    'crossovers_hz': [120.0, 500.0, 3000.0],
    'amounts': [0.6, 0.3, 0.1, 0.0],
    'attack_ms': 5.0,
    'release_ms': 80.0,
    'memory_ms': 400.0,
    'max_boost_db': 8.0,
    'floor_db': -50.0,
    'smooth_ms': 4.0,
    'output_db': -1.0,
    'ceiling_db': -0.3,
    'limiter_release_ms': 80.0,
    'headroom_db': 3.0,
    'ease': 0.0,
  };
  static const _punchPresets = <String, Map<String, Object>>{
    'Subtle': {
      'amounts': [0.35, 0.15, 0.05, 0.0],
    },
    'Punchy': {},
    'Heavy': {
      'amounts': [0.9, 0.5, 0.2, 0.05],
      'max_boost_db': 12.0,
    },
    'Drop': {
      'amounts': [0.7, 0.2, 0.0, 0.0],
      'memory_ms': 2500.0,
      'ease': 0.5,
    },
    'Tame': {
      'amounts': [-0.4, -0.25, -0.15, -0.1],
      'output_db': 0.0,
    },
  };

  final _Json _eq = {
    'enabled': true,
    'activePreset': 'Rock',
    'gains': [..._eqPresets['Rock']!],
  };
  final Map<String, List<Object?>> _ownEq = {
    'Car': [3, 4, 3, 1, 0, -1, 0, 1, 2, 2],
  };
  late final _Json _punch = {
    'enabled': true,
    'preset': 'Punchy',
    ..._punchBase,
  };
  final Map<String, _Json> _ownPunch = {};
  bool _autoAnalyse = true;
  final _beats = <String, Timer>{};

  _Json state() => {
    'rev': 1,
    'eq': {
      ..._eq,
      'presetType': _eqPresets.containsKey(_eq['activePreset'])
          ? 'system'
          : 'custom',
      'centresHz': [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000],
      'minDb': -12,
      'maxDb': 12,
      'systemPresetOrder': [..._eqPresets.keys],
      'customPresets': _ownEq,
    },
    'dynamism': {
      'enabled': false,
      'available': false,
      'autoAnalyse': _autoAnalyse,
    },
    'punch': {
      for (final e in _punch.entries)
        if (!old || e.key != 'headroom_db' && e.key != 'ease') e.key: e.value,
      'presets': [..._punchPresets.keys],
      if (!old) 'customPresets': _ownPunch,
      'ranges': {
        'amounts': [-1, 1.5],
        'attack_ms': [0.5, 50],
        'release_ms': [5, 500],
        'memory_ms': [50, 5000],
        'smooth_ms': [0.5, 30],
        'max_boost_db': [0, 15],
        'floor_db': [-80, -20],
        'output_db': [-12, 3],
        'ceiling_db': [-6, 0],
        'limiter_release_ms': [10, 500],
        'headroom_db': [0, 6],
        'ease': [0, 1],
        'crossovers_hz': [30, 12000],
      },
      'crossoverGap': 1.25,
    },
  };

  /// The answer to a `dsp.*` call; an error is a String.
  Object handle(String method, _Json p, String id, void Function(_Json) emit) {
    switch (method) {
      case 'dsp.set':
        if (p['eq'] case final Map eq) {
          if (eq['enabled'] case final bool on) _eq['enabled'] = on;
          if (eq['gains'] case final List g) {
            _eq['gains'] = [...g];
            _eq['activePreset'] = 'Custom';
            if (p['persist'] != false) _ownEq['Custom'] = [...g];
          }
        }
        if (p['dynamism'] case final Map d) {
          if (d['auto_analyse'] case final bool on) _autoAnalyse = on;
        }
        if (p['punch'] case final Map punch) {
          _punch.addAll(punch.cast<String, Object?>());
          if (punch.keys.any((k) => k != 'enabled')) {
            _punch['preset'] = 'Custom';
          }
        }
      case 'dsp.preset':
        final name = '${p['name']}', eq = p['target'] == 'eq';
        switch (p['action']) {
          case 'apply' when eq:
            _eq['gains'] = [...?(_eqPresets[name] ?? _ownEq[name])];
            _eq['activePreset'] = name;
          case 'apply':
            _punch
              ..addAll(_punchBase)
              ..addAll(_punchPresets[name] ?? _ownPunch[name] ?? const {})
              ..['preset'] = name;
          case 'save':
            if ((eq ? _eqPresets : _punchPresets).containsKey(name)) {
              return 'Cannot overwrite default presets.';
            }
            eq
                ? _ownEq[name] = [...(_eq['gains']! as List)]
                : _ownPunch[name] = {
                    for (final k in _punchBase.keys) k: _punch[k],
                  };
            (eq ? _eq : _punch)[eq ? 'activePreset' : 'preset'] = name;
          case 'delete' when eq:
            _ownEq.remove(name);
            _eq['gains'] = [..._eqPresets['Flat']!];
            _eq['activePreset'] = 'Flat';
          case 'delete':
            _ownPunch.remove(name);
            _punch['preset'] = 'Custom';
        }
      case 'dsp.meter_sub':
        _beats[id] = Timer.periodic(
          const Duration(milliseconds: 100),
          (_) => emit(_meter()),
        );
        return {'sub': id};
    }
    return state();
  }

  void cancel(String id) => _beats.remove(id)?.cancel();

  void cancelAll() {
    for (final t in _beats.values) {
      t.cancel();
    }
    _beats.clear();
  }

  /// Two beats a second: a kick, and a hat between them.
  _Json _meter() {
    final t = DateTime.now().millisecondsSinceEpoch % 500 / 500;
    final kick = exp(-t * 6), hat = exp(-((t + .5) % 1) * 9);
    final amounts = (_punch['amounts']! as List).cast<num>();
    final averages = [-18.0, -22.0, -26.0, -34.0];
    final rise = [9 * kick, 7 * kick, 4 * max(kick, hat), 8 * hat];
    return {
      'active': true,
      'bands': [
        for (var b = 0; b < amounts.length; b++) amounts[b] * rise[b % 4],
      ],
      if (!old)
        'levels': [
          for (var b = 0; b < amounts.length; b++)
            averages[b % 4] - 3 + rise[b % 4],
        ],
      if (!old)
        'averages': [for (var b = 0; b < amounts.length; b++) averages[b % 4]],
      'limiterDb': -1.6 * kick,
      if (!old) 'headroomDb': -2.0,
    };
  }
}
