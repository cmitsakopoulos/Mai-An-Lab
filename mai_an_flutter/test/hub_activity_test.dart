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

  testWidgets('tiles sit two to a row with a count badge', (t) async {
    var opened = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HubTileGrid(
            tiles: [
              HubTile(
                icon: Icons.forum_rounded,
                title: 'Messages',
                detail: 'Ana: hi',
                count: 3,
                onTap: () => opened++,
              ),
              HubTile(
                index: 1,
                icon: Icons.people_alt_rounded,
                title: 'Friends',
                detail: '4 friends',
                onTap: () {},
              ),
              HubTile(
                index: 2,
                icon: Icons.devices_rounded,
                title: 'Linked',
                detail: 'To Mac',
                dot: Colors.green,
                onTap: () {},
              ),
            ],
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('3'), findsOneWidget);
    // Only titles on the tiles; the detail is for screen readers (R6).
    expect(find.text('Ana: hi'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('Messages, 3 new')), findsOneWidget);
    final m = t.getTopLeft(find.text('Messages'));
    final f = t.getTopLeft(find.text('Friends'));
    final l = t.getTopLeft(find.text('Linked'));
    expect(m.dy, f.dy);
    expect(f.dx, greaterThan(m.dx));
    expect(l.dy, greaterThan(m.dy));
    await t.tap(find.text('Messages'));
    expect(opened, 1);
  });
}
