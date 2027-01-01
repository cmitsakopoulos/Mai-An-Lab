import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mai_an_core/soulseek/notifier.dart' show soulseekLog;
import 'package:mai_an_core/friends.dart' show PresetKind, sendablePresets;
import 'package:mai_an_core/song_match.dart'
    show AlbumCovers, ArtWeb, DeezerSource, MusicBrainzSource, PictureSource;
import 'package:maian_native/maian_native.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import 'app_shell.dart';
import 'downloads/household_downloads.dart';
import 'assistant/assistant_controller.dart';
import 'assistant/chat_memory.dart';
import 'assistant/metadata_tools.dart';
import 'assistant/voice_service.dart';
import 'core/app_config.dart';
import 'core/app_version.dart';
import 'core/app_visibility.dart';
import 'core/cache_pruner.dart';
import 'core/config_file.dart';
import 'core/provider_config_vault.dart';
import 'core/finite_job.dart';
import 'core/haptics.dart';
import 'core/notification_health.dart';
import 'core/notification_router.dart';
import 'core/battery_check.dart';
import 'core/notify.dart';
import 'core/progress_notify.dart';
import 'data/library_repository.dart';
import 'data/play_ledger.dart';
import 'downloads/app_download_host.dart';
import 'downloads/completion_pipeline.dart';
import 'downloads/download_history.dart';
import 'downloads/download_queue.dart';
import 'library/browse_controller.dart';
import 'library/playlist_undo.dart';
import 'library/library_controller.dart';
import 'library/edit_sheet.dart';
import 'library/library_pictures.dart';
import 'library/play_songs.dart' show playableNow;
import 'library/playlist_cover.dart' show coverFileFor;
import 'library/song_cover.dart' show SongCovers;
import 'metadata/metadata_service.dart';
import 'metadata/song_facts.dart';
import 'library/track_query.dart' show LibrarySort;
import 'metadata/workbench_controller.dart';
import 'onboarding/onboarding.dart';
import 'onboarding/first_run.dart';
import 'settings/accent_picker.dart' show accentHex;
import 'onboarding/first_run_permissions.dart';
import 'player/audio_handler.dart';
import 'player/autoplay.dart';
import 'player/punch.dart';
import 'player/playback_backend.dart' show Processing;
import 'convert/transcoder.dart' show Transcoder;
import 'stream/song_audio_source.dart';
import 'package:mai_an_core/catalogue.dart'
    show
        FormatProfile,
        StreamFailed,
        StreamWatch,
        effectiveDownloadFormat,
        StreamCache;
import 'library/grey_actions.dart' show allowGreyStream, playCopy, songOfRow;
import 'player/lyrics_source.dart';
import 'stream/opus_copies.dart';
import 'stream/stream_converter.dart';
import 'stream/stream_path.dart';
import 'stream/streamer.dart';
import 'player/computer_remote.dart';
import 'player/computer_audio_handler.dart';
import 'player/player_controller.dart';
import 'player/queue_store.dart';
import 'scan/library_folder.dart';
import 'soulseek/soulseek_models.dart' show TransferState;
import 'soulseek/soulseek_legal.dart';
import 'sync/keep_here.dart' show KeepHere;
import 'sync/mac_copy_hold.dart';
import 'soulseek/iphone_direct_wire.dart';
import 'soulseek/iphone_soulseek_account.dart';
import 'soulseek/iphone_file_destination.dart';
import 'soulseek/iphone_soulseek_preference.dart';
import 'soulseek/companion_lab_engine.dart';
import 'sync/p2p_legal.dart';
import 'soulseek/soulseek_native_engine.dart';
import 'soulseek/soulseek_platform.dart';
import 'soulseek/soulseek_engine.dart';
import 'soulseek/soulseek_session.dart';
import 'soulseek/soulseek_through_mac.dart';
import 'soulseek/soulseek_shares.dart';
import 'soulseek/iphone_sharing.dart';
import 'settings/folder_browser.dart' show showFolderBrowser;
import 'soulseek/soulseek_store.dart';
import 'search/landing_controller.dart';
import 'search/new_releases.dart';
import 'search/result_cover.dart';
import 'search/search_controller.dart';
import 'search/search_history.dart';
import 'settings/config_controller.dart';
import 'settings/maintenance_jobs.dart';
import 'settings/settings_page.dart';
import 'sync/app_sync_host.dart';
import 'sync/app_update.dart';
import 'sync/iphone_update.dart';
import 'sync/update_check.dart';
import 'sync/art_rpc.dart';
import 'sync/assistant_rpc.dart';
import 'sync/p2p_link.dart';
import 'sync/friends_phone.dart';
import 'sync/party_phone.dart';
import 'sync/household_login_bridge.dart';
import 'sync/shared_settings_bridge.dart';
import 'sync/remote_link.dart';
import 'sync/problem_reports.dart';
import 'sync/state_bundles.dart';
import 'sync/companion_library.dart';
import 'sync/companion_client.dart' show CompanionClient, defaultCompanionPort;
import 'sync/library_sync.dart';
import 'sync/dsp_offload.dart';
import 'sync/maintenance_rpc.dart';
import 'sync/file_range_rpc.dart';
import 'sync/dsp_rpc.dart';
import 'sync/catalogue_rpc.dart';
import 'sync/now_share.dart';
import 'sync/queue_share.dart';
import 'sync/reachability.dart';
import 'network/wake_channel.dart';
import 'network/wake_session.dart';
import 'network/phone_journal.dart';
import 'sync/routes_rpc.dart';
import 'sync/rpc.dart';
import 'sync/search_rpc.dart';
import 'sync/server_setup_sheet.dart';
import 'sync/settings_rpc.dart';
import 'sync/stations_rpc.dart';
import 'sync/sync_manager.dart';
import 'sync/drive_here.dart';
import 'sync/keep_rpc.dart';
import 'sync/upkeep_rpc.dart';
import 'sync/usb_cable.dart';
import 'ui/frost.dart';
import 'ui/keyboard_guard.dart';
import 'ui/tokens.dart';

/// Override with: --dart-define=LIBRARY_DB=/path/library.db
/// (Mac dev: the Flet app's live DB is StreamripApp/.flet/storage/data/library.db)
/// Only the database moves: the port's own files (queue, prefs) stay in its
/// data dir, so a desktop run never writes into the Flet app's.
const _dbOverride = String.fromEnvironment('LIBRARY_DB');

/// The app's data folder, `<application support dir>/data`: library.db,
/// queue_state.json, flet_prefs.json etc. sit directly in it. On Android that
/// is `/data/user/0/<pkg>/files/data` (tool/push_db.sh copies a database in).
Future<String> resolveDataDir() async {
  final support = await getApplicationSupportDirectory();
  final dir = Directory('${support.path}${Platform.pathSeparator}data');
  await dir.create(recursive: true);
  return dir.path;
}

/// The root navigator: the Companion manager's PIN and transfer dialogs.
final _navigator = GlobalKey<NavigatorState>();

/// The old `show_snackbar` for one area: an OS notification titled [title];
/// a colour meant a problem.
void Function(String text, {IconData? icon, Color? color}) _snackAs(
  String title,
) =>
    (text, {icon, color}) => notifyText(title, text, problem: color != null);

Future<void> main() => startApp();

