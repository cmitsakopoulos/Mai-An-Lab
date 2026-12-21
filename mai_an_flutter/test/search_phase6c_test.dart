// Phase 6c: Soulseek setup banner, Quality selector sheet, download history,
// one-submission search and Library Redownload. (Qobuz/Deezer search,
// previews and the Jarvis search_online hook were removed in 5.3.)
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/app_shell.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/downloads/companion_download.dart'
    show DownloadProgress;
import 'package:mai_an_lab/downloads/download_history.dart';
import 'package:mai_an_lab/downloads/download_queue.dart';
import 'package:mai_an_lab/downloads/quality_selector.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/search/local_search.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/search/search_cards.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';

import 'support/fake_soulseek_platform.dart';
import 'support/simulated_soulseek_engine.dart';

const _setup = [
  "INSERT INTO artists (id, name) VALUES (1, 'Burial'), (2, 'Boards of Canada')",
  "INSERT INTO albums (id, artist_id, title, year) VALUES "
      "(1, 1, 'Untrue', '2007'), (2, 2, 'Geogaddi', '2002')",
  "INSERT INTO tracks (album_id, title, track_num, path, added_date, duration) VALUES "
      "(1, 'Archangel', 1, '/music/1.flac', 1, 200), "
      "(1, 'Near Dark', 2, '/music/2.flac', 2, 200), "
      "(2, 'Music Is Math', 1, '/music/3.flac', 3, 200)",
];

class _FakeDownloadHost implements DownloadHost {
  final snacks = <String>[];
  final downloaded = <DownloadJob>[];

  @override
  void snack(String text) => snacks.add(text);
  @override
  Future<String> downloadDir() async => Directory.systemTemp.path;
  @override
  Future<List<String>> download(
    DownloadJob job,
    String dir, {
    required DownloadProgress progress,
    required bool Function() isCancelled,
  }) async {
    downloaded.add(job);
    return const [];
  }

