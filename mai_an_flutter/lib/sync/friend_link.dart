import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'p2p_link.dart';

/// The friend endpoint of maian_p2p (Friends F0) through dart:ffi: a second
/// iroh endpoint with its own key that speaks only `maian/friends/1`, the
/// line between households. Shared with the Mac (mai_an_mac/src/shared.dart),
/// so this file imports nothing but dart:*, package:ffi and p2p_link.dart.
///
/// Requests from friends arrive on a helper isolate that waits on the
/// library ([FriendEndpoint.serve]); each is answered by the handler,
/// normally `FriendService.handle`. Outgoing requests block until the
/// friend replies, so they run on a short-lived isolate. Bodies are the
/// UTF-8 JSON of a friend message; the Rust side caps them at 256 KiB.
class FriendLib {
  FriendLib._(this.path, DynamicLibrary lib)
    : _start = lib
          .lookupFunction<
            Pointer<Utf8> Function(Pointer<Utf8>),
            Pointer<Utf8> Function(Pointer<Utf8>)
          >('maian_friends_start'),
      _set = lib
          .lookupFunction<
            Pointer<Utf8> Function(Int64, Pointer<Utf8>),
            Pointer<Utf8> Function(int, Pointer<Utf8>)
          >('maian_friends_set'),
      _status = lib
          .lookupFunction<
            Pointer<Utf8> Function(Int64),
            Pointer<Utf8> Function(int)
          >('maian_friends_status'),
      _next = lib
          .lookupFunction<
            Pointer<Utf8> Function(Int64, Int32),
            Pointer<Utf8> Function(int, int)
          >('maian_friends_next'),
      _reply = lib
          .lookupFunction<
            Int32 Function(Int64, Int64, Pointer<Utf8>),
            int Function(int, int, Pointer<Utf8>)
          >('maian_friends_reply'),
      _request = lib
          .lookupFunction<
            Pointer<Utf8> Function(Int64, Pointer<Utf8>),
            Pointer<Utf8> Function(int, Pointer<Utf8>)
          >('maian_friends_request'),
      _netChange = lib.lookupFunction<Int32 Function(Int64), int Function(int)>(
        'maian_friends_network_change',
      ),
      _stop = lib.lookupFunction<Int32 Function(Int64), int Function(int)>(
        'maian_friends_stop',
      ),
      _free = lib
          .lookupFunction<
            Void Function(Pointer<Utf8>),
            void Function(Pointer<Utf8>)
          >('maian_p2p_free');

  final String path;
  final Pointer<Utf8> Function(Pointer<Utf8>) _start;
  final Pointer<Utf8> Function(int, Pointer<Utf8>) _set;
  final Pointer<Utf8> Function(int) _status;
  final Pointer<Utf8> Function(int, int) _next;
  final int Function(int, int, Pointer<Utf8>) _reply;
  final Pointer<Utf8> Function(int, Pointer<Utf8>) _request;
  final int Function(int) _netChange;
  final int Function(int) _stop;
  final void Function(Pointer<Utf8>) _free;

  /// The friend calls of the library [p2p] loaded, or null when it was
  /// built before Friends (5.3): the app then simply has no friends.
  static FriendLib? of(P2pLib p2p) => open(p2p.path);

  static FriendLib? open(String path) {
    try {
      return FriendLib._(path, DynamicLibrary.open(path));
    } catch (_) {
      return null;
    }
  }

  Map<String, Object?> _call(Pointer<Utf8> p) {
    try {
      final s = p.toDartString();
      final v = jsonDecode(s);
      return v is Map<String, Object?> ? v : {'error': 'bad reply'};
    } catch (_) {
      return {'error': 'bad reply'};
    } finally {
      _free(p);
    }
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

  /// Starts the endpoint: [secret] is this device's friend key (64 hex,
  /// never the identity seed), [allow] the friends' device keys, [open]
  /// whether the add window is open. [relayOnly] keeps every friend
  /// connection on the relay so no friend learns this device's address.
  Future<FriendEndpoint> start({
    required String secret,
    List<String> allow = const [],
    bool open = false,
    String? relay,
    bool relayOnly = true,
  }) async {
    final cfg = jsonEncode({
      'secret': secret,
      'allow': allow,
      'open': open,
      'relay': ?relay,
      'relay_only': relayOnly,
    });
    final p = path;
    final r = await Isolate.run(() {
      final lib = FriendLib.open(p)!;
      return lib._withString(cfg, lib._start);
    });
    if (r['error'] case final e?) throw P2pError('$e');
    final h = r['handle'], id = r['id'];
    if (h is! num || id is! String) throw P2pError('bad start reply');
    return FriendEndpoint._(this, h.toInt(), id);
  }
}

/// The library no longer knows a [FriendEndpoint]'s handle: it was stopped
/// underneath (by an older library's `maian_p2p_stop_all`, say), and nothing
/// was sent. The endpoint reports [FriendEndpoint.stopped] from then on, so
/// its owner can start a new one.
class FriendHandleLost extends P2pError {
  FriendHandleLost() : super('unknown handle');
}

/// A running friend endpoint. Also the [FriendTransport] the friend
/// service sends through (it satisfies the interface structurally; the
/// Companion and app wrap it in one line).
class FriendEndpoint {
  FriendEndpoint._(this._lib, this.handle, this.id);

