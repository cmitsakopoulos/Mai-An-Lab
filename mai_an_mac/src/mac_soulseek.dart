import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/host_vpn.dart';
import 'package:mai_an_core/soulseek.dart';
import 'package:mai_an_core/soulseek_shares.dart';
import 'package:mai_an_core/sources/source_config.dart';
import 'package:path/path.dart' as p;

import 'addressed_download_runner.dart';
import 'host_engine_package.dart';
import 'host_soulseek_engine.dart';

Future<List<ShareEntry>> hostShares(Directory directory) async {
  final root = directory.absolute.path;
  if (await FileSystemEntity.type(root, followLinks: false) !=
      FileSystemEntityType.directory)
    return [];
  final files = <ShareEntry>[];
  await for (final file in directory.absolute.list(
    recursive: true,
    followLinks: false,
  )) {
    if (file is! File ||
        !kShareExtensions.contains(p.extension(file.path).toLowerCase()))
      continue;
    final virtual = virtualPathFor(root, file.path);
    if (virtual == null) continue;
    final size = await file.length();
    if (size > 0)
      files.add(ShareEntry(virtualPath: virtual, path: file.path, size: size));
    if (files.length >= kMaxSharedFiles) break;
  }
  return files;
}

/// The Companion's one Soulseek session (5.2 F8, D25): the phone's
/// session, policy and all, over the host engine. Jobs use it now; the
/// Mac's own search (F9) and the kill switches (F10) build on it.
///
/// One engine process per login; its downloads land in a private folder
/// under the library ([scratch]) that goes with the process.
class MacSoulseek {
  MacSoulseek({
    required this.package,
    required this.minimumVersion,
    required this.rememberVersion,
    required this.musicRoot,
    required this.storePath,
    this.onAlert,
    this.serverHost = 'server.slsknet.org',
    HostVpnGuard Function()? newGuard,
    Future<HostEngineLink> Function(Directory downloads)? launch,
    Future<EngineIdentity> Function()? identity,
    Duration reconnectFloor = const Duration(seconds: 30),
    this.idle = const Duration(minutes: 5),
  }) : _launch = launch {
    platform = HostSoulseekPlatform(
      identity: identity ?? _identity,
      newGuard: newGuard,
      onAlert: onAlert,
    );
    session = SoulseekSession(
      platform: platform,
      config: () => _login,
      engineFor: (_) => HostSoulseekEngine(
        launch: _start,
        guard: () => platform.guard,
        serverHost: serverHost,
      ),
      setup: _setup,
      store: SoulseekStore(storePath),
      reconnectFloor: reconnectFloor,
    );
  }

  final HostEnginePackage package;
  final int Function() minimumVersion;
  final void Function(int) rememberVersion;

  /// The library folder: the share is `Soulseek Share` under it, and the
  /// engine's private download folder sits inside it (same volume, so
  /// filing a download is a rename).
  final String Function() musicRoot;
  final String? storePath;
  final void Function(String title, String content)? onAlert;
  final String? serverHost;
  final Future<HostEngineLink> Function(Directory downloads)? _launch;

  /// How long the page may leave Soulseek untouched (no search, no
  /// Soulseek call) before this Mac logs out (D21: online only while
  /// working). Jobs and *Stay online* keep it.
  final Duration idle;
  Timer? _idleTimer;

  late final HostSoulseekPlatform platform;
  late final SoulseekSession session;

  SoulseekConfig _login = const SoulseekConfig();
  ({String binary, int version})? _verified;

  /// Whether [path] is a file an engine of this Companion wrote: remote
  /// names are the peer's, so nothing outside its folders is trusted.
  Future<bool> wrote(String path) async {
    final String file;
    try {
      file = await File(path).resolveSymbolicLinks();
    } on FileSystemException {
      return false;
    }
    for (final dir in _scratches) {
      if (p.isWithin(await dir.resolveSymbolicLinks(), file)) return true;
    }
    return false;
  }

  String get shareFolder => defaultShareFolder(musicRoot());

  /// The account for the next login. A different account than the one
  /// online logs that one out first (one account, one login: D22).
  Future<void> useLogin(Map<String, Object?> login) async {
    final next = SoulseekConfig(
      enabled: true,
      username: '${login['username'] ?? ''}',
      password: '${login['password'] ?? ''}',
      listenPort: (login['listen_port'] as num?)?.toInt() ?? 0,
      uploadSlotsWifi: (login['upload_slots_wifi'] as num?)?.toInt() ?? 3,
      uploadSlotsCellular:
          (login['upload_slots_cellular'] as num?)?.toInt() ?? 1,
    );
    if (session.phase != SoulseekPhase.offline &&
        next.username.trim() != _login.username.trim()) {
      await session.goOffline(OfflineReason.user);
    }
    _login = next;
  }

  Future<EngineIdentity> _identity() async {
    if (!await File(p.join(package.directory.path, 'manifest.json')).exists())
      return EngineIdentity.none;
    try {
      final v = _verified = await package.verify(
        minimumVersion: minimumVersion(),
      );
      rememberVersion(v.version);
      return const EngineIdentity(installed: true, trusted: true);
    } on DownloadFailure {
      return const EngineIdentity(installed: true, trusted: false);
    }
  }

  Future<HostEngineLink> _start() async {
    final root = Directory(musicRoot()).absolute;
    await root.create(recursive: true);
    final dir = await root.createTemp('.maian-peer-');
    _scratches.add(dir);
    return _launch?.call(dir) ?? _startProcess(dir);
  }

