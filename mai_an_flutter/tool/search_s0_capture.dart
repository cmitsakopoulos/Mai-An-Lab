// Opt-in 5.1.1 before captures. All searches and transfers use synthetic data.
// Run from mai_an_flutter with flutter test tool/search_s0_capture.dart.
// Set G9_CAPTURE_DIR and pass --plain-name G9 to reuse the shell for 5.2.
// A test driver kept under tool/ so the normal suite doesn't run it; it
// uses the same test-only hooks the widget tests use.
// ignore_for_file: invalid_use_of_visible_for_testing_member, invalid_use_of_protected_member
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/app_shell.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/downloads/download_queue.dart';
import 'package:mai_an_lab/downloads/download_destinations.dart';
import 'package:mai_an_lab/downloads/household_downloads.dart';
import 'package:mai_an_lab/main.dart' show MaiAnApp;
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/search/local_search.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/search/search_toolbar.dart';
import 'package:mai_an_lab/search/search_history.dart';
import 'package:mai_an_lab/search/search_refine.dart';
import 'package:mai_an_lab/search/search_result_menu.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/settings_page.dart';
import 'package:mai_an_lab/sources/source_client.dart';
import 'package:mai_an_lab/sources/streamrip_search.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_ui.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import '../test/support/fake_soulseek_platform.dart';
import '../test/support/simulated_soulseek_engine.dart';
import 'search_g9.dart';

class _Engine extends SimulatedSoulseekEngine {
  final answers = StreamController<SoulseekResponse>.broadcast();
  final requested = <String>[];
  @override
  Stream<SoulseekResponse> search(String query) => answers.stream;
  @override
  Stream<TransferUpdate> download(String name, SoulseekFile file) {
    requested.add(file.filename);
    return Stream.value(
      const TransferUpdate(TransferState.queuedRemotely, queuePosition: 2),
    );
  }

  @override
  Future<Map<String, Object?>> call(
    String method, [
    Map<String, Object?> args = const {},
  ]) async => {};
}

class _QueueHost extends Fake implements DownloadHost {}

class _Devices extends Fake with ChangeNotifier implements HouseholdDownloads {
  @override
  Map<String, String> defaults = {};
  @override
  List<Never> get jobs => const [];
  @override
  List<DownloadDestination> get devices => [
    for (final (uid, label) in [('', 'This phone'), ('test', 'Studio Mac')])
      DownloadDestination(
        uid: uid,
        name: label,
        kind: uid.isEmpty ? 'phone' : 'mac',
        sources: {'soulseek'},
        reachable: true,
      ),
  ];
  @override
  String name(String uid) => devices.firstWhere((d) => d.uid == uid).name;
}

class _Client extends Fake implements SourceClient {
  _Client(this.source);
  @override
  final String source;
  @override
  bool loggedIn = false;
  @override
  bool isClosed = false;
  @override
  Future<void> login() async {
    loggedIn = true;
  }

  @override
  Future<void> close() async {
    isClosed = true;
  }

  @override
  Future<List<Map<String, Object?>>> search(
    String mediaType,
    String query, {
    int limit = 500,
    int offset = 0,
    ProgressStageCallback? progressCallback,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 800));
    if (mediaType != 'track') return [];
    final titles = [
      'Sine Study',
      'Overtones',
      'Blue Frequency',
      'Signal Return',
      'Harmonics',
      'Quiet Interval',
    ];
    final items = [
      for (final (i, title) in titles.indexed)
        {
          'id': i + 1,
          'title': title,
          'duration': 150 + i * 11,
          'artist': {'name': 'Tone Ensemble'},
          'performer': {'name': 'Tone Ensemble'},
          'album': {
            'id': 21,
            'title': 'Frequency Studies',
            if (i != 2) 'release_date_original': '${2010 + i}-05-12',
          },
        },
    ];
    return [
      if (source == 'deezer')
        {'data': items}
      else
        {
          'tracks': {'items': items},
        },
    ];
  }
}