  final FriendLib _lib;
  final int handle;

  /// This device's friend key: what goes on the household's roster.
  final String id;

  bool _stopped = false;

  /// True after [stop], and once the library has dropped the handle
  /// underneath (the serve loop saw `{"stopped": true}`, or a call came
  /// back `unknown handle`).
  bool get stopped => _stopped;
  Isolate? _loop;
  ReceivePort? _port;

  /// Who is let in: `{"allow": [keys], "open": bool}`. A key dropped from
  /// allow is cut off at once.
  void set(Map<String, Object?> gate) {
    if (_stopped) throw FriendHandleLost();
    final r = _lib._withString(jsonEncode(gate), (c) => _lib._set(handle, c));
    if (r['error'] case final e?) throw _failed(e);
  }

  /// The error for a call that came back [e]; an unknown handle marks
  /// this endpoint stopped.
  P2pError _failed(Object e) {
    if (e != 'unknown handle') return P2pError('$e');
    _lost();
    return FriendHandleLost();
  }

  /// The library dropped the handle: stop the serve loop, keep the rest.
  void _lost() {
    if (_stopped) return;
    _stopped = true;
    _loop?.kill(priority: Isolate.immediate);
    _port?.close();
  }

  Map<String, Object?> status() =>
      _stopped ? const {'stopped': true} : _lib._call(_lib._status(handle));

  /// Answers friends' requests with [handler] until [stop]. The handler
  /// gets the peer's device key and the request bytes and returns the
  /// reply bytes; it must not throw (FriendService.handle never does), and
  /// a throw is answered with a generic error.
  void serve(Future<List<int>> Function(String peer, List<int> body) handler) {
    if (_stopped || _loop != null) return;
    final port = _port = ReceivePort();
    port.listen((m) async {
      // The loop ended without [stop]: the library dropped the handle.
      if (m is! (int, String, String)) return _lost();
      final (id, peer, body) = m;
      List<int> out;
      try {
        out = await handler(peer, utf8.encode(body));
      } catch (_) {
        out = utf8.encode(
          '{"v":1,"type":"error","body":{"reason":"internal"}}',
        );
      }
      if (_stopped) return;
      final c = utf8.decode(out, allowMalformed: true).toNativeUtf8();
      try {
        _lib._reply(handle, id, c);
      } finally {
        malloc.free(c);
      }
    });
    unawaited(
      Isolate.spawn(_serveLoop, (_lib.path, handle, port.sendPort)).then(
        (i) => _stopped ? i.kill() : _loop = i,
        onError: (_) => port.close(),
      ),
    );
  }

  static void _serveLoop((String, int, SendPort) a) {
    final (path, handle, to) = a;
    final lib = FriendLib.open(path);
    if (lib == null) return to.send(null);
    while (true) {
      final r = lib._call(lib._next(handle, 20000));
      if (r['stopped'] == true) return to.send(null);
      final id = r['id'], peer = r['peer'], body = r['body'];
      if (id is num && peer is String && body is String) {
        to.send((id.toInt(), peer, body));
      }
    }
  }

  /// Sends [body] to the friend device [key] and returns its reply;
  /// throws [P2pError] when it can't be reached in [timeout].
  /// When [waitOnline] is given, maian_p2p waits up to that long for the
  /// home relay connection before dialing (fixes cold-start cellular races).
  Future<List<int>> request(
    String key,
    List<int> body, {
    String? relay,
    Duration timeout = const Duration(seconds: 15),
    Duration? waitOnline,
  }) async {
    if (_stopped) throw FriendHandleLost();
    final req = jsonEncode({
      'peer': key,
      'relay': ?relay,
      'body': utf8.decode(body, allowMalformed: true),
      'timeout_ms': timeout.inMilliseconds,
      if (waitOnline != null && waitOnline > Duration.zero)
        'wait_online_ms': waitOnline.inMilliseconds,
    });
    final p = _lib.path, h = handle;
    final r = await Isolate.run(() {
      final lib = FriendLib.open(p)!;
      return lib._withString(req, (c) => lib._request(h, c));
    });
    if (r['error'] case final e?) throw _failed(e);
    final b = r['body'];
    if (b is! String) throw P2pError('bad reply');
    return utf8.encode(b);
  }

  /// The OS says the network changed: iroh re-checks its paths now.
  Future<void> networkChanged() async {
    if (_stopped) return;
    final p = _lib.path, h = handle;
    final r = await Isolate.run(() => FriendLib.open(p)!._netChange(h));
    if (r == -1) _lost();
  }

  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    final p = _lib.path, h = handle;
    await Isolate.run(() => FriendLib.open(p)!._stop(h));
    _loop?.kill(priority: Isolate.immediate);
    _port?.close();
  }
}
