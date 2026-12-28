// How a press and the song that plays show: a small wave under the finger, bars
// in the badge. No row lights up.
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/live_track_row.dart';
import 'package:mai_an_lab/library/selection.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/ui/expandable_tile.dart';
import 'package:mai_an_lab/ui/media_row.dart';
import 'package:mai_an_lab/ui/playing_bars.dart';
import 'package:mai_an_lab/ui/press_wave.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'fake_backend.dart';

void main() {
  final theme = Tokens.theme();
  Widget page(Widget child, {bool still = false}) => MaterialApp(
    theme: theme,
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: still),
      child: Scaffold(body: child),
    ),
  );

  test('no theme of the app lights a row up', () {
    for (final brightness in Brightness.values) {
      final t = Tokens.theme(brightness: brightness);
      expect(t.splashFactory, PressWave.factory, reason: '$brightness');
      expect(t.highlightColor, Colors.transparent, reason: '$brightness');
      expect(
        t.splashColor,
        PressWave.colorOf(t.colorScheme.primary),
        reason: '$brightness',
      );
      expect(t.focusColor.a, greaterThan(0), reason: "the keyboard's focus");
    }
  });

  testWidgets('a press ends: tapped, held, or gone on to scroll', (
    tester,
  ) async {
    var taps = 0, holds = 0;
    await tester.pumpWidget(
      page(
        ListView(
          children: [
            for (var i = 0; i < 30; i++)
              ListTile(
                title: Text('Row $i'),
                onTap: () => taps++,
                onLongPress: () => holds++,
              ),
          ],
        ),
      ),
    );
    await tester.tap(find.text('Row 1'));
    await tester.pump();
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Row 1'));
    await tester.pumpAndSettle();
    expect((taps, holds), (1, 1));

    // The dot is there, the finger scrolls: no tap.
    final finger = await tester.startGesture(
      tester.getCenter(find.text('Row 2')),
    );
    await tester.pump(const Duration(milliseconds: 150));
    await finger.moveBy(const Offset(0, -60));
    await finger.up();
    await tester.pumpAndSettle();
    expect(taps, 1);

    // The row goes while its wave runs.
    await tester.tap(find.text('Row 5'));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpWidget(page(const SizedBox()));
    expect(tester.takeException(), isNull);
    expect(tester.hasRunningAnimations, isFalse);
  });

  Widget row({required bool open}) => ExpandableTile(
    icon: Icons.album,
    accent: Colors.amber,
    indent: 24,
    title: 'Tones',
    subtitle: '3 tracks',
    expanded: open,
    onTap: () {},
  );

  testWidgets('a screen reader hears whether a row is open', (tester) async {
    final semantics = tester.ensureSemantics();
    Tristate said() => tester
        .getSemantics(find.text('Tones'))
        .getSemanticsData()
        .flagsCollection
        .isExpanded;
    await tester.pumpWidget(page(row(open: false)));
    expect(said(), Tristate.isFalse);
    await tester.pumpWidget(page(row(open: true)));
    expect(said(), Tristate.isTrue);
    semantics.dispose();
  });

  testWidgets('the song that plays: bars in its badge, no tint on its row', (
    tester,
  ) async {
    Widget song({required bool plays, bool moves = true, bool still = false}) =>
        page(
          SizedBox(
            height: 64,
            child: MediaRow(
              badge: 'FLAC',
              title: 'Blue',
              subtitle: 'Sine',
              playing: plays,
              moves: moves,
              onTap: () {},
            ),
          ),
          still: still,
        );
    await tester.pumpWidget(song(plays: false));
    final letters = tester.getRect(find.text('FLAC'));
    expect(find.byType(BarsDance), findsNothing);
    await tester.pumpWidget(song(plays: true));
    expect(find.byType(BarsDance), findsOneWidget);
    expect(tester.getRect(find.text('FLAC')), letters);
    final under = tester.widget<Material>(
      find
          .ancestor(of: find.text('Blue'), matching: find.byType(Material))
          .first,
    );
    expect(under.type, MaterialType.transparency);

    // How often the bars ask to be drawn in [ms], at 120 frames a second.
    Future<int> frames(int ms) async {
      var asked = 0;
      void count() => asked++;
      final bars = tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((p) => p.painter)
          .whereType<BarsBehind>()
          .single;
      bars.addListener(count);
      for (var i = 0; i < ms ~/ 8; i++) {
        await tester.pump(const Duration(milliseconds: 8));
      }
      bars.removeListener(count);
      return asked;
    }

    expect(await frames(1000), inInclusiveRange(20, 25));
    // Hidden, it waits; seen again, it goes on.
    await tester.pumpWidget(
      TickerMode(enabled: false, child: song(plays: true)),
    );
    await tester.pumpAndSettle();
    expect(await frames(1000), 0);
    // They stand after a while, and cost nothing.
    await tester.pumpWidget(song(plays: true));
    await tester.pump(BarsDance.length);
    await tester.pumpAndSettle();
    expect(await frames(1000), 0);

    // Going on after a pause they dance again; paused they settle and stand.
    await tester.pumpWidget(song(plays: true, moves: false));
    expect(await frames(1000), 0);
    await tester.pumpWidget(song(plays: true));
    expect(await frames(1000), greaterThan(20));
    await tester.pumpWidget(song(plays: true, moves: false));
    expect(await frames(1200), inInclusiveRange(20, 25));
    expect(await frames(1000), 0);

    // A paused song's row comes into view: nothing dances.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(song(plays: true, moves: false));
    expect(await frames(1000), 0);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(song(plays: true, still: true));
    expect(find.byType(BarsDance), findsOneWidget);
    expect(await frames(1000), 0, reason: 'Reduce Motion');
  });

  testWidgets('a Library row knows that its song is paused', (tester) async {
    const track = Track(
      id: 1,
      path: '/m/blue.flac',
      title: 'Blue',
      artist: 'Sine',
      album: 'Tones',
      duration: 100,
      format: 'flac',
    );
    final dir = Directory.systemTemp.createTempSync('press_look');
    final selection = SelectionController();
    late final PlayerController player;
    await tester.runAsync(() async {
      player = PlayerController(
        backend: FakeBackend(),
        store: QueueStore(dir.path),
        prefs: Prefs(dir.path),
        libraryTracks: () async => const [],
      );
      await player.init();
      await player.playTrack(track, context: const [track]);
      await player.settled;
    });
    final shown = ValueNotifier<PlayerController?>(player);
    addTearDown(() {
      shown.dispose();
      player.dispose();
      selection.dispose();
      dir.deleteSync(recursive: true);
    });
    await tester.pumpWidget(
      page(
        LiveTrackRow(
          track: track,
          player: shown,
          selection: selection,
          onPlay: () {},
          onMenu: () {},
          onGrey: () {},
        ),
      ),
    );
    bool moves() => tester.widget<BarsDance>(find.byType(BarsDance)).moves;
    expect(moves(), isTrue);
    await tester.runAsync(() async {
      player.pause();
      await player.settled;
      await player.flush();
    });
    await tester.pump();
    expect(moves(), isFalse);
    await tester.pumpWidget(const SizedBox());
  });
}
