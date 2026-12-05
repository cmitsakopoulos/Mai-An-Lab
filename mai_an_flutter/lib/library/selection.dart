import 'package:flutter/foundation.dart';

import '../data/library_repository.dart';

/// library.py's multi-select state (`_selection_mode`,
/// `_selected_tracks_meta`): opened from a track's long-press menu with
/// that track ticked, shared by every view. Tracks keep the order they were
/// picked in, which is the order Play and Add to Queue use.
///
/// A song this phone lacks (4.5) can be ticked too, to be downloaded; it is
/// kept apart from the files, which are what every other action uses.
class SelectionController extends ChangeNotifier {
  bool active = false;
  final Map<String, Track> _picked = {};

  /// What a row is picked by: its file's path, or its song for a grey row.
  static String keyOf(Track t) => t.path.isNotEmpty
      ? t.path
      : (t.songUid == null ? '' : 'song:${t.songUid}');

  int get count => _picked.length;
  bool contains(String key) => _picked.containsKey(key);

  /// The files in the selection, in the order they were picked.
  List<Track> get tracks => [
    for (final t in _picked.values)
      if (t.path.isNotEmpty) t,
  ];

  /// The songs in the selection that this phone has no file of.
  List<Track> get grey => [
    for (final t in _picked.values)
      if (!t.onPhone) t,
  ];

  /// `_enable_selection_mode`.
  void enable([Track? first]) {
    active = true;
    _picked.clear();
    if (first != null && keyOf(first).isNotEmpty) _picked[keyOf(first)] = first;
    notifyListeners();
  }

  /// `_exit_selection_mode`.
  void exit() {
    if (!active && _picked.isEmpty) return;
    active = false;
    _picked.clear();
    notifyListeners();
  }

  /// `_toggle_track_selection`.
  void toggle(Track t) {
    final k = keyOf(t);
    if (k.isEmpty) return;
    if (_picked.remove(k) == null) _picked[k] = t;
    notifyListeners();
  }
}
