import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/ui/slide_track.dart';
import 'package:mai_an_lab/ui/sliding_segmented.dart';
import 'package:mai_an_lab/ui/tokens.dart';

/// IK4: the capsule switches (List and Roadmap, the Hub's Devices, Music and
/// Friends, the Library's and Search's views) are 36 to 42 high. An iPhone
/// takes taps over 44, without drawing them any differently.
void main() {
  const heights = {'queue': 36.0, 'Search': 38.0, 'Hub': 40.0, 'dock': 48.0};

  Future<List<String>> pump(
    WidgetTester t,
    double height, {
    required bool frosted,
  }) async {
    final picked = <String>[];
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Center(
          child: SizedBox(
            width: 288,
            child: SlidingSegmented<String>(
              segments: const [
                Segment(value: 'a', label: 'List', icon: Icons.list),
                Segment(value: 'b', label: 'Roadmap', icon: Icons.route),
              ],
              selected: 'a',
              onSelect: picked.add,
              accent: Colors.cyan,
              height: height,
              frosted: frosted,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    return picked;
  }

  for (final MapEntry(key: where, value: height) in heights.entries) {
    for (final frosted in [true, false]) {
      testWidgets(
        '$where switch, frosted $frosted: 44 to touch',
        (t) async {
          final semantics = t.ensureSemantics();
          final picked = await pump(t, height, frosted: frosted);
          await expectLater(t, meetsGuideline(iOSTapTargetGuideline));
          await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
          final box = t.getRect(find.byType(SlidingSegmented<String>));
          // The very top and bottom edges, over the second segment.
          final x = box.left + box.width * .75;
          await t.tapAt(Offset(x, box.center.dy - 21));
          await t.tapAt(Offset(x, box.center.dy + 21));
          expect(picked, ['b', 'b']);
          semantics.dispose();
        },
        variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      );

      testWidgets(
        '$where switch, frosted $frosted: drawn as it was',
        (t) async {
          await pump(t, height, frosted: frosted);
          final box = t.getRect(find.byType(SlidingSegmented<String>));
          final pill = t.getRect(
            find
                .descendant(
                  of: find.byKey(SlideTrack.pillKey),
                  matching: find.byType(DecoratedBox),
                )
                .first,
          );
          // The unfrosted capsule has its edge inside.
          expect(pill.height, closeTo(height - 6, frosted ? 0 : 2));
          expect(pill.center.dy, box.center.dy);
          expect(t.getCenter(find.text('Roadmap')).dy, box.center.dy);
        },
        variant: TargetPlatformVariant.mobile(),
      );
    }
  }

  testWidgets(
    'Android keeps its height',
    (t) async {
      await pump(t, 36, frosted: true);
      expect(t.getSize(find.byType(SlidingSegmented<String>)).height, 36);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
