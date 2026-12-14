/// Flutter's `ChangeNotifier`, without Flutter, so the Soulseek session
/// runs the same on the phone and in the Companion (5.2 D25). The phone
/// hands these to its widgets through a `Listenable` adapter
/// (mai_an_flutter/lib/soulseek/soulseek_listenable.dart).
class Notifier {
  final _listeners = <void Function()>[];

  bool get hasListeners => _listeners.isNotEmpty;

  void addListener(void Function() listener) => _listeners.add(listener);

  void removeListener(void Function() listener) => _listeners.remove(listener);

  /// Calls every listener added before this call and not removed since, as
  /// Flutter does.
  void notifyListeners() {
    for (final listener in List.of(_listeners)) {
      if (_listeners.contains(listener)) listener();
    }
  }

  void dispose() => _listeners.clear();
}

/// Where the Soulseek code writes what it can't tell the user (a failed
/// cleanup, a store that couldn't be read). The phone points it at
/// `debugPrint`.
void Function(String message) soulseekLog = _print;

// ignore: avoid_print
void _print(String message) => print(message);