SoulseekResponse reply(String user, bool free) => SoulseekResponse(
  username: user,
  hasFreeUploadSlot: free,
  uploadSpeed: free ? 900000 : 420000,
  queueLength: free ? 0 : 4,
  files: [
    for (final (i, title, ext, bitrate) in [
      (1, 'Sine Study', 'flac', 900),
      (2, 'Overtones', 'mp3', 320),
      (3, 'Blue Frequency', 'mp3', 192),
      (4, 'Quiet Interval', 'm4a', 256),
    ])
      SoulseekFile(
        filename: 'Tone Ensemble\\Frequency Studies\\0$i - $title.$ext',
        size: (18 + i) * 1000000,
        bitRate: bitrate,
        lengthSeconds: 151 + i * 10,
        bitDepth: ext == 'flac' ? 16 : null,
        sampleRate: 44100,
      ),
  ],
);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final base = Platform.environment['FLUTTER_ROOT']!;
    for (final family in ['Roboto', '.AppleSystemUIFont', 'sans-serif']) {
      final roboto = FontLoader(family);
      for (final weight in ['Regular', 'Medium', 'Bold', 'Black']) {
        final file = File(
          '$base/bin/cache/dart-sdk/bin/resources/devtools/assets/fonts/Roboto/Roboto-$weight.ttf',
        );
        roboto.addFont(
          Future.value(ByteData.sublistView(file.readAsBytesSync())),
        );
      }
      await roboto.load();
    }
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });
  test('dispose and reload the search preference file', () async {
    final tmp = Directory.systemTemp.createTempSync('s0-preferences');
    try {
      final firstPrefs = Prefs(tmp.path);
      final first = SearchTabController(
        repository: () => null,
        prefs: firstPrefs,
      );
      first.setRefine(
        const SearchRefine(
          hideOwned: true,
          sort: SearchSort.title,
          text: 'one search',
        ),
      );
      await firstPrefs.flush();
      first.dispose();
      final secondPrefs = Prefs(tmp.path);
      await secondPrefs.load();
      final second = SearchTabController(
        repository: () => null,
        prefs: secondPrefs,
      );
      expect(second.refine.hideOwned, true);
      expect(second.refine.sort, SearchSort.title);
      expect(second.refine.text, isEmpty);
      second.setRefine(second.refine.copyWith(text: 'temporary'));
      await second.search('new query');
      expect(second.refine.text, isEmpty);
      await secondPrefs.flush();
      second.dispose();
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });
  final g9 = Platform.environment['G9_CAPTURE_DIR'];
  for (final (width, light, preference, opacity) in [
    if (g9 == null)
      for (final w in [412, 340])
        (w, w == 340, 'dark', Tokens.defaultGlassOpacity)
    else
      for (final op in [0.15, 1.0])
        for (final light in [false, true]) (340, light, null, op),
    if (g9 != null) ...[(340, false, 'light', .15), (340, true, 'dark', .15)],
  ]) {
    final mode = light ? 'os-light' : 'os-dark';
    final pin = preference == null ? '' : '-pin-$preference';
    final tag = g9 == null
        ? '$width-$mode'
        : 'G9-$mode$pin-${opacity == 1 ? "solid" : "glass15"}';
    testWidgets('capture synthetic Search screens at $tag', (t) async {
      t.platformDispatcher.platformBrightnessTestValue = light
          ? Brightness.light
          : Brightness.dark;
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(width.toDouble(), 850);
      final tmp = Directory.systemTemp.createTempSync('search-s0-synthetic-');
      final cfg = (await t.runAsync(() async {
        final c = await ConfigController.load(ConfigStore(tmp.path));
        await c.update({
          'appearance': {'glass_opacity': opacity, 'theme_mode': ?preference},
          'qobuz': {
            'email_or_userid': 'fixture',
            'password_or_token': 'fixture',
          },
          'deezer': {'arl': 'fixture'},
          'soulseek': {
            'enabled': true,
            'username': 'fixture',
            'password': 'fixture',
            'listen_port': 50300,
          },
        });
        return c;
      }))!;
      final lib = LibraryController(
        () => LibraryRepository.open(
          '${tmp.path}/library.db',
          writable: true,
          fletSeed: [
            ("INSERT INTO artists (id,name) VALUES (1,'Tone Ensemble')", []),
            (
              "INSERT INTO albums (id,artist_id,title,year) VALUES (1,1,'Frequency Studies','2010')",
              [],
            ),
            (
              "INSERT INTO tracks (album_id,title,track_num,path,added_date,duration) VALUES (1,'Sine Study',1,'/fixture/one.flac',1,150)",
              [],
            ),
          ],
        ),
      );
      await t.runAsync(lib.load);
      final landing = LandingController(lib);
      await t.runAsync(landing.refresh);
      final clients = {
        for (final s in ['qobuz', 'deezer']) s: _Client(s),
      };
      final searcher = StreamripSearcher(
        readConfig: () async => cfg.config.sources,
        clientFactory: (s, _) => clients[s]!,
      );
      final engine = _Engine();
      final session = SoulseekSession(
        platform: FakePlatform(),
        config: () => cfg.config.sources.soulseek,
        engineFor: (_) => engine,
      );
      final ctrl = SearchTabController(
        repository: () => lib.repository,
        config: cfg,
        searcher: searcher,
        soulseek: session,
      );
      final player = ValueNotifier<PlayerController?>(null);
      final haptics = Haptics(const HapticsConfig(enabled: false));
      final queue = DownloadQueue(_QueueHost())..holdWorker = true;
      if (g9 != null) queue.household = _Devices();
      final root = GlobalKey();
      final output =
          g9 ??
          Platform.environment['S0_CAPTURE_DIR'] ??
          '.dart_tool/search-s0';
      final path = Directory('$output/$tag')..createSync(recursive: true);
      await t.pumpWidget(
        RepaintBoundary(
          key: root,
          child: MaiAnApp(
            config: cfg,
            library: lib,
            browse: BrowseController(lib, views: const [LibraryView.tracks]),
            landing: landing,
            player: player,
            settings: SettingsDeps(
              dataDir: tmp.path,
              config: cfg,
              library: lib,
              player: player,
              haptics: haptics,
            ),
            searchHistory: SearchHistoryStore(tmp.path),
            haptics: haptics,
            startTab: g9 == null ? AppTab.search : AppTab.library,
            searchController: ctrl,
            downloads: queue,
          ),
        ),
      );
      Future<void> settle() async {
        await t.pump();
        await t.pump(const Duration(milliseconds: 450));
        await t.pump();
      }

      Future<void> finishLookup() async {
        for (
          var i = 0;
          i < 80 && (ctrl.tracks.isEmpty || ctrl.searchProgressVisible);
          i++
        ) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await t.pump(const Duration(milliseconds: 800));
        }
        await settle();
      }

      Future<ByteData> shot(String name) async {
        final boundary =
            root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        return (await t.runAsync(() async {
          final img = await boundary.toImage();
          final png = await img.toByteData(format: ui.ImageByteFormat.png);
          File(
            '${path.path}/$name.png',
          ).writeAsBytesSync(png!.buffer.asUint8List());
          final rgba = await img.toByteData();
          img.dispose();
          return rgba;
        }))!;
      }

      Future<void> tap(Finder f) async {
        await t.tap(f.first);
        await settle();
      }

      Future<void> back() async {
        unawaited(t.binding.handlePopRoute());
        await settle();
      }

      Future<void> cleanup() async {
        await t.pumpWidget(const SizedBox());
        await t.pump();
        ctrl.dispose();
        session.dispose();
        unawaited(engine.answers.close());
        unawaited(searcher.closeAll());
        await t.pump();
        await t.runAsync(() => lib.repository!.close());
        t.view.reset();
        t.platformDispatcher.clearPlatformBrightnessTestValue();
        tmp.deleteSync(recursive: true);
      }

      await settle();
      if (g9 != null) {
        try {
          await captureG9(
            t,
            ctrl,
            light: preference == null ? light : preference == 'light',
            pinned: preference != null,
            opacity: opacity,
            settle: settle,
            tap: tap,
            shot: shot,
            publish: () {
              engine.answers.add(reply('fixture_a', true));
              engine.answers.add(reply('fixture_b', false));
            },
            enqueue: () => queue.enqueue({
              'source': 'qobuz',
              'id': 'fixture-download',
              'name': 'Fixture download',
            }),
          );
        } finally {
          await cleanup();
        }
        return;
      }
      expect(find.text('Qobuz'), findsOneWidget);
      await shot('qobuz-idle');
      expect(find.text('Deezer'), findsNothing);
      await tap(find.byType(SourcePickerChip));
      await shot('sources');
      expect(find.text('Ready'), findsNWidgets(3));
      await back();
      expect(ctrl.selectedSource, 'qobuz');
      await tap(find.byType(SourcePickerChip));
      await t.tapAt(const Offset(12, 790));
      await settle();
      expect(ctrl.selectedSource, 'qobuz');
      await tap(find.byType(SourcePickerChip));
      await tap(find.text('Deezer'));
      await shot('deezer-idle');
      await tap(find.byType(SourcePickerChip));
      await tap(find.text('Qobuz'));
      for (final source in ['qobuz', 'deezer']) {
        if (source == 'qobuz') {
          unawaited(ctrl.search('Tone Ensemble'));
        } else {
          await tap(find.byType(SourcePickerChip));
          await tap(find.text('Deezer'));
        }
        await settle();
        expect(ctrl.searchProgressVisible, isTrue);
        await shot('$source-searching');
        await finishLookup();
        await settle();
        expect(ctrl.tracks.length, 6);
        expect(ctrl.remoteError, isNull);
        await shot('$source-results');
        if (source == 'qobuz') {
          expect(
            ctrl.tracks.where((r) => r['is_in_library'] == true),
            hasLength(1),
          );
          await tap(find.text('In your library'));
          await shot('local-matches');
          await tap(find.text('In your library'));
          for (final s in [
            SearchSort.title,
            SearchSort.newest,
            SearchSort.oldest,
          ]) {
            await tap(find.byTooltip('Sort'));
            await tap(find.text(s.label));
            expect(ctrl.refine.sort, s);
            expect(find.text(s.label), findsOneWidget);
            if (s == SearchSort.title) {
              expect(ctrl.tracks.first['ui_title'], 'Blue Frequency');
            } else {
              expect(ctrl.tracks.last['year'], 'N/A');
              expect(
                ctrl.tracks.first['year'],
                s == SearchSort.newest ? '2015' : '2010',
              );
            }
          }
          ctrl.setSort(SearchSort.relevance);
          await settle();
        }
        await tap(find.byTooltip('Filter results'));
        if (source == 'qobuz') {
          await tap(find.text('Hide what I already have'));
          expect(ctrl.tracks.length, 5);
          expect(ctrl.tracks.any((r) => r['is_in_library'] == true), false);
          await tap(find.text('Hide what I already have'));
        }
        await t.enterText(find.byType(TextField).last, 'Sine');
        await settle();
        expect(ctrl.tracks.length, 1);
        expect(ctrl.refine.filterCount, 1);
        expect(find.text('1 of 6'), findsWidgets);
        expect(find.text('Show 1 result'), findsOneWidget);
        await shot('$source-filter');
        await t.enterText(find.byType(TextField).last, 'missing fixture');
        await settle();
        expect(ctrl.tracks, isEmpty);
        await back();
        expect(find.text('Clear filters'), findsOneWidget);
        await tap(find.text('Clear filters'));
        expect(ctrl.tracks.length, 6);
      }
      await tap(find.byType(SourcePickerChip));
      await tap(find.text('Qobuz'));
      expect(ctrl.selectedSource, 'qobuz');
      expect(ctrl.searchProgressVisible, false);
      expect(ctrl.tracks.length, 6);
      await tap(find.byKey(const ValueKey('clear')));
      await tap(find.byType(SourcePickerChip));
      await tap(find.text('Soulseek'));
      expect(
        find.text('Search Soulseek: artist, album, file…'),
        findsOneWidget,
      );
      await shot('soulseek-idle');
      unawaited(ctrl.search('sine', mode: SearchViewMode.albums));
      await settle();
      await t.pump(const Duration(seconds: 2));
      await settle();
      expect(session.isConnected, isTrue);
      engine.answers.add(reply('fixture_a', true));
      engine.answers.add(reply('fixture_b', false));
      await settle();
      expect(ctrl.soulseekSearching, true);
      expect(ctrl.tracks.length, 8);
      await shot('soulseek-searching');
      await tap(find.text('Stop'));
      expect(ctrl.searchProgressVisible, false);
      engine.answers.add(reply('fixture_late', true));
      await settle();
      expect(ctrl.tracks.length, 8);
      expect(find.text('Artists'), findsNothing);
      await shot('soulseek-folders');
      await tap(find.text('Frequency Studies'));
      expect(find.text('Sine Study'), findsWidgets);
      await shot('folder-open');
      await tap(find.text('Tracks'));
      await shot('soulseek-tracks');
      await t.longPress(find.text('Sine Study').first);
      await settle();
      expect(find.byType(SearchResultCard), findsOneWidget);
      await shot('long-press');
      await tap(find.text('Their info, their shared files, a message'));
      await shot('peer-sheet');
      await back();
      for (final sort in [
        SearchSort.quality,
        SearchSort.size,
        SearchSort.speed,
        SearchSort.queue,
        SearchSort.peer,
      ]) {
        await tap(find.byTooltip('Sort'));
        await tap(find.text(sort.label));
        expect(ctrl.tracks.length, 8);
        if (sort == SearchSort.quality) {
          expect(
            ctrl.tracks.map((r) => (r['slsk_file'] as SoulseekFile).bitRate),
            [900, 900, 320, 320, 256, 256, 192, 192],
          );
        } else if (sort == SearchSort.size) {
          expect(ctrl.tracks.first['size'], 22000000);
          expect(ctrl.tracks.last['size'], 19000000);
        } else {
          expect(
            ctrl.tracks.take(4).every((r) => r['username'] == 'fixture_a'),
            true,
          );
        }
      }
      await tap(find.byTooltip('Filter results'));
      Future<void> filter(String label) async {
        final option = find.text(label).last;
        await t.ensureVisible(option);
        await settle();
        await tap(option);
      }

      await filter('Lossless only');
      expect(ctrl.tracks.length, 2);
      expect(ctrl.tracks.every((r) => r['lossless'] == true), true);
      await filter('Lossless only');
      await filter('MP3');
      expect(ctrl.tracks.length, 4);
      await filter('MP3');
      await filter('256 kbps');
      expect(ctrl.tracks.length, 6);
      expect(
        ctrl.tracks.any((r) => (r['slsk_file'] as SoulseekFile).bitRate == 192),
        false,
      );
      await filter('Free upload slot only');
      expect(ctrl.refine.filterCount, 2);
      expect(ctrl.tracks.every((r) => r['free_slot'] == true), true);
      await shot('soulseek-filter');
      await back();
      ctrl.setRefine(const SearchRefine(losslessOnly: true));
      await settle();
      await tap(find.text('Folders'));
      final folder = ctrl.albums.first;
      expect(ctrl.soulseekFolderFiles(folder).length, 1);
      await tap(find.text('Frequency Studies'));
      expect(find.text('Sine Study'), findsOneWidget);
      expect(find.text('Overtones'), findsNothing);
      await t.longPress(find.text('Frequency Studies').first);
      await settle();
      await tap(find.text('Download folder'));
      expect(engine.requested.single, endsWith('.flac'));
      await tap(
        find.descendant(
          of: find.byType(SoulseekDockPill),
          matching: find.text('Soulseek'),
        ),
      );
      expect(find.text('Go offline'), findsOneWidget);
      await shot('soulseek-sheet');
      await back();
      unawaited(session.goOffline(OfflineReason.user));
      await settle();
      ctrl.clearFilters();
      ctrl.clearSearch();
      unawaited(ctrl.setSource('qobuz'));
      await settle();
      unawaited(ctrl.search('Tone Ensemble', mode: SearchViewMode.tracks));
      await settle();
      await finishLookup();
      expect(ctrl.tracks, hasLength(6));
      queue.enqueueMany(ctrl.tracks.take(2).toList());
      await settle();
      expect(find.text('2 queued'), findsOneWidget);
      await shot('download-dock');
      await tap(find.text('2 queued'));
      expect(find.text('Downloads'), findsOneWidget);
      await shot('downloads-sheet');
      await back();
      await cleanup();
    });
  }
}
