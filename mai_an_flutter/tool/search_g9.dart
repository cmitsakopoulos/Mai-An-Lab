// Opt-in 5.2 narrow-phone checks, driven by search_s0_capture.dart.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/library/browse_view.dart';
import 'package:mai_an_lab/library/library_screen.dart';
import 'package:mai_an_lab/search/local_search.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/search/search_toolbar.dart';
import 'package:mai_an_lab/soulseek/soulseek_ui.dart';
import 'package:mai_an_lab/ui/expandable_tile.dart';
import 'package:mai_an_lab/ui/frost.dart';
import 'package:mai_an_lab/ui/progress_banner.dart';
import 'package:mai_an_lab/ui/tokens.dart';

Future<void> captureG9(
  WidgetTester t,
  SearchTabController ctrl, {
  required bool light,
  required bool pinned,
  required double opacity,
  required Future<void> Function() settle,
  required Future<void> Function(Finder) tap,
  required Future<ByteData> Function(String) shot,
  required VoidCallback publish,
  required VoidCallback enqueue,
}) async {
  void checkLibrary() {
    final library = t.element(find.byType(LibraryScreen));
    expect(Theme.of(library).brightness, Brightness.dark);
    expect(Theme.of(library).scaffoldBackgroundColor, Tokens.bg);
  }

  checkLibrary();
  await tap(find.text('Search'));
  final screen = t.element(find.byType(SearchScreen));
  expect(MediaQuery.sizeOf(screen).width, 340);
  expect(GlassScope.opacityOf(screen), opacity);
  expect(
    Theme.of(screen).brightness,
    light ? Brightness.light : Brightness.dark,
  );
  debugPrint(
    'OS ${MediaQuery.platformBrightnessOf(screen)}, host ${Theme.of(screen).brightness}, glass $opacity',
  );

  if (pinned) {
    final platform = t.platformDispatcher;
    platform.platformBrightnessTestValue =
        platform.platformBrightness == Brightness.light
        ? Brightness.dark
        : Brightness.light;
    await settle();
    expect(
      Theme.of(screen).brightness,
      light ? Brightness.light : Brightness.dark,
    );
    return;
  }
  Future<void> check(String name, Map<String, Finder> labels) async {
    expect(t.takeException(), isNull);
    final rgba = await shot(name);
    for (final entry in labels.entries) {
      final f = entry.value;
      final p = t.renderObject<RenderParagraph>(f);
      final fg = p.text.style!.color!;
      // Use the most common rendered pixel inside each text box to include
      // the scrim, glass, ink and selected-row tint behind the glyphs.
      final rect = t.getRect(f);
      final colors = <int, int>{};
      for (var y = rect.top.ceil(); y < rect.bottom.floor(); ++y) {
        for (var x = rect.left.ceil(); x < rect.right.floor(); ++x) {
          final rgb = rgba.getUint32(4 * (340 * y + x)) >> 8;
          if (rgb == (fg.toARGB32() & 0xffffff)) continue;
          colors[rgb] = (colors[rgb] ?? 0) + 1;
        }
      }
      final bg = Color(
        0xff000000 |
            colors.keys.reduce((a, b) => colors[a]! >= colors[b]! ? a : b),
      );
      final ink = Color.alphaBlend(fg, bg);
      final ratio =
          (ink.computeLuminance() + .05) / (bg.computeLuminance() + .05);
      final contrast = ratio >= 1 ? ratio : 1 / ratio;
      debugPrint(
        '$name ${entry.key} ${ink.toARGB32().toRadixString(16)} on ${bg.toARGB32().toRadixString(16)} = ${contrast.toStringAsFixed(2)}',
      );
      expect(contrast, greaterThanOrEqualTo(4.5), reason: '$name ${entry.key}');
    }
    // The inactive field hint is still laid out under the typed query.
    // Exclude the obscured track list while a sheet is open. Unexpanded
    // rows intentionally shorten the artist and album to one line.
    final clipped = t
        .renderObjectList<RenderParagraph>(find.byType(RichText).hitTestable())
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
  await check('sources', {
    'soulseek': find.text('Soulseek'),
    'ready': find.text('Ready').first,
  });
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
  await check('grouped-progress', {
    'title': title,
    'status': find.text(status),
    'stop': find.text('Stop'),
    'folders': find.text('Folders'),
    'source': find.text('Soulseek').first,
    'dock status': find.text('Online'),
    'library tab': find.text('Library'),
  });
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
  final get = find.textContaining('Get ·');
  await check('expanded', {
    'title': title,
    'subtitle': find.textContaining('4 files').first,
    'track': find.text('Sine Study').first,
    'flac': find.text('FLAC').first,
    'mp3': find.text('MP3').first,
    'get': get,
  });
  control(find.byTooltip('Folder details'));
  control(get);
  await tap(get);
  final destination = find.text('On: This phone');
  await check('quality', {
    'heading': find.text('Select Quality'),
    'destination': destination.first,
    'tier': find.text('High'),
    'detail': find.textContaining('320 kbps'),
  });
  await tap(destination);
  await check('destinations', {'second': find.text('On: Studio Mac').last});
  await tap(find.text('On: Studio Mac').last);
  expect(find.text('On: Studio Mac'), findsOneWidget);
  await t.tapAt(const Offset(10, 100));
  await settle();
  await tap(find.text('Tracks'));
  await t.longPress(find.text('Sine Study').first);
  await settle();
  await t.ensureVisible(find.text('Select…'));
  await settle();
  await check('actions', {
    'label': find.text('Quality'),
    'select': find.text('Select…'),
    'detail': find.text('Download several at once'),
  });
  await tap(find.text('Select…'));
  expect(find.byType(Checkbox), findsNWidgets(4));
  await check('selection', {
    'count': find.text('1 selected'),
    'get': find.text('Get selected'),
    'all': find.text('All'),
  });
  expect(find.text('1 selected'), findsOneWidget);
  control(find.text('Get selected'));
  control(find.text('All'));
  await tap(find.text('All'));
  expect(find.text('4 selected'), findsOneWidget);
  await tap(find.byTooltip('Cancel Selection'));
  expect(find.byType(Checkbox), findsNothing);
  await tap(
    find.descendant(
      of: find.byType(SoulseekDockPill),
      matching: find.text('Soulseek'),
    ),
  );
  await check('soulseek-sheet', {
    'status': find.text('Online through VPN'),
    'stay online': find.text('Stay online when I leave'),
    'detail': find.textContaining('disconnects as soon'),
    'community': find.text('Community'),
  });
  Navigator.of(t.element(find.text('Community'))).pop();
  await settle();
  // Changing system brightness while Search is mounted must keep results.
  t.platformDispatcher.platformBrightnessTestValue = light
      ? Brightness.dark
      : Brightness.light;
  await settle();
  expect(
    Theme.of(t.element(find.byType(SearchScreen))).brightness,
    light ? Brightness.dark : Brightness.light,
  );
  expect(ctrl.tracks, hasLength(4));
  t.platformDispatcher.platformBrightnessTestValue = light
      ? Brightness.light
      : Brightness.dark;
  await settle();
  await tap(find.text('Library'));
  checkLibrary();
  await check('library', {'track': find.text('Sine Study')});
  await tap(find.text('Search'));
  await tap(find.text('Folders'));
  enqueue();
  await settle();
  await check('download-dock', {
    'count': find.text('1 queued'),
    'detail': find.text('Waiting to start…'),
  });
  await tap(find.text('1 queued'));
  await check('downloads-sheet', {
    'heading': find.text('Downloads'),
    'count': find.text('1 in progress'),
    'job': find.text('Fixture download'),
  });
}