  @override
  Future<void> Function(String path, Map<String, Object?> dsp)?
  get persistFeatures => null;
  @override
  void downloadSucceeded() {}
  @override
  void quietScan() {}
  @override
  void transferFinished(String transferId, {required bool ok}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Hi-Res is 24-bit FLAC for every source since 5.3', () {
    expect(
      hiresSubtitle([
        {'source': 'soulseek'},
      ]),
      '24-bit FLAC',
    );
  });

  group('DownloadHistoryStore', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('mai_an_dlhist'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('deduplicates by url, caps at 100, writes 4-space JSON', () async {
      final store = DownloadHistoryStore(
        dir.path,
        clock: () => DateTime(2026, 11, 24, 15, 30),
      );
      for (var i = 1; i <= 105; i++) {
        await store.add({
          'name': 'Track $i',
          'artist': 'Artist',
          'source': 'companion',
          'url': 'http://mac.local/api/v1/tracks/stream?path=$i.flac',
        });
      }
      var list = await store.load();
      expect(list.length, 100);
      expect(list.first['name'], 'Track 105');
      expect(list.first['date'], '2026-11-24 15:30');

      // Re-adding existing URL moves it to front without duplicating.
      await store.add({
        'name': 'Track 50',
        'artist': 'Artist',
        'source': 'companion',
        'url': 'http://mac.local/api/v1/tracks/stream?path=50.flac',
      });
      list = await store.load();
      expect(list.length, 100);
      expect(
        list.first['url'],
        'http://mac.local/api/v1/tracks/stream?path=50.flac',
      );
      expect(
        list
            .where(
              (e) =>
                  e['url'] ==
                  'http://mac.local/api/v1/tracks/stream?path=50.flac',
            )
            .length,
        1,
      );
      expect(store.file.readAsStringSync(), contains('    {'));
    });
  });

  group('QualitySelector sheet', () {
    testWidgets('shows the tiers and enqueues the picked tier', (
      tester,
    ) async {
      final host = _FakeDownloadHost();
      final queue = DownloadQueue(host)..holdWorker = true;
      final snacks = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () {
                  showQualitySelector(
                    ctx,
                    record: {
                      'id': '123',
                      'source': 'soulseek',
                      'media_type': 'track',
                      'ui_title': 'Archangel',
                    },
                    queue: queue,
                    onSnack: (m, {icon}) => snacks.add(m),
                  );
                },
                child: const Text('Pick'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Pick'));
      await tester.pumpAndSettle();

      expect(find.text('Select Quality'), findsOneWidget);
      expect(find.text('Archangel'), findsOneWidget);
      expect(find.text('Hi-Res'), findsOneWidget);

      await tester.tap(find.text('Hi-Res'));
      await tester.pumpAndSettle();

      expect(queue.pending.length, 1);
      expect(queue.pending.first.metadata['quality'], isNull);
      expect(queue.pending.first.qualityLabel, 'HIRES');
      expect(snacks, ['Added “Archangel” to downloads (HIRES).']);
    });

    testWidgets('skips sheet when defaultQuality is configured in Settings', (
      tester,
    ) async {
      final host = _FakeDownloadHost();
      final queue = DownloadQueue(host)..holdWorker = true;
      final snacks = <String>[];
      var doneCalled = false;

      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () {
                  showQualitySelectorBatch(
                    ctx,
                    records: [
                      {'id': '1', 'source': 'soulseek', 'ui_title': 'A'},
                      {'id': '2', 'source': 'soulseek', 'ui_title': 'B'},
                    ],
                    queue: queue,
                    defaultQuality: 'cd',
                    onSnack: (m, {icon}) => snacks.add(m),
                    onDone: () => doneCalled = true,
                  );
                },
                child: const Text('Batch'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Batch'));
      await tester.pumpAndSettle();

      expect(find.text('Select Quality'), findsNothing);
      expect(queue.pending.length, 2);
      expect(queue.pending.first.metadata['quality'], 2);
      expect(doneCalled, isTrue);
      expect(snacks, ['Added 2 items to downloads (CD).']);
    });
  });

  group('SearchScreen Phase 6c UI & Redownload', () {
    late Directory dir;
    late String dbPath;

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('mai_an_search6c');
      dbPath = '${dir.path}/library.db';
      final repo = await LibraryRepository.open(
        dbPath,
        writable: true,
        fletSeed: [for (final s in _setup) (s, const [])],
      );
      await repo.close();
    });

    tearDown(() => dir.deleteSync(recursive: true));

    test(
      'one submission returns the library and the connected iPhone peer',
      () async {
        final repo = await LibraryRepository.open(dbPath, writable: true);
        addTearDown(repo.close);
        final cfg = await ConfigController.load(ConfigStore(dir.path));
        final session = SoulseekSession(
          platform: FakePlatform(),
          config: () => cfg.config.sources.soulseek,
          engineFor: (_) => null,
          initialIPhoneMode: IPhoneSoulseekMode.companion,
          iphoneCompanion: IPhoneCompanionRoute(
            open: () async {},
            close: () async {},
          ),
        );
        addTearDown(session.dispose);
        await session.startCompanion(
          SimulatedSoulseekEngine(speed: .01),
          publicNetwork: true,
        );
        final ctrl = SearchTabController(
          repository: () => repo,
          config: cfg,
          soulseek: session,
        );
        addTearDown(ctrl.dispose);
        await ctrl.editQuery('Bur');
        expect(ctrl.localMatches.tracks, isNotEmpty);
        await ctrl.search('Burial');
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect(ctrl.localMatches.tracks, isNotEmpty);
        expect(ctrl.iphoneMatches, isNotEmpty);
        expect(ctrl.iphoneMatches.first['source'], 'soulseek');
      },
    );

    testWidgets('the setup banner asks for a Soulseek account', (tester) async {
      var opened = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(),
          home: Scaffold(
            body: MissingCredentialsBanner(onConnect: () => opened++),
          ),
        ),
      );
      expect(find.text('Soulseek Setup'), findsOneWidget);
      expect(find.textContaining('Qobuz'), findsNothing);
      await tester.tap(find.text('Connect'));
      expect(opened, 1);
    });

    testWidgets(
      'Library long-press -> Redownload switches to Search tab on Tracks & runs search',
      (tester) async {
        tester.view.physicalSize = const Size(420 * 2, 900 * 2);
        tester.view.devicePixelRatio = 2;
        addTearDown(tester.view.reset);

        final lib = LibraryController(
          () => LibraryRepository.open(dbPath, writable: true),
        );
        await tester.runAsync(lib.load);
        final browse = BrowseController(lib, views: const [LibraryView.tracks]);
        final landing = LandingController(lib);
        final player = ValueNotifier<PlayerController?>(null);
        final searchCtrl = SearchTabController(
          repository: () => lib.repository,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: Tokens.theme(),
            home: AppShell(
              library: lib,
              browse: browse,
              landing: landing,
              player: player,
              haptics: Haptics(const HapticsConfig(enabled: false)),
              startTab: AppTab.library,
              searchController: searchCtrl,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.longPress(find.text('Archangel'));
        await tester.pumpAndSettle();
        // Folded under On this phone until opened.
        expect(find.text('Redownload (Different Quality)'), findsNothing);
        await tester.tap(find.text('On this phone'));
        await tester.pumpAndSettle();
        expect(find.text('Redownload (Different Quality)'), findsOneWidget);

        await tester.tap(find.text('Redownload (Different Quality)'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pumpAndSettle();

        final shell = tester.state<AppShellState>(find.byType(AppShell));
        expect(shell.tab, AppTab.search);
        expect(searchCtrl.activeQuery, 'Archangel Burial');
        expect(searchCtrl.viewMode, SearchViewMode.tracks);

        searchCtrl.dispose();
        landing.dispose();
        browse.dispose();
        lib.dispose();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
      },
    );
  });
}
