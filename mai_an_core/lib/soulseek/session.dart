import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'notifier.dart';
import 'package:mai_an_core/download_workflow.dart';
import 'package:mai_an_core/formats.dart' show FormatProfile;

import 'messages.dart';
import '../sources/source_config.dart';
import 'chat.dart';
import 'engine.dart';
import 'models.dart';
import 'platform.dart';
import 'store.dart';

/// The iPhone's own Soulseek account (Keychain), kept apart from shared
/// settings and the Mac's pairing key. The phone implements it.
abstract interface class SoulseekAccountStore {
  /// Simulator fixture logins use their own saved account.
  bool get simulatorFixture;
  Future<({String username, String password})?> read();
  Future<void> save(String username, String password);
  Future<void> forget();
}

/// The engine refused because the VPN route is unverified (fail closed).
class DirectRouteException extends SoulseekEngineException {
  DirectRouteException(super.message);
}

/// Sent as `networkId` to bind the whole session to the verified tunnel.
const directVerifiedVpnNetwork = 'ios-verified-tunnel';

/// docs/SOULSEEK_INVESTIGATION.md §3: Offline → Connecting → Online →
/// Draining → Offline.
enum IPhoneSoulseekMode { direct, companion }

/// Presents pairing and explicit network selection for the Mac connection.
class IPhoneCompanionRoute {
  const IPhoneCompanionRoute({required this.open, required this.close});
  final Future<void> Function() open;
  final Future<void> Function() close;
}

enum SoulseekPhase { offline, connecting, online, draining }

/// Why going online was refused.
enum SoulseekBlock {
  disabled,
  chooseMode,
  engineMissing,
  engineUntrusted,
  credentials,
  port,
  notifications,
  noVpn,
  cooldown,
  loginFailed,
  vpnChangedWhileConnecting,

  /// Signed out because the account logged in elsewhere (D24): nothing
  /// logs in again until someone asks to.
  kicked,

  /// The other app is online on this account (D22): use it, or take over.
  inUseElsewhere,
}

/// Why a session ended.
enum OfflineReason {
  user,
  vpnLost,
  vpnChanged,
  appClosed,
  drained,
  notifications,
  engine,
  error,

  /// The account logged in elsewhere (D24).
  kicked,

  /// Nothing searched or downloaded for a while (D21).
  idle,

  /// The computer slept, locked or switched user (D21).
  computerAway,

  /// The Companion's window closed with nothing downloading (D21).
  windowClosed,

  /// The other app took over the login (D22).
  tookOver,
}

/// What a direct iPhone session does with a running album when you leave.
enum DirectLeavePolicy {
  /// Pause the album, save every partial and disconnect (the default).
  disconnect,

  /// Keep downloading one track at a time while iOS grants execution, only
  /// over a verified VPN route. Any unverified route pauses at once.
  continueOverVpn,
}

/// Why the album queue is paused.
enum DirectQueuePause {
  user,
  leftApp,
  executionEnded,
  relaunch,
  connection,
  vpnLost,
  vpnChanged,
  vpnUnverified,
  sessionEnded,

  /// The account signed in elsewhere: stays offline until the user acts.
  kicked,

  /// The engine's worker hit an unexpected error; progress is saved.
  engineError,
}

/// What the album's active file is waiting for (iPhone engine snapshot).
class DirectQueueWait {
  const DirectQueueWait({required this.phase, this.since, this.placeInQueue});

  /// connecting, requested, queuedRemotely or transferring.
  final String phase;
  final DateTime? since;
  final int? placeInQueue;

  static DirectQueueWait? fromJson(Object? json) {
    if (json is! Map || json['phase'] is! String) return null;
    return DirectQueueWait(
      phase: json['phase'] as String,
      since: DateTime.tryParse('${json['since']}')?.toLocal(),
      placeInQueue: (json['placeInQueue'] as num?)?.toInt(),
    );
  }
}

/// The engine's proof that every socket and DNS query is bound to one
/// tunnel. Public iOS APIs cannot name the VPN app or server behind it.
class DirectRouteEvidence {
  const DirectRouteEvidence({
    required this.interface,
    required this.index,
    required this.local,
    required this.dns,
    required this.server,
    required this.verifiedAt,
  });
  final String interface;
  final int index;
  final String local;
  final String dns;
  final List<String> server;
  final DateTime verifiedAt;

  static DirectRouteEvidence? fromJson(Object? json) {
    if (json is! Map) return null;
    try {
      return DirectRouteEvidence(
        interface: json['interface'] as String,
        index: (json['index'] as num).toInt(),
        local: json['local'] as String,
        dns: json['dns'] as String,
        server: [for (final a in json['server'] as List) '$a'],
        verifiedAt: DateTime.parse(json['verifiedAt'] as String),
      );
    } catch (_) {
      return null;
    }
  }
}

/// The result of an explicit route check, for the settings screen.
class DirectRouteReport {
  const DirectRouteReport({required this.verified, this.evidence, this.reason});
  final bool verified;
  final DirectRouteEvidence? evidence;
  final String? reason;
}

/// The one confirmed album queue: ordered, one active peer file at most.
class DirectAlbumQueue {
  const DirectAlbumQueue({
    required this.state,
    required this.items,
    this.policy,
    this.pause,
    this.message,
    this.bytesDone = 0,
    this.bytesTotal = 0,
    this.route,
    this.routeVerified = false,
    this.routeLost,
    this.worker,
    this.wait,
    this.otherFiles = const {},
  });

  /// running, paused, finished or none.
  final String state;
  final List<SoulseekTransfer> items;
  final DirectLeavePolicy? policy;
  final DirectQueuePause? pause;
  final String? message;
  final int bytesDone;
  final int bytesTotal;
  final DirectRouteEvidence? route;
  final bool routeVerified;
  final String? routeLost;

  /// Whether the engine has a live worker for this queue (null: an engine
  /// that does not say). Running without a worker is a dead queue.
  final bool? worker;

  /// What the active file waits for, when the engine says.
  final DirectQueueWait? wait;

  /// Ids of confirmed files that are not audio (a cover image, a booklet).
  final Set<String> otherFiles;

  bool get running => state == 'running';
  bool get paused => state == 'paused';

  /// Running, but nothing in the engine is working on it: not a wait.
  bool get stalled => running && worker == false;

  /// Files Resume album would still request.
  int get remaining => items
      .where((t) => t.queueState == 'pending' || t.queueState == 'active')
      .length;

  /// Of [remaining], how many are audio tracks (the rest are covers etc.).
  int get remainingTracks => items
      .where(
        (t) =>
            (t.queueState == 'pending' || t.queueState == 'active') &&
            !otherFiles.contains(t.id),
      )
      .length;
  SoulseekTransfer? get active =>
      items.where((t) => t.queueState == 'active').firstOrNull;
}

class SoulseekBlockedException implements Exception {
  SoulseekBlockedException(this.block, this.message);
  final SoulseekBlock block;
  final String message;
  @override
  String toString() => message;
}

/// The policy half of the Soulseek feature. The engine only moves bytes;
/// this decides when it may, and keeps the user told:
///
/// - D3 fail-closed VPN: online only while this app's default network is a
///   VPN, and only that exact VPN network. A drop, or the VPN coming back
///   as a new network, ends the session; nothing reconnects by itself.
/// - D4 visibility: no session unless notifications can be seen; an
///   ongoing card the whole time, an alert on every state change.
/// - D5 no linger: once the app has been out of sight for [leaveGrace] the
///   session ends, or as soon as the downloads that are actually moving
///   finish. Waiting downloads are paused and asked for again next session.
///   Coming back sooner changes nothing. [_leave] alone decides this.
/// - D8 consent: only [goOnline] (a Soulseek search, a download, the Go
///   online button) starts a session. No timers start one.
class SoulseekSession extends Notifier {
  SoulseekSession({
    required this.platform,
    required this.config,
    required this.engineFor,
    this.setup,
    IPhoneSoulseekMode? initialIPhoneMode,
    this.saveIPhoneMode,
    bool initialAskBeforeDownloading = true,
    this.saveAskBeforeDownloading,
    bool keepMacSession = false,
    this.saveKeepMacSession,
    this.macDownloadActivity,
    DirectLeavePolicy initialDirectLeavePolicy = DirectLeavePolicy.disconnect,
    this.saveDirectLeavePolicy,
    this.iphoneDirectEngine,
    this.iphoneAccount,
    this.indexesFile,
    this.openDirectSearch,
    this.iphoneCompanion,
    SoulseekStore? store,
    DateTime Function()? now,
    this.reconnectFloor = const Duration(seconds: 30),
    this.stayOnlineMax = const Duration(hours: 2),
    this.stayOnlineReminder = const Duration(minutes: 15),
    this.leaveGrace = const Duration(seconds: 30),
  }) : _storePath = store?.path,
       _askBeforeDownloading = initialAskBeforeDownloading,
       _keepMacSession = keepMacSession,
       _leavePolicy = initialDirectLeavePolicy,
       _now = now ?? DateTime.now {
    if (initialIPhoneMode != null && supportsMode(initialIPhoneMode)) {
      _iphoneMode = initialIPhoneMode;
    }
    chat = _chatFor(
      isIPhone ? SoulseekStore(null) : store ?? SoulseekStore(null),
    );
    _actionsSub = platform.actions.listen(_onAction);
    // A card left behind by a previous process is stale.
    unawaited(platform.clearStatus());
    // Cold launch: show a saved album before any session starts.
    if (_iphoneMode == IPhoneSoulseekMode.direct) {
      unawaited(loadSavedDirectQueue());
    }
  }

  final void Function(DirectLeavePolicy)? saveDirectLeavePolicy;
  DirectLeavePolicy _leavePolicy;
  DirectLeavePolicy get directLeavePolicy => _leavePolicy;

  /// Takes effect at the next Start session: sockets are bound when created.
  void setDirectLeavePolicy(DirectLeavePolicy policy) {
    if (policy == _leavePolicy) return;
    saveDirectLeavePolicy?.call(policy);
    _leavePolicy = policy;
    notifyListeners();
  }

  /// The policy the open direct session was started with, if any.
  DirectLeavePolicy? _sessionPolicy;
  DirectLeavePolicy? get directSessionPolicy => _sessionPolicy;

  Future<void>? _clearingDirect;
  String? _queueOwner;
  int _lastQueueSnapshot = 0;
  int _inspection = 0;

  void _selectQueueOwner(String username) {
    if (_queueOwner == username) return;
    _queueOwner = username;
    _lastQueueSnapshot = 0;
    _directQueue = null;
    _transfers.clear();
  }

  DirectAlbumQueue? _directQueue;
  DirectAlbumQueue? get directQueue => _directQueue;

  /// False when iOS granted no continued processing for the running album:
  /// it then continues only while Mai-An is open and pauses safely after.
  bool? _executionGranted;
  bool? get directExecutionGranted => _executionGranted;

  final SoulseekPlatform platform;

  final Future<void> Function(IPhoneSoulseekMode?)? saveIPhoneMode;
  final void Function(bool)? saveAskBeforeDownloading;
  bool _askBeforeDownloading;
  bool get askBeforeDownloading => _askBeforeDownloading;

  void setAskBeforeDownloading(bool ask) {
    if (ask == _askBeforeDownloading) return;
    saveAskBeforeDownloading?.call(ask);
    _askBeforeDownloading = ask;
    notifyListeners();
  }

  final SoulseekEngine Function()? iphoneDirectEngine;
  final SoulseekAccountStore? iphoneAccount;

  /// Whether the phone's library indexes this kind of file (Direct files
  /// land in Music when it does, beside it in Files otherwise).
  final bool Function(SoulseekFile)? indexesFile;
  final Future<void> Function()? openDirectSearch;
  final IPhoneCompanionRoute? iphoneCompanion;
  bool get isIPhone => iphoneDirectEngine != null || iphoneCompanion != null;
  IPhoneSoulseekMode? _iphoneMode;
  IPhoneSoulseekMode? get iphoneMode => _iphoneMode;
  bool _changingMode = false;
  Future<void>? _companionVisit;
  bool get canChooseMode => !_changingMode;
  bool supportsMode(IPhoneSoulseekMode mode) => switch (mode) {
    IPhoneSoulseekMode.direct => iphoneDirectEngine != null,
    IPhoneSoulseekMode.companion => iphoneCompanion != null,
  };
  Future<int>? _closing;

