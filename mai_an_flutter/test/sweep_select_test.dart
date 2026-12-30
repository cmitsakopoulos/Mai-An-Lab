// Hold a song and keep moving to pick many (5.3): the rows passed over are
// ticked, going back unticks them, the edges scroll, and held still a row
// opens its menu as before.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/live_track_row.dart';
import 'package:mai_an_lab/library/selection.dart';
import 'package:mai_an_lab/library/track_row.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/ui/sweep_select.dart';
import 'package:mai_an_lab/ui/tokens.dart';

Track _song(int i) => Track(
  id: -i,
  path: '',
  title: 'Song $i',
  artist: 'Ana',
  album: 'One',
  duration: 200,
  format: 'flac',
  songUid: 'u$i',
  onPhone: false,
  place: 'On Studio',
  canGet: true,
);

void main() {
  final songs = [for (var i = 0; i < 100; i++) _song(i)];
  late SelectionController selection;
  late List<String> menus;
  late int held;
  final scroll = ScrollController();

  Future<void> show(WidgetTester t, {bool still = false}) async {
    t.view.physicalSize = const Size(400, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    selection = SelectionController();
    menus = [];
    held = 0;
    final player = ValueNotifier<PlayerController?>(null);
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(400, 800),
            disableAnimations: still,
          ),
          child: Scaffold(
            body: SweepSelect<Track>(
              rows: () => [
                for (final s in songs) (SelectionController.keyOf(s), s),
              ],
              picking: () => selection.active,
              onStart: selection.startSweep,
              onSweep: selection.sweep,
              onEnd: selection.endSweep,
              onHeld: () => held++,
              child: ListView.builder(
                controller: scroll,
                itemExtent: TrackRow.height,
                itemCount: songs.length,
                itemBuilder: (context, i) => LiveTrackRow(
                  track: songs[i],
                  player: player,
                  selection: selection,
                  onPlay: () => menus.add('play'),
                  onMenu: () => menus.add('menu'),
                  onGrey: () => menus.add(songs[i].title),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Offset row(double i) => Offset(200, (i + .5) * TrackRow.height);
  List<String> picked() => [for (final t in selection.grey) t.title];

  Future<TestGesture> hold(WidgetTester t, Offset at) async {
    final g = await t.startGesture(at);
    await t.pump(const Duration(milliseconds: 600));
    return g;
  }

  testWidgets('held and let go, a row opens its menu and nothing is picked', (
    t,
  ) async {
    await show(t);
    final g = await hold(t, row(2));
    expect(held, 1);
    expect(menus, isEmpty);
    await g.moveBy(const Offset(3, 4)); // a hand that shakes
    await g.up();
    await t.pumpAndSettle();
    expect(menus, ['Song 2']);
    expect(selection.active, isFalse);
  });

  testWidgets('held and moved, it picks what it passes, both ways, and back', (
    t,
  ) async {
    await show(t);
    final g = await hold(t, row(5));
    await g.moveTo(row(7));
    await t.pump();
    expect(selection.active, isTrue);
    expect(picked(), ['Song 5', 'Song 6', 'Song 7']);
    // Back past where it began: upwards now, in the list's order.
    await g.moveTo(row(3));
    await t.pump();
    expect(picked(), ['Song 3', 'Song 4', 'Song 5']);
    await g.up();
    await t.pumpAndSettle();
    expect(menus, isEmpty);
    expect(picked(), hasLength(3));

    // A second sweep adds; taps still tick one; from a ticked row it unticks.
    final more = await hold(t, row(7));
    expect(picked(), contains('Song 7'), reason: 'at once while selecting');
    await more.moveTo(row(8));
    await more.up();
    await t.pumpAndSettle();
    expect(picked(), ['Song 3', 'Song 4', 'Song 5', 'Song 7', 'Song 8']);
    await t.tapAt(row(1));
    await t.pump(const Duration(milliseconds: 400));
    expect(picked().last, 'Song 1');
    final less = await hold(t, row(4));
    await less.moveTo(row(5));
    await less.up();
    await t.pumpAndSettle();
    expect(picked(), ['Song 3', 'Song 7', 'Song 8', 'Song 1']);
    expect(menus, isEmpty);
  });

  testWidgets('at the edge the list goes on by itself, and stops with the '
      'finger', (t) async {
    await show(t);
    final g = await hold(t, row(6));
    await g.moveTo(const Offset(200, 790));
    for (var i = 0; i < 60; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(scroll.offset, greaterThan(600));
    // The row it began on is long gone from the screen.
    expect(find.text('Song 6'), findsNothing);
    expect(picked().first, 'Song 6');
    final n = picked().length;
    expect(n, greaterThan(15));
    expect(picked(), [for (var i = 6; i < 6 + n; i++) 'Song $i']);
    await g.moveTo(const Offset(200, 400));
    await t.pump();
    final at = scroll.offset;
    await t.pump(const Duration(milliseconds: 300));
    expect(scroll.offset, at);
    // And back up again, all the way.
    await g.moveTo(const Offset(200, 4));
    for (var i = 0; i < 200; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(scroll.offset, 0);
    expect(picked(), [for (var i = 0; i <= 6; i++) 'Song $i']);
    await g.up();
    await t.pumpAndSettle();
  });

  testWidgets('a quick swipe still scrolls, and picks nothing', (t) async {
    await show(t);
    await t.dragFrom(row(8), const Offset(0, -300));
    await t.pumpAndSettle();
    expect(scroll.offset, greaterThan(200));
    expect(selection.active, isFalse);
    expect(menus, isEmpty);
  });

  testWidgets('left while the finger is down, it stays left', (t) async {
    await show(t);
    final g = await hold(t, row(1));
    await g.moveTo(row(3));
    await t.pump();
    selection.exit();
    await g.moveTo(row(6));
    await t.pump();
    expect(selection.active, isFalse);
    expect(selection.count, 0);
    await g.up();
    await t.pumpAndSettle();
  });

  testWidgets('a screen reader still opens the menu', (t) async {
    final semantics = t.ensureSemantics();
    await show(t, still: true);
    t.semantics.longPress(find.semantics.byLabel(RegExp('Song 1\n')));
    expect(menus, ['Song 1']);
    semantics.dispose();
  });

  test('Select from a menu keeps what is ticked, and all goes both ways', () {
    final s = SelectionController();
    s.enable(songs[0]);
    s.toggle(songs[1]);
    s.enable(songs[2]);
    expect(s.count, 3);
    expect(s.hasAll(songs), isFalse);
    s.setAll(songs);
    expect(s.hasAll(songs), isTrue);
    expect(s.grey.take(3).map((t) => t.title), ['Song 0', 'Song 1', 'Song 2']);
    s.setAll(songs, on: false);
    expect(s.count, 0);
    expect(s.active, isTrue);
    expect(s.hasAll(const []), isFalse);
    s.exit();
    s.enable(songs[4]);
    expect(s.count, 1, reason: 'a new selection starts empty');
  });
}
