import 'dart:async';

import 'package:flutter/foundation.dart';

import 'companion_client.dart';
import 'p2p_link.dart';

/// The phone's end of the remote link (REMOTE_PARITY_PLAN.md, phase A):
/// reach the paired Mac from anywhere, with no VPN and no port forwarding.
///
/// * While paired over Wi-Fi or USB, the phone **enrolls**: it hands the Mac
///   its iroh key and keeps the Mac's (`companion_p2p_mac`). The Mac's ping
///   says which phone key it holds, so a Mac that forgot this phone (unpair,
///   reinstall) is enrolled again the next time they meet at home.
/// * Once enrolled, [ensureRunning] **dials** the Mac by its key and gives a
///   loopback port. The sync manager tries it after USB and the saved LAN
///   address; everything (REST, the live WebSocket, transfers) then runs
///   over it unchanged, end-to-end encrypted, direct where the networks
///   allow and relayed where they don't.
/// * The tunnel runs only while the app is open or playing, like the rest
///   of the link. The phone stays the one who decides when it's reachable.
class RemoteLink extends ChangeNotifier {
  RemoteLink({
    required this.lib,
    required Object? Function(String) pref,
    required Future<void> Function(String, Object?) savePref,
  }) : _pref = pref,
       _savePref = savePref;

  /// Null where the library isn't packaged (desktop, tests): then this
  /// does nothing.
  final P2pLib? lib;
  final Object? Function(String) _pref;
  final Future<void> Function(String, Object?) _savePref;

  P2pTunnel? _tunnel;
  Future<P2pTunnel?>? _starting;
  String? lastError;

  bool get available => lib != null;

  /// The Mac this phone may dial, once enrolled.
  String? get macId {
    final v = _pref('companion_p2p_mac');
    return v is String && v.isNotEmpty ? v : null;
  }

  String? get myId {
    final v = _pref('companion_p2p_id');
    return v is String && v.isNotEmpty ? v : null;
  }

  bool get enrolled => available && macId != null;

  /// The tunnel's loopback port while it runs.
  int? get port => _tunnel?.localPort;

  /// The tunnel's state (see maian_p2p `Tunnel::status`), or empty.
  Map<String, Object?> status() => _tunnel?.status() ?? const {};

  /// "direct · 4 ms", "relayed · 80 ms", "connecting", or null when the
  /// tunnel isn't running.
  String? get pathLabel {
    if (_tunnel == null) return null;
    return p2pPathLabel(status()) ?? 'connecting';
  }

  Future<String> _secret() async {
    final s = _pref('companion_p2p_secret');
    if (s is String && s.length == 64 && myId != null) return s;
    final k = lib!.keygen();
    await _savePref('companion_p2p_secret', k['secret']);
    await _savePref('companion_p2p_id', k['id']);
    return k['secret']! as String;
  }

  /// Called on every connection that isn't the tunnel itself: enroll with
  /// a Mac that offers the remote link and doesn't hold this phone's key.
  Future<void> enrollIfNeeded(
    CompanionClient c,
    Map<String, Object?> ping,
  ) async {
    final p = ping['p2p'];
    if (!available || p is! Map) return;
    await _secret();
    final me = myId;
    if (p['phone'] == me && p['id'] == macId && macId != null) return;
    try {
      final r = await c.p2pEnroll(me!);
      final mac = r['id'];
      if (mac is! String || mac.isEmpty) return;
      final changed = mac != macId;
      await _savePref('companion_p2p_mac', mac);
      lastError = null;
      debugPrint('Remote link: enrolled with Mac ${mac.substring(0, 10)}…');
      // A tunnel to a previous Mac is useless now.
      if (changed) await stop();
      notifyListeners();
    } catch (e) {
      lastError = '$e';
      debugPrint('Remote link: enroll failed: $e');
    }
  }

  /// Starts the tunnel if enrolled (no-op while it runs); its port, or null.
  Future<int?> ensureRunning() async {
    if (!enrolled) return null;
    if (_tunnel case final t?) return t.localPort;
    final t = await (_starting ??= _start());
    _starting = null;
    return t?.localPort;
  }

  Future<P2pTunnel?> _start() async {
    try {
      final t = await lib!.start({
        'secret': await _secret(),
        'dial': macId,
        'listen': '127.0.0.1:0',
      });
      _tunnel = t;
      lastError = null;
      notifyListeners();
      return t;
    } on P2pError catch (e) {
      lastError = e.message;
      debugPrint('Remote link: $e');
      return null;
    }
  }

  /// Ends the tunnel: the phone stops being reachable from afar.
  Future<void> stop() async {
    final t = _tunnel;
    _tunnel = null;
    if (t == null) return;
    await t.stop();
    notifyListeners();
  }

  /// Unpaired: forget the Mac (this phone keeps its own key).
  Future<void> forget() async {
    await stop();
    await _savePref('companion_p2p_mac', '');
    notifyListeners();
  }

  /// Whether [host]:[port] is this tunnel.
  bool carries(String host, int port) =>
      _tunnel != null && port == _tunnel!.localPort && host == '127.0.0.1';
}