  Future<void> chooseIPhoneMode(IPhoneSoulseekMode? mode) async {
    if (!isIPhone ||
        !canChooseMode ||
        (mode != null && !supportsMode(mode)) ||
        mode == _iphoneMode) {
      return;
    }
    _changingMode = true;
    _cancelMacReconnect();
    notifyListeners();
    try {
      if (_companionVisit case final visit?) {
        await iphoneCompanion!.close();
        await visit;
      }
      if (_phase != SoulseekPhase.offline) await goOffline(OfflineReason.user);
      if (_closing case final closing?) await closing;
      // A late login must finish disconnecting before the other route opens.
      if (_connecting case final pending?) await pending.future;
      try {
        await saveIPhoneMode?.call(mode);
      } catch (_) {
        _note = 'Could not save your Soulseek choice on this iPhone.';
        return;
      }
      _transfers.clear();
      _directQueue = null;
      _queueOwner = null;
      _inspection++;
      _selectCommunity(null);
      _iphoneMode = mode;
      _note = null;
      _endedUnseen = false;
    } finally {
      _changingMode = false;
      notifyListeners();
    }
  }

  bool _publicCompanion = false;
  bool get publicCompanion => _publicCompanion;
  final void Function(bool)? saveKeepMacSession;
  final Future<void> Function(bool)? macDownloadActivity;
  bool _macDownloadActive = false;
  bool _keepMacSession;
  bool get keepMacSession => _keepMacSession;
  SoulseekEngine Function()? _macEngineFactory;
  DateTime? _macReconnectAt;
  Timer? _macReconnectTimer;
  Object? _macRetryAttempt;
  bool get macReconnectPending =>
      _macReconnectAt != null || _macRetryAttempt != null;
  bool get retainsMacConnection =>
      _iphoneMode == IPhoneSoulseekMode.companion &&
      _publicCompanion &&
      _keepMacSession &&
      _phase == SoulseekPhase.online;

  void setKeepMacSession(bool value) {
    if (_keepMacSession == value) return;
    saveKeepMacSession?.call(value);
    _keepMacSession = value;
    if (!value) {
      _cancelMacReconnect();
      if (_macRetryAttempt != null ||
          (!_appVisible && _iphoneMode == IPhoneSoulseekMode.companion)) {
        unawaited(goOffline(OfflineReason.user));
      }
    }
    notifyListeners();
  }

  void _cancelMacReconnect() {
    _macReconnectTimer?.cancel();
    _macReconnectTimer = null;
    _macReconnectAt = null;
  }

  void _scheduleMacReconnect() {
    final when = _macReconnectAt;
    final factory = _macEngineFactory;
    if (when == null ||
        factory == null ||
        !_appVisible ||
        _disposed ||
        _closing != null ||
        _connecting != null ||
        _macReconnectTimer != null) {
      return;
    }
    _macReconnectTimer = Timer(when.difference(_now()), () async {
      _macReconnectTimer = null;
      if (!_appVisible) return; // appShown schedules the remaining delay.
      _cancelMacReconnect();
      final attempt = _macRetryAttempt = Object();
      try {
        await startCompanion(factory(), publicNetwork: true, reopen: factory);
      } catch (_) {
        if (!identical(attempt, _macRetryAttempt) ||
            _disposed ||
            _changingMode ||
            _iphoneMode != IPhoneSoulseekMode.companion ||
            _phase != SoulseekPhase.offline) {
          return;
        }
        _note =
            'Could not reconnect. Check the Mac helper and its VPN, then start the Mac session again.';
      } finally {
        if (identical(attempt, _macRetryAttempt)) {
          _macRetryAttempt = null;
          notifyListeners();
        }
      }
    });
  }

  void _updateMacDownloadActivity() {
    final active =
        _iphoneMode == IPhoneSoulseekMode.companion &&
        isConnected &&
        activeCount + waitingCount > 0;
    if (_macDownloadActive == active) return;
    _macDownloadActive = active;
    unawaited(
      macDownloadActivity?.call(active).catchError((Object e) {
        soulseekLog('Companion download activity: $e');
      }),
    );
  }

  Object? get connectedRoute => canChooseMode && isConnected && appVisible
      ? (isIPhone ? chat : _engine)
      : null;

  /// Called by the paired controller after the user picks a network and starts it.
  Future<void> startCompanion(
    SoulseekEngine engine, {
    required bool publicNetwork,
    SoulseekEngine Function()? reopen,
  }) async {
    _block(
      _iphoneMode == IPhoneSoulseekMode.companion &&
          canChooseMode &&
          _appVisible &&
          _phase == SoulseekPhase.offline &&
          _closing == null &&
          _connecting == null,
      SoulseekBlock.chooseMode,
      'Choose Via Mac Companion and start a session.',
    );
    final done = _connecting = Completer<bool>();
    _cancelMacReconnect();
    _macEngineFactory = publicNetwork ? reopen : null;
    if (_publicCompanion != publicNetwork) _transfers.clear();
    _publicCompanion = publicNetwork;
    _engine = engine;
    _note = null;
    _endedUnseen = false;
    _engineSub = engine.ended.listen(_onEngineEnded);
    _setPhase(SoulseekPhase.connecting);
    final early = <EngineEvent>[];
    bool initialized = false;
    _eventSub = engine.events.listen((event) {
      if (_engine != engine) return;
      if (initialized) {
        if (_communityReady) _onEngineEvent(event);
      } else if (early.length < 512) {
        early.add(event);
      }
    });
    try {
      await engine.connect(
        username: '',
        password: '',
        listenPort: 0,
        networkId: 'companion',
      );
      await _checkStillBound(engine);
      final scope = engine is CompanionCommunity
          ? (engine as CompanionCommunity).communityScope
          : null;
      _selectCommunity(
        publicNetwork && scope != null ? 'companion/$scope' : null,
      );
      if (_communityReady) await chat.store.load();
      await _checkStillBound(engine);
      _onlineSince = _now();
      _setPhase(SoulseekPhase.online);
      initialized = true;
      if (_communityReady) {
        for (final event in early) {
          _onEngineEvent(event);
        }
        chat.sessionOnline();
        await engine.call('setWishlist', {'terms': chat.store.wishlist});
      }
      done.complete(true);
    } catch (_) {
      if (_engine == engine) {
        _macEngineFactory = null;
        await _disconnect(OfflineReason.error);
      }
      done.complete(false);
      rethrow;
    } finally {
      if (identical(_connecting, done)) _connecting = null;
    }
  }

  /// Fetches and installs the engine (GitHub's, from Settings → Updates);
  /// null where there's no updater. The "isn't installed" message offers it.
  void Function()? installEngine;

  /// Why the engine can't run on this phone (Android older than 10), or
  /// null. Set, it's the "isn't installed" message and nothing offers an
  /// install.
  String? engineUnavailable;
  final SoulseekConfig Function() config;

  /// M4: messages, the room, the wishlist, privileges, browsing.
  late SoulseekChat chat;
  final String? _storePath;
  final _stores = <String, SoulseekStore>{};
  bool _communityReady = false;
  bool get communityAvailable =>
      !isIPhone || (_communityReady && connectedRoute != null);

  SoulseekChat _chatFor(SoulseekStore store) {
    late final SoulseekChat owner;
    bool online() =>
        identical(chat, owner) &&
        isConnected &&
        (!isIPhone || appVisible && _communityReady);
    owner = SoulseekChat(
      store: store,
      engine: () => online() ? _engine : null,
      online: online,
      now: _now,
    );
    owner.addListener(notifyListeners);
    return owner;
  }

  void _selectCommunity(String? identity) {
    final previous = chat;
    _communityReady = identity != null;
    final digest = identity == null
        ? null
        : sha256.convert(utf8.encode(identity)).toString();
    final store = digest == null
        ? SoulseekStore(null)
        : _stores.putIfAbsent(
            digest,
            () => SoulseekStore(
              _storePath == null ? null : '$_storePath.$digest',
            ),
          );
    chat = _chatFor(store);
    previous.dispose();
  }

  /// The engine for these settings: the engine APK's bridge, or null when
  /// there is none.
  final SoulseekEngine? Function(SoulseekConfig) engineFor;

  /// What the engine gets before each login: the share list (read from the
  /// share folder) and the upload limits. Null shares nothing.
  final Future<EngineSetup> Function(SoulseekConfig)? setup;
  final DateTime Function() _now;

  /// Soulseek bans clients that reconnect rapidly (anti-DDoS).
  final Duration reconnectFloor;
  final Duration stayOnlineMax;
  final Duration stayOnlineReminder;

  /// How long the app may be out of sight (a look at the VPN app, a
  /// message) before that counts as leaving. Not on iPhone: iOS suspends
  /// the app within seconds, so the session has to end while it still can.
  final Duration leaveGrace;
  Timer? _leaveTimer;

  SoulseekPhase _phase = SoulseekPhase.offline;
  SoulseekPhase get phase => _phase;

  /// Connected (online or draining). The banner shows for any phase but
  /// offline.
  bool get isConnected =>
      _phase == SoulseekPhase.online || _phase == SoulseekPhase.draining;

  SoulseekEngine? _engine;

  String _boundNetworkId = '';
  NetworkStatus _lastNetwork = NetworkStatus.unknown;
  NetworkStatus get lastNetwork => _lastNetwork;

  DateTime? _onlineSince;
  DateTime? get onlineSince => _onlineSince;
  DateTime? _lastDisconnect;

  /// Why the last session ended or the last attempt was refused; shown on
  /// the Soulseek sheet until the next session starts.
  String? _note;
  String? get note => _note;

  /// A session ended and the user hasn't looked yet: the dock keeps a pill
  /// up saying why until they tap it.
  bool _endedUnseen = false;
  bool get endedUnseen => _endedUnseen && _phase == SoulseekPhase.offline;
  void acknowledgeEnded() {
    if (!_endedUnseen) return;
    _endedUnseen = false;
    notifyListeners();
  }

  bool _appVisible = true;
  bool get appVisible => _appVisible;

  /// Session diagnostics for the link journal: each phase, each failed
  /// login's gate and why a session ended, with whether the app was
  /// visible. Codes only: no account, peer, query, file name or address.
  void Function(String kind, Map<String, Object?> data)? onSessionEvent;

  /// The engine's own end, kept until [_disconnect] records it.
  EngineEnd? _endForJournal;

  void _record(String kind, Map<String, Object?> data) {
    final sink = onSessionEvent;
    if (sink == null) return;
    try {
      sink(kind, {
        if (_iphoneMode case final mode?) 'mode': mode.name,
        'visible': _appVisible,
        ...data,
      });
    } catch (e) {
      soulseekLog('Soulseek journal: $e');
    }
  }

  DateTime? _stayOnlineUntil;
  DateTime? get stayOnlineUntil => _stayOnlineUntil;
  bool get stayOnline => _stayOnlineUntil != null;
  Timer? _stayTimer;
  Timer? _stayReminder;

  Completer<bool>? _connecting;
  bool _directLoginCancelled = false;
  SoulseekBlockedException? _lastFailure;
  StreamSubscription<NetworkStatus>? _netSub;
  StreamSubscription<EngineEnd>? _engineSub;
  Timer? _progressTimer;
  StreamSubscription<String>? _actionsSub;
  final _searchSubs = <StreamSubscription<Object?>>{};
  final _searchOuts = <StreamController<SoulseekResponse>>{};

  final _transfers = <String, SoulseekTransfer>{};
  final _staging = <(SoulseekEngine, String)>{};
  final _confirmedFiles = <(SoulseekEngine, String), SoulseekFile>{};
  final _transferSubs = <String, StreamSubscription<TransferUpdate>>{};

  /// Other users' downloads from us, this session only (they ask again
  /// next session, as with stock clients). By engine id.
  final _uploads = <int, SoulseekUpload>{};
  StreamSubscription<EngineEvent>? _eventSub;

  /// Newest first.
  List<SoulseekUpload> get uploads =>
      _uploads.values.toList().reversed.toList();
  int get uploadingCount =>
      _uploads.values.where((u) => u.state == UploadState.transferring).length;

  /// Newest first.
  List<SoulseekTransfer> get transfers =>
      _transfers.values.toList().reversed.toList();
  int get activeCount => _transfers.values
      .where((t) => t.state.isActive && !_filing.contains(t))
      .length;
  int get waitingCount =>
      _transfers.values.where((t) => t.state.isWaiting).length;
  int get pausedCount =>
      _transfers.values.where((t) => t.state == TransferState.paused).length;

  /// Files the engine's finished download and returns the published path.
  Future<String> Function(SoulseekTransfer, DownloadProgress)? onCompleted;
  final _filing = <SoulseekTransfer>{};
  final _unfiled = Expando<String>();

  bool _disposed = false;

  // ── Going online ─────────────────────────────────────────────────────

  /// Every gate, in order; then log in. Throws [SoulseekBlockedException]
  /// with a message for the user when a gate is shut.
  Future<void> Function()? beforeLogin;
  bool _handingOver = false;
  bool _disconnectFailed = false;

