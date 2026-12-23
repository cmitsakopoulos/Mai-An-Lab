import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;

import '../network/hub_stage.dart';
import '../ui/tokens.dart';
import 'chat_page.dart' show FriendAvatar, friendSeen;

/// A friend as the Hub shows them.
@immutable
class HubFriend {
  const HubFriend({
    required this.id,
    required this.name,
    this.asks = false,
    this.invited = false,
    this.leads = false,
    this.follows = false,
    this.playing = false,
    this.song,
    this.unread = 0,
    this.seen = 0,
    this.about = '',
  });

  final String id, name;

  /// Wants to be friends; you asked and they haven't answered.
  final bool asks, invited;

  /// You listen along with them; they listen along with you.
  final bool leads, follows;
  final bool playing;

  /// What they play, or paused.
  final String? song;
  final int unread, seen;

  /// When you were last in touch, in words.
  final String about;

  /// Something is going on: they stand on the inner orbit.
  bool get live => asks || active;

  /// They play something, or listen with you.
  bool get active => leads || follows || playing;

  int get _rank => asks
      ? 0
      : leads || follows
      ? 1
      : playing
      ? 2
      : unread > 0
      ? 3
      : invited
      ? 5
      : 4;

  static int byInterest(HubFriend a, HubFriend b) {
    final r = a._rank.compareTo(b._rank);
    if (r != 0) return r;
    final s = b.seen.compareTo(a.seen);
    return s != 0 ? s : a.name.compareTo(b.name);
  }

  /// The words under them.
  String get line => asks
      ? 'Wants to be friends'
      : leads
      ? 'Listening along'
      : follows
      ? 'Listening with you'
      : playing
      ? song ?? 'Playing'
      : invited
      ? 'Invited'
      : '';

  /// Every friend in the runtime's [state] (`/api/friends`), with the
  /// unread messages of [chats], the most interesting first.
  static List<HubFriend> read(
    Map<String, Object?> state,
    List<Map<String, Object?>> chats,
  ) {
    List<Map<Object?, Object?>> maps(Object? v) => [
      for (final x in (v as List?) ?? const [])
        if (x is Map) x,
    ];
    final listen = (state['listen'] as Map?) ?? const {};
    final leader = (listen['following'] as Map?)?['friend'];
    final followers = {for (final x in maps(listen['leading'])) x['friend']};
    final now = {for (final x in maps(state['now'])) x['friend']: x};
    final unread = {
      for (final c in chats) c['identity']: (c['unread'] as num?)?.toInt() ?? 0,
    };
    return [
      for (final x in maps(state['friends']))
        if (x['state'] case 'friend' || 'pendingIn' || 'pendingOut')
          HubFriend(
            id: '${x['identity']}',
            name: '${x['name'] ?? ''}',
            asks: x['state'] == 'pendingIn',
            invited: x['state'] == 'pendingOut',
            leads: leader != null && leader == x['identity'],
            follows: followers.contains(x['identity']),
            playing: now[x['identity']]?['playing'] == true,
            song: switch (now[x['identity']]?['song']) {
              final Map<Object?, Object?> s => '${s['title']}',
              _ => null,
            },
            unread: unread[x['identity']] ?? 0,
            seen: (x['last_seen'] as num?)?.toInt() ?? 0,
            about: friendSeen(x.cast<String, Object?>()),
          ),
    ]..sort(byInterest);
  }
}

/// Who of [all] stands where: those with something going on [near], the
/// next [far], and how many more there are behind "+N". However many
/// friends there are, the stage never holds more than fit on it.
({List<HubFriend> near, List<HubFriend> far, int more}) seatFriends(
  List<HubFriend> all,
  ({int near, int far}) room,
) {
  final near = [
    for (final f in all)
      if (f.live) f,
  ].take(room.near).toList();
  final rest = [
    for (final f in all)
      if (!near.contains(f)) f,
  ];
  if (rest.length <= room.far) return (near: near, far: rest, more: 0);
  final far = rest.take(room.far - 1).toList();
  return (near: near, far: far, more: rest.length - far.length);
}

/// The friends around you (docs/HUB_REDESIGN.md). One who starts to play
/// comes closer, and goes back when it stops; a line joins you only while
/// you listen together.
class FriendsOrbit extends StatefulWidget {
  const FriendsOrbit({
    super.key,
    required this.friends,
    required this.onOpen,
    required this.onAll,
    required this.onAdd,
    this.show = kAlwaysCompleteAnimation,
  });

  final List<HubFriend> friends;
  final void Function(HubFriend) onOpen;

  /// The Friends page, from the middle and "+N".
  final VoidCallback onAll;
  final VoidCallback onAdd;
  final Animation<double> show;

  @override
  State<FriendsOrbit> createState() => _FriendsOrbitState();
}

