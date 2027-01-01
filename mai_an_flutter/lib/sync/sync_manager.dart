import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mai_an_core/catalogue.dart'
    show
        KeepFrom,
        KeepRule,
        DeviceRecord,
        DeviceRole,
        FillWhy,
        FormatProfile,
        KeepLook,
        KeepMode,
        LinkPace,
        SongCopy,
        StreamDevice,
        StreamFailed,
        StreamNotNow,
        StreamQuality,
        StreamSmaller,
        SwapWant,
        kFileAway,
        parseDeviceKeepFormat;

import '../data/library_repository.dart' show LibraryRepository;
import '../core/progress_notify.dart';
import '../downloads/household_downloads.dart';
import '../library/grey_actions.dart' show sizeLabel;
import '../stream/streamer.dart' show SongStreamer;
import 'app_update.dart';
import 'update_check.dart';
import 'background_uploads.dart';
import 'coming.dart';
import 'companion_client.dart';
import 'friends_phone.dart';
import 'party_phone.dart';
import 'household_login_bridge.dart';
import 'companion_library.dart';
import 'keep_here.dart';
import '../network/graph_memory.dart';
import 'joining.dart';
import 'known_computers.dart';
import 'library_sync.dart';
import 'problem_reports.dart';
import 'discovery.dart';
import 'file_range_rpc.dart' show FileRangeService;
import 'link_cost.dart';
import 'p2p_link.dart'
    show
        P2pError,
        P2pPairCode,
        RelayTip,
        p2pDialLine,
        p2pReach,
        p2pRelayTip,
        p2pRelayed;
import 'reachability.dart';
import 'server_setup.dart';
import 'remote_link.dart';
import 'dsp_offload.dart';
import 'now_share.dart';
import 'queue_share.dart';
import 'live_link.dart';
import 'rpc.dart';
import '../network/ride_through.dart' show rebaseCompanionUrl;

part 'sync_paths.dart';

/// utils/sync/manager.py: the phone's Companion & Sync coordinator.
/// Discovery (beacons, the USB tunnel and the saved address), PIN pairing,
/// the heartbeat, the idle auto-off, transfers offered by the Mac and the
/// fill that keeps songs on this phone. The dialogs and snackbars are the host's
/// ([SyncHost]), so this runs and is tested without widgets.

const _probeInterval = Duration(seconds: 4);
const _heartbeatInterval = Duration(seconds: 15);

/// In the background the heartbeat stands down (battery), but a transfer
/// sent from the Mac right after the phone is pocketed should still be
/// noticed: one cheap poll this often, until the idle auto-off.
const _bgTransferPoll = Duration(seconds: 60);

/// Missed heartbeats before the link is declared down: one miss is common
/// on Wi-Fi power-save wakeups; two in a row (~30 s) is a gone Mac.
const _missesBeforeDrop = 2;

/// The same while the live socket is up. Both ends ping it, and dart:io
/// closes it after one unanswered ping, so it is the better witness: a
/// phone waking from sleep loses a REST ping or two to a radio still
/// coming up, and dropping the session for that cut the Mac's remote off.
const _missesBeforeDropLive = 4;

/// How long a ping through the remote tunnel may take. A tunnel that just
/// started is still finding its path (relay, then hole punching): the LAN
/// timeout failed it every time, and each failure cost a probe round.
const _tunnelPingTimeout = Duration(seconds: 6);

/// While connected over the remote link, how often the phone checks
/// whether the Mac answers on the Wi-Fi it is on (home again): the
/// direct path is faster, free and needs no relay.
const _homeCheckEvery = Duration(seconds: 60);

const _loopback = {'127.0.0.1', '::1', 'localhost'};

/// Idle auto-off: in the background, with nothing playing or moving and no
/// use for this long, discovery, probing and heartbeats stop. Opening the
/// app brings them back (5.3 C1).
const idleTimeout = Duration(minutes: 15);

/// Transfers handed to the download queue keep the link up, but a job the
/// queue dropped without reporting must not keep it up forever.
const _inFlightGrace = Duration(hours: 1);

/// How long Find Mac waits for a query reply before sweeping.
const _findQueryWait = Duration(seconds: 3);

/// Failed downloads of one transfer before auto-accept leaves it to the
/// dialog.
const _autoAcceptMaxFailures = 2;

/// `transfer_quality_label`: the format profile the Mac encodes to (from the
/// shared C6 format table), or for "original" the source file's format
/// (FLAC, MP3…).
String transferQualityLabel(Map<String, Object?> t) =>
    FormatProfile.transferLabelFor(
      _pyStr(t['quality'], 'original'),
      sourceExtension: _pyStr(t['extension'], ''),
      originalFallback: 'ORIGINAL',
    );

/// Python's `str(x or default)`.
String _pyStr(Object? v, String fallback) {
  if (v == null || v == '' || v == false || v == 0) return fallback;
  return '$v';
}

String _plural(int n, String noun) => '$n $noun${n != 1 ? 's' : ''}';

// errno values: Darwin, then Linux/Android.
const _refused = {61, 111};
const _unreachable = {65, 51, 113, 101};

bool get _iphone => defaultTargetPlatform == TargetPlatform.iOS;

/// What joins the phone and the computer when the network won't. A cable
/// alone carries nothing on an iPhone.
String get _ownLink => _iphone
    ? "your phone's Personal Hotspot"
    : "your phone's hotspot or a USB cable";

/// `_explain_connect_error`: why host:port didn't answer, in terms the user
/// can act on. Refused: the Mac is reachable and its server is off. Silence:
/// the network (or the Mac being away) is in the way.
String explainConnectError(Object ex, String host, int port) {
  final code = ex is SocketException ? ex.osError?.errorCode : null;
  if (code != null && _refused.contains(code)) {
    return '$host is reachable, but nothing answers on port $port. Turn on '
        'Companion Server on the computer, or check the port it shows.';
  }
  if (ex is TimeoutException || (code != null && _unreachable.contains(code))) {
    return 'No answer from $host. Either the computer is asleep or on another '
        'network, or this network keeps devices apart (office, campus, hotel '
        'and guest Wi-Fi often do). Then only $_ownLink will work.';
  }
  if (ex is CompanionHttpError || ex is _NotACompanion) {
    return "Something answered at $host:$port, but it isn't the Mai-An "
        'Companion Server.';
  }
  return 'Could not reach $host:$port ($ex).';
}

class _NotACompanion implements Exception {
  const _NotACompanion();
  @override
  String toString() => 'not a companion server';
}

String? _deviceName;

/// `device_name`: this phone's model ("Pixel 9 Pro"), which the Mac shows
/// as "Send to Pixel 9 Pro".
Future<String> deviceName() async {
  if (_deviceName case final n?) return n;
  var name = '';
  try {
    if (Platform.isIOS) {
      name =
          await const MethodChannel(
            'mai_an/app',
          ).invokeMethod<String>('deviceModel') ??
          '';
    } else if (Platform.isAndroid) {
      final r = await Process.run('getprop', [
        'ro.product.model',
      ]).timeout(const Duration(seconds: 2));
      name = (r.stdout as String).trim();
    }
  } catch (_) {}
  return _deviceName = name.isEmpty ? CompanionClient.defaultDeviceName : name;
}

/// Snackbar icons the manager asks for (Flet's ft.Icons in manager.py,
/// send.py and sync_hub.py).
enum SyncIcon {
  linkOff,
  check,
  download,
  error,
  upload,
  sync,
  wifiOff,
  radar,
  stop,
}

/// The download queue's side of transfers (queue_controller.py
/// `enqueue_many`). The port's queue arrives with phase 4d.
abstract class TransferQueue {
  void enqueueMany(
    List<Map<String, Object?>> items, {
    String qualityTier = 'mp3',
  });
}

/// What the manager needs from the app.
abstract class SyncHost {
  Object? pref(String key);
  Future<void> savePref(String key, Object? value);
  bool get inBackground;
  void snack(String text, {SyncIcon? icon, bool red = false});

  /// Show [prompt]; when it goes away (paired, Not now, dismissed) the UI
  /// calls [CompanionSyncManager.pinPromptClosed].
  void showPinPrompt(PinPrompt prompt);
  void dismissPinPrompt(PinPrompt prompt);

  /// Show [prompt]; the UI calls [CompanionSyncManager.transferPromptClosed]
  /// when it goes away.
  void showTransferPrompt(TransferPrompt prompt);
  void dismissTransferPrompt(TransferPrompt prompt);

  TransferQueue? get queue;
}

/// The PIN dialog's contents and its Connect action.
class PinPrompt {
  PinPrompt._(
    this._manager,
    this.name,
    this.host,
    this.port, {
    this.server = false,
  });
  final CompanionSyncManager _manager;
  final String name, host;
  final int port;

  /// A server: nobody sees its Settings.
  final bool server;
  bool paired = false;

  /// "USB" for the tunnel, else the address.
  String get via => _loopback.contains(host) ? 'USB' : host;

  /// Connect: null on success (the prompt is dismissed), else the error to
  /// show under the field.
  Future<String?> submit(String pin) => _manager._pairWithPin(this, pin);
}

/// When songs kept on this phone come ([CompanionSyncManager.keepSongs],
/// 5.3 H4): now (Wi-Fi, the cable, or the setting says always), once a free
/// path comes, or once a device that has them is in reach.
enum KeepWhen { now, freePath, inReach }

/// The transfer dialog's contents and its actions.
class TransferPrompt {
  TransferPrompt._(this._manager, this.macName, this.transfers);
  final CompanionSyncManager _manager;
  final String macName;
  final List<Map<String, Object?>> transfers;

  /// "3 tracks · AAC VBR · acoustic features included".
  String get summary {
    final count = transfers.length;
    final labels = {for (final t in transfers) transferQualityLabel(t)}.toList()
      ..sort();
    final withDsp = transfers.where((t) => _truthy(t['dsp_features'])).length;
    var s = '${_plural(count, 'track')} · ${labels.join(', ')}';
    if (withDsp > 0) {
      s += withDsp == count
          ? ' · acoustic features included'
          : ' · features for $withDsp';
    }
    final notes = transfers
        .map((t) => t['conversion_note'])
        .whereType<String>()
        .toSet();
    if (notes.isNotEmpty) s += '\n${notes.join('\n')}';
    return s;
  }

  /// What downloading them costs on the path the phone is on now, or null
  /// when it's free (USB, home network): "About 120 MB, through a relay."
  String? get cost {
    final c = _manager.linkCost;
    return c == null || !c.costly ? null : c.notice(transfersSize(transfers));
  }

  /// Download: hand them to the queue.
  void download() {
    _manager.host.dismissTransferPrompt(this);
    _manager.transferPromptClosed(this);
    final n = _manager.downloadTransfers(transfers);
    if (n == 0 && !_manager.isConnected) {
      // The link went while the dialog was open: they wait on the Mac and
      // are offered again once it's back.
      _manager._forgetPrompted(transfers);
      _manager.host.snack(
        'Lost the connection to $macName. The tracks wait there and are '
        'offered again when it reconnects.',
        icon: SyncIcon.linkOff,
      );
      return;
    }
    _manager.host.snack(
      'Queued ${_plural(n, 'track')} in Download Dock',
      icon: SyncIcon.check,
    );
  }
}

bool _truthy(Object? v) =>
    v != null &&
    v != false &&
    v != 0 &&
    v != '' &&
    !(v is Map && v.isEmpty) &&
    !(v is List && v.isEmpty);

typedef ClientFactory =
    CompanionClient Function(
      String host,
      int port,
      String? token,
      String deviceName,
    );

/// A computer's reply to a ping, and the client (address and key) it was
/// given to.
typedef ComputerAnswer = ({CompanionClient client, Map<String, Object?> info});

/// A Python asyncio.Lock: [locked] lets a background attempt step aside.
class _Mutex {
  Completer<void>? _held;
  bool get locked => _held != null;
  Future<T> run<T>(Future<T> Function() body) async {
    while (_held != null) {
      await _held!.future;
    }
    final c = _held = Completer<void>();
    try {
      return await body();
    } finally {
      _held = null;
      c.complete();
    }
  }
}

class CompanionSyncManager extends ChangeNotifier {
  CompanionSyncManager(
    this.host, {
    ClientFactory? clientFactory,
    BackgroundUploads? uploads,
    BeaconListener Function(DeviceFound onFound)? listenerFactory,
    Future<String> Function()? localIp,
    Future<String?> Function(String? defaultIface)? hotspotIp,
    Future<List<String>> Function(String ip, int port)? sweep,
    Future<String> Function()? deviceName,
    Stopwatch? clock,
    this.usbPort = defaultCompanionPort,
    ValueListenable<int?>? cablePort,
    List<Duration>? liveBackoff,
  }) : _uploads = uploads ?? BackgroundUploads(),
       _liveBackoff = liveBackoff,
       _cablePort = cablePort,
       _newClient =
           clientFactory ??
           ((h, p, t, n) =>
               CompanionClient(h, port: p, authToken: t, deviceName: n)),
       _listenerFactory = listenerFactory,
       _localIp = localIp ?? resolveLocalIp,
       _hotspotIp = hotspotIp ?? resolveHotspotIp,
       _sweep = sweep ?? sweepSubnet,
       _deviceNameOf = deviceName ?? _defaultDeviceName,
       _clock = clock ?? (Stopwatch()..start()) {
    _enabled = host.pref('companion_sync_enabled') == true;
    _lastActivity = _clock.elapsed;
    _cableWas = cablePort?.value;
    _cablePort?.addListener(_cableChanged);
  }

  static Future<String> _defaultDeviceName() => deviceName();

  final SyncHost host;
  final ClientFactory _newClient;
  final BeaconListener Function(DeviceFound)? _listenerFactory;
  final Future<String> Function() _localIp;
  final Future<String?> Function(String?) _hotspotIp;
  final Future<List<String>> Function(String, int) _sweep;
  final Future<String> Function() _deviceNameOf;
  final Stopwatch _clock;

  /// Where `adb reverse` puts the Mac (tests move it off the real port).
  final int? usbPort;

  /// The USB cable link's loopback port while it is live (UsbCableLink:
  /// Android Open Accessory, no USB debugging), else null.
  final ValueListenable<int?>? _cablePort;
  int? _cableWas;

  /// Companion v3's live link: a WebSocket to a Mac whose ping says `live`,
  /// held while the app is in the foreground or playing. The Mac pokes it
  /// when something waits, so nothing sits until the next heartbeat.
  LiveLink? _live;
  String? _liveKey;

  /// While the phone moves to another path (the cable, Wi-Fi, the relay):
  /// the link over the old one, kept until the new one is up, so the Mac
  /// never sees the phone leave and its pages don't fail in between.
  LiveLink? _handoff;
  Timer? _handoffTimer;
  Completer<void>? _handoffDone;

  /// How long the old path's link waits for the new one at most.
  static const _handoffWait = Duration(seconds: 10);
  bool _macLive = false;
  final List<Duration>? _liveBackoff;
  final _pokes = <String>{};
  Timer? _pokeTimer;
  bool _shareAgain = false;

  /// Whether the player holds the media service: playing, or paused since
  /// and not yet released (the app sets it once the player exists). The
  /// link stays up in the background only then, or while [isReachable].
  bool Function()? isPlaying;

  /// Whether the song playing here comes from a computer: the link is what
  /// it plays through.
  bool Function()? isStreaming;

  /// Whether the songs playing come from a computer, in bursts: between two
  /// the link goes after [letGoAfterSong].
  bool Function()? inBursts;

  /// Told now and then while the app is out of sight with the link up, and
  /// when it goes there: songs still to come are fetched.
  void Function()? onOutOfSight;

  /// A handed-over queue plays on the computer while this phone is its remote.
  bool Function()? isControllingComputer;

  /// The computer is copying songs only this phone holds for its queue
  /// (MacCopyHold): the link stays in the background until they are there.
  bool Function()? isMacCopying;

  /// Whether the user chose Stay reachable (plan step A4: the Quick
  /// Settings tile): the link stays up in the background, as when playing,
  /// and never idles out.
  bool Function()? isReachable;

  /// The link journal (5.1 N0): each link event as it happens, for
  /// lib/network/phone_journal.dart. Watching only.
  void Function(String kind, Map<String, Object?> data)? onLinkEvent;

  void _journal(String kind, [Map<String, Object?> data = const {}]) =>
      onLinkEvent?.call(kind, data);

  /// How [c] is reached, in the journal's words.
  // The tunnel is on loopback too: ask about it first.
  String _viaKind(CompanionClient c) => viaRemote(c)
      ? 'remote'
      : _loopback.contains(c.host)
      ? 'cable'
      : 'wifi';

  /// How the active connection is carried: `'cable'`, `'wifi'`, `'remote'`,
  /// or `'none'` when disconnected.
  String get currentVia =>
      isConnected && client != null ? _viaKind(client!) : 'none';

  /// Stay reachable's switch and settings (Android; null elsewhere).
  Reachability? reachability;

  /// The live link to the Mac is up.
  bool get isLive =>
      debugLive ?? ((_live?.up ?? false) || (_handoff?.up ?? false));

  /// Stands in for the live socket in tests.
  @visibleForTesting
  bool? debugLive;

  /// The DSP offload; it may start on its own while the link is live.
  DspOffload? offload;

  /// Link protocol 2: phone-side RPC registry over the live link.
  late final RpcRegistry rpc = RpcRegistry(
    onMethodsChanged: (can) => _live?.sendCapabilities(can),
  );

  /// Audit log of mutating Mac RPC calls on this phone.
  RemoteAuditLog get auditLog => rpc.audit;
  set auditLog(RemoteAuditLog log) => rpc.audit = log;

  /// Now playing, shared with the Mac (and its remote control) while the
  /// live link is up. Set by the app once the player exists.
  NowShare? get nowShare => _nowShare;
  NowShare? _nowShare;
  set nowShare(NowShare? s) {
    _nowShare?.detach();
    if (_nowShare != null && s == null) {
      rpc.unregisterAll(NowShare.rpcMethodNames);
    }
    _nowShare = s
      ?..uploadArt = (key, bytes) async {
        final c = client;
        if (c != null && isConnected) await c.postNowArt(key, bytes);
      };
    s?.registerRpc(rpc);
    if (isLive) s?.attach((f) => _live?.send(f));
  }

  /// The play queue, shared with the Mac (and edited from it) while the
  /// live link is up. Set by the app once the player exists.
  QueueShare? get queueShare => _queueShare;
  QueueShare? _queueShare;
  set queueShare(QueueShare? s) {
    _queueShare?.detach();
    if (_queueShare != null && s == null) {
      rpc.unregisterAll(QueueShare.rpcMethodNames);
    }
    _queueShare = s;
    s?.registerRpc(rpc);
    if (isLive) s?.attach((f) => _live?.send(f));
  }

  /// The live link while it exists (tests).
  @visibleForTesting
  LiveLink? get liveLink => _live;

  bool _enabled = false;
  CompanionClient? client;
  BeaconListener? listener;
  Map<String, Object?>? discoveredServer;
  bool isConnected = false;

  /// Since when the link has been up; null while it's down.
  DateTime? connectedSince;
  String lastError = '';

  /// Actually looking for the Mac: on, awake, not connected, and in the
  /// foreground, playing or reachable. Otherwise nothing probes, so
  /// nothing claims to. Not for computers that said they sleep: those are
  /// only looked at now and then ([SyncPaths.lookAsleep]).
  bool get isSearching =>
      _enabled && !isAsleep && !isConnected && _attending && !_allSleep;

  /// What the last round of looking found, path by path, for the Sync
  /// screen: "No answer at 192.168.1.20 · remote link: connecting". Null
  /// while connected or before a round has finished.
  String? searchDetail;

  /// The path being tried right now ("the cable", "192.168.1.20", "the
  /// remote link"), or null between rounds.
  String? trying;

  /// Idle auto-off. [enabled] (the user's preference) survives it; a
  /// sleeping manager wakes on Find Mac, the switch, or the next launch.
  bool isAsleep = false;

  /// Asleep because the wake card's Disconnect was tapped (L4): opening
  /// the app brings the link back.
  late Duration _lastActivity;
  int _busy = 0;

  final _connectLock = _Mutex();
  int _misses = 0;
  PinPrompt? _pinPrompt;
  TransferPrompt? _transferPrompt;
  final _promptedTransferIds = <String>{};
  final _notifiedTransferIds = <String>{};
  Duration? _bgPolledAt;

