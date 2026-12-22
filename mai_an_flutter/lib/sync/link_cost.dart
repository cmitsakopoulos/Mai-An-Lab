import 'app_update.dart' show formatBytes;

/// What moving a lot of data to or from the Mac costs right now
/// (REMOTE_PARITY_PLAN.md, point 7 and A5).
///
/// Over USB or the home network nothing: no notice. Over the remote link
/// it can cost two things: a **relay** (slower, and the relay carries every
/// byte) and **mobile data**. A direct remote path on Wi-Fi costs neither.
/// Nothing is forbidden: jobs that run by themselves wait for a free path,
/// and jobs you start on a costly one say what they'll move ([heavyVerdict]).
class LinkCost {
  const LinkCost({required this.relayed, required this.metered});
  final bool relayed;
  final bool metered;

  bool get costly => relayed || metered;

  /// "through a relay, on mobile data".
  String get how => [
    if (relayed) 'through a relay',
    if (metered) 'on mobile data',
  ].join(', ');

  /// "About 120 MB, through a relay, on mobile data." [bytes] unknown or 0:
  /// no figure.
  String notice(int? bytes) {
    final h = how;
    final size = bytes != null && bytes > 0
        ? 'About ${formatBytes(bytes)}'
        : '';
    if (size.isEmpty) return '${h[0].toUpperCase()}${h.substring(1)}.';
    return '$size, $h.';
  }

  @override
  bool operator ==(Object other) =>
      other is LinkCost && other.relayed == relayed && other.metered == metered;
  @override
  int get hashCode => Object.hash(relayed, metered);
}

/// What a heavy job should do now.
enum HeavyVerdict {
  /// A free path: USB, the home network, or a direct path that isn't on
  /// mobile data.
  go,

  /// A job the user started, on a costly path: say what it moves and wait
  /// for a yes.
  ask,

  /// An automatic job on a costly path: wait for a free one.
  wait,
}

/// The verdict for a job on [cost] (null: USB or home network).
/// [automatic]: nobody asked for it just now. One rule, no setting (5.3
/// C5, which replaced "Heavy jobs away from home"): what runs by itself
/// waits for a free path; what you start yourself says what it moves and
/// asks. Playing is Stream songs alone.
HeavyVerdict heavyVerdict(LinkCost? cost, {required bool automatic}) {
  if (cost == null || !cost.costly) return HeavyVerdict.go;
  return automatic ? HeavyVerdict.wait : HeavyVerdict.ask;
}

/// The sum of the transfers' `size` (the Mac sends it from 3.1), or null
/// when one lacks it.
int? transfersSize(Iterable<Map<String, Object?>> transfers) {
  var n = 0;
  for (final t in transfers) {
    final s = t['size'];
    if (s is! num) return null;
    n += s.toInt();
  }
  return n;
}
