/// Which roads there are at the end of the playing song, and what becomes of
/// them when a turn is taken (docs/PLAYER_REDESIGN.md).
///
/// One set of rules for the phone's road and the Companion's, whichever of
/// them plays. It holds no songs: the caller knows what waits on each road.
library;

/// Where a side road leads.
enum WayKind {
  /// Somewhere new. Looked at before it is taken.
  offer,

  /// Back to the listener's own queue.
  home,

  /// Back onto the route that was left last.
  left,
}

/// A road at the fork.
class Way {
  const Way(this.label, [this.kind = WayKind.offer]);

  static const home = Way('My queue', WayKind.home);

  /// The route that was left, by its name. An older version kept none.
  factory Way.left(String label) =>
      Way(label.isEmpty ? 'Last route' : label, WayKind.left);

  final String label;
  final WayKind kind;

  Map<String, Object?> toJson() => {'label': label, 'kind': kind.name};

  static Way? fromJson(Object? raw) => switch (raw) {
    {'label': final String label} => Way(
      label,
      WayKind.values.asNameMap()[raw['kind']] ?? WayKind.offer,
    ),
    _ => null,
  };

  @override
  bool operator ==(Object other) =>
      other is Way && other.label == label && other.kind == kind;

  @override
  int get hashCode => Object.hash(label, kind);

  @override
  String toString() => '$label (${kind.name})';
}

/// A turn that was just taken at a fork.
class ForkTurn {
  const ForkTurn({required this.fork, this.taken, this.main});

  /// The roads there are now.
  final SongFork fork;

  /// Which of the roads before it went. Null when it wasn't one of them.
  final int? taken;

  /// Which of the roads now is the one that was straight ahead, if it still
  /// leads anywhere.
  final int? main;
}

/// The roads that leave the main one at the end of a song: at most two, the
/// first to the left.
class SongFork {
  const SongFork(this.ways, {this.mirrored = false});

  /// A new song's roads. One leads to where the listener has been, if there
  /// is such a place; the rest are the new ways [found], nearest first.
  /// [on]: the route being followed, null on the own queue. [left]: the route
  /// that was left last.
  factory SongFork.offer(Iterable<String> found, {String? on, String? left}) {
    if (on != null) {
      final other = found.where((l) => l != on).firstOrNull;
      return SongFork([
        if (other != null) Way(other),
        Way.home,
      ], mirrored: other == null);
    }
    final back = left == null ? null : Way.left(left);
    return SongFork([
      ?back,
      for (final l
          in found.where((l) => l != back?.label).take(back == null ? 2 : 1))
        Way(l),
    ]);
  }

  final List<Way> ways;

  /// A single road turns right, not left.
  final bool mirrored;

  /// Whether the road [i] turns left.
  bool turnsLeft(int i) => ways.length == 1 ? !mirrored : i == 0;

  /// The queue took a turn at this fork, onto the route [on] or, when that is
  /// null, onto the own queue. The view turns with it: the road that was
  /// ahead goes to the far side of the one taken, and what else was on offer
  /// to the near side. [away]: a route was being followed before; [left]: the
  /// route that was left last, now.
  ForkTurn turned({required String? on, required bool away, String? left}) {
    final taken = ways.indexWhere(
      (w) => on == null
          ? w.kind == WayKind.home
          : w.kind != WayKind.home && w.label == on,
    );
    final ahead = !away
        ? Way.home
        : left == null
        ? null
        : Way.left(left);
    final rest = [
      for (final (i, w) in ways.indexed)
        if (i != taken && w.label != on && w.label != ahead?.label)
          if (w.kind != WayKind.home || on != null) w,
    ];
    // Straight from one route to another, the queue keeps its road even if it
    // had none.
    if (on != null && away && !rest.contains(Way.home)) {
      rest.insert(0, Way.home);
    }
    final near = rest.firstOrNull;
    final right = taken >= 0 && !turnsLeft(taken);
    final (a, b) = right ? (ahead, near) : (near, ahead);
    final now = [?a, ?b];
    return ForkTurn(
      fork: SongFork(now, mirrored: a == null),
      taken: taken < 0 ? null : taken,
      main: ahead == null ? null : now.indexOf(ahead),
    );
  }

  Map<String, Object?> toJson() => {
    'ways': [for (final w in ways) w.toJson()],
    'mirrored': mirrored,
  };

  static SongFork fromJson(Object? raw) => SongFork(
    raw is Map && raw['ways'] is List
        ? [for (final w in (raw['ways'] as List).take(2)) ?Way.fromJson(w)]
        : const [],
    mirrored: raw is Map && raw['mirrored'] == true,
  );
}