  /// Do not expose an addressed request until the engine confirms logout.
  Future<T> handOver<T>(Future<T> Function() submit) async {
    if (_handingOver || _connecting != null || activeCount + waitingCount > 0) {
      throw StateError('Finish or stop the downloads on this phone first.');
    }
    _handingOver = true;
    try {
      await goOffline(OfflineReason.user);
      if (_disconnectFailed) {
        throw StateError('Could not confirm Soulseek logout.');
      }
      return await submit();
    } finally {
      _handingOver = false;
    }
  }

  /// Signed out by a login elsewhere (D24) and not back online since.
  bool get kicked => _kicked;
  bool _kicked = false;

  /// Why the session last went offline, or null before the first time.
  OfflineReason? get lastOffline => _lastOffline;
  OfflineReason? _lastOffline;

  /// The login under way was asked to take over from the other app (D22):
  /// [beforeLogin] asks that app to log out instead of refusing.
  bool get takingOver => _takingOver;
  bool _takingOver = false;

  /// Waits out the reconnect floor after the other app logged this account
  /// out for a take-over (D22): the server sees one account, two clients.
  Future<void> waitOutFloor() => Future<void>.delayed(reconnectFloor);

  /// After a kick only a deliberate act ([resume]: the user's Go online, a
  /// search they typed, a Resume; on iPhone [explicitStart], Start session)
  /// logs in again; a job never does (D24). [takeOver] is the user's answer
  /// to "Soulseek is online on your other device" (D22).
  Future<void> goOnline({
    bool explicitStart = false,
    bool resume = false,
    bool takeOver = false,
  }) async {
    if (_kicked && !resume && !explicitStart) {
      throw SoulseekBlockedException(
        SoulseekBlock.kicked,
        _note ?? _kickedText,
      );
    }
    if (_handingOver) {
      throw SoulseekBlockedException(
        SoulseekBlock.loginFailed,
        'Handing Soulseek to the download device. Try again in a moment.',
      );
    }
    if (isIPhone) {
      _block(
        !_changingMode,
        SoulseekBlock.chooseMode,
        'Wait for the session to close.',
      );
      if (_iphoneMode == IPhoneSoulseekMode.companion) {
        if (!explicitStart && connectedRoute != null) return;
        _block(
          explicitStart && _appVisible,
          SoulseekBlock.chooseMode,
          'Open Mac Companion to use this connection.',
        );
        if (_companionVisit != null) return;
        try {
          await (_companionVisit = iphoneCompanion!.open());
        } catch (error) {
          _block(
            false,
            SoulseekBlock.loginFailed,
            'Mac controller closed: $error',
          );
        } finally {
          _companionVisit = null;
        }
        return;
      }
      if (_phase == SoulseekPhase.offline) {
        _block(
          explicitStart &&
              _iphoneMode == IPhoneSoulseekMode.direct &&
              _appVisible,
          SoulseekBlock.chooseMode,
          'Open the Soulseek source menu, choose a connection and tap Start session.',
        );
      }
    }
    final selectedMode = _iphoneMode;
    if (_closing case final closing?) {
      await closing;
      if (isIPhone) {
        _block(
          !_changingMode && selectedMode == _iphoneMode,
          SoulseekBlock.chooseMode,
          'Choose a connection and tap Start session.',
        );
      }
    }
    if (_phase == SoulseekPhase.online) return;
    if (_phase == SoulseekPhase.draining) {
      // Still connected; the user is back, so stop winding down.
      _setPhase(SoulseekPhase.online);
      _resumePaused();
      _refreshStatusCard();
      return;
    }
    // One attempt at a time, claimed before the first await: a search and
    // a download tapped together must not both log in and leave a second
    // engine connected that nothing watches or disconnects.
    if (_connecting case final c?) {
      if (await c.future) return;
      throw _lastFailure ??
          SoulseekBlockedException(
            SoulseekBlock.loginFailed,
            _note ?? 'Could not connect.',
          );
    }
    final done = _connecting = Completer<bool>();
    _directLoginCancelled = false;
    _takingOver = takeOver;
    try {
      // Offline clear writes queue.json. Finish it before login reads it.
      if (_clearingDirect case final clear?) await clear;
      await beforeLogin?.call();
      _block(
        !_directLoginCancelled,
        SoulseekBlock.loginFailed,
        'Login cancelled.',
      );
      await _connect();
      _kicked = false;
      _lastFailure = null;
      done.complete(true);
    } on SoulseekBlockedException catch (e) {
      _lastFailure = e;
      _record('slsk.connect.failed', {'block': e.block.name});
      done.complete(false);
      rethrow;
    } catch (e) {
      final failure = SoulseekBlockedException(
        SoulseekBlock.loginFailed,
        'Could not connect: $e',
      );
      _lastFailure = failure;
      _record('slsk.connect.failed', {'block': failure.block.name});
      done.complete(false);
      if (_phase != SoulseekPhase.offline) await _teardown();
      throw failure;
    } finally {
      _takingOver = false;
      if (identical(_connecting, done)) _connecting = null;
    }
  }

  Future<void> _connect() async {
    final cfg = config();
    _block(
      isIPhone || cfg.enabled,
      SoulseekBlock.disabled,
      'Soulseek is off. Turn it on in Settings → Account.',
    );
    // The wrong client: any app can take the engine's package name. Only
    // one signed with Mai-An's key gets the password or the session.
    if (!isIPhone) {
      final id = await platform.engineIdentity();
      _block(
        id.installed,
        SoulseekBlock.engineMissing,
        engineUnavailable ??
            "The Soulseek engine isn't installed. Install it from Search or "
                'Settings → Account → Soulseek.',
      );
      _block(
        id.trusted,
        SoulseekBlock.engineUntrusted,
        "The app installed as the Soulseek engine isn't signed with "
        "Mai-An's key, so Mai-An won't give it your password or connect "
        'through it. Uninstall it and install the engine built with Mai-An.',
      );
    }
    final found = isIPhone ? iphoneDirectEngine?.call() : engineFor(cfg);
    _block(
      found != null,
      SoulseekBlock.engineMissing,
      'The selected Soulseek engine is unavailable.',
    );
    final engine = found!;
    String username, password;
    if (iphoneAccount case final store?) {
      try {
        final saved = await store.read();
        _block(
          saved != null,
          SoulseekBlock.credentials,
          'Open Soulseek account and save your username and password on this iPhone.',
        );
        username = saved!.username;
        password = saved.password;
      } on SoulseekBlockedException {
        rethrow;
      } catch (_) {
        _block(
          false,
          SoulseekBlock.credentials,
          'Unlock this iPhone to read its saved Soulseek account, then start a session again.',
        );
        rethrow;
      }
      _block(
        _iphoneMode == IPhoneSoulseekMode.direct &&
            !_changingMode &&
            _appVisible,
        SoulseekBlock.chooseMode,
        'Open the direct iPhone session and try again.',
      );
    } else {
      _block(
        cfg.hasCredentials,
        SoulseekBlock.credentials,
        'Add your Soulseek username and password in Settings → Account.',
      );
      username = cfg.username.trim();
      password = cfg.password;
    }
    _block(
      iphoneAccount != null || cfg.hasValidPort,
      SoulseekBlock.port,
      isIPhone
          ? 'Set a listening port (1024–65535) in Settings → Account.'
          : 'Set the port your VPN forwards to this phone (1024–65535) in '
                'Settings → Account.',
    );
    var net = NetworkStatus.unknown;
    if (!isIPhone) {
      final health = await platform.notificationHealth();
      _block(
        health.ok,
        SoulseekBlock.notifications,
        "Turn on Mai-An's notifications, including “Soulseek connection” "
        'and “Soulseek alerts”. Mai-An only connects while it can show you '
        "that it's connected.",
      );
      net = await platform.networkStatus();
      _lastNetwork = net;
      _block(
        net.isVpnUp,
        SoulseekBlock.noVpn,
        'No VPN. Mai-An only connects to Soulseek through a VPN. Turn yours '
        'on and try again.',
      );
    }
    if (_lastDisconnect case final last?) {
      final wait = reconnectFloor - _now().difference(last);
      _block(
        wait <= Duration.zero,
        SoulseekBlock.cooldown,
        'Reconnecting quickly can get you banned. Try again in '
        '${wait.inSeconds + 1} s.',
      );
    }

    if (isIPhone) {
      _block(
        _appVisible && !_directLoginCancelled,
        SoulseekBlock.chooseMode,
        'Open Mai-An to start a session.',
      );
    }
    _engine = engine;
    _boundNetworkId = net.networkId;
    _note = null;
    _endedUnseen = false;
    _setPhase(SoulseekPhase.connecting);
    // Listen, then register the callback, then look again: a VPN that
    // dropped between the check above and the callback going live is
    // caught here, before a single byte goes to Soulseek.
    if (!isIPhone) {
      _netSub ??= platform.networkChanges.listen(_onNetwork);
      await platform.watchNetwork(true);
    }
    _engineSub = engine.ended.listen(_onEngineEnded);
    if (isIPhone) {
      _selectCommunity(
        'direct/${iphoneAccount?.simulatorFixture == true ? 'fixture' : 'public'}/$username',
      );
    }
    _eventSub = engine.events.listen(_onEngineEvent);
    unawaited(
      platform.showStatus(
        title: 'Connecting to Soulseek',
        content: isIPhone
            ? 'On this iPhone. Tap Go offline to stop.'
            : 'Through your VPN. Tap Go offline to stop.',
      ),
    );
    await _checkStillBound(engine);

    var setupNow = const EngineSetup();
    if (setup case final build?) {
      try {
        setupNow = await build(cfg);
      } catch (e) {
        // Nothing shared this time; the engine refuses the official
        // server with an empty share, so this can't go unnoticed there.
        soulseekLog('Soulseek setup: $e');
      }
      // Reading the share folder takes a moment: the user may have gone
      // offline, or the VPN changed, in the meantime.
      await _checkStillBound(engine);
    }

    // The wishlist is Mai-An's (the store), whatever builds the rest.
    await chat.store.load();
    setupNow = EngineSetup(
      shareParts: setupNow.shareParts,
      uploadSlotsWifi: setupNow.uploadSlotsWifi,
      uploadSlotsCellular: setupNow.uploadSlotsCellular,
      wishlist: chat.store.wishlist,
      clientVersion: cfg.clientVersion,
    );

    if (isIPhone) await _checkStillBound(engine);
    final direct = _iphoneMode == IPhoneSoulseekMode.direct;
    final sessionPolicy = direct ? _leavePolicy : null;
    try {
      await engine.connect(
        username: username,
        password: password,
        listenPort: cfg.listenPort,
        // Public Direct is always bound to the verified tunnel and refuses
        // to log in when the route is unverified; this carries the leave
        // choice, which only changes the lifecycle.
        networkId: sessionPolicy == DirectLeavePolicy.continueOverVpn
            ? directVerifiedVpnNetwork
            : _boundNetworkId,
        setup: setupNow,
      );
    } on DirectRouteException catch (e) {
      if (_phase == SoulseekPhase.connecting) {
        await _teardown();
      } else {
        await _quietDisconnect(engine);
      }
      _note = e.message;
      notifyListeners();
      throw SoulseekBlockedException(SoulseekBlock.noVpn, e.message);
    } catch (e) {
      if (_phase == SoulseekPhase.connecting) {
        await _teardown();
        _note = 'Could not log in: $e';
        notifyListeners();
      } else {
        // Torn down while logging in; make sure the late login is undone.
        await _quietDisconnect(engine);
      }
      throw SoulseekBlockedException(
        SoulseekBlock.loginFailed,
        _note ?? 'Could not log in: $e',
      );
    }

    // The VPN may have dropped or changed while we logged in: _onNetwork
    // has already gone offline then. Check the live answer too.
    await _checkStillBound(engine);

    if (_iphoneMode == IPhoneSoulseekMode.direct) {
      try {
        final capability = await engine.call('communityInfo');
        _communityReady = capability['version'] == 1;
      } on SoulseekEngineException {
        _communityReady = false;
      }
      await _checkStillBound(engine);
      final saved = await engine.call('savedDownloads');
      await _checkStillBound(engine);
      _inspection++;
      _selectQueueOwner(username);
      if (saved['rows'] case final List<Object?> rows) _restoreDirect(rows);
      _sessionPolicy = sessionPolicy;
      final queue = await engine.call('queueStatus');
      await _checkStillBound(engine);
      _applyQueue(queue);
    }
    _onlineSince = _now();
    _setPhase(SoulseekPhase.online);
    chat.sessionOnline();
    _refreshStatusCard();
    unawaited(
      platform.alert(
        title: 'Soulseek is online',
        content: isIPhone
            ? 'Connected on this iPhone while Mai-An is open.'
            : 'Connected through your VPN. You stay online only while '
                  'Mai-An is open or a download is moving.',
      ),
    );
    if (_iphoneMode != IPhoneSoulseekMode.direct) _resumePaused();
    // The app may have been hidden while we logged in.
    _leave();
  }

