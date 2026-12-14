/// Keeps rows where they are while better ones keep arriving (5.2 P3).
///
/// Soulseek answers stream in for a while and each one can change the
/// ranking; re-sorting every time moves the row under the finger. While
/// [arrange] is told to hold, rows already shown keep their order, rows
/// that rank below every shown row are added at the end, and rows that
/// would rank above some shown row are held back and counted in
/// [pending] ("N better matches — show"). Without hold (or after
/// [release]) the list is the plain ranking again.
class StableOrder {
  List<String> _shown = const [];
  int _pending = 0;

  /// Better matches held back by the last [arrange].
  int get pending => _pending;

  /// [sorted] is best first; rows are told apart by their `id`.
  List<Map<String, Object?>> arrange(
    List<Map<String, Object?>> sorted, {
    required bool hold,
  }) {
    if (!hold || _shown.isEmpty) {
      _shown = [for (final m in sorted) _id(m)];
      _pending = 0;
      return sorted;
    }
    final rank = <String, int>{for (final (i, m) in sorted.indexed) _id(m): i};
    final shownSet = _shown.toSet();
    // Shown rows still in the list (a filter may have removed some).
    final kept = [
      for (final id in _shown)
        if (rank.containsKey(id)) id,
    ];
    var worst = -1;
    for (final id in kept) {
      final r = rank[id]!;
      if (r > worst) worst = r;
    }
    final out = [for (final id in kept) sorted[rank[id]!]];
    final added = <String>[];
    var held = 0;
    for (final (i, m) in sorted.indexed) {
      final id = _id(m);
      if (shownSet.contains(id)) continue;
      if (i < worst) {
        held++;
      } else {
        out.add(m);
        added.add(id);
      }
    }
    _shown = [...kept, ...added];
    _pending = held;
    return out;
  }

  /// The next [arrange] shows the plain ranking (the user asked for the
  /// better matches, or changed the sort or filters).
  void release() {
    _shown = const [];
    _pending = 0;
  }

  static String _id(Map<String, Object?> m) => '${m['id']}';
}