Future<void> startApp({({String host, int port})? simulatorFixture}) async {
  WidgetsFlutterBinding.ensureInitialized();
  soulseekLog = (message) => debugPrint(message);
  SoulseekLegal.register();
  P2pLegal.register();
  final dataDir = await resolveDataDir();
  // The app's log and caught errors, for the Companion page's Diagnostics.
  final reporter = ProblemReporter(
    file: File('$dataDir${Platform.pathSeparator}problem_reports.json'),
  )..install();
  final dbPath = _dbOverride.isNotEmpty
      ? _dbOverride
      : '$dataDir${Platform.pathSeparator}library.db';
  // The port's own database is migrated and written (the ledger drain); an
  // override (e.g. the Flet app's live database on the Mac) is only read.
  final writable = _dbOverride.isEmpty;
  final iphoneDocuments = Platform.isIOS
      ? await getApplicationDocumentsDirectory()
      : null;
  // main.py `_heavy_init`: a state bundle left in Downloads replaces the
  // state before the library opens. Here before config.toml is read too,
  // so the restored settings apply from the first frame.
  // On iPhone the bundle goes in Files → On My iPhone → Mai An.
  final imported =
      writable &&
      (Platform.isAndroid || Platform.isIOS) &&
      await StateBundles.bootImport(
        dataDir: dataDir,
        dbPath: dbPath,
        dirs: bootImportDirs(documentsDir: iphoneDocuments?.path),
      );
  // main.py loads config.toml first, creating it from the template when
  // missing (ensure_config_exists).
  final mobileVault = Platform.isAndroid || Platform.isIOS
      ? MobileSecretVault()
      : null;
  final settings = await ConfigController.load(
    ConfigStore(
      dataDir,
      providerVault: mobileVault == null
          ? null
          : ProviderConfigVault(
              File('$dataDir/provider_credentials.sealed'),
              Platform.isIOS
                  ? const MobileSecretVault.providers()
                  : mobileVault,
            ),
    ),
  );
  final config = settings.config;
  // Reopen the selected Files scopes before restoring the playback queue.
  final iosFolders = Platform.isIOS
      ? await resolveFolders(dataDir, startup: true)
      : null;
  // Whether the Songs tab lists songs not on this phone, as it was left.
  final scopeFile = File('$dataDir${Platform.pathSeparator}library_scope');
  final library = LibraryController(
    () => LibraryRepository.open(
      dbPath,
      writable: writable,
      iosDocuments: iphoneDocuments?.path,
      iosLibrary: iosFolders?.$1,
    ),
    sort: config.librarySort,
    scope: LibraryScope.parse(
      scopeFile.existsSync() ? scopeFile.readAsStringSync() : null,
    ),
    onScope: (s) => scopeFile.writeAsString(s.name).ignore(),
    libraryFolder: writable ? () => resolveLibraryFolder(dataDir) : null,
  );
  final loaded = library.load();
  final ledger = writable ? LedgerDrain(dataDir, library.recordListens) : null;
  final browse = BrowseController(
    library,
    views: LibraryView.fromConfig(config.libraryTabs.visible),
  );
  final releasesScheduler = NewReleasesScheduler(
    repository: () => library.repository,
    isEnabled: () => settings.config.landing.newReleases,
  );
  final landing = LandingController(
    library,
    sections: config.landing,
    releasesScheduler: releasesScheduler,
  );
  final searchHistory = SearchHistoryStore(dataDir);
  final cachePruner = CachePruner(
    dataDir,
    nativeArtworkCacheDir: Platform.isAndroid || Platform.isIOS
        ? () async => '${(await getTemporaryDirectory()).path}/np_art'
        : null,
  );
  final player = ValueNotifier<PlayerController?>(null);
  final haptics = Haptics(config.haptics);
  final downloadHistory = DownloadHistoryStore(dataDir);
  // main.py `initialize`: Companion auto-discovery (get_sync_manager, then
  // start when the user left it on). Desktop runs act as the phone until
  // the Mac side is ported (phase 8).
  final syncPrefs = Prefs(dataDir);
  await syncPrefs.load();
  // The quality for what this phone downloads itself (5.3).
  FormatProfile currentDeviceFormat() =>
      KeepHere.reading((k) => syncPrefs[k]).ownFormat;
  final iphoneSharingReady = Completer<IPhoneSharing?>();
  Future<void> recordDownloadBeforeFile(List<String> paths) async {
    final sharing = await iphoneSharingReady.future;
    await sharing?.recordDownloads(paths);
  }

  final downloadCompletion = DownloadCompletionPipeline(
    isPhone: Platform.isAndroid || Platform.isIOS,
    catalogueInsert: library.catalogueTracks,
    mediaScan: Platform.isAndroid ? AppDownloadHost.mediaScan : null,
    onBeforeFile: Platform.isIOS
        ? (path) => recordDownloadBeforeFile([path])
        : null,
  );
  final downloadHost = AppDownloadHost(
    dataDir: dataDir,
    library: library,
    haptics: haptics,
    onSnack: _snackAs('Downloads'),
    config: settings,
    history: downloadHistory,
    completion: downloadCompletion,
    deviceFormat: currentDeviceFormat,
    onBeforeDownloadFile: Platform.isIOS ? recordDownloadBeforeFile : null,
  );
  // Retired catalogue jobs cannot be retried. Leave old receipts on disk
  // and keep local download history in its separate store.
  final downloads = DownloadQueue(downloadHost);
  if (Platform.isIOS && writable) {
    browse.playlistUndo = PlaylistUndo(syncPrefs, libraryReady: loaded)
      ..expire();
  }
  // Notifications off: a card on Home says so (PLAN_NOTIFICATIONS.md, N6).
  AppNotifications.instance.attach(syncPrefs);
  Notices.onPost = AppNotifications.instance.missed;
  // Battery set to Restricted: said once, at the first long job (H4).
  if (Platform.isAndroid) {
    final battery = BatteryCheck(syncPrefs);
    ProgressNotifier.onLongJob = () => unawaited(battery.check());
  }
  // main.py's refresh_walk_models.
  final metadata = MetadataService(
    repository: () => library.repository,
    reloadLibrary: library.reload,
  );
  if (writable) {
    library.autoAnalyseEnabled = () => settings.config.dsp.autoAnalyse;
  }
  // Settings → Metadata (the workbench); a read-only library has none.
  final workbench = writable
      ? WorkbenchController(
          repository: () => library.repository,
          service: metadata,
        )
      : null;
  // Soulseek (docs/SOULSEEK_INVESTIGATION.md): offline until the user
  // searches it or taps Go online. The engine is the separate engine APK,
  // reached over its binder service (SoulseekEngineLink.kt).
  // What Soulseek shares (M3): the share folder, read before each login.
  final iphoneMusic = iphoneDocuments == null
      ? null
      : await soulseekMusicFolder(
          iphoneDocuments.path,
          syncPrefs,
          config.downloadsFolder,
        );
  final iphoneShare = iphoneDocuments == null
      ? null
      : IPhoneShareFolder(iphoneDocuments, dataDir);
  final directAvailable = Platform.isIOS && IPhoneDirectWire.available;
  // Sharing on this iPhone: one folder or (separately confirmed) the
  // library's music, never downloads unless the user includes them.
  final iphoneSharing = iphoneDocuments == null
      ? null
      : IPhoneSharing(
          documents: iphoneDocuments,
          folder: iphoneShare!,
          libraryStore: IPhoneLibraryShareStore(dataDir),
          ledger: IPhoneDownloadLedger(iphoneDocuments.path, dataDir),
          history: IPhoneUploadHistory(dataDir),
          music: () => iphoneMusic!,
          libraryFacts: () async {
            final repo = library.repository;
            if (repo == null) return const LibraryFacts(paths: []);
            final paths = await repo.pathMtimeMap();
            final ignored = await repo.ignoredFiles();
            final tracks = await repo.tracksBrief(paths.keys.toList());
            return LibraryFacts(
              paths: paths.keys.toList(),
              ignored: ignored.keys.toSet(),
              details: {
                for (final t in tracks.values)
                  t.path: (t.duration.round(), t.bitrate?.round()),
              },
            );
          },
          accountIdentity: () async {
            if (!directAvailable) return null;
            final saved = await IPhoneSoulseekAccount(
              simulatorFixture: simulatorFixture != null,
            ).read();
            return saved == null
                ? null
                : 'direct/${simulatorFixture != null ? 'fixture' : 'public'}/${saved.username}';
          },
          excludedDirs: () {
            final music = iphoneMusic!;
            final downloads = settings.config.downloadsFolder;
            return downloads.startsWith('$music/') ? [downloads] : const [];
          },
        );
  await iphoneSharing?.load();
  iphoneSharingReady.complete(iphoneSharing);
  if (iphoneSharing != null) {
    iphoneSharing.pickFolder = (context) async {
      final sp = await storagePathsFor(dataDir);
      if (!context.mounted) return null;
      return showFolderBrowser(
        context,
        label: 'Shared Folder',
        isPrivate: sp.isAppPrivate,
        documentsDir: iphoneDocuments!.path,
      );
    };
    library.onDownloadedFiles = iphoneSharing.recordDownloads;
    library.onScannedNewFiles = iphoneSharing.recordLibraryAdditions;
    var generation = library.scanGeneration;
    library.addListener(() {
      if (library.scanGeneration == generation) return;
      generation = library.scanGeneration;
      iphoneSharing.libraryChanged();
    });
  }
  final soulseekShares =
      iphoneSharing?.shares ??
      ShareLibrary(
        folder: () => soulseekShareFolder(settings.config.sources.soulseek),
        scan: scanShareFolder,
      );
  late final SettingsDeps settingsDeps;
  final iphonePreference =
      Platform.isIOS && (directAvailable || companionLabConfigured)
      ? IPhoneSoulseekPreference(dataDir)
      : null;
  final soulseek = SoulseekSession(
    platform: NativeSoulseekPlatform(),
    config: () => settings.config.sources.soulseek,
    initialIPhoneMode: await iphonePreference?.read(),
    saveIPhoneMode: iphonePreference?.save,
    initialAskBeforeDownloading: iphonePreference?.askBeforeDownloading ?? true,
    saveAskBeforeDownloading: iphonePreference?.saveAskBeforeDownloading,
    keepMacSession: iphonePreference?.keepMacSession ?? false,
    saveKeepMacSession: iphonePreference?.saveKeepMacSession,
    macDownloadActivity: Platform.isIOS && companionLabConfigured
        ? (active) => const MethodChannel(
            'mai_an/companion_downloads',
          ).invokeMethod<void>('setActive', active)
        : null,
    initialDirectLeavePolicy:
        iphonePreference?.directLeavePolicy ?? DirectLeavePolicy.disconnect,
    saveDirectLeavePolicy: iphonePreference?.saveDirectLeavePolicy,
    iphoneCompanion: Platform.isIOS && companionLabConfigured
        ? companionSelectorRoute(_navigator, () => settingsDeps)
        : null,
    iphoneAccount: directAvailable
        ? IPhoneSoulseekAccount(simulatorFixture: simulatorFixture != null)
        : null,
    indexesFile: indexesSoulseekFile,
    openDirectSearch: directAvailable
        ? () => showDirectSoulseekSearch(_navigator.currentState!, settingsDeps)
        : null,
    iphoneDirectEngine: directAvailable
        ? () => NativeSoulseekEngine(
            wire: simulatorFixture == null
                ? IPhoneDirectWire(music: () async => iphoneMusic!)
                : IPhoneDirectWire.simulatorFixture(
                    music: () async => iphoneMusic!,
                    fixture: simulatorFixture,
                  ),
          )
        : null,
    engineFor: (_) => Platform.isAndroid ? NativeSoulseekEngine() : null,
    // M4's messages and wishlist: on the phone only, not in state exports.
    store: SoulseekStore('$dataDir${Platform.pathSeparator}soulseek_chat.json'),
    setup: (cfg) async {
      final root = soulseekShares.folder();
      return EngineSetup(
        shareParts: root.isEmpty
            ? const []
            : shareParts(
                root,
                Platform.isIOS
                    ? await soulseekShares.rescan()
                    : await soulseekShares.current(),
              ),
        uploadSlotsWifi: cfg.uploadSlotsWifi,
        uploadSlotsCellular: cfg.uploadSlotsCellular,
      );
    },
  );
  // The engine owns the peer transfer. Filing can outlive the connection,
  // including a low-battery pause while Android converts the file.
  iphoneSharing?.attach(soulseek);
  soulseek.onCompleted = (transfer, progress) async {
    if (soulseek.isIPhone) {
      final path = transfer.localPath!;
      if (!indexesSoulseekFile(transfer.file)) return path;
      if (!await isPlayableDownload(path)) {
        throw const FormatException('This file has no supported audio.');
      }
      final target = effectiveDownloadFormat(
        deviceFormat: currentDeviceFormat(),
        requestedTier:
            transfer.requestedTier ??
            FormatProfile.tryParseTier(settings.config.sources.defaultQuality),
      );
      // The local iOS encoder only produces AAC. Preserve peer bytes and
      // the original receipt for every pass-through format.
      if (!target.transcodes || target == FormatProfile.cd) {
        await library.importDownloadedFile(path);
        return path;
      }
    }
    // One card for every song being filed, not one each (H1).
    final notifier = _soulseekFiling.start(
      transfer.file.basename,
      () => soulseek.cancel(transfer),
    );
    String? conversionNote;
    try {
      final result = await downloadCompletion.complete(
        DownloadCompletionRequest(
          sourcePath: transfer.localPath ?? '',
          source: 'soulseek',
          targetDir: soulseek.isIPhone
              ? File(transfer.localPath!).parent.path
              : await resolveLibraryFolder(dataDir),
          requestedTier:
              transfer.requestedTier ??
              FormatProfile.tryParseTier(
                settings.config.sources.defaultQuality,
              ),
          deviceFormat: currentDeviceFormat(),
          fallbackHintPath: transfer.file.filename,
          onProgress: (stage, percent, detail) {
            if (stage == 'Finished' ||
                transfer.state == TransferState.cancelled) {
              return;
            }
            progress(stage, percent, detail);
            if (percent == null) {
              notifier.stage(detail);
            } else {
              notifier.update(percent, 100, detail);
            }
          },
          isCancelled: () => transfer.state == TransferState.cancelled,
        ),
      );
      conversionNote = result.conversionNote;
      return result.finalPath;
    } finally {
      notifier.finish(conversionNote ?? '');
    }
  };
  settings.addListener(() {
    // Turned off: end the session.
    if (!soulseek.isIPhone && !settings.config.sources.soulseek.enabled) {
      unawaited(soulseek.goOffline(OfflineReason.user));
    }
  });
  if (Platform.isAndroid || soulseek.isIPhone) downloads.soulseek = soulseek;
  final searchController = SearchTabController(
    soulseek: Platform.isIOS && !soulseek.isIPhone ? null : soulseek,
    repository: () => library.repository,
    config: settings,
    prefs: syncPrefs,
    searchHistory: searchHistory,
    player: player,
    haptics: haptics,
    dataDir: dataDir,
    onSnack: (m) => notifyText('Search', m),
  );
  final assistant = AssistantController(
    memory: ChatMemory(dataDir),
    library: library,
    player: player,
    loadAssistantConfig: () => settings.config.assistant,
    metadataWriteHandler: buildMetadataWriteHandler(
      repository: () => library.repository,
      refreshWalkModels: metadata.refreshWalkModels,
    ),
    voice: FlutterVoiceBackend(),
    onSnack: (m) => notifyText('Assistant', m),
  );
  final syncHost = AppSyncHost(
    prefs: syncPrefs,
    navigator: _navigator,
    onSnack: _snackAs('Sync'),
    library: library,
    queue: downloads,
  );
  unawaited(UsbCableLink.instance.start());
  final sync = syncHost.manager = CompanionSyncManager(
    syncHost,
    usbPort: Platform.isIOS ? null : defaultCompanionPort,
    cablePort: Platform.isAndroid ? UsbCableLink.instance.port : null,
  );
  searchController.throughMac = () {
    final c = sync.isConnected ? sync.client : null;
    return c == null
        ? null
        : SoulseekThroughMac(
            call: c.soulseek,
            name: sync.macName('your computer'),
          );
  };
  sync.onServerAsks = () {
    final at = _navigator.currentContext;
    if (at != null) unawaited(showServerSetupSheet(at, sync));
  };
  sync.auditLog = RemoteAuditLog(file: File('$dataDir/remote_audit.jsonl'));
  sync.reporter = reporter;
  // The Mac from anywhere, once enrolled at home (null library: off).
  sync.remote = RemoteLink(
    lib: P2pLib.platform(),
    pref: syncHost.pref,
    savePref: syncHost.savePref,
    requireSecureStorage: Platform.isIOS,
    vault: mobileVault,
  );
  // One login per service for the household (5.2 F11).
  final householdLogins = HouseholdLoginBridge(
    repository: () => sync.librarySync?.repository(),
    settings: settings,
    pref: syncHost.pref,
    savePref: syncHost.savePref,
    // iOS: its own Keychain item, never the pairing identity's.
    vault: Platform.isIOS ? const MobileSecretVault.household() : mobileVault,
  );
  sync.householdLogins = householdLogins;
  settings.addListener(() => unawaited(householdLogins.reconcile()));
  // What is the same on every device, until one keeps its own.
  final sharedSettings = SharedSettingsBridge(
    repository: () => sync.librarySync?.repository(),
    settings: settings,
    pref: syncHost.pref,
    savePref: syncHost.savePref,
    onSort: (sort) => library.setSort(LibrarySort.fromConfig(sort)),
    onSmaller: () => unawaited(sync.lookAgain()),
    streams: () {
      final st = sync.streamer;
      if (st == null || st.mode == StreamMode.off) {
        return (wifi: null, metered: null);
      }
      String as(bool metered) =>
          (st.quality.setting(metered: metered) ?? FormatProfile.original).wire;
      return (
        wifi: as(false),
        metered: st.mode == StreamMode.always ? as(true) : null,
      );
    },
    passOn: () => unawaited(sync.passOn()),
  );
  settings.addListener(() => unawaited(sharedSettings.reconcile()));
  library.onSortPicked = (sort) => unawaited(
    settings.update({
      'general': {'library_sort': sort.name, 'default_sort': sort.name},
    }),
  );
  // Friends (PLAN_FRIENDS F1): the same on the phone as on the Companion.
  final friends = PhoneFriends(
    repository: () => sync.librarySync?.repository(),
    logins: householdLogins,
    pref: syncHost.pref,
    savePref: syncHost.savePref,
    vault: Platform.isIOS ? const MobileSecretVault.friend() : mobileVault,
    relay: () => sync.remote?.relay,
    // A maian://friend link that started the app waits for the library.
    ready: loaded,
  );
  sync.friends = friends;
  friends
    ..standIn = (() => sync.friendsStandIn)
    ..sparing = (() => sync.friendsSpare);
  // Party queue (PLAN_FRIENDS F5): guests in the room add songs here.
  sync.party = PhoneParty(
    repository: () => sync.librarySync?.repository(),
    deviceName: deviceName,
  );
  householdLogins.onReseal = friends.reseal;
  friends.begin();
  // What a transfer costs away from home (A5, 5.3 C5).
  if (Platform.isAndroid || Platform.isIOS) {
    const ch = MethodChannel('mai_an/app');
    sync.meteredProbe = () async =>
        await ch.invokeMethod<bool>('activeNetworkMetered') ?? false;
  }
  sync.confirmCost = syncHost.confirmCost;
  // Stay reachable (A4): the Quick Settings tile keeps the link up with
  // the app closed, and may have started this engine with no screen.
  final reach = Platform.isAndroid ? Reachability(AndroidReachability()) : null;
  if (reach != null) {
    await reach.init();
    if (!reach.startedWithScreen) syncHost.inBackground = true;
    sync.isReachable = () => reach.on;
    var wasOn = reach.on;
    reach.addListener(() {
      if (reach.on == wasOn) return;
      wasOn = reach.on;
      sync.reachableChanged();
    });
    // What the notification shows about the link (plan R): sent on every
    // change, at most every 5 s (a burst of path events is one update), and
    // every 30 s while connected for the round trip, which changes with no
    // event.
    DateTime? lastSent;
    Timer? later;
    void send() {
      later = null;
      lastSent = DateTime.now();
      reach.setInfo(sync.reachInfo);
    }

    void report() {
      reach.setAvailable(sync.canStayReachable);
      if (!reach.on || later != null) return;
      final since = lastSent == null
          ? null
          : DateTime.now().difference(lastSent!);
      const gap = Duration(seconds: 5);
      if (since == null || since >= gap) {
        send();
      } else {
        later = Timer(gap - since, send);
      }
    }

    reach.onRetry = () => unawaited(sync.probeOnce());
    Timer.periodic(const Duration(seconds: 30), (_) {
      if (reach.on && sync.isConnected) report();
    });
    sync.addListener(report);
    sync.remote?.addListener(report);
    reach.addListener(report);
    report();
  }
  sync.reachability = reach;
  // Wake-ups (5.1 N3): a computer reaches the sleeping phone through the
  // wake gateway; while woken, the link stays up as with Stay reachable.
  if (Platform.isAndroid) {
    final wake = FirebaseWake(
      AndroidWake(),
      pref: syncHost.pref,
      savePref: syncHost.savePref,
    );
    final reachOn = sync.isReachable;
    sync.isReachable = () => (reachOn?.call() ?? false) || wake.woken;
    wake.onWoken = sync.woken;
    WakeSession(wake, sync);
    unawaited(wake.init());
  }
  // The link journal (5.1 N0): the link's events and the phone's state,
  // sent to the computer's page. Watching only.
  if (Platform.isAndroid || Platform.isIOS) {
    final journal = PhoneJournal.open(dataDir);
    sync.onLinkEvent = journal.record;
    // Why a Soulseek session ended, next to the link and network events.
    // Codes only (soulseek.onSessionEvent).
    soulseek.onSessionEvent = journal.record;
    // 5.1 N1: the link reacts to network changes and tunnel paths at once.
    journal.onPlatform = (kind, data) {
      if (kind == 'net') sync.networkChanged(data);
    };
    sync.remote?.onEvent = sync.tunnelEvent;
    unawaited(
      journal.attachPlatform(
        reason: reach != null && !reach.startedWithScreen ? 'reachable' : 'app',
      ),
    );
    journal.attachSender(
      computer: () => sync.isConnected
          ? '${sync.discoveredServer?['name'] ?? 'computer'}'
          : null,
      send: () => sync.client?.postLinkJournal,
    );
  }
  RemoteSettingsService(
    isIPhone: Platform.isIOS,
    hasIPhoneSoulseek: soulseek.isIPhone,
    config: settings,
    sync: sync,
    reachability: reach,
  ).registerRpc(sync.rpc);
  final dsp = RemoteDspService(config: settings, player: player)
    ..registerRpc(sync.rpc);
  // Presets from and to friends (PLAN_FRIENDS F7), through the same checks
  // as the Companion's sound page.
  friends
    ..sendablePresets = (() async => sendablePresets(await dsp.state()))
    ..usePreset = (p) async {
      if (p['kind'] == PresetKind.eq) {
        await dsp.applyPreset({
          'target': 'eq',
          'action': 'save',
          'name': p['name'],
          'gains': p['gains'],
        });
      } else if (p['punch'] case final Map<Object?, Object?> punch) {
        await dsp.applySet({
          'punch': {...punch.cast<String, Object?>(), 'preset': 'Custom'},
        });
      }
    };
  // The phone's review list on the Mac (4.0 step 2.8); a settle is followed
  // by a quiet scan, whose projection pass rewrites the files behind.
  RemoteCatalogueService(
    repository: () => library.repository,
    afterChange: () => unawaited(library.scan(quiet: true)),
  ).registerRpc(sync.rpc);
  // The Mac copying the songs only this phone holds for its queue, so they
  // play on when this phone locks: the link stays, and on iOS a background
  // task with its progress keeps the app running until they are there.
  final macCopy = MacCopyHold(
    computer: () => sync.macName('your computer'),
    onChange: sync.playbackChanged,
    say: (text) => player.value?.say(text),
    grant: (title, path, paused) async {
      final job = await FiniteJob.begin(
        'mac_copy',
        title,
        paused,
        workingPaths: [path],
      );
      return job == null ? null : _FiniteCopyGrant(job);
    },
  );
  sync.isMacCopying = () => macCopy.active;
  // Every stream, both ways, in the link journal the computer keeps too
  // (5.3: remote streams failed with no trace).
  final streamWatch = StreamWatch((k, d) => sync.onLinkEvent?.call(k, d));
  // Any part of the phone's files, for a device that streams them (5.0
  // D2.4).
  FileRangeService(
    watch: streamWatch,
    route: () => sync.routeWords,
    beforeKeep: Platform.isIOS ? macCopy.beginRange : null,
    onKeep: macCopy.served,
    // 5.3 stream quality: the smaller copy for the computer's player, made
    // here and kept for the parts that follow. Android makes Opus in the
    // app's Rust library and sends it as it is made (file.range v3); an
    // iPhone makes AAC with its encoder bridge, whole first (v2). Without
    // either (v1) the computer asks for the file as it is.
    opus: Platform.isAndroid && NativeOpus.there
        ? OpusCopies(
            dir: Directory('${Directory.systemTemp.path}/stream_opus'),
          ).open
        : null,
    convert: Platform.isAndroid || Platform.isIOS
        ? StreamConverter(
            dir: Directory('${Directory.systemTemp.path}/stream_converted'),
            toAac: (src, dst, kbps, cancel) => Transcoder.shared.toAac(
              src,
              dst,
              kbps: kbps,
              cancel: cancel,
              quickCheck: true,
            ),
            battery: () => Transcoder.shared.batteryStatus(),
          ).convert
        : null,
    find: ({sha, loc, path}) async =>
        library.repository?.ownFile(sha: sha, loc: loc, path: path),
    upload: () {
      final c = sync.client;
      if (c == null || !sync.isConnected) return null;
      return (bytes, cancel) async =>
          '${(await c.uploadRpcBlob(bytes, cancel: cancel))['handle']}';
    },
    // 5.3: Stream songs alone decides what goes over mobile data, both
    // ways; a relay alone never asks.
    refuse: () async {
      await sync.refreshLinkCost();
      if (sync.linkCost?.metered != true) return null;
      if (sync.streamer?.mode == StreamMode.always) return null;
      return 'The phone is on mobile data, and streams there only when its '
          'Stream songs setting is Always.';
    },
    // 5.3 H3: the computer's fill copies songs for later: never over
    // mobile data, whatever Stream songs says.
    refuseFill: () async {
      await sync.refreshLinkCost();
      if (sync.linkCost?.metered != true) return null;
      return fillWaitsForWifi;
    },
  ).registerRpc(sync.rpc);
  // Songs this phone hasn't got, played from the device that has them
  // (5.0 D2.5), through a cache of what was streamed.
  final support = await getApplicationSupportDirectory();
  library.canStream = () async =>
      sync.streamer != null && await sync.streamer!.whyNot() == null;
  final streamer = sync.streamer = SongStreamer(
    cache: StreamCache(Directory('${support.path}/stream_cache')),
    copies: (uid) async =>
        await library.repository?.songCopies(uid) ?? const [],
    devices: sync.streamDevices,
    myName: () => sync.client?.deviceName ?? 'This phone',
    myId: () => sync.client?.streamDestination,
    serverUid: () => sync.serverUid,
    songInfo: (id) async => library.repository?.streamSongInfo(id),
    metered: () async => await sync.meteredProbe?.call() ?? false,
    pref: syncHost.pref,
    savePref: syncHost.savePref,
  );
  streamer.addListener(sharedSettings.streamsChanged);
  streamer
    ..watch = streamWatch
    ..network = (() => switch (sync.linkCost) {
      final c? => (relayed: c.relayed, metered: c.metered),
      null => null,
    })
    ..onPickCleared = ((m) => notify('Streaming', m))
    ..onRelayOnly = ((m) =>
        notify('Streaming', m, kind: NoticeKind.done, key: 'streaming:relay'))
    ..route = (() => sync.routeWords)
    ..waitLink = sync.whenConnected
    ..onLinkWait = _snackAs('Sync');
  // Keep on this phone from the cache (5.0 D2.8).
  streamer
    ..receiveDir = downloadHost.downloadDir
    ..folders = ((uid) async => library.repository?.songFolders(uid))
    ..join = (path, uid, copy, size, sha) async {
      await library.repository?.keepJoin(path, uid, copy, size, sha);
    }
    ..onKeepNote = _snackAs('Library')
    ..convertKept = Platform.isAndroid || Platform.isIOS
        ? downloadCompletion.keepCachedCopy
        : null
    ..scan = Platform.isAndroid ? AppDownloadHost.mediaScan : null
    ..inUse = (path, {required moves}) =>
        player.value?.needsFile(path, moves: moves) ?? false;
  // Swapping songs for smaller ones is a long job: not on a low battery.
  sync.swapMay = () async {
    final h = await MaianNative.deviceHealth();
    final level = h?['battery_level'];
    return h?['charging'] == true || level is! int || level >= 30;
  };
  final householdDownloads = HouseholdDownloads(
    sync,
    () => library.repository,
    // The pinned Companion and Direct accounts are private to their sessions.
    soulseek.isIPhone ? null : downloads.soulseek,
  );
  sync.householdDownloads = householdDownloads;
  library.onLetGo = (uid) => sync.keepHere.mark([uid], on: false);
  sync.onFilled = (songs) => unawaited(householdDownloads.recordCame(songs));
  downloads.household = householdDownloads;
  unawaited(householdDownloads.importLegacyHistory(dataDir));
  // D22: ask the computer whether it is on Soulseek before logging in here.
  if (downloads.soulseek case final slsk?) {
    final pauseJobs = slsk.beforeLogin;
    slsk.beforeLogin = () async {
      await searchController.throughMac?.call()?.checkBeforeLogin(
        slsk,
        by: sync.client?.deviceName ?? 'Your phone',
      );
      await pauseJobs?.call();
    };
  }
  RemoteSearchService(
    destinations: householdDownloads.destinations,
    downloads: downloads,
    config: settings,
    soulseek: Platform.isIOS && !soulseek.isIPhone ? null : soulseek,
    shares: Platform.isIOS ? null : soulseekShares,
    history: searchHistory,
    landing: ({required bool refresh}) =>
        RemoteSearchService.landingJson(landing, refresh: refresh),
    refreshReleases: landing.triggerManualReleasesRefresh,
    ownedTracks: () async =>
        await library.repository?.ownedSearchTracks() ?? const {},
    ownership: (item) =>
        RemoteSearchService.ownershipFor(library.repository, item),
    // Soulseek answers the Mac only behind the VPN (4.2.0).
    network: Platform.isAndroid ? NativeSoulseekPlatform().networkStatus : null,
  ).registerRpc(sync.rpc);
  RemoteStationsService(
    stations: library.stations,
    roadmapLoader:
        ({
          required double distance,
          required int maxNeighbors,
          required int maxClusters,
        }) => RemoteStationsService.buildRoadmap(
          repo: library.repository,
          player: player.value,
          distance: distance,
          maxNeighbors: maxNeighbors,
          maxClusters: maxClusters,
        ),
  ).registerRpc(sync.rpc);
  RemoteUpkeepService(library: library).registerRpc(sync.rpc);
  final driveHere = DriveHere(
    sync,
    library,
    release: (path) => player.value?.removePath(path),
  );
  registerKeepRpc(sync.rpc, sync, driveHere);
  RoutesRpc(() => player.value).registerRpc(sync.rpc);
  RemoteAssistantService(
    assistant: assistant,
    loadConfig: () => settings.config.assistant,
  ).registerRpc(sync.rpc);
  // Album covers for the Mac's Home, Library and playlists (3.3, step 1e).
  RemoteArtService(
    resolve: (path) async {
      final t = (await library.tracksBrief([path]))[path];
      return t == null ? null : coverFileFor(t);
    },
    upload: (key, bytes) async {
      final c = sync.client;
      if (c == null || !sync.isConnected) {
        throw const RpcException(
          RpcException.unavailable,
          'Phone is not connected to the computer',
        );
      }
      await c.postNowArt(key, bytes);
    },
  ).registerRpc(sync.rpc);
  sync.librarySync = LibrarySyncer(
    repository: () => library.repository,
    deviceName: deviceName,
    onDownloads: householdDownloads.refresh,
    onChanged: () async {
      await library.reload();
      await householdDownloads.refresh();
      library.playlistsChangedElsewhere();
      // A login changed elsewhere may have come with it (5.2 F11).
      unawaited(householdLogins.reconcile());
      unawaited(sharedSettings.reconcile());
      // Analyses may have come too: stations start from them.
      unawaited(library.ensureGraphBuilt());
    },
  );
  // Startup can reach both history reads before the catalogue has opened.
  // Retry when it is ready even on a phone that never pairs or syncs.
  unawaited(loaded.then((_) => householdDownloads.refresh()));
  unawaited(householdLogins.reconcile());
  unawaited(loaded.then((_) => sharedSettings.reconcile()));
  sync.companionLibrary = RepoCompanionLibrary(
    repository: () => library.repository,
    onPlaylistsChanged: library.playlistsChangedElsewhere,
    stations: library.stations,
  );
  reporter.connected = () => sync.isConnected ? sync.client : null;
  // Analysis on the Mac: by hand from Settings, or on its own while
  // charging with the live link up.
  sync.offload = DspOffload(
    manager: sync,
    library: library,
    charging: () async =>
        (await MaianNative.deviceHealth())?['charging'] == true,
  );
  // Builds of this app the Mac offers (Android only; a no-op elsewhere).
  final updater = AppUpdater(pref: syncHost.pref, savePref: syncHost.savePref);
  await updater.init();
  UpdateChecker? updates;
  if (updater.enabled) {
    sync.updater = updater;
    updater.onAvailable = syncHost.showAppUpdatePrompt;
    // The Soulseek engine ships with the app: "Update now" installs both.
    final engine = AppUpdater.engine(
      pref: syncHost.pref,
      savePref: syncHost.savePref,
      installBlocked: () => soulseek.phase == SoulseekPhase.offline
          ? null
          : 'Soulseek is online. Go offline first: updating the engine '
                'ends its connection.',
    );
    await engine.init();
    // Update downloads show a card and carry on in the background (L1).
    for (final u in [updater, engine]) {
      u
        ..notify = true
        ..inForeground = (() => ProgressNotifier.appInForeground)
        ..sourceName = (() => sync.macName('your computer'))
        // The best path there is, also one that turns up on the way.
        ..liveClient = (() => sync.isConnected ? sync.client : null)
        ..holdLink = sync.activity
        ..findDirect = sync.settleDirect
        ..lookForBetter = sync.lookForHome
        ..linkBack = sync.linkBackAfterLoss
        ..pathGuard = (() =>
            sync.pathGuard(automatic: false, what: 'the update'));
    }
    // Android 15+ stops background work after 6 hours a day (H5).
    ProgressNotifier.onDailyLimit = () => notify(
      'Mai An',
      "Paused: Android's daily limit for background work. Carries on "
          'when you open Mai An.',
      kind: NoticeKind.problem,
      key: 'daily-limit',
    );
    updater.engine = engine;
    updater.linkCost = engine.linkCost = () => sync.linkCost;
    // Its own prompt only when the app has nothing new (else the app's
    // prompt covers both).
    engine.onAvailable = (e) {
      if (updater.state != AppUpdateState.available) {
        syncHost.showAppUpdatePrompt(e);
      }
    };
    // GitHub's releases: no Companion needed (4.3). The engine follows the
    // app's source, so an update from GitHub brings GitHub's engine.
    engine.preferGithub = () => updater.fromGithub;
    final checker = UpdateChecker(
      app: updater,
      pref: syncHost.pref,
      savePref: syncHost.savePref,
      enabled: () => settings.config.checkUpdates,
      metered: sync.meteredProbe,
    );
    sync.updateChecker = updates = checker;
    // The engine needs Android 10: older phones aren't offered it.
    try {
      final sdk = (await MaianNative.deviceHealth())?['sdk'];
      if (sdk is int) checker.androidSdk = sdk;
    } catch (_) {}
    checker.start();
    if (checker.engineUnsupported) {
      soulseek.engineUnavailable = UpdateChecker.engineTooOld;
    } else {
      soulseek.installEngine = () {
        syncHost.showAppUpdatePrompt(engine);
        unawaited(checker.installEngine());
      };
    }
  }
  IPhoneUpdateChecker? iphoneUpdates;
  if (Platform.isIOS) {
    final checker = IPhoneUpdateChecker(
      pref: syncHost.pref,
      savePref: syncHost.savePref,
      enabled: () => settings.config.checkUpdates,
    );
    checker.onAvailable = syncHost.showIPhoneUpdatePrompt;
    checker.start();
    iphoneUpdates = checker;
  }
  downloadHost.sync = sync;
  final bundles = writable
      ? StateBundles(
          dataDir: dataDir,
          dbPath: dbPath,
          bundleDir: Platform.isIOS ? () => Directory.systemTemp.path : null,
          library: library,
          config: settings,
          libraryFolder: () => resolveLibraryFolder(dataDir),
        )
      : null;
  // Backup, offload, database and cache upkeep, and config.toml from the
  // Mac (Pack 4).
  RemoteMaintenanceService(
    allowRawConfig: !Platform.isIOS,
    sync: sync,
    library: library,
    config: settings,
    bundles: bundles,
    jobs: writable
        ? MaintenanceJobs(dataDir: dataDir, library: library, player: player)
        : null,
  ).registerRpc(sync.rpc);
  // Settings' writes reach the screens at once (Flet: restart_ui).
  settings.addListener(() {
    final c = settings.config;
    browse.setViews(LibraryView.fromConfig(c.libraryTabs.visible));
    landing.setSections(c.landing);
    haptics.config = c.haptics;
  });
  // The first run (PLAN_ONBOARDING): a fresh install, or a user who
  // hasn't seen 5.3's (pre-filled with their choices). A restored bundle
  // writes the marker.
  final onboard = writable && await needsOnboarding(dataDir);
  final onboardingFolder = onboard
      ? await resolveOnboardingFolder(dataDir)
      : null;
  // What songs lack (5.3): a computer finds it out for the household, else
  // this phone does.
  const factsAgent = 'MaiAn/$kAppVersion'; // the app, never whose it is
  final songFacts = writable
      ? SongFacts(
          repository: () => library.repository,
          companion: () => sync.isConnected ? sync.client : null,
          enabled: () => settings.config.fillSongDetails,
          setEnabled: (on) => settings.update({
            'general': {'fill_song_details': on},
          }),
          inSight: () => ProgressNotifier.appInForeground,
          reloadLibrary: library.reload,
          refreshStations: metadata.refreshWalkModels,
          told: syncPrefs.getBool,
          tell: (k) => unawaited(syncPrefs.set(k, true)),
          metered: sync.meteredProbe,
          saving: () async =>
              (await MaianNative.deviceHealth())?['power_save'] == true,
          userAgent: factsAgent,
          fileCover: MaianNative.makesSmallCovers ? fileCoverOf : null,
        )
      : null;
  if (songFacts != null) {
    // Kept, so that MusicBrainz is asked no faster than it wants.
    final pictures = <PictureSource>[
      DeezerSource(userAgent: factsAgent),
      MusicBrainzSource(userAgent: factsAgent),
    ];
    LibraryEdits.setUp(
      sources: () => pictures,
      web: () => ArtWeb(userAgent: factsAgent),
      factsChanged: () => metadata.refreshWalkModels().ignore(),
    );
    LibraryPictures.setUp(
      repository: () => library.repository,
      web: () => ArtWeb(userAgent: factsAgent),
      mayFetch: songFacts.mayFetchCover,
    );
    ResultCovers.setUp(
      AlbumCovers(
        own: () async => await library.repository?.coveredAlbums() ?? const [],
        mayAsk: songFacts.mayFetchCover,
        source: () => pictures.first,
      ),
    );
    // Each reload may have brought covers and pictures: a sync, or a pass.
    var seen = library.dataGeneration;
    void look() {
      if (library.dataGeneration == seen) return;
      seen = library.dataGeneration;
      unawaited(LibraryPictures.refresh());
      unawaited(songFacts.artistsMoved());
    }

    library.addListener(look);
    unawaited(loaded.then((_) => LibraryPictures.refresh()));
    unawaited(loaded.then((_) => songFacts.artistsMoved()));
    settings.addListener(songFacts.switched);
    SongCovers.changed.addListener(() {
      if (player.value?.backend case final AudioPlayerHandler b) {
        b.libraryCoversChanged();
      }
    });
    library.onIndexed = songFacts.schedule;
  }
  settingsDeps = SettingsDeps(
    iphoneSharing: iphoneSharing,
    iphoneSoulseekMusic: iphoneMusic,
    iphoneSoulseek: soulseek.isIPhone ? soulseek : null,
    iphoneUpdates: iphoneUpdates,
    dataDir: dataDir,
    config: settings,
    library: library,
    player: player,
    haptics: haptics,
    sync: sync,
    drive: driveHere,
    shared: sharedSettings,
    bundles: bundles,
    workbench: workbench,
    songFacts: songFacts,
    soulseekShares: Platform.isIOS && !directAvailable ? null : soulseekShares,
  );
  runApp(
    MaiAnApp(
      onboarding: onboard
          ? (context) => showFirstRun(
              context,
              FirstRunDeps(
                dataDir: dataDir,
                config: settings,
                storage: onboardingFolder!.storage,
                folder: onboardingFolder.folder,
                folderDisplay: onboardingFolder.folderDisplay,
                folderError: onboardingFolder.folderError,
                accent: config.accent == null
                    ? '#FFD60A'
                    : accentHex(config.accent!),
                startup: config.startupPage,
                sync: Platform.isAndroid || Platform.isIOS ? sync : null,
                updates: Platform.isAndroid ? updates : null,
                iphoneSoulseek: settingsDeps.iphoneSoulseek,
                askMusicAccess: Platform.isAndroid,
                askNotifications: Platform.isAndroid || Platform.isIOS,
              ),
            )
          : null,
      library: library,
      browse: browse,
      landing: landing,
      assistant: assistant,
      startTab: AppTab.fromStartupPage(
        config.startupPage,
        showJarvis: config.showJarvis,
      ),
      player: player,
      config: settings,
      haptics: haptics,
      ledger: ledger,
      downloads: downloads,
      syncHost: syncHost,
      searchController: searchController,
      searchHistory: searchHistory,
      cachePruner: cachePruner,
      settings: settingsDeps,
    ),
  );
  // After the first frame, so a PIN prompt has a navigator to open on.
  unawaited(
    WidgetsBinding.instance.endOfFrame.then(
      (_) => FiniteJob.reportInterrupted(
        (message) => notifyText('Library', message),
      ),
    ),
  );
  if (reach != null && reach.on && !reach.startedWithScreen) {
    // Started by Stay reachable, with no screen: no frame will come.
    unawaited(sync.start());
  } else if (sync.enabled || (reach?.on ?? false)) {
    unawaited(WidgetsBinding.instance.endOfFrame.then((_) => sync.start()));
  }
  // The database open may have repaired paths in the saved iPhone queue.
  if (iphoneDocuments != null && library.repository == null) await loaded;
  final p = await _startPlayer(dataDir, library, ledger, sync);
  joinStreams(p, streamer);
  // Now playing's quality and plays-on menus (5.0 D2.7).
  p.copyChoices = (path) async {
    final uid = await songOfRow(library.repository, path);
    return uid == null ? const [] : streamer.choices(uid, path: path);
  };
  p.chooseCopy = (path, c) async {
    final uid = await songOfRow(library.repository, path);
    if (uid != null) await playCopy(sync, p, uid, c, say: p.say);
  };
  // The streaming quality pick (5.3): kept for the songs that follow; a
  // streamed row plays again at it, from the same place.
  p.smallerFormat = () => streamer.quality.smaller;
  p.qualityMenu = (path) async {
    final uid = streamedSong(path);
    return uid == null ? null : streamer.qualityMenu(uid: uid);
  };
  p.streamsAs = (path) {
    final uid = streamedSong(path);
    return uid == null ? null : streamer.playsAs(uid);
  };
  p.streamStatus = () {
    final uid = streamedSong(p.currentPath);
    return uid == null
        ? null
        : streamer.status(
            uid,
            position: p.livePosition,
            waiting:
                p.playing &&
                (p.processing == Processing.buffering ||
                    p.processing == Processing.loading),
          );
  };
  p.streamChanges = streamer;
  p.pickQuality = (path, f) async {
    await streamer.pickQuality(f);
    final uid = streamedSong(path);
    if (uid == null || p.currentPath != path) return;
    streamer.unpin();
    try {
      await streamer.prepare(uid);
    } on StreamFailed catch (e) {
      p.say(e.message);
      return;
    }
    p.playCurrentFrom(uid);
  };
  // Lyrics (5.1): kept in the library; the Companion looks them up.
  final lyrics = LyricsSource(
    () => library.repository,
    companion: () => sync.isConnected ? sync.client : null,
  );
  p.lyricsOf = (path, {force = false}) async {
    final uid = await songOfRow(library.repository, path);
    return uid == null ? null : lyrics.forSong(uid, force: force);
  };
  p.setLyrics = (path, text) async {
    final uid = await songOfRow(library.repository, path);
    return uid == null ? null : lyrics.set(uid, text);
  };
  p.onTrackChange = (_) => streamer.unpin();
  // Plays on a Companion: its page's player (5.0 D2.9).
  String? connectedUid() {
    if (!sync.isConnected || sync.client == null) return null;
    final cur = sync.currentComputer;
    final uid = cur != null && cur.uid.isNotEmpty
        ? cur.uid
        : '${sync.discoveredServer?['uid'] ?? ''}';
    return uid.isEmpty ? null : uid;
  }

  final computer = ComputerRemote(
    p,
    phoneName: await deviceName(),
    allowReturnStream: (uid, title) =>
        allowGreyStream(sync, uid, title, say: p.say),
    songsAt: library.tracksBrief,
    songOf: (uid) async => await library.repository?.trackOfSong(uid),
    prefs: p.prefs,
    link: () {
      final c = sync.client;
      final uid = connectedUid();
      if (c == null || uid == null) return null;
      return (
        uid: uid,
        name: sync.macName(),
        state: () => c.getPlayer(queue: p.computer?.queueRev ?? ''),
        choices: c.getPlayerChoices,
        send: (cmd) {
          if (cmd['paths'] case final List<Object?> paths
              when Platform.isIOS && cmd['op'] == 'play_paths') {
            for (final path in paths) {
              if (path is String && path.startsWith('/')) {
                macCopy.prepare(path);
                break;
              }
            }
          }
          return c.sendPlayer(cmd).then((_) {
            if (cmd['op'] == 'stop') sync.endPlaybackUploads();
            if (cmd['paths'] case final List<Object?> paths
                when Platform.isIOS && cmd['op'] == 'play_paths') {
              final start = cmd['start'] as int? ?? 0;
              unawaited(
                sync.keepForPlayback(
                  c,
                  paths.skip(start).whereType<String>().toList(),
                  (refs) async =>
                      (await library.tracksBrief(refs)).keys.toSet(),
                ),
              );
            }
          });
        },
      );
    },
  );
  // A handover made before a restart or a dropped link: taken back in hand
  // each time the link comes up (5.1).
  CompanionClient? lastPlayerClient;
  sync.addListener(() {
    final client = sync.isConnected ? sync.client : null;
    if (identical(client, lastPlayerClient)) return;
    lastPlayerClient = client;
    unawaited(computer.linkChanged());
  });
  p
    ..computer = computer
    ..refreshPlaces = computer.refresh
    ..playPlaces = (() => playPlacesFor(
      sync.household,
      connected: connectedUid(),
      connectedName: sync.macName(),
      open: computer.open,
    ))
    ..playOn = (x) async {
      if (!x.here) return computer.handOver();
      await computer.bringBack();
      return null;
    };
  if (p.backend case AudioPlayerHandler(systemOutput: final output?)) {
    ComputerAudioHandler(computer).bind(output);
  }
  // The Mac's live link stays up in the background while the media service
  // holds the process: playing, or paused since (the handler keeps its
  // foreground and wake lock until its idle release, or a stop). A pause
  // from the Mac's remote no longer cuts the remote off.
  var held = p.playing;
  sync.isPlaying = () => held;
  // Streamed songs out of sight, over the internet: the one playing and the
  // next come here whole, and the link rests until the song changes. An
  // iPhone can't be woken, so its link stays.
  String? now() => streamedSong(p.currentPath);
  String? next() => switch (p.backend) {
    final AudioPlayerHandler h => h.nextStreamed,
    _ => null,
  };
  sync
    ..isStreaming = (() => streamer.needsLink(now(), next()))
    ..inBursts = (() => !Platform.isIOS && (now() ?? next()) != null)
    ..onOutOfSight = (() => streamer.goOn(next()));
  streamer
    ..inBursts = (() =>
        !Platform.isIOS &&
        syncHost.inBackground &&
        (!sync.isConnected || sync.viaRemote()))
    ..onBurst = sync.songsHere
    ..burstLink = () async {
      if (!await sync.whenConnected(const Duration(seconds: 30))) return false;
      // A link starts on a relay, where songs come smaller than they may.
      await sync.settleDirect(() => !syncHost.inBackground);
      return sync.isConnected;
    };
  bool remoteInUse() =>
      computer.active &&
      (!syncHost.inBackground ||
          !computer.reconnecting ||
          (Platform.isIOS && computer.hasConfirmedLink));
  sync.isControllingComputer = remoteInUse;
  var controlling = remoteInUse();
  computer.addListener(() {
    final inUse = remoteInUse();
    if (controlling == inUse) return;
    controlling = inUse;
    sync.playbackChanged();
  });
  // Now playing on the Mac, and its remote control.
  sync.nowShare =
      NowShare(
          PlayerRemote(
            p,
            lookupTrack: (path) async =>
                (await library.tracksBrief([path]))[path],
          ),
        )
        // The page's quality button on the phone's player (5.0 D2.7).
        ..copies = (() =>
            p.copyChoices?.call(p.currentPath) ?? Future.value([]))
        ..chooseCopy = ((c) async => p.chooseCopy?.call(p.currentPath, c))
        // The streaming quality pick, from the page too (5.3).
        ..streamStatus = (() => p.streamStatus?.call())
        ..streamsAs = (() => p.streamsAs?.call(p.currentPath))
        ..streamChanges = streamer
        ..fileType = (() {
          final uid = streamedSong(p.currentPath);
          return uid == null ? null : streamer.fileOf(uid);
        })
        ..qualityMenu = (() async => p.qualityMenu?.call(p.currentPath))
        ..pickQuality = (f) async => p.pickQuality?.call(p.currentPath, f);
  // The play queue on the Mac, edited from there too.
  sync.queueShare = QueueShare(
    PlayerQueue(
      p,
      library.tracksBrief,
      byUid: (uid) async => library.repository?.trackOfSong(uid),
      onReturn: sync.endPlaybackUploads,
    ),
  );
  p.addListener(() {
    final now =
        p.receivingFromComputer ||
        p.playing ||
        (held && p.processing != Processing.idle);
    if (now == held) return;
    held = now;
    sync.playbackChanged();
  });
  p.setForeground(!syncHost.inBackground);
  if (sync.enabled) unawaited(computer.resume());
  player.value = p;
  // on_native_ready: listens logged while the app was closed.
  await loaded;
  ledger?.schedule(Duration.zero);
  // After an auto-import Flet rebuilds the similarity graph (the artist
  // tier, then the coordinates and the genre model).
  if (imported) {
    try {
      await library.rebuildSimilarityGraph();
    } catch (e) {
      debugPrint('Auto-import: graph rebuild failed: $e');
    }
  }
  // main.py `_ensure_graph_built_async`: analysed tracks without
  // coordinates get them, once, behind the UI.
  if (writable) unawaited(library.ensureGraphBuilt());
  // main.py `ensure_new_releases_refresh` + `_prune_caches_async`.
  if (writable) {
    // The new-releases daily gate, where it is switched on.
    songFacts?.schedule(SongFacts.bootDelay);
    releasesScheduler.ensureRefresh(delay: NewReleasesScheduler.bootDelay);
  }
  unawaited(cachePruner.pruneIfDue());
  // main.py `_auto_export_state_snapshot`, fire and forget. On the phone
  // only: desktop runs are development until phase 8 (§7). On iOS the copy
  // lands in Files → Mai An → Music.
  if (Platform.isAndroid || Platform.isIOS) unawaited(bundles?.autoExport());
}