  /// Still connecting, still on the VPN network the gate passed? If not,
  /// end it (the engine too, even if teardown already ran) and refuse.
  Future<void> _checkStillBound(SoulseekEngine engine) async {
    if (isIPhone) {
      if (_phase == SoulseekPhase.connecting &&
          identical(_engine, engine) &&
          _appVisible) {
        return;
      }
      await _quietDisconnect(engine);
      throw SoulseekBlockedException(
        SoulseekBlock.loginFailed,
        'The iPhone session ended.',
      );
    }
    final now = await platform.networkStatus();
    if (_phase == SoulseekPhase.connecting &&
        now.isVpnUp &&
        now.networkId == _boundNetworkId) {
      return;
    }
    if (_phase != SoulseekPhase.offline) {
      await goOffline(
        now.isVpnUp ? OfflineReason.vpnChanged : OfflineReason.vpnLost,
      );
    } else {
      await _quietDisconnect(engine);
    }
    throw SoulseekBlockedException(
      SoulseekBlock.vpnChangedWhileConnecting,
      _note ?? 'The VPN changed while connecting. Try again.',
    );
  }

  Future<void> _quietDisconnect(SoulseekEngine engine) async {
    try {
      await engine.disconnect();
      _disconnectFailed = false;
    } catch (e) {
      _disconnectFailed = true;
      soulseekLog('Soulseek disconnect: $e');
    }
  }

  void _block(bool ok, SoulseekBlock block, String message) {
    if (ok) return;
    _note = message;
    notifyListeners();
    throw SoulseekBlockedException(block, message);
  }

  // ── Going offline ────────────────────────────────────────────────────

  Future<void> goOffline(OfflineReason reason, {String? detail}) {
    // The Mac/account checks run while the phase is still offline. A
    // late answer must not undo Go offline or a foreground cancellation.
    if (_iphoneMode == IPhoneSoulseekMode.direct &&
        _connecting != null &&
        _phase == SoulseekPhase.offline) {
      _directLoginCancelled = true;
    }
    final pending = macReconnectPending;
    _macRetryAttempt = null;
    _cancelMacReconnect();
    _macEngineFactory = null;
    if (pending && _phase == SoulseekPhase.offline) {
      _note = 'You went offline.';
      notifyListeners();
    }
    return _disconnect(reason, detail: detail);
  }

  Future<void> _disconnect(OfflineReason reason, {String? detail}) async {
    if (_phase == SoulseekPhase.offline) return;
    final wasConnected = isConnected;
    final since = _onlineSince;
    final end = _endForJournal;
    _endForJournal = null;
    _record('slsk.offline', {
      'reason': reason.name,
      'wasOnline': wasConnected,
      'onlineMs': ?(since == null
          ? null
          : _now().difference(since).inMilliseconds),
      if (end != null) ...{
        'engine': end.reason.name,
        'code': ?end.code,
        'check': ?end.check,
        // The engine's fixed wording (route guard, server end), never
        // the server's or a user's text.
        if (end.reason != EngineEndReason.kicked && end.message != null)
          'engineMessage': end.message!.length > 200
              ? end.message!.substring(0, 200)
              : end.message,
      },
    });
    final paused = await (_closing ??= _teardown()).whenComplete(
      () => _closing = null,
    );
    if (reason == OfflineReason.kicked) _kicked = true;
    _lastOffline = reason;
    _note = _offlineText(reason, paused, detail);
    // The user's own Go offline, and the quiet wind-downs, need no reminder.
    _endedUnseen = wasConnected && !_quietReasons.contains(reason);
    notifyListeners();
    if ((wasConnected && !_quietReasons.contains(reason)) ||
        reason == OfflineReason.vpnLost) {
      unawaited(
        platform.alert(
          title: switch (reason) {
            OfflineReason.vpnLost => 'VPN lost: Soulseek is offline',
            OfflineReason.engine => 'Soulseek engine stopped',
            OfflineReason.vpnChanged => 'VPN changed: Soulseek is offline',
            OfflineReason.kicked => 'Soulseek signed in somewhere else',
            _ => 'Soulseek is offline',
          },
          content: _note!,
        ),
      );
    }
  }

  /// Offline now, whatever the phase. Returns how many downloads were
  /// paused.
  Future<int> _teardown() async {
    // State first, so anything that fires during the awaits below sees
    // offline and does nothing.
    _setPhase(SoulseekPhase.offline);
    _onlineSince = null;
    _cancelLeave();
    _clearStayOnline();
    _progressTimer?.cancel();
    _progressTimer = null;
    // Before disconnecting: the engine's own "ended" for this disconnect is
    // not news.
    await _engineSub?.cancel();
    _engineSub = null;
    await _eventSub?.cancel();
    _eventSub = null;
    _uploads.clear();
    chat.sessionEnded();
    for (final s in [..._searchSubs]) {
      await s.cancel();
    }
    _searchSubs.clear();
    // End the searches the UI is waiting on, saying why.
    for (final out in [..._searchOuts]) {
      if (!out.isClosed) {
        out.addError(
          SoulseekBlockedException(
            SoulseekBlock.loginFailed,
            'Soulseek went offline during the search.',
          ),
        );
        unawaited(out.close());
      }
    }
    _searchOuts.clear();
    var paused = 0;
    for (final t in _transfers.values) {
      if (!t.state.isFinished && !_filing.contains(t)) {
        t.state = TransferState.paused;
        if (_iphoneMode == IPhoneSoulseekMode.direct) {
          t.message = '${pausedDownload(t)} Start a session to resume.';
        } else if (_iphoneMode == IPhoneSoulseekMode.companion) {
          final after = t.bytes > 0 ? ' after ${transferSize(t.bytes)}' : '';
          t.message = 'Interrupted$after. Retry to download this file again.';
        }
        t.queuePosition = null;
        paused++;
      }
    }
    for (final s in [..._transferSubs.values]) {
      await s.cancel();
    }
    _transferSubs.clear();
    if (_clearingDirect case final clear?) await clear;
    final engine = _engine;
    _engine = null;
    if (_iphoneMode != IPhoneSoulseekMode.companion) _lastDisconnect = _now();
    await platform.clearStatus();
    await _netSub?.cancel();
    _netSub = null;
    await platform.watchNetwork(false);
    if (engine != null) await _quietDisconnect(engine);
    if (_iphoneMode == IPhoneSoulseekMode.direct) {
      _sessionPolicy = null;
      _executionGranted = null;
      // The engine paused a running album when its session stopped.
      if (_directQueue case final q? when q.running) {
        _directQueue = DirectAlbumQueue(
          state: 'paused',
          items: q.items,
          policy: q.policy,
          pause: DirectQueuePause.sessionEnded,
          message: 'The Soulseek session ended. Progress is saved.',
          bytesDone: q.bytesDone,
          bytesTotal: q.bytesTotal,
        );
      }
      // The engine saved the paused album; show it as saved on disk.
      unawaited(loadSavedDirectQueue());
    }
    return paused;
  }

  /// Routine ends: the user's own, or the wind-downs D21 asks for.
  static const _quietReasons = {
    OfflineReason.user,
    OfflineReason.idle,
    OfflineReason.windowClosed,
    OfflineReason.tookOver,
  };

  static const _kickedText =
      'Soulseek signed this account in somewhere else, so Mai-An went '
      'offline here. It does not reconnect by itself: go online again when '
      'you are ready.';

  String _offlineText(OfflineReason reason, int paused, [String? detail]) {
    final lead = switch (reason) {
      OfflineReason.user => 'You went offline.',
      OfflineReason.vpnLost
          when _iphoneMode == IPhoneSoulseekMode.direct &&
              (detail?.trim().isNotEmpty ?? false) =>
        detail!.trim(),
      OfflineReason.vpnLost =>
        'Your VPN dropped, so Mai-An disconnected straight away.',
      OfflineReason.vpnChanged =>
        'Your VPN reconnected or changed server. Mai-An does not reconnect '
            'by itself: go online again when you are ready.',
      OfflineReason.appClosed => 'You left Mai-An, so it disconnected.',
      OfflineReason.drained =>
        'No downloads are running, so Mai-An disconnected.',
      OfflineReason.notifications =>
        "Mai-An's notifications were turned off, so it disconnected.",
      OfflineReason.engine =>
        'The Soulseek engine stopped${detail == null ? '' : ' ($detail)'}, '
            'so Mai-An is offline.',
      OfflineReason.error =>
        _iphoneMode == IPhoneSoulseekMode.companion
            ? 'The connection to the Mac ended.'
            : 'The Soulseek connection ended.',
      OfflineReason.kicked =>
        detail == null || detail.trim().isEmpty
            ? _kickedText
            : '$_kickedText The server said: ${detail.trim()}',
      OfflineReason.idle =>
        'Nothing was searched or downloaded for a few minutes, so Mai-An '
            'went offline.',
      OfflineReason.computerAway =>
        'This computer slept, locked or switched user, so Mai-An went '
            'offline.',
      OfflineReason.windowClosed =>
        'The window closed with nothing downloading, so Mai-An went offline.',
      OfflineReason.tookOver =>
        '${detail ?? 'Your other device'} took over Soulseek, so Mai-An went '
            'offline here.',
    };
    if (paused == 0) return lead;
    if (_iphoneMode == IPhoneSoulseekMode.companion) {
      return '$lead Open the Mac session and tap Retry for interrupted downloads.';
    }
    if (_iphoneMode == IPhoneSoulseekMode.direct) {
      return '$lead Tap Resume album to continue the saved tracks.';
    }
    return '$lead $paused download${paused == 1 ? ' is' : 's are'} paused '
        'and will be asked for again next time you go online.';
  }

  // ── Watching the VPN ─────────────────────────────────────────────────

  void _onNetwork(NetworkStatus status) {
    final changed = !status.sameAs(_lastNetwork);
    _lastNetwork = status;
    if (_phase == SoulseekPhase.offline) return;
    if (!status.isVpnUp) {
      unawaited(goOffline(OfflineReason.vpnLost));
    } else if (status.networkId != _boundNetworkId) {
      unawaited(goOffline(OfflineReason.vpnChanged));
    } else if (changed) {
      notifyListeners();
    }
  }

  /// The engine ended the session from its side: its process died, it saw
  /// the VPN go, the server dropped it, or it drained.
  void _onEngineEnded(EngineEnd end) {
    if (_phase == SoulseekPhase.offline) return;
    _endForJournal = end;
    if (_iphoneMode == IPhoneSoulseekMode.companion &&
        _publicCompanion &&
        _phase == SoulseekPhase.online &&
        _keepMacSession &&
        _macEngineFactory != null &&
        end.reason == EngineEndReason.network) {
      _macReconnectAt = _now().add(reconnectFloor);
      unawaited(
        _disconnect(
          OfflineReason.error,
          detail: end.message,
        ).whenComplete(_scheduleMacReconnect),
      );
      return;
    }
    unawaited(
      goOffline(switch (end.reason) {
        // The iPhone engine's route guard: the verified VPN route went.
        EngineEndReason.network when _iphoneMode == IPhoneSoulseekMode.direct =>
          OfflineReason.vpnLost,
        EngineEndReason.network =>
          _iphoneMode == IPhoneSoulseekMode.companion
              ? OfflineReason.error
              : OfflineReason.vpnLost,
        EngineEndReason.vpnChanged => OfflineReason.vpnChanged,
        EngineEndReason.background => OfflineReason.appClosed,
        EngineEndReason.disconnected => OfflineReason.error,
        EngineEndReason.drained => OfflineReason.drained,
        EngineEndReason.died => OfflineReason.engine,
        EngineEndReason.kicked => OfflineReason.kicked,
      }, detail: end.message),
    );
  }

  void _onAction(String action) {
    if (action == 'offline') unawaited(goOffline(OfflineReason.user));
  }

  // ── App visibility (D5) ──────────────────────────────────────────────

  void appHidden() {
    _appVisible = false;
    if (_phase == SoulseekPhase.offline) {
      // A submitted search may still be checking the paired Mac.
      if (_iphoneMode == IPhoneSoulseekMode.direct && _connecting != null) {
        _directLoginCancelled = true;
      }
      if (isIPhone) notifyListeners();
      return;
    }
    _record('slsk.app', {});
    _leave();
    if (isIPhone) notifyListeners();
  }

  /// What the user chose to keep running out of sight.
  bool get _staysWhenHidden =>
      stayOnline ||
      retainsMacConnection ||
      // The engine re-verifies the route and pauses at once if it cannot.
      (_iphoneMode == IPhoneSoulseekMode.direct &&
          _sessionPolicy == DirectLeavePolicy.continueOverVpn &&
          _directQueue?.running == true);

