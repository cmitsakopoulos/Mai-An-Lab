// 5.2.2 Stage D & F: Search results visual goldens at 1.0x, 1.3x text scale,
// and the albums view. (Soulseek since 5.3: no source pill.)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'support/fake_soulseek_platform.dart';
import 'support/look.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/search/local_search.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/search/search_screen.dart';
import 'package:mai_an_lab/ui/tokens.dart';

void main() {
  compareLooks();

  Future<SearchTabController> pumpSearch(
    WidgetTester tester, {
    double textScale = 1.0,
    SearchViewMode mode = SearchViewMode.tracks,
  }) async {
    tester.view.physicalSize = const Size(360 * 2, 640 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    final lib = LibraryController(() async => throw UnimplementedError());
    final landing = LandingController(lib);
    final session = SoulseekSession(
      platform: FakePlatform(),
      config: () => const SoulseekConfig(),
      engineFor: (_) => null,
    );
    addTearDown(session.dispose);
    final ctrl = SearchTabController(repository: () => null, soulseek: session);
    addTearDown(ctrl.dispose);

    ctrl.debugShowResults('sine', {
      'track': [
        {
          'source': 'soulseek',
          'media_type': 'track',
          'id': 't1',
          'ui_title': 'Blue Frequency',
          'quality': {'ext': 'flac', 'lossless': true},
          'about': {
            'title': 'Blue Frequency',
            'artist': 'Sine Ensemble',
            'album': 'Tones',
            'year': '',
          },
          'artist': 'Sine Ensemble',
          'album': 'Tones',
        },
        {
          'source': 'soulseek',
          'media_type': 'track',
          'id': 't2',
          'ui_title': 'Red Shift (Extended Club Mix)',
          'quality': {'ext': 'flac', 'lossless': true},
          'about': {
            'title': 'Red Shift (Extended Club Mix)',
            'artist': 'Sine Ensemble',
            'album': 'Tones',
            'year': '',
          },
          'artist': 'Sine Ensemble',
          'album': 'Tones',
          'is_in_library': true,
        },
        {
          'source': 'soulseek',
          'media_type': 'track',
          'id': 't3',
          'ui_title': 'Green Noise',
          'artist': 'Wave Collective',
          'album': 'Spectrum',
        },
      ],
      'album': [
        {
          'source': 'soulseek',
          'media_type': 'album',
          'id': 'a1',
          'ui_title': 'Tones',
          'quality': {'ext': 'flac', 'lossless': true},
          'about': {
            'artist': 'Sine Ensemble',
            'album': 'Tones',
            'year': '2024',
          },
          'artist': 'Sine Ensemble',
          'year': '2024',
          'num_tracks': 2,
        },
        {
          'source': 'soulseek',
          'media_type': 'album',
          'id': 'a2',
          'ui_title': 'Spectrum',
          'artist': 'Wave Collective',
          'year': '2023',
          'num_tracks': 8,
        },
      ],
      'artist': [],
    });
    if (mode != SearchViewMode.tracks) {
      ctrl.setViewMode(mode);
    }

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: Tokens.theme(),
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(360, 640),
            devicePixelRatio: 2,
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(
            body: SearchScreen(
              landing: landing,
              controller: ctrl,
              onPlayTrack: (_) {},
              onOpenInLibrary: (_, _) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return ctrl;
  }

  testWidgets('tracks view at 1.0x', (tester) async {
    await pumpSearch(tester, textScale: 1.0);
    await expectLater(
      find.byType(SearchScreen),
      matchesGoldenFile('goldens/search_tracks_1x.png'),
    );
  });

  testWidgets('tracks view at 1.3x', (tester) async {
    await pumpSearch(tester, textScale: 1.3);
    await expectLater(
      find.byType(SearchScreen),
      matchesGoldenFile('goldens/search_tracks_1_3x.png'),
    );
  });

  testWidgets('albums view', (tester) async {
    await pumpSearch(tester, mode: SearchViewMode.albums);
    await expectLater(
      find.byType(SearchScreen),
      matchesGoldenFile('goldens/search_albums.png'),
    );
  });
}
