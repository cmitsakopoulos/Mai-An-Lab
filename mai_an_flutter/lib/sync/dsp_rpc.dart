import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:maian_native/maian_native.dart';

import '../core/py_num.dart';
import '../player/dsp.dart';
import '../player/player_controller.dart';
import '../player/punch.dart';
import '../settings/audio_dsp.dart' show kSystemPresets;
import '../settings/config_controller.dart';
import 'rpc.dart';

/// Phone-side RPC handlers for 10-band EQ, Dynamism enhancement, and Punch
/// (Phase B4).
///
/// Mirrors the validation and behaviour of `audio_dsp.dart`, `punch_section.dart`,
/// `player/dsp.dart`, and `player/punch.dart`.
class RemoteDspService {
  RemoteDspService({
    required this.config,
    this.player,
    this.featureCoverage,
    Future<void> Function(PunchConfig)? onApplyPunch,
    Future<PunchMeter?> Function(Duration window)? readPunchMeter,
    this.meterInterval = const Duration(milliseconds: 100),
  }) : _applyPunch = onApplyPunch ?? applyPunch,
       _readPunchMeter = readPunchMeter ?? _defaultPunchMeter {
    config.addListener(_onConfigChanged);
  }

  final ConfigController config;
  final ValueListenable<PlayerController?>? player;
  final Future<(int total, int missing)> Function()? featureCoverage;
  final Future<void> Function(PunchConfig) _applyPunch;
  final Future<PunchMeter?> Function(Duration window) _readPunchMeter;
  final Duration meterInterval;

  static const _reservedEqPresets = [...kSystemPresets, 'Custom'];

  static const rpcMethodNames = [
    'dsp.state',
    'dsp.set',
    'dsp.preset',
    'dsp.meter_sub',
  ];

  int _rev = 1;
  bool _writing = false;

  /// Transient gains/punch while dragging with `persist: false`.
  List<double>? _liveEqGains;
  PunchConfig? _livePunch;

  int get rev => _rev;

  void dispose() {
    config.removeListener(_onConfigChanged);
  }

  void _onConfigChanged() {
    if (!_writing) {
      _liveEqGains = null;
      _livePunch = null;
      _rev++;
    }
  }

  static Future<PunchMeter?> _defaultPunchMeter(Duration window) =>
      MaianNative.punchMeter(window: window);

  void registerRpc(RpcRegistry rpc) {
    rpc.registerAll([
      RpcMethod(
        name: 'dsp.state',
        version: 1,
        mutates: false,
        handler: (_, _) => state(),
      ),
      RpcMethod(
        name: 'dsp.set',
        version: 1,
        mutates: true,
        summarize: _summarizeSet,
        handler: (p, _) => applySet(p),
      ),
      RpcMethod(
        name: 'dsp.preset',
        version: 1,
        mutates: true,
        summarize: (p) =>
            'target=${p['target']} action=${p['action']} name=${p['name']}',
        handler: (p, _) => applyPreset(p),
      ),
      RpcMethod(
        name: 'dsp.meter_sub',
        version: 1,
        mutates: false,
        handler: (p, ctx) => _subscribeMeter(p, ctx),
      ),
    ]);
  }

  static String _summarizeSet(Map<String, Object?> p) {
    final parts = <String>[];
    if (p['eq'] is Map) parts.add('eq');
    if (p['dynamism'] is Map) parts.add('dynamism');
    if (p['punch'] is Map) parts.add('punch');
    if (p['persist'] == false) parts.add('live');
    return parts.isEmpty ? 'empty' : parts.join(',');
  }

  Future<(bool available, String? note)> _dynamismAvailability() async {
    final fn = featureCoverage;
    if (fn == null) return (true, null);
    try {
      final (total, missing) = await fn();
      if (total == 0) {
        return (false, 'Library is empty — add tracks first.');
      }
      if (missing >= total) {
        return (
          false,
          '$missing track${missing != 1 ? 's' : ''} lack DSP features — run Jarvis Analyser first.',
        );
      }
      return (true, null);
    } catch (_) {
      return (true, null);
    }
  }