class _FriendsOrbitState extends State<FriendsOrbit>
    with SingleTickerProviderStateMixin {
  static const _me = '+me', _more = '+more', _add = '+add';
  static const _rippleFor = 0.9;

  /// " :(" that a line break can't take apart.
  static const _sad = '\u00a0:\u2060(';

  double _base = 0, _run = 0;
  final _time = ValueNotifier<double>(0);
  late final Ticker _ticker = createTicker((d) {
    _run = d.inMicroseconds / 1e6;
    _time.value = _base + _run;
    _ripples.removeWhere((_, t) => _time.value - t >= _rippleFor);
    if (!_wants) _stop();
  });

  /// Who just started, changed the song, or joined in: since when.
  final _ripples = <String, double>{};
  bool _still = false;

  bool get _together => widget.friends.any((f) => f.leads || f.follows);
  bool get _wants => !_still && (_ripples.isNotEmpty || _together);

  void _stop() {
    _ticker.stop();
    _base += _run;
    _run = 0;
  }

  void _sync() {
    if (_wants && !_ticker.isActive) {
      _ticker.start();
    } else if (!_wants && _ticker.isActive) {
      _stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
    if (_still) _ripples.clear();
    _sync();
  }

  @override
  void didUpdateWidget(FriendsOrbit old) {
    super.didUpdateWidget(old);
    if (!_still) {
      final was = {for (final f in old.friends) f.id: f};
      for (final f in widget.friends) {
        final w = was[f.id];
        if (f.live &&
            (w == null ||
                !w.live ||
                (f.playing && w.song != f.song) ||
                f.unread > w.unread)) {
          _ripples[f.id] = _base + _run;
        }
      }
    }
    _sync();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _time.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final tones = context.tones;
    return LayoutBuilder(
      builder: (context, box) {
        final seats = seatFriends(
          widget.friends,
          friendRoom(HubRoom(box.biggest)),
        );
        final shown = [...seats.near, ...seats.far];
        final none = widget.friends.isEmpty;
        final quiet = none
            ? 'No friends here yet$_sad'
            : widget.friends.any((f) => f.active)
            ? ''
            : 'No friends active currently$_sad';
        return HubStage(
          middle: _me,
          show: widget.show,
          nodes: [
            HubStageNode(
              id: _me,
              name: 'You',
              sub: quiet,
              said: quiet.isEmpty ? 'You: your friends' : 'You. $quiet',
              face: (r) =>
                  HubDisc(icon: Icons.person_rounded, r: r, tint: accent),
              onTap: widget.onAll,
            ),
            for (final f in shown)
              HubStageNode(
                id: f.id,
                name: f.name,
                sub: f.line,
                subColor: f.live ? accent : null,
                said: [
                  f.name,
                  f.line.isEmpty ? f.about : f.line,
                  if (f.unread > 0) '${f.unread} new messages',
                ].where((s) => s.isNotEmpty).join(', '),
                dim: f.invited,
                badge: f.asks
                    ? '!'
                    : f.unread > 0
                    ? (f.unread > 99 ? '99+' : '${f.unread}')
                    : null,
                face: (r) => DecoratedBox(
                  decoration: BoxDecoration(
                    color: tones.bg,
                    shape: BoxShape.circle,
                  ),
                  child: FriendAvatar(name: f.name, size: r * 2),
                ),
                corner: f.playing || f.leads || f.follows
                    ? PlayingBars(
                        key: ValueKey(f.song),
                        color: accent,
                        joined: !f.playing,
                      )
                    : null,
                onTap: () => widget.onOpen(f),
              ),
            if (seats.more > 0)
              HubStageNode(
                id: _more,
                name: 'All friends',
                said: '${seats.more} more friends',
                face: (r) => DecoratedBox(
                  decoration: BoxDecoration(
                    color: tones.surface2,
                    shape: BoxShape.circle,
                    border: Border.all(color: tones.glassEdge),
                  ),
                  child: Center(
                    child: Text(
                      '+${seats.more}',
                      textScaler: TextScaler.noScaling,
                      style: TextStyle(
                        color: tones.text,
                        fontSize: r * 0.6,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                onTap: widget.onAll,
              ),
            if (none)
              HubStageNode(
                id: _add,
                name: 'Add a friend',
                said: 'Add a friend',
                face: (r) => HubDisc(
                  icon: Icons.add_rounded,
                  r: r,
                  tint: accent,
                  dashed: true,
                ),
                onTap: widget.onAdd,
              ),
          ],
          place: (room) => placeFriends(
            room,
            me: _me,
            near: [for (final f in seats.near) f.id],
            far: [
              for (final f in seats.far) f.id,
              if (seats.more > 0) _more,
              if (none) _add,
            ],
            live: {
              for (final f in seats.far)
                if (f.live) f.id,
            },
          ),
          painter: (places, moving) => _OrbitPainter(
            places: places,
            time: _time,
            moving: moving,
            ripples: _ripples,
            leaders: [
              for (final f in shown)
                if (f.leads) f.id,
            ],
            followers: [
              for (final f in shown)
                if (f.follows) f.id,
            ],
            inner: seats.near.isNotEmpty && seats.far.isNotEmpty,
            outer: seats.far.isNotEmpty,
            accent: accent,
            tones: tones,
            still: _still,
          ),
        );
      },
    );
  }
}

class _OrbitPainter extends CustomPainter {
  _OrbitPainter({
    required this.places,
    required this.time,
    required Listenable moving,
    required this.ripples,
    required this.leaders,
    required this.followers,
    required this.inner,
    required this.outer,
    required this.accent,
    required this.tones,
    required this.still,
  }) : super(repaint: Listenable.merge([time, moving]));

  final ValueGetter<Map<String, HubPlace>> places;
  final ValueListenable<double> time;
  final Map<String, double> ripples;
  final List<String> leaders, followers;
  final bool inner, outer, still;
  final Color accent;
  final SurfaceTones tones;

  @override
  void paint(Canvas canvas, Size size) {
    final at = places();
    final me = at[_FriendsOrbitState._me];
    if (me == null) return;
    final now = time.value;
    // The orbits, as wide as the people on them stand.
    final room = HubRoom(size);
    final (rx, ry) = room.orbit(room.radius(6));
    paintHubGround(
      canvas,
      size,
      me,
      [if (inner) (rx * 0.56, ry * 0.56), if (outer) (rx, ry)],
      glow: accent,
      line: tones.borderSubtle,
    );
    for (final (ids, toMe) in [(leaders, true), (followers, false)]) {
      for (final id in ids) {
        final p = at[id];
        if (p == null) continue;
        final d = p.at - me.at;
        final len = d.distance;
        if (len < me.r + p.r + 12) continue;
        final u = d / len;
        final a = me.at + u * (me.r + 4), b = p.at - u * (p.r + 4);
        canvas.drawLine(
          a,
          b,
          Paint()
            ..strokeWidth = 2
            ..strokeCap = StrokeCap.round
            ..color = accent.withValues(alpha: 0.5 * p.alpha),
        );
        // The song comes from whoever chooses it.
        for (var i = 0; i < 3; i++) {
          final t = still ? (i + 0.5) / 3 : (now / 2.4 + i / 3) % 1;
          final ends = math.min(1.0, math.min(t, 1 - t) * 7) * p.alpha;
          canvas.drawCircle(
            Offset.lerp(a, b, toMe ? 1 - t : t)!,
            3,
            Paint()..color = accent.withValues(alpha: ends),
          );
        }
      }
    }
    for (final e in ripples.entries) {
      final p = at[e.key];
      final q = (now - e.value) / _FriendsOrbitState._rippleFor;
      if (p == null || q <= 0 || q >= 1) continue;
      canvas.drawCircle(
        p.at,
        p.r * (1 + 0.8 * Curves.easeOutCubic.transform(q)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = accent.withValues(alpha: 0.8 * (1 - q) * p.alpha),
      );
    }
  }

  @override
  bool shouldRepaint(_OrbitPainter old) =>
      old.accent != accent ||
      old.tones != tones ||
      old.still != still ||
      old.inner != inner ||
      old.outer != outer ||
      !listEquals(old.leaders, leaders) ||
      !listEquals(old.followers, followers);
}

/// Plays: three bars that dance for a few seconds when a song starts, then
/// stand. They still say it, and cost nothing while they do.
class PlayingBars extends StatefulWidget {
  const PlayingBars({super.key, required this.color, this.joined = false});
  final Color color;

  /// Headphones instead of bars: listening along, nothing playing now.
  final bool joined;

  static const dance = Duration(seconds: 5);

  @override
  State<PlayingBars> createState() => _PlayingBarsState();
}

class _PlayingBarsState extends State<PlayingBars>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: PlayingBars.dance);
  bool _begun = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _c.value = 1;
    } else if (!_begun) {
      _c.forward();
    }
    _begun = true;
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Container(
    width: 20,
    height: 20,
    decoration: BoxDecoration(
      color: widget.color,
      shape: BoxShape.circle,
      border: Border.all(color: context.tones.bg, width: 2),
    ),
    child: widget.joined
        ? Icon(
            Icons.headphones_rounded,
            size: 10,
            color: Tokens.onAccent(widget.color),
          )
        : RepaintBoundary(
            child: CustomPaint(
              painter: _BarsPainter(_c, Tokens.onAccent(widget.color)),
            ),
          ),
  );
}

class _BarsPainter extends CustomPainter {
  _BarsPainter(this.t, this.color) : super(repaint: t);
  final Animation<double> t;
  final Color color;
  static const _rest = [0.55, 1.0, 0.7];

  @override
  void paint(Canvas canvas, Size size) {
    final s = t.value * PlayingBars.dance.inSeconds;
    // The dance dies down into the standing bars.
    final live = (1 - t.value) < 0.2 ? (1 - t.value) / 0.2 : 1.0;
    final p = Paint()
      ..color = color
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.8;
    for (var i = 0; i < 3; i++) {
      final dance = 0.6 + 0.4 * math.sin(s * (7 + i * 1.7) + i * 2);
      final h = 7.0 * (_rest[i] + (dance - _rest[i]) * live);
      final x = size.width / 2 + (i - 1) * 3.2;
      canvas.drawLine(
        Offset(x, size.height / 2 + 3.5),
        Offset(x, size.height / 2 + 3.5 - h),
        p,
      );
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) => old.color != color;
}
