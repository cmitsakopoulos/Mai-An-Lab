import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/ui/page_header.dart';
import 'package:mai_an_lab/ui/tokens.dart';

/// 5.3 hub polish L1: the large, collapsing page title.
void main() {
  Widget page({
    Size size = const Size(400, 860),
    bool largeTitle = true,
    String title = 'Library',
    String? caption,
    void Function(double)? onTop,
  }) => MaterialApp(
    theme: Tokens.theme(),
    home: MediaQuery(
      data: MediaQueryData(size: size),
      child: Scaffold(
        body: PageHeader(
          title: title,
          caption: caption,
          largeTitle: largeTitle,
          child: Builder(
            builder: (context) {
              onTop?.call(HeaderInsets.topOf(context));
              return ListView(
                padding: EdgeInsets.only(top: HeaderInsets.topOf(context)),
                children: [
                  for (var i = 0; i < 80; i++)
                    SizedBox(height: 50, child: Text('row $i')),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );

  double largeHeight(WidgetTester tester) =>
      tester.getSize(find.byKey(PageHeader.largeTitleKey)).height;

  testWidgets('shows a large title that collapses as the page scrolls', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final tops = <double>[];
    await tester.pumpWidget(page(onTop: tops.add));
    await tester.pumpAndSettle();

    final full = largeHeight(tester);
    expect(full, greaterThan(40));
    final top = tops.last;

    await tester.drag(find.byType(ListView), const Offset(0, -20));
    await tester.pump();
    expect(largeHeight(tester), closeTo(full - 20, 1));

    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(largeHeight(tester), 0);
    // The content's inset stays put: content and chrome move together.
    expect(tops.last, top);
  });

  testWidgets('tapping the title scrolls back to the top', (tester) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -600));
    await tester.pumpAndSettle();
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
    expect(scroll.position.pixels, greaterThan(500));

    // Collapsed: the small title in the top row is the one that shows.
    await tester.tap(find.text('Library').first, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(scroll.position.pixels, 0);
    expect(largeHeight(tester), greaterThan(40));
  });

  testWidgets('is a heading for screen readers', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.text('Library').last),
      matchesSemantics(
        label: 'Library',
        isHeader: true,
        hasTapAction: true,
        onTapHint: 'Scroll to top',
      ),
    );
    handle.dispose();
  });

  testWidgets('stays compact on a short screen', (tester) async {
    tester.view.physicalSize = const Size(860, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(page(size: const Size(860, 400)));
    await tester.pumpAndSettle();
    expect(find.text('Library'), findsOneWidget);
    expect(find.byKey(PageHeader.largeTitleKey), findsNothing);
  });

  testWidgets('a long title shrinks to fit instead of being cut off', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      page(title: 'Soulseek via Companion on a very long line'),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final text = tester.widget<Text>(
      find.text('Soulseek via Companion on a very long line').last,
    );
    expect(text.overflow, isNot(TextOverflow.ellipsis));
  });
}
