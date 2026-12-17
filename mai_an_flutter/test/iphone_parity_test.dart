import 'dart:ui' show CheckedState, Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart' show Track;
import 'package:mai_an_lab/downloads/downloads_page.dart';
import 'package:mai_an_lab/downloads/download_queue.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/browse_view.dart';
import 'package:mai_an_lab/search/local_search.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/ui/source_capsule.dart';
import 'package:mai_an_lab/ui/anchored_menu.dart';
import 'package:mai_an_lab/ui/dock_material.dart';
import 'package:mai_an_lab/ui/frost.dart';
import 'package:mai_an_lab/ui/glass_search_bar.dart';
import 'package:mai_an_lab/ui/media_row.dart';
import 'package:mai_an_lab/ui/tokens.dart';

class _Host extends Fake implements DownloadHost {}

Widget fixture(
  Widget child, {
  Brightness brightness = Brightness.dark,
  double size = 2,
  double keyboard = 0,
  bool reduce = true,
}) => MaterialApp(
  theme: Tokens.theme(
    brightness: brightness,
  ).copyWith(platform: TargetPlatform.iOS),
  builder: (context, route) => GlassScope(
    opacity: reduce ? 1 : .15,
    child: MediaQuery(
      data: MediaQuery.of(context).copyWith(
        disableAnimations: reduce,
        highContrast: reduce,
        textScaler: TextScaler.linear(size),
        viewPadding: const EdgeInsets.fromLTRB(0, 40, 0, 20),
        viewInsets: EdgeInsets.only(bottom: keyboard),
      ),
      child: route!,
    ),
  ),
  home: Scaffold(body: child),
);