  /// Current full EQ, Dynamism, and Punch state + validation metadata.
  Future<Map<String, Object?>> state() async {
    final dspCfg = DspConfig.fromToml(config.raw['dsp']);
    final punchCfg = _livePunch ?? PunchConfig.fromToml(config.raw['punch']);
    final (dynAvailable, dynNote) = await _dynamismAvailability();

    final customPresets = <String, List<double>>{};
    dspCfg.customPresets.forEach((name, gains) {
      customPresets[name] = eqToBands(gains);
    });

    final activePreset = _liveEqGains != null ? 'Custom' : dspCfg.activePreset;
    final presetType = kSystemPresets.contains(activePreset)
        ? 'system'
        : 'custom';
    final gains = _liveEqGains != null
        ? List<double>.of(_liveEqGains!)
        : eqPresetBands(activePreset, dspCfg.customPresets);

    final activeBoost = player?.value?.loudnessBoost.value ?? 0.0;

    return {
      'rev': _rev,
      'eq': {
        'enabled': dspCfg.equalizerEnabled,
        'activePreset': activePreset,
        'presetType': presetType,
        'gains': gains,
        'centresHz': kEqCentresHz,
        'minDb': kEqMinDb,
        'maxDb': kEqMaxDb,
        'systemPresetOrder': kSystemPresets,
        'systemPresets': {
          for (final name in kSystemPresets) name: kEqPresets[name]!,
        },
        'customPresets': customPresets,
      },
      'dynamism': {
        'enabled': dspCfg.dynamismEnabled,
        'available': dynAvailable,
        'note': dynNote,
        'activeBoostDb': activeBoost,
        'autoAnalyse': dspCfg.autoAnalyse,
      },
      'punch': {
        ...punchCfg.toToml(),
        'presets': kPunchPresets.keys.toList(),
        'customPresets': punchCustomPresetsToml(
          punchCustomPresets(config.raw['punch']),
        ),
        'ranges': {
          for (final e in kPunchRanges.entries) e.key: [e.value.$1, e.value.$2],
        },
        'crossoverGap': kPunchCrossoverGap,
      },
    };
  }

