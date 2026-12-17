import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/search/search_refine.dart';
import 'package:mai_an_lab/search/search_toolbar.dart';
import 'package:mai_an_lab/ui/page_header.dart';
import 'package:mai_an_lab/ui/tokens.dart';

void main() {
  for (final width in [320.0, 402.0]) {
    for (final scale in [1.0, 2.0, 3.1]) {
      for (final theme in Brightness.values) {
        testWidgets('iPhone filter and settings at $width, $scale, $theme', (
          t,
        ) async {
          t.view.devicePixelRatio = 1;
          t.view.physicalSize = Size(width, width == 320 ? 568 : 874);
          addTearDown(t.view.reset);
          final ctrl = SearchTabController(repository: () => null);
          addTearDown(ctrl.dispose);
          var opened = 0;
          await t.pumpWidget(
            MaterialApp(
              theme: Tokens.theme(
                brightness: theme,
              ).copyWith(platform: TargetPlatform.iOS),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: Scaffold(
                body: ListenableBuilder(
                  listenable: ctrl,
                  builder: (_, _) => Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      SearchFilterAction(ctrl: ctrl),
                      HeaderAction(
                        icon: Icons.settings_outlined,
                        tooltip: 'Settings',
                        onPressed: () => opened++,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          final filter = find.byTooltip('Filter results');
          final settings = find.byTooltip('Settings');
          for (final n in [1, 2]) {
            ctrl.setRefine(SearchRefine(text: 'local', hideOwned: n == 2));
            await t.pumpAndSettle();
            final left = t.getRect(filter);
            final right = t.getRect(settings);
            for (final box in [left, right]) {
              expect(box.width, greaterThanOrEqualTo(44));
              expect(box.height, greaterThanOrEqualTo(44));
            }
            expect(left.overlaps(right), isFalse);
            // Measure the painted circle, not just its numeral or button.
            final badge = t.getRect(
              find
                  .ancestor(
                    of: find.text('$n'),
                    matching: find.byType(DecoratedBox),
                  )
                  .first,
            );
            expect(badge.intersect(left), badge);
            expect(
              badge.overlaps(t.getRect(find.byIcon(Icons.tune_rounded))),
              isFalse,
            );
            expect(badge.overlaps(right), isFalse);
            expect(
              t.getSemantics(filter).value,
              n == 1 ? '1 active filter' : '2 active filters',
            );
            await t.tap(settings);
            await t.pumpAndSettle();
            expect(opened, n);
            expect(find.text('Reset'), findsNothing);
            await t.tapAt(badge.center);
            await t.pumpAndSettle();
            expect(opened, n);
            final reset = find.text('Reset');
            expect(
              MediaQuery.textScalerOf(t.element(reset)).scale(16),
              16 * scale,
            );
            await t.ensureVisible(reset);
            await t.tap(reset);
            await t.pumpAndSettle();
            await t.tap(find.byType(FilledButton));
            await t.pumpAndSettle();
            expect(ctrl.refine.isDefault, isTrue);
            expect(find.text('$n'), findsNothing);
            expect(t.getSemantics(filter).value, isEmpty);
          }
        });
      }
    }
  }
}
