/// Punch (experimental): the settings of PunchProcessor.kt, a band-split
/// transient expander in the player's audio sink. Self-contained: its own
/// `[punch]` table in config.toml, pushed whole to the Kotlin at startup and
/// on every change. Nothing else in the app reads it.
library;

import 'dart:io';

import 'package:maian_native/maian_native.dart';
import 'package:toml/toml.dart';

import '../core/app_config.dart';

class PunchConfig {
  const PunchConfig({
    this.enabled = false,
    this.preset = 'Punchy',
    this.crossoversHz = const [120, 500, 3000],
    this.amounts = const [0.6, 0.3, 0.1, 0.0],
    this.attackMs = 5,
    this.releaseMs = 60,
    this.memoryMs = 400,
    this.maxBoostDb = 8,
    this.floorDb = -50,
    this.smoothMs = 3,
    this.outputDb = -1,
    this.ceilingDb = -0.3,
    this.limiterReleaseMs = 80,
    this.headroomDb = 3,
    this.ease = 1,
  });

  final bool enabled;

  /// A [kPunchPresets] name, or 'Custom' once anything is moved by hand.
  final String preset;

  /// Band edges (Hz, rising): n edges, n + 1 bands.
  final List<double> crossoversHz;

  /// Per band: dB of extra gain per dB the band rises above its average.
  /// Negative tames attacks instead.
  final List<double> amounts;

  /// The short-term level's attack and release.
  final double attackMs, releaseMs;

  /// How long the running average remembers: short = single hits, long =
  /// sections (a drop after a quiet stretch).
  final double memoryMs;
  final double maxBoostDb;

  /// Averages below this count as this, so nothing is boosted out of
  /// silence.
  final double floorDb;

  /// How fast the applied gain follows the computed one.
  final double smoothMs;
  final double outputDb;

  /// The output limiter: ceiling (dBFS) and release.
  final double ceilingDb, limiterReleaseMs;

  /// The most a loud song may be turned down so its hits have room to rise
  /// instead of being pushed back by the limiter. Android and the Companion;
  /// the iPhone's engine doesn't read it yet.
  final double headroomDb;

  /// How far a boosted band is eased down between hits (0 = never, 1 = as
  /// much as its amount says). Same engines as [headroomDb].
  final double ease;

  int get bands => crossoversHz.length + 1;

  PunchConfig copyWith({
    bool? enabled,
    String? preset,
    List<double>? crossoversHz,
    List<double>? amounts,
    double? attackMs,
    double? releaseMs,
    double? memoryMs,
    double? maxBoostDb,
    double? floorDb,
    double? smoothMs,
    double? outputDb,
    double? ceilingDb,
    double? limiterReleaseMs,
    double? headroomDb,
    double? ease,
  }) => PunchConfig(
    enabled: enabled ?? this.enabled,
    preset: preset ?? this.preset,
    crossoversHz: crossoversHz ?? this.crossoversHz,
    amounts: amounts ?? this.amounts,
    attackMs: attackMs ?? this.attackMs,
    releaseMs: releaseMs ?? this.releaseMs,
    memoryMs: memoryMs ?? this.memoryMs,
    maxBoostDb: maxBoostDb ?? this.maxBoostDb,
    floorDb: floorDb ?? this.floorDb,
    smoothMs: smoothMs ?? this.smoothMs,
    outputDb: outputDb ?? this.outputDb,
    ceilingDb: ceilingDb ?? this.ceilingDb,
    limiterReleaseMs: limiterReleaseMs ?? this.limiterReleaseMs,
    headroomDb: headroomDb ?? this.headroomDb,
    ease: ease ?? this.ease,
  );

  /// [name]'s values, keeping the switch. [custom]: the user's own presets
  /// ([punchCustomPresets]).
  PunchConfig withPreset(
    String name, [
    Map<String, PunchConfig> custom = const {},
  ]) {
    final p = kPunchPresets[name] ?? custom[name];
    if (p == null) return this;
    return p.copyWith(enabled: enabled, preset: name);
  }

