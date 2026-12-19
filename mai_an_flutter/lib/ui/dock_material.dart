import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'tokens.dart';

/// The iPhone's bottom chrome (compact player and tab bar) as one Apple HIG
/// material: thick enough that labels stay legible over busy rows, opaque
/// with Reduce Transparency, and a stronger edge with Increase Contrast.
///
/// Flutter reports Increase Contrast ([MediaQuery.highContrastOf]) and
/// Reduce Motion, but not Reduce Transparency; the Runner sends that on the
/// `mai_an/accessibility` channel.
abstract final class DockMaterial {
  /// iOS Reduce Transparency, as the Runner last reported it.
  static final reduceTransparency = ValueNotifier<bool>(false);

  static const _channel = MethodChannel('mai_an/accessibility');
  static bool _listening = false;

  /// Starts following Reduce Transparency (iOS only; idempotent).
  static void listen() {
    if (_listening || defaultTargetPlatform != TargetPlatform.iOS) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'reduceTransparency') {
        reduceTransparency.value = call.arguments == true;
      }
      return null;
    });
    _channel
        .invokeMethod<bool>('reduceTransparency')
        .then((on) => reduceTransparency.value = on == true)
        .catchError((Object _) => false);
  }

  /// The thinnest the dock gets: below this, rows scrolling behind it read
  /// through its labels (HIG Materials: thicker materials for text).
  static const darkFloor = 0.82;
  static const lightFloor = 0.88;
  static const contrastFloor = 0.95;

  /// The dock's opacity from the user's glass setting [user].
  static double opacity({
    required double user,
    required bool light,
    required bool highContrast,
    required bool reduceTransparency,
  }) {
    if (reduceTransparency) return 1;
    final floor = highContrast
        ? contrastFloor
        : (light ? lightFloor : darkFloor);
    return user < floor ? floor : user;
  }

  /// The dock's outer edge with Increase Contrast (null: the usual edge).
  static Color? edge({required bool light, required bool highContrast}) =>
      highContrast
      ? (light ? const Color(0xFF6E6E73) : const Color(0xFF8E8E93))
      : null;

  /// WCAG contrast ratio between two opaque colours.
  static double contrast(Color a, Color b) {
    final la = a.computeLuminance(), lb = b.computeLuminance();
    final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
    return (hi + 0.05) / (lo + 0.05);
  }

  /// [c] moved toward [ink] until it reaches [min] contrast on [bg]: an
  /// artwork tint that is too dark for its glyph keeps its hue but lifts.
  static Color legible(Color c, Color bg, {double min = 3, Color? ink}) {
    final solid = c.withValues(alpha: 1);
    final target =
        ink ?? (bg.computeLuminance() < .5 ? Tokens.text : Tokens.bg);
    for (var t = 0.0; t <= 1.0; t += 0.1) {
      final mixed = Color.lerp(solid, target, t)!;
      if (contrast(mixed, bg) >= min) return mixed;
    }
    return target;
  }
}
