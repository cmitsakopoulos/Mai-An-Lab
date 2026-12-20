import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../player/queue_store.dart' show Prefs;
import 'notify.dart';

/// H4 (PLAN_LIVE_NOTIFICATIONS.md): with Battery set to Restricted,
/// Android stops long jobs once the screen is off. The first long job
/// checks, and says so once (never again after that), with Fix opening the
/// app's page in Settings.
class BatteryCheck {
  BatteryCheck(
    this.prefs, {
    Future<bool?> Function()? restricted,
    Future<void> Function()? openSettings,
  }) : _restricted = restricted ?? _readRestricted,
       _open = openSettings ?? _openBattery;

  final Prefs prefs;
  final Future<bool?> Function() _restricted;
  final Future<void> Function() _open;

  static const shownKey = 'battery_restricted_card_shown';
  static const _ch = MethodChannel('mai_an/link_watch');

  /// Checks once; posts the card if Android restricts the app.
  Future<void> check() async {
    if (prefs.getBool(shownKey)) return;
    bool? r;
    try {
      r = await _restricted();
    } catch (e) {
      debugPrint('battery check failed: $e');
    }
    if (r != true) return;
    unawaited(prefs.set(shownKey, true));
    notify(
      'Battery',
      'Android may stop downloads and transfers when the screen is off: '
          "Mai An's battery use is set to Restricted. Fix: Battery → "
          'Unrestricted.',
      kind: NoticeKind.problem,
      key: 'battery-restricted',
      press: ('Fix', () => unawaited(_open())),
    );
  }

  static Future<bool?> _readRestricted() async {
    final s = await _ch.invokeMethod<Object?>('state');
    return s is Map ? s['restricted'] as bool? : null;
  }

  static Future<void> _openBattery() async {
    try {
      await _ch.invokeMethod<Object?>('openBattery');
    } catch (e) {
      debugPrint('open battery settings failed: $e');
    }
  }
}