  /// Every engine folder not yet removed: a session that ends under a job
  /// (VPN, kicked) leaves its files for the job's own clean-up.
  final _scratches = <Directory>{};

  Future<void> _sweep() async {
    if (session.phase != SoulseekPhase.offline) return;
    for (final dir in [..._scratches]) {
      _scratches.remove(dir);
      if (await dir.exists()) await dir.delete(recursive: true);
    }
  }

  Future<HostEngineLink> _startProcess(Directory dir) {
    final v = _verified;
    if (v == null) {
      throw SoulseekEngineException('The Soulseek engine was not checked.');
    }
    return ProcessEngineLink.start(v.binary, dir, v.version);
  }

  Future<EngineSetup> _setup(SoulseekConfig cfg) async {
    final files = await hostShares(Directory(shareFolder));
    return EngineSetup(
      shareParts: shareParts(shareFolder, files),
      uploadSlotsWifi: cfg.uploadSlotsWifi,
      uploadSlotsCellular: cfg.uploadSlotsCellular,
      clientVersion: cfg.clientVersion,
    );
  }

  /// Gets one file and returns where the engine wrote it: online first if
  /// needed, then until it completes, fails or the session ends. Throws a
  /// [DownloadFailure] with the session's own words.
  Future<String> fetch(
    String username,
    SoulseekFile file, {
    required void Function(int bytes) progress,
    required Future<void> stopped,
  }) async {
    try {
      // A job never logs in after a kick: only a Resume does (D24).
      await session.download(username, file, resume: false);
    } on SoulseekBlockedException catch (e) {
      throw DownloadFailure(switch (e.block) {
        SoulseekBlock.noVpn => 'vpnRequired',
        SoulseekBlock.kicked => 'kicked',
        SoulseekBlock.inUseElsewhere => 'inUseElsewhere',
        _ => 'soulseek',
      }, e.message);
    }
    final id = '$username|${file.filename}';
    final t = session.transfers.firstWhere((t) => t.id == id);
    final done = Completer<String>();
    void check() {
      if (done.isCompleted) return;
      if (t.bytes >= 0) progress(t.bytes);
      switch (t.state) {
        case TransferState.completed when t.localPath != null:
          done.complete(t.localPath!);
        case TransferState.failed:
          done.completeError(
            DownloadFailure(
              'peer',
              t.message ?? 'The peer stopped the download.',
            ),
          );
        case TransferState.cancelled:
          done.completeError(
            const DownloadFailure('stopped', 'Download stopped.'),
          );
        case TransferState.paused:
          done.completeError(
            DownloadFailure(switch (session.lastOffline) {
              OfflineReason.kicked => 'kicked',
              OfflineReason.tookOver => 'tookOver',
              OfflineReason.computerAway => 'computerAway',
              _ => 'sessionEnded',
            }, session.note ?? 'Soulseek went offline.'),
          );
        default:
      }
    }

    session.addListener(check);
    unawaited(
      stopped.then((_) {
        if (!done.isCompleted) session.cancel(t);
        check();
      }),
    );
    check();
    try {
      return await done.future;
    } finally {
      session.removeListener(check);
    }
  }

  /// The page used Soulseek: restart the idle clock.
  void touch() {
    _idleTimer?.cancel();
    _idleTimer = Timer(idle, () {
      _idleTimer = null;
      unawaited(_idleOut());
    });
  }

  Future<void> _idleOut() async {
    if (session.phase == SoulseekPhase.offline) return _sweep();
    if (session.stayOnline || _busy) return;
    await session.goOffline(OfflineReason.idle);
    await _sweep();
  }

  /// What this Mac shares, as the engine would be told.
  Future<List<ShareEntry>> shareFiles() => hostShares(Directory(shareFolder));

  /// A job is running or a transfer is under way.
  bool get _busy => _jobs > 0 || session.activeCount + session.waitingCount > 0;
  int _jobs = 0;

  /// A job started: the session stays up between its files.
  void jobStarted() => _jobs++;

  /// The Companion's window closed (D21): log out unless a job is running
  /// or Stay online is on.
  Future<void> windowClosed() async {
    if (session.phase == SoulseekPhase.offline) return;
    if (session.stayOnline || _busy) return;
    _idleTimer?.cancel();
    _idleTimer = null;
    await session.goOffline(OfflineReason.windowClosed);
    await _sweep();
  }

  /// The Mac slept, locked or switched user (D21): log out, pausing any
  /// job loudly (it resumes from its row). Stay online keeps it through a
  /// lock or a switch, never through sleep: the network goes anyway.
  Future<void> computerAway({required bool sleeping}) async {
    if (session.phase == SoulseekPhase.offline) return;
    if (session.stayOnline && !sleeping) return;
    _idleTimer?.cancel();
    _idleTimer = null;
    await session.goOffline(OfflineReason.computerAway);
  }

  /// A job ended: forget its finished rows, and log out unless something
  /// else still needs the session (D21: online only while working).
  Future<void> jobDone() async {
    if (_jobs > 0) _jobs--;
    session.clearFinished();
    // The page is still searching: its idle clock logs out.
    if (_idleTimer != null) return;
    await _idleOut();
  }

  Future<void> close() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    await session.goOffline(OfflineReason.appClosed);
    session.dispose();
    await _sweep();
  }
}