/// Songs streamed from other devices, for the phone's own player. [iphone] is
/// only given by tests.
void joinStreams(PlayerController p, SongStreamer streamer, {bool? iphone}) {
  if (p.backend case final AudioPlayerHandler h) {
    h.streamSource = (uid, item) => SongAudioSource(streamer, uid, tag: item);
    h.streamAhead = (uid) => unawaited(streamer.prefetch(uid));
    if (iphone ?? Platform.isIOS) h.sought = p.sought;
    p.liveBitrate = h.currentBitrate;
  }
}

/// Permissions first, as the Flet extension did (`_requestRuntimePermissions`
/// before AudioService.init): restoring the queue preloads the saved track,
/// and without file access that load fails and the skip-on-error logic would
/// walk the queue forward.
Future<PlayerController> _startPlayer(
  String dataDir,
  LibraryController library,
  LedgerDrain? ledger,
  CompanionSyncManager sync,
) async {
  // The first run asks with its reasons (PLAN_ONBOARDING O0); after it,
  // only the dialogs, and all-files access is explained by the shell.
  if (Platform.isAndroid && !await needsOnboarding(dataDir)) {
    await _requestPermissions();
  }
  if (Platform.isAndroid || Platform.isIOS) {
    unawaited(AppNotifications.instance.check());
  }
  final backend = Platform.isAndroid || Platform.isIOS
      ? await startAudioService()
      : AudioPlayerHandler();
  final player = PlayerController(
    backend: backend,
    store: QueueStore(dataDir),
    prefs: Prefs(dataDir),
    libraryTracks: () =>
        playableNow(sync, null, [...library.allTracks, ...library.grey]),
    // Re-read per track change, like Flet's reapply_dsp.
    dspConfig: () async => (await AppConfig.load(dataDir)).dsp,
  );
  player.autoplay = AutoPlay(player: player, library: library);
  // Flet drains on every track change, 3 s later, once the outgoing
  // track's line has landed. A listen is exactly that line being written.
  if (ledger != null) backend.listens.listen((_) => ledger.schedule());
  await player.init();
  // Punch (experimental) lives in the Kotlin process: its settings again
  // on every start.
  unawaited(loadPunch(dataDir).then(applyPunch));
  return player;
}

