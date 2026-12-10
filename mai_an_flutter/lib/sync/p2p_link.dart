import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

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
/// Both may add `"relay": url`, a self-hosted iroh-relay used instead of
/// n0's (A6); both sides must name the same one.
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
      _stopAll = lib.lookupFunction<Int32 Function(), int Function()>(
        'maian_p2p_stop_all',
      ),
      _set = lib
          .lookupFunction<
            Pointer<Utf8> Function(Int64, Pointer<Utf8>),
            Pointer<Utf8> Function(int, Pointer<Utf8>)
          >('maian_p2p_set'),
      _qrSvg = lib
          .lookupFunction<
            Pointer<Utf8> Function(Pointer<Utf8>),
            Pointer<Utf8> Function(Pointer<Utf8>)
          >('maian_p2p_qr_svg'),
      _qrScan = lib
          .lookupFunction<
            Pointer<Utf8> Function(Pointer<Uint8>, Int32, Int32, Int32),
            Pointer<Utf8> Function(Pointer<Uint8>, int, int, int)
          >('maian_p2p_qr_scan'),
      _free = lib
          .lookupFunction<
            Void Function(Pointer<Utf8>),
            void Function(Pointer<Utf8>)
          >('maian_p2p_free'),
      _events = _optional(
        () => lib
            .lookupFunction<
              Pointer<Utf8> Function(Int64, Int64, Int32),
              Pointer<Utf8> Function(int, int, int)
            >('maian_p2p_events'),
      ),
      _netChange = _optional(
        () => lib.lookupFunction<Int32 Function(Int64), int Function(int)>(
          'maian_p2p_network_change',
        ),
      );

  /// A call a library built before 5.1 doesn't have: null, and the link
  /// works as it did (no path events), rather than not loading at all.
  static T? _optional<T>(T Function() look) {
    try {
      return look();
    } catch (_) {
      return null;
    }
  }

  /// What [open] was given that loaded (a file path, or the bare name
  /// Android resolves from the APK).
  final String path;
  final Pointer<Utf8> Function() _keygen;
  final Pointer<Utf8> Function(Pointer<Utf8>) _start;
  final Pointer<Utf8> Function(int) _status;
  final int Function(int) _stop;
  final int Function() _stopAll;
  final Pointer<Utf8> Function(int, Pointer<Utf8>) _set;
  final Pointer<Utf8> Function(Pointer<Utf8>) _qrSvg;
  final Pointer<Utf8> Function(Pointer<Uint8>, int, int, int) _qrScan;
  final void Function(Pointer<Utf8>) _free;
  final Pointer<Utf8> Function(int, int, int)? _events;
  final int Function(int)? _netChange;

  /// Whether this build reports path events (5.1 N1).
  bool get hasEvents => _events != null;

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
    if (Platform.isIOS) {
      return open(['$exeDir/Frameworks/MaianP2P.framework/MaianP2P']);
    }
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

  /// Stops every tunnel in this process; how many were running. Called
  /// once at startup: on Android a new Dart engine can start in a process
  /// whose previous engine left a tunnel running with the same key.
  Future<int> stopAll() {
    final path = this.path;
    return Isolate.run(() => P2pLib.open([path])!._stopAll());
  }

  /// [text] as an SVG QR code (the Mac's pairing code).
  String qrSvg(String text) {
    final r = _withString(text, _qrSvg);
    if (r['error'] case final e?) throw P2pError('$e');
    return r['svg']! as String;
  }

  /// The text of a QR code in a greyscale frame ([stride] bytes per row),
  /// or null. Takes tens of milliseconds: [qrScanAsync] keeps it off the
  /// UI thread.
  String? qrScan(Uint8List luma, int width, int height, int stride) {
    if (luma.length < stride * (height - 1) + width) return null;
    final p = malloc<Uint8>(luma.length);
    try {
      p.asTypedList(luma.length).setAll(0, luma);
      final r = _call(_qrScan(p, width, height, stride));
      return r['text'] as String?;
    } finally {
      malloc.free(p);
    }
  }

  Future<String?> qrScanAsync(
    Uint8List luma,
    int width,
    int height,
    int stride,
  ) {
    final path = this.path;
    return Isolate.run(
      () => P2pLib.open([path])!.qrScan(luma, width, height, stride),
    );
  }

  Map<String, Object?> _withString(
    String s,
    Pointer<Utf8> Function(Pointer<Utf8>) f,
  ) {
    final c = s.toNativeUtf8();
    try {
      return _call(f(c));
    } finally {
      malloc.free(c);
    }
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

  /// Serve side: who is let in now, `{"allow": [ids], "pairing":
  /// "127.0.0.1:port" | null}`. A key dropped from `allow` is cut off.
  void set(Map<String, Object?> gate) {
    if (_stopped) throw P2pError('stopped');
    final c = jsonEncode(gate).toNativeUtf8();
    try {
      final r = _lib._call(_lib._set(handle, c));
      if (r['error'] case final e?) throw P2pError('$e');
    } finally {
      malloc.free(c);
    }
  }

  /// The tunnel's path events as they happen (5.1 N1): `{seq, at (epoch
  /// ms), kind, ...}` with kind `conn.up`, `conn.down`, `path.open`,
  /// `path.closed`, `path.selected`, `path.lagged` or `net.change`; path
  /// events carry `path` (direct/relay), `addr`, `rtt_ms` and `peer`. A
  /// helper isolate waits on the library, so nothing polls; the stream
  /// ends when the tunnel stops. Empty with a library older than 5.1.
  Stream<Map<String, Object?>> events() {
    if (!_lib.hasEvents || _stopped) return const Stream.empty();
    final out = StreamController<Map<String, Object?>>();
    final port = ReceivePort();
    Isolate? iso;
    void end() {
      port.close();
      iso?.kill(priority: Isolate.immediate);
      if (!out.isClosed) unawaited(out.close());
    }

    port.listen((m) {
      if (m is Map<String, Object?>) {
        if (!out.isClosed) out.add(m);
      } else {
        end();
      }
    });
    out.onCancel = end;
    unawaited(
      Isolate.spawn(_eventLoop, (
        _lib.path,
        handle,
        port.sendPort,
      )).then((i) => out.isClosed ? i.kill() : iso = i, onError: (_) => end()),
    );
    return out.stream;
  }

  static void _eventLoop((String, int, SendPort) a) {
    final (path, handle, to) = a;
    final lib = P2pLib.open([path]);
    final f = lib?._events;
    if (lib == null || f == null) return to.send(null);
    var since = 0;
    while (true) {
      final r = lib._call(f(handle, since, 20000));
      final list = r['events'];
      if (list is List) {
        for (final e in list) {
          if (e is Map<String, Object?>) to.send(e);
        }
      }
      if (r['missed'] case final n?) {
        to.send({'kind': 'missed', 'n': n});
      }
      final next = r['next'];
      if (next is num) since = next.toInt();
      if (r['stopped'] == true) return to.send(null);
    }
  }

  /// The OS says the network changed: iroh re-checks its paths now. Does
  /// nothing with a library older than 5.1.
  Future<void> networkChanged() async {
    if (_stopped || _lib._netChange == null) return;
    final path = _lib.path, h = handle;
    await Isolate.run(() => P2pLib.open([path])!._netChange!(h));
  }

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
/// Whether the tunnel's path runs through a relay; null until it has one.
bool? p2pRelayed(Map<String, Object?> status) {
  if (status['connected'] != true) return null;
  final path = status['path'];
  final sel = path is Map ? path['selected'] : null;
  return sel is Map ? sel['kind'] == 'relay' : null;
}

String? p2pPathLabel(Map<String, Object?> status) {
  if (status['connected'] != true) return null;
  final path = status['path'];
  final sel = path is Map ? path['selected'] : null;
  if (sel is! Map) return 'connecting';
  final kind = sel['kind'] == 'relay' ? 'relayed' : 'direct';
  final rtt = sel['rtt_ms'];
  return rtt is num ? '$kind · ${rtt.round()} ms' : kind;
}

/// A self-hosted iroh-relay's URL as both sides keep it (plan A6), or null
/// when [text] isn't one: http(s), a host, no query. Trailing slashes go.
String? p2pRelayUrl(String text) {
  final u = Uri.tryParse(text.trim());
  if (u == null ||
      !(u.scheme == 'https' || u.scheme == 'http') ||
      u.host.isEmpty ||
      u.hasQuery ||
      u.hasFragment ||
      u.userInfo.isNotEmpty) {
    return null;
  }
  return u.toString().replaceFirst(RegExp(r'/+$'), '');
}

/// A Mac's pairing QR code (plan step A2):
/// `maian://pair?v=1&id=<mac key>&s=<one-time secret>&n=<Mac name>`, plus
/// `&r=<relay URL>` when the Mac uses its own relay (A6).
class P2pPairCode {
  const P2pPairCode({
    required this.id,
    required this.secret,
    this.name,
    this.relay,
  });
  final String id;
  final String secret;
  final String? name;

  /// The Mac's self-hosted relay; null for n0's public relays.
  final String? relay;

  /// The code in [text], or null when it isn't one (any other QR code).
  static P2pPairCode? parse(String text) {
    final u = Uri.tryParse(text.trim());
    if (u == null || u.scheme != 'maian' || u.host != 'pair') return null;
    final q = u.queryParameters;
    final id = q['id'] ?? '', s = q['s'] ?? '';
    if (q['v'] != '1' ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(id) ||
        !RegExp(r'^[0-9a-f]{32}$').hasMatch(s)) {
      return null;
    }
    final r = q['r'];
    final relay = r == null || r.isEmpty ? null : p2pRelayUrl(r);
    // A relay that can't be used: the phone couldn't reach this Mac.
    if (r != null && r.isNotEmpty && relay == null) return null;
    final n = q['n'];
    return P2pPairCode(
      id: id,
      secret: s,
      name: n == null || n.isEmpty ? null : n,
      relay: relay,
    );
  }
}

/// Proves the pairing secret to the Mac through a dial tunnel to it (its
/// local port): the Mac's pairing socket answers with one JSON line,
/// `{"status": "paired", "token", "server_name", "id"}` or `{"error"}`.
/// Throws [P2pError] for an error reply or a dropped line.
Future<Map<String, Object?>> p2pPair(
  int port, {
  required String secret,
  required String deviceName,
  Duration timeout = const Duration(seconds: 30),
}) async {
  final sock = await Socket.connect(
    InternetAddress.loopbackIPv4,
    port,
  ).timeout(timeout);
  try {
    sock.write(
      '${jsonEncode({'secret': secret, 'device_name': deviceName})}\n',
    );
    await sock.flush();
    final bytes = <int>[];
    await for (final chunk in sock.timeout(timeout)) {
      bytes.addAll(chunk);
      if (bytes.contains(10) || bytes.length > 65536) break;
    }
    final line = utf8.decode(bytes, allowMalformed: true).split('\n').first;
    if (line.trim().isEmpty) {
      throw P2pError(
        "The computer didn't answer. Is its pairing code still open?",
      );
    }
    final r = jsonDecode(line);
    if (r is! Map<String, Object?>) {
      throw P2pError('Bad reply from the computer');
    }
    if (r['error'] case final e?) throw P2pError('$e');
    if (r['status'] != 'paired' || r['token'] is! String) {
      throw P2pError('Bad reply from the computer');
    }
    return r;
  } on TimeoutException {
    throw P2pError("The computer didn't answer in time.");
  } on SocketException catch (e) {
    throw P2pError("Couldn't reach the computer: ${e.message}");
  } finally {
    sock.destroy();
  }
}
