part of 'sync_manager.dart';

/// Path events (PLAN_5.1_NETWORK.md, N1): the link reacts to what the OS
/// and iroh say happened, at once, instead of finding out at the next
/// probe or heartbeat.
///
/// * Android's default network changed (LinkWatch.kt → [networkChanged]):
///   iroh is told (the remote tunnel's endpoint and the friend one), the
///   link in use is checked now, and a phone that is back on Wi-Fi looks
///   for the computer on it.
/// * The remote tunnel's paths changed ([tunnelEvent]): the label shown
///   follows the selected path, a closed connection is checked now, and a
///   direct path to a private address says the computer is on this LAN.
class _NetState {
  Map<String, Object?>? net;
  Map<String, Object?>? lastPing;
  Timer? settle;
  bool checking = false;

  /// Since when the probe has been looking, for its back-off; null while
  /// connected.
  Duration? lookingSince;

  /// Completed to end the probe loop's rest early.
  Completer<void>? wake;

  /// Heartbeat ticks skipped while the live socket was up.
  int quiet = 0;

  /// The computers that said they were going to sleep (their keys) and
  /// when, until they answer again or the user looks for one.
  final slept = <String, DateTime>{};

  /// The last such goodbye: for [SyncPaths.settleAsleep] after it nothing
  /// is dialled, or a computer still falling asleep would answer.
  Duration? goodbyeAt;

  /// Since when the tunnel has run over a relay, and whether the screen
  /// was told there is something to do about it ([SyncPaths.relayTip]).
  Duration? relayedSince;
  bool tipShown = false;
}

final _netStates = Expando<_NetState>();

extension SyncPaths on CompanionSyncManager {
  _NetState get _net => _netStates[this] ??= _NetState();

  /// How long a burst of network callbacks (Wi-Fi lost, then mobile data
  /// validated) is let settle before reacting once.
  static const settle = Duration(milliseconds: 600);

  /// Android's default network: `{transport: wifi|cell|vpn|ethernet|usb|
  /// other|none, under, validated, metered, iface}`.
  void networkChanged(Map<String, Object?> net) {
    final was = _net.net;
    _net.net = net;
    if (net['transport'] != 'none') meteredNow(net['metered'] == true);
    if (was != null &&
        was['transport'] == net['transport'] &&
        was['iface'] == net['iface'] &&
        was['validated'] == net['validated'] &&
        was['captive_portal'] == net['captive_portal']) {
      return;
    }
    _net.settle?.cancel();
    _net.settle = Timer(settle, () => unawaited(_reactToNetwork()));
  }

  /// Display hint only. A private address alone does not identify USB.
  bool get wiredIPhoneLan =>
      Platform.isIOS &&
      isConnected &&
      !viaRemote() &&
      _net.net?['transport'] == 'ethernet';

  bool get _onLanNow {
    final n = _net.net;
    if (n == null) return true; // not known: as before
    final t = n['transport'];
    return t == 'wifi' ||
        t == 'ethernet' ||
        (t == 'vpn' && n['under'] == 'wifi');
  }

  /// On mobile data alone (or nothing, or a VPN over mobile data): no home
  /// network here, unless this phone's own hotspot makes one.
  bool get _noLan {
    final t = _net.net?['transport'];
    return t == 'cell' ||
        t == 'none' ||
        (t == 'vpn' && _net.net?['under'] == 'cell');
  }

  /// Whether the OS or iroh reports a captive portal (hotel/café sign-in).
  bool get captivePortal =>
      _net.net?['captive_portal'] == true ||
      ((remote?.status()['net'] as Map?)?['captive_portal'] == true);

  /// Current OS network transport (`wifi`, `cell`, `vpn`, `ethernet`, `none`),
  /// or null when unknown.
  String? get currentTransport => _net.net?['transport'] as String?;

  /// Whether iroh's selected path is direct to a private LAN address (proving
  /// both devices are on the same local network).
  bool get onDirectPrivateLan {
    if (!viaRemote()) return false;
    final sel = (remote?.status()['path'] as Map?)?['selected'];
    if (sel is! Map || sel['kind'] != 'direct') return false;
    return _privateAddr(sel['addr']);
  }

