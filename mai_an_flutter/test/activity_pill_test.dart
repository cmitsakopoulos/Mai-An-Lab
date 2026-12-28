// The pill of a long job: its picture moves as the job starts, or goes on after
// a pause, and then stands. A backup takes hours, and each frame costs.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/analysis/library_analysis.dart';
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/ui/activity_pill.dart';
import 'package:mai_an_lab/ui/playing_bars.dart';
import 'package:mai_an_lab/ui/tokens.dart';

class _Host implements AnalysisHost {
  @override
  LibraryRepository? get repository => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late DspAnalysis analysis;
  setUp(() => analysis = DspAnalysis(_Host()));
  tearDown(() {
    ProgressNotifier.running.value = {};
    analysis.dispose();
  });

  Widget pill({bool still = false}) => MaterialApp(
    theme: Tokens.theme(),
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: still),
      child: Scaffold(body: ActivityPill(analysis: analysis, grouped: false)),
    ),
  );

  void backup(int done, {bool paused = false}) =>
      ProgressNotifier.running.value = {
        'backup': ProgressSnapshot(
          job: 'backup',
          title: 'Backing up',
          content: '$done of 48 songs',
          done: done,
          total: 48,
          look: const ProgressLook(to: ProgressEnd.computer),
          paused: paused,
        ),
      };

  /// Past the card's own coming and going, and the bar's glide.
  Future<void> later(WidgetTester tester, int ms) async {
    await tester.pump();
    for (var i = 0; i < ms ~/ 100; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets("a transfer's arrow drifts, then stands", (tester) async {
    double seen() => tester
        .widget<Opacity>(
          find.ancestor(
            of: find.byIcon(Icons.arrow_upward_rounded),
            matching: find.byType(Opacity),
          ),
        )
        .opacity;
    backup(1);
    await tester.pumpWidget(pill());
    expect(seen(), 1);
    await later(tester, 1500);
    expect(tester.hasRunningAnimations, isTrue);
    await later(tester, 3500);
    expect(tester.hasRunningAnimations, isFalse);
    expect(seen(), 1, reason: 'it rests in plain sight');

    // The next song: only the bar moves on.
    backup(2);
    await later(tester, 600);
    expect(find.text('2 of 48 songs'), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);

    backup(2, paused: true);
    await later(tester, 600);
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
    backup(3);
    await later(tester, 1500);
    expect(tester.hasRunningAnimations, isTrue);

    await tester.pumpWidget(pill(still: true));
    await later(tester, 600);
    expect(tester.hasRunningAnimations, isFalse, reason: 'Reduce Motion');
    expect(seen(), 1);
  });

  testWidgets("the analysis's bars dance, then stand", (tester) async {
    analysis
      ..running = true
      ..progress = 0.1
      ..stageTitle = 'Analysing library';
    await tester.pumpWidget(pill());
    final bars = tester
        .widgetList<CustomPaint>(
          find.descendant(
            of: find.byType(BarsDance),
            matching: find.byType(CustomPaint),
          ),
        )
        .map((p) => p.painter)
        .whereType<ThreeBars>()
        .single;
    var asked = 0;
    bars.addListener(() => asked++);
    await later(tester, 1000);
    expect(asked, inInclusiveRange(20, 25));
    await later(tester, 4500);
    asked = 0;
    await later(tester, 1000);
    expect(asked, 0);
  });
}