/// The runtime dialogs only. All-files access is a Settings page: the
/// shell explains it before opening it ([MusicAccess.explainIfMissing]).
Future<void> _requestPermissions() async {
  try {
    await Permission.notification.request(); // Android 13+
    await MusicAccess.requestPrompts();
  } catch (e) {
    debugPrint('permission request failed: $e');
  }
}

class MaiAnApp extends StatefulWidget {
  const MaiAnApp({
    super.key,
    required this.library,
    required this.browse,
    required this.landing,
    required this.player,
    required this.config,
    required this.haptics,
    required this.settings,
    this.assistant,
    this.startTab = AppTab.library,
    this.ledger,
    this.downloads,
    this.syncHost,
    this.searchController,
    this.searchHistory,
    this.cachePruner,
    this.onboarding,
  });

  final LibraryController library;
  final BrowseController browse;
  final LandingController landing;
  final AssistantController? assistant;
  final AppTab startTab;
  final ValueNotifier<PlayerController?> player;

  /// config.toml: the accent and the pill style follow it.
  final ConfigController config;
  final Haptics haptics;
  final SettingsDeps settings;

  /// Null while the database is opened read-only.
  final LedgerDrain? ledger;

  /// The download queue (the dock and the `downloads` notification target).
  final DownloadQueue? downloads;

