// The web demo: the app's real screens over a made-up library held in
// memory. Nothing leaves the page: no network, no accounts; music the
// visitor adds is read into memory and played from there.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:maian_web_shims/io.dart' show MemDisk;
import 'package:maian_web_shims/picker.dart';
import 'package:maian_web_shims/sqlite3.dart' show initWebSqlite;

import 'app_shell.dart';
import 'core/app_config.dart';
import 'core/config_file.dart';
import 'core/notify.dart';
import 'search/search_controller.dart';
import 'search/search_history.dart';
import 'settings/config_controller.dart';
import 'sources/streamrip_search.dart';
import 'demo/demo_source.dart';
import 'core/haptics.dart';
import 'data/library_repository.dart';
import 'library/browse_controller.dart';
import 'library/library_controller.dart';
import 'player/autoplay.dart';
import 'player/player_controller.dart';
import 'player/queue_store.dart';
import 'search/landing_controller.dart';
import 'ui/frost.dart' show GlassScope;
import 'ui/tokens.dart';
import 'demo/demo_art.dart';
import 'demo/demo_library.dart';
import 'demo/web_backend.dart';
import 'demo/web_pcm.dart';

const _data = '/demo/data';
const _db = '$_data/library.db';
const _music = '/demo/music';

void main() =>
    runZonedGuarded(_main, (e, st) => debugPrint('DEMO ERROR: $e\n$st'));

Future<void> _main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initWebSqlite(Uri.parse('sqlite3.wasm'));
  MemDisk.mkdirs(_data);
  MemDisk.mkdirs(_music);
  final seed = await LibraryRepository.open(
    _db,
    writable: true,
    fletSeed: demoSeed(),
  );
  // The made-up tracks get empty stand-in files, dated as the library has
  // them, so the app's own scan keeps them; the player runs them on a clock.
  for (final e in (await seed.pathMtimeMap()).entries) {
    MemDisk.put(e.key, const []);
    if (demoFeatures(e.key) case final f?) await seed.persistFeatures(e.key, f);
    if (e.value case final s?) {
      MemDisk.mtimes[MemDisk.norm(e.key)] =
          DateTime.fromMicrosecondsSinceEpoch((s * 1e6).round());
    }
  }
  // A few playlists, as a library that has been lived in would have.
  final all = (await seed.pathMtimeMap()).keys.toList()..sort();
  for (final (i, name) in const ['Late Night', 'Sunday Morning', 'Road Trip'].indexed) {
    final id = await seed.createPlaylist(name);
    await seed.addTracksToPlaylist(id, [
      for (var k = 0; k < all.length; k++)
        if (((k + i * 37) * 7) % 9 == 0) all[(k + i * 37) % all.length],
    ]);
  }
  await seed.close();
  // A drawn cover in each made-up album's folder, where the app looks.
  final albums = {
    for (final k in MemDisk.files.keys)
      if (k.startsWith('$_music/')) MemDisk.parentOf(k),
  };
  for (final dir in albums) {
    final parts = dir.split('/');
    MemDisk.put(
      '$dir/cover.png',
      await drawnCover(parts.last, parts[parts.length - 2]),
    );
  }

  final library = LibraryController(
    () => LibraryRepository.open(_db, writable: true),
    libraryFolder: () async => _music,
    pcmDecoder: () async => WebPcmDecoder(),
  )..autoAnalyseEnabled = () => true;
  await library.load();
  // The stations' coordinates, built by the app from the features above.
  await library.rebuildSimilarityGraph();
  final browse = BrowseController(
    library,
    views: LibraryView.fromConfig(const LibraryTabs().visible),
  );
  final landing = LandingController(library);

  final player = PlayerController(
    backend: WebPlaybackBackend(),
    store: QueueStore(_data),
    prefs: Prefs(_data),
    libraryTracks: () async => library.allTracks,
  );
  player.autoplay = AutoPlay(player: player, library: library);
  await player.init();

  // Qobuz and Deezer "signed in", answered by the made-up sources.
  final template = await rootBundle.loadString('assets/config_template.toml');
  final settings = await ConfigController.load(
    ConfigStore(
      _data,
      template: () async => template
          .replaceFirst('email_or_userid = ""', 'email_or_userid = "demo"')
          .replaceFirst('password_or_token = ""', 'password_or_token = "demo"')
          .replaceFirst('arl = ""', 'arl = "demo"')
          // The look the demo shows: Cyan, Harmonised colours (the retired
          // "unified"), and clearer glass than the default.
          .replaceFirst('accent_color = "#FFD60A"', 'accent_color = "#64D2FF"\nglass_opacity = 0.2')
          .replaceFirst('pill_style = "category"', 'pill_style = "harmonised"'),
    ),
  );
  final playerRef = ValueNotifier<PlayerController?>(player);
  final haptics = Haptics(const HapticsConfig(enabled: false));
  final search = SearchTabController(
    repository: () => library.repository,
    searcher: StreamripSearcher(
      readConfig: () async => settings.config.sources,
      clientFactory: (source, _) => DemoSourceClient(source),
    ),
    config: settings,
    prefs: player.prefs,
    searchHistory: SearchHistoryStore(_data),
    player: playerRef,
    haptics: haptics,
    dataDir: _data,
    onSnack: (m) => notifyText('Search', m),
    previewDownloader: ({required url, required downloadDir, required config, required progressCallback, required isCancelled}) async {
      final path = '$downloadDir/preview.wav';
      MemDisk.put(path, previewWav(url));
      progressCallback('done', 100, 'Preview ready');
      return [path];
    },
  );

  runApp(
    MaterialApp(
      title: 'Mai An',
      debugShowCheckedModeBanner: false,
      theme: Tokens.theme(
        accentColor: settings.config.accent ?? Tokens.accent,
        categoryStyle: settings.config.libraryTabs.categoryStyle,
      ),
      builder: (context, child) => GlassScope(
        opacity: settings.config.glassOpacity,
        child: child ?? const SizedBox.shrink(),
      ),
      home: _DemoFrame(
        library: library,
        child: AppShell(
          library: library,
          browse: browse,
          landing: landing,
          player: playerRef,
          haptics: haptics,
          searchController: search,
          startTab: AppTab.library,
        ),
      ),
    ),
  );
}

