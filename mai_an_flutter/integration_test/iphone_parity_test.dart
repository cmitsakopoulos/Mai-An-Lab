// Simulator fixture. Real app shell, Library and Search, with an isolated
// database and deterministic peer and queue data. No public account required.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mai_an_lab/app_shell.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/downloads/download_dock.dart';
import 'package:mai_an_lab/downloads/download_queue.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/track_query.dart';
import 'package:mai_an_lab/main.dart' show MaiAnApp;
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/search/search_history.dart';
import 'package:mai_an_lab/search/search_refine.dart';
import 'package:mai_an_lab/search/search_toolbar.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/settings_page.dart';
import 'package:mai_an_lab/soulseek/iphone_soulseek_account.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_chat_ui.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/sources/streamrip_search.dart';

import '../test/support/iphone_peer_engine.dart';
import '../test/support/fake_soulseek_platform.dart';

class _OfflineHost extends Fake implements DownloadHost {}

class _Account extends IPhoneSoulseekAccount {
  @override
  Future<({String username, String password})?> read() async =>
      (username: 'fixture', password: 'fixture');
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  testWidgets('iPhone Search, queue recovery, Library and back', (t) async {
    final tmp = Directory.systemTemp.createTempSync('parity-');
    final cfg = await ConfigController.load(ConfigStore(tmp.path));
    await cfg.update({
      'soulseek': {'enabled': true, 'listen_port': 50300},
      'landing': {'new_releases': false},
    });
    const songs = [
      'Northern Static',
      'Late Ferry Home',
      'Paper Moons',
      'Small Hours',
      'Blue Corridor',
      'Orchard Hum',
      'Kite Season',
      'Signal Fires',
      'Second Window',
      'Low Tide Radio',
    ];
    final lib = LibraryController(
      () => LibraryRepository.open(
        '${tmp.path}/library.db',
        writable: true,
        fletSeed: [
          ("INSERT INTO artists (id, name) VALUES (1,'Harbour Lights')", []),
          (
            "INSERT INTO albums (id, artist_id, title, genre) VALUES (1,1,'Coastline','Ambient')",
            [],
          ),
          for (final (i, title) in songs.indexed)
            (
              "INSERT INTO tracks (album_id,title,track_num,path,added_date,duration) VALUES (1,?, ?, ?, ?, ?)",
              [title, i + 1, '/fixture/$i.flac', 100 + i, 177 + i * 9],
            ),
        ],
      ),
    );
    await lib.load();
    final engine = IPhonePeerEngine()
      ..responses = [
        for (final free in [true, false])
          SoulseekResponse(
            username: free ? 'fixture_performer' : 'fixture_archivist',
            hasFreeUploadSlot: free,
            uploadSpeed: free ? 990000 : 430000,
            queueLength: free ? 0 : 3,
            files: [
              for (final (i, title) in songs.indexed)
                SoulseekFile(
                  filename: 'Harbour Lights\\Coastline\\0$i - $title.flac',
                  size: (i + 11) * 1000000,
                  bitRate: 900,
                  bitDepth: 16,
                  sampleRate: 44100,
                  lengthSeconds: 177 + i * 9,
                ),
            ],
          ),
      ];
    final session = SoulseekSession(
      platform: FakePlatform(),
      config: () => cfg.config.sources.soulseek,
      engineFor: (_) => throw StateError('unexpected platform'),
      initialIPhoneMode: IPhoneSoulseekMode.direct,
      iphoneAccount: _Account(),
      iphoneDirectEngine: () => engine,
    );
    final ctrl = SearchTabController(
      repository: () => lib.repository,
      config: cfg,
      searcher: StreamripSearcher(
        readConfig: () async => cfg.config.sources,
        clientFactory: (_, _) => throw StateError('no network in fixture'),
      ),
      soulseek: session,
    );
    final queue = DownloadQueue(_OfflineHost())..holdWorker = true;
    final player = ValueNotifier<PlayerController?>(null);
    final haptics = Haptics(const HapticsConfig(enabled: false));
    await t.pumpWidget(
      MaiAnApp(
        config: cfg,
        library: lib,
        startTab: AppTab.search,
        browse: BrowseController(lib, views: LibraryView.values),
        landing: LandingController(lib),
        player: player,
        haptics: haptics,
        settings: SettingsDeps(
          dataDir: tmp.path,
          config: cfg,
          library: lib,
          player: player,
          haptics: haptics,
        ),
        searchController: ctrl,
        downloads: queue,
        searchHistory: SearchHistoryStore(tmp.path),
      ),
    );
    Future<void> frames([int ms = 600]) async {
      await Future<void>.delayed(Duration(milliseconds: ms));
      await t.pump();
      expect(t.takeException(), isNull);
    }

    Future<void> tap(Finder f) async {
      expect(f.hitTestable(), findsOneWidget);
      await t.tap(f.hitTestable());
      await frames();
    }

    Future<void> capture(String name) async {
      const dir = String.fromEnvironment('PARITY_CAPTURES');
      if (dir.isEmpty) return;
      final done = File('$dir/$name.done');
      if (done.existsSync()) done.deleteSync();
      debugPrint('PARITY_CAPTURE $name');
      for (var i = 0; i < 150 && !done.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(done.existsSync(), isTrue, reason: name);
    }

    final menu = find.byKey(const ValueKey('anchored-menu-glass'));
    Finder item(String name) =>
        find.descendant(of: menu, matching: find.text(name));
    await frames(1200);
    await ctrl.setSource('qobuz');
    await frames();
    await tap(find.byType(SourcePickerChip));
    await capture('01-sources');
    await tap(item('Soulseek'));
    expect(ctrl.isSoulseek, isTrue);
    expect(engine.connects, 0);
    await session.goOnline(explicitStart: true);
    await frames();
    final field = find.byType(TextField).first;
    t.testTextInput.register();
    await t.enterText(field, 'coastline');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await frames(1250);
    t.testTextInput.unregister();
    expect(engine.queries, contains('coastline'));
    expect(ctrl.tracks, isNotEmpty);
    await capture('02-results');
    await tap(find.byTooltip('Sort'));
    await capture('03-sort');
    await tap(item('Size'));
    expect(ctrl.refine.sort, SearchSort.size);
    await tap(find.byTooltip('Filter results'));
    await tap(find.text('Lossless only'));
    expect(ctrl.refine.losslessOnly, isTrue);
    await capture('04-filter');
    await tap(find.textContaining('Show ').last);
    await tap(find.text('Folders'));
    expect(ctrl.albums, isNotEmpty);
    await capture('05-folders');
    await cfg.update({
      'appearance': {'theme_mode': 'dark'},
    });
    await frames();
    await tap(find.text('Tracks'));
    await capture('06-results-dark');
    // Keep the worker held. Move simulated jobs through the real history,
    // then use the sheet's Retry and Cancel buttons and inspect the queue.
    DownloadJob job(String title) => queue.enqueue({
      'source': 'companion',
      'id': title,
      'ui_title': title,
      'ui_subtitle': 'Harbour Lights',
      'url': 'fixture',
      'quality_label': 'FLAC',
    });
    final done = job(songs.first);
    queue.remove(done.id);
    queue.set(done, state: JobState.done);
    final failed = job(songs[1]);
    queue.remove(failed.id);
    queue.set(
      failed,
      state: JobState.failed,
      status: 'Failed',
      detail: 'The computer went offline. Reconnect and retry.',
    );
    await frames();
    expect(queue.isIdle, isTrue);
    await tap(find.byIcon(Icons.download_rounded).first);
    expect(find.byType(DownloadSheet), findsOneWidget);
    expect(find.text('1 failed · 1 finished'), findsOneWidget);
    await capture('07-retry');
    await tap(find.byTooltip('Retry'));
    expect(queue.pending.single.title, songs[1]);
    await capture('08-queued');
    await tap(find.byTooltip('Cancel'));
    expect(queue.pending, isEmpty);
    await tap(find.byTooltip('Close downloads'));
    await tap(find.text('Library').last);
    await tap(find.byTooltip('Sort'));
    await capture('09-library-sort');
    await tap(item('Track (A–Z)'));
    expect(lib.sort, LibrarySort.track);
    await tap(find.byTooltip('Albums'));
    await tap(find.text('Coastline').first);
    await capture('10-album');
    await tap(find.text('Search').last);
    expect(ctrl.activeQuery, 'coastline');
    expect(ctrl.refine.losslessOnly, isTrue);
    final nav = Navigator.of(t.element(find.byType(SourcePickerChip)));
    unawaited(
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => SoulseekThreadPage(
            session: session,
            username: 'fixture_performer',
          ),
        ),
      ),
    );
    await frames();
    t.testTextInput.register();
    await t.enterText(find.byType(TextField).last, 'A draft to keep');
    t.testTextInput.unregister();
    await frames();
    await capture('11-conversation');
    await tap(find.byTooltip('Browse files'));
    await tap(find.text('Album'));
    expect(find.text('01 - One.flac').hitTestable(), findsOneWidget);
    await capture('12-shared-files');
    await tap(find.byTooltip('Back'));
    expect(find.text('A draft to keep'), findsOneWidget);
    await tap(find.byTooltip('Back'));
    queue.soulseek = session;
    final selected = ctrl.iphoneMatches.firstWhere(
      (t) => t['username'] == 'fixture_performer' && t['name'] == 'Paper Moons',
    );
    await ctrl.downloadSoulseek([selected], tier: 'cd');
    await frames();
    await tap(find.byIcon(Icons.download_rounded).first);
    await capture('13-try-another');
    await tap(find.text('Try someone else'));
    expect(session.directQueue!.active!.username, 'fixture_archivist');
    await capture('14-switched');
    await tap(find.text('Return to original'));
    expect(session.directQueue!.items.first.username, 'fixture_performer');
    expect(session.directQueue!.paused, isTrue);
    await capture('15-restored');
    await tap(find.byTooltip('Close downloads'));
    queue.soulseek = null;
    await t.pumpWidget(const SizedBox.shrink());
    ctrl.dispose();
    session.dispose();
    await lib.repository?.close();
    tmp.deleteSync(recursive: true);
  });
}