  /// Whether the current link runs over iroh's post-quantum mTLS tunnel.
  bool get isPqEncrypted => viaRemote() && (remote?.status()['pq'] == true);

  /// Whether this phone's own friends connection should spare the mobile
  /// radio: the app is out of sight, away from Wi-Fi, and Stay reachable is
  /// off. An iPhone keeps none in the background anyway.
  bool get friendsSpare =>
      !Platform.isIOS && host.inBackground && _noLan && !_reachable;

  Future<String?> _hotspot() => _hotspotIp(_net.net?['iface'] as String?);

  /// Whether a computer's home address may answer from here. Through a VPN
  /// it may.
  Future<bool> _lanInReach() async =>
      _net.net?['transport'] != 'cell' || await _hotspot() != null;

  /// The address discovery asks from: this phone's on the LAN, or on its
  /// own hotspot; '' when there is no one to ask.
  Future<String> _askFrom() async =>
      _noLan ? await _hotspot() ?? '' : await _localIp();

  Future<void> _reactToNetwork() async {
    final t = _net.net?['transport'];
    _lookAfresh();
    _homeCheckedAt = null;
    if (remote case final r? when r.active) unawaited(r.networkChanged());
    // The friend endpoint is a second iroh endpoint: it re-checks its
    // paths too, and what waited for friends goes now (PLAN_FRIENDS P0).
    unawaited(friends?.networkChanged(online: t != 'none'));
    if (!_enabled || isAsleep) return;
    final c = client;
    if (isConnected && c != null) {
      final via = _viaKind(c);
      if (via == 'wifi') {
        // The LAN may be gone (or still there: a computer on this phone's
        // hotspot): ask now rather than at the next heartbeat.
        await _checkNow('network: $t');
      } else if (via == 'remote' && _onLanNow) {
        await _tryHomePath(_net.lastPing ?? const {});
      } else if (via == 'remote') {
        await _checkNow('network: $t', timeout: _tunnelPingTimeout);
      }
      return;
    }
    if (_attending && t != 'none') unawaited(probeOnce());
  }

