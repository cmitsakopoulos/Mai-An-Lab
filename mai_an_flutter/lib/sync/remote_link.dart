import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'companion_client.dart';
import 'p2p_link.dart';

/// The phone's end of the remote link (REMOTE_PARITY_PLAN.md, phase A):
/// reach the paired Mac from anywhere, with no VPN and no port forwarding.
///
/// * **QR pairing** ([pair]): the phone scans the Mac's code, dials the Mac
///   by the key in it, proves the one-time secret, and gets the token. No
///   Wi-Fi in common, no PIN.
/// * While paired over Wi-Fi or USB, the phone **enrolls**: it hands the Mac
///   its iroh key and keeps the Mac's (`companion_p2p_mac`). The Mac's ping
///   says which phone key it holds, so a Mac that forgot this phone (unpair,
///   reinstall) is enrolled again the next time they meet at home.
/// * Once enrolled, [ensureRunning] **dials** the Mac by its key and gives a
///   loopback port. The sync manager tries it after USB and the saved LAN
///   address; everything (REST, the live WebSocket, transfers) then runs
///   over it unchanged, end-to-end encrypted, direct where the networks
///   allow and relayed where they don't.
/// * **Relay** (A6): n0's public relays, or the Mac's self-hosted one
///   (`companion_p2p_relay`). The phone learns it from the pairing code,
///   from every ping, and from the live link just before the Mac moves.
/// * The tunnel runs only while the app is open or playing, like the rest
///   of the link. The phone stays the one who decides when it's reachable.
///
/// Seals the link's secret key so prefs never hold it in the clear.
abstract interface class SecretVault {
  Future<String> seal(String plain);

  /// Null when [sealed] wasn't sealed on this device (data copied from
  /// elsewhere, Keystore reset).
  Future<String?> open(String sealed);
}

/// Android Keystore (KeyVault.kt): an AES-GCM key that never leaves it.
class AndroidSecretVault implements SecretVault {
  static const _ch = MethodChannel('mai_an/app');
  @override
  Future<String> seal(String plain) async =>
      (await _ch.invokeMethod<String>('sealSecret', plain))!;
  @override
  Future<String?> open(String sealed) =>
      _ch.invokeMethod<String>('openSecret', sealed);
}

class RemoteLink extends ChangeNotifier {
  RemoteLink({
    required this.lib,
    required Object? Function(String) pref,
    required Future<void> Function(String, Object?) savePref,
    this.vault,
  }) : _pref = pref,
       _savePref = savePref;

  /// Where the key is sealed; null keeps it as plain prefs (tests, desktop).
  final SecretVault? vault;
  String? _cached;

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

  /// The Mac's self-hosted relay, or null for n0's public relays.
  String? get relay {
    final v = _pref('companion_p2p_relay');
    return v is String && v.isNotEmpty ? v : null;
  }

  /// The Mac uses [url] (null: n0's relays). A running tunnel is stopped
  /// when [restart] (the next [ensureRunning] dials the new relay); without
  /// it, a tunnel that works is left alone and the change applies at its
  /// next start. A URL that isn't one is ignored.
  Future<void> useRelay(Object? url, {required bool restart}) async {
    String? next;
    if (url is String && url.isNotEmpty) {
      next = p2pRelayUrl(url);
      if (next == null) return;
    }
    if (next == relay) return;
    await _savePref('companion_p2p_relay', next ?? '');
    debugPrint(
      next == null
          ? "Remote link: the Mac is on n0's relays"
          : 'Remote link: the Mac uses the relay at $next',
    );
    if (restart) await stop();
    notifyListeners();
  }

  /// The relay named in a Mac's ping (`p2p.relay`); a Mac with no remote
  /// link says nothing, and one from before A6 means n0's.
  Future<void> relayFromPing(
    Map<String, Object?> ping, {
    required bool restart,
  }) async {
    final p = ping['p2p'];
    if (!available || p is! Map) return;
    await useRelay(p['relay'], restart: restart);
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

  /// This phone's iroh secret key: sealed by [vault] when there is one (a
  /// plain one from before is sealed and wiped on first use). A sealed key
  /// that no longer opens makes a new identity: the Mac learns it again at
  /// the next enroll or QR pairing.
  Future<String> _secret() async {
    if (_cached case final c? when myId != null) return c;
    final v = vault;
    String? s;
    var fromSealed = false;
    final sealed = _pref('companion_p2p_secret_sealed');
    if (v != null && sealed is String && sealed.isNotEmpty) {
      s = await v.open(sealed);
      fromSealed = s != null;
      if (s == null) debugPrint("Remote link: the sealed key didn't open");
    }
    final plain = _pref('companion_p2p_secret');
    if (s == null && plain is String && plain.length == 64) s = plain;
    if (s == null || s.length != 64 || myId == null) {
      final k = lib!.keygen();
      s = k['secret']! as String;
      fromSealed = false;
      await _savePref('companion_p2p_id', k['id']);
    }
    if (!fromSealed) {
      if (v != null) {
        try {
          await _savePref('companion_p2p_secret_sealed', await v.seal(s));
          await _savePref('companion_p2p_secret', '');
        } catch (e) {
          debugPrint('Remote link: Keystore unavailable ($e); key kept plain');
          await _savePref('companion_p2p_secret', s);
        }
      } else {
        await _savePref('companion_p2p_secret', s);
      }
    }
    return _cached = s;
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

  /// Pair with the Mac whose code was scanned: on success it is the Mac
  /// this phone dials, and the reply carries `token` and `server_name`.
  /// Throws [P2pError] with a message for the user.
  Future<Map<String, Object?>> pair(
    P2pPairCode code, {
    required String deviceName,
  }) async {
    if (!available) {
      throw P2pError("This phone can't use the remote link.");
    }
    final prev = macId, prevRelay = relay;
    await stop();
    await _savePref('companion_p2p_mac', code.id);
    await _savePref('companion_p2p_relay', code.relay ?? '');
    try {
      final port = await ensureRunning();
      if (port == null) {
        throw P2pError(lastError ?? "Couldn't start the remote link.");
      }
      final r = await p2pPair(
        port,
        secret: code.secret,
        deviceName: deviceName,
      );
      lastError = null;
      debugPrint('Remote link: paired with ${code.id.substring(0, 10)}…');
      notifyListeners();
      return r;
    } catch (e) {
      await stop();
      await _savePref('companion_p2p_mac', prev ?? '');
      await _savePref('companion_p2p_relay', prevRelay ?? '');
      rethrow;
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

  /// Once per Dart engine: tunnels a previous engine in this process left
  /// running (Android destroys and restarts engines, the process and the
  /// library stay) hold this key, and would fight this one at the relay.
  static bool _swept = false;

  Future<P2pTunnel?> _start() async {
    try {
      if (!_swept) {
        _swept = true;
        final n = await lib!.stopAll();
        if (n > 0) debugPrint('Remote link: stopped $n left-over tunnel(s)');
      }
      final t = await lib!.start({
        'secret': await _secret(),
        'dial': macId,
        'listen': '127.0.0.1:0',
        'relay': ?relay,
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
