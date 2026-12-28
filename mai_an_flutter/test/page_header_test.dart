import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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
          actions: [
            HeaderAction(
              icon: Icons.settings_outlined,
              tooltip: 'Settings',
              onPressed: () {},
            ),
          ],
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

  Finder big() => find.byKey(PageHeader.largeTitleKey);

  testWidgets('the large title sits in the row of the actions, centred on '
      'them (P10)', (tester) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    final title = tester.getCenter(find.text('Library').last).dy;
    final icon = tester.getCenter(find.byIcon(Icons.settings_outlined)).dy;
    expect(title, closeTo(icon, 2));
    // No empty row above it: the row is barely taller than the compact one.
    final rowBottom = tester.getBottomLeft(find.byType(Row).first).dy;
    expect(rowBottom, lessThan(PageHeader.titleRowHeight + 16));
  });

  testWidgets('the large title shrinks in place as the page scrolls', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final tops = <double>[];
    await tester.pumpWidget(page(onTop: tops.add));
    await tester.pumpAndSettle();
    expect(big(), findsOneWidget);
    final top = tops.last;

    await tester.drag(find.byType(ListView), const Offset(0, -40));
    await tester.pump();
    final scale = tester.widget<Transform>(
      find.descendant(of: big(), matching: find.byType(Transform)).first,
    );
    expect(scale.transform.entry(0, 0), lessThan(1));

    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(big(), findsNothing);
    final icon = tester.getCenter(find.byIcon(Icons.settings_outlined)).dy;
    expect(tester.getCenter(find.text('Library')).dy, closeTo(icon, 2));
    // The content's inset stays put while the header shrinks.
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
    expect(big(), findsOneWidget);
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

  testWidgets('a long title takes two lines instead of small print', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    RenderParagraph shown(String title) => tester.renderObject(
      find.descendant(
        of: find.byKey(PageHeader.largeTitleKey),
        matching: find.text(title),
      ),
    );
    // A little long: one line, smaller, whole.
    await tester.pumpWidget(page(title: 'Audio quality'));
    await tester.pumpAndSettle();
    expect(shown('Audio quality').maxLines, 1);
    expect(shown('Audio quality').didExceedMaxLines, isFalse);
    // Longer: two lines, whole, and no smaller than the compact title.
    await tester.pumpWidget(page(title: 'Soulseek via Companion'));
    await tester.pumpAndSettle();
    final two = shown('Soulseek via Companion');
    expect(two.maxLines, 2);
    expect(two.didExceedMaxLines, isFalse);
    expect(two.text.style!.fontSize, 20);
    expect(tester.takeException(), isNull);
  });
}