  /// The Companion manager's host: told when the app hides and shows.
  final AppSyncHost? syncHost;

  /// Full Search tab controller (library + Soulseek search, multi-select).
  final SearchTabController? searchController;

  /// Persisted recent searches for the Search tab.
  final SearchHistoryStore? searchHistory;

  /// Periodic artwork & preview cache pruner (`_prune_caches_async`).
  final CachePruner? cachePruner;

  /// The first-run wizard; null when the install is set up.
  final OnboardingFlow? onboarding;

  @override
  State<MaiAnApp> createState() => _MaiAnAppState();
}

class _MaiAnAppState extends State<MaiAnApp> with WidgetsBindingObserver {
  final _iphone = defaultTargetPlatform == TargetPlatform.iOS;
  Brightness get _platformBrightness =>
      WidgetsBinding.instance.platformDispatcher.platformBrightness;
  late Brightness _deviceBrightness;

  @override
  void didChangePlatformBrightness() {
    if (_deviceBrightness == _platformBrightness) return;
    _deviceBrightness = _platformBrightness;
    if (widget.config.config.themeBrightness == null) setState(() {});
  }

  late final AppVisibility _visibility;
  StreamSubscription<NotificationAction>? _notifications;
  final _router = NotificationRouter();
  final _keyboardGuard = KeyboardGuard();

