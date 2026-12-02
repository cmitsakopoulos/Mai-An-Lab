import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

/// maian_p2p (the Rust library in /maian_p2p) through dart:ffi: the phone ↔
/// Mac link over iroh. Shared with the Mac (mai_an_mac/src/shared.dart), so
/// this file imports nothing but dart:* and package:ffi.
///
/// The phone **dials**: [P2pLib.start] with `{"secret", "dial": macId}`
/// returns a tunnel whose [P2pTunnel.local] port carries plain TCP to the
/// Mac's Companion server. The Mac **serves**: `{"secret", "serve":
/// "127.0.0.1:port", "allow": [phoneId]}` pipes the paired phone's streams
/// into that port. iroh does discovery, hole punching, relays and the TLS.
///
/// Starting and stopping block for a moment (binding sockets, closing the
/// connection), so they run on a helper isolate; [P2pTunnel.status] is
/// quick and synchronous.
class P2pLib {
  P2pLib._(this.path, DynamicLibrary lib)
    : _keygen = lib
          .lookupFunction<Pointer<Utf8> Function(), Pointer<Utf8> Function()>(
            'maian_p2p_keygen',
          ),
      _start = lib
          .lookupFunction<
            Pointer<Utf8> Function(Pointer<Utf8>),
            Pointer<Utf8> Function(Pointer<Utf8>)
          >('maian_p2p_start'),
      _status = lib
          .lookupFunction<
            Pointer<Utf8> Function(Int64),
            Pointer<Utf8> Function(int)
          >('maian_p2p_status'),
      _stop = lib.lookupFunction<Int32 Function(Int64), int Function(int)>(
        'maian_p2p_stop',
      ),
      _free = lib
          .lookupFunction<Void Function(Pointer<Utf8>), void Function(Pointer<Utf8>)>(
            'maian_p2p_free',
          );

  /// What [open] was given that loaded (a file path, or the bare name
  /// Android resolves from the APK).
  final String path;
  final Pointer<Utf8> Function() _keygen;
  final Pointer<Utf8> Function(Pointer<Utf8>) _start;
  final Pointer<Utf8> Function(int) _status;
  final int Function(int) _stop;
  final void Function(Pointer<Utf8>) _free;

  static const androidName = 'libmaian_p2p.so';
  static const macName = 'libmaian_p2p.dylib';

  /// The first of [candidates] that loads, or null. On Android the bare
  /// [androidName] finds the copy packaged in the APK.
  static P2pLib? open(Iterable<String> candidates) {
    for (final p in candidates) {
      if (p.contains('/') && !File(p).existsSync()) continue;
      try {
        return P2pLib._(p, DynamicLibrary.open(p));
      } catch (_) {}
    }
    return null;
  }

  /// The library as packaged for this platform, or null when it isn't.
  static P2pLib? platform({Iterable<String> extra = const []}) {
    if (Platform.isAndroid) return open([androidName]);
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    return open(['$exeDir/$macName', ...extra]);
  }

  Map<String, Object?> _call(Pointer<Utf8> p) {
    try {
      final s = p.toDartString();
      final v = jsonDecode(s);
      return v is Map<String, Object?> ? v : {'error': 'bad reply: $s'};
    } finally {
      _free(p);
    }
  }

  /// A fresh identity: `{"secret": 64 hex, "id": public key}`.
  Map<String, Object?> keygen() => _call(_keygen());

  /// Starts a tunnel (see the class docs for [config]). Throws
  /// [P2pError] when the library refuses it.
  Future<P2pTunnel> start(Map<String, Object?> config) async {
    final path = this.path, json = jsonEncode(config);
    final r = await Isolate.run(() => P2pLib.open([path])!._startSync(json));
    if (r['error'] case final e?) throw P2pError('$e');
    return P2pTunnel._(
      this,
      (r['handle'] as num).toInt(),
      r['id'] as String,
      r['local'] as String?,
    );
  }

  Map<String, Object?> _startSync(String json) {
    final c = json.toNativeUtf8();
    try {
      return _call(_start(c));
    } finally {
      malloc.free(c);
    }
  }
}

class P2pTunnel {
  P2pTunnel._(this._lib, this.handle, this.id, this.local);

  final P2pLib _lib;
  final int handle;

  /// This side's public key: what the other side dials or allows.
  final String id;

  /// Dial side: `127.0.0.1:port`, where TCP to the Mac starts.
  final String? local;

  int? get localPort =>
      local == null ? null : int.tryParse(local!.split(':').last);

  bool _stopped = false;
  bool get stopped => _stopped;

  /// See maian_p2p's `Tunnel::status`: connected, peer, path (selected:
  /// kind direct/relay, rtt_ms), byte and stream counters, last_error.
  Map<String, Object?> status() =>
      _stopped ? const {'stopped': true} : _lib._call(_lib._status(handle));

  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    final path = _lib.path, h = handle;
    await Isolate.run(() => P2pLib.open([path])!._stop(h));
  }
}

class P2pError implements Exception {
  P2pError(this.message);
  final String message;
  @override
  String toString() => 'P2pError: $message';
}

/// "direct · 4 ms" / "relayed · 80 ms" from a [P2pTunnel.status], or null
/// while not connected.
String? p2pPathLabel(Map<String, Object?> status) {
  if (status['connected'] != true) return null;
  final path = status['path'];
  final sel = path is Map ? path['selected'] : null;
  if (sel is! Map) return 'connecting';
  final kind = sel['kind'] == 'relay' ? 'relayed' : 'direct';
  final rtt = sel['rtt_ms'];
  return rtt is num ? '$kind · ${rtt.round()} ms' : kind;
}
