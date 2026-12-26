// Small screens (320 pt) and large text (2×) on every phone: Search keeps
// its query field, filter count and Settings apart; cards, sheets and
// Settings rows reflow instead of running off the screen. At 1.0× and 1.3×
// on ordinary widths the layout is the one the goldens pin.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/search/search_cards.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/search/search_toolbar.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/settings_kit.dart';
import 'package:mai_an_lab/settings/settings_page.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'package:mai_an_lab/sources/streamrip_search.dart';
import 'package:mai_an_lab/ui/tokens.dart';

Widget _app(Widget home, double scale) => MaterialApp(
  theme: Tokens.theme(),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: child!,
  ),
  home: home,
);

void _size(WidgetTester tester, double width, [double height = 640]) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

final _searchers = <StreamripSearcher>[];

/// Unmount, close the searcher's idle timer (the list asked for more) and
/// let the page's own timers run out.
Future<void> _done(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  for (final s in _searchers) {
    await s.closeAll();
  }
  _searchers.clear();
  await tester.pump(const Duration(seconds: 10));
}

// Widget tests draw every glyph one em wide (the test font), so text is
// wider here than on a phone; widths below are chosen for that font.
void main() {
  group('Search', () {
    Future<SearchTabController> pumpSearch(
      WidgetTester tester, {
      required double width,
      required double scale,
    }) async {
      _size(tester, width);
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('narrow_search'),
      ))!;
      addTearDown(() => dir.deleteSync(recursive: true));
      final config = (await tester.runAsync(
        () => ConfigController.load(
          ConfigStore(dir.path, template: () async => ''),
        ),
      ))!;
      final searcher = StreamripSearcher(
        readConfig: () async => const SourceConfig(),
        clientFactory: (_, _) => throw UnimplementedError(),
      );
      _searchers.add(searcher);
      final ctrl = SearchTabController(
        repository: () => null,
        config: config,
        searcher: searcher,
      );
      addTearDown(ctrl.dispose);
      ctrl.debugShowResults('Fixture Artist', {
        'track': [
          for (var i = 0; i < 4; i++)
            {
              'id': '$i',
              'media_type': 'track',
              'name': 'Fixture Song $i',
              'artist': 'Fixture Artist',
              'bit_depth': i.isEven ? 24 : 16,
              'sampling_rate': i.isEven ? 96.0 : 44.1,
            },
        ],
        'album': [],
        'artist': [],
      });
      final lib = LibraryController(() async => throw UnimplementedError());
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: SearchScreen(
              landing: LandingController(lib),
              controller: ctrl,
              onOpenSettings: ([_]) {},
              onPlayTrack: (_) {},
              onOpenInLibrary: (_, _) {},
            ),
          ),
          scale,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      return ctrl;
    }

    Rect field(WidgetTester tester) => tester.getRect(find.byType(TextField));

    testWidgets('320 pt at 2×: the query keeps the bar, the source picker '
        'takes the title row, the filter count stays off Settings', (
      tester,
    ) async {
      final ctrl = await pumpSearch(tester, width: 320, scale: 2);
      ctrl.setRefine(ctrl.refine.copyWith(text: 'Song 1'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);

      expect(field(tester).width, greaterThan(150));
      final chip = tester.getRect(find.byType(SourcePickerChip));
      expect(chip.bottom, lessThanOrEqualTo(field(tester).top));
      expect(find.text('Search'), findsNothing, reason: 'the chip heads');

      final gear = tester.getRect(find.byTooltip('Settings'));
      final filter = tester.getRect(find.byTooltip('Filter results'));
      final digit = tester.getRect(
        find.descendant(of: find.byType(Badge), matching: find.text('1')),
      );
      expect(digit.right, lessThanOrEqualTo(filter.right));
      expect(digit.overlaps(gear), isFalse);
      expect(gear.right, lessThanOrEqualTo(320));
      expect(
        tester.getSemantics(find.byTooltip('Filter results')),
        matchesSemantics(
          value: '1 active filter',
          tooltip: 'Filter results',
          isButton: true,
          hasTapAction: true,
          hasFocusAction: true,
          hasEnabledState: true,
          isEnabled: true,
          isFocusable: true,
        ),
      );

      // "Filters hide N · Clear" wraps instead of running off.
      final hidden = find.byKey(const ValueKey('filters-hidden-bar'));
      expect(hidden, findsOneWidget);
      expect(tester.getRect(hidden).right, lessThanOrEqualTo(320));
      expect(find.text('Clear'), findsOneWidget);
      expect(tester.getRect(find.text('Clear')).right, lessThanOrEqualTo(320));
      expect(tester.takeException(), isNull);
      await _done(tester);
    });

    for (final scale in [1.0, 1.3]) {
      testWidgets('at $scale× the source picker stays in the bar', (
        tester,
      ) async {
        await pumpSearch(tester, width: 360, scale: scale);
        expect(tester.takeException(), isNull);
        final chip = tester.getRect(find.byType(SourcePickerChip));
        final bar = field(tester);
        expect(chip.center.dy, closeTo(bar.center.dy, 2));
        expect(chip.right, lessThanOrEqualTo(bar.left));
        expect(find.text('Search'), findsOneWidget);
        await _done(tester);
      });
    }

    testWidgets('the filter sheet scrolls its title with the options only '
        'above 1.5×', (tester) async {
      for (final (scale, scrolls) in [
        (1.0, false),
        (1.3, false),
        (2.0, true),
      ]) {
        await pumpSearch(tester, width: 320, scale: scale);
        await tester.tap(find.byTooltip('Filter results'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        final title = find.textContaining('Sort & filter');
        expect(
          find.ancestor(of: title, matching: find.byType(ListView)),
          scrolls ? findsOneWidget : findsNothing,
          reason: '$scale×',
        );
        expect(tester.takeException(), isNull);
        await _done(tester);
      }
    });
  });

  group('compact SearchEmptyState', () {
    Future<(Rect, Rect)> pumpCard(
      WidgetTester tester, {
      required double width,
      required double scale,
      required String action,
    }) async {
      _size(tester, width);
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(12),
              child: SearchEmptyState(
                icon: Icons.travel_explore_rounded,
                message: 'Not searched on Soulseek yet.',
                actionLabel: action,
                onAction: () {},
                compact: true,
              ),
            ),
          ),
          scale,
        ),
      );
      expect(tester.takeException(), isNull, reason: '$width/$scale');
      return (
        tester.getRect(find.text('Not searched on Soulseek yet.')),
        tester.getRect(find.byType(OutlinedButton)),
      );
    }

    testWidgets('the action sits beside the message while it fits', (
      tester,
    ) async {
      for (final width in [320.0, 360.0]) {
        for (final scale in [1.0, 1.2]) {
          final (text, button) = await pumpCard(
            tester,
            width: width,
            scale: scale,
            action: 'Retry',
          );
          expect(button.left, greaterThan(text.right), reason: '$width');
          expect(button.center.dy, closeTo(text.center.dy, 12));
        }
      }
    });

    testWidgets('a long action or large text goes under the message, '
        'whole and on screen', (tester) async {
      for (final (scale, action) in [
        (1.0, 'Search Soulseek again'),
        (2.0, 'Retry'),
        (2.0, 'Save to wishlist'),
      ]) {
        final (text, button) = await pumpCard(
          tester,
          width: 320,
          scale: scale,
          action: action,
        );
        expect(button.top, greaterThanOrEqualTo(text.bottom), reason: action);
        expect(button.right, lessThanOrEqualTo(320 - 12));
        expect(button.height, greaterThanOrEqualTo(40));
      }
    });
  });

  group('Settings', () {
    final template = File('assets/config_template.toml').readAsStringSync();

    Future<void> pumpPage(
      WidgetTester tester,
      SettingsPage page, {
      required double width,
      required double scale,
    }) async {
      _size(tester, width);
      final dir = Directory.systemTemp.createTempSync('narrow_settings');
      addTearDown(() => dir.deleteSync(recursive: true));
      // Storage reads the app folders.
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => dir.path);
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      late ConfigController config;
      late LibraryController library;
      await tester.runAsync(() async {
        config = await ConfigController.load(
          ConfigStore(dir.path, template: () async => template),
        );
        library = LibraryController(
          () => LibraryRepository.open('${dir.path}/l.db', writable: true),
        );
        await library.load();
      });
      await tester.pumpWidget(
        _app(
          SettingsScreen(
            initial: page,
            deps: SettingsDeps(
              dataDir: dir.path,
              config: config,
              library: library,
              player: ValueNotifier<PlayerController?>(null),
              haptics: Haptics(const HapticsConfig(enabled: false)),
            ),
          ),
          scale,
        ),
      );
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> scrollThrough(WidgetTester tester) async {
      for (var i = 0; i < 25; i++) {
        if (find.byType(Scrollable).evaluate().isEmpty) return;
        await tester.drag(
          find.byType(Scrollable).first,
          const Offset(0, -250),
          warnIfMissed: false,
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);
      }
    }

    for (final (width, scale) in [(320.0, 1.0), (320.0, 2.0), (390.0, 2.0)]) {
      testWidgets('every Settings page lays out at $width pt and $scale×', (
        tester,
      ) async {
        for (final page in SettingsPage.values.where((p) => !p.inHub)) {
          await pumpPage(tester, page, width: width, scale: scale);
          expect(tester.takeException(), isNull, reason: page.name);
          await scrollThrough(tester);
          await tester.pumpWidget(const SizedBox());
        }
      });
    }

    Rect titleOf(WidgetTester tester, String title) =>
        tester.getRect(find.text(title));
    Rect controlOf(WidgetTester tester, String option) =>
        tester.getRect(find.bySemanticsLabel(option).first);

    testWidgets('an inline choice stays beside its title while the title '
        'has room, and goes under it otherwise', (tester) async {
      Future<void> check(double width, double scale, bool beside) async {
        _size(tester, width);
        await tester.pumpWidget(
          _app(
            Scaffold(
              body: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  SettingsSegmentedTile<String>(
                    title: 'Startup Page',
                    value: 'Library',
                    options: const [
                      SettingsOption('Library', 'Library'),
                      SettingsOption('Search', 'Search'),
                      SettingsOption('Jarvis', 'Hub'),
                    ],
                    onChanged: (_) {},
                  ),
                ],
              ),
            ),
            scale,
          ),
        );
        expect(tester.takeException(), isNull, reason: '$width/$scale');
        final title = titleOf(tester, 'Startup Page');
        final control = controlOf(tester, 'Library');
        if (beside) {
          expect(control.left, greaterThan(title.right), reason: '$width');
        } else {
          expect(control.top, greaterThanOrEqualTo(title.bottom));
        }
      }

      await check(520, 1.0, true);
      await check(560, 1.3, true);
      await check(320, 1.0, false);
      await check(390, 2.0, false);
    });

    testWidgets('slider end labels keep their places, and wrap at 2×', (
      tester,
    ) async {
      for (final scale in [1.0, 2.0]) {
        _size(tester, 320);
        await tester.pumpWidget(
          _app(
            Scaffold(
              body: ListView(
                children: [
                  SettingsSliderTile(
                    title: 'Glass Opacity',
                    value: 0.5,
                    valueLabel: '50%',
                    marks: const ['Clear', 'Balanced', 'Solid'],
                    onChanged: (_) {},
                  ),
                ],
              ),
            ),
            scale,
          ),
        );
        expect(tester.takeException(), isNull, reason: '$scale×');
        final clear = tester.getRect(find.text('Clear'));
        final solid = tester.getRect(find.text('Solid'));
        expect(clear.left, SettingsStyle.hPad);
        expect(solid.right, 320 - SettingsStyle.hPad);
      }
    });
  });
}
