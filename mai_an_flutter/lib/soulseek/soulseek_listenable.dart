import 'package:flutter/foundation.dart';
import 'package:mai_an_core/soulseek/notifier.dart';

/// The shared Soulseek objects (mai_an_core, 5.2 F8) as Flutter
/// [Listenable]s, for `ListenableBuilder` and `Listenable.merge`.
extension NotifierListenable on Notifier {
  Listenable get listenable => _adapters[this] ??= _NotifierListenable(this);
}

final _adapters = Expando<Listenable>('NotifierListenable');

class _NotifierListenable implements Listenable {
  _NotifierListenable(this._notifier);
  final Notifier _notifier;

  @override
  void addListener(VoidCallback listener) => _notifier.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      _notifier.removeListener(listener);
}