  /// `[punch]` as read from config.toml, which can be edited by hand: every
  /// value is forced finite and into its slider's range ([kPunchRanges]),
  /// and crossovers that don't fit the sliders' spacing fall back to the
  /// default ones.
  static PunchConfig fromToml(Object? table) {
    if (table is! Map) return const PunchConfig();
    const d = PunchConfig();
    double n(String k, double def) {
      final v = table[k];
      if (v is! num || !v.isFinite) return def;
      final (lo, hi) = kPunchRanges[k]!;
      return v.toDouble().clamp(lo, hi);
    }

    List<double>? list(String k) {
      final v = table[k];
      if (v is! List || !v.every((e) => e is num)) return null;
      return [for (final e in v) (e as num).toDouble()];
    }

    final cross = punchCrossoversOk(list('crossovers_hz'))
        ? (list('crossovers_hz')!..sort())
        : d.crossoversHz;
    final am = list('amounts') ?? d.amounts;
    final (amLo, amHi) = kPunchRanges['amounts']!;
    final preset = table['preset'];
    return PunchConfig(
      enabled: table['enabled'] == true,
      preset: preset is String ? preset : d.preset,
      crossoversHz: cross,
      amounts: [
        for (var i = 0; i <= cross.length; i++)
          i < am.length && am[i].isFinite ? am[i].clamp(amLo, amHi) : 0.0,
      ],
      attackMs: n('attack_ms', d.attackMs),
      releaseMs: n('release_ms', d.releaseMs),
      memoryMs: n('memory_ms', d.memoryMs),
      maxBoostDb: n('max_boost_db', d.maxBoostDb),
      floorDb: n('floor_db', d.floorDb),
      smoothMs: n('smooth_ms', d.smoothMs),
      outputDb: n('output_db', d.outputDb),
      ceilingDb: n('ceiling_db', d.ceilingDb),
      limiterReleaseMs: n('limiter_release_ms', d.limiterReleaseMs),
      headroomDb: n('headroom_db', d.headroomDb),
      ease: n('ease', d.ease),
    );
  }

  /// The `[punch]` table (without the user's own presets).
  Map<String, Object?> toToml() => {
    'enabled': enabled,
    'preset': preset,
    ...values(),
  };

  /// What a preset holds: everything but the switch and the name.
  Map<String, Object?> values() => {
    'crossovers_hz': crossoversHz,
    'amounts': amounts,
    'attack_ms': attackMs,
    'release_ms': releaseMs,
    'memory_ms': memoryMs,
    'max_boost_db': maxBoostDb,
    'floor_db': floorDb,
    'smooth_ms': smoothMs,
    'output_db': outputDb,
    'ceiling_db': ceilingDb,
    'limiter_release_ms': limiterReleaseMs,
    'headroom_db': headroomDb,
    'ease': ease,
  };

  /// What `Punch.fromMap` (PunchProcessor.kt) reads.
  Map<String, Object?> toNative() => {
    'enabled': enabled,
    'crossoversHz': crossoversHz,
    'amounts': amounts,
    'attackMs': attackMs,
    'releaseMs': releaseMs,
    'memoryMs': memoryMs,
    'maxBoostDb': maxBoostDb,
    'floorDb': floorDb,
    'smoothMs': smoothMs,
    'outputDb': outputDb,
    'ceilingDb': ceilingDb,
    'limiterReleaseMs': limiterReleaseMs,
    'headroomDb': headroomDb,
    'ease': ease,
  };
}

/// Each `[punch]` number's range: the Settings slider's, and what
/// [PunchConfig.fromToml] clamps to.
const kPunchRanges = <String, (double, double)>{
  'amounts': (-1, 1.5),
  'attack_ms': (0.5, 50),
  'release_ms': (5, 500),
  'memory_ms': (50, 5000),
  'smooth_ms': (0.5, 30),
  'max_boost_db': (0, 15),
  'floor_db': (-80, -20),
  'output_db': (-12, 3),
  'ceiling_db': (-6, 0),
  'limiter_release_ms': (10, 500),
  'headroom_db': (0, 6),
  'ease': (0, 1),
  'crossovers_hz': (30, 12000),
};