  /// One ping now; no answer drops the link (and looks again) instead of
  /// waiting for two heartbeats to miss.
  Future<void> _checkNow(
    String why, {
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final c = client;
    if (!isConnected || c == null || _net.checking) return;
    _net.checking = true;
    try {
      final info = await c.ping(timeout: timeout);
      if (identical(client, c)) {
        _misses = 0;
        _net.lastPing = info;
      }
    } catch (e) {
      if (!identical(client, c) || !isConnected) return;
      _journal('keepalive.miss', {'why': why, 'error': '$e'.split('\n').first});
      _setDisconnected('The computer stopped answering ($why)');
      if (_attending) unawaited(probeOnce());
    } finally {
      _net.checking = false;
    }
  }

  /// One of the remote tunnel's events (maian_p2p `paths.rs`).
  void tunnelEvent(Map<String, Object?> e) {
    final kind = '${e['kind']}';
    if (kind == 'path.open' || kind == 'path.lagged') return;
    _journal('p2p.$kind', {
      for (final k in const ['path', 'addr', 'rtt_ms', 'why', 'n'])
        if (e[k] != null) k: e[k],
    });
    if (remote?.refusal(e) ?? false) return _remoteRefused();
    if (!viaRemote()) return;
    final label = remote?.pathLabel;
    if (label != _pathLabel) {
      _pathLabel = label;
      _changed();
    }
    switch (kind) {
      case 'conn.down':
        // iroh dials again on its own; the check waits for it a while.
        unawaited(_checkNow('tunnel closed', timeout: _tunnelPingTimeout));
      case 'path.selected' || 'conn.up'
          when e['path'] == 'direct' && _privateAddr(e['addr']):
        // A direct path to a private address: the computer is on this
        // LAN, where plain HTTP is ~3× faster (N0's bench).
        _homeCheckedAt = null;
        unawaited(_tryHomePath(_net.lastPing ?? const {}, near: true));
    }
  }

  /// The computer the tunnel dials no longer knows this phone: the tunnel
  /// closes, the user hears it once, and another computer is tried.
  void _remoteRefused() {
    final r = remote!;
    final name = _firstNonEmpty([
      for (final k in known.all)
        if (k.p2pMac == r.turnedAwayBy) k.name,
    ], 'The computer');
    if (viaRemote()) {
      _setDisconnected('The computer no longer knows this phone');
    }
    unawaited(r.stop());
    if (!host.inBackground) {
      host.snack(
        '$name no longer knows this phone. To use it again, pair it under '
        'Settings → Devices & Sync.',
        icon: SyncIcon.linkOff,
      );
    }
    _changed();
    if (_attending) unawaited(probeOnce());
  }

  static bool _privateAddr(Object? addr) {
    if (addr is! String) return false;
    var s = addr.trim();
    // Tunnel status formats TransportAddr::Ip as `Ip(192.168.1.4:48945)`.
    if (s.startsWith('Ip(') && s.endsWith(')')) {
      s = s.substring(3, s.length - 1);
    }
    final i = s.lastIndexOf(':');
    final h = i > 0 ? s.substring(0, i) : s;
    return isPrivateIpv4(h) && !h.startsWith('127.');
  }

  /// The last ping's reply, for the computer's LAN addresses (`lan`).
  void _notePing(Map<String, Object?> info) => _net.lastPing = info;

  /// How long the probe loop rests before looking again: every 4 s for
  /// the first minute of looking, then 15 s, then a minute. Events (the
  /// app opened, a network change, the cable, a beacon) look at once
  /// anyway, so the back-off costs nothing when something changes.
  Duration _probeWait() {
    if (isConnected) {
      _net.lookingSince = null;
      return _probeInterval;
    }
    if (_allSleep && _waiting == 0) {
      return _fallingAsleep ? settleAsleep : lookAsleep;
    }
    final now = _clock.elapsed;
    final since = _net.lookingSince ??= now;
    final d = now - since;
    if (d < const Duration(minutes: 1)) return _probeInterval;
    if (d < const Duration(minutes: 5)) return const Duration(seconds: 15);
    return const Duration(minutes: 1);
  }

  /// The probe loop's rest ([_probeWait]), cut short by [_lookAfresh].
  Future<void> _probeRest() {
    final w = _net.wake = Completer<void>();
    final t = Timer(_probeWait(), () {
      if (!w.isCompleted) w.complete();
    });
    return w.future.whenComplete(t.cancel);
  }

  // ── a computer that says goodbye ──────────────────────────────────────

  static const settleAsleep = Duration(seconds: 15);

  /// How often a sleeping computer is looked for: its beacon tells sooner
  /// at home, and opening the app, changing network or asking for a song
  /// looks at once.
  static const lookAsleep = Duration(minutes: 2);

  bool get _fallingAsleep {
    final at = _net.goodbyeAt;
    return at != null && _clock.elapsed - at < settleAsleep;
  }

  /// Every computer this phone could use said it went to sleep.
  bool get _allSleep {
    final slept = _net.slept;
    if (slept.isEmpty) return false;
    final keys = {
      for (final k in known.all)
        if (k.token.isNotEmpty) k.token,
      if (_token.isNotEmpty) _token,
    };
    return keys.every(slept.containsKey);
  }

  /// When the computer in use said it was going to sleep, while it hasn't
  /// answered since; null otherwise.
  DateTime? get computerSlept => isConnected ? null : _net.slept[_token];

  /// The computer closed the live link and said why.
  void goodbye(String why) {
    if (!isConnected) return;
    final name = _macName('The computer');
    switch (why) {
      case 'sleep':
        _net.slept[client?.authToken ?? _token] = DateTime.now();
        _net.goodbyeAt = _clock.elapsed;
        _setDisconnected('$name went to sleep');
        // iroh would knock every 30 s.
        if (remote case final r? when r.active) {
          _afterLive(() => !isConnected && _fallingAsleep, r.stop);
        }
      // Back in seconds when it restarts for an update: looked for as
      // usual, the reason shown meanwhile.
      case 'quit':
        _setDisconnected('Mai An Companion was closed on $name');
      case 'phone-connection-off':
        _setDisconnected('$name turned its phone connection off');
    }
  }

  // ── a network that leaves only the relay ──────────────────────────────

  /// How long a link may stay on the relay before the screen says what to
  /// do about it: a direct path usually takes a few seconds.
  static const relayGrace = Duration(seconds: 10);

  /// What keeps this link on the relay and what gets past it, once it has
  /// been there for [relayGrace]; null when direct, or nothing is known.
  RelayTip? get relayTip {
    final r = remote, since = _net.relayedSince;
    if (r == null || since == null || !viaRemote()) return null;
    if (_clock.elapsed - since < relayGrace) return null;
    return p2pRelayTip(
      r.status(),
      name: _macName('the computer'),
      peer: r.macReach,
      iphone: defaultTargetPlatform == TargetPlatform.iOS,
    );
  }

  /// Each heartbeat, costing no request: follows how long the relay has
  /// carried the link, and tells the screen when the tip comes or goes.
  void _watchRelay() {
    final r = remote;
    final relayed =
        r != null &&
        isConnected &&
        viaRemote() &&
        p2pRelayed(r.status()) == true;
    if (!relayed) {
      _net.relayedSince = null;
    } else {
      _net.relayedSince ??= _clock.elapsed;
    }
    final show = relayTip != null;
    if (show != _net.tipShown) {
      _net.tipShown = show;
      _changed();
    }
  }

  /// Something changed: look again now, and quickly for a while.
  void _lookAfresh() {
    listener?.afresh();
    final had = _net.lookingSince != null;
    _net.lookingSince = null;
    final w = _net.wake;
    if (had && w != null && !w.isCompleted) w.complete();
  }

  /// While the live socket is up it is the witness (both ends ping it
  /// every 20 s and it closes on a missed pong; when it drops, the link is
  /// checked at once): the REST heartbeat runs every fourth tick (a
  /// minute) for the shared work, instead of every 15 s. Each skipped
  /// ping is a radio wake-up saved.
  bool _quietTick() {
    if (!isLive || !isConnected) {
      _net.quiet = 0;
      return false;
    }
    if (++_net.quiet < 4) return true;
    _net.quiet = 0;
    return false;
  }

  /// The live socket dropped: is the computer still there?
  void _liveDropped() {
    if (isConnected) unawaited(_checkNow('live link dropped'));
  }

  /// A transfer URL queued on another path, moved to the one the session
  /// uses now (5.1 N2); null to leave it.
  String? rebaseTransfer(String url) {
    final c = client;
    if (!isConnected || c == null) return null;
    return rebaseCompanionUrl(url, c.baseUrl, c.authToken);
  }

  /// Resolves true once the link is up (at once if it is), false after
  /// [max]. Looking speeds up meanwhile: work is waiting.
  /// For a transfer that just lost its link (N2): ask the computer now,
  /// so a gone link is noticed in seconds, then wait for it as
  /// [whenConnected] does. A link that still answers is tried again.
  Future<bool> linkBackAfterLoss(Duration max) async {
    final c = client;
    if (isConnected && c != null) {
      await _checkNow(
        'a transfer failed',
        timeout: _viaKind(c) == 'remote'
            ? _tunnelPingTimeout
            : const Duration(seconds: 2),
      );
    }
    return whenConnected(max);
  }

  /// Before a big download: a connection starts on a relay and usually
  /// turns direct within seconds, so a relayed one gets [max] to do so, and
  /// the computer's home addresses are tried now. Back as soon as the path
  /// is direct (or Wi-Fi, or the cable), or [stop] says so.
  Future<void> settleDirect(
    bool Function() stop, {
    Duration max = const Duration(seconds: 8),
  }) async {
    final until = _clock.elapsed + max;
    await refreshLinkCost();
    if (!(linkCost?.relayed ?? false)) return;
    unawaited(lookForHome());
    while (!stop() && _clock.elapsed < until) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await refreshLinkCost();
      if (!(linkCost?.relayed ?? false)) return;
    }
  }

