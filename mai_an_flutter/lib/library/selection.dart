import 'package:flutter/foundation.dart';

import '../data/library_repository.dart';

/// library.py's multi-select state (`_selection_mode`,
/// `_selected_tracks_meta`): opened by holding a track and moving on over
/// others, or from its long-press menu with that track ticked; shared by every
/// view. Tracks keep the order they were picked in, which is the order Play
/// and Add to Queue use; those picked in one sweep are in the list's order.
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

  /// Every song in the selection, in the order they were picked.
  List<Track> get all => List.of(_picked.values);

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

  /// `_enable_selection_mode`. While selecting it only ticks [first]: what is
  /// ticked stays.
  void enable([Track? first]) {
    if (!active) _picked.clear();
    active = true;
    if (first != null) _tick(first);
    notifyListeners();
  }

  void _tick(Track t) {
    final k = keyOf(t);
    if (k.isNotEmpty) _picked[k] ??= t;
  }

  /// Whether every one of [songs] is ticked, and there is one.
  bool hasAll(Iterable<Track> songs) =>
      songs.isNotEmpty && songs.every((t) => _picked.containsKey(keyOf(t)));

  /// Ticks all of [songs], or with [on] false none of them.
  void setAll(Iterable<Track> songs, {bool on = true}) {
    active = true;
    for (final t in songs) {
      on ? _tick(t) : _picked.remove(keyOf(t));
    }
    notifyListeners();
  }

  /// What was ticked before the sweep under way, and whether it ticks.
  Map<String, Track>? _before;
  bool _ticks = true;

  /// A finger held on [first] begins to sweep over the rows ([sweep]). From a
  /// ticked row it unticks.
  void startSweep(Track first) {
    if (!active) _picked.clear();
    active = true;
    _before = Map.of(_picked);
    _ticks = !contains(keyOf(first));
    notifyListeners();
  }

  /// The sweep covers [songs] now: those, and nothing else since it began.
  void sweep(Iterable<Track> songs) {
    final before = _before;
    if (before == null) return;
    _picked
      ..clear()
      ..addAll(before);
    for (final t in songs) {
      _ticks ? _tick(t) : _picked.remove(keyOf(t));
    }
    notifyListeners();
  }

  void endSweep() => _before = null;

  /// `_exit_selection_mode`.
  void exit() {
    if (!active && _picked.isEmpty) return;
    active = false;
    _before = null;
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
