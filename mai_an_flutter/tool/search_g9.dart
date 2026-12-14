// Opt-in 5.2 narrow-phone checks, driven by search_s0_capture.dart.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/library/browse_view.dart';
import 'package:mai_an_lab/search/local_search.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/search/search_toolbar.dart';
import 'package:mai_an_lab/ui/expandable_tile.dart';
import 'package:mai_an_lab/ui/frost.dart';
import 'package:mai_an_lab/ui/progress_banner.dart';
import 'package:mai_an_lab/ui/tokens.dart';

Future<void> captureG9(
  WidgetTester t,
  SearchTabController ctrl, {
  required bool probe,
  required double opacity,
  required Future<void> Function() settle,
  required Future<void> Function(Finder) tap,
  required Future<void> Function(String) shot,
  required VoidCallback publish,
}) async {
  final screen = t.element(find.byType(SearchScreen));
  expect(MediaQuery.sizeOf(screen).width, 340);
  expect(GlassScope.opacityOf(screen), opacity);
  expect(
    Theme.of(screen).brightness,
    probe ? Brightness.light : Brightness.dark,
  );
  debugPrint(
    'OS ${MediaQuery.platformBrightnessOf(screen)}, host ${Theme.of(screen).brightness}, glass $opacity',
  );

  Future<void> check(String name) async {
    expect(t.takeException(), isNull);
    await shot(name);
    // The inactive field hint is still laid out under the typed query.
    final clipped = t
        .renderObjectList<RenderParagraph>(find.byType(RichText))
        .where(
          (p) =>
              p.didExceedMaxLines &&
              p.text.toPlainText() != 'Search Soulseek: artist, album, file…',
        )
        .map((p) => p.text.toPlainText());
    expect(clipped, isEmpty, reason: name);
  }

  void control(Finder f) {
    expect(f.hitTestable(), findsOneWidget);
    final rect = t.getRect(f);
    expect(rect.intersect(const Rect.fromLTWH(0, 0, 340, 850)), rect);
    if (t.widget(f) is Text) {
      expect(t.renderObject<RenderParagraph>(f).didExceedMaxLines, isFalse);
    }
  }

  final chip = find.byType(SourcePickerChip);
  final rotation = find.byType(AnimatedRotation);
  expect(
    t
        .widget<AnimatedRotation>(find.descendant(of: chip, matching: rotation))
        .duration,
    Tokens.motionBase,
  );
  await tap(chip);
  final menu = ModalRoute.of(t.element(find.text('Soulseek')))!;
  expect(menu.transitionDuration, Tokens.motionSlow);
  expect(menu.reverseTransitionDuration, Tokens.motionFast);
  await tap(find.text('Soulseek'));
  unawaited(ctrl.search('sine', mode: SearchViewMode.albums));
  await settle();
  await t.pump(const Duration(seconds: 2));
  await settle();
  publish();
  await settle();
  expect(ctrl.tracks, hasLength(4));
  expect(ctrl.albums.single['source_count'], 2);
  final bar = find.byType(ViewBar);
  expect(
    t
        .widget<AnimatedAlign>(
          find.descendant(of: bar, matching: find.byType(AnimatedAlign)),
        )
        .duration,
    Tokens.motionBase,
  );
  expect(
    t
        .widget<AnimatedOpacity>(
          find.descendant(of: bar, matching: find.byType(AnimatedOpacity)),
        )
        .duration,
    Tokens.motionFast,
  );
  final status = t.widget<ProgressBanner>(find.byType(ProgressBanner)).status;
  expect(status, contains('2 people, 8 files'));
  debugPrint('Progress: $status');
  final title = find.text('Frequency Studies');
  final foreground = t
      .renderObject<RenderParagraph>(title)
      .text
      .style!
      .color!
      .computeLuminance();
  final background = Theme.of(
    screen,
  ).scaffoldBackgroundColor.computeLuminance();
  final ratio = (foreground + 0.05) / (background + 0.05);
  final contrast = ratio >= 1 ? ratio : 1 / ratio;
  debugPrint('Folder title on scaffold: ${contrast.toStringAsFixed(2)}:1');
  // Light-host contrast is diagnostic while the app ships a dark theme.
  if (!probe) expect(contrast, greaterThanOrEqualTo(4.5));
  await check('grouped-progress');
  control(find.text('Folders'));
  control(find.text('Tracks'));
  control(find.text('Stop'));
  await tap(find.text('Stop'));
  expect(find.byType(ProgressBanner), findsNothing);
  final tile = find.byType(ExpandableTile);
  final arrow = find.descendant(of: tile, matching: rotation);
  final closed = t.widget<AnimatedRotation>(arrow);
  expect(closed.turns, 0);
  debugPrint('Folder rotation: ${closed.duration.inMilliseconds} ms');
  expect(closed.duration, Tokens.motionBase);
  control(title);
  await tap(title);
  expect(t.widget<AnimatedRotation>(arrow).turns, 0.25);
  await check('expanded');
  control(find.byTooltip('Folder details'));
  control(find.textContaining('Get ·'));
  await tap(find.text('Tracks'));
  await t.longPress(find.text('Sine Study').first);
  await settle();
  await t.ensureVisible(find.text('Select…'));
  await settle();
  await tap(find.text('Select…'));
  expect(find.byType(Checkbox), findsNWidgets(4));
  await check('selection');
  expect(find.text('1 selected'), findsOneWidget);
  control(find.text('Get selected'));
  control(find.text('All'));
  await tap(find.text('All'));
  expect(find.text('4 selected'), findsOneWidget);
  await tap(find.byTooltip('Cancel Selection'));
  expect(find.byType(Checkbox), findsNothing);
}
