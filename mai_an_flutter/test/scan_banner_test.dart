// The Library's scan banner (PLAN_SCAN_UI.md S2–S3): stage words, counts,
// the done line, folding away, and Reduce Motion.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/library/scan_banner.dart';
import 'package:mai_an_lab/scan/scan_report.dart';
import 'package:mai_an_lab/ui/tokens.dart';

Widget _host(ValueNotifier<ScanReport?> state, {bool still = false}) =>
    MaterialApp(
      theme: Tokens.theme(),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: still),
        child: Scaffold(
          body: Column(children: [ScanBanner(state: state)]),
        ),
      ),
    );

void main() {
  testWidgets('a reading report: stage, counts, file, percent, time left', (
    tester,
  ) async {
    final state = ValueNotifier<ScanReport?>(null);
    await tester.pumpWidget(_host(state));
    expect(tester.getSize(find.byType(ScanBanner)).height, 0);

    state.value = const ScanReport(
      ScanStage.reading,
      done: 120,
      total: 480,
      detail: '120 of 480 · Song.flac',
      eta: Duration(seconds: 95),
    );
    await tester.pumpAndSettle();
    expect(find.text('Reading tags'), findsOneWidget);
    expect(find.text('120 of 480 · Song.flac'), findsOneWidget);
    expect(find.text('25% · 2 min left'), findsOneWidget);
    expect(tester.getSize(find.byType(ScanBanner)).height, greaterThan(40));
  });

  testWidgets('a stage that cannot count: a light with each report', (
    tester,
  ) async {
    final state = ValueNotifier<ScanReport?>(
      const ScanReport(ScanStage.walking, detail: 'Found 800 files'),
    );
    await tester.pumpWidget(_host(state));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.hasRunningAnimations, isTrue);
    expect(find.text('Looking through your music folder…'), findsOneWidget);
    // Nothing more is heard: it rests.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);

    // Two reports, the second while the light is under way: twice.
    void found(int n) =>
        state.value = ScanReport(ScanStage.walking, detail: 'Found $n files');
    found(900);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    found(1000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);

    await tester.pumpWidget(_host(state, still: true));
    await tester.pumpAndSettle();
    found(1100);
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse, reason: 'Reduce Motion');
    expect(find.text('Found 1100 files'), findsOneWidget);
  });

  testWidgets('the done line, then the banner folds away', (tester) async {
    final state = ValueNotifier<ScanReport?>(
      const ScanReport(ScanStage.tidying),
    );
    await tester.pumpWidget(_host(state));
    state.value = const ScanReport(
      ScanStage.done,
      label: 'Added 36 songs · 1 removed',
      detail: '1,240 songs on this phone',
    );
    await tester.pumpAndSettle();
    expect(find.text('Added 36 songs · 1 removed'), findsOneWidget);
    expect(find.text('1,240 songs on this phone'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);

    state.value = null;
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(ScanBanner)).height, 0);
  });

  test('the done line says what changed', () {
    expect(const ScanOutcome().summary, 'Nothing new');
    expect(
      const ScanOutcome(added: 1, updated: 2, removed: 3).summary,
      'Added 1 song · 2 updated · 3 removed',
    );
    expect(const ScanOutcome(retagged: 4).summary, 'Tags updated');
    expect(countLabel(1240), '1,240');
    expect(countLabel(999), '999');
    expect(countLabel(1000000), '1,000,000');
  });
}