  /// Apply partial updates for EQ, Dynamism, and/or Punch (`dsp.set`).
  Future<Map<String, Object?>> applySet(Map<String, Object?> params) async {
    final persist = params['persist'] != false;
    final rawEq = params['eq'];
    final rawDyn = params['dynamism'];
    final rawPunch = params['punch'];

    if (rawEq == null && rawDyn == null && rawPunch == null) {
      throw const RpcException(
        RpcException.badArgs,
        'Provide at least one of eq, dynamism, or punch',
      );
    }

    final dspUpdates = <String, Object?>{};
    final dspCfg = DspConfig.fromToml(config.raw['dsp']);
    var nextEqEnabled = dspCfg.equalizerEnabled;
    List<double>? nextEqGains;
    var eqChanged = false;
    var reapplyDspNeeded = false;

    // ── EQ ──
    if (rawEq != null) {
      if (rawEq is! Map) {
        throw const RpcException(RpcException.badArgs, 'eq must be an object');
      }
      final eq = _stringMap(rawEq);
      if (eq.containsKey('enabled')) {
        final v = eq['enabled'];
        if (v is! bool) {
          throw const RpcException(
            RpcException.badArgs,
            'eq.enabled requires a boolean',
          );
        }
        nextEqEnabled = v;
        dspUpdates['equalizer_enabled'] = v;
        eqChanged = true;
      }
      if (eq.containsKey('gains')) {
        final validated = _validateEqGains(eq['gains']);
        nextEqGains = validated;
        eqChanged = true;
        if (persist) {
          final custom = Map<String, List<double>>.of(dspCfg.customPresets);
          custom['Custom'] = validated;
          dspUpdates['custom_presets'] = custom;
          dspUpdates['active_preset'] = 'Custom';
          _liveEqGains = null;
        } else {
          _liveEqGains = validated;
        }
      }
    }

    // ── Dynamism ──
    if (rawDyn != null) {
      if (rawDyn is! Map) {
        throw const RpcException(
          RpcException.badArgs,
          'dynamism must be an object',
        );
      }
      final dyn = _stringMap(rawDyn);
      if (dyn.containsKey('enabled')) {
        final v = dyn['enabled'];
        if (v is! bool) {
          throw const RpcException(
            RpcException.badArgs,
            'dynamism.enabled requires a boolean',
          );
        }
        if (v) {
          final (avail, note) = await _dynamismAvailability();
          if (!avail) {
            throw RpcException(
              RpcException.badArgs,
              note ?? 'Dynamism requires analysed tracks first.',
            );
          }
        }
        dspUpdates['dynamism_enabled'] = v;
        reapplyDspNeeded = true;
      }
      if (dyn.containsKey('auto_analyse')) {
        final v = dyn['auto_analyse'];
        if (v is! bool) {
          throw const RpcException(
            RpcException.badArgs,
            'dynamism.auto_analyse requires a boolean',
          );
        }
        dspUpdates['auto_analyse'] = v;
      }
    }

    // ── Punch ──
    PunchConfig? nextPunch;
    if (rawPunch != null) {
      if (rawPunch is! Map) {
        throw const RpcException(
          RpcException.badArgs,
          'punch must be an object',
        );
      }
      final punchMap = _stringMap(rawPunch);
      final basePunch = _livePunch ?? PunchConfig.fromToml(config.raw['punch']);
      nextPunch = _validatePunchPatch(
        basePunch,
        punchMap,
        punchCustomPresets(config.raw['punch']),
      );
    }

    // ── Persist & apply to audio backend ──
    final tomlPatch = <String, Map<String, Object?>>{};
    if (persist && dspUpdates.isNotEmpty) {
      tomlPatch['dsp'] = dspUpdates;
    }
    if (persist && nextPunch != null) {
      tomlPatch['punch'] = nextPunch.toToml();
      _livePunch = null;
    } else if (nextPunch != null) {
      _livePunch = nextPunch;
    }

    if (tomlPatch.isNotEmpty) {
      _writing = true;
      try {
        final ok = await config.update(tomlPatch);
        if (!ok) {
          throw const RpcException(
            RpcException.internal,
            'Failed to save DSP configuration',
          );
        }
        _rev++;
      } finally {
        _writing = false;
      }
    }

    final p = player?.value;
    if (eqChanged && p != null) {
      final appliedGains = nextEqEnabled
          ? (nextEqGains ??
                _liveEqGains ??
                eqPresetBands(
                  DspConfig.fromToml(config.raw['dsp']).activePreset,
                  DspConfig.fromToml(config.raw['dsp']).customPresets,
                ))
          : List<double>.filled(kEqBands, 0.0);
      unawaited(p.backend.setEqGains(List<double>.of(appliedGains)));
    }
    if (reapplyDspNeeded && p != null) {
      p.reapplyDsp();
    }
    if (nextPunch != null) {
      await _applyPunch(nextPunch);
    }

    return state();
  }

