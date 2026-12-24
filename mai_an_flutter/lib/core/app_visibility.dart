import 'package:flutter/widgets.dart';

/// Whether Mai-An is on the screen, told once per change.
///
/// From the states themselves and not AppLifecycleListener's onShow: when
/// Android closed the screen but kept the app alive (Stay reachable, or a
/// swipe from recents), the next screen arrives as "resumed" straight from
/// "detached", with no onShow. What listened for onShow alone still thought
/// the app was away.
class AppVisibility {
  AppVisibility({
    required bool visible,
    required this.onShown,
    required this.onHidden,
    VoidCallback? onResume,
  }) : _visible = visible {
    _listener = AppLifecycleListener(
      onStateChange: _changed,
      onResume: onResume,
    );
  }

  final VoidCallback onShown;
  final VoidCallback onHidden;
  late final AppLifecycleListener _listener;

  bool get visible => _visible;
  bool _visible;

  void _changed(AppLifecycleState state) {
    final now = switch (state) {
      // Inactive is still on the screen: a dialog, split screen, the shade.
      AppLifecycleState.resumed || AppLifecycleState.inactive => true,
      AppLifecycleState.hidden || AppLifecycleState.paused => false,
      // No screen left; hidden came before it.
      AppLifecycleState.detached => _visible,
    };
    if (now == _visible) return;
    _visible = now;
    now ? onShown() : onHidden();
  }

  void dispose() => _listener.dispose();
}
