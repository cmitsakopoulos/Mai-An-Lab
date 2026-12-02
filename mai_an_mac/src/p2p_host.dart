import 'dart:async';
import 'dart:io';

import 'home.dart';
import 'shared.dart';

/// The Mac's end of the remote link (plan step A1/A3): the phone reaches the
/// Companion server from anywhere, over iroh, with no port forwarding and
/// no VPN.
///
/// * The Mac has an iroh identity (`p2p_secret`, `p2p_id` in settings).
/// * A phone already paired over Wi-Fi or USB **enrolls** its own key
///   (POST /api/v1/p2p/enroll, token required) and learns the Mac's. One
///   phone at a time (D5): enrolling replaces the previous one.
/// * The tunnel admits only that key and pipes its streams into a second,
///   loopback-only listener. Requests arriving there are **never** trusted
///   for being on loopback: they need the token like any LAN request.
///
/// QR pairing (A2) will replace enrollment as the way keys are exchanged.
class P2pHost {
  P2pHost({
    required this.settings,
    required this.dispatch,
    this.log,
    this.onChange,
    this.libraryCandidates,
  });

  final Settings settings;
  final void Function(HttpRequest) dispatch;
  final void Function(String)? log;
  final void Function()? onChange;

  /// Where to look for libmaian_p2p.dylib (tests); by default next to the
  /// binary (the .app) and in the repo's maian_p2p/target/release.
  final List<String>? libraryCandidates;

  P2pLib? _lib;
  HttpServer? _http;
  P2pTunnel? _tunnel;
  String? _error;
  Future<void>? _busy;

  bool get available => _lib != null;
  String? get id => settings.get('p2p_id') as String?;
  String? get phone => settings.get('p2p_phone') as String?;
  int? get port => _http?.port;

  /// Whether [req] came through the tunnel's listener.
  bool carried(HttpRequest req) {
    final p = _http?.port;
    return p != null && req.connectionInfo?.localPort == p;
  }

  static List<String> defaultCandidates() {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final script = Platform.script.toFilePath();
    const rel = 'maian_p2p/target/release/${P2pLib.macName}';
    return [
      '$exeDir/${P2pLib.macName}',
      // mai_an_mac/build/maian (a dev build).
      '$exeDir/../../$rel',
      // dart run mai_an_mac/bin/maian.dart.
      '${File(script).parent.parent.parent.path}/$rel',
    ];
  }

  Future<void> start() => _serial(() async {
    _lib ??= P2pLib.open(libraryCandidates ?? defaultCandidates());
    final lib = _lib;
    if (lib == null) {
      _error = 'libmaian_p2p.dylib not found';
      return;
    }
    if (settings.get('p2p_secret') == null || id == null) {
      final k = lib.keygen();
      settings.set('p2p_secret', k['secret']);
      settings.set('p2p_id', k['id']);
    }
    if (_http == null) {
      final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      s.autoCompress = false;
      s.listen(dispatch);
      _http = s;
    }
    await _restartTunnel();
  });

  Future<void> stop() => _serial(() async {
    await _tunnel?.stop();
    _tunnel = null;
    await _http?.close(force: true);
    _http = null;
  });

  /// [phoneId] may now reach this Mac from anywhere; any phone enrolled
  /// before can't. Returns what the phone needs to dial: this Mac's id.
  Future<Map<String, Object?>> enroll(String phoneId) async {
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(phoneId)) {
      throw const FormatException('Bad phone id');
    }
    await _serial(() async {
      if (phone != phoneId) {
        settings.set('p2p_phone', phoneId);
        log?.call(
          'Remote access: phone key ${phoneId.substring(0, 10)}… enrolled',
        );
        await _restartTunnel();
      }
    });
    return {'id': id, 'relay': status()['home_relay']};
  }

  /// Unpair: no phone may reach the Mac remotely any more.
  Future<void> forget() => _serial(() async {
    if (phone == null) return;
    settings.set('p2p_phone', null);
    log?.call('Remote access: phone key removed');
    await _restartTunnel();
  });

  Future<void> _restartTunnel() async {
    await _tunnel?.stop();
    _tunnel = null;
    final lib = _lib, p = phone, port = _http?.port;
    // No enrolled phone: nothing runs, nothing can connect.
    if (lib == null || p == null || port == null) {
      onChange?.call();
      return;
    }
    try {
      _tunnel = await lib.start({
        'secret': settings.get('p2p_secret'),
        'serve': '127.0.0.1:$port',
        'allow': [p],
      });
      _error = null;
    } on P2pError catch (e) {
      _error = e.message;
      log?.call('Remote access failed to start: ${e.message}');
    }
    onChange?.call();
  }

  /// Runs [f] after any start/stop/enroll already running.
  Future<void> _serial(Future<void> Function() f) {
    final prev = _busy ?? Future<void>.value();
    final next = prev.then((_) => f());
    _busy = next.catchError((_) {});
    return next;
  }

  Map<String, Object?> status() => _tunnel?.status() ?? const {};

  Map<String, Object?> toJson() {
    final s = status();
    return {
      'available': available,
      'id': id,
      'phone': phone,
      'running': _tunnel != null,
      'connected': s['connected'] == true,
      'path': p2pPathLabel(s),
      'error': _error ?? s['last_error'],
      'bytes_up': s['bytes_up'],
      'bytes_down': s['bytes_down'],
    };
  }
}