  /// Apply, save, or delete an EQ or Punch preset (`dsp.preset`).
  Future<Map<String, Object?>> applyPreset(Map<String, Object?> params) async {
    final target = params['target'];
    final action = params['action'];
    final rawName = params['name'];

    if (target != 'eq' && target != 'punch') {
      throw const RpcException(
        RpcException.badArgs,
        'target must be "eq" or "punch"',
      );
    }
    if (rawName is! String) {
      throw const RpcException(RpcException.badArgs, 'Missing preset name');
    }
    final name = rawName.trim();

    if (target == 'punch') return _applyPunchPreset(action, name, params);

    // ── EQ presets ──
    final dspCfg = DspConfig.fromToml(config.raw['dsp']);
    final custom = Map<String, List<double>>.of(dspCfg.customPresets);

    switch (action) {
      case 'apply':
        if (name.isEmpty) {
          throw const RpcException(
            RpcException.badArgs,
            'Preset name cannot be empty.',
          );
        }
        final isKnown =
            kSystemPresets.contains(name) ||
            name == 'Custom' ||
            custom.containsKey(name);
        if (!isKnown) {
          throw RpcException(
            RpcException.notFound,
            'Unknown EQ preset "$name"',
          );
        }
        _liveEqGains = null;
        _writing = true;
        try {
          final ok = await config.update({
            'dsp': {'active_preset': name},
          });
          if (!ok) {
            throw const RpcException(
              RpcException.internal,
              'Failed to apply EQ preset',
            );
          }
          _rev++;
        } finally {
          _writing = false;
        }
        final p = player?.value;
        if (p != null && dspCfg.equalizerEnabled) {
          final gains = eqPresetBands(name, custom);
          unawaited(p.backend.setEqGains(List<double>.of(gains)));
        }
        return state();

      case 'save':
        if (name.isEmpty) {
          throw const RpcException(
            RpcException.badArgs,
            'Preset name cannot be empty.',
          );
        }
        if (name.length > 80) {
          throw const RpcException(
            RpcException.badArgs,
            'Preset name must be at most 80 characters.',
          );
        }
        if (_reservedEqPresets.contains(name)) {
          throw const RpcException(
            RpcException.badArgs,
            'Cannot overwrite default presets.',
          );
        }
        final gains = params.containsKey('gains')
            ? _validateEqGains(params['gains'])
            : (_liveEqGains != null
                  ? List<double>.of(_liveEqGains!)
                  : eqPresetBands(dspCfg.activePreset, custom));
        custom[name] = gains;
        _liveEqGains = null;
        _writing = true;
        try {
          final ok = await config.update({
            'dsp': {'custom_presets': custom, 'active_preset': name},
          });
          if (!ok) {
            throw const RpcException(
              RpcException.internal,
              'Failed to save EQ preset',
            );
          }
          _rev++;
        } finally {
          _writing = false;
        }
        final p = player?.value;
        if (p != null && dspCfg.equalizerEnabled) {
          unawaited(p.backend.setEqGains(List<double>.of(gains)));
        }
        return state();

      case 'delete':
        if (name.isEmpty || _reservedEqPresets.contains(name)) {
          throw const RpcException(
            RpcException.badArgs,
            'Cannot delete default presets.',
          );
        }
        if (!custom.containsKey(name)) {
          throw RpcException(
            RpcException.notFound,
            'Custom preset "$name" not found.',
          );
        }
        custom.remove(name);
        final nextActive = dspCfg.activePreset == name
            ? 'Flat'
            : dspCfg.activePreset;
        _liveEqGains = null;
        _writing = true;
        try {
          final ok = await config.update({
            'dsp': {'custom_presets': custom, 'active_preset': nextActive},
          });
          if (!ok) {
            throw const RpcException(
              RpcException.internal,
              'Failed to delete preset: config not saved',
            );
          }
          _rev++;
        } finally {
          _writing = false;
        }
        final p = player?.value;
        if (p != null && dspCfg.equalizerEnabled) {
          final gains = eqPresetBands(nextActive, custom);
          unawaited(p.backend.setEqGains(List<double>.of(gains)));
        }
        return state();

      default:
        throw const RpcException(
          RpcException.badArgs,
          'action must be "apply", "save", or "delete"',
        );
    }
  }