  @override
  void initState() {
    super.initState();
    if (_iphone) {
      _deviceBrightness = _platformBrightness;
      WidgetsBinding.instance.addObserver(this);
    }
    // Flet's _on_lifecycle: hide/pause = background, resume = foreground.
    // Flutter stops drawing by itself; the player stops its position ticker
    // and saves where it is.
    // Not when Stay reachable started the app with no screen.
    ProgressNotifier.appInForeground =
        !(widget.syncHost?.inBackground ?? false);
    // iOS: not at launch, but when a download, transfer or analysis first
    // shows progress (Android asks in _requestPermissions).
    if (Platform.isIOS) {
      ProgressNotifier.askPermission = () async {
        final status = await MaianNative.requestNotificationPermission();
        await AppNotifications.instance.check();
        return status;
      };
    }
    _visibility = AppVisibility(
      visible: ProgressNotifier.appInForeground,
      onHidden: () {
        ProgressNotifier.appInForeground = false;
        // D5: no linger. The session decides when this counts as leaving.
        widget.searchController?.soulseek?.appHidden();
        widget.player.value?.setForeground(false);
        widget.assistant?.handleAppBackground();
        if (widget.syncHost case final h?) {
          h.inBackground = true;
          h.manager.handleAppBackground();
        }
      },
      onResume: () {
        // A switch in the background may have missed the brightness event.
        if (_iphone) didChangePlatformBrightness();
        if (Platform.isIOS) unawaited(AppNotifications.instance.check());
      },
      onShown: () {
        ProgressNotifier.appInForeground = true;
        unawaited(AppNotifications.instance.check());
        unawaited(widget.searchController?.soulseek?.appShown());
        widget.player.value?.setForeground(true);
        widget.assistant?.handleAppResume();
        // Pick up listens that finished while in the background.
        widget.ledger?.schedule(Duration.zero);
        widget.settings.songFacts?.schedule();
        unawaited(widget.cachePruner?.pruneIfDue());
        // Re-checks a link that may have died while hidden, or re-probes
        // and restarts discovery, and offers transfers queued meanwhile.
        if (widget.syncHost case final h?) {
          h.inBackground = false;
          h.manager.handleAppResume();
          // Friends: what waited for this moment (an acceptance, a
          // request) goes now, not at the next five-minute round.
          unawaited(h.manager.friends?.resumed());
        }
      },
    );
    // Notification taps: routed to the screen they name (main.py
    // `_on_notification_navigate`); a cold-start tap is drained once.
    _router
      ..register('playlist-undo', (token) {
        unawaited(
          widget.browse.playlistUndo?.restore(
            token,
            widget.browse.restoreToPlaylist,
          ),
        );
      })
      ..register(kOpenApp, Notices.openApp)
      ..register('run', Notices.run);
    _notifications = MaianNative.notificationActions.listen((a) {
      if (a.job == 'navigate') _router.route(a.action);
    });
    MaianNative.takeNotificationRoutes().then((routes) {
      if (mounted) routes.forEach(_router.route);
    });
  }