  /// The one place that decides what being out of sight does to a session.
  /// The VPN is not its business: [_onNetwork] and the engine end the
  /// session the moment that goes, in sight or not.
  void _leave() {
    if (_appVisible || _phase == SoulseekPhase.offline || _staysWhenHidden) {
      return;
    }
    if (isIPhone) {
      unawaited(goOffline(OfflineReason.appClosed));
      return;
    }
    _leaveTimer ??= Timer(leaveGrace, () {
      _leaveTimer = null;
      _windDown();
    });
  }

  void _cancelLeave() {
    _leaveTimer?.cancel();
    _leaveTimer = null;
  }

  Future<void> appShown() async {
    final was = _appVisible;
    _appVisible = true;
    _cancelLeave();
    if (!was && _phase != SoulseekPhase.offline) _record('slsk.app', {});
    if (isIPhone) {
      _scheduleMacReconnect();
      if (communityAvailable) chat.sessionOnline();
      if (_iphoneMode == IPhoneSoulseekMode.direct && !isConnected) {
        unawaited(loadSavedDirectQueue());
      }
      notifyListeners();
      return;
    }
    if (_phase == SoulseekPhase.offline) return;
    // Notifications may have been turned off while we were away.
    final health = await platform.notificationHealth();
    if (!health.ok) {
      await goOffline(OfflineReason.notifications);
      return;
    }
    // Android may have frozen Mai-An while it was hidden, holding back the
    // network callbacks: ask for the live answer as well.
    final net = await platform.networkStatus();
    if (_phase == SoulseekPhase.offline) return;
    if (!net.isVpnUp) {
      await goOffline(OfflineReason.vpnLost);
      return;
    }
    if (net.networkId != _boundNetworkId) {
      await goOffline(OfflineReason.vpnChanged);
      return;
    }
    if (_phase == SoulseekPhase.draining) {
      _setPhase(SoulseekPhase.online);
      _resumePaused();
      _refreshStatusCard();
    }
  }

  void _windDown() {
    if (_phase == SoulseekPhase.connecting) {
      unawaited(goOffline(OfflineReason.appClosed));
      return;
    }
    if (!isConnected) return;
    // Waiting downloads would never let the session end: pause them now.
    for (final t in _transfers.values) {
      if (t.state.isWaiting) _pause(t);
    }
    if (activeCount == 0) {
      unawaited(goOffline(OfflineReason.appClosed));
      return;
    }
    _setPhase(SoulseekPhase.draining);
    _refreshStatusCard();
  }

  // ── Stay online (opt-in, loud, capped) ───────────────────────────────

