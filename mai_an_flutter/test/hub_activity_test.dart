import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/together/hub_activity.dart';

Widget _wrap(Widget child) => MaterialApp(
  home: Scaffold(body: Column(children: [child])),
);

HubActivity _item(String id, {Widget? mark}) => HubActivity(
  id: id,
  avatar: const SizedBox(width: 40, height: 40),
  title: 'Title $id',
  subtitle: 'Song $id',
  mark: mark,
);

void main() {
  final phones = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });
  testWidgets(
    'Activity rolls up after five seconds and skips the slide with reduced motion',
    (t) async {
      final card = _wrap(HubActivityCard(items: [_item('a'), _item('b')]));
      await t.pumpWidget(card);
      final y = t.getCenter(find.text('Title a')).dy;
      await t.pump(const Duration(milliseconds: 4999));
      expect(find.text('Title b'), findsNothing);
      await t.pump(const Duration(milliseconds: 1));
      await t.pump(const Duration(milliseconds: 160));
      expect(t.getCenter(find.text('Title a')).dy, lessThan(y));
      expect(t.getCenter(find.text('Title b')).dy, greaterThan(y));
      await t.pump(const Duration(milliseconds: 160));
      expect(t.getCenter(find.text('Title b')).dy, y);
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await t.pump();
      await t.pump(const Duration(milliseconds: 4680));
      await t.pump(const Duration(milliseconds: 100));
      expect(find.text('Title b'), findsNothing);
      expect(t.getCenter(find.text('Title a')).dy, y);
      await t.pumpWidget(const SizedBox());
    },
    variant: phones,
  );

  testWidgets('the activity card hides when there is nothing to show', (
    t,
  ) async {
    await t.pumpWidget(_wrap(const HubActivityCard(items: [])));
    expect(find.byType(Material), findsOneWidget); // only the Scaffold's
    expect(find.textContaining('Title'), findsNothing);
  });

  testWidgets('the activity card rolls to the next line, and swipes', (
    t,
  ) async {
    await t.pumpWidget(
      _wrap(HubActivityCard(items: [_item('a'), _item('b'), _item('c')])),
    );
    expect(find.text('Title a'), findsOneWidget);
    await t.pump(HubActivityCard.dwell);
    await t.pumpAndSettle();
    expect(find.text('Title b'), findsOneWidget);
    expect(find.text('Title a'), findsNothing);
    await t.fling(find.text('Title b'), const Offset(-300, 0), 1000);
    await t.pumpAndSettle();
    expect(find.text('Title c'), findsOneWidget);
    // Stays on the same line when the list changes around it.
    await t.pumpWidget(
      _wrap(HubActivityCard(items: [_item('x'), _item('c'), _item('a')])),
    );
    await t.pumpAndSettle();
    expect(find.text('Title c'), findsOneWidget);
    await t.pumpWidget(_wrap(const SizedBox()));
  });

  testWidgets('the floppy says whether the song is yours, in words too', (
    t,
  ) async {
    await t.pumpWidget(
      _wrap(
        HubActivityCard(
          items: [_item('a', mark: const LibraryDisk(have: true))],
        ),
      ),
    );
    expect(find.bySemanticsLabel(RegExp('In your library')), findsOneWidget);
    await t.pumpWidget(
      _wrap(
        HubActivityCard(
          items: [_item('a', mark: const LibraryDisk(have: false))],
        ),
      ),
    );
    expect(
      find.bySemanticsLabel(RegExp('Not in your library')),
      findsOneWidget,
    );
  });

  testWidgets('a shortcut says its count and opens', (t) async {
    var opened = 0;
    await t.pumpWidget(
      _wrap(
        Row(
          children: [
            Expanded(
              child: HubShortcut(
                icon: Icons.forum_rounded,
                title: 'Messages',
                count: 3,
                onTap: () => opened++,
              ),
            ),
          ],
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('3'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Messages, 3 new')), findsOneWidget);
    await t.tap(find.text('Messages'));
    expect(opened, 1);
  });
}
