import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Keeps the phone's screen from turning off by itself, while asked to.
/// Android: `FLAG_KEEP_SCREEN_ON` on the activity's window. iOS: the idle
/// timer.
abstract final class ScreenAwake {
  static final _channel = MethodChannel(
    defaultTargetPlatform == TargetPlatform.iOS
        ? 'mai_an/accessibility'
        : 'mai_an/app',
  );

  static bool get on => _on;
  static bool _on = false;

  static void keep(bool on) {
    if (on == _on) return;
    _on = on;
    unawaited(
      _channel
          .invokeMethod<void>('keepScreenOn', on)
          .catchError((Object e) => debugPrint('keepScreenOn: $e')),
    );
  }
}
