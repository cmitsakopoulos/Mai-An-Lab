import 'dart:math' as math;

/// How fast song parts move to or from one device, and so how big the next
/// one should be (5.3). A part that takes longer than its caller waits is
/// lost whole, so on a weak link 512 KB parts never arrived at all: small
/// ones do, and each one that arrived is kept.
///
/// Parts start at [first], double while they are quick, and shrink so that
/// one takes about [aim] once they are slow.
class LinkPace {
  LinkPace({DateTime Function()? clock}) : _now = clock ?? DateTime.now;

  static const least = 32 << 10;
  static const first = 128 << 10;
  static const most = 512 << 10;

  static const aim = Duration(seconds: 4);

  /// Under this a part is quick, and the next may be twice the size.
  static const quick = Duration(seconds: 2);

  /// Over this a part is slow, and the next is cut to [aim].
  static const slow = Duration(seconds: 6);

  /// Less than this (kbit/s) and a song in AAC 256 pauses: a weak link.
  static const weakKbps = 256;

  /// What was learned of a link is old after this: it may be another
  /// network by now.
  static const forgets = Duration(minutes: 10);

  /// How long after the last sign of it a link still counts as weak.
  static const weakFor = Duration(minutes: 2);

  static final _of = <String, LinkPace>{};

  /// The pace of parts from (or to) [device], shared by every song.
  static LinkPace of(String device) => _of.putIfAbsent(device, LinkPace.new);

  /// Forgets every device (tests).
  static void forget() => _of.clear();

  final DateTime Function() _now;
  int _part = first;
  DateTime? _at, _weakAt;

  /// How many bytes to ask for next.
  int get part {
    final at = _at;
    if (at != null && _now().difference(at) > forgets) _part = first;
    return _part;
  }

  /// How many bytes to ask for first of a song: about a second's worth at
  /// the speed seen lately, so that it starts soon. When that isn't known
  /// (a while ago, or on another network) at most [first].
  int get opening => math.min(part, math.max(first, (kbps ?? 0) * 125));

  /// Too slow for a song just now.
  bool get weak {
    final at = _weakAt;
    return at != null && _now().difference(at) < weakFor;
  }

  double? _kbps;

  /// How much came lately, in kbit/s, late parts counting most. Null when
  /// not known, or not lately.
  int? get kbps {
    final at = _at;
    return at == null || _now().difference(at) > weakFor
        ? null
        : _kbps?.round();
  }

  /// A part of [bytes] took [ms].
  void moved(int bytes, int ms) {
    if (bytes <= 0) return;
    // A small part's time is mostly the round trip.
    if (bytes >= least) {
      final now = bytes * 8 / math.max(1, ms), was = kbps;
      _kbps = was == null ? now : was * .5 + now * .5;
    }
    final now = part;
    _at = _now();
    if (ms > slow.inMilliseconds) {
      final fits = bytes * aim.inMilliseconds ~/ ms;
      _part = math.min(now, math.max(least, fits));
    } else if (ms < quick.inMilliseconds && bytes >= now) {
      _part = math.min(most, now * 2);
    }
    // A small part's time is mostly the round trip: only one that took a
    // while says the link is weak, and only a fair-sized one that it isn't.
    final enough = bytes * 8 >= weakKbps * ms;
    if (!enough && ms >= quick.inMilliseconds) {
      _weakAt = _at;
    } else if (enough && bytes >= least) {
      _weakAt = null;
    }
  }

  /// A part of [bytes] was given up on.
  void gaveUp(int bytes) {
    final now = part;
    _at = _weakAt = _now();
    _part = math.min(now, math.max(least, bytes ~/ 8));
  }
}