/// Neighbouring crossovers stay at least this ratio apart (the sliders keep
/// them so).
const kPunchCrossoverGap = 1.25;

/// 1–7 finite crossovers (at most 8 bands, PunchProcessor.kt's limit), in
/// range, each [kPunchCrossoverGap] above the one below once sorted.
bool punchCrossoversOk(List<double>? c) {
  if (c == null || c.isEmpty || c.length > 7) return false;
  final s = [...c]..sort();
  final (lo, hi) = kPunchRanges['crossovers_hz']!;
  for (var i = 0; i < s.length; i++) {
    if (!s[i].isFinite || s[i] < lo || s[i] > hi) return false;
    // The sliders can land exactly on the gap; allow float rounding.
    if (i > 0 && s[i] < s[i - 1] * kPunchCrossoverGap * (1 - 1e-6)) {
      return false;
    }
  }
  return true;
}

/// Starting points to tune from.
const kPunchPresets = <String, PunchConfig>{
  'Subtle': PunchConfig(
    amounts: [0.35, 0.15, 0.05, 0.0],
    memoryMs: 300,
    maxBoostDb: 5,
    headroomDb: 2,
  ),
  'Punchy': PunchConfig(),
  'Heavy': PunchConfig(
    amounts: [0.9, 0.5, 0.2, 0.05],
    memoryMs: 800,
    maxBoostDb: 12,
    outputDb: -2,
  ),
  // Long memory: a drop after a quiet stretch stays lifted for a while. Eased
  // by half, or the quiet stretch itself would be turned down too far.
  'Drop': PunchConfig(
    amounts: [0.7, 0.2, 0.0, 0.0],
    attackMs: 10,
    releaseMs: 150,
    memoryMs: 2500,
    maxBoostDb: 9,
    outputDb: -2,
    ease: 0.5,
  ),
  // Negative amounts: softer attacks, for harsh or fatiguing masters.
  'Tame': PunchConfig(
    amounts: [-0.4, -0.25, -0.15, -0.1],
    memoryMs: 300,
    maxBoostDb: 6,
    outputDb: 0,
  ),
};

/// The names a preset of the user's own can't take.
bool isReservedPunchPreset(String name) =>
    name == 'Custom' || kPunchPresets.containsKey(name);

/// The user's own presets: `[punch] custom_presets`, a table per name.
/// [table] is the whole `[punch]` table.
Map<String, PunchConfig> punchCustomPresets(Object? table) {
  final own = table is Map ? table['custom_presets'] : null;
  if (own is! Map) return const {};
  return {
    for (final e in own.entries)
      if (e.value is Map && !isReservedPunchPreset('${e.key}'))
        '${e.key}': PunchConfig.fromToml({
          ...e.value as Map<Object?, Object?>,
          'enabled': false,
          'preset': '${e.key}',
        }),
  };
}

/// [presets] as `[punch] custom_presets` holds them.
Map<String, Object?> punchCustomPresetsToml(Map<String, PunchConfig> presets) =>
    {for (final e in presets.entries) e.key: e.value.values()};

/// The settings to the audio sink (no-op off Android).
Future<void> applyPunch(PunchConfig c) => MaianNative.punchSet(c.toNative());

/// `[punch]` from config.toml; defaults (off) when absent or unreadable.
Future<PunchConfig> loadPunch(String dataDir) async {
  try {
    final text = await File(AppConfig.pathFor(dataDir)).readAsString();
    return PunchConfig.fromToml(TomlDocument.parse(text).toMap()['punch']);
  } catch (_) {
    return const PunchConfig();
  }
}
