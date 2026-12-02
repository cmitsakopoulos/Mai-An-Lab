import 'app_update.dart' show formatBytes;

/// What moving a lot of data to or from the Mac costs right now
/// (REMOTE_PARITY_PLAN.md, point 7 and A5).
///
/// Over USB or the home network nothing: no notice. Over the remote link
/// it can cost two things: a **relay** (slower, and the relay carries every
/// byte) and **mobile data**. A direct remote path on Wi-Fi costs neither.
/// Nothing is forbidden; heavy jobs on a costly path say what they'll move
/// and follow the "Heavy jobs away from home" setting ([HeavyAway]).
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

/// The "Heavy jobs away from home" setting.
enum HeavyAway {
  /// Say what it costs and ask (the default). Automatic jobs wait for a
  /// yes: tracks the Mac sent are offered, not downloaded.
  ask('ask', 'Ask each time'),

  /// Go ahead, always.
  always('always', 'Always'),

  /// Automatic jobs wait until the phone is home (USB, home network). Jobs
  /// you start yourself still say what they cost and ask.
  homeOnly('home', 'Only on home network or USB');

  const HeavyAway(this.wire, this.label);
  final String wire;
  final String label;

  static const pref = 'companion_heavy_away';

  static HeavyAway parse(Object? v) =>
      values.firstWhere((h) => h.wire == v, orElse: () => ask);
}

/// What a heavy job should do now.
enum HeavyVerdict {
  /// Free path, or the setting says always.
  go,

  /// Say what it costs and wait for a yes.
  ask,

  /// An automatic job: wait for home. (One the user starts asks.)
  wait,
}

/// The verdict for a job on [cost] (null: USB or home network) under
/// [policy]. [automatic]: nobody asked for it just now.
HeavyVerdict heavyVerdict(
  LinkCost? cost,
  HeavyAway policy, {
  required bool automatic,
}) {
  if (cost == null || !cost.costly || policy == HeavyAway.always) {
    return HeavyVerdict.go;
  }
  return automatic && policy == HeavyAway.homeOnly
      ? HeavyVerdict.wait
      : HeavyVerdict.ask;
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
