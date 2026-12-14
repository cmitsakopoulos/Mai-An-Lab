import 'dart:async';
import 'dart:io';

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

/// docs/SOULSEEK_INVESTIGATION.md §3: Offline → Connecting → Online →
/// Draining → Offline.
enum SoulseekPhase { offline, connecting, online, draining }

/// Why going online was refused.
enum SoulseekBlock {
  disabled,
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
/// - D5 no linger: leaving the app ends the session at once, or as soon as
///   the downloads that are actually moving finish. Waiting downloads are
///   paused and asked for again next session.
/// - D8 consent: only [goOnline] (a Soulseek search, a download, the Go
///   online button) starts a session. No timers start one.
class SoulseekSession extends Notifier {
  SoulseekSession({
    required this.platform,
    required this.config,
    required this.engineFor,
    this.setup,
    SoulseekStore? store,
    DateTime Function()? now,
    this.reconnectFloor = const Duration(seconds: 30),
    this.stayOnlineMax = const Duration(hours: 2),
    this.stayOnlineReminder = const Duration(minutes: 15),
  }) : _now = now ?? DateTime.now {
    chat = SoulseekChat(
      store: store ?? SoulseekStore(null),
      engine: () => isConnected ? _engine : null,
      online: () => isConnected,
      now: _now,
    );
    _actionsSub = platform.actions.listen(_onAction);
    // A card left behind by a previous process is stale.
    unawaited(platform.clearStatus());
  }

  final SoulseekPlatform platform;

  /// Fetches and installs the engine (GitHub's, from Settings → Updates);
  /// null where there's no updater. The "isn't installed" message offers it.
  void Function()? installEngine;
  final SoulseekConfig Function() config;

  /// M4: messages, the room, the wishlist, privileges, browsing.
  late final SoulseekChat chat;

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

  DateTime? _stayOnlineUntil;
  DateTime? get stayOnlineUntil => _stayOnlineUntil;
  bool get stayOnline => _stayOnlineUntil != null;
  Timer? _stayTimer;
  Timer? _stayReminder;

  Completer<bool>? _connecting;
  SoulseekBlockedException? _lastFailure;
  StreamSubscription<NetworkStatus>? _netSub;
  StreamSubscription<EngineEnd>? _engineSub;
  Timer? _progressTimer;
  StreamSubscription<String>? _actionsSub;
  final _searchSubs = <StreamSubscription<Object?>>{};
  final _searchOuts = <StreamController<SoulseekResponse>>{};