  /// `dsp.preset` for Punch. `save` takes `punch` (a patch over the current
  /// settings, as `dsp.set` has it) or saves the settings as they are.
  Future<Map<String, Object?>> _applyPunchPreset(
    Object? action,
    String name,
    Map<String, Object?> params,
  ) async {
    final table = config.raw['punch'];
    final custom = Map.of(punchCustomPresets(table));
    final cur = _livePunch ?? PunchConfig.fromToml(table);
    PunchConfig? next;
    var saveCustom = false;

    if (name.isEmpty) {
      throw const RpcException(
        RpcException.badArgs,
        'Preset name cannot be empty.',
      );
    }
    switch (action) {
      case 'apply':
        if (!kPunchPresets.containsKey(name) && !custom.containsKey(name)) {
          throw RpcException(
            RpcException.notFound,
            'Unknown Punch preset "$name"',
          );
        }
        next = cur.withPreset(name, custom);

      case 'save':
        if (name.length > 80) {
          throw const RpcException(
            RpcException.badArgs,
            'Preset name must be at most 80 characters.',
          );
        }
        if (isReservedPunchPreset(name)) {
          throw const RpcException(
            RpcException.badArgs,
            'Cannot overwrite default presets.',
          );
        }
        final patch = params['punch'];
        if (patch != null && patch is! Map) {
          throw const RpcException(
            RpcException.badArgs,
            'punch must be an object',
          );
        }
        next = _validatePunchPatch(
          cur,
          patch is Map ? _stringMap(patch) : const {},
          custom,
        ).copyWith(preset: name);
        custom[name] = next;
        saveCustom = true;

      case 'delete':
        if (isReservedPunchPreset(name)) {
          throw const RpcException(
            RpcException.badArgs,
            'Cannot delete default presets.',
          );
        }
        if (custom.remove(name) == null) {
          throw RpcException(
            RpcException.notFound,
            'Custom preset "$name" not found.',
          );
        }
        // What is playing stays; it only loses its name.
        next = cur.preset == name ? cur.copyWith(preset: 'Custom') : cur;
        saveCustom = true;

      default:
        throw const RpcException(
          RpcException.badArgs,
          'action must be "apply", "save", or "delete"',
        );
    }

    _livePunch = null;
    _writing = true;
    try {
      final ok = await config.update({
        'punch': {
          ...next.toToml(),
          if (saveCustom) 'custom_presets': punchCustomPresetsToml(custom),
        },
      });
      if (!ok) {
        throw RpcException(
          RpcException.internal,
          'Failed to $action Punch preset',
        );
      }
      _rev++;
    } finally {
      _writing = false;
    }
    await _applyPunch(next);
    return state();
  }

  /// Long-lived subscription streaming live Punch meter & Dynamism boost
  /// (`dsp.meter_sub`). Stopped via `cancel {id}` or link drop.
  Map<String, Object?> _subscribeMeter(
    Map<String, Object?> params,
    RpcContext ctx,
  ) {
    Timer? timer;
    var active = true;
    var busy = false;
    late final String subId;
    subId = ctx.subscribe(() {
      active = false;
      timer?.cancel();
      timer = null;
    });

    Future<void> poll() async {
      if (!active || busy) return;
      busy = true;
      try {
        final m = await _readPunchMeter(meterInterval);
        if (!active) return;
        ctx.emit({
          'bands': m?.bands ?? const <double>[],
          'levels': m?.levels ?? const <double>[],
          'averages': m?.averages ?? const <double>[],
          'limiterDb': m?.limiterDb ?? 0.0,
          'headroomDb': m?.headroomDb ?? 0.0,
          'active': m?.active ?? false,
          'activeBoostDb': player?.value?.loudnessBoost.value ?? 0.0,
        }, sub: subId);
      } catch (_) {
        // Ignore transient meter probe failures.
      } finally {
        busy = false;
      }
    }

    timer = Timer.periodic(meterInterval, (_) => unawaited(poll()));
    unawaited(poll());
    return {'sub': subId};
  }

  static List<double> _validateEqGains(Object? raw) {
    if (raw is! List || raw.length != kEqBands) {
      throw const RpcException(
        RpcException.badArgs,
        'eq.gains must contain exactly $kEqBands numbers',
      );
    }
    final out = <double>[];
    for (var i = 0; i < raw.length; i++) {
      final v = raw[i];
      if (v is! num || !v.isFinite) {
        throw RpcException(
          RpcException.badArgs,
          'eq.gains[$i] must be a finite number',
        );
      }
      final d = v.toDouble();
      if (d < kEqMinDb - 1e-6 || d > kEqMaxDb + 1e-6) {
        throw RpcException(
          RpcException.badArgs,
          'eq.gains[$i] must be between $kEqMinDb and $kEqMaxDb dB',
        );
      }
      out.add(pyRound1(d).clamp(kEqMinDb, kEqMaxDb).toDouble());
    }
    return out;
  }

