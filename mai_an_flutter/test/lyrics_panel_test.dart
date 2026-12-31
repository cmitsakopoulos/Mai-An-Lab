import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show SongLyrics;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/computer_remote.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/ui/lyrics_line.dart';
import 'package:mai_an_lab/player/ui/lyrics_panel.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'fake_backend.dart';

const words = '''
[00:06.00]First line
[00:08.00]<00:08.00>Sung <00:08.40>word <00:09.00>by <00:09.50>word
[00:10.00]
[00:10.50]
[00:22.00]After the rest
[00:24.00]Last line
[00:26.00]Goodbye
''';

void main() {
  late Directory dir;
  late FakeBackend backend;
  late PlayerController p;

  final seeking = ValueNotifier<Duration?>(null);

  Future<void> open(
    WidgetTester tester, {
    bool still = false,
    ComputerRemote Function()? computer,
    Future<void> Function(Future<void> Function() words)? opening,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 500);
    addTearDown(tester.view.reset);
    dir = Directory.systemTemp.createTempSync('lyrics');
    backend = FakeBackend();
    await tester.runAsync(() async {
      p = PlayerController(
        backend: backend,
        store: QueueStore(dir.path),
        prefs: Prefs(dir.path),
        libraryTracks: () async => const [],
      );
      await p.init();
      const t = Track(
        id: 1,
        path: '/m/1.mp3',
        title: 'One',
        artist: 'A',
        album: 'B',
        duration: 60,
        format: 'mp3',
      );
      await p.playTrack(t, context: const [t]);
      await p.settled;
    });
    // The tests move the time themselves.
    backend
      ..playing = false
      ..emit();
    final found = Completer<void>();
    p.lyricsOf = (path, {force = false}) async {
      if (opening != null) await found.future;
      return SongLyrics.fromText(words, source: 'lrclib');
    };
    p.computer = computer?.call();
    addTearDown(() async {
      p.computer = null;
      await p.flush();
      p.dispose();
      dir.deleteSync(recursive: true);
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(390, 500),
            disableAnimations: still,
          ),
          child: Scaffold(
            body: LyricsPanel(
              player: p,
              accent: Colors.amber,
              seeking: seeking,
            ),
          ),
        ),
      ),
    );
    await opening?.call(() async {
      found.complete();
      await tester.idle();
    });
    await tester.pumpAndSettle();
  }

  Future<void> at(WidgetTester tester, int ms) async {
    backend
      ..position = Duration(milliseconds: ms)
      ..emit();
    await tester.pumpAndSettle();
  }

  double scaleOf(WidgetTester tester, Finder text) => tester
      .widget<Transform>(
        find.ancestor(of: text, matching: find.byType(Transform)).first,
      )
      .transform
      .storage
      .first;

  double fadeOf(WidgetTester tester, Finder text) => tester
      .widget<AnimatedOpacity>(
        find.ancestor(of: text, matching: find.byType(AnimatedOpacity)).first,
      )
      .opacity;

  testWidgets('the current line stands out, and others fade by distance', (
    tester,
  ) async {
    await open(tester);
    final first = find.text('First line'),
        rest = find.text('After the rest'),
        last = find.text('Last line');
    await at(tester, 5700);
    expect(scaleOf(tester, first), LyricLineView.restScale);
    final height = tester.getSize(find.byType(LyricLineView).at(1));
    // It lights just before it is sung, not on the next whole second.
    await at(tester, 5830);
    expect(scaleOf(tester, first), 1);
    expect(fadeOf(tester, first), 1);
    // It grew without being laid out again.
    expect(tester.getSize(find.byType(LyricLineView).at(1)), height);
    expect(fadeOf(tester, rest), lessThan(.5));

    await at(tester, 22000);
    expect(scaleOf(tester, first), LyricLineView.restScale);
    expect(scaleOf(tester, rest), 1);
    expect(fadeOf(tester, last), greaterThan(fadeOf(tester, first)));
  });

  testWidgets('every line comes to rest in the middle, beside the marker', (
    tester,
  ) async {
    await open(tester);
    final middle = tester.getCenter(find.byType(LyricMarker)).dy;
    expect(
      middle,
      closeTo(tester.getCenter(find.byType(SingleChildScrollView)).dy, 1),
    );
    double lineAt(String text) => tester
        .getCenter(
          find.ancestor(
            of: find.text(text, findRichText: true),
            matching: find.byType(LyricLineView),
          ),
        )
        .dy;
    for (final (ms, text) in [
      (6000, 'First line'),
      (8000, 'Sung word by word'),
      (22000, 'After the rest'),
      (24000, 'Last line'),
      (26000, 'Goodbye'),
    ]) {
      await at(tester, ms);
      expect(lineAt(text), closeTo(middle, 1), reason: text);
    }
  });

  double lineAt(WidgetTester tester, String text) => tester
      .getCenter(
        find.ancestor(
          of: find.text(text, findRichText: true),
          matching: find.byType(LyricLineView),
        ),
      )
      .dy;

  testWidgets('open at the line playing, also when the player speaks before '
      'the words are laid out', (tester) async {
    await open(
      tester,
      opening: (words) async {
        backend.position = const Duration(seconds: 24);
        await words();
        // Between the words' arrival and the frame that shows them.
        backend.emit();
        await tester.idle();
      },
    );
    expect(
      lineAt(tester, 'Last line'),
      closeTo(tester.getCenter(find.byType(LyricMarker)).dy, 1),
    );
  });

  testWidgets('another width keeps the line playing in the middle', (
    tester,
  ) async {
    await open(tester);
    await at(tester, 24000);
    tester.view.physicalSize = const Size(150, 500);
    await tester.pumpAndSettle();
    expect(
      lineAt(tester, 'Last line'),
      closeTo(tester.getCenter(find.byType(LyricMarker)).dy, 1),
    );
  });

  testWidgets('kept words come without a word about looking them up', (
    tester,
  ) async {
    final fade = find.ancestor(
      of: find.text('Looking up the lyrics…'),
      matching: find.byType(Opacity),
    );
    await open(
      tester,
      opening: (words) async {
        await tester.pump(const Duration(milliseconds: 150));
        expect(tester.widget<Opacity>(fade.first).opacity, 0);
        await tester.pump(const Duration(seconds: 1));
        expect(tester.widget<Opacity>(fade.first).opacity, 1);
        await words();
      },
    );
    expect(find.text('Looking up the lyrics…'), findsNothing);
  });

  testWidgets('the marker stands clear of the words', (tester) async {
    await open(tester);
    await at(tester, 6000);
    final marker = tester.getRect(find.byType(LyricMarker));
    expect(marker.size, const Size(10, 20));
    expect(
      marker.right,
      lessThan(tester.getTopLeft(find.text('First line')).dx),
    );
  });

  testWidgets('the marker catches a line, then stands still', (tester) async {
    await open(tester);
    double extent() =>
        tester.state<LyricMarkerState>(find.byType(LyricMarker)).extent;
    await at(tester, 22000);
    expect(extent(), 1);
    backend
      ..position = const Duration(seconds: 24)
      ..emit();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    expect(extent(), lessThan(.75));
    await tester.pumpAndSettle();
    expect(extent(), 1);
    // Out of the way while the listener looks around.
    await tester.drag(find.byType(Scrollable), const Offset(0, 60));
    await tester.pumpAndSettle();
    expect(extent(), LyricMarker.aside);
    await tester.tap(find.text('Follow'));
    await tester.pumpAndSettle();
    expect(extent(), 1);
  });

  testWidgets('no line glows', (tester) async {
    await open(tester);
    await at(tester, 9000);
    for (final text in tester.widgetList<RichText>(
      find.descendant(
        of: find.byType(LyricLineView),
        matching: find.byType(RichText),
      ),
    )) {
      text.text.visitChildren((span) {
        expect(span.style?.shadows, isNull);
        return true;
      });
    }
  });

  testWidgets('words light as they are sung', (tester) async {
    await open(tester);
    List<double> alphas() {
      final out = <double>[];
      tester
          .widget<RichText>(find.text('Sung word by word', findRichText: true))
          .text
          .visitChildren((span) {
            if (span is TextSpan && span.text != null) {
              out.add(span.style!.color!.a);
            }
            return true;
          });
      return out;
    }

    await at(tester, 8000);
    expect(alphas(), [1, for (var i = 0; i < 3; i++) closeTo(.45, .01)]);
    await at(tester, 9000);
    expect(alphas(), [1, 1, 1, closeTo(.45, .01)]);
  });

  testWidgets('dots fill through a rest, the one at the start too', (
    tester,
  ) async {
    await open(tester);
    int filled(int i) =>
        tester.widget<LyricGapDots>(find.byType(LyricGapDots).at(i)).filled;
    // Two marks for one rest show once; the start has its own.
    expect(find.byType(LyricGapDots), findsNWidgets(2));
    await at(tester, 3000);
    expect(filled(0), 6);
    await at(tester, 10000);
    expect(filled(0), 0);
    expect(filled(1), 0);
    await at(tester, 16000);
    expect(filled(1), 6);
    await at(tester, 21700);
    expect(filled(1), 11);
  });

  testWidgets('scrolling by hand makes every line readable', (tester) async {
    await open(tester);
    await at(tester, 6000);
    expect(fadeOf(tester, find.text('Goodbye')), lessThan(.5));
    await tester.drag(find.byType(Scrollable), const Offset(0, -60));
    await tester.pump();
    expect(fadeOf(tester, find.text('Goodbye')), .7);
    await tester.tap(find.text('Follow'));
    await tester.pumpAndSettle();
    expect(fadeOf(tester, find.text('Goodbye')), lessThan(.5));
  });

  testWidgets('Reduce Motion changes lines at once', (tester) async {
    await open(tester, still: true);
    await at(tester, 6000);
    backend
      ..position = const Duration(seconds: 22)
      ..emit();
    await tester.pump();
    await tester.pump();
    expect(scaleOf(tester, find.text('After the rest')), 1);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('a line change redraws only the lines near it', (tester) async {
    await open(tester);
    await at(tester, 6000);
    final before = tester.widget(
      find
          .descendant(
            of: find.byType(LyricLineView).last,
            matching: find.byType(AnimatedOpacity),
          )
          .first,
    );
    // "Goodbye" is far below both of these lines.
    await at(tester, 8000);
    expect(
      identical(
        before,
        tester.widget(
          find
              .descendant(
                of: find.byType(LyricLineView).last,
                matching: find.byType(AnimatedOpacity),
              )
              .first,
        ),
      ),
      isTrue,
    );
  });

  testWidgets('the words go along with a finger on the seek bar', (
    tester,
  ) async {
    await open(tester);
    await at(tester, 6500);
    expect(scaleOf(tester, find.text('First line')), 1);
    seeking.value = const Duration(milliseconds: 24500);
    await tester.pumpAndSettle();
    expect(scaleOf(tester, find.text('Last line')), 1);
    // The song playing on underneath doesn't pull them back.
    await at(tester, 7000);
    expect(scaleOf(tester, find.text('Last line')), 1);
    seeking.value = null;
    await tester.pumpAndSettle();
    expect(scaleOf(tester, find.text('First line')), 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the screen stays on only when asked, and only while playing', (
    tester,
  ) async {
    final calls = <Object?>[];
    const channel = MethodChannel('mai_an/app');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'keepScreenOn') calls.add(call.arguments);
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    Future<void> plays(bool on) async {
      // The player saves where it is on a pause, which takes real time.
      await tester.runAsync(() async {
        backend
          ..playing = on
          ..emit();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await p.flush();
      });
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
    }

    await open(tester);
    await plays(true);
    expect(calls, isEmpty);
    await plays(false);
    // The choice is saved to a file, which takes real time: the menu is
    // opened and answered in it.
    await tester.runAsync(() => tester.tap(find.byTooltip('Lyrics options')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('anchored-menu-glass')),
      findsOneWidget,
      reason: 'the same dropdown as everywhere else',
    );
    final choice = find.text('Keep the screen on');
    expect(p.prefs.getBool(LyricsPanel.keepOnPref), isFalse);
    await tester.runAsync(() async {
      await tester.tap(choice);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await p.prefs.flush();
    });
    await tester.pumpAndSettle();
    expect(choice, findsNothing);
    expect(p.prefs.getBool(LyricsPanel.keepOnPref), isTrue);
    expect(calls, isEmpty);
    await plays(true);
    expect(calls, [true]);
    await plays(false);
    expect(calls, [true, false]);
    await plays(true);
    // The player closed.
    await tester.pumpWidget(const SizedBox());
    expect(calls, [true, false, true, false]);
  });

  testWidgets('follow the computer while it plays there', (tester) async {
    var now = DateTime(2026);
    Map<String, Object?> said(int pos) => {
      'open': true,
      'now': {'path': 'song:x', 'title': 'X', 'pos': pos, 'playing': true},
    };
    var pos = 21000;
    late final ComputerRemote mac;
    await open(
      tester,
      computer: () => mac = ComputerRemote(
        p,
        link: () => (
          uid: 'mac',
          name: 'Mac',
          state: () async => said(pos),
          choices: () async => const {},
          send: (_) async {},
        ),
        clock: () => now,
      ),
    );
    final asked = <String>[];
    p.lyricsOf = (path, {force = false}) async {
      asked.add(path);
      return SongLyrics.fromText(words, source: 'lrclib');
    };
    expect(await mac.handOver(), null);
    await mac.refresh();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(asked, ['song:x']);
    now = now.add(const Duration(milliseconds: 900));
    pos += 900;
    var told = 0;
    mac.addListener(() => told++);
    await mac.refresh();
    expect(told, 0, reason: 'the time alone builds no page again');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(scaleOf(tester, find.text('After the rest')), 1);
    await tester.pumpWidget(const SizedBox());
    mac.dispose();
  });
}
