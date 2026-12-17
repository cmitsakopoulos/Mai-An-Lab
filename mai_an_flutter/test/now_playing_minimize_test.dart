import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show SongLyrics;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/ui/now_playing.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'fake_backend.dart';

/// The 36 × 5 bar Android draws above the header.
final _grabber = find.byWidgetPredicate(
  (w) =>
      w is Container &&
      w.constraints == const BoxConstraints.tightFor(width: 36, height: 5),
);

/// Relative luminance and contrast ratio, WCAG 2.
double _lum(Color c) {
  double ch(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
}

double _contrast(Color a, Color b) {
  final la = _lum(a), lb = _lum(b);
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

class _Rig {
  _Rig(this.p, this.dir);
  final PlayerController p;
  final Directory dir;
}

Future<_Rig> _rig(WidgetTester tester, {int lines = 2}) async {
  final dir = Directory.systemTemp.createTempSync('mai_an_min');
  late PlayerController p;
  await tester.runAsync(() async {
    p = PlayerController(
      backend: FakeBackend(),
      store: QueueStore(dir.path),
      prefs: Prefs(dir.path),
      libraryTracks: () async => const [],
    );
    await p.init();
    const t = Track(
      id: 1,
      path: '/m/1.mp3',
      title: 'Hyperballad',
      artist: 'Björk',
      album: 'Post',
      duration: 300,
      format: 'mp3',
    );
    await p.playTrack(t, context: const [t]);
    await p.settled;
  });
  p.lyricsOf = (path, {force = false}) async => SongLyrics.fromText(
    [
      for (var i = 0; i < lines; i++)
        '[${(i ~/ 60).toString().padLeft(2, '0')}:'
            '${(i % 60).toString().padLeft(2, '0')}.00]Line $i',
    ].join('\n'),
    source: 'lrclib',
  );
  return _Rig(p, dir);
}

Future<void> _done(WidgetTester tester, _Rig r) async {
  await tester.runAsync(() async {
    await r.p.flush();
  });
  r.p.dispose();
  r.dir.deleteSync(recursive: true);
}

/// The library underneath, Now Playing pushed on top the way the mini
/// player opens it, under a notch-sized safe area.
Future<void> _open(
  WidgetTester tester,
  PlayerController p,
  TargetPlatform platform,
) async {
  await tester.binding.setSurfaceSize(const Size(393, 852));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: platform),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          padding: const EdgeInsets.only(top: 59, bottom: 34),
          viewPadding: const EdgeInsets.only(top: 59, bottom: 34),
        ),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => NowPlaying.open(context, p),
              child: const Text('Library'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Library'));
  await tester.pumpAndSettle();
  expect(find.byType(NowPlaying), findsOneWidget);
}

Future<void> _lyrics(WidgetTester tester) async {
  await tester.runAsync(() async {
    await tester.tap(find.byIcon(Icons.lyrics_outlined));
    await Future<void>.delayed(const Duration(milliseconds: 50));
  });
  await tester.pumpAndSettle();
  expect(find.text('Line 0'), findsOneWidget);
}

Finder get _minimize => find.bySemanticsLabel('Minimize');

void main() {
  for (final view in ['artwork', 'lyrics']) {
    testWidgets('iPhone $view: one minimize cue, the chevron, no bar', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final r = await _rig(tester);
      await _open(tester, r.p, TargetPlatform.iOS);
      if (view == 'lyrics') await _lyrics(tester);

      expect(_grabber, findsNothing, reason: 'the bar is gone on iPhone');
      expect(find.byIcon(Icons.keyboard_arrow_down_rounded), findsOneWidget);
      expect(_minimize, findsOneWidget, reason: 'one accessible minimize');
      final node = tester.getSemantics(_minimize);
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      final flags = node.getSemanticsData().flagsCollection;
      expect(flags.isButton, isTrue);
      expect(flags.isEnabled, Tristate.isTrue);
      expect(flags.isFocused, isNot(Tristate.none), reason: "focusable");

      // A 44 pt target or larger, inside the safe area.
      final target = tester.getRect(_minimize);
      expect(target.width, greaterThanOrEqualTo(44));
      expect(target.height, greaterThanOrEqualTo(44));
      expect(target.top, greaterThanOrEqualTo(59), reason: 'under the notch');
      expect(target.top, lessThan(59 + 20), reason: 'no empty band above');

      // On the line Add and Queue sit on, at the leading edge.
      final chevron = tester.getCenter(
        find.byIcon(Icons.keyboard_arrow_down_rounded),
      );
      final queue = tester.getCenter(find.text('Queue'));
      expect(chevron.dy, moreOrLessEquals(queue.dy, epsilon: 1));
      expect(chevron.dx, lessThan(60));

      // Bright and dark artwork both: white glyph on a dark disc.
      final icon = tester.widget<Icon>(
        find.byIcon(Icons.keyboard_arrow_down_rounded),
      );
      final disc = tester
          .widgetList<DecoratedBox>(
            find.ancestor(
              of: find.byIcon(Icons.keyboard_arrow_down_rounded),
              matching: find.byType(DecoratedBox),
            ),
          )
          .map((b) => b.decoration)
          .whereType<BoxDecoration>()
          .firstWhere((d) => d.shape == BoxShape.circle);
      // The backdrop's top over pure white art, and over black art.
      const scrim = Color(0x88000000);
      final overWhite = Color.alphaBlend(
        disc.color!,
        Color.alphaBlend(scrim, const Color(0xFFFFFFFF)),
      );
      final overBlack = Color.alphaBlend(disc.color!, Tokens.bg);
      expect(_contrast(icon.color!, overWhite), greaterThanOrEqualTo(4.5));
      expect(_contrast(icon.color!, overBlack), greaterThanOrEqualTo(4.5));

      semantics.dispose();
      await _done(tester, r);
    });
  }

  testWidgets('Short iPhone keeps Minimize pinned above controls at 200%', (
    tester,
  ) async {
    final r = await _rig(tester);
    await _open(tester, r.p, TargetPlatform.iOS);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.binding.setSurfaceSize(const Size(320, 568));
    await tester.pumpAndSettle();
    final header = tester.getRect(_minimize);
    final forward = find.byIcon(Icons.forward_10_rounded);
    await tester.ensureVisible(forward);
    await tester.pumpAndSettle();
    expect(forward.hitTestable(), findsOneWidget);
    expect(tester.getRect(_minimize), header);
    expect(find.byTooltip('Playback Queue').hitTestable(), findsOneWidget);
    await tester.tap(_minimize.hitTestable());
    await tester.pumpAndSettle();
    expect(find.byType(NowPlaying), findsNothing);
    expect(r.p.playing, isTrue);
    expect(tester.takeException(), isNull);
    await _done(tester, r);
  });

  testWidgets('iPhone: the chevron minimizes; playback carries on', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final r = await _rig(tester);
    await _open(tester, r.p, TargetPlatform.iOS);
    expect(r.p.playing, isTrue);
    await tester.tap(_minimize);
    await tester.pumpAndSettle();
    expect(find.byType(NowPlaying), findsNothing);
    expect(find.text('Library'), findsOneWidget);
    expect(r.p.playing, isTrue, reason: 'minimizing does not pause');
    semantics.dispose();
    await _done(tester, r);
  });

  testWidgets('iPhone: VoiceOver escape (popRoute) minimizes', (tester) async {
    final r = await _rig(tester);
    await _open(tester, r.p, TargetPlatform.iOS);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(NowPlaying), findsNothing);
    expect(r.p.playing, isTrue);
    await _done(tester, r);
  });

  for (final view in ['artwork', 'lyrics']) {
    for (final x in ['left', 'center', 'right']) {
      testWidgets('iPhone $view: a downward swipe from the top $x minimizes', (
        tester,
      ) async {
        final r = await _rig(tester);
        await _open(tester, r.p, TargetPlatform.iOS);
        if (view == 'lyrics') await _lyrics(tester);
        // Where the bar was: the top of the header, clear of its buttons
        // for the centre.
        final w = tester.getSize(find.byType(NowPlaying)).width;
        final dx = switch (x) {
          'left' => 30.0,
          'center' => w / 2,
          _ => w - 150,
        };
        await tester.flingFrom(Offset(dx, 70), const Offset(0, 300), 1500);
        await tester.pumpAndSettle();
        expect(find.byType(NowPlaying), findsNothing);
        expect(r.p.playing, isTrue);
        await _done(tester, r);
      });
    }
  }

  testWidgets('iPhone lyrics: a swipe on the lyrics scrolls them', (
    tester,
  ) async {
    final r = await _rig(tester, lines: 80);
    await _open(tester, r.p, TargetPlatform.iOS);
    await _lyrics(tester);
    final scrollable = find.descendant(
      of: find.byType(NowPlaying),
      matching: find.byType(Scrollable),
    );
    final pos = tester.state<ScrollableState>(scrollable.first).position;
    // Down the list first so a downward swipe has somewhere to go.
    pos.jumpTo(pos.maxScrollExtent / 2);
    await tester.pump();
    final before = pos.pixels;
    await tester.flingFrom(
      tester.getCenter(scrollable.first),
      const Offset(0, 200),
      1500,
    );
    await tester.pumpAndSettle();
    expect(find.byType(NowPlaying), findsOneWidget, reason: 'still open');
    expect(pos.pixels, lessThan(before), reason: 'the lyrics scrolled');
    await _done(tester, r);
  });

  testWidgets('iPhone: Queue still opens from the header', (tester) async {
    final r = await _rig(tester);
    await _open(tester, r.p, TargetPlatform.iOS);
    await tester.tap(find.text('Queue'));
    await tester.pumpAndSettle();
    expect(find.text('Hyperballad'), findsWidgets);
    expect(find.byType(BottomSheet), findsOneWidget);
    await _done(tester, r);
  });

  testWidgets('Android: unchanged, the bar above the chevron', (tester) async {
    final r = await _rig(tester);
    await _open(tester, r.p, TargetPlatform.android);
    expect(_grabber, findsOneWidget);
    expect(find.byIcon(Icons.keyboard_arrow_down_rounded), findsOneWidget);
    final icon = tester.widget<IconButton>(
      find.ancestor(
        of: find.byIcon(Icons.keyboard_arrow_down_rounded),
        matching: find.byType(IconButton),
      ),
    );
    expect(icon.color, Tokens.dim);
    expect(icon.iconSize, 30);
    await tester.tap(find.byIcon(Icons.keyboard_arrow_down_rounded));
    await tester.pumpAndSettle();
    expect(find.byType(NowPlaying), findsNothing);
    await _done(tester, r);
  });
}
