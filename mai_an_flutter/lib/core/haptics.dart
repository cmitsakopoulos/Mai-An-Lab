import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// One feel: native haptic primitives played in order (Android
/// `VibrationEffect.Composition` or iOS Core Haptics `CHHapticEngine`). On
/// phones without primitives the native side approximates it, and without
/// that either it falls back to [legacy] (Flutter's stock taps).
class HapticPattern {
  const HapticPattern(this.id, this.label, this.blurb, this.steps, this.legacy);

  final String id, label, blurb;

  /// (primitive, scale 0–1, delay before it in ms).
  final List<(String, double, int)> steps;

  /// light, medium, heavy or selection.
  final String legacy;

  static const all = [
    HapticPattern('soft', 'Soft tick', 'A faint, low tick', [
      ('low_tick', 1, 0),
    ], 'selection'),
    HapticPattern('tick', 'Tick', 'A crisp, short tick', [
      ('tick', 1, 0),
    ], 'selection'),
    HapticPattern('click', 'Click', 'One firm click', [
      ('click', 1, 0),
    ], 'light'),
    HapticPattern('double', 'Double click', 'Two quick clicks', [
      ('click', 0.7, 0),
      ('click', 1, 70),
    ], 'medium'),
    HapticPattern('thud', 'Thud', 'A deep, heavy knock', [
      ('thud', 1, 0),
    ], 'heavy'),
    HapticPattern('rise', 'Rise', 'Swells up quickly', [
      ('quick_rise', 1, 0),
    ], 'medium'),
    HapticPattern('fall', 'Fall', 'Drops away quickly', [
      ('quick_fall', 1, 0),
    ], 'light'),
    HapticPattern('spin', 'Spin', 'A short whirl', [('spin', 1, 0)], 'medium'),
    HapticPattern('heartbeat', 'Heartbeat', 'Two knocks, soft then strong', [
      ('thud', 0.55, 0),
      ('thud', 1, 130),
    ], 'heavy'),
    HapticPattern('success', 'Success', 'A swell that lands on a click', [
      ('slow_rise', 0.6, 0),
      ('click', 1, 30),
    ], 'heavy'),
  ];

  static HapticPattern? byId(String id) {
    for (final p in all) {
      if (p.id == id) return p;
    }
    return null;
  }
}

/// The `[haptics]` table of config.toml.
///
/// Since 5.3 each action has its own feel, `<action>_pattern` (a
/// [HapticPattern] id or `none`), and one `strength` scales them all. The
/// older `<action>_intensity` only counts when it is `none`: that action
/// stays off until a pattern is picked.
class HapticsConfig {
  const HapticsConfig({
    this.enabled = true,
    this.patterns = const {},
    this.intensities = const {},
    this.strength = 1,
  });

  /// `haptic_feedback_enabled`, default on.
  final bool enabled;

  /// `<action>_pattern` values as stored, keyed by action.
  final Map<String, String> patterns;

  /// Legacy `<action>_intensity` values, keyed by action.
  final Map<String, String> intensities;

  /// `strength`, 0.2–1.
  final double strength;

  static const minStrength = 0.2;

  static HapticsConfig fromToml(Object? table) {
    if (table is! Map) return const HapticsConfig();
    final on = table['haptic_feedback_enabled'];
    final patterns = <String, String>{};
    final levels = <String, String>{};
    table.forEach((k, v) {
      final key = '$k';
      if (v is! String) return;
      if (key.endsWith('_pattern')) {
        patterns[key.substring(0, key.length - '_pattern'.length)] = v;
      } else if (key.endsWith('_intensity')) {
        levels[key.substring(0, key.length - '_intensity'.length)] = v;
      }
    });
    return HapticsConfig(
      enabled: on is bool ? on : true,
      patterns: patterns,
      intensities: levels,
      strength: parseStrength(table['strength']),
    );
  }

  static double parseStrength(Object? v) => switch (v) {
    final num n when n.isFinite => n.toDouble().clamp(minStrength, 1),
    _ => 1,
  };

  /// Every action with a setting: key, label, what it's for, default.
  static const actions = [
    ('long_press', 'Long press', 'Holding a track or row', 'thud'),
    ('swipe_queue', 'Add to queue', 'Swiping a track into the queue', 'double'),
    ('select', 'Select & toggle', 'Picking rows, shuffle, Auto-Play', 'tick'),
    (
      'playlist_edit',
      'Playlist changes',
      'Adding to or removing from playlists',
      'rise',
    ),
    ('swipe_back', 'Swipe back', 'Leaving a page with a swipe', 'fall'),
    ('eq_drag', 'EQ & sliders', 'Each step while dragging', 'soft'),
    (
      'route_pick',
      'Roadmap: look at a road',
      'Tapping another way to go',
      'tick',
    ),
    (
      'route_take',
      'Roadmap: take a road',
      'Changing where the queue goes',
      'click',
    ),
    (
      'download_done',
      'Download finished',
      'When downloads complete',
      'success',
    ),
  ];

  static String defaultFor(String action) {
    for (final (k, _, _, def) in actions) {
      if (k == action) return def;
    }
    return 'click';
  }

  /// The song map's settings, which the road that replaced it took over. A
  /// choice stored under the old name counts until a new one is made.
  static const _was = {
    'route_pick': 'network_walk',
    'route_take': 'network_tap',
  };

  /// The stored choice for [action]: a pattern id or `none`.
  String choiceFor(String action) {
    for (final key in [action, ?_was[action]]) {
      final p = patterns[key];
      if (p != null && (p == 'none' || HapticPattern.byId(p) != null)) return p;
      if (intensities[key] == 'none') return 'none';
    }
    return defaultFor(action);
  }

  /// The pattern [action] plays, or null for none.
  HapticPattern? patternFor(String action) {
    if (!enabled) return null;
    return HapticPattern.byId(choiceFor(action));
  }
}

/// `app.trigger_haptic(action)`: the action's own pattern.
class Haptics {
  Haptics(this.config, {@visibleForTesting bool? useNative})
    : _useNative = useNative {
    current = this;
  }

  HapticsConfig config;

  /// The app's instance, for widgets that aren't handed one.
  static Haptics? current;

  static const _channel = MethodChannel('mai_an/haptics');

  final bool? _useNative;

  /// Cleared after the native side says it can't play patterns.
  bool _native = true;

  bool get _platformSupportsNative =>
      _useNative ?? (!kIsWeb && (Platform.isAndroid || Platform.isIOS));

  Future<void> trigger(String action) async {
    final p = config.patternFor(action);
    if (p != null) await play(p);
  }

  /// Plays [p] at the configured strength (or [strength]), ignoring the
  /// on/off switch: Settings samples call this.
  Future<void> play(HapticPattern p, {double? strength}) async {
    final s = strength ?? config.strength;
    if (_native && _platformSupportsNative) {
      try {
        final ok = await _channel.invokeMethod<bool>('play', {
          'steps': [
            for (final (prim, scale, delay) in p.steps) [prim, scale, delay],
          ],
          'strength': s,
        });
        if (ok == true) return;
        _native = false;
      } on MissingPluginException {
        _native = false;
      } on PlatformException {
        // One bad play; try again next time.
        return;
      }
    }
    switch (p.legacy) {
      case 'light':
        await HapticFeedback.lightImpact();
      case 'medium':
        await HapticFeedback.mediumImpact();
      case 'heavy':
        await HapticFeedback.heavyImpact();
      default:
        await HapticFeedback.selectionClick();
    }
  }
}