  @override
  void dispose() {
    if (_iphone) WidgetsBinding.instance.removeObserver(this);
    _visibility.dispose();
    _notifications?.cancel();
    widget.ledger?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.config,
      builder: (context, _) {
        final config = widget.config.config;
        final brightness =
            config.themeBrightness ??
            (_iphone
                ? _deviceBrightness
                : MediaQuery.platformBrightnessOf(context));
        ThemeData theme(Brightness value) => Tokens.theme(
          brightness: value,
          accentColor: config.accent ?? Tokens.accent,
          categoryStyle: config.libraryTabs.categoryStyle,
        );
        return MaterialApp(
          title: 'Mai An Lab',
          scrollBehavior: const _PhoneScrollBehavior(),
          debugShowCheckedModeBanner: false,
          navigatorKey: _navigator,
          navigatorObservers: [_keyboardGuard],
          theme: theme(_iphone ? brightness : Brightness.dark),
          builder: (context, child) {
            final glass = GlassScope(
              opacity: config.glassOpacity,
              child: child ?? const SizedBox.shrink(),
            );
            // Also cover pushed pages above the shell's status bar region.
            if (!_iphone) return glass;
            final reduceMotion = MediaQuery.disableAnimationsOf(context);
            return AnnotatedRegion<SystemUiOverlayStyle>(
              value: brightness == Brightness.light
                  ? SystemUiOverlayStyle.dark
                  : SystemUiOverlayStyle.light,
              // Suppress the Pixel stretch with Reduce Motion. Keep the
              // scrollables mounted when the setting changes mid-page.
              child: NotificationListener<OverscrollIndicatorNotification>(
                onNotification: (notification) {
                  if (reduceMotion) {
                    notification.disallowIndicator();
                  }
                  return false;
                },
                child: glass,
              ),
            );
          },
          home: AppShell(
            // Keep the existing Search-only override on other platforms.
            searchTheme: !_iphone && brightness == Brightness.light
                ? theme(brightness)
                : null,
            library: widget.library,
            browse: widget.browse,
            landing: widget.landing,
            assistant: widget.assistant,
            showJarvis: config.showJarvis,
            player: widget.player,
            haptics: widget.haptics,
            startTab: widget.startTab,
            settings: widget.settings,
            router: _router,
            downloads: widget.downloads,
            searchController: widget.searchController,
            searchHistory: widget.searchHistory,
            onboarding: widget.onboarding,
            askMusicAccess: Platform.isAndroid,
          ),
        );
      },
    );
  }
}

