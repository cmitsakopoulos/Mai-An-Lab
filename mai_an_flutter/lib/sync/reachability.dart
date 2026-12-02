import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Stay reachable (REMOTE_PARITY_PLAN.md, step A4): whether the paired Mac
/// can reach this phone with the app closed.
///
/// The switch and its auto-off live on the Android side (Reachable.kt),
/// because the Quick Settings tile and the notification work with no Dart
/// running; this mirrors that state and tells it two things: whether there
/// is a Mac to reach ([setAvailable]) and what the link is doing, for the
/// notification ([setStatus]).
abstract interface class ReachabilityPlatform {
  Future<Map<String, Object?>> state();
  Future<bool> turnOn();
  Future<void> turnOff();
  Future<void> extend(int minutes);
  Future<Map<String, Object?>> configure({
    int? timerMinutes,
    int? batteryFloor,
  });
  Future<void> setAvailable(bool v);
  Future<void> setStatus(String line);

  /// State changes made on the Android side (tile, notification, auto-off).
  set onChanged(void Function(Map<String, Object?> state)? f);
}

class AndroidReachability implements ReachabilityPlatform {
  AndroidReachability() {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'changed') _onChanged?.call(_map(call.arguments));
    });
  }

  static const _ch = MethodChannel('mai_an/reachable');
  void Function(Map<String, Object?>)? _onChanged;

  static Map<String, Object?> _map(Object? v) =>
      v is Map ? v.map((k, v) => MapEntry('$k', v)) : const {};

  @override
  set onChanged(void Function(Map<String, Object?>)? f) => _onChanged = f;
  @override
  Future<Map<String, Object?>> state() async =>
      _map(await _ch.invokeMethod<Object?>('state'));
  @override
  Future<bool> turnOn() async =>
      await _ch.invokeMethod<bool>('turnOn') ?? false;
  @override
  Future<void> turnOff() => _ch.invokeMethod<void>('turnOff');
  @override
  Future<void> extend(int minutes) => _ch.invokeMethod<void>('extend', minutes);
  @override
  Future<Map<String, Object?>> configure({
    int? timerMinutes,
    int? batteryFloor,
  }) async => _map(
    await _ch.invokeMethod<Object?>('configure', {
      'timer_min': ?timerMinutes,
      'battery_floor': ?batteryFloor,
    }),
  );
  @override
  Future<void> setAvailable(bool v) =>
      _ch.invokeMethod<void>('setAvailable', v);
  @override
  Future<void> setStatus(String line) =>
      _ch.invokeMethod<void>('setStatus', line);
}

class Reachability extends ChangeNotifier {
  Reachability(this._platform) {
    _platform.onChanged = _apply;
  }

  final ReachabilityPlatform _platform;

  bool on = false;

  /// When it turns itself off, or null for never.
  DateTime? until;

  /// A Mac is paired for the remote link, so there is someone to be
  /// reachable for.
  bool available = false;

  /// Minutes until it turns itself off (0: never).
  int timerMinutes = 60;

  /// Under this battery percent it turns itself off (0: never).
  int batteryFloor = 15;

  /// Why it last turned itself off: timer, battery, saver, unpaired,
  /// android; you (the user) or empty otherwise.
  String offReason = '';

  /// Whether a screen was up when the app started; false when Stay
  /// reachable started it with no screen (from the tile).
  bool startedWithScreen = true;

  /// The choices the setting offers for [timerMinutes].
  static const timerChoices = [30, 60, 120, 240, 480, 0];
  static const floorChoices = [10, 15, 20, 30, 0];

  Future<void> init() async {
    try {
      final s = await _platform.state();
      startedWithScreen = s['activity'] != false;
      _apply(s);
    } catch (e) {
      debugPrint('Stay reachable unavailable: $e');
    }
  }

  void _apply(Map<String, Object?> s) {
    on = s['on'] == true;
    final u = s['until'];
    until = u is int && u > 0 ? DateTime.fromMillisecondsSinceEpoch(u) : null;
    available = s['available'] == true;
    if (s['timer_min'] case final int t) timerMinutes = t;
    if (s['battery_floor'] case final int f) batteryFloor = f;
    offReason = '${s['off_reason'] ?? ''}';
    notifyListeners();
  }

  /// False when Android refused, or nothing is paired.
  Future<bool> turnOn() async {
    final ok = await _platform.turnOn();
    _apply(await _platform.state());
    return ok;
  }

  Future<void> turnOff() async {
    await _platform.turnOff();
    _apply(await _platform.state());
  }

  Future<void> extend([int minutes = 60]) async {
    await _platform.extend(minutes);
    _apply(await _platform.state());
  }

  Future<void> configure({int? timerMinutes, int? batteryFloor}) async =>
      _apply(
        await _platform.configure(
          timerMinutes: timerMinutes,
          batteryFloor: batteryFloor,
        ),
      );

  bool? _sentAvailable;
  String? _sentStatus;

  /// Whether a Mac is paired for the remote link (sent when it changes).
  void setAvailable(bool v) {
    if (v == _sentAvailable) return;
    _sentAvailable = v;
    unawaited(_platform.setAvailable(v).catchError((_) {}));
  }

  /// The notification's line about the link (sent when it changes).
  void setStatus(String line) {
    if (line == _sentStatus) return;
    _sentStatus = line;
    unawaited(_platform.setStatus(line).catchError((_) {}));
  }

  /// "Off after the timer" and the like, for the settings row.
  String? get offReasonText => switch (offReason) {
    'timer' => 'Turned itself off when the timer ran out.',
    'battery' => 'Turned itself off: the battery ran low.',
    'saver' => 'Turned itself off: Battery Saver came on.',
    'android' => 'Android stopped it.',
    _ => null,
  };

  static String timerLabel(int m) => m == 0
      ? 'Never'
      : m < 60
      ? '$m min'
      : m == 60
      ? '1 hour'
      : '${m ~/ 60} hours';

  static String floorLabel(int f) => f == 0 ? 'Never' : 'Below $f%';
}