  static PunchConfig _validatePunchPatch(
    PunchConfig base,
    Map<String, Object?> patch,
    Map<String, PunchConfig> custom,
  ) {
    var next = base;
    var handEdited = false;

    if (patch.containsKey('enabled')) {
      final v = patch['enabled'];
      if (v is! bool) {
        throw const RpcException(
          RpcException.badArgs,
          'punch.enabled requires a boolean',
        );
      }
      next = next.copyWith(enabled: v);
    }

    if (patch.containsKey('preset')) {
      final p = patch['preset'];
      if (p is! String) {
        throw const RpcException(
          RpcException.badArgs,
          'punch.preset requires a string',
        );
      }
      if (p != 'Custom') {
        if (!kPunchPresets.containsKey(p) && !custom.containsKey(p)) {
          throw RpcException(RpcException.badArgs, 'Unknown Punch preset "$p"');
        }
        next = next.withPreset(p, custom);
      }
    }

    double? readNum(String key) {
      if (!patch.containsKey(key)) return null;
      final v = patch[key];
      if (v is! num || !v.isFinite) {
        throw RpcException(
          RpcException.badArgs,
          'punch.$key must be a finite number',
        );
      }
      final (lo, hi) = kPunchRanges[key]!;
      final d = v.toDouble();
      if (d < lo - 1e-6 || d > hi + 1e-6) {
        throw RpcException(
          RpcException.badArgs,
          'punch.$key must be between $lo and $hi',
        );
      }
      handEdited = true;
      return d.clamp(lo, hi).toDouble();
    }

    if (patch.containsKey('crossovers_hz')) {
      final raw = patch['crossovers_hz'];
      if (raw is! List || !raw.every((e) => e is num && e.isFinite)) {
        throw const RpcException(
          RpcException.badArgs,
          'punch.crossovers_hz must be a list of numbers',
        );
      }
      final list = [for (final e in raw) (e as num).toDouble()];
      if (!punchCrossoversOk(list)) {
        throw const RpcException(
          RpcException.badArgs,
          'punch.crossovers_hz must have 1–7 ascending frequencies in [30, 12000] Hz spaced by at least 1.25×',
        );
      }
      list.sort();
      next = next.copyWith(crossoversHz: list);
      handEdited = true;
    }

    if (patch.containsKey('amounts')) {
      final raw = patch['amounts'];
      final expected = next.crossoversHz.length + 1;
      if (raw is! List || raw.length != expected) {
        throw RpcException(
          RpcException.badArgs,
          'punch.amounts must have $expected values (crossovers + 1)',
        );
      }
      final (lo, hi) = kPunchRanges['amounts']!;
      final out = <double>[];
      for (var i = 0; i < raw.length; i++) {
        final v = raw[i];
        if (v is! num || !v.isFinite) {
          throw RpcException(
            RpcException.badArgs,
            'punch.amounts[$i] must be a finite number',
          );
        }
        final d = v.toDouble();
        if (d < lo - 1e-6 || d > hi + 1e-6) {
          throw RpcException(
            RpcException.badArgs,
            'punch.amounts[$i] must be between $lo and $hi',
          );
        }
        out.add(d.clamp(lo, hi).toDouble());
      }
      next = next.copyWith(amounts: out);
      handEdited = true;
    } else if (next.amounts.length != next.crossoversHz.length + 1) {
      // Crossovers count changed without specifying amounts: pad/trim safely.
      final (lo, hi) = kPunchRanges['amounts']!;
      next = next.copyWith(
        amounts: [
          for (var i = 0; i <= next.crossoversHz.length; i++)
            i < next.amounts.length ? next.amounts[i].clamp(lo, hi) : 0.0,
        ],
      );
    }

    final attack = readNum('attack_ms');
    final release = readNum('release_ms');
    final memory = readNum('memory_ms');
    final smooth = readNum('smooth_ms');
    final maxBoost = readNum('max_boost_db');
    final floor = readNum('floor_db');
    final output = readNum('output_db');
    final ceiling = readNum('ceiling_db');
    final limRelease = readNum('limiter_release_ms');
    final headroom = readNum('headroom_db');
    final ease = readNum('ease');

    next = next.copyWith(
      attackMs: attack,
      releaseMs: release,
      memoryMs: memory,
      smoothMs: smooth,
      maxBoostDb: maxBoost,
      floorDb: floor,
      outputDb: output,
      ceilingDb: ceiling,
      limiterReleaseMs: limRelease,
      headroomDb: headroom,
      ease: ease,
      preset: handEdited ? 'Custom' : null,
    );

    return next;
  }

  static Map<String, Object?> _stringMap(Map<Object?, Object?> m) => {
    for (final e in m.entries) '${e.key}': e.value,
  };
}
