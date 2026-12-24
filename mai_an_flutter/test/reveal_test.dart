import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/ui/reveal.dart';

void main() {
  for (final still in [false, true]) {
    testWidgets(
      'Rows unfold and fold where they are${still ? ', at once '
                'with Reduce Motion' : ''}',
      (t) async {
        final rows = RevealRows();
        var names = ['a', 'b', 'c'];
        late StateSetter set;
        await t.pumpWidget(
          MediaQuery(
            data: MediaQueryData(disableAnimations: still),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: StatefulBuilder(
                builder: (_, setState) {
                  set = setState;
                  return ListView(
                    children: rows.of(changed: () => setState(() {}), [
                      for (final n in names)
                        SizedBox(key: ValueKey(n), height: 40, child: Text(n)),
                    ]),
                  );
                },
              ),
            ),
          ),
        );
        double top(String n) => t.getTopLeft(find.text(n)).dy;
        // There from the start.
        expect(top('c'), 80);
        expect(t.hasRunningAnimations, isFalse);

        set(() => names = ['a', 'c']);
        await t.pump();
        if (!still) {
          await t.pump(const Duration(milliseconds: 150));
          expect(find.text('b'), findsOneWidget);
          expect(top('c'), inExclusiveRange(40, 80));
        }
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.text('b'), findsNothing);
        expect(find.byType(Reveal), findsNWidgets(2));
        expect(top('c'), 40);

        set(() => names = ['a', 'd', 'c']);
        await t.pump();
        if (!still) {
          await t.pump(const Duration(milliseconds: 60));
          expect(top('c'), inExclusiveRange(40, 80));
        }
        await t.pumpAndSettle();
        expect(top('c'), 80);

        // Gone and back again before it was shut.
        set(() => names = ['a', 'c']);
        await t.pump();
        await t.pump(const Duration(milliseconds: 60));
        set(() => names = ['a', 'd', 'c']);
        await t.pumpAndSettle();
        expect(top('c'), 80);
        expect(find.byType(Reveal), findsNWidgets(3));
      },
    );
  }
}
