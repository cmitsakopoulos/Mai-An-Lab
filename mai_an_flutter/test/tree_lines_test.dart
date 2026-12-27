// The lines that join an open row to those under it.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:mai_an_lab/ui/tree_lines.dart';

void main() {
  final theme = Tokens.theme();
  const row = SizedBox(height: 72, width: 380, child: Text('row'));
  Widget page(Widget child, {bool still = false}) => MaterialApp(
    theme: theme,
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: still),
      child: Align(alignment: Alignment.topLeft, child: child),
    ),
  );
  Widget lines({
    List<TreeLine> above = const [],
    bool open = false,
    double icon = 24,
  }) => TreeLines(
    above: above,
    open: open,
    color: Colors.amber,
    icon: icon,
    child: row,
  );
  final drawn = find.byType(TreeLines);
  // Middle of the icon of a row at each level.
  const first = 28.0, second = first + TreeLines.step;

  testWidgets('a closed row at the top has no lines at all', (tester) async {
    await tester.pumpWidget(page(lines()));
    final paint = find.descendant(
      of: drawn,
      matching: find.byType(CustomPaint),
    );
    expect(tester.widget<CustomPaint>(paint).foregroundPainter, isNull);
  });

  testWidgets('it runs down from the icon as the row opens, and back', (
    tester,
  ) async {
    await tester.pumpWidget(page(lines()));
    final size = tester.getSize(find.text('row'));
    await tester.pumpWidget(page(lines(open: true)));
    await tester.pump(const Duration(milliseconds: 40));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpAndSettle();
    expect(
      drawn,
      paints..line(p1: const Offset(first, 52), p2: const Offset(first, 72)),
    );
    expect(tester.getSize(find.text('row')), size);
    await tester.pumpWidget(page(lines()));
    await tester.pumpAndSettle();
    expect(drawn, isNot(paints..line()));
  });

  testWidgets('open already, or Reduce Motion: it is just there', (
    tester,
  ) async {
    // Under a picture it starts lower.
    await tester.pumpWidget(page(lines(open: true, icon: 40)));
    expect(tester.hasRunningAnimations, isFalse);
    expect(
      drawn,
      paints..line(p1: const Offset(first, 60), p2: const Offset(first, 72)),
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(page(lines(), still: true));
    await tester.pumpWidget(page(lines(open: true), still: true));
    expect(drawn, paints..line(p2: const Offset(first, 72)));
  });

  testWidgets('it ends at the last row, and goes on past the others', (
    tester,
  ) async {
    const on = (color: Colors.amber, goesOn: true);
    const ends = (color: Colors.amber, goesOn: false);
    await tester.pumpWidget(page(lines(above: [on])));
    expect(drawn, paints..line(p2: const Offset(first, 72)));
    // The last one: down to the turn, no further.
    await tester.pumpWidget(page(lines(above: [ends])));
    expect(drawn, paints..line(p2: const Offset(first, 29)));
    // Two levels in: the outer line passes by, unless it has ended.
    await tester.pumpWidget(page(lines(above: [on, ends])));
    expect(
      drawn,
      paints
        ..line(p1: const Offset(first, 0), p2: const Offset(first, 72))
        ..line(p2: const Offset(second, 29)),
    );
    await tester.pumpWidget(page(lines(above: [ends, ends])));
    expect(
      drawn,
      paints..line(p1: const Offset(second, 0), p2: const Offset(second, 29)),
    );
  });
}