  /// Tries the computer's home addresses now, not at the next minute's turn.
  Future<void> lookForHome() async {
    if (!viaRemote()) return;
    _homeCheckedAt = null;
    await _tryHomePath(_net.lastPing ?? const {});
  }

  /// For a heavy job starting now (5.1, from N2): after a drop, whether
  /// to carry on on the path the link came back on. A path no costlier
  /// than the one the job started on goes on; on a costlier one (a relay,
  /// mobile data) an [automatic] job waits and one the user started says
  /// what it costs and asks ([heavyVerdict]).
  Future<bool> Function() pathGuard({
    required bool automatic,
    required String what,
  }) {
    final start = linkCost;
    return () async {
      await refreshLinkCost();
      final c = linkCost;
      if (c == null || !c.costly) return true;
      if (start != null &&
          (start.relayed || !c.relayed) &&
          (start.metered || !c.metered)) {
        return true;
      }
      switch (heavy(automatic: automatic)) {
        case HeavyVerdict.go:
          return true;
        case HeavyVerdict.wait:
          return false;
        case HeavyVerdict.ask:
          final ask = confirmCost;
          if (ask == null) return true;
          return ask(
            title: 'Carry on $what?',
            message: 'The link moved while it ran. ${c.notice(null)}',
            go: 'Carry on',
          );
      }
    };
  }