void narrow(WidgetTester t) {
  t.view.physicalSize = const Size(320, 640);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

void main() {
  testWidgets('Search keeps whole metadata fields and speaks all at 200%', (
    t,
  ) async {
    narrow(t);
    const description = 'Tides  ·  A very long record title  ·  4 sources';
    await t.pumpWidget(
      fixture(
        const SizedBox(
          height: 144,
          child: MediaRow(
            look: RowLook.search,
            title: 'Waves',
            badge: 'FLAC',
            subtitle: description,
            trailing: SizedBox(width: 88),
          ),
        ),
      ),
    );
    final subtitle = find.text('Tides');
    expect(t.widget<Text>(subtitle).semanticsLabel, description);
    final line = find.descendant(of: subtitle, matching: find.byType(RichText));
    expect(t.renderObject<RenderParagraph>(line).didExceedMaxLines, isFalse);
    expect(t.takeException(), isNull);
  });

  testWidgets('Local matches wrap and stay tappable at 200% text', (t) async {
    narrow(t);
    const track = Track(
      id: 1,
      path: '/fixture/1.flac',
      title: 'Tides',
      artist: 'Harbour',
      album: 'Coastline',
      duration: 177,
      format: 'flac',
    );
    final matches = LocalMatches(tracks: List.filled(30, track));
    var toggled = false;
    String? opened;
    Widget section(bool expanded) => fixture(
      SingleChildScrollView(
        child: LocalLibrarySection(
          query: 'coastline',
          matches: matches,
          mode: SearchViewMode.tracks,
          expanded: expanded,
          onToggle: () => toggled = true,
          onPlayTrack: (_) {},
          onOpenInLibrary: (_, query) => opened = query,
        ),
      ),
    );
    await t.pumpWidget(section(false));
    await t.tap(find.text('Show (30)').hitTestable());
    expect(toggled, isTrue);
    await t.pumpWidget(section(true));
    final all = find.text('See all 30 in Library');
    await t.ensureVisible(all);
    await t.pumpAndSettle();
    await t.tap(all.hitTestable());
    expect(opened, 'coastline');
    expect(t.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets('AX menu stays reachable over the keyboard, $brightness', (
      t,
    ) async {
      narrow(t);
      int? picked;
      final button = Builder(
        builder: (c) => IconButton(
          tooltip: 'Sort',
          icon: const Icon(Icons.sort),
          onPressed: () async {
            picked = await showAnchoredMenu<int>(
              c,
              selected: 0,
              items: [
                for (var i = 0; i < 8; i++)
                  AnchoredMenuItem(value: i, label: 'Option $i'),
                const AnchoredMenuItem(
                  value: 8,
                  label: 'Show tracks not on this phone',
                  checked: true,
                  dividerBefore: true,
                ),
              ],
            );
          },
        ),
      );
      await t.pumpWidget(
        fixture(
          Padding(
            padding: const EdgeInsets.only(top: 58),
            child: Align(alignment: Alignment.topRight, child: button),
          ),
          keyboard: 238,
          brightness: brightness,
        ),
      );
      await t.tap(find.byTooltip('Sort'));
      await t.pumpAndSettle();
      final menu = find.byKey(const ValueKey('anchored-menu-glass'));
      expect(t.getRect(menu).bottom, lessThanOrEqualTo(640 - 238 - 8));
      expect(t.getRect(menu).right, lessThanOrEqualTo(312));
      expect(
        find.descendant(of: menu, matching: find.byType(BackdropFilter)),
        findsNothing,
      );
      final first = find.text('Option 0');
      final context = t.element(first);
      expect(ModalRoute.of(context)!.transitionDuration, Duration.zero);
      expect(t.getSemantics(first).flagsCollection.isSelected, Tristate.isTrue);
      final ink = t.widget<Text>(first).style!.color!;
      final background = Color.alphaBlend(
        Theme.of(context).colorScheme.primary.withValues(alpha: .12),
        context.tones.surface,
      );
      expect(DockMaterial.contrast(ink, background), greaterThanOrEqualTo(4.5));
      final toggle = find.text('Show tracks not on this phone');
      await t.ensureVisible(toggle);
      await t.pumpAndSettle();
      expect(
        t.getSemantics(toggle).flagsCollection.isChecked,
        CheckedState.isTrue,
      );
      await t.tap(toggle);
      await t.pumpAndSettle();
      expect(picked, 8);
      expect(menu, findsNothing);
    });

    testWidgets(
      'Idle Downloads, failed, Retry, Cancel, Dismiss at 200%, $brightness',
      (t) async {
        narrow(t);
        final ctrl = SearchTabController(repository: () => null);
        addTearDown(ctrl.dispose);
        final queue = DownloadQueue(_Host())..holdWorker = true;
        final job = queue.enqueue({
          'source': 'companion',
          'name': 'Night Train',
          'artist': 'The Lanterns',
          'id': 'fixture',
          'url': 'fixture',
        });
        queue.remove(job.id);
        queue.set(
          job,
          state: JobState.failed,
          status: 'Failed',
          detail: 'Computer offline. Check the connection and retry.',
        );
        await t.pumpWidget(
          fixture(
            Builder(
              builder: (context) => SourceCapsule(
                search: ctrl,
                downloads: queue,
                onSearchTab: true,
                onOpenDownloads: () =>
                    openDownloadsPage(context, queue: queue, onSnack: (_) {}),
              ),
            ),
            brightness: brightness,
          ),
        );
        expect(queue.isIdle, isTrue);
        final entry = find.bySemanticsLabel('Downloads');
        expect(
          find.descendant(
            of: find.byType(SourceCapsule),
            matching: find.text('Downloads'),
          ),
          findsOneWidget,
        );
        expect(t.getSemantics(entry).value, '1 failed');
        expect(t.getSize(entry).height, greaterThanOrEqualTo(44));
        await t.tap(entry);
        await t.pumpAndSettle();
        expect(find.text('1 failed'), findsOneWidget);
        final failure = find.textContaining('Computer offline.');
        expect(failure, findsOneWidget);
        expect(
          DockMaterial.contrast(
            t.widget<Text>(failure).style!.color!,
            t.element(failure).tones.surface2,
          ),
          greaterThanOrEqualTo(7),
        );
        expect(find.text('1 finished'), findsNothing);
        await t.tap(find.byTooltip('Retry'));
        await t.pumpAndSettle();
        expect(queue.pending.single.title, 'Night Train');
        expect(find.text('1 queued'), findsOneWidget);
        await t.tap(find.byTooltip('Cancel'));
        await t.pumpAndSettle();
        expect(find.text('1 stopped'), findsOneWidget);
        await t.tap(find.byTooltip('Dismiss'));
        await t.pumpAndSettle();
        expect(find.text('Nothing queued'), findsOneWidget);
        await t.tap(find.byTooltip('Back'));
        await t.pumpAndSettle();
        expect(find.byType(DownloadsPage), findsNothing);
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'iPhone Library views and search controls have full tap targets',
    (t) async {
      narrow(t);
      final text = TextEditingController(text: 'coast');
      addTearDown(text.dispose);
      LibraryView? view;
      await t.pumpWidget(
        fixture(
          Column(
            children: [
              GlassSearchBar(controller: text, hintText: 'Search'),
              ViewBar(
                views: LibraryView.values,
                selected: LibraryView.tracks,
                onSelect: (v) => view = v,
              ),
              Builder(
                builder: (context) => SizedBox(
                  height: MediaRow.heightOf(context),
                  child: const MediaRow(
                    title: 'Northern Static',
                    subtitle: 'Harbour Lights',
                    badge: 'FLAC',
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      final albums = find.byTooltip('Albums');
      final badge = t.renderObject<RenderParagraph>(find.text('FLAC'));
      expect(badge.didExceedMaxLines, isFalse);
      expect(t.getSize(albums).shortestSide, greaterThanOrEqualTo(44));
      expect(
        t.getSize(find.byTooltip('Clear search')).shortestSide,
        greaterThanOrEqualTo(44),
      );
      expect(
        t.getSemantics(find.byTooltip('Tracks')).flagsCollection.isSelected,
        Tristate.isTrue,
      );
      await t.tap(albums);
      expect(view, LibraryView.albums);
      await t.tap(find.byTooltip('Clear search'));
      await t.pumpAndSettle();
      expect(text.text, isEmpty);
      expect(t.takeException(), isNull);
    },
  );
}
