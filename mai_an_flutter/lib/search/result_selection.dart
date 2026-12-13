import 'package:flutter/foundation.dart';

/// Search's multi-select, built like the Library's [SelectionController]
/// (`lib/library/selection.dart`): opened from a row's long press with that
/// row ticked, results kept in the order they were picked (the order a
/// batch download uses). 5.2 R2, U8.
class ResultSelection extends ChangeNotifier {
  ResultSelection({required this.fallbackSource});

  /// The current source, for results that don't name theirs.
  final String Function() fallbackSource;

  bool _active = false;
  final Map<String, Map<String, Object?>> _picked = {};

  bool get active => _active;
  int get count => _picked.length;

  /// The picked results, in the order they were picked.
  List<Map<String, Object?>> get records => List.unmodifiable(_picked.values);

  /// What a result is picked by.
  String keyOf(Map<String, Object?> r) =>
      '${r['source'] ?? fallbackSource()}:${r['media_type'] ?? 'track'}:'
      '${r['id'] ?? ''}';

  /// Tracks and albums (folders) can be picked; artists and list rows can't.
  static bool isSelectable(Map<String, Object?> r) {
    final t = '${r['media_type'] ?? ''}';
    return t == 'track' || t == 'album';
  }

  bool contains(Map<String, Object?> r) => _picked.containsKey(keyOf(r));

  /// Turns selection on, with [first] ticked when given. Returns whether it
  /// was off before (the caller's cue for a haptic).
  bool enable([Map<String, Object?>? first]) {
    if (first != null && !isSelectable(first)) return false;
    final wasOff = !_active;
    _active = true;
    if (first != null) _flip(first);
    notifyListeners();
    return wasOff;
  }

  void exit() {
    if (!_active && _picked.isEmpty) return;
    _active = false;
    _picked.clear();
    notifyListeners();
  }

  /// Returns whether anything changed.
  bool toggle(Map<String, Object?> r) {
    if (!isSelectable(r)) return false;
    _flip(r);
    notifyListeners();
    return true;
  }

  /// Ticks every selectable result in [rows]; returns how many were added.
  int addAll(Iterable<Map<String, Object?>> rows) {
    var added = 0;
    for (final r in rows) {
      if (!isSelectable(r)) continue;
      final k = keyOf(r);
      if (!_picked.containsKey(k)) {
        _picked[k] = r;
        added++;
      }
    }
    notifyListeners();
    return added;
  }

  void _flip(Map<String, Object?> r) {
    final k = keyOf(r);
    if (_picked.remove(k) == null) _picked[k] = r;
  }
}