  final _transfers = <String, SoulseekTransfer>{};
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
  /// search they typed, a Resume) logs in again; a job never does (D24).
  /// [takeOver] is the user's answer to "Soulseek is online on your other
  /// device" (D22).
  Future<void> goOnline({bool resume = false, bool takeOver = false}) async {
    if (_kicked && !resume) {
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
    _takingOver = takeOver;
    try {
      await beforeLogin?.call();
      await _connect();
      _kicked = false;
      _lastFailure = null;
      done.complete(true);
    } on SoulseekBlockedException catch (e) {
      _lastFailure = e;
      done.complete(false);
      rethrow;
    } catch (e) {
      final failure = SoulseekBlockedException(
        SoulseekBlock.loginFailed,
        'Could not connect: $e',
      );
      _lastFailure = failure;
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
      cfg.enabled,
      SoulseekBlock.disabled,
      'Soulseek is off. Turn it on in Settings → Account.',
    );
    // The wrong client: any app can take the engine's package name. Only
    // one signed with Mai-An's key gets the password or the session.
    final id = await platform.engineIdentity();
    _block(
      id.installed,
      SoulseekBlock.engineMissing,
      "The Soulseek engine isn't installed. Install it from Settings → "
      'Updates (or from your computer).',
    );
    _block(
      id.trusted,
      SoulseekBlock.engineUntrusted,
      "The app installed as the Soulseek engine isn't signed with "
      "Mai-An's key, so Mai-An won't give it your password or connect "
      'through it. Uninstall it and install the engine built with Mai-An.',
    );
    final found = engineFor(cfg);
    _block(
      found != null,
      SoulseekBlock.engineMissing,
      'Soulseek runs only on Android.',
    );
    final engine = found!;
    _block(
      cfg.hasCredentials,
      SoulseekBlock.credentials,
      'Add your Soulseek username and password in Settings → Account.',
    );
    _block(
      cfg.hasValidPort,
      SoulseekBlock.port,
      'Set the port your VPN forwards to this phone (1024–65535) in '
      'Settings → Account.',
    );
    final health = await platform.notificationHealth();
    _block(
      health.ok,
      SoulseekBlock.notifications,
      "Turn on Mai-An's notifications, including “Soulseek connection” "
      'and “Soulseek alerts”. Mai-An only connects while it can show you '
      "that it's connected.",
    );
    final net = await platform.networkStatus();
    _lastNetwork = net;
    _block(
      net.isVpnUp,
      SoulseekBlock.noVpn,
      'No VPN. Mai-An only connects to Soulseek through a VPN. Turn yours '
      'on and try again.',
    );
    if (_lastDisconnect case final last?) {
      final wait = reconnectFloor - _now().difference(last);
      _block(
        wait <= Duration.zero,
        SoulseekBlock.cooldown,
        'Reconnecting quickly can get you banned. Try again in '
        '${wait.inSeconds + 1} s.',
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
    _netSub ??= platform.networkChanges.listen(_onNetwork);
    await platform.watchNetwork(true);
    _engineSub = engine.ended.listen(_onEngineEnded);
    _eventSub = engine.events.listen(_onEngineEvent);
    unawaited(
      platform.showStatus(
        title: 'Connecting to Soulseek',
        content: 'Through your VPN. Tap Go offline to stop.',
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

    try {
      await engine.connect(
        username: cfg.username.trim(),
        password: cfg.password,
        listenPort: cfg.listenPort,
        networkId: _boundNetworkId,
        setup: setupNow,
      );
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

    _onlineSince = _now();
    _setPhase(SoulseekPhase.online);
    chat.sessionOnline();
    _refreshStatusCard();
    unawaited(
      platform.alert(
        title: 'Soulseek is online',
        content:
            'Connected through your VPN. You stay online only while '
            'Mai-An is open or a download is moving.',
      ),
    );
    _resumePaused();
    // The app may have been hidden while we logged in.
    if (!_appVisible) _windDown();
  }

  /// Still connecting, still on the VPN network the gate passed? If not,
  /// end it (the engine too, even if teardown already ran) and refuse.
  Future<void> _checkStillBound(SoulseekEngine engine) async {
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

  Future<void> goOffline(OfflineReason reason, {String? detail}) async {
    if (_phase == SoulseekPhase.offline) return;
    final wasConnected = isConnected;
    final paused = await _teardown();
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
        t.queuePosition = null;
        paused++;
      }
    }
    for (final s in [..._transferSubs.values]) {
      await s.cancel();
    }
    _transferSubs.clear();
    final engine = _engine;
    _engine = null;
    _lastDisconnect = _now();
    await platform.clearStatus();
    await _netSub?.cancel();
    _netSub = null;
    await platform.watchNetwork(false);
    if (engine != null) await _quietDisconnect(engine);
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
      OfflineReason.vpnLost =>
        'Your VPN dropped, so Mai-An disconnected straight away.',
      OfflineReason.vpnChanged =>
        'Your VPN reconnected or changed server. Mai-An does not reconnect '
            'by itself: go online again when you are ready.',
      OfflineReason.appClosed => 'You left Mai-An, so it disconnected.',
      OfflineReason.drained =>
        'Your downloads finished after you left, so Mai-An disconnected.',
      OfflineReason.notifications =>
        "Mai-An's notifications were turned off, so it disconnected.",
      OfflineReason.engine =>
        'The Soulseek engine stopped${detail == null ? '' : ' ($detail)'}, '
            'so Mai-An is offline.',
      OfflineReason.error => 'The connection ended.',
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
    unawaited(
      goOffline(switch (end.reason) {
        EngineEndReason.network => OfflineReason.vpnLost,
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
    if (_phase == SoulseekPhase.offline) return;
    if (stayOnline) return;
    _windDown();
  }

  Future<void> appShown() async {
    _appVisible = true;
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
    if (on == stayOnline) return;
    if (!on) {
      _clearStayOnline();
      notifyListeners();
      if (!_appVisible) _windDown();
      _refreshStatusCard();
      return;
    }
    if (!isConnected) return;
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

  /// Goes online if needed (a Soulseek search is consent), then streams
  /// peer responses until the search window closes.
  Future<Stream<SoulseekResponse>> search(String query) async {
    await goOnline(resume: true);
    final engine = _engine;
    if (engine == null || !isConnected) {
      throw SoulseekBlockedException(
        SoulseekBlock.loginFailed,
        _note ?? 'Soulseek went offline.',
      );
    }
    final out = StreamController<SoulseekResponse>();
    _searchOuts.add(out);
    late final StreamSubscription<SoulseekResponse> sub;
    sub = engine
        .search(query)
        .listen(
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
    final existing = _transfers[id];
    if (existing != null && _filing.contains(existing)) return false;
    if (existing != null &&
        existing.state != TransferState.failed &&
        existing.state != TransferState.cancelled &&
        existing.state != TransferState.paused) {
      return false;
    }
    if (existing != null) {
      existing.requestedTier = requestedTier ?? existing.requestedTier;
      final raw = _unfiled[existing];
      if (raw != null && File(raw).existsSync()) {
        unawaited(_finishDownload(existing));
        return true;
      }
      _unfiled[existing] = null;
    }
    await goOnline(resume: resume);
    final t = existing ?? SoulseekTransfer(username: username, file: file);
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
      if (!transfer.state.isFinished) cancel(transfer);
      return next.username;
    } finally {
      _retryingAlternatives.remove(transfer);
    }
  }

  void cancel(SoulseekTransfer t) {
    _transferSubs.remove(t.id)?.cancel();
    if (!t.state.isFinished) t.state = TransferState.cancelled;
    _afterTransferChange();
  }

  /// The session's clock (rows tell a stalled transfer by it).
  DateTime now() => _now();

  /// Asks again for a stopped or failed download (the user's tap; nothing
  /// is retried on its own, D9).
  Future<bool> retry(SoulseekTransfer t) => download(t.username, t.file);

  /// Removes one finished row from the list.
  void dismiss(SoulseekTransfer t) {
    if (!t.state.isFinished) return;
    _transfers.remove(t.id);
    notifyListeners();
  }

  /// Set by Search (E3): ask another peer in the same result group for
  /// this file. Null until grouping knows the other sources.
  void Function(SoulseekTransfer t)? trySomeoneElse;

  void clearFinished() {
    _transfers.removeWhere((_, t) => t.state.isFinished);
    notifyListeners();
  }

  void _start(SoulseekTransfer t) {
    final engine = _engine;
    if (engine == null || !isConnected) return;
    t
      ..state = TransferState.requested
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
    _unfiled[transfer] = transfer.localPath;
    transfer
      ..state = TransferState.transferring
      ..lastBytesAt = _now()
      ..message = 'Checking downloaded file…';
    _afterTransferChange();
    try {
      transfer.localPath = await file(transfer, (_, _, detail) {
        if (transfer.state == TransferState.cancelled) return;
        transfer
          ..lastBytesAt = _now()
          ..message = detail;
        _progressSoon();
      });
      _unfiled[transfer] = null;
      transfer.state = TransferState.completed;
    } on JobCancelled {
      transfer.state = TransferState.cancelled;
    } catch (error) {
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
      for (final MapEntry(key: user, value: failed) in batch.entries) {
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
    // Messages the server replays at login may come before Mai-An sees
    // the login finish: stored now, acknowledged once online.
    if (e.type == 'message') {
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
        ..message = u.message;
    }
    notifyListeners();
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

  String get statusLine {
    final parts = <String>[];
    if (activeCount > 0) parts.add('$activeCount downloading');
    if (waitingCount > 0) parts.add('$waitingCount waiting');
    if (uploadingCount > 0) parts.add('$uploadingCount uploading');
    final counts = parts.isEmpty ? '' : ' · ${parts.join(' · ')}';
    return switch (_phase) {
      SoulseekPhase.offline => 'Offline',
      SoulseekPhase.connecting => 'Connecting through VPN…',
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
    unawaited(_actionsSub?.cancel());
    unawaited(_teardown().whenComplete(chat.dispose));
    super.dispose();
  }
}