  /// Handed to the download queue and not yet finished. Acked to the Mac
  /// only once the file is on disk, so a failed download stays queued there.
  final _inFlightIds = <String>{};
  final _unackedIds = <String>{};
  final _autoFailures = <String, int>{};

  final BackgroundUploads _uploads;
  int _playGeneration = 0;

  Future<void> keepForPlayback(
    CompanionClient c,
    List<String> paths,
    Future<Set<String>> Function(List<String>) known,
  ) async {
    if (!_uploads.available(c) || viaRemote(c)) return;
    final epoch = ++_playGeneration;
    final token = c.authToken;
    bool current() =>
        epoch == _playGeneration &&
        isConnected &&
        client?.authToken == token &&
        !viaRemote() &&
        heavy(automatic: true) == HeavyVerdict.go;
    try {
      await refreshLinkCost();
      if (!current()) return;
      final candidates = paths.where((p) => p.startsWith('/')).take(3).toList();
      final local = await known(candidates);
      await _uploads.keepAhead(c, candidates.where(local.contains), current);
    } catch (_) {
      // This is optional. Never turn a successful player command into an error.
    }
  }

  void endPlaybackUploads() {
    _playGeneration++;
    unawaited(_uploads.cancel(cacheOnly: true));
  }

  /// Bumped to end the probe and heartbeat loops (asyncio task.cancel).
  int _gen = 0;
  int? _probeGen, _heartbeatGen;

  /// The phone app build the Mac offers (its ping's `app_update`), or null.
  Map<String, Object?>? appUpdateOffer;

  /// Updates of this app from the Mac; null where there are none (desktop,
  /// most tests). Hears every ping's offer.
  AppUpdater? updater;

  /// GitHub's releases for [updater] (Android): the daily check, Check
  /// now, and the engine's first install.
  UpdateChecker? updateChecker;

  /// The Soulseek engine's updates (the ping's `engine_update`), which
  /// [updater] installs together with the app's.
  AppUpdater? get engineUpdater => updater?.engine;

  /// Problem reports waiting for the Mac; sent on the next ping.
  ProblemReporter? reporter;

  /// The Mac from anywhere (iroh); null where the library isn't packaged.
  RemoteLink? remote;

  /// Every computer this phone is paired with (5.0 C.4); the one in use is
  /// in the `companion_paired_*` prefs as before.
  late final KnownComputers known = KnownComputers(
    () => _pref(KnownComputers.pref),
    (v) => _savePref(KnownComputers.pref, v),
  );

  /// The Hub's graph as last seen, and its lens (5.3 hub polish).
  late final GraphMemory graphMemory = GraphMemory(_pref, _savePref);

  /// A preference of this phone, for what rides along with syncing.
  Object? readPref(String key) => _pref(key, null);
  Future<void> writePref(String key, Object value) => _savePref(key, value);

  /// What this phone keeps of the library (5.0 D.3, 5.2 C7).
  late final KeepHere keepHere = KeepHere(_pref, (key, value) async {
    await _savePref(key, value);
    _nowKept();
  });

  /// The songs on their way here, one by one.
  late final ComingSongs coming = ComingSongs()
    ..choose(marked: keepHere.keep, all: keepHere.choice == SyncChoice.mirror);

  void _nowKept() => coming.choose(
    marked: {...keepHere.keep, ..._ruled},
    all: keepHere.choice == SyncChoice.mirror,
  );

  /// The songs of the drive and the playlists kept here, as last read.
  Set<String> _ruled = const {};

  /// The songs to hold here under Songs I choose: those marked, and those of
  /// [KeepHere.rule] as they are now.
  Future<List<String>> keptSongs(LibraryRepository repo) async {
    final marked = keepHere.keep.toList(), rule = keepHere.rule;
    final all = rule.from == KeepFrom.all || rule.idle
        ? marked
        : await repo.ruledSongs(
            rule,
            marked,
            keepHere.sameAs?.folders ?? const [],
          );
    final ruled = {...all}..removeAll(marked);
    if (!setEquals(ruled, _ruled)) {
      _ruled = ruled;
      _nowKept();
    }
    return all;
  }

  /// What this phone holds (5.3): the songs chosen, every song, or those of
  /// [drive] too. Deletes nothing.
  Future<void> setKeepFrom(
    KeepFrom from, {
    ({String of, String name, List<String> folders})? drive,
    FormatProfile? format,
  }) async {
    await keepHere.setSame(from == KeepFrom.same ? drive : null);
    if (from == KeepFrom.all) {
      await setSyncChoice(SyncChoice.mirror);
    } else if (keepHere.mode == KeepMode.all) {
      await setSyncChoice(SyncChoice.independent);
    }
    if (format != null) await pickKeepFormat(format);
    _ruleChanged();
  }

  /// Keeps the playlists [uids] here, and no others: a song added to one
  /// later comes too.
  Future<void> keepPlaylists(Set<String> uids) async {
    await keepHere.setPlaylists(uids);
    _ruleChanged();
  }

  void _ruleChanged() {
    coming.pause(on: false);
    notifyListeners();
    unawaited(lookAgain());
    unawaited(fillKeep());
  }

  /// Why the song [uid] comes here by itself, so that removing it here would
  /// only bring it back; null when nothing but a download asks for it.
  String? comesByItself(String uid) => coming.all
      ? 'this phone keeps every song'
      : _ruled.contains(uid)
      ? 'a drive or playlist kept on this phone has it'
      : null;

  /// The songs held here by choice: what Free up space leaves.
  Set<String> get held => {...keepHere.keep, ..._ruled};

  /// What holding the songs [rule] names, in its format, comes to beside
  /// those held already. [folders]: of the drive it follows.
  Future<KeepLook?> lookAt(
    KeepRule rule, {
    List<String> folders = const [],
  }) async {
    final repo = librarySync?.repository();
    if (repo == null) return null;
    return repo.keepLook(
      (rule.from == KeepFrom.all ? KeepMode.all : KeepMode.picked).name,
      rule.from == KeepFrom.all
          ? const []
          : await repo.ruledSongs(rule, const [], folders),
      target: rule.format,
      formats: [rule.format],
    );
  }

  /// Brings the songs [rule] names as they are now, once; how many.
  Future<int> copyOnce(KeepRule rule, {List<String> folders = const []}) async {
    final repo = librarySync?.repository();
    if (repo == null) return 0;
    final uids = await repo.ruledSongs(rule, const [], folders);
    await keepSongs(uids, as: rule.format);
    unawaited(lookAgain());
    return uids.length;
  }

  /// Whether this is an iPhone: which qualities it can hold.
  bool get iphone => _iphone;

  /// The playlists that can be kept here.
  Future<List<({int id, String uid, String name, int songs})>>
  keepablePlaylists() async =>
      await librarySync?.repository()?.keepablePlaylists() ?? const [];

  /// Asks the computer for its drives again.
  Future<void> askPlaces() async {
    try {
      if (await client?.ping(timeout: const Duration(seconds: 3))
          case final info?) {
        _notePlaces(info);
        if (info.containsKey('lan_trusted')) {
          _lanTrusted = info['lan_trusted'] == true;
          _lanCanTrust = info['lan_can_trust'] == true;
        }
      }
    } catch (_) {
      // It says so itself with its next answer.
    }
  }

  /// Asks the computer about one of its drives; see [CompanionClient.drives].
  Future<Map<String, Object?>> askDrives(Map<String, Object?> body) async {
    final c = client;
    if (!isConnected || c == null) {
      throw StateError('Connect to the computer first');
    }
    final r = await c.drives(body);
    if (body['do'] == 'rule') _noteRule(body['key'], r);
    return r;
  }

  /// What a drive says of its rule, before the computer's next word.
  void _noteRule(Object? key, Map<String, Object?> facts) {
    final c = computerPlaces;
    if (c == null) return;
    final now = jsonEncode({
      'name': c.name,
      'places': [
        for (final p in c.places)
          p['key'] == key
              ? {
                  ...({...p}..remove('lists')),
                  ...({...facts}..remove('places')),
                }
              : p,
      ],
    });
    unawaited(_savePref(_placesPref, now).then((_) => notifyListeners()));
  }

  /// What this phone keeps (5.3 H2). Nothing is deleted: songs already
  /// here stay until Free up space removes those not marked. The missing
  /// ones come on Wi-Fi or the cable.
  Future<void> setSyncChoice(SyncChoice choice) async {
    if (choice == SyncChoice.automatic) {
      await keepHere.setAutomatic();
    } else {
      // Read first: it may still follow from the mode, as it did before.
      await keepHere.setFormat(keepHere.format);
      await keepHere.setMode(
        choice == SyncChoice.independent ? KeepMode.picked : KeepMode.all,
      );
    }
    coming.pause(on: false);
    await _publishKeepFormat(keepHere.format);
    unawaited(lookAgain());
    unawaited(fillKeep());
  }

  /// Picks the quality of new songs. The household's default is followed,
  /// whatever it becomes ([SyncChoice.automatic]); any other is this
  /// phone's own.
  Future<void> pickKeepFormat(FormatProfile f) async {
    if (f == keepHere.format) return;
    if (keepHere.fixed) throw StateError(KeepHere.fixedSays);
    if (f == keepHere.automaticFormat && keepHere.choice != SyncChoice.mirror) {
      return setSyncChoice(SyncChoice.automatic);
    }
    if (keepHere.automatic) await setSyncChoice(SyncChoice.independent);
    await setKeepFormat(f);
  }

  /// What this phone holds and what its choice comes to, as last looked at
  /// ([lookAgain]). Null until then.
  KeepLook? keepLook;
  Future<void>? _looking;
  bool _lookNext = false;

  /// Looks at [keepLook] again, and is done once it says how things were
  /// after this was asked.
  Future<void> lookAgain() {
    _lookNext = true;
    return _looking ??= _lookWhileAsked().whenComplete(() => _looking = null);
  }

