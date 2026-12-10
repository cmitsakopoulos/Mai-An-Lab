part of 'sync_manager.dart';

/// Path events (PLAN_5.1_NETWORK.md, N1): the link reacts to what the OS
/// and iroh say happened, at once, instead of finding out at the next
/// probe or heartbeat.
///
/// * Android's default network changed (LinkWatch.kt → [networkChanged]):
///   iroh is told, the link in use is checked now, and a phone that is
///   back on Wi-Fi looks for the computer on it.
/// * The remote tunnel's paths changed ([tunnelEvent]): the label shown
///   follows the selected path, a closed connection is checked now, and a
///   direct path to a private address says the computer is on this LAN.
class _NetState {
  Map<String, Object?>? net;
  Map<String, Object?>? lastPing;
  Timer? settle;
  bool checking = false;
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
    if (was != null &&
        was['transport'] == net['transport'] &&
        was['iface'] == net['iface'] &&
        was['validated'] == net['validated']) {
      return;
    }
    _net.settle?.cancel();
    _net.settle = Timer(settle, () => unawaited(_reactToNetwork()));
  }

  bool get _onLanNow {
    final n = _net.net;
    if (n == null) return true; // not known: as before
    final t = n['transport'];
    return t == 'wifi' ||
        t == 'ethernet' ||
        (t == 'vpn' && n['under'] == 'wifi');
  }

  Future<void> _reactToNetwork() async {
    final t = _net.net?['transport'];
    _homeCheckedAt = null;
    if (remote case final r? when r.active) unawaited(r.networkChanged());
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
        unawaited(_tryHomePath(_net.lastPing ?? const {}));
    }
  }

  static bool _privateAddr(Object? addr) {
    if (addr is! String) return false;
    final i = addr.lastIndexOf(':');
    final h = i > 0 ? addr.substring(0, i) : addr;
    return isPrivateIpv4(h) && !h.startsWith('127.');
  }

  /// The last ping's reply, for the computer's LAN addresses (`lan`).
  void _notePing(Map<String, Object?> info) => _net.lastPing = info;
}
