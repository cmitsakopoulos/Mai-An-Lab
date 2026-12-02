import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The USB cable link to the Mac Companion, with no USB debugging: the Mac
/// switches the phone into Android Open Accessory mode and UsbLink.kt
/// carries every connection made to a loopback port over the cable. To the
/// sync manager it is one more place to find the Mac: 127.0.0.1:[port],
/// trusted without a PIN, like `adb reverse`.
class UsbCableLink {
  UsbCableLink._();
  static final instance = UsbCableLink._();

  static const _ch = MethodChannel('mai_an/usb');

  /// The loopback port while the link to the Mac is live, else null.
  final port = ValueNotifier<int?>(null);

  /// off · permission · waiting · live · error (UsbLink.kt).
  String state = 'off';

  /// The Mac's name, once it said hello.
  String? mac;

  bool _started = false;

  Future<void> start() async {
    if (_started || kIsWeb || !Platform.isAndroid) return;
    _started = true;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'status') _apply(call.arguments);
      return null;
    });
    try {
      _apply(await _ch.invokeMethod<Object?>('status'));
    } catch (e) {
      debugPrint('USB link status unavailable: $e');
    }
  }

  void _apply(Object? a) {
    final m = a is Map ? a : const <Object?, Object?>{};
    state = '${m['state'] ?? 'off'}';
    mac = m['mac'] as String?;
    final p = m['port'];
    port.value = state == 'live' && p is num ? p.toInt() : null;
  }
}