/// The demo's one addition to the app: a slim bar saying what this is, and
/// a way to bring your own music in.
class _DemoFrame extends StatefulWidget {
  const _DemoFrame({required this.library, required this.child});
  final LibraryController library;
  final Widget child;

  @override
  State<_DemoFrame> createState() => _DemoFrameState();
}

class _DemoFrameState extends State<_DemoFrame> {
  bool _busy = false;

  Future<void> _add() async {
    final files = await pickAudioFiles();
    if (files.isEmpty) return;
    setState(() => _busy = true);
    // One folder per file, so each keeps its own embedded cover.
    for (final (name, bytes) in files) {
      final dot = name.lastIndexOf('.');
      final dir = '$_music/Your music/${dot > 0 ? name.substring(0, dot) : name}';
      MemDisk.put('$dir/$name', bytes);
      if (embeddedArt(bytes) case final art?) {
        final png = art.length > 4 && art[0] == 0x89 && art[1] == 0x50;
        MemDisk.put('$dir/cover.${png ? 'png' : 'jpg'}', art);
      }
    }
    await widget.library.scan();
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ColoredBox(
      color: theme.colorScheme.surface,
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 8, 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Demo · runs in your browser',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _busy ? null : _add,
                    icon: _busy
                        ? const SizedBox.square(
                            dimension: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.library_music_outlined, size: 16),
                    label: const Text('Add your music'),
                  ),
                ],
              ),
            ),
            Expanded(child: widget.child),
          ],
        ),
      ),
    );
  }
}