  void setStayOnline(bool on) {
    if (isIPhone || on == stayOnline) return;
    if (!on) {
      _clearStayOnline();
      notifyListeners();
      if (!_appVisible) _windDown();
      _refreshStatusCard();
      return;
    }
    if (!isConnected) return;
    _cancelLeave();
    _stayOnlineUntil = _now().add(stayOnlineMax);
    _stayTimer = Timer(stayOnlineMax, () {
      unawaited(
        platform.alert(
          title: 'Stay online ended',
          content: 'Soulseek goes back to disconnecting when you leave Mai-An.',
        ),
      );
      setStayOnline(false);
    });
    _stayReminder = Timer.periodic(stayOnlineReminder, (_) {
      final left = _stayOnlineUntil?.difference(_now());
      unawaited(
        platform.alert(
          title: 'Soulseek is still online',
          content:
              'Stay online is on${left == null ? '' : ' for another '
                        '${left.inMinutes} min'}. Tap Go offline to stop now.',
        ),
      );
    });
    if (_phase == SoulseekPhase.draining) {
      _setPhase(SoulseekPhase.online);
      _resumePaused();
    }
    _refreshStatusCard();
    notifyListeners();
  }

  void _clearStayOnline() {
    _stayTimer?.cancel();
    _stayReminder?.cancel();
    _stayTimer = _stayReminder = null;
    _stayOnlineUntil = null;
  }

  // ── Search ───────────────────────────────────────────────────────────

  /// Only a user submission on the selected Direct route may start it.
  /// Never open a Companion visit or take back a kicked account here.
  Future<void> startDirectForSearch() async {
    _block(
      _iphoneMode == IPhoneSoulseekMode.direct && _appVisible && canChooseMode,
      SoulseekBlock.chooseMode,
      _iphoneMode == IPhoneSoulseekMode.companion
          ? 'Open Mac Companion to use this connection.'
          : 'Open the Soulseek source menu and choose a connection.',
    );
    _block(
      !_kicked && _closing == null,
      _kicked ? SoulseekBlock.kicked : SoulseekBlock.loginFailed,
      _kicked
          ? 'Soulseek signed in somewhere else. Tap Start session to sign in here again.'
          : 'Wait for the session to close.',
    );
    _record('slsk.connect.search', const {});
    await goOnline(explicitStart: true);
  }

  /// Goes online if needed (a Soulseek search is consent), then streams
  /// peer responses until the search window closes.
  Future<Stream<SoulseekResponse>> search(
    String query, {
    bool Function()? stillCurrent,
    DirectSearchControl? control,
  }) async {
    final route = connectedRoute;
    await goOnline(resume: true);
    if (stillCurrent != null && !stillCurrent()) return const Stream.empty();
    final engine = _engine;
    if (isIPhone && (route == null || connectedRoute != route)) {
      throw SoulseekBlockedException(
        SoulseekBlock.chooseMode,
        'The iPhone session changed.',
      );
    }
    if (engine == null || !isConnected) {
      throw SoulseekBlockedException(
        SoulseekBlock.loginFailed,
        _note ?? 'Soulseek went offline.',
      );
    }
    final out = StreamController<SoulseekResponse>();
    _searchOuts.add(out);
    late final StreamSubscription<SoulseekResponse> sub;
    final responses =
        control != null &&
            _iphoneMode == IPhoneSoulseekMode.direct &&
            engine is DirectSearchEngine
        ? (engine as DirectSearchEngine).searchControlled(query, control)
        : engine.search(query);
    sub = responses.listen(
      out.add,
      onError: (Object e) {
        if (!out.isClosed) out.addError(e);
      },
      onDone: () {
        _searchSubs.remove(sub);
        _searchOuts.remove(out);
        out.close();
      },
    );
    _searchSubs.add(sub);
    out.onCancel = () {
      _searchSubs.remove(sub);
      _searchOuts.remove(out);
      return sub.cancel();
    };
    return out.stream;
  }

  // ── Downloads ────────────────────────────────────────────────────────

  /// Queue [file] from [username]. Goes online if needed (a download tap is
  /// consent). Returns false when it was already queued.
  Future<bool> download(
    String username,
    SoulseekFile file, {
    FormatProfile? requestedTier,
    String? searchId,
    String? groupId,
    List<SoulseekPeerFile>? alternatives,
    Set<String>? triedPeers,

    /// False for a job running by itself: it never logs in after a kick.
    bool resume = true,
  }) async {
    final id = '$username|${file.filename}';
    bool alreadyQueued() {
      if (_staging.contains((_engine, id))) return true;
      final state = _transfers[id]?.state;
      return state != null &&
          state != TransferState.failed &&
          state != TransferState.cancelled &&
          state != TransferState.paused;
    }

    if (alreadyQueued()) return false;
    final prior = _transfers[id];
    if (prior != null && _filing.contains(prior)) return false;
    if (prior != null &&
        prior.state != TransferState.failed &&
        prior.state != TransferState.cancelled &&
        prior.state != TransferState.paused) {
      return false;
    }
    if (prior != null) {
      prior.requestedTier = requestedTier ?? prior.requestedTier;
      final raw = _unfiled[prior];
      if (raw != null && File(raw).existsSync()) {
        prior.restored = false;
        unawaited(_finishDownload(prior));
        return true;
      }
      _unfiled[prior] = null;
    }
    final route = connectedRoute;
    await goOnline(resume: resume);
    while (_iphoneMode == IPhoneSoulseekMode.companion &&
        route != null &&
        (connectedRoute == route ||
            (retainsMacConnection && identical(chat, route))) &&
        (!appVisible || activeCount + waitingCount > 0)) {
      // The standalone Mac controller transferred one file at a time. Keep that
      // behavior for confirmed folders and multi-select, without filling its job limit.
      final changed = Completer<void>();
      void onChange() {
        if (!changed.isCompleted) changed.complete();
      }

      addListener(onChange);
      try {
        await changed.future;
      } finally {
        removeListener(onChange);
      }
    }
    if (isIPhone && (route == null || connectedRoute != route)) {
      throw SoulseekBlockedException(
        SoulseekBlock.chooseMode,
        'The iPhone session changed.',
      );
    }
    if (alreadyQueued()) return false;
    if (_iphoneMode == IPhoneSoulseekMode.direct) {
      // One active peer file: a single tap joins the album queue too.
      return await queueDirectSelection([
            (peer: username, file: file),
          ], requestedTier: requestedTier ?? prior?.requestedTier) >
          0;
    }
    final existing = _transfers[id];
    final t = existing != null && identical(existing.file, file)
        ? existing
        : SoulseekTransfer(username: username, file: file);
    t.requestedTier = requestedTier ?? t.requestedTier;
    if (alternatives != null) {
      t.searchId = searchId;
      t.groupId = groupId;
      t.alternatives = alternatives;
      t.triedPeers = {...?triedPeers, username};
    }
    _transfers.remove(id);
    _transfers[id] = t;
    _start(t);
    return true;
  }

  /// Runs only in response to an explicit retry action. Each peer is tried
  /// at most once as that action moves through the same result group.
  final _retryingAlternatives = <SoulseekTransfer>{};

  void rememberIPhoneSources(String id, List<SoulseekPeerFile> peers) {
    if (isIPhone) _transfers[id]?.alternatives = peers;
  }

  /// One explicit iPhone action, bound to this transfer and session. A lookup
  /// is a single track search, never a change to the user's Search tab.
  Future<void> changeIPhoneSource(
    SoulseekTransfer t,
    Future<List<SoulseekPeerFile>> Function() lookup,
  ) async {
    final route = connectedRoute;
    final engine = _engine;
    bool eligible() =>
        !_disposed &&
        identical(_transfers[t.id], t) &&
        t.queueState != 'pending' &&
        !t.hasOriginal &&
        !_filing.contains(t) &&
        transferMessage(t, now: now(), lastBytesAt: t.lastBytesAt).action ==
            MessageAction.trySomeoneElse;
    if (!isIPhone || t.switchingPeer || !eligible()) return;
    if (route == null || engine == null) {
      t.sourceNote = 'Start a Soulseek session to find another copy.';
      notifyListeners();
      return;
    }
    final tried = {
      ...t.triedPeers.map((name) => name.toLowerCase()),
      t.username.toLowerCase(),
    };
    // Grouping ranks offers by title, format and approximate size. Do
    // not silently switch to a different artist or a much longer version.
    bool compatible(SoulseekFile file) {
      final original = t.file.segments;
      final candidate = file.segments;
      if (original.length >= 3 &&
          candidate.length >= 3 &&
          original[original.length - 3].toLowerCase() !=
              candidate[candidate.length - 3].toLowerCase()) {
        return false;
      }
      final length = t.file.lengthSeconds;
      final other = file.lengthSeconds;
      return length == null || other == null || (length - other).abs() <= 2;
    }

    SoulseekPeerFile? pick() => t.alternatives
        .where(
          (offer) =>
              offer.file.size > 0 &&
              compatible(offer.file) &&
              offer.username.trim().isNotEmpty &&
              !tried.contains(offer.username.toLowerCase()) &&
              !_transfers.containsKey(
                '${offer.username}|${offer.file.filename}',
              ) &&
              !_staging.contains((
                engine,
                '${offer.username}|${offer.file.filename}',
              )),
        )
        .firstOrNull;
    t.switchingPeer = true;
    try {
      if (pick() == null) {
        t.sourceNote = 'Looking for another copy of ${t.file.basename}…';
        notifyListeners();
        final offers = await lookup();
        if (!eligible() || engine != _engine || route != connectedRoute) {
          t.sourceNote = 'The session or download changed. No switch was made.';
          return;
        }
        t.alternatives = offers;
      }
      final next = pick();
      if (next == null) {
        t.sourceNote = 'No new matching source. Try another search.';
        return;
      }
      final replacement =
          SoulseekTransfer(username: next.username, file: next.file)
            ..requestedTier = t.requestedTier
            ..alternatives = t.alternatives
            ..triedPeers = {...t.triedPeers, t.username, next.username};
      t.sourceNote = 'Trying ${next.username}…';
      notifyListeners();
      if (_iphoneMode == IPhoneSoulseekMode.direct) {
        final key = t.queueKey;
        if (key == null) {
          t.sourceNote =
              'Resume this saved download before changing its source.';
          return;
        }
        final slot = (engine, replacement.id);
        if (!_staging.add(slot)) return;
        _confirmedFiles[slot] = next.file;
        try {
          final reply = await engine.call('queueReplace', {
            'key': key,
            'file': _directFile(replacement),
          });
          if (_engine != engine || connectedRoute != route) return;
          _applyQueue(reply);
          _transfers[replacement.id]?.alternatives = t.alternatives;
          await _requestExecution(engine);
        } finally {
          _staging.remove(slot);
          _confirmedFiles.remove(slot);
        }
      } else {
        // The companion cannot resume partial bytes. Do not interrupt one.
        if (!t.state.isFinished && t.bytes > 0) {
          t.sourceNote =
              'Via Mac would restart this file. Finish or stop it before changing source.';
          return;
        }
        // Reserve the active slot before cancelling a waiter. A folder's
        // pending requests must not overtake the user's new choice.
        replacement.sourceNote =
            'Trying ${next.username} instead of ${t.username}.';
        _transfers[replacement.id] = replacement;
        try {
          _start(replacement);
        } catch (_) {
          _transfers.remove(replacement.id);
          rethrow;
        }
        t.triedPeers = replacement.triedPeers;
        t.sourceNote = 'Switched to ${next.username}.';
        if (!t.state.isFinished) {
          cancel(t, by: 'replaced', detail: next.username);
        }
      }
    } catch (error) {
      t.sourceNote = 'Could not change source. $error';
    } finally {
      t.switchingPeer = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<String?> retryAlternative(SoulseekTransfer transfer) async {
    final message = transferMessage(
      transfer,
      now: now(),
      lastBytesAt: transfer.lastBytesAt,
    );
    if (message.action != MessageAction.trySomeoneElse) return null;
    final next = transfer.alternatives
        .where(
          (offer) =>
              offer.username != transfer.username &&
              !transfer.triedPeers.contains(offer.username),
        )
        .firstOrNull;
    if (next == null || !_retryingAlternatives.add(transfer)) return null;
    try {
      final queued = await download(
        next.username,
        next.file,
        requestedTier: transfer.requestedTier,
        searchId: transfer.searchId,
        groupId: transfer.groupId,
        alternatives: transfer.alternatives,
        triedPeers: transfer.triedPeers,
      );
      if (!queued) return null;
      transfer.triedPeers = {...transfer.triedPeers, next.username};
      if (!transfer.state.isFinished) {
        cancel(transfer, by: 'replaced', detail: next.username);
      }
      return next.username;
    } finally {
      _retryingAlternatives.remove(transfer);
    }
  }

  /// Appends exactly the files the user confirmed, as one frozen batch, to
  /// the one album queue. The engine commits the batch to disk before any
  /// socket opens and downloads one file at a time. Rows that arrive after
  /// the confirmation are never added. Returns how many files were added.
  Future<int> queueDirectSelection(
    Iterable<({String peer, SoulseekFile file})> files, {
    FormatProfile? requestedTier,
  }) async {
    final route = connectedRoute;
    final engine = _engine;
    if (route == null ||
        engine == null ||
        _iphoneMode != IPhoneSoulseekMode.direct) {
      return 0;
    }
    final selected = <String, SoulseekTransfer>{};
    for (final item in files) {
      final t = SoulseekTransfer(username: item.peer, file: item.file)
        ..requestedTier = requestedTier;
      if (_staging.add((engine, t.id))) selected[t.id] = t;
    }
    if (selected.isEmpty) return 0;
    // Keep the confirmed rows' own metadata (bit rate, length) for display.
    for (final t in selected.values) {
      _confirmedFiles[(engine, t.id)] = t.file;
    }
    final Map<String, Object?> reply;
    try {
      reply = await engine.call('queueAdd', {
        'files': selected.values.map(_directFile).toList(),
      });
      // Consume the reply while the confirmed rows are still available.
      // The native event may arrive before or after the command returns.
      if (identical(engine, _engine)) _applyQueue(reply);
    } on DirectRouteException catch (e) {
      _note = e.message;
      notifyListeners();
      throw SoulseekBlockedException(SoulseekBlock.noVpn, e.message);
    } finally {
      for (final id in selected.keys) {
        _staging.remove((engine, id));
        _confirmedFiles.remove((engine, id));
      }
    }
    // A change of account or route leaves the durable queue with its owner.
    final added = (reply['added'] as num?)?.toInt() ?? 0;
    if (!identical(engine, _engine)) return added;
    await _requestExecution(engine);
    return added;
  }

  /// The single recovery action after leaving, suspension, relaunch or VPN
  /// loss: starts the session when needed (verifying the VPN when the
  /// choice is Continue over VPN), then resumes every pending track in
  /// order. Completed, refused and cancelled tracks are never requested
  /// again. Throws [SoulseekBlockedException] when it cannot.
  Future<void> resumeDirectQueue() async {
    if (_iphoneMode != IPhoneSoulseekMode.direct) return;
    // A leave choice changed during an open session applies at the next
    // Start session (sockets are bound when created); see directSessionPolicy.
    if (connectedRoute == null) await goOnline(explicitStart: true);
    final engine = _engine;
    if (engine == null || connectedRoute == null) return;
    try {
      final snapshot = await engine.call('queueResume');
      if (!identical(engine, _engine) || !isConnected) return;
      _applyQueue(snapshot);
    } on DirectRouteException catch (e) {
      _note = e.message;
      notifyListeners();
      throw SoulseekBlockedException(SoulseekBlock.noVpn, e.message);
    }
    await _requestExecution(engine);
  }

  /// Pause the album now; partials are kept for Resume album.
  Future<void> pauseDirectQueue() async {
    final engine = _engine;
    if (_iphoneMode != IPhoneSoulseekMode.direct || engine == null) return;
    final snapshot = await engine.call('queuePause');
    if (identical(engine, _engine) && isConnected) _applyQueue(snapshot);
  }

  /// Cancel every track that has not finished. Completed files stay.
  Future<void> cancelDirectQueue() async {
    final engine = _engine;
    if (_iphoneMode != IPhoneSoulseekMode.direct || engine == null) return;
    final snapshot = await engine.call('queueCancelAll', {'by': 'user'});
    if (identical(engine, _engine) && isConnected) _applyQueue(snapshot);
  }

  /// An explicit check for the settings screen. While a session is open it
  /// reports that session's binding; otherwise it verifies the live route
  /// (one DNS query through the tunnel) without logging in.
  Future<DirectRouteReport> checkDirectVpnRoute() async {
    final engine = _engine ?? iphoneDirectEngine?.call();
    if (engine == null) {
      return const DirectRouteReport(
        verified: false,
        reason: 'Soulseek on this iPhone is unavailable.',
      );
    }
    try {
      final r = await engine.call(
        identical(engine, _engine) && isConnected
            ? 'routeStatus'
            : 'verifyRoute',
      );
      final evidence = DirectRouteEvidence.fromJson(r['evidence']);
      return DirectRouteReport(
        verified: r['verified'] == true && evidence != null,
        evidence: evidence,
        reason: (r['lost'] ?? r['reason']) as String?,
      );
    } on SoulseekEngineException catch (e) {
      return DirectRouteReport(verified: false, reason: e.message);
    }
  }

  /// Reads the saved queue for the saved account without logging in.
  Future<void> loadSavedDirectQueue() async {
    final store = iphoneAccount;
    final make = iphoneDirectEngine;
    if (store == null || make == null || _disposed) return;
    if (_iphoneMode != IPhoneSoulseekMode.direct || isConnected) return;
    final inspection = ++_inspection;
    try {
      final saved = await store.read();
      if (saved == null || isConnected || _disposed) return;
      final snapshot = await make().call('inspectQueue', {
        'username': saved.username,
      });
      if (inspection != _inspection ||
          _iphoneMode != IPhoneSoulseekMode.direct ||
          isConnected ||
          _disposed) {
        return;
      }
      _selectQueueOwner(saved.username);
      _applyQueue(snapshot, offline: true);
    } catch (e) {
      soulseekLog('Soulseek saved queue: $e');
    }
  }

  Future<void> _requestExecution(SoulseekEngine engine) async {
    final queue = _directQueue;
    if (_sessionPolicy != DirectLeavePolicy.continueOverVpn ||
        queue == null ||
        !queue.running ||
        !_appVisible) {
      return;
    }
    try {
      final r = await engine.call('queueExecution', {'size': queue.bytesTotal});
      _executionGranted = r['granted'] == true;
    } catch (e) {
      _executionGranted = false;
    }
    notifyListeners();
  }

  /// What the album's active file is waiting for, in one line.
  String? _waitText(
    String user,
    Object? transfer,
    DirectQueueWait? wait, {
    required bool album,
  }) {
    final since = wait?.since;
    final at = since == null
        ? ''
        : ' since ${since.hour.toString().padLeft(2, '0')}:'
              '${since.minute.toString().padLeft(2, '0')}';
    return switch (transfer) {
      'queuedRemotely' =>
        "In $user's queue${wait?.placeInQueue == null ? '' : ', position ${wait!.placeInQueue}'}$at."
            "${album ? ' The rest of the album waits for this file.' : ''}",
      'transferring' => null,
      _ => 'Asking $user for this file$at…',
    };
  }

  void _applyQueue(Map<String, Object?> json, {bool offline = false}) {
    // FFI replies and polled events can arrive in either order.
    if (json['snapshotId'] case final int id) {
      if (id <= _lastQueueSnapshot) return;
      _lastQueueSnapshot = id;
    }
    final rows = json['items'];
    if (json['state'] == 'none' || rows is! List) {
      _directQueue = null;
      notifyListeners();
      return;
    }
    final running = json['state'] == 'running' && !offline;
    final worker = json['worker'] is bool ? json['worker'] as bool : null;
    final stalled = running && worker == false;
    final items = <SoulseekTransfer>[];
    final otherFiles = <String>{};
    DirectQueueWait? wait;
    // The active file's title, for the rows that wait behind it.
    String? activeTitle;
    for (final row in rows.whereType<Map<String, Object?>>()) {
      if (row['queueState'] == 'active' && row['filename'] is String) {
        // The file as the peer names it, without extension: titles alone
        // repeat across an album, track numbers do not.
        final name = (row['filename'] as String).split(RegExp(r'[\\\\/]')).last;
        final dot = name.lastIndexOf('.');
        activeTitle = dot > 0 ? name.substring(0, dot) : name;
      }
    }
    for (final row in rows.whereType<Map<String, Object?>>()) {
      final username = row['username'];
      final filename = row['filename'];
      final size = row['size'];
      if (username is! String || filename is! String || size is! num) continue;
      final id = '$username|$filename';
      if (row['replaces'] case final String oldId) _transfers.remove(oldId);
      var t = _transfers[id];
      final confirmed = _engine == null
          ? null
          : _confirmedFiles[(_engine!, id)];
      if (t == null ||
          (t.queueBatch != null && row['batch'] != t.queueBatch) ||
          confirmed != null &&
              !identical(t.file, confirmed) &&
              (t.state == TransferState.cancelled ||
                  t.state == TransferState.failed)) {
        _transfers.remove(id);
        t = _transfers[id] = SoulseekTransfer(
          username: username,
          file:
              confirmed ??
              SoulseekFile(
                filename: filename,
                size: size.toInt(),
                latin1Filename: row['latin1Filename'] == true,
              ),
        );
      }
      // Native snapshots describe peer work. Filing continues asynchronously
      // after the last peer byte, and may produce a different on-disk file.
      t.requestedTier ??= FormatProfile.tryParse(row['requestedTier']);
      t
        ..queueKey = row['key'] as String?
        ..queueBatch = row['batch'] as int?;
      if (_filing.contains(t) || _unfiled[t] != null) {
        items.add(t);
        continue;
      }
      final was = t.state;
      if (was != TransferState.completed || row['queueState'] != 'completed') {
        t.restored = offline || !isConnected || row['imported'] == true;
      }
      if (row['bytes'] is num && t.bytes != (row['bytes'] as num).toInt()) {
        t.lastBytesAt = _now();
      }
      final queueState = row['queueState'] as String?;
      final message = (row['queueMessage'] ?? row['failure']) as String?;
      if (row['music'] == false ||
          (indexesFile != null && !indexesFile!(t.file))) {
        otherFiles.add(id);
      }
      if (row['triedPeers'] case final List tried) {
        t.triedPeers = tried.whereType<String>().toSet();
      }
      if (row['sourceNote'] case final String note) {
        t.sourceNote = note;
      } else if (t.state == TransferState.paused && running ||
          queueState == 'cancelled' ||
          queueState == 'completed') {
        t.sourceNote = null;
      }
      t
        ..hasOriginal = row['hasOriginal'] == true
        ..queueState = queueState
        ..bytes = (row['bytes'] as num?)?.toInt() ?? t.bytes
        ..queuePosition = null;
      switch (queueState) {
        case 'completed':
          final path = row['localPath'] as String?;
          // A terminal queue entry may outlive its published file. Only
          // the journal's verified receipt can confirm that it still exists.
          if (path == null || path.trim().isEmpty || row['bytes'] != size) {
            t
              ..state = TransferState.failed
              ..localPath = null
              ..message = 'The saved file is missing or incomplete.';
            break;
          }
          if (was == TransferState.completed && row['imported'] != true) {
            // A queued snapshot may predate conversion and acknowledgement.
            break;
          }
          t
            ..localPath = path
            ..message = null;
          if (offline && row['imported'] != true && onCompleted != null) {
            t
              ..state = TransferState.paused
              ..message = 'Start a session to finish filing this download.';
          } else if (!offline &&
              row['imported'] != true &&
              onCompleted != null) {
            _importCompleted(t);
          } else {
            t.state = TransferState.completed;
          }
        case 'refused' || 'failed':
          t
            ..state = TransferState.failed
            ..message = message;
        case 'cancelled':
          t
            ..state = TransferState.cancelled
            ..message = message ?? 'Cancelled';
        case 'active' when running && !stalled:
          final rowWait = DirectQueueWait.fromJson(row['wait']);
          wait = rowWait;
          t
            ..state = switch (row['transfer']) {
              'transferring' => TransferState.transferring,
              'queuedRemotely' => TransferState.queuedRemotely,
              _ => TransferState.requested,
            }
            ..queuePosition = rowWait?.placeInQueue
            ..message =
                message ??
                _waitText(
                  username,
                  row['transfer'],
                  rowWait,
                  album: rows.length > 1,
                );
        case _ when running && !stalled:
          t
            ..state = TransferState.requested
            ..message = activeTitle == null
                ? 'Waiting in the album queue'
                : 'Waiting for “$activeTitle” first (one file at a time)';
        case _:
          t
            ..state = TransferState.paused
            ..message = pausedDownload(t);
      }
      items.add(t);
    }
    final route = json['route'];
    final pauseJson = json['pause'] is Map<String, Object?>
        ? json['pause'] as Map<String, Object?>
        : null;
    // Replacement and rollback both change a single slot's peer identity.
    // Never leave the previous queue row active in Downloads.
    final present = items.map((t) => t.id).toSet();
    for (final prior in _directQueue?.items ?? const <SoulseekTransfer>[]) {
      if (!present.contains(prior.id) &&
          identical(_transfers[prior.id], prior) &&
          !prior.state.isFinished &&
          !_filing.contains(prior)) {
        _transfers.remove(prior.id);
      }
    }
    _directQueue = DirectAlbumQueue(
      // Running without a worker is a dead queue, not a wait: show it as
      // paused so Resume album restarts it.
      state: (offline && json['state'] == 'running') || stalled
          ? 'paused'
          : json['state'] as String,
      worker: worker,
      wait: wait,
      otherFiles: otherFiles,
      items: items,
      policy: DirectLeavePolicy.values
          .where((p) => p.name == json['policy'])
          .firstOrNull,
      pause: stalled
          ? DirectQueuePause.engineError
          : DirectQueuePause.values
                .where((p) => p.name == pauseJson?['reason'])
                .firstOrNull,
      message: stalled
          ? 'The album stopped moving: nothing on this iPhone is working on '
                'it. Progress is saved. Tap Resume album.'
          : pauseJson?['message'] as String?,
      bytesDone: (json['bytesDone'] as num?)?.toInt() ?? 0,
      bytesTotal: (json['bytesTotal'] as num?)?.toInt() ?? 0,
      route: route is Map
          ? DirectRouteEvidence.fromJson(route['evidence'])
          : null,
      routeVerified: route is Map && route['verified'] == true,
      routeLost: route is Map ? route['lost'] as String? : null,
    );
    _afterTransferChange();
  }

  void _restoreDirect(List<Object?> rows) {
    _transfers.clear();
    for (final row in rows.whereType<Map<String, Object?>>()) {
      final t =
          SoulseekTransfer(
              username: row['username'] as String,
              file: SoulseekFile(
                filename: row['filename'] as String,
                size: row['size'] as int,
                latin1Filename: row['latin1Filename'] == true,
              ),
            )
            ..requestedTier = FormatProfile.tryParse(row['requestedTier'])
            ..queueKey = row['key'] as String?
            ..restored = true
            ..bytes = row['bytes'] as int;
      if (row['dismissed'] != true) _transfers[t.id] = t;
      if (row['localPath'] case final String path
          when path.trim().isNotEmpty && t.bytes == t.file.size) {
        t.localPath = path;
        if (row['imported'] != true && onCompleted != null) {
          _importCompleted(t);
        } else {
          t.state = TransferState.completed;
        }
      } else if (row['failure'] case final String message) {
        t.state = TransferState.failed;
        t.message = message;
      } else {
        t.state = TransferState.paused;
        t.message = pausedDownload(t);
      }
    }
  }

  Map<String, Object?> _directFile(SoulseekTransfer t) => {
    'username': t.username,
    'filename': t.file.filename,
    'size': t.file.size,
    'latin1Filename': t.file.latin1Filename,
    'musicFile': indexesFile?.call(t.file) ?? true,
    if (t.requestedTier != null) 'requestedTier': t.requestedTier!.wire,
  };

  void _importCompleted(SoulseekTransfer t) => unawaited(_finishDownload(t));

  void _discardDirect(SoulseekTransfer t) {
    final engine = _engine;
    if (_iphoneMode == IPhoneSoulseekMode.direct && engine != null) {
      unawaited(
        engine.call('discardDownload', _directFile(t)).catchError((
          Object error,
        ) {
          _note = 'Could not remove this download from the saved queue: $error';
          notifyListeners();
          return <String, Object?>{};
        }),
      );
    }
  }

  /// Stops one download. [by] says who asked, and is saved with an album
  /// track so its row says so: `user` (this phone's Stop), `replaced`
  /// (another source took over; [detail] is that peer) or `remote` (a
  /// paired device; [detail] is its name).
  void cancel(SoulseekTransfer t, {String by = 'user', String? detail}) {
    if (!identical(_transfers[t.id], t)) return;
    if (t.state.isFinished) return;
    if (_filing.contains(t)) {
      // The native queue has already finished its part. Cancel the local
      // filing operation, even if the file host cannot abort the await.
      t.state = TransferState.cancelled;
      _afterTransferChange();
      return;
    }
    if (t.queueKey case final key?
        when _iphoneMode == IPhoneSoulseekMode.direct) {
      final engine = _engine;
      if (engine == null) {
        _note = 'Start a session to cancel tracks of the saved album.';
        notifyListeners();
        return;
      }
      unawaited(
        engine
            .call('queueCancel', {'key': key, 'by': by, 'detail': ?detail})
            .then((snapshot) {
              if (identical(engine, _engine) && isConnected) {
                _applyQueue(snapshot);
              }
            })
            .catchError((Object error) {
              if (!identical(engine, _engine) || !isConnected) return;
              _note = 'Could not cancel this track: $error';
              notifyListeners();
            }),
      );
      return;
    }
    _transferSubs.remove(t.id)?.cancel();
    _discardDirect(t);
    if (!t.state.isFinished) t.state = TransferState.cancelled;
    _afterTransferChange();
  }

  /// The session's clock (rows tell a stalled transfer by it).
  DateTime now() => _now();

  /// Asks again for a stopped or failed download (the user's tap; nothing
  /// is retried on its own, D9).
  Future<bool> retry(SoulseekTransfer t) =>
      download(t.username, t.file, requestedTier: t.requestedTier);

  /// Removes one finished row from the list.
  void dismiss(SoulseekTransfer t) {
    if (!identical(_transfers[t.id], t) || !t.state.isFinished) return;
    _discardDirect(t);
    _transfers.remove(t.id);
    notifyListeners();
  }

  /// Set by Search (E3): ask another peer in the same result group for
  /// this file. Null until grouping knows the other sources.
  void Function(SoulseekTransfer t)? trySomeoneElse;

  void resume(SoulseekTransfer t) {
    if (!identical(_transfers[t.id], t) ||
        connectedRoute == null ||
        t.state != TransferState.paused) {
      return;
    }
    if (_iphoneMode == IPhoneSoulseekMode.direct) {
      unawaited(
        resumeDirectQueue().catchError((Object e) {
          _note = '$e';
          notifyListeners();
        }),
      );
      return;
    }
    if (_iphoneMode == IPhoneSoulseekMode.companion) {
      if (activeCount + waitingCount > 0) return;
      t.bytes = 0; // The Mac restarts interrupted files at the beginning.
    }
    _start(t);
  }

  void clearFinished() {
    if (_iphoneMode == IPhoneSoulseekMode.direct) {
      final owner = _queueOwner;
      if (owner == null || _clearingDirect != null) return;
      final targets = <String, int?>{
        for (final t in _transfers.values)
          if (t.state.isFinished && t.queueKey != null)
            t.queueKey!: t.queueBatch,
      };
      if (targets.isNotEmpty) unawaited(_clearDirect(owner, targets));
      return;
    }
    _transfers.removeWhere((_, t) => t.state.isFinished);
    notifyListeners();
  }

  Future<void> _clearDirect(String owner, Map<String, int?> targets) async {
    if (_connecting case final login?) await login.future;
    if (_closing case final closing?) await closing;
    if (_disposed || _queueOwner != owner || _clearingDirect != null) return;
    final done = Completer<void>();
    _clearingDirect = done.future;
    try {
      final engine = _engine;
      final snapshot = await (engine ?? iphoneDirectEngine!()).call(
        'queueClearFinished',
        {'targets': targets, if (engine == null) 'username': owner},
      );
      if (_disposed || _queueOwner != owner) return;
      _inspection++;
      _transfers.removeWhere(
        (_, t) =>
            t.state.isFinished &&
            targets.containsKey(t.queueKey) &&
            targets[t.queueKey] == t.queueBatch,
      );
      // A newer event can beat this reply. Still notify about removals.
      if (snapshot['snapshotId'] case final int id
          when id <= _lastQueueSnapshot) {
        notifyListeners();
      } else {
        _applyQueue(snapshot, offline: engine == null);
      }
    } catch (error) {
      if (_disposed || _queueOwner != owner) return;
      _note = 'Could not clear finished downloads. Try again.';
      soulseekLog('Soulseek clear: $error');
      notifyListeners();
    } finally {
      _clearingDirect = null;
      done.complete();
    }
  }

  void _start(SoulseekTransfer t) {
    final engine = _engine;
    if (engine == null || !isConnected) return;
    t
      ..state = TransferState.requested
      ..restored = false
      ..localPath = null
      ..message = null
      ..queuePosition = null;
    _transferSubs[t.id]?.cancel();
    _transferSubs[t.id] = engine
        .download(t.username, t.file)
        .listen(
          (u) {
            if (_phase == SoulseekPhase.offline) return;
            final news =
                u.state != t.state ||
                u.queuePosition != t.queuePosition ||
                u.message != t.message;
            if (u.bytes != t.bytes ||
                (u.state == TransferState.transferring &&
                    t.state != TransferState.transferring)) {
              t.lastBytesAt = _now();
            }
            final failedNow =
                u.state == TransferState.failed &&
                t.state != TransferState.failed;
            t
              ..state = u.state
              ..bytes = u.bytes
              ..queuePosition = u.queuePosition
              ..message = u.message
              ..localPath = u.localPath ?? t.localPath;
            if (u.state == TransferState.completed && onCompleted != null) {
              unawaited(_finishDownload(t));
              return;
            }
            if (failedNow) _failedLoudly(t);
            if (news) {
              _afterTransferChange();
            } else {
              _progressSoon();
            }
          },
          onError: (Object e) {
            _transferSubs.remove(t.id);
            if (_phase == SoulseekPhase.offline) return; // paused by teardown
            t
              ..state = TransferState.failed
              ..message = '$e';
            _failedLoudly(t);
            _afterTransferChange();
          },
          onDone: () {
            _transferSubs.remove(t.id);
            _afterTransferChange();
          },
        );
    _afterTransferChange();
  }

  Future<void> _finishDownload(SoulseekTransfer transfer) async {
    final file = onCompleted;
    if (file == null || !_filing.add(transfer)) return;
    final originalPath = transfer.localPath;
    final visible = identical(_transfers[transfer.id], transfer);
    bool obsolete() =>
        _disposed || (visible && !identical(_transfers[transfer.id], transfer));
    final direct = _iphoneMode == IPhoneSoulseekMode.direct ? _engine : null;
    _unfiled[transfer] = originalPath;
    transfer
      ..state = TransferState.transferring
      ..lastBytesAt = _now()
      ..message = 'Checking downloaded file…';
    _afterTransferChange();
    try {
      final published = await file(transfer, (_, _, detail) {
        if (obsolete() || transfer.state != TransferState.transferring) return;
        transfer
          ..lastBytesAt = _now()
          ..message = detail;
        _progressSoon();
      });
      if (obsolete() || transfer.state != TransferState.transferring) return;
      if (published.trim().isEmpty) {
        throw const FormatException('No file was saved.');
      }
      _unfiled[transfer] = null;
      transfer
        ..localPath = published
        ..state = TransferState.completed;
      if (direct != null && identical(direct, _engine)) {
        try {
          await direct.call('downloadImported', {
            ..._directFile(transfer),
            'path': originalPath,
            'published': transfer.localPath,
          });
        } catch (_) {
          transfer.message = 'Saved. Could not update the download history.';
        }
      }
    } on JobCancelled {
      transfer.state = TransferState.cancelled;
    } catch (error) {
      if (obsolete() || transfer.state == TransferState.cancelled) return;
      transfer
        ..state = TransferState.failed
        ..message = '$error';
      _failedLoudly(transfer);
    } finally {
      _filing.remove(transfer);
      if (!_disposed) _afterTransferChange();
    }
  }

  // ── Failing loudly (D9) ─────────────────────────────────────────────

  final Map<String, List<SoulseekTransfer>> _failedBatch = {};
  Timer? _failedTimer;

  /// A download failed: an OS notification per peer (files failing
  /// together are told once), never a retry on its own. The row and the
  /// downloads list keep the reason until dismissed.
  void _failedLoudly(SoulseekTransfer t) {
    (_failedBatch[t.username] ??= []).add(t);
    _failedTimer ??= Timer(const Duration(seconds: 2), () {
      _failedTimer = null;
      final batch = Map.of(_failedBatch);
      _failedBatch.clear();
      for (final MapEntry(key: user, value: pending) in batch.entries) {
        // A retry reuses the row. A new request may replace it entirely.
        final failed = pending
            .toSet()
            .where(
              (t) =>
                  identical(_transfers[t.id], t) &&
                  t.state == TransferState.failed,
            )
            .toList();
        if (failed.isEmpty) continue;
        final n = failureNotice(user, failed);
        unawaited(platform.alert(title: n.title, content: n.body));
      }
    });
  }

  void _pause(SoulseekTransfer t) {
    _transferSubs.remove(t.id)?.cancel();
    t
      ..state = TransferState.paused
      ..queuePosition = null;
  }

  void _resumePaused() {
    for (final t in [..._transfers.values]) {
      if (t.state == TransferState.paused) _start(t);
    }
  }

  /// Engines report bytes per buffer read (Soulseek.NET: many times a
  /// second per transfer). Bytes alone redraw at most four times a second.
  void _progressSoon() {
    _progressTimer ??= Timer(const Duration(milliseconds: 250), () {
      _progressTimer = null;
      notifyListeners();
    });
  }

  int _lastCardActive = -1;
  int _lastCardWaiting = -1;

  void _afterTransferChange() {
    _updateMacDownloadActivity();
    if (_iphoneMode == IPhoneSoulseekMode.direct &&
        isConnected &&
        !_appVisible &&
        _directQueue?.paused != true &&
        activeCount + waitingCount == 0) {
      unawaited(goOffline(OfflineReason.drained));
      return;
    }
    if (_phase == SoulseekPhase.draining && activeCount == 0) {
      unawaited(goOffline(OfflineReason.drained));
      return;
    }
    if (activeCount != _lastCardActive || waitingCount != _lastCardWaiting) {
      _refreshStatusCard();
    }
    _watchStalls();
    notifyListeners();
  }

  /// While anything is moving, redraw every 10 s so a transfer that stops
  /// getting bytes shows "Stalled" (M1) without waiting for an event.
  Timer? _stallTicker;
  void _watchStalls() {
    if (activeCount == 0) {
      _stallTicker?.cancel();
      _stallTicker = null;
    } else {
      _stallTicker ??= Timer.periodic(
        const Duration(seconds: 10),
        (_) => notifyListeners(),
      );
    }
  }

  // ── What the user sees ───────────────────────────────────────────────

  /// One line for the in-app banner and the ongoing card.
  // ── Uploads (M3) ─────────────────────────────────────────────────────

  void _onEngineEvent(EngineEvent e) {
    if (_iphoneMode == IPhoneSoulseekMode.direct) {
      if (e.type == 'queue') {
        if (isConnected) _applyQueue(e.data);
        return;
      }
      if (e.type == 'route') {
        _note = e.data['message'] as String? ?? _note;
        notifyListeners();
        return;
      }
      // Quiet: the route check could not make a socket (all descriptors in
      // use) and later got through again. Counts and errors only.
      if (e.type == 'routeCheck') {
        _record('slsk.route', e.data);
        return;
      }
      // Each search's counts: answers, peers turned away or reclaimed,
      // peak sockets and its outcome. Never the query, a peer or a file.
      if (e.type == 'searchStats') {
        // Only phase and the terminal result describe this search. The window
        // can also contain unrelated server, Browse, transfer or wishlist traffic.
        final window = e.data['window'];
        _record('slsk.search', {
          if (const {
            'pending',
            'queued',
            'writing',
            'written',
            'writeFailed',
          }.contains(e.data['phase']))
            'phase': e.data['phase'],
          if (window is Map)
            'window': {
              if (window['overlap'] case final bool overlap) 'overlap': overlap,
              for (final k in const [
                'serverFrames',
                'peerOffers',
                'invalidOffers',
                'preAdmissionFailed',
                'offerReuse',
                'connected',
                'connectFailed',
                'pierceWritten',
                'pierceFailed',
                'replyFrames',
                'repeatFrames',
                'decodeFailed',
                'unmatched',
                'filtered',
                'delivered',
              ])
                if (window[k] case final int count
                    when count >= 0 && count <= 0x7fffffff)
                  k: count,
            },
          for (final k in const [
            'responses',
            'users',
            'files',
            'chunks',
            'locked',
            'lateReclaimed',
            'refused',
            'routeRefused',
            'reclaimed',
            'peak',
            'live',
            'bound',
          ])
            if (e.data[k] case final int count
                when count >= 0 && count <= 0x7fffffff)
              k: count,
          if (const {
            'cancelled',
            'completed',
            'failed',
            'truncated',
          }.contains(e.data['outcome']))
            'outcome': e.data['outcome'],
          if (const {
            'stop',
            'cap',
            'replaced',
            'failed',
            'completed',
            'cancelled',
            'background',
          }.contains(e.data['reason']))
            'reason': e.data['reason'],
        });
        return;
      }
    }
    // Messages the server replays at login may come before Mai-An sees
    // the login finish: stored now, acknowledged once online.
    if (e.type == 'message' || e.type == 'privileges') {
      chat.onEvent(e);
      return;
    }
    if (!isConnected || chat.onEvent(e)) return;
    if (e.type != 'upload') return;
    final u = SoulseekUpload.fromEvent(e.data);
    if (u == null) return;
    final known = _uploads[u.id];
    if (known == null) {
      _uploads[u.id] = u;
    } else {
      known
        ..state = u.state
        ..bytes = u.bytes
        ..message = u.message
        ..reason = u.reason;
    }
    onUpload?.call(_uploads[u.id]!);
    notifyListeners();
  }

  /// Each upload change as the engine reports it (iPhone upload history).
  void Function(SoulseekUpload upload)? onUpload;

  /// Replaces what a connected iPhone Direct session shares, without ending
  /// it. The engine swaps its index when the last part arrives and cancels
  /// any queued or active upload of a file the new list no longer holds.
  /// False when there is no Direct session to update.
  Future<bool> publishDirectShares(List<Map<String, Object?>> parts) async {
    final engine = _engine;
    if (_iphoneMode != IPhoneSoulseekMode.direct ||
        !isConnected ||
        engine == null) {
      return false;
    }
    for (final part in parts) {
      await engine.call('setShares', part);
    }
    return true;
  }

  /// What the Direct engine offers peers right now: `files`, `folders`,
  /// `bytes`, `paused`. Null without a connected Direct session.
  Future<Map<String, Object?>?> directShareStatus() async {
    final engine = _engine;
    if (_iphoneMode != IPhoneSoulseekMode.direct ||
        !isConnected ||
        engine == null) {
      return null;
    }
    try {
      return await engine.call('shareStatus');
    } on SoulseekEngineException {
      return null;
    }
  }

  /// Stops sending a file to another user.
  Future<void> cancelUpload(SoulseekUpload u) async {
    final engine = _engine;
    if (engine == null || u.state.isFinished) return;
    try {
      await engine.call('cancelUpload', {'id': u.id});
    } on SoulseekEngineException catch (e) {
      soulseekLog('Soulseek cancelUpload: $e');
    }
  }

  /// Finished uploads off the list.
  void clearFinishedUploads() {
    _uploads.removeWhere((_, u) => u.state.isFinished);
    notifyListeners();
  }

  /// One file at a time: say which one, and what it waits for.
  String _albumLine(DirectAlbumQueue q) {
    final left = q.remaining;
    final active = q.active;
    final what = switch (active?.state) {
      TransferState.transferring => 'downloading',
      TransferState.queuedRemotely =>
        "in ${active!.username}'s queue"
            "${active.queuePosition == null ? '' : ' (position ${active.queuePosition})'}",
      TransferState.requested => 'asking ${active!.username}',
      _ => 'starting',
    };
    return '$left file${left == 1 ? '' : 's'} left · 1 $what, '
        '${left - 1} waiting for it';
  }

  String get statusLine {
    final parts = <String>[];
    if (activeCount > 0) parts.add('$activeCount downloading');
    if (waitingCount > 0) parts.add('$waitingCount waiting');
    if (uploadingCount > 0) parts.add('$uploadingCount uploading');
    final counts = parts.isEmpty ? '' : ' · ${parts.join(' · ')}';
    return switch (_phase) {
      SoulseekPhase.offline when macReconnectPending =>
        'Waiting to reconnect to Mac',
      SoulseekPhase.offline => 'Offline',
      SoulseekPhase.connecting =>
        isIPhone ? 'Connecting…' : 'Connecting through VPN…',
      SoulseekPhase.online
          when _iphoneMode == IPhoneSoulseekMode.direct &&
              _directQueue?.running == true =>
        'Online on this iPhone · ${_albumLine(_directQueue!)}',
      SoulseekPhase.online when isIPhone =>
        _iphoneMode == IPhoneSoulseekMode.direct
            ? 'Online on this iPhone$counts'
            : 'Online via Mac Companion$counts',
      SoulseekPhase.online =>
        stayOnline
            ? 'Online · stays online when you leave$counts'
            : 'Online through VPN$counts',
      SoulseekPhase.draining =>
        'Finishing $activeCount download${activeCount == 1 ? '' : 's'}, '
            'then going offline',
    };
  }

  void _refreshStatusCard() {
    _lastCardActive = activeCount;
    _lastCardWaiting = waitingCount;
    if (_phase == SoulseekPhase.offline) return;
    unawaited(
      platform.showStatus(
        title: switch (_phase) {
          SoulseekPhase.draining => 'Soulseek is finishing downloads',
          SoulseekPhase.connecting => 'Connecting to Soulseek',
          _ => 'Soulseek is online',
        },
        content: _phase == SoulseekPhase.draining
            ? '$statusLine. Tap Go offline to stop now.'
            : '$statusLine. Tap Go offline to stop.',
      ),
    );
  }

  void _setPhase(SoulseekPhase p) {
    if (_phase == p) return;
    final was = _phase;
    _phase = p;
    _record('slsk.phase', {'phase': p.name, 'was': was.name});
    _updateMacDownloadActivity();
    // Tell the engine to stop by itself once nothing moves: Android may
    // freeze Mai-An in the background and it can't say so then.
    final engine = _engine;
    if (engine != null &&
        p != SoulseekPhase.offline &&
        (was == SoulseekPhase.draining || p == SoulseekPhase.draining)) {
      unawaited(
        engine
            .setDraining(p == SoulseekPhase.draining)
            .catchError((Object e) => soulseekLog('Soulseek drain: $e')),
      );
    }
    if (!_disposed) notifyListeners();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _failedTimer?.cancel();
    _stallTicker?.cancel();
    _disposed = true;
    _cancelMacReconnect();
    _macEngineFactory = null;
    unawaited(_actionsSub?.cancel());
    unawaited(_teardown().whenComplete(chat.dispose));
    super.dispose();
  }
}