  Future<bool> whenConnected(Duration max) {
    if (isConnected) return Future.value(true);
    // Sync turned off: nothing will bring the link back.
    if (!_enabled) return Future.value(false);
    _lookAfresh();
    // Someone waiting looks for the link even in the background (5.3 C3),
    // and a link paused for idleness comes back for them.
    _waiting++;
    if (isAsleep) {
      unawaited(start());
    } else {
      unawaited(probeOnce());
    }
    final done = Completer<bool>();
    late final void Function() listen;
    late final Timer timer;
    void finish(bool up) {
      if (done.isCompleted) return;
      timer.cancel();
      removeListener(listen);
      _waiting--;
      done.complete(up);
    }

    timer = Timer(max, () => finish(false));
    listen = () {
      if (!isConnected && _enabled) return;
      finish(isConnected);
    };
    addListener(listen);
    return done.future;
  }
}

/// 5.1 N3: a computer woke this phone (lib/network/wake_channel.dart).
extension SyncWake on CompanionSyncManager {
  /// Looks for the computer now and keeps the link up in the background,
  /// as Stay reachable does, while the wake lasts ([isReachable] says so).
  /// Sync turned off stays off: a wake doesn't turn it on.
  void woken() {
    _journal('phone.woken');
    if (!_enabled) return;
    remote?.askAgain();
    _lookAfresh();
    if (isAsleep) {
      unawaited(start());
    } else if (!isConnected) {
      unawaited(probeOnce());
    }
    _syncLive(why: 'woken');
    _syncRemote();
  }

  /// The wake is over: the link follows the usual background rules again.
  void wakeEnded() {
    _journal('phone.wake_done');
    _syncLive(why: 'wake-done');
    _syncRemote();
  }

  /// The wake card's Disconnect (L4): the link to the computer goes for
  /// now; nothing is unpaired. Whatever moves to or from it stops. Opening the app or the
  /// next wake brings the link back.
  void disconnectForNow() {
    if (!_enabled || isAsleep) return;
    // Offload, backup and downloads from it stop too, so none of them
    // reports "lost the connection" for a link the user ended.
    for (final j in ProgressNotifier.computerJobs.toList()) {
      ProgressNotifier.cancelJob(j.job);
    }
    _sleep(why: 'user');
    _syncLive(why: 'user-disconnect');
  }

  /// Whether something is still moving (transfers, sends, offload).
  bool get busyForWake => _transferring;

  /// Whether music playing here holds the link ([_musicHolds]): a woken
  /// phone stays while it does, so the computer that started it can still
  /// pause it.
  bool get playingForWake =>
      (_nowShare?.player.playing ?? false) && _musicHolds;

  /// Whether a Companion page is open on the computer now.
  bool get macWatching => isConnected && (_nowShare?.watched ?? false);

  /// How long since the computer last asked something of this phone (or
  /// it was used otherwise: [touch]).
  Duration get sinceUse => _clock.elapsed - _lastActivity;

  /// Names the computer in use for the wake ticket's bookkeeping.
  String? get wakeComputerKey {
    final t = '${_pref('companion_paired_token', '')}';
    return t.isEmpty ? null : t;
  }
}