/// A Mac copy's background time on iOS: a finite job of its own.
class _FiniteCopyGrant implements CopyGrant {
  _FiniteCopyGrant(this.job);
  final FiniteJob job;

  @override
  void progress(int done, int total, String detail) =>
      job.progress(done, total, detail);

  @override
  Future<void> end({required bool success}) => job.end(success: success);
}

// D1: share Pixel list physics, fling tracking and overscroll decoration.
// Keep the actual theme platform for controls and Cupertino swipe-back.
class _PhoneScrollBehavior extends MaterialScrollBehavior {
  const _PhoneScrollBehavior();

  @override
  TargetPlatform getPlatform(BuildContext context) {
    final platform = super.getPlatform(context);
    return platform == TargetPlatform.iOS ? TargetPlatform.android : platform;
  }
}

/// The one card for Soulseek songs being filed into the library (H1):
/// converted, tagged and moved. Several at once share it; it ends with the
/// last of them.
final _soulseekFiling = _FilingCard();

class _FilingCard {
  ProgressNotifier? _card;
  final _running = <_Filing>[];
  int _filed = 0;
  final _notes = <String>[];

  _Filing start(String name, void Function() cancel) {
    final f = _Filing(this, name, cancel);
    _running.add(f);
    _card ??= ProgressNotifier(
      'soulseek-filing',
      'Filing Soulseek downloads',
      onCancel: () {
        for (final r in _running.toList()) {
          r.cancel();
        }
      },
      onTimeout: () {
        for (final r in _running.toList()) {
          r.cancel();
        }
      },
      look: const ProgressLook(
        kind: 'download',
        from: ProgressEnd.soulseek,
        to: ProgressEnd.phone,
      ),
    );
    return f;
  }

  void _show(_Filing f) {
    final card = _card;
    if (card == null) return;
    final more = _running.length > 1 ? ' · ${_running.length - 1} more' : '';
    final title = _running.length > 1
        ? 'Filing ${_running.length} Soulseek downloads'
        : 'Filing a Soulseek download';
    final text = '${f.name}$more · ${f.detail}';
    final p = f.percent;
    if (p == null) {
      card.stage(text, title: title);
    } else {
      card.update(p, 100, text, title: title);
    }
  }

  void _end(_Filing f, String note) {
    _running.remove(f);
    _filed++;
    if (note.isNotEmpty) _notes.add(note);
    if (_running.isNotEmpty) return _show(_running.last);
    final card = _card;
    _card = null;
    final n = _filed;
    final notes = _notes.join(' ');
    _filed = 0;
    _notes.clear();
    card?.finish(
      notes.isNotEmpty
          ? notes
          : n > 1
          ? '$n songs filed into your library.'
          : '',
      n > 0 ? ('Open', 'library:') : null,
    );
  }
}

class _Filing {
  _Filing(this._owner, this.name, this.cancel);
  final _FilingCard _owner;
  final String name;
  final void Function() cancel;
  String detail = 'Starting…';
  int? percent;

  void stage(String text) {
    detail = text;
    percent = null;
    _owner._show(this);
  }

  void update(int done, int total, String text) {
    detail = text;
    percent = total > 0 ? (done * 100 ~/ total) : null;
    _owner._show(this);
  }

  void finish(String note) => _owner._end(this, note);
}
