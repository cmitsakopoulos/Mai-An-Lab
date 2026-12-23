import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/network/hub_stage.dart';
import 'package:mai_an_lab/together/friends_orbit.dart';

HubFriend _friend(int i, {bool playing = false, String? song}) =>
    HubFriend(id: 'f$i', name: 'Friend $i', playing: playing, song: song);

/// Stages as they come: small and large phones, on their side, tablets.
const _sizes = [
  Size(360, 190),
  Size(360, 260),
  Size(412, 460),
  Size(524, 200),
  Size(834, 760),
  Size(870, 480),
];

void _apart(Map<String, HubPlace> at, Size size, String why) {
  final all = at.entries.toList();
  for (var i = 0; i < all.length; i++) {
    final a = all[i].value;
    expect(
      (Offset.zero & size).contains(a.at),
      isTrue,
      reason: '$why: ${all[i].key} is on the stage',
    );
    for (var j = i + 1; j < all.length; j++) {
      final b = all[j].value;
      expect(
        (a.at - b.at).distance,
        greaterThan(a.r + b.r),
        reason: '$why: ${all[i].key} and ${all[j].key} apart',
      );
    }
  }
}

Widget _stage(
  List<HubFriend> friends, {
  bool still = false,
  void Function(HubFriend)? open,
  VoidCallback? all,
}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: still),
    child: Scaffold(
      body: Center(
        child: SizedBox(
          width: 412,
          height: 460,
          child: FriendsOrbit(
            friends: friends,
            onOpen: open ?? (_) {},
            onAll: all ?? () {},
            onAdd: () {},
          ),
        ),
      ),
    ),
  ),
);