  Future<void> _lookWhileAsked() async {
    try {
      while (_lookNext) {
        _lookNext = false;
        final repo = librarySync?.repository();
        if (repo == null) return;
        keepLook = await _look(repo);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('What this phone holds: $e');
    }
  }

  Future<KeepLook> _look(LibraryRepository repo) async => repo.keepLook(
    keepHere.mode.name,
    await keptSongs(repo),
    target: keepHere.format,
    formats: FormatProfile.keepable(iphone: _iphone),
  );

  /// Immutable, on or off: see [KeepHere.fixedFormat].
  Future<void> setFixed(bool on) async {
    await keepHere.setFixed(on);
    // Off, the household's default may be another by now.
    await _publishKeepFormat(keepHere.format);
    unawaited(lookAgain());
    if (!on) unawaited(fillKeep());
  }

  /// Whether larger files here give way to copies in the quality chosen.
  Future<void> setSwap(bool on) async {
    await keepHere.setSwap(on);
    notifyListeners();
    if (on) unawaited(fillKeep());
  }

  /// The quality this phone keeps songs in from now on (5.2 C7): written to
  /// its catalogue device record so it syncs across the household. Files
  /// here already stay as they are.
  Future<void> setKeepFormat(FormatProfile format) async {
    final clean = parseDeviceKeepFormat(format);
    // The one Automatic takes anyway: it stays Automatic.
    if (keepHere.automatic && clean == keepHere.format) return;
    await keepHere.setFormat(clean);
    await _publishKeepFormat(clean);
    unawaited(lookAgain());
    unawaited(fillKeep());
  }

  Future<void> _publishKeepFormat(FormatProfile clean) async {
    final repo = librarySync?.repository();
    if (repo != null && repo.writable) {
      try {
        await repo.setDeviceKeepFormat(clean.wire);
      } catch (e) {
        debugPrint('keep format: $e');
      }
      await refreshHousehold();
    }
    notifyListeners();
    final c = client;
    if (_macSyncs && c != null && librarySync != null) {
      unawaited(
        librarySync!
            .run(c, stop: () => !identical(client, c), keepFormat: clean)
            .then((_) => refreshHousehold()),
      );
    }
  }

  /// Trades household keys with [c] and brings the logins together (5.2
  /// F11). Quiet: a failure waits for the next round.
  Future<void> _meetLogins(CompanionClient c) async {
    final bridge = householdLogins;
    if (bridge == null || !identical(client, c)) return;
    try {
      await bridge.meet(c);
    } catch (e) {
      debugPrint('household key: ${e.runtimeType}');
      await bridge.reconcile();
    }
  }

  /// Songs out of reach in this call of [fillKeep]: not asked again until
  /// the next one, or until somebody asks for them.
  final _fillLater = <String>{};

  /// How many songs this call of [fillKeep] has fetched.
  int _fillDone = 0;

  /// How many it couldn't, for its notification.
  int _fillFailed = 0;

  /// A batch of songs came to this phone: how many, for the history. Set by
  /// main.
  void Function(int songs)? onFilled;

  /// Opens the Downloads page, from Devices & Sync. Set by the shell.
  void Function()? openDownloads;

  /// How often the library is read again while songs come: a long batch
  /// shouldn't be grey until its end.
  static const _fillShows = Duration(minutes: 1);
  final _fillShown = Stopwatch();

  /// The same for the swap ([_swapRound]).
  final _swapFailed = <String>{};
  bool _filling = false;
  bool _fillAgain = false;

  /// How many songs one round of [fillKeep] works through.
  @visibleForTesting
  static int fillBatch = 50;

  /// Brings what [keepHere] wants onto this phone (5.3 H3): the songs it
  /// lacks, then, under Mirror, those it holds only as kept copies clearly
  /// below the keep format or the best copy elsewhere. One loop on the
  /// stream path: what is whole in the cache is kept at once; the rest is
  /// streamed in the background from the best device in reach, one song
  /// at a time, only over a free path (Wi-Fi, the cable) unless the
  /// setting says always, and kept. A kept copy a better one replaced
  /// goes. Out of reach now: tried again next round. Returns how many were
  /// kept.
  Future<int> fillKeep() async {
    if (keepHere.mode == KeepMode.own || coming.paused || coming.full) {
      return 0;
    }
    _fillRetry?.cancel();
    final repo = librarySync?.repository();
    final st = streamer;
    if (repo == null || st == null) return 0;
    if (_filling) {
      _fillAgain = true;
      return 0;
    }
    _filling = true;
    var kept = 0;
    final later = _fillLater..clear();
    _fillDone = _fillFailed = 0;
    _fillShown
      ..reset()
      ..start();
    st.onFill = (uid, part) {
      coming.got(uid, part);
      _showFill();
    };
    try {
      do {
        _fillAgain = false;
        kept += await _fillRound(repo, st, later);
        if (kept > 0) unawaited(lookAgain());
        if (!_fillAgain) {
          _endFill();
          if (!coming.full) await _swapRound(repo, st, later);
        }
      } while (_fillAgain);
    } finally {
      _filling = false;
      _endFill();
    }
    // A song or two that a Mirror picks up by itself is no news.
    if (_fillDone > (coming.all ? 2 : 0)) onFilled?.call(_fillDone);
    if (kept > 0) {
      await librarySync?.onChanged?.call();
      coming.listed();
    }
    if (keepLook != null) unawaited(lookAgain());
    return kept;
  }

  /// The link dropped while songs came: they go on by themselves once it is
  /// back. This looks again for the time it comes back without anybody
  /// noticing it was gone.
  Timer? _fillRetry;
  static const _fillRetries = Duration(seconds: 30);

  /// One card for the whole call, however many rounds it takes.
  ProgressNotifier? _fillCard;

  void _endFill() {
    final ran = coming.running;
    coming.rest();
    if (ran) _transfersChanged();
    _fillCard?.finish(
      coming.full
          ? 'This phone is full. Make room, then tap Try again.'
          : [
              if (_fillDone > 0) 'Downloaded ${_plural(_fillDone, 'song')}',
              if (_fillFailed > 0)
                "${_plural(_fillFailed, 'song')} couldn't be downloaded",
            ].join(' · '),
    );
    _fillCard = null;
  }

  /// The notification goes on with the song under way, in hundredths of one.
  void _showFill() {
    if (!coming.running) return;
    final done = coming.done, total = coming.total;
    _fillCard?.update(
      ((done + (coming.part ?? 0)) * 100).round(),
      total * 100,
      '${done + 1} of ${_plural(total, 'song')}',
      eta: coming.eta,
    );
  }

  Future<int> _fillRound(
    LibraryRepository repo,
    SongStreamer st,
    Set<String> later,
  ) async {
    final picked = keepHere.picked;
    final root = Platform.isIOS ? null : await st.receiveDir?.call();
    final want = [
      for (final w in await repo.fillWanted(
        keepHere.mode.name,
        await keptSongs(repo),
        marked: keepHere.keep.toList(),
        target: keepHere.format.wire,
        picked: picked,
        // The files of an Immutable phone aren't swapped for others.
        keptPrefix: root == null || keepHere.fixed ? null : '$root/',
        limit: 1 << 30,
      ))
        if (!coming.failed.containsKey(w['uid']) && !later.contains(w['uid']))
          w,
    ];
    if (want.isEmpty) return 0;
    // Streamed whole already: kept from the cache, no device needed
    // (5.0 D2.8).
    final missing = [
      for (final w in want)
        if (w['why'] == FillWhy.missing.name) w['uid']! as String,
    ];
    final byFormat = <FormatProfile, List<String>>{};
    for (final uid in missing) {
      (byFormat[keepHere.formatOf(uid)] ??= []).add(uid);
    }
    final fromCache = {
      for (final e in byFormat.entries)
        ...await st.keep(e.value, format: e.key),
    };
    var kept = fromCache.length;
    coming.arrived(fromCache);
    if (!isConnected) return kept;
    await refreshLinkCost();
    if (heavy(automatic: true) != HeavyVerdict.go) return kept;
    final stream = [
      for (final w in want)
        if (!fromCache.contains(w['uid'])) w,
    ];
    final total = _fillDone + stream.length;
    // What comes over the link shows as it comes (5.3 H4): Download on this
    // phone is what Download was, and a Mirror filling is no secret.
    var streamed = 0, tried = 0;
    _fillCancelled = false;
    for (final w in stream) {
      final uid = w['uid']! as String;
      if (tried >= fillBatch) {
        // More are waiting: which ones is asked again first.
        _fillAgain = true;
        break;
      }
      if (_fillCancelled ||
          coming.paused ||
          !isConnected ||
          keepHere.mode == KeepMode.own) {
        break;
      }
      // Cancelled since the round began.
      if (!coming.wants(uid)) continue;
      tried++;
      _fillCard ??= ProgressNotifier(
        'fill',
        'Downloading from your devices',
        onCancel: () => unawaited(stopComing()),
        look: transferLook('fill', toComputer: false, live: total >= liveSongs),
      );
      coming.begin(uid, done: _fillDone, total: total);
      _showFill();
      final again = w['why'] == FillWhy.better.name;
      final format = keepHere.formatOf(uid);
      try {
        if (!await st.fill(uid, format: format, again: again)) continue;
        kept++;
        streamed++;
        _fillDone++;
        coming.arrived([uid]);
        final replaces = [for (final i in w['replaces']! as List) i as int];
        if (replaces.isNotEmpty) await _dropReplaced(repo, replaces, format);
      } on StreamNotNow catch (e) {
        // Out of reach now: the next round asks again.
        later.add(uid);
        debugPrint('Fill: $uid not now: ${e.message}');
      } catch (e) {
        debugPrint('Fill: $uid failed: $e');
        switch (FillTrouble.of(e)) {
          // Not this song's fault, and the next would meet the same: they
          // all wait, none of them failed.
          case FillTrouble.full:
            coming.noRoom(on: true);
            return kept;
          case FillTrouble.link:
            later.add(uid);
            _fillRetry?.cancel();
            _fillRetry = Timer(_fillRetries, () {
              if (isConnected) unawaited(fillKeep());
            });
            return kept;
          case null when !isConnected:
            later.add(uid);
          case null:
            _fillFailed++;
            coming.fail(
              uid,
              e is StreamFailed ? e.message : 'It couldn’t be kept',
            );
        }
      }
      if (_fillShown.elapsed > _fillShows && streamed > 0) {
        _fillShown.reset();
        await librarySync?.onChanged?.call();
        coming.listed();
      }
    }
    return kept;
  }

  /// Cancel: the songs [uids] (all that are still to come, when null) don't
  /// come after all, and the one under way stops. Their marks go, so they
  /// don't start again by themselves; Mirror has no marks, so there it holds
  /// everything until [resumeComing]. Returns the songs whose marks went, for
  /// Undo.
  Future<List<String>> stopComing([Iterable<String>? uids]) async {
    final now = coming.now;
    // What a drive or a playlist asks for would only be asked for again.
    if (coming.all || (uids ?? _ruled).any(_ruled.contains)) {
      coming.pause(on: true);
      if (now != null) streamer?.stopFill(now);
      return const [];
    }
    final repo = librarySync?.repository();
    final gone =
        uids?.toSet() ??
        {
          if (repo != null)
            for (final w in await repo.fillWanted(
              keepHere.mode.name,
              await keptSongs(repo),
              marked: keepHere.keep.toList(),
              target: keepHere.format.wire,
              limit: 1 << 30,
            ))
              w['uid']! as String,
        };
    if (uids == null) {
      _fillCancelled = true;
      coming.noRoom(on: false);
    }
    final marked = [
      for (final uid in gone)
        if (keepHere.isKept(uid)) uid,
    ];
    await keepHere.mark(marked, on: false);
    coming.forgive(gone);
    if (now != null && gone.contains(now)) streamer?.stopFill(now);
    return marked;
  }

  /// Goes on with what [stopComing] held, or tries the songs [uids] that
  /// failed again (all of them, when null).
  Future<void> resumeComing([Iterable<String>? uids]) async {
    final again = (uids ?? coming.failed.keys).toList();
    coming
      ..forgive(again)
      ..noRoom(on: false)
      ..pause(on: false);
    _fillLater.removeAll(again);
    unawaited(fillKeep());
  }

  /// Whether the battery is good for swapping now; null: it always is. Set
  /// by main.
  Future<bool> Function()? swapMay;

  /// Swaps larger files here for copies in the quality chosen, when asked to
  /// ([KeepHere.swap]): after the songs to fill, one at a time, the largest
  /// gain first, and only while the path is free and the battery good for
  /// it. A song that can't be swapped keeps its file ([SongStreamer.swap]).
  Future<void> _swapRound(
    LibraryRepository repo,
    SongStreamer st,
    Set<String> later,
  ) async {
    if (_iphone) return;
    final gone = await st.mendSwaps(repo.listsPath);
    if (gone != null) await repo.deleteTracksByPaths([gone]);
    final format = keepHere.format;
    if (!keepHere.swap || !format.transcodes || !isConnected) return;
    // Songs whose lossless file is on a computer in reach that converts.
    final reach = {
      for (final d in streamDevices(fill: true))
        if (d.connected && d.fetchConverted != null) d.uid,
    };
    final want = [
      for (final w in reach.isEmpty ? <SwapWant>[] : (await _look(repo)).swap)
        if (w.from.any(reach.contains) &&
            // Picked larger, for this song.
            !keepHere.picked.containsKey(w.uid) &&
            !_swapFailed.contains(w.uid) &&
            !later.contains(w.uid))
          w,
    ];
    if (want.isEmpty) return;
    ProgressNotifier? card;
    var swapped = 0, freed = 0;
    _swapCancelled = false;
    final since = Stopwatch()..start();
    for (final (i, w) in want.indexed) {
      // A song to keep goes first; so does a change of mind.
      if (_fillAgain || _swapCancelled || !isConnected) break;
      if (!keepHere.swap || keepHere.format != format) break;
      await refreshLinkCost();
      if (heavy(automatic: true) != HeavyVerdict.go) break;
      if (!(await swapMay?.call() ?? true)) break;
      card ??= ProgressNotifier(
        'swap',
        'Making songs here smaller',
        onCancel: () => _swapCancelled = true,
        look: transferLook(
          'swap',
          toComputer: false,
          live: want.length >= liveSongs,
        ),
      );
      card.update(i, want.length, '${i + 1} of ${want.length}');
      try {
        final path = await st.swap(
          w,
          format: format,
          commit: (track) => repo.replaceConverted(
            w.uid,
            w.path,
            track,
            losslessToLossy: format.isLossy,
            allowLast: false,
          ),
        );
        swapped++;
        freed += w.size - await File(path).length();
        unawaited(lookAgain());
        // The library shown has the old name: at once.
        if (path != w.path) await librarySync?.onChanged?.call();
      } on StreamNotNow catch (e) {
        later.add(w.uid);
        debugPrint('Swap: ${w.uid} not now: ${e.message}');
        // The drive with the lossless files is away: so for the others.
        if (StreamSmaller.by(e)) break;
      } catch (e) {
        _swapFailed.add(w.uid);
        debugPrint('Swap: ${w.uid} stays: $e');
      }
      // Long, so the library shown keeps up.
      if (since.elapsed > const Duration(minutes: 1) && swapped > 0) {
        since.reset();
        await librarySync?.onChanged?.call();
      }
    }
    card?.finish(
      swapped == 0
          ? ''
          : '${_plural(swapped, 'song')} smaller, ${sizeLabel(freed)} freed',
    );
    if (swapped > 0) {
      await librarySync?.onChanged?.call();
      await lookAgain();
    }
  }

  /// Cancel on the swap's card: until the next round.
  bool _swapCancelled = false;

  /// Cancel on all songs: this call of the fill stops.
  bool _fillCancelled = false;

  /// When songs kept on this phone would come now (5.3 H4).
  KeepWhen get keepWhen => !isConnected
      ? KeepWhen.inReach
      : heavy(automatic: true) == HeavyVerdict.go
      ? KeepWhen.now
      : KeepWhen.freePath;

  /// Download on a grey song (5.3 H4):
  /// marks [uids] and starts the fill, which brings them now over Wi-Fi or
  /// the cable, else when one comes; until then they play by streaming.
  /// With [as] they are kept in that quality, whatever the others are in.
  /// Returns when they come.
  Future<KeepWhen> keepSongs(List<String> uids, {FormatProfile? as}) async {
    if (uids.isEmpty) return keepWhen;
    await keepHere.pick(uids, keepHere.fixed ? null : as);
    await keepHere.mark(uids, on: true);
    _fillLater.removeAll(uids);
    coming
      ..forgive(uids)
      ..noRoom(on: false)
      ..pause(on: false);
    if (isConnected) await refreshLinkCost();
    final when = keepWhen;
    unawaited(fillKeep());
    return when;
  }

  /// Deletes this phone's kept files [ids] a better copy replaced, those
  /// the rule lets go (5.3 H3), then their rows.
  Future<void> _dropReplaced(
    LibraryRepository repo,
    List<int> ids,
    FormatProfile keptAs,
  ) async {
    final gone = <String>[];
    for (final path in await repo.replacedPaths(ids, keptAs.wire)) {
      try {
        final f = File(path);
        if (await f.exists()) await f.delete();
        gone.add(path);
      } catch (e) {
        debugPrint('Fill: could not delete the replaced copy: $e');
      }
    }
    if (gone.isNotEmpty) await repo.deleteTracksByPaths(gone);
  }

  String get _token => (_pref('companion_paired_token', '') as String?) ?? '';

  /// The computer in use, as the list keeps it.
  KnownComputer? get currentComputer =>
      _token.isEmpty ? null : known.byToken(_token);

  /// Remembers the computer in use from its prefs, if it isn't yet (a phone
  /// paired before 5.0, about to pair with another).
  Future<void> rememberCurrent() async {
    final t = _token;
    if (t.isEmpty || known.byToken(t) != null) return;
    final h = _pref('companion_paired_host', '')! as String;
    await known.remember(
      KnownComputer(
        token: t,
        name: _pref('companion_paired_name', '')! as String,
        host: _loopback.contains(h) ? '' : h,
        port: _prefPort(),
        p2pMac: remote?.macId ?? '',
        p2pRelay: remote?.relay ?? '',
      ),
    );
  }

  /// Connected to [c]: remember it, and when.
  Future<void> _rememberConnected(
    CompanionClient c,
    Map<String, Object?> info,
    String name,
  ) async {
    final t = _token;
    if (t.isEmpty) return;
    final p2p = info['p2p'];
    final mac = p2p is Map && p2p['id'] is String ? p2p['id'] as String : '';
    final r = remote;
    if (known.byToken(t) == null && info['uid'] is String) {
      final uid = info['uid']! as String;
      await joining.paired(uid, librarySync?.repository());
      await news.paired(uid, known.all);
      _tellSoon();
    }
    await known.remember(
      KnownComputer(
        token: t,
        name: name,
        uid: info['uid'] is String ? info['uid'] as String : '',
        host: _loopback.contains(c.host) ? '' : c.host,
        port: _loopback.contains(c.host) ? _prefPort() : c.port,
        p2pMac: mac,
        p2pRelay: mac.isNotEmpty && r != null && r.macId == mac
            ? (r.relay ?? '')
            : '',
        last: DateTime.now().millisecondsSinceEpoch,
        // A key not in the list yet: paired just now.
        paired: known.byToken(t) == null
            ? DateTime.now().millisecondsSinceEpoch
            : 0,
        // A computer before 5.0 says nothing: it is a Companion.
        role: DeviceRole.parse(info['role']).name,
      ),
    );
    notifyListeners();
  }

  /// [k] becomes the computer in use (its prefs), without connecting.
  Future<void> _adopt(KnownComputer k) async {
    await _savePref('companion_paired_token', k.token);
    await _savePref('companion_paired_host', k.host);
    await _savePref('companion_paired_port', k.port);
    await _savePref('companion_paired_name', k.name);
    final r = remote;
    if (r != null && r.macId != (k.p2pMac.isEmpty ? null : k.p2pMac)) {
      // The tunnel calls several computers and may be on this very one.
      if (k.p2pMac.isEmpty || r.peer != k.p2pMac) await r.stop();
      await _savePref('companion_p2p_mac', k.p2pMac);
      await _savePref('companion_p2p_relay', k.p2pRelay);
    }
  }

  /// The computer in use was unpaired or its key stopped working: it goes
  /// from the list too.
  Future<void> _dropCurrent() async {
    endPlaybackUploads();
    final t = _token;
    if (t.isNotEmpty) await known.forget(t);
    await _savePref('companion_paired_token', '');
  }

  /// The user picked [k] from the list: move to it now.
  Future<void> useComputer(KnownComputer k) async {
    if (k.token == _token && isConnected) return;
    remote?.askAgain();
    _net.slept.clear();
    if (k.token != _token) {
      endPlaybackUploads();
    }
    touch();
    if (isConnected) _setDisconnected('Moving to ${k.name}');
    _picked = k.token;
    _remoteMisses = 0;
    await _adopt(k);
    notifyListeners();
    if (!_enabled || isAsleep) await start();
    if (k.host.isNotEmpty) {
      try {
        await handleDiscoveredServer({
          'ip': k.host,
          'port': k.port,
          'name': k.name,
        }, interactive: true);
      } catch (_) {
        // Not at that address: the probe and the remote link go on.
      }
    }
    if (!isConnected) unawaited(_warmRemote(await _lanInReach()));
  }

  /// The key of the computer the user just moved to by hand: preferred
  /// until something connects.
  String? _picked;

  static const _pinPref = 'companion_pinned';

  /// The computer the user pinned (5.0 D2.2, "Always use this one"): its
  /// key, or '' when the phone picks on its own.
  String get pinnedToken => (_pref(_pinPref, '') as String?) ?? '';

  /// Pins [k] (the phone always goes to it when it answers) and moves to
  /// it; null lets the phone pick again (servers first).
  Future<void> pinComputer(KnownComputer? k) async {
    await _savePref(_pinPref, k?.token ?? '');
    _bestCheckedAt = null;
    notifyListeners();
    if (k != null) await useComputer(k);
  }

  /// Every device of the household as this phone's catalogue knows them
  /// (5.0 D2.2): each device's own record, passed on by every sync.
  List<DeviceRecord> household = const [];

  /// The devices the household forgot: kept off the Hub until the computer
  /// it is drawn from has heard too.
  Set<String> goneDevices = const {};

  /// Paired with one computer, known to all (5.3 H2).
  late final joining = PhoneJoining(
    known: known,
    read: _pref,
    write: _savePref,
    client: (h, p, key) async => _newClient(h, p, key, await _deviceNameOf()),
    now: () => _clock.elapsed,
  );

  /// Who still has to hear of a computer paired with this phone alone.
  late final news = PhoneNews(
    read: _pref,
    write: _savePref,
    now: () => _clock.elapsed,
  );

  /// Tries the computers that may have let this phone in meanwhile, on the
  /// home network.
  Future<void> _askOthers() async {
    if (!joining.due || !_attending || !await _lanInReach()) return;
    final n = known.all.length;
    await joining.ask(
      household,
      joined: (c, info, k) async {
        final id = await remote?.enrollAt(c, info);
        final relay = (info['p2p'] as Map?)?['relay'];
        return id == null
            ? k
            : k.copyWith(p2pMac: id, p2pRelay: relay is String ? relay : '');
      },
    );
    if (known.all.length != n) notifyListeners();
  }

  Timer? _telling;

  /// Not at the next heartbeat: the user is looking, and the new computer
  /// tries the others less often the longer they don't know it. One that is
  /// off is left to the heartbeats.
  void _tellSoon() {
    _telling?.cancel();
    _telling = !_enabled || news.owed.isEmpty
        ? null
        : Timer(PhoneNews.soonest, () async {
            final before = news.left;
            await _tellOthers();
            if (news.left < before) _tellSoon();
          });
  }

  /// Tells the computers this phone isn't on of one it was just paired with.
  Future<void> _tellOthers() async {
    final sync = librarySync;
    if (sync == null || !news.due || !_attending || !await _lanInReach()) {
      return;
    }
    // What the new one wrote for them comes along, and their answer goes
    // back to it.
    Future<void> here() async {
      final c = client;
      if (isConnected && c != null) await sync.alone(c);
    }

    await here();
    await news.tell(known.all, (k) async {
      if (k.token == _token) return isConnected;
      for (final (h, p) in _addrsOf(k)) {
        final c = _newClient(h, p, k.token, await _deviceNameOf());
        try {
          final info = await c.ping(
            timeout: const Duration(milliseconds: 1500),
          );
          if (info['authorized'] != true || info['sync'] is! Map) continue;
          if (await sync.alone(c) == null) return false;
          debugPrint('Household: ${k.name} was told');
          return true;
        } catch (_) {
          continue;
        }
      }
      return false;
    });
    await here();
    await refreshHousehold();
  }

  /// This phone's own id in the household, once the library was read.
  String? selfUid;

  /// Reads [household] again from the library.
  Future<void> refreshHousehold() async {
    final repo = librarySync?.repository();
    if (repo == null) return;
    try {
      household = [
        for (final j in await repo.householdDevices()) DeviceRecord.fromJson(j),
      ];
      selfUid = await librarySync?.deviceUid();
      await _heedGone(repo);
      await joining.meet(repo, household, selfUid);
      notifyListeners();
    } catch (e) {
      debugPrint('household: $e');
    }
  }

  /// Lets go of every computer that was forgotten, here or on another
  /// device, unless this phone was paired with it again since.
  Future<void> _heedGone(LibraryRepository repo) async {
    final gone = <String>{};
    for (final d in await repo.goneDevices()) {
      final uid = d['uid']! as String, at = d['at']! as int;
      KnownComputer? k;
      for (final x in known.all) {
        if (x.uid == uid) k = x;
      }
      if (k != null && k.paired > at && repo.writable) {
        await repo.setDeviceGone(uid, gone: false);
        continue;
      }
      gone.add(uid);
      if (k == null) continue;
      final byMe = _forgetting == uid;
      await _letGo(k);
      if (!byMe) {
        host.snack(
          '${k.name} was forgotten on another device.',
          icon: SyncIcon.linkOff,
        );
      }
    }
    goneDevices = gone;
    // The Hub as a forgotten computer saw it says nothing any more.
    final graph = graphMemory.net?['graph'];
    if (graph is Map && gone.contains(graph['here'])) await graphMemory.clear();
  }

  String? _forgetting;

  /// Forgets the device [uid] on every device of the household (this phone
  /// says it when it next syncs): it leaves the lists, its copies stop
  /// counting, and a computer this phone is paired with is let go. Songs,
  /// plays and playlists stay. False when it could not be written down.
  Future<bool> forgetDevice(String uid) async {
    final repo = librarySync?.repository();
    if (repo == null || !repo.writable || uid == selfUid) return false;
    _forgetting = uid;
    try {
      await repo.setDeviceGone(uid, gone: true);
      await refreshHousehold();
    } catch (e) {
      debugPrint('forgetting a device: $e');
      return false;
    } finally {
      _forgetting = null;
    }
    // Grey songs only it had, and what may be freed, read again.
    await librarySync?.onChanged?.call();
    await passOn();
    return true;
  }

  /// Tells the computer connected now what was just chosen here, without
  /// waiting for the next round.
  Future<void> passOn() async {
    final c = client;
    if (c == null || !isConnected) return;
    unawaited(
      librarySync?.run(
        c,
        stop: () => !identical(client, c),
        keepFormat: keepHere.format,
      ),
    );
  }

  /// Where [k] may be on the home network: the address it was last
  /// reached at, then the ones its record says (it moved, or has two).
  List<(String, int)> _addrsOf(KnownComputer k) {
    final out = <(String, int)>[if (k.host.isNotEmpty) (k.host, k.port)];
    if (k.token == _token) {
      final h = _pref('companion_paired_host', '')! as String;
      if (h.isNotEmpty && !out.contains((h, _prefPort()))) {
        out.add((h, _prefPort()));
      }
    }
    if (k.uid.isEmpty) return out;
    for (final d in household) {
      if (d.uid != k.uid) continue;
      for (final a in d.addrs) {
        final i = a.lastIndexOf(':');
        final h = i > 0 ? a.substring(0, i) : '';
        final p = int.tryParse(a.substring(i + 1));
        if (h.isEmpty || p == null || _loopback.contains(h)) continue;
        if (!out.contains((h, p))) out.add((h, p));
      }
    }
    return out;
  }

  /// The computer the phone would rather be on than the one in use, or
  /// null: the pinned one, else a server while on a Companion.
  KnownComputer? get _better {
    final pin = pinnedToken;
    final all = known.all;
    if (pin.isNotEmpty) {
      if (pin == _token) return null;
      for (final k in all) {
        if (k.token == pin) return k;
      }
      return null;
    }
    if (computerRole == DeviceRole.server) return null;
    final best = rankComputers(all, inUse: _token).firstOrNull;
    return best != null && best.isServer && best.token != _token ? best : null;
  }

  Duration? _bestCheckedAt;
  static const _bestCheckEvery = Duration(minutes: 1);

  /// Connected, but not to the computer the phone prefers (pinned, or a
  /// server): try that one on the home network, quietly, once a minute,
  /// and move when it answers. Not over the cable (plugging it in was the
  /// user's choice) and not while a library sync runs.
  Future<void> _preferBetter() async {
    if (!isConnected || _onCable() || librarySync?.running == true) return;
    final now = _clock.elapsed;
    if (_bestCheckedAt case final t? when now - t < _bestCheckEvery) return;
    final k = _better;
    if (k == null) return;
    _bestCheckedAt = now;
    if (_connectLock.locked) return;
    await _connectLock.run<void>(() async {
      for (final (h, p) in _addrsOf(k)) {
        final c = _newClient(h, p, k.token, await _deviceNameOf());
        try {
          final info = await c.ping(
            timeout: const Duration(milliseconds: 1500),
          );
          if (info['status'] != 'ok' || info['authorized'] != true) continue;
          if (!isConnected || _onCable()) return;
          debugPrint('Moving to ${k.name}: it is preferred');
          _setDisconnected('Moving to ${k.name}');
          await _adopt(k);
          _setConnected(c, info);
          return;
        } catch (_) {
          continue;
        }
      }
    });
  }

  /// Unpairs this phone from [k]; the household keeps both.
  Future<void> unpairFrom(KnownComputer k) async {
    await joining.unpaired(k.uid);
    await _letGo(k);
    final name = k.name.isEmpty ? 'Mai An Companion' : k.name;
    host.snack('Unpaired from $name.', icon: SyncIcon.linkOff);
  }

  /// [k]'s key and its pin go. The one in use: the link too, and the phone
  /// moves to another computer it is paired with.
  Future<void> _letGo(KnownComputer k) async {
    if (k.token == pinnedToken) await _savePref(_pinPref, '');
    if (k.token == _token) return _unpairCurrent();
    // Not in use, so not told: its key for this phone just goes unused.
    await known.forget(k.token);
    notifyListeners();
  }

  /// Whether the phone's own network is metered (mobile data). Null: never.
  Future<bool> Function()? meteredProbe;

  /// Streaming (5.0 D2.5), set by the app; the grey sheet and the Sync
  /// screen read it. Null where nothing streams (tests).
  SongStreamer? streamer;

  Future<void> refreshStreamCache(CompanionClient c) async {
    try {
      c.streamCacheBytes = await streamer?.usage();
    } on FileSystemException catch (e) {
      c.streamCacheBytes = null;
      debugPrint('Reading the stream cache: $e');
    }
  }

  /// The devices a streamed song can come from: the computer in use
  /// (connected) first, then the other paired computers at their last
  /// address, tried only when it stops answering.
  ///
  /// [fill]: for songs to keep, not to hear.
  List<StreamDevice> streamDevices({bool fill = false}) {
    final c = client, cur = currentComputer;
    final curUid = _computerUidNow();
    final curName = cur?.name ?? 'the computer';
    // 5.3 C2: each part asks the client in use now, so a stream rides a
    // change of path (the cable pulled, Wi-Fi giving way to the relay).
    // A part lost on the link asks the computer at once, so a gone path
    // is noticed in seconds, and waits for the link to come back on any
    // path; a phone that moved to another computer leaves this source.
    CompanionClient? lostOn;
    Future<CompanionClient> live() async {
      var now = client;
      final ok = now != null && isConnected && _computerUidNow() == curUid;
      if (ok && !identical(now, lostOn)) return now;
      final back = ok
          ? await linkBackAfterLoss(streamLinkWait)
          : await whenConnected(streamLinkWait);
      lostOn = null;
      if (!back) throw StreamNotNow('Lost the link to $curName');
      now = client;
      if (now == null || _computerUidNow() != curUid) {
        throw const StreamNotNow('Now connected to another computer');
      }
      return now;
    }

    // The first part's way here, for the player to show.
    void Function(int got, int of)? tells(SongCopy copy, int start) =>
        start == 0 ? (got, of) => streamer?.arrives(copy, got, of) : null;

    // One part from [to]: a failure that isn't the computer's answer (an
    // HTTP status) is the link's, noted for [live].
    Future<({Uint8List bytes, int total})> part(
      Future<CompanionClient> Function() to,
      String uid,
      Future<({Uint8List bytes, int total})> Function(CompanionClient) ask,
    ) async {
      final client = await to();
      try {
        return await ask(client);
      } on CompanionHttpError catch (e) {
        // Its music's drive is unplugged or asleep: it may hold a smaller
        // copy on its own disk, which plays for a while.
        if (e.status == kFileAway) {
          if (!fill) streamer?.smaller.note(uid);
          throw StreamSmaller(e.message);
        }
        rethrow;
      } catch (_) {
        lostOn = client;
        rethrow;
      }
    }

    Future<({Uint8List bytes, int total})> Function(SongCopy, int, int) via(
      Future<CompanionClient> Function() to,
      String uid, {
      String? holder,
    }) =>
        (copy, start, length) => part(
          to,
          uid,
          (c) => c.fileRange(
            sha: copy.sha,
            loc: copy.locationUid,
            path: copy.path,
            start: start,
            length: length,
            holder: holder,
            fill: fill,
            onBytes: tells(copy, start),
            timeout: Duration(seconds: holder != null ? 45 : 20),
          ),
        );
    // A smaller copy over a thin link (5.3 R7). The first part waits for
    // the computer to convert the song, so it gets longer.
    Future<({Uint8List bytes, int total})> Function(SongCopy, int, int, String)
    converted(
      Future<CompanionClient> Function() to,
      String uid, {
      String? holder,
    }) => (copy, start, length, as) async {
      try {
        return await part(
          to,
          uid,
          (c) => c.fileRange(
            sha: copy.sha,
            loc: copy.locationUid,
            path: copy.path,
            start: start,
            length: length,
            as: as,
            holder: holder,
            fill: fill,
            onBytes: tells(copy, start),
            // The end can be asked for while the rest is still made.
            timeout: Duration(seconds: start == 0 ? 120 : 60),
          ),
        );
      } on CompanionHttpError catch (e) {
        // The computer's own answer: asking again gives the same one.
        if (e.status == 400) {
          // Its ffmpeg makes none, or it is too old to know it: another.
          (_refused[uid] ??= {}).add(as);
          throw StreamFailed(e.message);
        }
        if (e.status == 422) throw StreamFailed(e.message); // This song only.
        if (e.status == 409) {
          _noConvert.add(uid);
          throw StreamFailed(e.message);
        }
        rethrow;
      }
    };
    // What a computer sends for [wanted]: that, else Opus 192, else AAC 256,
    // which an iPhone plays too.
    FormatProfile sends(String uid, FormatProfile wanted) {
      final no = _refused[uid] ?? const <String>{};
      return [wanted, if (!_iphone) StreamQuality.optimised].firstWhere(
        (f) => !no.contains(f.wire),
        orElse: () => FormatProfile.aac256,
      );
    }

    // The highest quality streamed (5.3): what was chosen for Wi-Fi or for
    // mobile data, and the smaller one when only the relay is left.
    final cost = linkCost;
    final quality = streamer?.quality ?? const StreamQuality();
    final cap = cost == null
        ? quality.capFor(relayed: false, metered: false)
        : quality.capFor(relayed: cost.relayed, metered: cost.metered);
    final out = <StreamDevice>[];

    if (c != null && isConnected && curUid.isNotEmpty) {
      out.add(
        StreamDevice(
          uid: curUid,
          name: cur?.name ?? 'The computer',
          connected: true,
          direct: cost != null && !cost.relayed,
          fetch: via(live, curUid),
          cap: cap,
          optimised: sends(curUid, quality.smaller),
          sends: cap == null ? null : sends(curUid, cap),
          fetchConverted: _noConvert.contains(curUid)
              ? null
              : converted(live, curUid),
        ),
      );
    }
    // Away from home only the linked computer answers: it fetches the
    // other computers' songs for the phone (5.3 R6), at the same cap.
    if (c != null && isConnected && curUid.isNotEmpty && viaRemote()) {
      for (final k in known.all) {
        if (k.uid.isEmpty || k.uid == curUid) continue;
        out.add(
          StreamDevice(
            uid: k.uid,
            name: '${k.name} via ${cur?.name ?? 'the computer'}',
            connected: true,
            cap: cap,
            optimised: sends(k.uid, quality.smaller),
            sends: cap == null ? null : sends(k.uid, cap),
            fetch: via(live, k.uid, holder: k.uid),
            fetchConverted: _noConvert.contains(k.uid)
                ? null
                : converted(live, k.uid, holder: k.uid),
          ),
        );
      }
      return out;
    }
    for (final k in known.all) {
      if (k.uid.isEmpty || k.uid == curUid || k.host.isEmpty) continue;
      final other = _newClient(
        k.host,
        k.port,
        k.token,
        _deviceName ?? CompanionClient.defaultDeviceName,
      );
      out.add(
        StreamDevice(
          uid: k.uid,
          name: k.name,
          fetch: via(() async => other, k.uid),
        ),
      );
    }
    return out;
  }

  /// How long a stream's part waits for a dropped link to come back before
  /// its device is given up (5.3 C2).
  @visibleForTesting
  static Duration streamLinkWait = const Duration(seconds: 20);

  /// The uid of the computer in use, or ''.
  String _computerUidNow() {
    final k = currentComputer;
    return k != null && k.uid.isNotEmpty
        ? k.uid
        : '${discoveredServer?['uid'] ?? ''}';
  }

  LinkCost? _cost;

  /// How this phone reaches the computer now, in the stream log's words
  /// (5.3): "remote, relayed · 180 ms, mobile data", "home Wi-Fi", "cable".
  String get routeWords {
    final c = client;
    if (c == null || !isConnected) return 'not connected';
    final via = _viaKind(c);
    if (via != 'remote') return via == 'wifi' ? 'home Wi-Fi' : 'cable';
    final m = linkCost?.metered;
    return [
      'remote, ${remote?.pathLabel ?? 'no path'}',
      if (m != null) m ? 'mobile data' : 'Wi-Fi',
    ].join(', ');
  }

  /// How the tunnel reached the computer, in one plain line (5.3 direct
  /// first): "Reached Studio Mac directly at its home address", or
  /// "Through the relay: …" with why and both ends' network facts, then
  /// what the path history says (5.3 R2). Null when not on the tunnel or
  /// not connected yet.
  String? get dialLine {
    final r = remote;
    if (r == null || !viaRemote()) return null;
    final name = '${discoveredServer?['name'] ?? 'the computer'}';
    var line = p2pDialLine(
      r.status(),
      name: name,
      peer: r.macReach,
      weak: LinkPace.of(_computerUidNow()).weak || FileRangeService.pace.weak,
      iphone: _iphone,
    );
    if (line == null) return null;
    // An older computer says nothing of its network: mobile data's usual
    // reason, as before.
    final cost = linkCost;
    if (r.macReach == null &&
        line.startsWith('Through the relay: no direct path yet') &&
        cost != null &&
        cost.metered) {
      line = line.replaceFirst(
        'no direct path yet',
        'mobile data networks usually keep devices from reaching each '
            'other directly',
      );
    }
    final history = r.historyLine;
    return history == null ? line : '$line; $history';
  }

  /// Computers that said they can't convert songs (no ffmpeg), this run.
  final Set<String> _noConvert = {};

  /// The qualities each said it can't make (5.3).
  final Map<String, Set<String>> _refused = {};

  /// Stands in for the real path in tests.
  @visibleForTesting
  LinkCost? debugLinkCost;

  /// What heavy transfers cost on the path in use (A5): null over USB or
  /// the home network. Refreshed with every heartbeat.
  LinkCost? get linkCost => debugLinkCost ?? (viaRemote() ? _cost : null);

  /// Looks at the path again: the tunnel's (direct or relayed) and the
  /// phone's network (metered or not).
  Future<LinkCost?> refreshLinkCost() async {
    LinkCost? now;
    var metered = phoneMetered;
    try {
      metered = await meteredProbe?.call() ?? false;
    } catch (_) {}
    meteredNow(metered);
    if (viaRemote()) {
      // A path not settled yet counts as relayed: iroh starts there.
      final relayed = p2pRelayed(remote?.status() ?? const {}) ?? true;
      now = LinkCost(relayed: relayed, metered: metered);
    }
    if (now != _cost) {
      _cost = now;
      notifyListeners();
    }
    streamer?.relayIs(now?.relayed ?? false);
    return now;
  }

  /// This phone's network is metered (the last probe or network callback),
  /// whatever path the computer is on.
  bool phoneMetered = false;

  /// The network facts last told to the computer ([p2pReach], as JSON).
  String? _reachSaid;

  /// The phone's network is metered or not now (a probe, or Android's
  /// network callback): the computer hears of a change, and the player's
  /// quality pick ends between metered and unmetered (5.3).
  void meteredNow(bool metered) {
    final reach = jsonEncode(p2pReach(remote?.status() ?? const {}));
    final changed = metered != phoneMetered || reach != _reachSaid;
    phoneMetered = metered;
    _reachSaid = reach;
    if (changed) _live?.sendNet(metered: metered);
    unawaited(streamer?.networkIs(metered: metered));
  }

  /// What a heavy job should do on the path in use now ([heavyVerdict]).
  HeavyVerdict heavy({required bool automatic}) =>
      heavyVerdict(linkCost, automatic: automatic);

  /// Tracks the Mac has waiting that wait for a free path.
  int heldForHome = 0;

  /// Ids the Mac had waiting at the last check, pokes included.
  Set<String> _waitingIds = const {};

  /// How many tracks the Mac has waiting that this phone isn't already
  /// downloading: the Sync screen reads it instead of asking the Mac on
  /// every change. Kept by every check; 0 while not connected.
  int get pendingFromMac => _waitingIds.difference(_inFlightIds).length;

  /// Asks the user about a heavy job on a costly path; null: go ahead.
  Future<bool> Function({
    required String title,
    required String message,
    required String go,
  })?
  confirmCost;

  /// A heavy job the user just asked for ([title], e.g. "Send 12 tracks to
  /// the Mac?"): true to go ahead. Over a relay or mobile data it says
  /// what it moves and asks first.
  /// [bytes] is only worked out when it asks.
  Future<bool> okToMove(
    String title,
    int? Function() bytes, {
    String go = 'Go',
  }) async {
    await refreshLinkCost();
    final c = linkCost;
    if (heavy(automatic: false) == HeavyVerdict.go || c == null) return true;
    final ask = confirmCost;
    if (ask == null) return true;
    return ask(title: title, message: c.notice(bytes()), go: go);
  }

  /// Whether [c] runs over the remote link's tunnel.
  bool viaRemote([CompanionClient? c]) {
    final x = c ?? client;
    return x != null && (remote?.carries(x.host, x.port) ?? false);
  }

  /// The household's logins (5.2 F11): traded keys and reconciled after
  /// each round with a Companion. Null in tests that don't need it.
  HouseholdLoginBridge? householdLogins;

  /// This phone's friends (PLAN_FRIENDS F1); null when not set up.
  PhoneFriends? friends;

  /// The computer that answers friends for this phone while the app is out
  /// of sight: the one it is linked to. Null on screen, or with no link.
  String? get friendsStandIn {
    if (!host.inBackground) return null;
    if (!isConnected) return _standIn;
    if (client?.linkBlocked != null) return null;
    final uid = currentComputer?.uid ?? '';
    return uid.isEmpty ? null : uid;
  }

  /// The computer this phone let go of to rest: it still answers friends.
  /// Without this the friends connection, as costly as the link, came up in
  /// its place. Null once the link was lost any other way.
  String? _standIn;

  void _noteStandIn() => _standIn = friendsStandIn;

  /// This phone's party queue (PLAN_FRIENDS F5); null when not set up.
  PhoneParty? party;

  /// What this phone shares with a v2 Mac (health, playlists) and the
  /// playlist edits it applies from there. Null in tests that don't need it.
  /// The library sync with the Mac (link protocol 3, 4.5): once the Mac says
  /// it syncs (its ping's `sync`), every share of the library, which happens
  /// when the link comes up, when something changed here and when the Mac
  /// pokes, is a round of it.
  LibrarySyncer? librarySync;
  HouseholdDownloads? householdDownloads;

  CompanionLibrary? get companionLibrary => _companionLibrary;
  CompanionLibrary? _companionLibrary;
  set companionLibrary(CompanionLibrary? lib) {
    unawaited(_libraryChanges?.cancel());
    _companionLibrary = lib;
    _libraryChanges = lib?.changes.listen((_) => _libraryChanged());
  }

  StreamSubscription<void>? _libraryChanges;
  Timer? _changeTimer;
  Duration? _healthAt;
  bool _sharing = false;

  /// The Mac syncs the library (its ping's `sync`): a change here is a
  /// reason for a round.
  bool _macSyncs = false;

  /// Something changed here. 300 ms after the last change in a burst, the
  /// Mac is told (it pulls) and a round of our own runs.
  void _libraryChanged() {
    if (!_macSyncs || !isConnected) return;
    _changeTimer?.cancel();
    _changeTimer = Timer(const Duration(milliseconds: 300), () {
      _changeTimer = null;
      _poke('library');
    });
  }

  void _offer(CompanionClient c, Map<String, Object?> info) {
    if (reporter case final r? when r.hasPending) unawaited(r.flush(c));
    final o = info['app_update'];
    appUpdateOffer = o is Map ? Map<String, Object?>.from(o) : null;
    final eo = info['engine_update'];
    final engineOffer = eo is Map ? Map<String, Object?>.from(eo) : null;
    if (updater case final u?) {
      // The app first: when both are new, its prompt carries the engine.
      unawaited(() async {
        try {
          await u.handleOffer(c, appUpdateOffer);
          await u.engine?.handleOffer(c, engineOffer);
        } catch (e) {
          debugPrint('app update offer: $e');
        }
      }());
    }
  }

  /// The "Update ready" notification was tapped: prompt for the build
  /// (the app's, else the engine's) if it's still waiting.
  void showUpdate() {
    for (final u in [?updater, ?updater?.engine]) {
      if (u.state == AppUpdateState.available) {
        u.onAvailable?.call(u);
        return;
      }
    }
  }

  /// For the part files (sync_paths.dart), which can't call it directly.
  void _changed() => notifyListeners();

  bool get enabled => _enabled;
  bool get pinPromptOpen => _pinPrompt != null;
  bool get transferPromptOpen => _transferPrompt != null;
  Set<String> get inFlightIds => Set.unmodifiable(_inFlightIds);

  Object? _pref(String key, [Object? fallback]) => host.pref(key) ?? fallback;

  Future<void> _savePref(String key, Object? value) async {
    try {
      await host.savePref(key, value);
    } catch (e) {
      debugPrint('failed to save $key: $e');
    }
  }

  int _prefPort() {
    final v = _pref('companion_paired_port', defaultCompanionPort);
    final n = v is num ? v.toInt() : int.tryParse('$v') ?? 0;
    return n == 0 ? defaultCompanionPort : n;
  }

  // ── idle auto-off ──────────────────────────────────────────────────────────

  /// Mark real use: pairing, transfers, offload, a user tap. Heartbeats and
  /// probes don't count, or the link could never idle out.
  void touch() => _lastActivity = _clock.elapsed;

  /// Hold the link awake for a long job (offload, backup upload). Like a
  /// download from the Mac, it also keeps the link with the app closed
  /// ([_transferring]).
  Future<T> activity<T>(Future<T> Function() job) async {
    _busy++;
    touch();
    try {
      return await job();
    } finally {
      _busy--;
      touch();
      _transfersChanged();
    }
  }

  /// Something is moving between this phone and the Mac: a download from
  /// it, the songs to keep here, a send to it, an offload or a backup
  /// upload. Like music playing,
  /// that keeps the link (and the remote tunnel) with the app in the
  /// background or swiped away, until it ends: each shows a progress
  /// notification, whose foreground service keeps the process.
  bool get _transferring =>
      _busy > 0 ||
      coming.running ||
      (_inFlightIds.isNotEmpty &&
          _clock.elapsed - _lastActivity < _inFlightGrace);

  /// A transfer ended: with nothing else moving, the background lets the
  /// link go as it would have.
  void _transfersChanged() {
    if (_transferring || !host.inBackground) return;
    _syncLive(why: 'background');
    _syncRemote();
  }

  bool _idleExpired() {
    if (!_enabled || isAsleep || _busy > 0) return false;
    // On screen the link stays (5.3 C1): the app open is use, and the
    // computer may be its remote control with nothing playing.
    if (!host.inBackground) return false;
    // Music playing is use: the Mac may be the remote control. Stay
    // reachable is the user asking for the link.
    if (_keepUp) return false;
    final idle = _clock.elapsed - _lastActivity;
    if (_inFlightIds.isNotEmpty && idle < _inFlightGrace) return false;
    return idle >= idleTimeout;
  }

  Future<bool> _maybeSleep() async {
    if (!_idleExpired()) return false;
    await _flushAcks();
    _sleep();
    return true;
  }

  void _sleep({String why = 'idle'}) {
    isAsleep = true;
    _noteStandIn();
    _stopListener();
    _stopLive('idle');
    _afterLive(() => isAsleep, () => remote?.stop());
    _gen++;
    isConnected = false;
    connectedSince = null;
    client = null;
    lastError = '';
    searchDetail = null;
    _misses = 0;
    if (why == 'idle') {
      debugPrint(
        'Companion Sync idle for ${idleTimeout.inMinutes} min; paused',
      );
      _journal('sleep.idle', {'minutes': idleTimeout.inMinutes});
    } else {
      _journal('sleep.$why');
    }
    notifyListeners();
  }

  // ── lifecycle ──────────────────────────────────────────────────────────────

  /// Turn Companion Sync on and start background discovery.
  Future<void> start() async {
    _enabled = true;
    isAsleep = false;
    touch();
    await _savePref('companion_sync_enabled', true);
    lastError = '';
    notifyListeners();
    if (!isConnected) _startListener();
    unawaited(refreshHousehold());
    if (_probeGen != _gen) unawaited(_probeLoop());
    if (_heartbeatGen != _gen) unawaited(_heartbeatLoop());
  }

  /// Turn it off: stop discovery and disconnect.
  Future<void> stop() async {
    endPlaybackUploads();
    _enabled = false;
    _telling?.cancel();
    isAsleep = false;
    await _savePref('companion_sync_enabled', false);
    isConnected = false;
    connectedSince = null;
    searchDetail = null;
    _stopListener();
    _stopLive('sync-off');
    _afterLive(() => !_enabled, () => remote?.stop());
    _gen++;
    if (_pinPrompt case final p?) {
      _pinPrompt = null; // Not the user's no.
      host.dismissPinPrompt(p);
    }
    if (_transferPrompt case final t?) host.dismissTransferPrompt(t);
    client = null;
    notifyListeners();
  }

  /// The UDP query broadcasts every 2 s: never with the screen off. The
  /// loops idle themselves while in the background.
  void handleAppBackground() {
    // The 15 idle minutes count from leaving the app: on screen was use
    // (5.3 C1).
    touch();
    _stopListener();
    _syncLive(why: 'background');
    _syncRemote();
    onOutOfSight?.call();
  }

  /// Out of sight and silent: the remote tunnel goes (and with it a session
  /// that ran over it). Probing starts it again on return.
  void _syncRemote() {
    final r = remote;
    if (r == null || _attending || !r.active) return;
    if (viaRemote()) {
      _noteStandIn();
      _setDisconnected('In the background');
    }
    // After the live link's goodbye, which may run through the tunnel.
    _afterLive(() => !_attending, r.stop);
  }

  /// Runs [then] once the live link's close has gone out (A7: it carries
  /// the reason), if [still] holds by then.
  void _afterLive(bool Function() still, Future<void>? Function() then) {
    unawaited(
      _liveClosing.then((_) async {
        if (still()) await then();
      }),
    );
  }

  /// The player started or stopped: in the background that decides whether
  /// the live link stays. Playback wakes a sync that went idle.
  void playbackChanged() {
    if (_enabled && isAsleep && (_musicHolds || _controllingComputer)) {
      unawaited(start());
      return;
    }
    _syncLive(why: 'background');
    _syncRemote();
  }

  bool get _playing => isPlaying?.call() ?? false;

  bool get _controllingComputer => isControllingComputer?.call() ?? false;

  bool get _reachable => isReachable?.call() ?? false;

  /// How long music alone holds a link over the internet once nothing uses
  /// it, and how long while a Companion page is open.
  static const letGoAfter = Duration(minutes: 1),
      watchedFor = Duration(minutes: 10),
      letGoAfterSong = Duration(seconds: 10);

  Duration get _restAfter =>
      (inBursts?.call() ?? false) ? letGoAfterSong : letGoAfter;

  Timer? _songsHere;

  /// The songs fetched in a burst are here: the link goes soon, not at the
  /// next heartbeat.
  void songsHere() {
    _songsHere?.cancel();
    if (!host.inBackground) return;
    _songsHere = Timer(
      letGoAfterSong + const Duration(milliseconds: 500),
      _letGoIfUnused,
    );
  }

  /// How long music keeps the phone looking for a computer it lost at home.
  static const lookWhilePlaying = Duration(minutes: 5);

  /// When the link last came up, and whether it was over the cable or the
  /// home network.
  Duration _upAt = Duration.zero;
  bool _wasNear = true;

  /// How long the link has gone unused: nothing asked for over it, and up
  /// at least that long.
  Duration get _unused {
    final up = _clock.elapsed - _upAt;
    return sinceUse < up ? sinceUse : up;
  }

  /// Whether the music playing here is reason enough to hold the link with
  /// the app out of sight. On the home network it is: that costs little, and
  /// the computer may be the remote control. Over the internet an open link
  /// sends something every five seconds, so a phone on mobile data never
  /// rests its radio: there it holds only while songs stream through it or
  /// the computer uses it. Opening the Companion wakes the phone.
  bool get _musicHolds {
    if (!_playing) return false;
    // An iPhone can't be woken, so there the link stays.
    if (Platform.isIOS) return true;
    if (isStreaming?.call() ?? false) return true;
    if (isConnected) {
      if (!viaRemote()) return true;
      return _unused < (macWatching ? watchedFor : _restAfter);
    }
    if (!_wasNear) return false;
    final since = _net.lookingSince;
    return since == null || _clock.elapsed - since < lookWhilePlaying;
  }

  /// Out of sight, the link goes once nothing needs it any more: music that
  /// held it doesn't say when it stops doing so.
  void _letGoIfUnused() {
    if (!host.inBackground || _attending || _unused < _restAfter) return;
    if (_live != null) _syncLive(why: _playing ? 'resting' : 'background');
    _syncRemote();
  }

  /// In use (as the user means it), reachable or transferring: a foreground
  /// service keeps the process, and the link is kept in the background.
  bool get _keepUp =>
      _musicHolds ||
      _controllingComputer ||
      _reachable ||
      _transferring ||
      (isMacCopying?.call() ?? false);

  /// On screen, or something holds the link ([_keepUp]): the Mac is looked
  /// for and kept, not just polled.
  bool get _attending => !host.inBackground || _keepUp || _waiting > 0;

  /// Callers of [whenConnected] still waiting: a song asked for in the
  /// background (a headset button, the notification) looks for the link
  /// like the app on screen does (5.3 C3).
  int _waiting = 0;

  /// A Mac is paired and reachable over the remote link, so Stay
  /// reachable has someone to be reachable for.
  bool get canStayReachable => isPaired && (remote?.enrolled ?? false);

  /// What the Stay reachable notification shows about the link
  /// ([reachNotice]).
  Map<String, Object?> get reachInfo {
    final c = client;
    final up = isConnected && c != null;
    return reachNotice(
      peer: _firstNonEmpty([
        discoveredServer?['name'],
        _pref('companion_paired_name', ''),
      ], 'your computer'),
      connected: up,
      link: !up
          ? null
          : viaRemote(c)
          ? 'remote'
          : _loopback.contains(c.host)
          ? 'usb'
          : 'wifi',
      detail: searchDetail,
      tunnel: up && viaRemote(c) ? (remote?.status() ?? const {}) : const {},
      net: _net.net,
      since: connectedSince,
      synced: librarySync?.lastAt,
      downloading: _inFlightIds.length,
      busy: _busy > 0,
    );
  }

  /// Stay reachable was turned on or off (the tile, its notification, or
  /// auto-off). On wakes the link and looks for the Mac at once; off in
  /// the background lets it go, unless music plays.
  void reachableChanged() {
    _journal('reach', {
      'on': _reachable,
      if (!_reachable) 'why': reachability?.offReason ?? '',
    });
    if (_reachable) {
      if (!_enabled || isAsleep) {
        unawaited(start());
      } else if (!isConnected) {
        unawaited(probeOnce());
      }
    }
    _syncLive(why: 'reachable-off:${reachability?.offReason ?? ''}');
    _syncRemote();
  }

  void handleAppResume() {
    _standIn = null;
    _lookAfresh();
    if (updater case final u?) unawaited(u.resumed());
    if (!_enabled) return;
    // Opening the app brings a paused link back, whatever paused it: an
    // idle pause or Disconnect (5.3 C1).
    if (isAsleep) {
      unawaited(start());
      return;
    }
    if (isConnected) {
      if (_cablePort?.value case final p? when !_onCable()) {
        unawaited(
          handleDiscoveredServer({'ip': '127.0.0.1', 'port': p}, wait: true),
        );
      }
      _syncLive();
      unawaited(_heartbeatOnce(recheckOnMiss: _controllingComputer));
    } else {
      _startListener();
      unawaited(probeOnce());
    }
  }

  /// Whether the computer reported its current network as a trusted private
  /// LAN (`lan_trusted` in ping / `net.trust`), or null from older Companions.
  bool? _lanTrusted;
  bool _lanCanTrust = false;

  /// True while connected on a private/trusted LAN (or when the computer says
  /// its current router is trusted).
  bool get lanTrusted =>
      _lanTrusted ?? (isConnected && !viaRemote() && !_onCable());

  /// True when the connected computer can read its default gateway MAC.
  bool get lanCanTrust => _lanCanTrust;

  /// True when the computer can read its router MAC and the two devices are
  /// currently on the same Wi-Fi/LAN, so the user can toggle Private/Public.
  bool get canToggleNetworkTrust =>
      isConnected &&
      !_onCable() &&
      _lanCanTrust &&
      !captivePortal &&
      (!viaRemote() || onDirectPrivateLan);

  /// Marks the computer's current router as private ([trusted] = true) or
  /// public ([trusted] = false) and switches the active link accordingly.
  Future<bool> setCurrentNetworkTrusted(bool trusted) async {
    final c = client;
    if (!isConnected || c == null) return false;
    final r = await c.setNetworkTrusted(trusted);
    final ok = r['ok'] == true;
    if (!ok) return false;
    _lanTrusted = r['lan_trusted'] == true;
    _lanCanTrust = r['lan_can_trust'] == true;
    notifyListeners();
    if (_lanTrusted == true && viaRemote() && !captivePortal) {
      _homeCheckedAt = null;
      unawaited(
        _tryHomePath({'lan': r['lan'], 'lan_trusted': true}, near: true),
      );
    } else if (_lanTrusted == false &&
        !viaRemote() &&
        !_onCable() &&
        (remote?.enrolled ?? false)) {
      unawaited(_switchToEncrypted());
    }
    return true;
  }

  /// Moves an active plaintext LAN session onto the encrypted iroh tunnel.
  Future<void> _switchToEncrypted() async {
    final r = remote;
    if (r == null || !r.enrolled || viaRemote()) return;
    final a = await _askRemote((_) {});
    if (a != null && a.info['authorized'] == true) {
      await _take(a);
    } else if (!viaRemote()) {
      _setDisconnected('Switched to encrypted link');
      if (_attending) unawaited(probeOnce());
    }
  }

  void _startListener() {
    // Enrolled phones connect via PQ-mTLS first and never broadcast UDP
    // discovery queries onto unknown/public Wi-Fi.
    if (listener != null || host.inBackground || (remote?.enrolled ?? false)) {
      return;
    }
    final l = listener =
        _listenerFactory?.call(_onBeaconReceived) ??
        BeaconListener(onDeviceFound: _onBeaconReceived, localIp: _askFrom);
    unawaited(l.start());
  }

  void _stopListener() {
    listener?.stop();
    listener = null;
  }

  /// Unpair: forget the saved credentials and resume searching.
  Future<void> unpair() async {
    final k = currentComputer;
    if (k != null) return unpairFrom(k);
    await _unpairCurrent();
    host.snack('Unpaired from Mai An Companion.', icon: SyncIcon.linkOff);
  }

  /// The computer in use is told (its key for this phone ends there), then
  /// forgotten here; the next one this phone is paired with takes over.
  Future<void> _unpairCurrent() async {
    final name = _pref('companion_paired_name', '')! as String;
    final next = rankComputers(known.others(_token)).firstOrNull;
    final c = isConnected ? client : null;
    final told = c == null ? Future<void>.value() : _sayUnpaired(c, next);
    if (_token == pinnedToken) await _savePref(_pinPref, '');
    await _dropCurrent();
    await _savePref('companion_paired_host', '');
    await _savePref('companion_paired_port', defaultCompanionPort);
    await _savePref('companion_paired_name', '');
    if (name.isNotEmpty) _pinDeclined.add(name);
    _promptedTransferIds.clear();
    _stopLive('unpaired');
    _setDisconnected();
    // Its tunnel may be what the goodbye travels on.
    _afterLive(() => true, () async {
      await told;
      // Paired again meanwhile: the link is the new one's.
      if (_token.isNotEmpty) return;
      if (next == null) return remote?.forget();
      // Sync turned off stays off.
      return _enabled ? useComputer(next) : _adopt(next);
    });
    discoveredServer = null;
    // Another computer's household is the same one: the Hub keeps it.
    if (next == null) await graphMemory.clear();
    notifyListeners();
  }

  Future<void> _sayUnpaired(CompanionClient c, KnownComputer? next) async {
    try {
      await c.unpair(
        leave: next == null,
        device: selfUid ?? await librarySync?.deviceUid(),
      );
    } catch (e) {
      debugPrint('unpair: the computer was not told: $e');
    }
  }

  // ── connection state ───────────────────────────────────────────────────────

  void _setConnected(CompanionClient c, Map<String, Object?> info) {
    if (!isConnected) connectedSince = DateTime.now();
    _remoteMisses = 0;
    _serverTried = false;
    _picked = null;
    if (viaRemote(c)) remote?.accepted();
    // Updated or mended since, it may convert songs now.
    if (!isConnected) {
      _refused.clear();
      _noConvert.clear();
    }
    client = c;
    isConnected = true;
    _upAt = _clock.elapsed;
    _wasNear = !viaRemote(c);
    _standIn = null;
    lastError = '';
    searchDetail = null;
    trying = null;
    _net.slept.remove(c.authToken ?? _token);
    _misses = 0;
    final name = _firstNonEmpty([
      info['name'],
      _pref('companion_paired_name', ''),
    ], 'Mai An Companion');
    discoveredServer = {
      'name': name,
      'ip': c.host,
      'port': c.port,
      'features_version': info['features_version'],
      // The computer's OS, from the ping's "device" ("macOS", "Linux").
      'os': info['device'],
      // Companion or the server (5.0 D2.1); older computers say nothing.
      'role': ?info['role'],
      // What it keeps (5.3 H4): mirror, lower or independent. Not "sync":
      // the ping's sync is the library sync's protocol.
      'keeps': ?info['keeps'],
      // A new server: it still asks what it keeps, and where (H2).
      'setup': ?info['setup'],
    };
    _notePlaces(info);
    if (info.containsKey('lan_trusted')) {
      _lanTrusted = info['lan_trusted'] == true;
      _lanCanTrust = info['lan_can_trust'] == true;
    } else if (!viaRemote(c) && !_onCable()) {
      _lanTrusted = true;
      _lanCanTrust = false;
    }
    // A USB session's 127.0.0.1 is useless for reconnecting over Wi-Fi
    // later; keep the last LAN address.
    if (!_loopback.contains(c.host)) {
      unawaited(_savePref('companion_paired_host', c.host));
      unawaited(_savePref('companion_paired_port', c.port));
    }
    unawaited(_savePref('companion_paired_name', name));
    unawaited(_rememberConnected(c, info, name));
    _markConnected();
    _stopListener();
    debugPrint('Connected to $name at ${c.host}:${c.port}');
    _journal('link.up', {'peer': name, 'via': _viaKind(c), 'addr': c.host});
    _offer(c, info);
    notifyListeners();
    _macLive = (info['live'] as num? ?? 0) >= 1;
    _healthAt = null;
    _notePing(info);
    if (viaRemote(c) && info['lan_trusted'] == true && !captivePortal) {
      _homeCheckedAt = null;
      unawaited(_tryHomePath(info));
    }
    // Mismatched link protocols: stay paired so updates still arrive, and
    // exchange nothing else (the hub shows [linkProblem]).
    if (c.linkBlocked != null) {
      _syncLive();
      _dropUnusedRemote(c);
      return;
    }
    unawaited(checkPendingTransfers(promptUser: true));
    unawaited(_shareWithMac(c, info));
    if (remote case final r?) {
      // Over the tunnel, a tunnel that works is kept; elsewhere it's
      // restarted on the relay the Mac names.
      final carried = viaRemote(c);
      // 5.3 direct first: where this computer says it is, for the next dial.
      unawaited(r.addrsFromPing(info));
      unawaited(
        r
            .relayFromPing(info, restart: !carried)
            .then((_) => carried ? null : r.enrollIfNeeded(c, info)),
      );
    }
    _syncLive();
    _dropUnusedRemote(c);
  }

  static const _placesPref = 'companion_places';

  /// The disks the computer keeps its music on, kept for while it is away.
  void _notePlaces(Map<String, Object?> info) {
    final places = info['places'];
    if (places is! List) return;
    final now = jsonEncode({
      'name': discoveredServer?['name'],
      'places': places,
    });
    if (now == _pref(_placesPref, '')) return;
    unawaited(_savePref(_placesPref, now).then((_) => notifyListeners()));
  }

  /// The disks with music of the computer this phone is with, or was last;
  /// null when none ever said.
  ({String name, List<Map<String, Object?>> places})? get computerPlaces {
    try {
      final j = jsonDecode('${_pref(_placesPref, '')}');
      if (j is! Map) return null;
      return (
        name: '${j['name'] ?? 'the computer'}',
        places: [
          for (final p in j['places'] as List)
            (p as Map).cast<String, Object?>(),
        ],
      );
    } on FormatException {
      return null;
    }
  }

  /// Once connected over USB or Wi-Fi, close an open remote tunnel so the
  /// phone doesn't keep an idle QUIC/relay connection up.
  void _dropUnusedRemote(CompanionClient c) {
    final r = remote;
    if (r != null && !viaRemote(c) && r.active) {
      _afterLive(() => !viaRemote(), r.stop);
    }
  }

  /// Whether [c] (default [client]) is already on the live USB cable.
  bool _onCable([CompanionClient? c]) {
    final p = _cablePort?.value;
    final x = c ?? client;
    return p != null && x != null && x.port == p && _loopback.contains(x.host);
  }

  /// Why this phone and the connected Mac can't exchange anything but
  /// updates (link_protocol.dart), or null.
  String? get linkProblem => client?.linkBlocked;

  /// When this phone was last connected to the Mac (any carrier), or null.
  DateTime? get lastConnectedAt {
    final v = _pref('companion_last_connected', 0);
    return v is int && v > 0 ? DateTime.fromMillisecondsSinceEpoch(v) : null;
  }

  void _markConnected() => unawaited(
    _savePref(
      'companion_last_connected',
      DateTime.now().millisecondsSinceEpoch,
    ),
  );

  /// Away from home (A7): why the remote link doesn't reach the Mac, for
  /// Companion & Sync. Null while connected, or with nothing to say.
  String? get remoteTrouble {
    final r = remote;
    if (isConnected || !_enabled || isAsleep || !isPaired) return null;
    if (r == null || !r.available || computerSlept != null) return null;
    if (!r.enrolled) {
      return 'Away from home this phone reaches the computer once it has '
          'connected at home or over '
          '${_iphone ? 'Personal Hotspot' : 'the cable'}, '
          'or scanned its QR code.';
    }
    return r.trouble;
  }

  void _setDisconnected([String reason = '']) {
    final was = isConnected;
    isConnected = false;
    connectedSince = null;
    client = null;
    _waitingIds = const {};
    _stopLive();
    // Its Download needs the link; the same tracks are offered again (or
    // fetched on their own) once it's back.
    if (_transferPrompt case final t?) {
      _forgetPrompted(t.transfers);
      host.dismissTransferPrompt(t);
    }
    lastError = reason;
    searchDetail = null;
    _misses = 0;
    _pathLabel = null;
    _pathKind = null;
    _net.relayedSince = null;
    if (_enabled && !isAsleep) _startListener();
    if (was) {
      _markConnected();
      final why = reason.isEmpty ? 'disconnected' : reason;
      debugPrint('Companion link down: $why');
      _journal('link.down', {'reason': why});
    }
    notifyListeners();
  }

  // ── discovery and connection ───────────────────────────────────────────────

  void _onBeaconReceived(Map<String, Object?> server) {
    if (!_enabled || isAsleep || isConnected || _fallingAsleep) return;
    // It just spoke, so it is there: it waits for an attempt under way
    // rather than being dropped by it (it isn't reported again for 10 s).
    unawaited(handleDiscoveredServer(server, wait: true, onlyIfDown: true));
  }

  /// 127.0.0.1 first: with `adb reverse tcp:8945 tcp:8945` the USB cable is
  /// the most reliable path and needs no pairing.
  ///
  /// Each with the key of the computer expected there. [lan] false (mobile
  /// data): the home network's addresses are left out, nothing can answer.
  List<(String, int, String)> _candidates({bool lan = true}) {
    final out = [
      if (_cablePort?.value case final p?) ('127.0.0.1', p, _token),
      if (usbPort case final port?) ('127.0.0.1', port, _token),
    ];
    void add(String h, int p, String token) {
      if (h.isEmpty || out.any((c) => c.$1 == h && c.$2 == p)) return;
      if (usbPort == null && _loopback.contains(h)) return;
      if (!lan && !_loopback.contains(h) && isPrivateIpv4(h)) return;
      out.add((h, p, token));
    }

    // Every computer it is paired with (5.0 C.4), the pinned one first,
    // then servers, then the one in use, then last used (D2.2); each at
    // its last address and the ones its record says.
    final ranked = rankComputers(
      known.all,
      pinned: pinnedToken,
      inUse: _token,
    ).take(4).toList();
    if (!ranked.any((k) => k.token == _token)) {
      // A phone paired before 5.0 (or not yet: an address with no key):
      // the one in use is in its prefs only.
      add(_pref('companion_paired_host', '')! as String, _prefPort(), _token);
    }
    for (final k in ranked) {
      for (final (h, p) in _addrsOf(k)) {
        add(h, p, k.token);
      }
    }
    return out;
  }

  /// The cable was plugged in (the Mac answered over it) or pulled out.
  /// Plugging in is a user act: it wakes a sleeping sync and connects at
  /// once, moving a session that runs over Wi-Fi or the remote link onto
  /// the cable (faster, and free). Pulling out drops a session that ran
  /// over it, and the probe loop falls back to Wi-Fi.
  void _cableChanged() {
    final p = _cablePort?.value, was = _cableWas;
    _cableWas = p;
    if (!_enabled) return;
    if (p == null) {
      final c = client;
      if (isConnected &&
          c != null &&
          was != null &&
          c.port == was &&
          _loopback.contains(c.host)) {
        _setDisconnected('USB cable unplugged');
      }
      return;
    }
    touch();
    // The cable plugged in is someone asking for the link, on screen or
    // not (5.3 C1); out of sight a working link stays, and the cable takes
    // over on return. Waits for a probe in flight rather than being
    // dropped by it: that probe may be connecting over the relay right now.
    if (isAsleep) unawaited(start());
    if (isConnected && !_attending) return;
    unawaited(
      handleDiscoveredServer({'ip': '127.0.0.1', 'port': p}, wait: true),
    );
  }

  /// Looks for a computer once, on every path at the same time: the cable,
  /// each address on the home network and, away from it, the remote link.
  /// One round at a time; a caller during one gets that one, unless the
  /// network changed since it began.
  Future<void> probeOnce() {
    if (isConnected || pinPromptOpen || !_attending || _fallingAsleep) {
      return Future.value();
    }
    if (_round case final r? when identical(_roundNet, _net.net)) return r;
    _roundNet = _net.net;
    late final Future<void> f;
    f = _lookOnce().whenComplete(() {
      if (identical(_round, f)) _round = null;
    });
    return _round = f;
  }

  Future<void>? _round;
  Map<String, Object?>? _roundNet;

  Future<void> _lookOnce() async {
    final lan = await _lanInReach();
    final safeFirst = remote?.enrolled ?? false;
    // Enrolled phones verify via PQ-mTLS first (or USB cable) so plaintext
    // Bearer tokens are never sent blindly onto unknown/public Wi-Fi.
    final away = safeFirst ? await _warmRemote(false) : await _warmRemote(lan);
    if (isConnected) return;
    final at = _candidates(lan: safeFirst ? false : lan);
    final missed = List<String?>.filled(at.length + 1, null);
    final homes = [
      for (final (h, _, _) in at)
        if (!_loopback.contains(h)) h,
    ];
    final home = homes.length == 1 ? homes.single : 'your home network';
    if (_cablePort?.value != null) {
      _setTrying('the cable');
    } else if (homes.isNotEmpty) {
      _setTrying(away ? '$home and the remote link' : home);
    }

    Future<ComputerAnswer?> ask(int i) async {
      final (h, p, token) = at[i];
      try {
        return await _ask(h, p, token);
      } catch (_) {
        final cable = _loopback.contains(h);
        // 127.0.0.1 with no cable plugged in is `adb reverse`: a refused
        // connect, instant, and nothing to report.
        if (!cable || _cablePort?.value == p) {
          missed[i] = cable
              ? "The cable is in, but the computer didn't answer"
              : 'No answer at $h';
        }
        return null;
      }
    }

    Future<ComputerAnswer?> viaTunnel() =>
        _askRemote((why) => missed[at.length] = why);

    var found = await _firstOf([
      for (var i = 0; i < at.length; i++) ask(i),
      if (away) viaTunnel(),
    ]);
    if (found != null) await _take(found);
    if (!isConnected && !pinPromptOpen && _attending && !away) {
      // Neither the cable nor the LAN: the remote link, if enrolled.
      found = await viaTunnel();
      if (found != null) await _take(found);
    }
    if (isConnected || pinPromptOpen || !_attending) return _roundOver();
    _roundOver([...missed.nonNulls]);
    // Not left dialling a computer that said it sleeps.
    if (_allSleep) unawaited(remote?.stop());
  }

  /// A better path that still hasn't answered gets this long once another
  /// one did.
  static const _betterWait = Duration(milliseconds: 200);

  /// The first of [asks] (best first) that knows this phone, or a better
  /// one that answers within [_betterWait] of it. With none, the best that
  /// answered at all once every one is done, or null.
  static Future<ComputerAnswer?> _firstOf(List<Future<ComputerAnswer?>> asks) {
    final done = Completer<ComputerAnswer?>();
    final open = {for (var i = 0; i < asks.length; i++) i};
    final got = List<ComputerAnswer?>.filled(asks.length, null);
    Timer? grace;
    void look({bool late = false}) {
      if (done.isCompleted) return;
      final i = got.indexWhere((a) => a?.info['authorized'] == true);
      if (i < 0) {
        if (open.isEmpty) done.complete(got.nonNulls.firstOrNull);
      } else if (late || !open.any((o) => o < i)) {
        grace?.cancel();
        done.complete(got[i]);
      } else {
        grace ??= Timer(_betterWait, () => look(late: true));
      }
    }

    for (final (i, ask) in asks.indexed) {
      unawaited(
        ask.then((a) => got[i] = a, onError: (_) => null).whenComplete(() {
          open.remove(i);
          look();
        }),
      );
    }
    look();
    return done.future;
  }

  /// Uses [a], what a round of looking found, unless something else
  /// connected meanwhile.
  Future<void> _take(ComputerAnswer a) => handleDiscoveredServer(
    {'ip': a.client.host, 'port': a.client.port},
    wait: true,
    onlyIfDown: true,
    answer: a,
  );

  /// Asks through the remote link, started if need be; null, and [missed]
  /// told why, when it doesn't reach a computer.
  Future<ComputerAnswer?> _askRemote(void Function(String why) missed) async {
    await _pickRemote();
    final r = remote;
    if (r == null || !r.enrolled || isConnected) return null;
    if (r.refused) {
      missed(r.trouble!);
      return null;
    }
    if (trying == null || _cablePort?.value == null) {
      _setTrying(
        trying?.contains('remote link') ?? false ? trying : 'the remote link',
      );
    }
    final rp = await r.ensureRunning();
    if (rp != null && !_attending) {
      unawaited(r.stop());
      return null;
    }
    if (isConnected) {
      // Home answered while it started.
      if (client case final c?) _dropUnusedRemote(c);
      return null;
    }
    if (rp == null) {
      missed('Remote link: ${r.lastError ?? "it didn't start"}');
      return null;
    }
    try {
      return await _ask('127.0.0.1', rp, _token, timeout: _tunnelPingTimeout);
    } catch (_) {
      if (isConnected || !_attending) return null;
      // Still nothing: is it the relay? (A7, shown in Companion & Sync.)
      _remoteMisses++;
      unawaited(r.maybeCheckRelay());
      missed('Remote link: ${r.trouble ?? r.pathLabel ?? 'connecting'}');
      return null;
    }
  }

  /// Away rounds in a row the remote link didn't reach the computer in
  /// use, and whether this time away has tried the server yet (5.3 R6).
  int _remoteMisses = 0;
  bool _serverTried = false;

  /// The household's server among the paired computers (5.3 R10).
  String? get serverUid {
    for (final k in known.all) {
      if (k.isServer && k.uid.isNotEmpty) return k.uid;
    }
    return null;
  }

  /// The computers the remote link may dial, best first (5.3 R6): the one
  /// just picked by hand, the pinned one (Computers → Pin, 5.3 C6), the
  /// server (the stable one, holding every song), then the others, last
  /// used first. Any household computer is better than none.
  List<KnownComputer> _remoteOrder() {
    final r = remote;
    final list = [
      for (final k in known.all)
        if (k.p2pMac.isNotEmpty &&
            k.token.isNotEmpty &&
            !(r?.refusedBy(k.p2pMac) ?? false))
          k,
    ];
    // One that said it went to sleep, only when every one did.
    if (!_allSleep) list.removeWhere((k) => _net.slept.containsKey(k.token));
    int rank(KnownComputer k) => k.token == _picked
        ? 0
        : k.token == pinnedToken
        ? 1
        : k.role == DeviceRole.server.name
        ? 2
        : 3;
    return [
      for (var i = 0; i < 4; i++)
        for (final k in list)
          if (rank(k) == i) k,
    ];
  }

  /// The computers dialled along with the one in use, best first: those on
  /// the same relay (a tunnel has one).
  List<String> _alsoDial() => [
    for (final k in _remoteOrder())
      if (k.p2pMac != remote?.macId && k.p2pRelay == (remote?.relay ?? ''))
        k.p2pMac,
  ];

  /// Whether the tunnel's library dials several computers at once, known
  /// once it has run.
  bool _dialsAll = false;

  /// Away from home, which computer the remote link dials first. It dials
  /// the others too ([_alsoDial]); a library that can't is moved on by hand,
  /// after two missed rounds each.
  Future<void> _pickRemote() async {
    final r = remote;
    if (r == null) return;
    r.alsoDial = _alsoDial;
    final order = _remoteOrder();
    if (order.isEmpty) return;
    final server = [
      for (final k in order)
        if (k.token == _picked ||
            k.token == pinnedToken ||
            k.role == DeviceRole.server.name)
          k,
    ];
    final cur = r.macId, atOnce = r.dialsAtOnce;
    if (atOnce != null) _dialsAll = true;
    KnownComputer? want;
    if (r.refused || !order.any((k) => k.p2pMac == cur)) {
      want = order.first;
    } else if (!_serverTried) {
      _serverTried = true;
      if (server.isNotEmpty && server.first.p2pMac != cur) {
        want = server.first;
      }
    } else if (_dialsAll) {
      // It stays with the computer it reached. That one gone: all again.
      if (_remoteMisses < 1 || atOnce != 1 || order.length < 2) return;
      _remoteMisses = 0;
      if (order.first.p2pMac == cur) return r.stop();
      want = order.first;
    } else if (_remoteMisses >= 2 && order.length > 1) {
      final i = order.indexWhere((k) => k.p2pMac == cur);
      want = order[(i + 1) % order.length];
    }
    if (want == null || want.p2pMac == cur) return;
    _remoteMisses = 0;
    debugPrint('Away: the remote link tries ${want.name}');
    // Not while an answer is being taken: that one is in use.
    await _connectLock.run<void>(() async {
      if (!isConnected) await _adopt(want!);
    });
  }

  /// Shown only until the first round has a result: after that the
  /// screen keeps the last round's findings rather than flickering
  /// through each path every few seconds.
  void _setTrying(String? what) {
    if (what == trying) return;
    trying = what;
    if (searchDetail == null) notifyListeners();
  }

  /// A round of looking ended: what each path said, unless it connected.
  void _roundOver([List<String> missed = const []]) {
    final was = trying;
    trying = null;
    final d = isConnected || missed.isEmpty ? null : missed.join(' · ');
    if (d != searchDetail || was != null) {
      searchDetail = d;
      notifyListeners();
    }
  }

  /// Starts the remote tunnel without waiting for it when the LAN can't be
  /// the way: no saved address, or one outside this phone's /24 (another
  /// network, or mobile data). At home it isn't started: the LAN answers.
  /// Returns whether it runs, to be asked along with the rest.
  Future<bool> _warmRemote(bool lan) async {
    final r = remote;
    if (r == null || !r.enrolled || _cablePort?.value != null) return false;
    if (r.active) return true;
    final h = _pref('companion_paired_host', '')! as String;
    if (lan && h.isNotEmpty) {
      String me;
      try {
        me = await _localIp();
      } catch (_) {
        return false;
      }
      if (_sameSlash24(me, h)) return false;
    }
    await _pickRemote();
    if (isConnected || r.refused) return false;
    unawaited(r.ensureRunning());
    return true;
  }

  /// Probes the USB tunnel and the saved address every few seconds.
  Future<void> _probeLoop() async {
    final gen = _probeGen = _gen;
    while (_enabled && !isAsleep && gen == _gen) {
      try {
        if (await _maybeSleep()) break;
        await probeOnce();
      } catch (e) {
        debugPrint('probe failed: $e');
      }
      await _probeRest();
    }
    if (_probeGen == gen) _probeGen = null;
  }

  /// Pings [h]:[p] with [token], then, when it isn't accepted, with the keys
  /// of the other computers this phone is paired with: one of them may be
  /// the computer there. Changes nothing here. Throws when nothing answers.
  Future<ComputerAnswer> _ask(
    String h,
    int p,
    String token, {
    Duration timeout = const Duration(milliseconds: 1500),
  }) async {
    final c = _newClient(
      h,
      p,
      token.isEmpty ? null : token,
      await _deviceNameOf(),
    );
    final info = await c.ping(timeout: timeout);
    if (info['status'] != 'ok') throw const _NotACompanion();
    if (info['authorized'] == true) return (client: c, info: info);
    // Never spray other computers' Bearer tokens in plaintext over LAN Wi-Fi:
    // only retry alternate keys over loopback (USB or the encrypted tunnel).
    if (!_loopback.contains(h)) return (client: c, info: info);
    // The tunnel knows whom it reached: that key first.
    final r = remote;
    final peer = r != null && r.carries(h, p) ? r.peer : null;
    final others = known.others(token);
    for (final k in [
      ...others.where((k) => peer != null && k.p2pMac == peer),
      ...others.where((k) => peer == null || k.p2pMac != peer),
    ]) {
      final c2 = _newClient(h, p, k.token, c.deviceName);
      try {
        final i2 = await c2.ping(timeout: const Duration(seconds: 2));
        if (i2['authorized'] == true) return (client: c2, info: i2);
      } catch (_) {
        continue;
      }
    }
    return (client: c, info: info);
  }

  /// Connect to a Mac found by beacon, probe or manual entry. Pings with the
  /// saved token; the server says whether it accepts it, and an
  /// unauthorized reply leads to the PIN prompt. [interactive] (a user tap)
  /// waits its turn instead of yielding to a background attempt, allows a
  /// slower answer, rethrows network errors and ignores [_pinDeclined].
  /// [onlyIfDown]: a link that came up meanwhile stays. [answer]: it was
  /// asked already ([probeOnce]).
  Future<void> handleDiscoveredServer(
    Map<String, Object?> server, {
    bool interactive = false,
    bool wait = false,
    bool prompt = true,
    bool onlyIfDown = false,
    ComputerAnswer? answer,
  }) async {
    final h = server['ip'] as String?;
    final p = _toPort(server['port']);
    if (h == null || h.isEmpty) return;
    // A beacon and a probe raced; one attempt is enough. [wait]: this one
    // matters (the cable), so it queues behind the other.
    if (_connectLock.locked && !interactive && !wait) return;
    final info = await _connectLock.run<Map<String, Object?>?>(() async {
      final c0 = client;
      if (isConnected &&
          (onlyIfDown || (c0 != null && c0.host == h && c0.port == p))) {
        return null;
      }
      final ComputerAnswer a;
      try {
        a =
            answer ??
            await _ask(
              h,
              p,
              _token,
              timeout: Duration(milliseconds: interactive ? 4000 : 1500),
            );
      } catch (e) {
        if (interactive) rethrow;
        return null;
      }
      if (a.info['authorized'] != true) return a.info;
      // Another computer this phone is paired with (5.0 C.4): it becomes
      // the one in use.
      if (a.client.authToken != _token) {
        for (final k in known.all) {
          if (k.token == a.client.authToken) await _adopt(k);
        }
      }
      _setConnected(a.client, a.info);
      return null;
    });
    if (info == null || !prompt) return;

    final name = _firstNonEmpty([
      info['name'],
      server['name'],
    ], 'Mai An Companion');
    if (!interactive && !_mayAskPin(name, h, info['uid'])) return;
    // Prompt when the user is looking; resume re-probes.
    if (host.inBackground) return;
    discoveredServer = {'name': name, 'ip': h, 'port': p};
    notifyListeners();
    _promptPin(
      name,
      h,
      p,
      server: DeviceRole.parse(info['role']) == DeviceRole.server,
    );
  }

  /// The user asked for a sync ("Sync now", or the Hub pulled down): the
  /// link is woken, the computer really asked, the library goes both ways
  /// and what waits here is fetched. The computer is told to sync with its
  /// other devices too. Says how it went, in words.
  Future<String> syncNow() =>
      _syncing ??= _syncNow().whenComplete(() => _syncing = null);
  Future<String>? _syncing;

  /// How long a forced sync looks for a computer that isn't connected.
  static const _syncLooks = Duration(seconds: 8);

  Future<String> _syncNow() async {
    if (!isPaired && !isConnected) return 'No computer linked';
    if (!_enabled) return 'Companion sync is off';
    final name = _macName();
    if (isAsleep) await start();
    touch();
    if (!isConnected) {
      remote?.askAgain();
      await probeOnce().timeout(_syncLooks, onTimeout: () {});
    }
    final c = client;
    if (!isConnected || c == null) {
      return computerSlept != null ? '$name is asleep' : 'Couldn’t reach $name';
    }
    if (c.linkBlocked case final why?) return 'Not syncing: $why';
    final Map<String, Object?> info;
    final t0 = _clock.elapsed;
    try {
      info = await c.ping(timeout: const Duration(seconds: 5));
      c.rttMs = (_clock.elapsed - t0).inMilliseconds;
    } catch (e) {
      debugPrint('sync now: $e');
      return '$name didn’t answer';
    }
    if (!identical(client, c) || info['authorized'] != true) {
      return 'Couldn’t sync with $name';
    }
    // Its other devices: one older than this doesn't know the word.
    _live?.send(const {'t': 'sync'});
    _poke('transfers');
    unawaited(_shareWithMac(c, info));
    if (!_macSyncs) return 'Connected to $name';
    final r = await librarySync!.current;
    return r == null ? 'Couldn’t sync with $name' : r.said;
  }

  // ── Find Mac and manual connect (user taps) ────────────────────────────────

  String? _outcome([String how = '']) {
    final s = discoveredServer;
    if (s == null) return null;
    if (isConnected) return 'Connected to ${s['name']} (${s['ip']})$how.';
    if (pinPromptOpen) {
      return 'Found ${s['name']} (${s['ip']})$how. Enter the PIN shown on '
          'the computer.';
    }
    return null;
  }

  /// The "Find Mac" / "Test connection" button: wake the link, then try each
  /// path in turn (USB and the saved address, the broadcast query, the /24
  /// sweep) and say what it learned.
  Future<String> findMac() async {
    if (!_enabled || isAsleep) await start();
    touch();
    _pinDeclined.clear();
    remote?.askAgain();
    _net.slept.clear();

    final c = client;
    if (isConnected && c != null) {
      final t0 = _clock.elapsed;
      try {
        await c.ping(timeout: const Duration(seconds: 3));
        final ms = (_clock.elapsed - t0).inMicroseconds / 1000;
        final o = _outcome()!;
        return '${o.substring(0, o.length - 1)} · answered in '
            '${ms.round()} ms.';
      } catch (e) {
        _setDisconnected('The computer stopped responding');
        debugPrint('test ping failed: $e');
      }
    }

    await probeOnce();
    if (_outcome() case final found?) return found;

    // A fresh listener re-reports at once, even a Mac it heard recently.
    _stopListener();
    _startListener();
    final deadline = _clock.elapsed + _findQueryWait;
    while (_clock.elapsed < deadline) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (_outcome() case final found?) return found;
    }

    final myIp = await _localIp();
    final ports = [defaultCompanionPort];
    final cached = _prefPort();
    if (!ports.contains(cached)) ports.add(cached);
    for (final port in ports) {
      for (final h in await _sweep(myIp, port)) {
        try {
          await handleDiscoveredServer({
            'ip': h,
            'port': port,
          }, interactive: true);
        } catch (_) {
          continue;
        }
        final found = _outcome(
          ' by scanning: this network blocks discovery broadcasts, so the '
          'address is saved for next time',
        );
        if (found != null) return found;
      }
    }

    final onLan = isPrivateIpv4(myIp) && !myIp.startsWith('127.');
    if (!onLan) {
      return "This phone isn't on a local network (its address is $myIp). "
          "Join the computer's Wi-Fi, or use $_ownLink.";
    }
    return 'No computer answered. This phone is $myIp. Check Companion Server is '
        'on; if the address the computer shows starts differently, the two '
        "aren't on the same network. If it matches, type it under Add a computer: "
        'when that fails too, this network keeps devices apart, and only '
        '$_ownLink will work.';
  }

  /// How long [findNearby] listens; computers answer a question at once and
  /// speak every 2 s by themselves.
  static const _nearbyWait = Duration(seconds: 3);

  /// The computers on this network this phone isn't paired with, new servers
  /// first. The link in use stays as it is, and none of this phone's keys is
  /// shown to a computer only heard of.
  Future<List<NearbyComputer>> findNearby() async {
    touch();
    final heard = <String, (String, int)>{};
    void hear(String h, int p) {
      if (h.isNotEmpty && !_loopback.contains(h)) heard['$h:$p'] = (h, p);
    }

    void onBeacon(Map<String, Object?> s) =>
        hear('${s['ip'] ?? ''}', _toPort(s['port']));
    final l =
        _listenerFactory?.call(onBeacon) ??
        BeaconListener(onDeviceFound: onBeacon, localIp: _askFrom);
    // One at a time: an answer reaches a single listener.
    _stopListener();
    try {
      await l.start();
      await Future<void>.delayed(_nearbyWait);
    } finally {
      l.stop();
      if (_enabled && !isAsleep && !isConnected) _startListener();
    }
    var found = await _strangers(heard.values);
    if (found.isEmpty) {
      // A network that drops broadcasts: every address is tried.
      final me = await _localIp();
      if (isPrivateIpv4(me) && !_loopback.contains(me)) {
        for (final h in await _sweep(me, defaultCompanionPort)) {
          hear(h, defaultCompanionPort);
        }
        found = await _strangers(heard.values);
      }
    }
    return found;
  }

  Future<List<NearbyComputer>> _strangers(Iterable<(String, int)> at) async {
    final mine = <String>{
      if (isConnected && client != null) '${client!.host}:${client!.port}',
      for (final k in known.all) '${k.host}:${k.port}',
      for (final d in household)
        if (known.all.any((k) => k.uid == d.uid) || joining.waitsFor(d.uid))
          ...d.addrs,
    };
    final name = await _deviceNameOf();
    final asked = await Future.wait([
      for (final (h, p) in at)
        if (!mine.contains('$h:$p'))
          () async {
            try {
              final i = await _newClient(
                h,
                p,
                null,
                name,
              ).ping(timeout: const Duration(seconds: 2));
              if (i['status'] != 'ok') return null;
              return NearbyComputer(
                name: _firstNonEmpty([i['name']], 'Mai An Companion'),
                host: h,
                port: p,
                os: i['device'] as String?,
                role: DeviceRole.parse(i['role']),
                isNew: i['setup'] == true,
              );
            } catch (_) {
              return null;
            }
          }(),
    ]);
    int rank(NearbyComputer c) => c.isNew
        ? 0
        : c.role == DeviceRole.server
        ? 1
        : 2;
    return asked.nonNulls.toList()..sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : a.name.compareTo(b.name);
    });
  }

  // ── a new server (H2) ──────────────────────────────────────────────────────

  /// The connected server still asks what it keeps, and where.
  bool get serverAsks => isConnected && discoveredServer?['setup'] == true;

  /// This phone was just paired with a server that [serverAsks]: the app
  /// shows the questions.
  void Function()? onServerAsks;

  /// How big the library is, null while it can't be read (tests set
  /// [sizeOfLibrary]).
  Future<int?> Function()? sizeOfLibrary;
  Future<int?> librarySize() async {
    try {
      return await (sizeOfLibrary?.call() ??
          librarySync?.repository()?.librarySize());
    } catch (e) {
      debugPrint('library size: $e');
      return null;
    }
  }

  /// What it asks. Answered meanwhile (on its page, or by another phone), it
  /// stops asking here too.
  Future<ServerSetup> serverSetup() async {
    final c = client;
    if (!isConnected || c == null) throw const SocketException('Not connected');
    final s = await c.serverSetup();
    if (!s.due) _serverAnswered(c);
    return s;
  }

  /// Answers it. Null once it is set up, else why not, in words.
  Future<String?> setUpServer(
    SyncChoice choice, {
    FormatProfile quality = FormatProfile.original,
    String? place,
  }) async {
    final c = client;
    if (!isConnected || c == null) {
      return 'The server is out of reach just now.';
    }
    try {
      await c.setUpServer({
        'choice': choice.wire,
        'format': quality.wire,
        'place': ?place,
      });
    } on CompanionHttpError catch (e) {
      // Set up already: nothing left to ask here.
      if (e.status == 409) {
        _serverAnswered(c);
        host.snack(e.message, icon: SyncIcon.check);
        return null;
      }
      return e.message;
    } catch (e) {
      debugPrint('set up server: $e');
      return 'The server didn’t answer. Try again.';
    }
    if (identical(client, c)) {
      discoveredServer = {...?discoveredServer, 'keeps': choice.wire};
    }
    _serverAnswered(c);
    host.snack('${macName('The server')} is ready', icon: SyncIcon.check);
    return null;
  }

  void _serverAnswered(CompanionClient c) {
    if (!identical(client, c)) return;
    _noteSetup(false);
  }

  void _noteSetup(bool asks) {
    if (asks == serverAsks) return;
    discoveredServer = {...?discoveredServer, 'setup': asks};
    notifyListeners();
  }

  Future<String> connectManual(String h, int port) async {
    if (!_enabled || isAsleep) await start();
    touch();
    try {
      await handleDiscoveredServer({'ip': h, 'port': port}, interactive: true);
    } catch (e) {
      return explainConnectError(e, h, port);
    }
    return _outcome() ??
        "$h:$port answered, but the connection didn't complete.";
  }

  // ── PIN pairing ────────────────────────────────────────────────────────────

  /// The computers, by name, whose PIN the user did not give: not asked
  /// for again until they look for a computer themselves, or the app starts
  /// anew.
  final _pinDeclined = <String>{};

  /// Whether a computer found on its own may ask for its PIN. A phone that
  /// has its computers is only asked by one of those (it lost the pairing)
  /// or one it is plugged into, never by whoever else is on the Wi-Fi.
  bool _mayAskPin(String name, String h, Object? uid) {
    if (_pinDeclined.contains(name)) return false;
    if (known.all.isEmpty || _loopback.contains(h)) return true;
    return h == _pref('companion_paired_host', '') ||
        known.all.any((k) => k.host == h || (k.uid.isNotEmpty && k.uid == uid));
  }

  void _promptPin(String name, String h, int port, {bool server = false}) {
    if (pinPromptOpen) return;
    final p = _pinPrompt = PinPrompt._(this, name, h, port, server: server);
    host.showPinPrompt(p);
  }

  /// The UI's PIN dialog went away. Not paired: see [_pinDeclined].
  void pinPromptClosed(PinPrompt p) {
    if (!identical(_pinPrompt, p)) return;
    _pinPrompt = null;
    if (!p.paired) _pinDeclined.add(p.name);
    notifyListeners();
  }

  Future<String?> _pairWithPin(PinPrompt p, String pin) async {
    pin = pin.trim();
    if (pin.length != 4 || !RegExp(r'^[0-9]{4}$').hasMatch(pin)) {
      return 'Please enter the 4-digit PIN.';
    }
    final c = _newClient(p.host, p.port, null, await _deviceNameOf());
    await rememberCurrent();
    try {
      final token = await c.pair(pin, device: await librarySync?.deviceUid());
      await _savePref('companion_paired_token', token);
      final info = await c.ping(timeout: const Duration(seconds: 3));
      p.paired = true;
      touch();
      host.dismissPinPrompt(p);
      pinPromptClosed(p);
      _setConnected(c, info);
      host.snack('Connected to ${p.name}', icon: SyncIcon.check);
      if (serverAsks) onServerAsks?.call();
      return null;
    } on CompanionAuthError {
      return 'Incorrect PIN. Check the code on your computer '
          '(it changes after 5 wrong tries).';
    } on CompanionHttpError catch (e) {
      return e.status == 429 ? e.message : 'Connection failed: $e';
    } catch (e) {
      return 'Connection failed: $e';
    }
  }

  // ── QR pairing (remote link) ───────────────────────────────────────────────

  /// Pair with the Mac whose code was scanned, from anywhere, then connect
  /// over the remote link. Null when paired, else why not.
  Future<String?> pairByCode(P2pPairCode code) async {
    final r = remote;
    if (r == null || !r.available) {
      return "This phone can't use the remote link.";
    }
    final sameMac = r.macId == code.id;
    await rememberCurrent();
    if (isConnected) _setDisconnected('Pairing by QR code');
    final Map<String, Object?> res;
    try {
      res = await r.pair(
        code,
        deviceName: await _deviceNameOf(),
        device: await librarySync?.deviceUid(),
      );
    } on P2pError catch (e) {
      return e.message;
    } catch (e) {
      return 'Pairing failed: $e';
    }
    await _savePref('companion_paired_token', res['token']);
    final name = '${res['server_name'] ?? code.name ?? 'Mai An Companion'}';
    await _savePref('companion_paired_name', name);
    if (!sameMac) {
      // Another Mac's address would answer "not authorized" and ask for
      // its PIN. At home, the beacon finds this one's.
      await _savePref('companion_paired_host', '');
      await _savePref('companion_paired_port', defaultCompanionPort);
    }
    touch();
    if (!_enabled || isAsleep) await start();
    final port = r.port;
    if (port != null && !isConnected) {
      try {
        await handleDiscoveredServer({
          'ip': '127.0.0.1',
          'port': port,
        }, interactive: true);
      } catch (e) {
        debugPrint('QR pairing: first connect failed: $e');
      }
    }
    host.snack(
      isConnected ? 'Paired with $name' : 'Paired with $name; connecting…',
      icon: SyncIcon.check,
    );
    if (serverAsks) onServerAsks?.call();
    return null;
  }

  // ── heartbeat and transfers ────────────────────────────────────────────────

  Future<void> _heartbeatOnce({
    bool background = false,
    bool recheckOnMiss = false,
  }) async {
    final c = client;
    if (!isConnected || c == null) return;
    final Map<String, Object?> info;
    c.streamCacheBytes = streamer?.cache.knownUsage;
    final t0 = _clock.elapsed;
    try {
      info = await c.ping(timeout: const Duration(seconds: 3));
      c.rttMs = (_clock.elapsed - t0).inMilliseconds;
    } catch (e) {
      if (!identical(client, c)) return;
      _misses++;
      _journal('keepalive.miss', {
        'n': _misses,
        'live': isLive,
        'background': background,
        'error': '$e'.split('\n').first,
      });
      if (_misses >= (isLive ? _missesBeforeDropLive : _missesBeforeDrop)) {
        _setDisconnected('The computer stopped responding');
        if (recheckOnMiss && _attending) unawaited(probeOnce());
      } else if (recheckOnMiss && !host.inBackground) {
        await _checkNow(
          'remote player resumed',
          timeout: viaRemote(c)
              ? _tunnelPingTimeout
              : const Duration(seconds: 2),
        );
      }
      return;
    }
    if (!identical(client, c)) return;
    _misses = 0;
    _notePing(info);
    if (info['authorized'] != true) {
      // The Mac reset pairing (or lost its token): ours is dead.
      await _dropCurrent();
      _setDisconnected('Pairing was revoked on the computer');
      return;
    }
    _offer(c, info);
    _notePlaces(info);
    if (info.containsKey('lan_trusted')) {
      _lanTrusted = info['lan_trusted'] == true;
      _lanCanTrust = info['lan_can_trust'] == true;
    } else if (!viaRemote(c) && !_onCable()) {
      _lanTrusted = true;
      _lanCanTrust = false;
    }
    // Set up meanwhile, on its page or by another phone.
    _noteSetup(info['setup'] == true);
    _macLive = (info['live'] as num? ?? 0) >= 1;
    final blocked = c.linkBlocked != null;
    if (blocked != _linkWasBlocked) {
      _linkWasBlocked = blocked;
      notifyListeners();
    }
    if (blocked) {
      _syncLive();
      return;
    }
    unawaited(_shareWithMac(c, info));
    _syncLive();
    await refreshLinkCost();
    unawaited(offload?.maybeAuto());
    await _flushAcks();
    if (background) {
      await _backgroundTransferCheck();
    } else {
      await checkPendingTransfers(promptUser: true);
    }
    // Prefer a live USB cable even if the initial plug-in probe missed.
    if (_attending) {
      if (_cablePort?.value case final p? when !_onCable()) {
        unawaited(handleDiscoveredServer({'ip': '127.0.0.1', 'port': p}));
      } else {
        await _tryHomePath(info);
        await _askOthers();
        await _tellOthers();
        await _preferBetter();
      }
    }
    // The tunnel's path settles after connecting (relayed → direct): the
    // Sync screen and the notification show the one in use.
    final label = viaRemote() ? remote?.pathLabel : null;
    if (viaRemote()) {
      final metered = linkCost?.metered;
      unawaited(
        remote?.notePath(
          kind: metered == null ? null : (metered ? 'mobile data' : 'Wi-Fi'),
        ),
      );
    }
    // The journal keeps a change of path, not each new round trip on the
    // same one.
    final kind = label?.split(' · ').first;
    if (kind != _pathKind) {
      _journal('path', {'link': 'remote', 'label': label, 'was': _pathKind});
      _pathKind = kind;
    }
    if (label != _pathLabel) {
      _pathLabel = label;
      notifyListeners();
    }
  }

  /// The tunnel's path as shown ("relayed · 80 ms"), and its kind as last
  /// journalled ("relayed").
  String? _pathLabel, _pathKind;
  Duration? _homeCheckedAt;

  /// Over the remote link, back on the Mac's network: move to the LAN.
  /// Tries the saved address and the Mac's own addresses (its ping's
  /// `lan`) that share this phone's /24, at most every [_homeCheckEvery].
  /// Never prompts: an address that answers unpaired isn't this Mac.
  /// [near]: the tunnel itself runs over a home address.
  Future<void> _tryHomePath(
    Map<String, Object?> info, {
    bool near = false,
  }) async {
    if (!viaRemote() || !(near || await _lanInReach())) return;
    // Never downgrade an encrypted tunnel to plaintext HTTP on a public,
    // untrusted, or captive-portal Wi-Fi network.
    if (captivePortal || info['lan_trusted'] == false || _lanTrusted == false) {
      return;
    }
    final now = _clock.elapsed;
    final last = _homeCheckedAt;
    if (last != null && now - last < _homeCheckEvery) return;
    _homeCheckedAt = now;
    String me;
    try {
      me = await _localIp();
    } catch (_) {
      return;
    }
    if (!isPrivateIpv4(me) || me.startsWith('127.')) return;
    final port = _prefPort();
    final saved = _pref('companion_paired_host', '')! as String;
    final lan = info['lan'];
    final hosts = <String>{
      if (lan is List)
        for (final h in lan)
          if (h is String && _sameSlash24(me, h)) h,
      if (saved.isNotEmpty && !_loopback.contains(saved)) saved,
    }.take(3);
    final found = await _firstOf([
      for (final h in hosts) _ask(h, port, _token),
    ]);
    if (found == null || !viaRemote()) return;
    await handleDiscoveredServer(
      {'ip': found.client.host, 'port': port},
      prompt: false,
      answer: found,
    );
  }

  /// What the Mac gets from the phone: the library sync round (4.5), the
  /// health report every `health_every` seconds, and the asks the Mac made
  /// that only the phone can do (its ping's `library.ops`): a smart playlist
  /// filled, a live one refilled, a walk extended.
  Future<void> _shareWithMac(
    CompanionClient c,
    Map<String, Object?> info,
  ) async {
    _macSyncs = info['sync'] is Map && librarySync != null;
    if (_macSyncs) {
      unawaited(
        librarySync!
            .run(
              c,
              stop: () => !identical(client, c),
              keepFormat: keepHere.format,
            )
            // Messages the computer took or delivered show now, not after
            // the songs to keep have been fetched.
            .then((_) => unawaited(friends?.syncArrived()))
            .then((_) => refreshHousehold())
            .then((_) => fillKeep())
            .then((_) => _meetLogins(c))
            // The household key may just have come.
            .then((_) => friends?.tick()),
      );
    }
    final lib = companionLibrary;
    final mac = info['library'];
    if (lib == null || mac is! Map) return;
    if (_sharing) {
      // A poke landed mid-share: go again once this one is done.
      _shareAgain = true;
      return;
    }
    _sharing = true;
    try {
      final every = Duration(
        seconds: (info['health_every'] as num?)?.toInt() ?? 300,
      );
      final now = _clock.elapsed;
      if (_healthAt == null || now - _healthAt! >= every) {
        _healthAt = now;
        await c.postHealth(await lib.health());
      }
      if (((mac['ops'] as num?) ?? 0) > 0) {
        final ops = await c.libraryOps();
        if (ops.isNotEmpty) {
          final results = await lib.apply(ops);
          await c.ackLibraryOps(results);
          // What it made is the library's now: the Mac gets it by sync.
          if (_macSyncs) {
            unawaited(
              librarySync!.run(
                c,
                stop: () => !identical(client, c),
                keepFormat: keepHere.format,
              ),
            );
          }
          final ok = results.where((r) => r['ok'] == true).length;
          if (ok > 0) {
            host.snack(
              ok == 1
                  ? 'A playlist was made on the computer'
                  : '$ok playlists were made on the computer',
              icon: SyncIcon.sync,
            );
          }
        }
      }
    } catch (e) {
      debugPrint('sharing with the Mac failed: $e');
    } finally {
      _sharing = false;
      if (_shareAgain) {
        _shareAgain = false;
        _poke('library');
      }
    }
  }

  // ── the live link (Companion v3) ───────────────────────────────────────────

  bool get _liveWanted =>
      _enabled &&
      !isAsleep &&
      isConnected &&
      client != null &&
      _macLive &&
      (!host.inBackground || _keepUp);

  /// The last heartbeat found the link protocols mismatched.
  bool _linkWasBlocked = false;

  /// Open or close the link to match [_liveWanted]; [why] tells the Mac
  /// why it closes (see [LiveLink.stop]).
  void _syncLive({String why = 'Bye'}) {
    final c = client;
    if (!_liveWanted || c == null || c.linkBlocked != null) {
      _stopLive(why);
      return;
    }
    final headers = c.headers();
    final url = 'ws://${c.host}:${c.port}/api/v1/live';
    final key = '$url ${headers['Authorization'] ?? ''}';
    if (_live != null && _liveKey == key) return;
    final moving = _live;
    if (moving != null && moving.up) {
      // Make before break: the old link stays until this one is up.
      _endHandoff();
      _handoff = moving;
      _live = null;
      final done = _handoffDone = Completer<void>();
      _liveClosing = done.future;
      _handoffTimer = Timer(_handoffWait, _endHandoff);
    } else {
      _stopLive();
    }
    _liveKey = key;
    late final LiveLink link;
    link = LiveLink(
      url: url,
      headers: headers,
      device: c.deviceName,
      capabilities: () => rpc.can,
      sleeps: Platform.isIOS,
      metered: () => phoneMetered,
      reach: () => p2pReach(remote?.status() ?? const {}),
      onFrame: (f) => _onLiveFrame(f, link),
      onState: (up, {required reconnected}) =>
          _onLinkState(link, up, reconnected: reconnected),
      onGoodbye: (why) {
        if (identical(link, _live)) goodbye(why);
      },
      backoff: _liveBackoff ?? LiveLink.defaultBackoff,
    );
    _live = link..start();
  }

  /// The old path's link goes (the new one is up, it waited too long, or
  /// the link is let go), telling the Mac the phone is moving.
  void _endHandoff([String why = 'moving']) {
    final h = _handoff, done = _handoffDone;
    _handoff = null;
    _handoffDone = null;
    _handoffTimer?.cancel();
    _handoffTimer = null;
    if (h == null) {
      done?.complete();
      return;
    }
    final closing = h.stop(why).catchError((_) {});
    if (done != null) unawaited(closing.whenComplete(done.complete));
  }

  /// [link]'s state: the current link's goes to [_onLiveState]; the old
  /// path's, during a move, only ends the move when it drops (no retry:
  /// the new path is the one wanted).
  void _onLinkState(LiveLink link, bool up, {required bool reconnected}) {
    if (!identical(link, _live)) {
      if (!up && identical(link, _handoff)) _endHandoff();
      return;
    }
    if (up) _endHandoff();
    _onLiveState(up, reconnected: reconnected);
  }

  /// The last live link's close, until it has gone out.
  Future<void> _liveClosing = Future.value();

  void _stopLive([String why = 'Bye']) {
    _endHandoff(why);
    final l = _live;
    _live = null;
    _liveKey = null;
    _pokeTimer?.cancel();
    _pokeTimer = null;
    _pokes.clear();
    rpc.cancelAll();
    _nowShare?.detach();
    _queueShare?.detach();
    if (l != null) _liveClosing = l.stop(why).catchError((_) {});
  }

  void _onLiveState(bool up, {required bool reconnected}) {
    debugPrint('Companion live link ${up ? 'up' : 'down'}');
    _journal(up ? 'live.up' : 'live.down', {'reconnected': reconnected});
    if (up) {
      _nowShare?.attach((f) => _live?.send(f));
      _queueShare?.attach((f) => _live?.send(f));
    } else {
      rpc.cancelAll();
      _nowShare?.detach();
      _queueShare?.detach();
      _liveDropped();
    }
    notifyListeners();
    if (up) unawaited(offload?.maybeAuto(force: true));
    // Pokes sent while the socket was down are lost: catch up.
    if (up && reconnected) {
      _poke('transfers');
      _poke('library');
    }
  }

  /// A frame from the Mac over [from]. Answers go back over the link the
  /// question came on while it is up (during a move the Mac still waits
  /// there), else over the current one.
  void _onLiveFrame(Map<String, Object?> f, [LiveLink? from]) {
    void reply(Map<String, Object?> frame) =>
        (from != null && from.up ? from : _live)?.send(frame);
    switch (f['t']) {
      case 'call':
        touch();
        final mac = _macName('');
        // Distinguish a control that reached a hidden phone from one lost
        // in transit. Never journal RPC payloads, song paths or identities.
        const controls = {
          'player.next',
          'player.previous',
          'player.play',
          'player.pause',
          'player.toggle',
          'player.seek',
          'queue.hand_over',
          'queue.take_over',
        };
        final method = f['m'];
        final trace = host.inBackground && controls.contains(method);
        if (trace) _journal('control.received', {'method': method});
        rpc.handleCall(f, (response) {
          reply(response);
          if (trace && response['t'] == 'result') {
            _journal('control.result', {
              'method': method,
              'ok': response['ok'] == true,
            });
          }
        }, device: mac.isEmpty ? null : mac);
      case 'cancel':
        rpc.handleCancel(f, reply);
      case 'poke':
        touch();
        _poke('${f['what']}');
      // Whether a Companion page is open on the Mac: without one, the
      // now-playing ticks rest (A4, quiet while reachable).
      case 'watch':
        _nowShare?.watched = f['on'] != false;
      // The Mac moves the remote link to another relay (A6) in a moment:
      // follow it. Over the tunnel, this connection ends with it.
      case 'p2p':
        final r = remote;
        if (r != null) {
          final carried = viaRemote();
          unawaited(
            r.useRelay(f['relay'], restart: true).then((_) {
              if (carried && !viaRemote() && isConnected) {
                _setDisconnected('The computer changed its relay');
              }
            }),
          );
        }
      // 5.3 direct first: the computer's addresses changed (a new public
      // address): the next dial goes straight there.
      case 'p2p.addrs':
        remote?.useReach(f['reach']);
        unawaited(remote?.useAddrs(f['id'], f['addrs']));
      case 'net.trust':
        _lanTrusted = f['lan_trusted'] == true;
        _lanCanTrust = f['lan_can_trust'] == true;
        notifyListeners();
        if (_lanTrusted == true && viaRemote() && !captivePortal) {
          _homeCheckedAt = null;
          unawaited(
            _tryHomePath({'lan': f['lan'], 'lan_trusted': true}, near: true),
          );
        } else if (_lanTrusted == false &&
            !viaRemote() &&
            !_onCable() &&
            (remote?.enrolled ?? false)) {
          unawaited(_switchToEncrypted());
        }
      case 'cmd' when QueueShare.ops.contains(f['op']):
        touch();
        final q = _queueShare;
        if (q == null) {
          reply({
            't': 'ack',
            'id': f['id'],
            'ok': false,
            'error': 'The player is not ready',
          });
        } else {
          unawaited(q.handle(f).then(reply));
        }
      case 'cmd':
        touch();
        final share = _nowShare;
        reply(
          share != null
              ? share.handle(f)
              : {
                  't': 'ack',
                  'id': f['id'],
                  'ok': false,
                  'error': 'The player is not ready',
                },
        );
    }
  }

  /// Pokes in a burst (several edits in a row) run once, together.
  void _poke(String what) {
    if (!const {'transfers', 'library', 'update', 'health'}.contains(what)) {
      return;
    }
    _pokes.add(what);
    _pokeTimer ??= Timer(const Duration(milliseconds: 150), () {
      _pokeTimer = null;
      unawaited(_runPokes());
    });
  }

  /// What the Mac said is waiting, fetched over the usual REST endpoints.
  Future<void> _runPokes() async {
    final what = Set.of(_pokes);
    _pokes.clear();
    final c = client;
    if (!isConnected || c == null || what.isEmpty) return;
    try {
      if (what.contains('transfers') && c.linkBlocked == null) {
        if (host.inBackground) {
          await _backgroundTransferCheck();
        } else {
          await checkPendingTransfers(promptUser: true);
        }
      }
      // 'health': the Mac's Devices page asked for a fresh report now.
      if (what.contains('health')) _healthAt = null;
      if (what.contains('library') ||
          what.contains('update') ||
          what.contains('health')) {
        final info = await c.ping(timeout: const Duration(seconds: 3));
        if (info['authorized'] != true || !identical(client, c)) return;
        // In the background only while reachable: the offer then comes
        // as a notification (AppSyncHost.showAppUpdatePrompt).
        if (what.contains('update') && (!host.inBackground || _reachable)) {
          _offer(c, info);
        }
        if ((what.contains('library') || what.contains('health')) &&
            c.linkBlocked == null) {
          await _shareWithMac(c, info);
        }
      }
    } catch (e) {
      debugPrint('live poke ($what) failed: $e');
    }
  }

  /// Liveness and the transfer poll. Without it a Mac that quit or slept
  /// stayed "Connected" forever and every action failed.
  Future<void> _heartbeatLoop() async {
    final gen = _heartbeatGen = _gen;
    while (_enabled && !isAsleep && gen == _gen) {
      await Future<void>.delayed(_heartbeatInterval);
      if (gen != _gen || !_enabled || isAsleep) break;
      // Before the background skip, so a pocketed phone stops too.
      if (await _maybeSleep()) break;
      if (host.inBackground) onOutOfSight?.call();
      _letGoIfUnused();
      _watchRelay();
      // The live socket is the liveness witness: REST only now and then.
      if (_quietTick()) continue;
      if (host.inBackground && _keepUp) {
        // Playing or reachable in the background: liveness as in the
        // foreground, so a Mac that restarts is found again and the live
        // link comes back.
        try {
          await _heartbeatOnce(background: true);
        } catch (e) {
          debugPrint('heartbeat failed: $e');
        }
        continue;
      }
      if (host.inBackground) {
        final now = _clock.elapsed;
        final last = _bgPolledAt;
        if (last == null || now - last >= _bgTransferPoll) {
          _bgPolledAt = now;
          try {
            await _backgroundTransferCheck();
          } catch (e) {
            debugPrint('background transfer check failed: $e');
          }
          // Playing in the background with the link up: may analyse too.
          unawaited(offload?.maybeAuto());
        }
        continue;
      }
      try {
        await _heartbeatOnce();
      } catch (e) {
        debugPrint('heartbeat failed: $e');
      }
    }
    if (_heartbeatGen == gen) _heartbeatGen = null;
  }

  /// The Mac's pending transfers, minus those already handed to the queue;
  /// with [promptUser] in the foreground, auto-accepted or offered.
  Future<List<Map<String, Object?>>> checkPendingTransfers({
    bool promptUser = false,
  }) async {
    final c = client;
    if (c == null || !isConnected) return const [];
    List<Map<String, Object?>> transfers;
    try {
      transfers = await c.getPendingTransfers();
    } on CompanionAuthError {
      await _dropCurrent();
      _setDisconnected('Pairing was revoked on the computer');
      return const [];
    } catch (e) {
      debugPrint('Failed checking pending transfers: $e');
      return const [];
    }
    final before = pendingFromMac;
    _waitingIds = {
      for (final t in transfers)
        if (_truthy(t['id'])) '${t['id']}',
    };
    if (pendingFromMac != before) notifyListeners();
    bool fresh(Map<String, Object?> t) => !_inFlightIds.contains('${t['id']}');
    transfers = transfers.where(fresh).toList();
    // The path first: the check right after connecting comes before any
    // heartbeat has looked.
    if (transfers.isNotEmpty) await refreshLinkCost();
    final held = heavy(automatic: true) == HeavyVerdict.wait;
    if ((held ? transfers.length : 0) != heldForHome) {
      heldForHome = held ? transfers.length : 0;
      notifyListeners();
    }
    // Held for home: no download, no dialog; the Sync screen says so.
    if (held) return transfers;
    bool canPrompt() => promptUser && !transferPromptOpen && !host.inBackground;
    if (transfers.isNotEmpty && canPrompt()) {
      final n = _autoAccept(transfers);
      if (n > 0) {
        host.snack(
          'Receiving ${_plural(n, 'track')} from ${_macName()}',
          icon: SyncIcon.download,
        );
        transfers = transfers.where(fresh).toList();
      }
    }
    if (transfers.isNotEmpty && canPrompt()) {
      final ids = {
        for (final t in transfers)
          if (_truthy(t['id'])) '${t['id']}',
      };
      if (ids.difference(_promptedTransferIds).isNotEmpty) {
        touch(); // the Mac sent something new: that's use
        _promptedTransferIds.addAll(ids);
        _promptTransfers(transfers);
      }
    }
    return transfers;
  }

  /// In the background no dialog can show, so new transfers are announced
  /// by a notification that opens the Sync screen. Neither a miss on
  /// failure nor use.
  Future<void> _backgroundTransferCheck() async {
    var transfers = await checkPendingTransfers();
    if (heldForHome > 0) return;
    if (transfers.isNotEmpty && _autoAccept(transfers) > 0) {
      // The download queue's own notification takes it from here.
      transfers = [
        for (final t in transfers)
          if (!_inFlightIds.contains('${t['id']}')) t,
      ];
    }
    final ids = {
      for (final t in transfers)
        if (_truthy(t['id'])) '${t['id']}',
    };
    final fresh = ids
        .difference(_promptedTransferIds)
        .difference(_notifiedTransferIds);
    if (fresh.isEmpty) return;
    _notifiedTransferIds.addAll(fresh);
    postAlert(
      'transfers',
      '${_macName('Your computer')} has ${_plural(ids.length, 'track')} for you',
      'Tap to review and download them.',
      navigateTo: 'sync:transfers',
      urgent: true,
      icon: 'sync',
    );
  }

  /// Hand transfers to the download queue. Returns how many were queued.
  int downloadTransfers(List<Map<String, Object?>> transfers) {
    final c = client;
    final q = host.queue;
    if (c == null || q == null) return 0;
    final items = <Map<String, Object?>>[];
    for (final t in transfers) {
      final id = _pyStr(t['id'], '');
      if (id.isEmpty || _inFlightIds.contains(id)) continue;
      _inFlightIds.add(id);
      items.add({
        'source': 'companion',
        'media_type': 'track',
        'id': id,
        'companion_transfer_id': id,
        if (t['song_uid'] != null) 'song_uid': t['song_uid'],
        if (t['prepared'] == true && t['quality'] != null)
          'sender_format': t['quality'],
        if (t['requested_quality'] != null)
          'requested_format': t['requested_quality'],
        if (t['conversion_note'] != null)
          'conversion_note': t['conversion_note'],
        'url': c.streamUrl(t),
        'ui_title': t['title'],
        'ui_subtitle': t['artist'],
        'title': t['title'],
        'artist': t['artist'],
        'album': t['album'],
        'dsp_features': t['dsp_features'],
        'quality_label': transferQualityLabel(t),
      });
    }
    if (items.isNotEmpty) {
      touch();
      q.enqueueMany(items, qualityTier: 'original');
    }
    notifyListeners();
    return items.length;
  }

  /// The download queue reports how a companion job ended.
  void onTransferFinished(String transferId, {required bool ok}) {
    _inFlightIds.remove(transferId);
    touch();
    if (ok) {
      _autoFailures.remove(transferId);
      _waitingIds = _waitingIds.difference({transferId});
      _unackedIds.add(transferId);
      // The ack goes out before a closed app lets the link go.
      unawaited(_flushAcks().whenComplete(_transfersChanged));
    } else {
      // Offered again on the next poll (asking, once auto-accept gave up).
      _autoFailures[transferId] = (_autoFailures[transferId] ?? 0) + 1;
      _promptedTransferIds.remove(transferId);
      _transfersChanged();
    }
    notifyListeners();
  }

  // ── auto-accept ────────────────────────────────────────────────────────────

  String _macName([String fallback = 'your computer']) => _firstNonEmpty([
    discoveredServer?['name'],
    _pref('companion_paired_name', ''),
  ], fallback);

  /// The name the menus use (send.py `companion_target`).
  String macName([String fallback = 'computer']) => _macName(fallback);

  /// The connected computer's OS ("macOS", "Linux"), or null.
  String? get computerOs {
    final os = discoveredServer?['os'];
    return os is String && os.trim().isNotEmpty ? os.trim() : null;
  }

  /// Whether the connected computer is a Companion or the server (5.0
  /// D2.1). A computer before 5.0 says nothing: it is a Companion.
  DeviceRole get computerRole => DeviceRole.parse(discoveredServer?['role']);

  /// Whether the connected computer keeps every song (Mirror, or Mirror at
  /// lower res; 5.3 H4): then Send to it needs no button.
  bool get computerKeepsAll => switch (discoveredServer?['keeps']) {
    'mirror' || 'lower' => true,
    _ => false,
  };

  /// Send to (computer) (5.3 H4): marks
  /// the songs of this phone's files [paths] on the connected computer,
  /// which gets them itself, by streaming them from this phone (or any
  /// device that has them) over Wi-Fi or the cable. Says how it went.
  Future<String> keepOnComputer(List<String> paths) async {
    final mac = _macName();
    final c = client;
    final repo = librarySync?.repository();
    if (c == null || !isConnected) return '$mac isn\'t connected';
    if (repo == null) return 'The library isn\'t open yet';
    final uids = (await repo.songUidsAt(paths)).values.toSet().toList();
    final notListed = paths.length - uids.length;
    if (uids.isEmpty) {
      return 'Not in the shared library yet: try again after the next sync';
    }
    try {
      final r = await c.keepSongs(uids);
      if (r['choice'] case final String choice) {
        discoveredServer = {...?discoveredServer, 'keeps': choice};
      }
      final unknown = (r['unknown'] as List?)?.length ?? 0;
      final marked = uids.length - unknown;
      final skipped = notListed + unknown;
      final tail = skipped > 0 ? ' · $skipped not listed there yet' : '';
      if (marked == 0) return '$mac doesn\'t list these songs yet';
      if (computerKeepsAll) {
        return '$mac keeps every song: ${marked == 1 ? 'it comes' : 'they come'} '
            'on its own$tail';
      }
      return 'Sending ${_plural(marked, 'song')} to $mac · it gets '
          '${marked == 1 ? 'it' : 'them'} over Wi-Fi or '
          '${_iphone ? 'Personal Hotspot' : 'the cable'}$tail';
    } on CompanionAuthError {
      await _dropCurrent();
      _setDisconnected('Pairing was revoked on the computer');
      return 'Pairing was revoked on the computer';
    } on CompanionHttpError catch (e) {
      if (e.status == 404) return 'Update Mai An Companion on $mac first';
      return 'Could not reach $mac';
    } catch (e) {
      debugPrint('Send to computer failed: $e');
      return 'Could not reach $mac';
    }
  }

  /// The connected computer as a progress bar's end (L2).
  ProgressEnd get computerEnd =>
      endFor(server: computerRole == DeviceRole.server);

  /// What a transfer card to or from the connected computer looks like
  /// (PLAN_LIVE_NOTIFICATIONS.md, L0): [kind] and the direction.
  ProgressLook transferLook(
    String kind, {
    bool toComputer = true,
    List<String> phases = const [],
    bool live = false,
  }) => ProgressLook(
    kind: kind,
    from: toComputer ? ProgressEnd.phone : computerEnd,
    to: toComputer ? computerEnd : ProgressEnd.phone,
    peer: _macName(''),
    phases: phases,
    live: live,
  );

  /// Whether songs may play on the connected computer: never on the server.
  bool get computerPlays => isConnected && computerRole.plays;

  /// send.py `companion_target(...).paired`: a pairing token is saved.
  bool get isPaired => _truthy(_pref('companion_paired_token', ''));

  /// Download what the paired Mac sent without asking: sending it was the
  /// decision (5.3 C4: the Ask before receiving setting is gone). A
  /// transfer that keeps failing drops back to the dialog.
  int _autoAccept(List<Map<String, Object?>> transfers) {
    // Over a relay or mobile data they wait for a free path.
    if (heavy(automatic: true) != HeavyVerdict.go) return 0;
    final auto = [
      for (final t in transfers)
        if ((_autoFailures['${t['id']}'] ?? 0) < _autoAcceptMaxFailures) t,
    ];
    return auto.isEmpty ? 0 : downloadTransfers(auto);
  }

  /// Offer [transfers] in the dialog, with what they cost: the Sync
  /// screen's Download on a costly path.
  void promptTransfers(List<Map<String, Object?>> transfers) =>
      _promptTransfers(transfers);

  void _promptTransfers(List<Map<String, Object?>> transfers) {
    if (transferPromptOpen) return;
    // The dialog supersedes the background notification about them.
    cancelAlert('transfers');
    final p = _transferPrompt = TransferPrompt._(
      this,
      _pyStr(discoveredServer?['name'], 'Mai An Companion'),
      transfers,
    );
    host.showTransferPrompt(p);
  }

  /// [transfers] may be offered again in the dialog.
  void _forgetPrompted(List<Map<String, Object?>> transfers) =>
      _promptedTransferIds.removeAll([for (final t in transfers) '${t['id']}']);

  void transferPromptClosed(TransferPrompt p) {
    if (identical(_transferPrompt, p)) _transferPrompt = null;
  }

  Future<void> _flushAcks() async {
    final c = client;
    if (c == null || _unackedIds.isEmpty) return;
    final ids = _unackedIds.toList();
    try {
      if (await c.ackTransfers(ids)) _unackedIds.removeAll(ids);
    } catch (e) {
      debugPrint('ack failed (will retry): $e');
    }
  }

  @override
  void dispose() {
    _cablePort?.removeListener(_cableChanged);
    _gen++;
    _telling?.cancel();
    _fillRetry?.cancel();
    _changeTimer?.cancel();
    unawaited(_libraryChanges?.cancel());
    _stopListener();
    _stopLive();
    super.dispose();
  }
}

/// Python's `a or b or default` over values that are strings or null.
String _firstNonEmpty(List<Object?> values, String fallback) {
  for (final v in values) {
    if (_truthy(v)) return '$v';
  }
  return fallback;
}

bool _sameSlash24(String a, String b) {
  final x = a.split('.'), y = b.split('.');
  return x.length == 4 &&
      y.length == 4 &&
      x[0] == y[0] &&
      x[1] == y[1] &&
      x[2] == y[2];
}

int _toPort(Object? v) {
  if (v is num && v != 0) return v.toInt();
  if (v is String) return int.tryParse(v) ?? defaultCompanionPort;
  return defaultCompanionPort;
}