void main() {
  test('devices stand apart, on the stage, at every size', () {
    for (final size in _sizes) {
      for (var n = 1; n <= (size.height < 220 ? 4 : 8); n++) {
        final at = placeDevices(
          HubRoom(size),
          me: 'me',
          anchor: 'd0',
          others: [for (var i = 0; i < n; i++) 'd$i'],
        );
        expect(at, hasLength(n + 1));
        _apart(at, size, '$size, $n devices');
      }
    }
  });

  test('friends stand apart too, and never more than fit', () {
    for (final size in _sizes) {
      final room = HubRoom(size);
      for (final n in [1, 2, 3, 4, 5, 9, 40, 300]) {
        final seats = seatFriends([
          for (var i = 0; i < n; i++) _friend(i, playing: i < 2),
        ], friendRoom(room));
        final shown = [...seats.near, ...seats.far];
        expect(shown.length + seats.more, n);
        expect(shown.length, lessThanOrEqualTo(14));
        final at = placeFriends(
          room,
          me: 'me',
          near: [for (final f in seats.near) f.id],
          far: [for (final f in seats.far) f.id, if (seats.more > 0) 'more'],
          live: const {'f0', 'f1'},
        );
        _apart(at, size, '$size, $n friends');
      }
    }
  });

  test('a link between two others keeps clear of the middle', () {
    final room = HubRoom(const Size(412, 460));
    for (var n = 2; n <= 8; n++) {
      final at = placeDevices(
        room,
        me: 'me',
        anchor: 'd0',
        others: [for (var i = 0; i < n; i++) 'd$i'],
      );
      for (var i = 1; i < n; i++) {
        final m = hubLink(
          at['d0']!,
          at['d$i']!,
          at['me']!,
        ).computeMetrics().single;
        for (var d = 0.0; d <= m.length; d += 4) {
          expect(
            (m.getTangentForOffset(d)!.position - room.centre).distance,
            greaterThan(at['me']!.r),
            reason: '$n devices, link to d$i',
          );
        }
      }
    }
  });

  test('a move goes around the middle, not through it', () {
    const mid = HubPlace(Offset(200, 200), 40);
    const a = HubPlace(Offset(80, 220), 30), b = HubPlace(Offset(320, 220), 30);
    for (var t = 0.0; t <= 1; t += 0.05) {
      final p = HubPlace.around(a, b, t, from: mid, to: mid);
      expect((p.at - mid.at).distance, greaterThan(100));
    }
    expect(
      HubPlace.around(a, b, 1, from: mid, to: mid).at.dx,
      closeTo(320, .1),
    );
  });

  testWidgets('many friends: the rest are behind a number', (t) async {
    var all = 0;
    HubFriend? opened;
    await t.pumpWidget(
      _stage(
        [for (var i = 0; i < 40; i++) _friend(i)],
        all: () => all++,
        open: (f) => opened = f,
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.textContaining('+'));
    expect(all, 1);
    await t.tap(find.text('Friend 0'));
    expect(opened?.id, 'f0');
  });

  testWidgets('a friend starts to play: it moves, then all stands still', (
    t,
  ) async {
    await t.pumpWidget(_stage([_friend(0), _friend(1), _friend(2)]));
    await t.pumpAndSettle();
    final was = t.getCenter(find.byKey(const ValueKey('f0')));
    await t.pumpWidget(
      _stage([
        _friend(0, playing: true, song: 'Roads'),
        _friend(1),
        _friend(2),
      ]),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(t.binding.hasScheduledFrame, isTrue);
    for (var i = 0; i < 70; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(t.getCenter(find.byKey(const ValueKey('f0'))), isNot(was));
    // It still plays; nothing on the stage runs for it.
    expect(t.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('nobody active: it says so, until someone plays', (t) async {
    final quiet = find.textContaining('No friends active currently');
    await t.pumpWidget(_stage([_friend(0), _friend(1)]));
    await t.pumpAndSettle();
    expect(quiet, findsOneWidget);
    await t.pumpWidget(_stage([_friend(0, playing: true), _friend(1)]));
    await t.pump(const Duration(seconds: 6));
    expect(quiet, findsNothing);
    await t.pumpWidget(_stage(const []));
    await t.pumpAndSettle();
    expect(find.textContaining('No friends here yet'), findsOneWidget);
  });

  testWidgets('a page making room carries everyone along', (t) async {
    Widget at(double height) => MaterialApp(
      home: Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          width: 412,
          height: height,
          child: FriendsOrbit(
            friends: [_friend(0), _friend(1), _friend(2)],
            onOpen: (_) {},
            onAll: () {},
            onAdd: () {},
          ),
        ),
      ),
    );
    await t.pumpWidget(at(460));
    await t.pumpAndSettle();
    for (var h = 454.0; h >= 400; h -= 6) {
      await t.pumpWidget(at(h));
      final you = t.getCenter(find.byKey(const ValueKey('+me')));
      expect(you.dy, closeTo(h / 2, 1), reason: 'in the middle at $h');
      expect(t.binding.hasScheduledFrame, isFalse, reason: 'no new move');
    }
  });

  testWidgets('a move lays nobody out again', (t) async {
    await t.pumpWidget(_stage([_friend(0), _friend(1), _friend(2)]));
    await t.pumpAndSettle();
    await t.pumpWidget(
      _stage([_friend(0), _friend(1), _friend(2), _friend(3)]),
    );
    await t.pump(const Duration(milliseconds: 50));
    final name = find.text('Friend 0');
    final was = t.getCenter(name), size = t.getSize(name);
    final widget = t.widget(name);
    await t.pump(const Duration(milliseconds: 150));
    expect(t.getCenter(name), isNot(was));
    expect(t.getSize(name), size);
    expect(identical(t.widget(name), widget), isTrue);
    await t.pumpAndSettle();
  });

  testWidgets('reduced motion: the new place at once', (t) async {
    await t.pumpWidget(_stage([_friend(0), _friend(1)], still: true));
    await t.pump();
    await t.pumpWidget(
      _stage([
        _friend(0, playing: true, song: 'Roads'),
        _friend(1),
      ], still: true),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 1));
    expect(t.binding.hasScheduledFrame, isFalse);
  });
}
