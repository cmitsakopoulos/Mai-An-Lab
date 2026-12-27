import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'rpc.dart';

/// Companion v3+: the live link. One WebSocket per paired phone, opened by
/// the phone (the Mac never connects to it). It carries pokes, now-playing
/// and queue updates, and (link protocol 2) versioned RPC calls, streamed
/// events and cancellations.
///
/// Frames are JSON text, `{"t": <type>, ...}`.
///   Mac → phone: hello {v}, poke {what}, cmd {id, op, ...}, pong,
///                watch {on} (a Companion page is open, or none is),
///                p2p {relay} (the remote link moves to this relay now),
///                call {id, m, p}, cancel {id}
///   phone → Mac: hello {v, device, can?}, can {methods}, now {...},
///                queue {...}, ack {id, ok}, result {id, ok, data | err},
///                event {sub, data}, ping
/// A phone that lets go on purpose closes with 1000 and says why
/// (`background`, `idle`, `sync-off`, `unpaired`, `reachable-off:<why>`):
/// see phone_away.dart. This computer does the same ([sleeping], [quit],
/// [switchedOff]).
class LiveLink {
  LiveLink({
    this.onChange,
    this.onFrame,
    this.onNet,
    this.log,
    this.pingInterval = const Duration(seconds: 20),
    this.handoff = const Duration(seconds: 5),
  });

  static const version = 2;

  /// Close reasons a phone knows (`SyncGoodbye` in its sync_paths.dart).
  static const sleeping = 'sleep',
      quit = 'quit',
      switchedOff = 'phone-connection-off';

  /// Something the page shows changed (a socket came or went).
  final void Function()? onChange;

  /// A frame from a phone, other than hello and ping (steps 3 and 4).
  final void Function(LivePeer peer, Map<String, Object?> frame)? onFrame;

  /// A phone said whether its network is metered (hello or `net`, 5.3).
  final void Function(LivePeer peer)? onNet;
  final void Function(String)? log;

  /// WebSocket pings: a phone that stops answering is dropped after one
  /// missed interval (dart:io closes the socket).
  final Duration pingInterval;

  /// How long a replaced socket stays open for the answers to what was
  /// asked over it. A phone moving to another path (the cable, Wi-Fi, the
  /// relay) opens the new socket first and closes the old one itself once
  /// the new one is up; this bounds a socket the phone has lost track of.
  Duration handoff;

  final _peers = <String, LivePeer>{};

  /// Whether a Companion page is open. Without one the phone rests its
  /// now-playing ticks (plan A4, quiet while reachable); it sends changes
  /// still, and the position at once when a page opens. Older phones
  /// ignore the frame.
  bool get watched => _watched;
  bool _watched = false;
  set watched(bool v) {
    if (v == _watched) return;
    _watched = v;
    for (final p in _peers.values) {
      p.send({'t': 'watch', 'on': v});
    }
  }

  Iterable<LivePeer> get peers => _peers.values;
  bool get up => _peers.isNotEmpty;

  /// Whether a phone is up and its hello has come: until then nothing is
  /// known of what it can do ([LivePeer.can]), which over mobile data is a
  /// good part of a second after its socket opened.
  bool get ready => _peers.values.any((p) => p.greeted);

  /// Upgrade [req] (already authorized) to the link for [device]. A second
  /// socket from the same phone replaces the first: new calls go over it,
  /// and the first stays for [handoff] so calls already asked over it are
  /// still answered. [via] says where it came from as the page shows it
  /// (`remote` for the tunnel); the socket's address by default.
  Future<void> accept(
    HttpRequest req,
    String device, {
    String? via,
    String? deviceId,
  }) async {
    final ip = via ?? req.connectionInfo?.remoteAddress.address ?? '';
    final ws = await WebSocketTransformer.upgrade(req);
    ws.pingInterval = pingInterval;
    final peer = LivePeer._(device, deviceId, ip, ws);
    final old = _peers[device];
    _peers[device] = peer;
    if (old != null) {
      // The same phone: what it offers carries over until its hello says.
      peer
        ..greeted = old.greeted
        ..version = old.version
        ..can = old.can
        ..sleeps = old.sleeps
        ..metered = old.metered
        ..reach = old.reach;
      old._retire = Timer(handoff, () {
        _failPendingFor(device, only: old);
        unawaited(old._ws.close(4000, 'Replaced by a newer connection'));
      });
    } else {
      log?.call('Live link up with $device');
    }
    onUp?.call(peer, replaced: old != null);
    peer.send({'t': 'hello', 'v': version});
    peer.send({'t': 'watch', 'on': _watched});
    onChange?.call();
    ws.listen(
      (data) => _frame(peer, data),
      onDone: () => _gone(peer),
      onError: (_) => _gone(peer),
      cancelOnError: true,
    );
  }

  void _frame(LivePeer peer, Object? data) {
    peer.lastFrame = DateTime.now();
    if (data is! String || data.length > 4 << 20) return;
    Map<String, Object?> f;
    try {
      final v = jsonDecode(data);
      if (v is! Map<String, Object?>) return;
      f = v;
    } catch (_) {
      return;
    }
    switch (f['t']) {
      case 'hello':
        final first = !peer.greeted;
        peer.greeted = true;
        peer.version = (f['v'] as num?)?.toInt() ?? 0;
        peer.sleeps = f['sleeps'] == true;
        peer.metered = f['metered'] == true;
        if (f['reach'] case final Map r) peer.reach = Map.of(r).cast();
        onNet?.call(peer);
        final caps = _parseCan(f['can']);
        if (caps != null) peer.can = caps;
        if (caps != null || first) onChange?.call();
      case 'can':
        final caps = _parseCan(f['methods']);
        if (caps != null) {
          peer.can = caps;
          onChange?.call();
        }
      case 'net':
        peer.metered = f['metered'] == true;
        if (f['reach'] case final Map r) peer.reach = Map.of(r).cast();
        onNet?.call(peer);
      case 'ping':
        peer.send({'t': 'pong'});
      case 'ack':
        final c = _acks.remove('${f['id']}');
        c?.completer.complete(f);
      case 'result':
        final id = '${f['id']}';
        final pending = _calls.remove(id);
        if (pending != null && !pending.completer.isCompleted) {
          pending.completer.complete(_parseResult(f));
        }
      case 'event':
        final sub = f['sub'];
        if (sub is String && sub.isNotEmpty && !_events.isClosed) {
          _events.add({'device': peer.device, 'sub': sub, 'data': f['data']});
        }
      default:
        onFrame?.call(peer, f);
    }
  }

  static Map<String, int>? _parseCan(Object? raw) {
    if (raw is! Map) return null;
    final out = <String, int>{};
    for (final e in raw.entries) {
      final k = e.key;
      final v = e.value;
      if (k is String && k.isNotEmpty && v is num && v >= 1) {
        out[k] = v.toInt();
      }
    }
    return out;
  }

  static RpcResult _parseResult(Map<String, Object?> f) {
    if (f['ok'] == true) return RpcResult.ok(f['data']);
    final err = f['err'];
    if (err is Map) {
      return RpcResult.err(
        err['code'] is String ? err['code'] as String : 'internal',
        err['message'] is String ? err['message'] as String : 'RPC failed',
        details: err['details'],
      );
    }
    return RpcResult.err(
      'internal',
      f['error'] is String ? f['error'] as String : 'RPC failed',
    );
  }

  void _gone(LivePeer peer) {
    peer._retire?.cancel();
    if (!identical(_peers[peer.device], peer)) {
      // Replaced: what still waited on it has no other way back.
      _failPendingFor(peer.device, only: peer);
      return;
    }
    _peers.remove(peer.device);
    _failPendingFor(peer.device);
    final why = peer.closeCode == 1000 ? peer.closeReason ?? '' : 'lost';
    log?.call(
      'Live link down with ${peer.device}${why.isEmpty ? '' : ' ($why)'}',
    );
    onDown?.call(peer);
    onChange?.call();
  }

  /// Settles what waits on [device]'s answers (only those sent over [only],
  /// when given) as offline.
  void _failPendingFor(String device, {LivePeer? only}) {
    bool dead(_Pending<Object?> p) =>
        p.device == device && (only == null || identical(p.peer, only));
    final deadAcks = [
      for (final e in _acks.entries)
        if (dead(e.value)) e.key,
    ];
    for (final id in deadAcks) {
      final p = _acks.remove(id);
      if (p != null && !p.completer.isCompleted) {
        p.completer.complete({'ok': false, 'error': 'The phone disconnected'});
      }
    }
    final deadCalls = [
      for (final e in _calls.entries)
        if (dead(e.value)) e.key,
    ];
    for (final id in deadCalls) {
      final p = _calls.remove(id);
      if (p != null && !p.completer.isCompleted) {
        p.completer.complete(
          const RpcResult.err('offline', 'The phone disconnected'),
        );
      }
    }
  }

  /// A phone's socket closed (not replaced): what it shared is stale.
  /// [LivePeer.closeCode] and [LivePeer.closeReason] say why: the phone
  /// closes with 1000 and its reason (A7); no code means it was lost.
  void Function(LivePeer peer)? onDown;

  /// A phone's socket opened; [replaced]: it took over an older one from
  /// the same phone (a path change, or the app reconnecting).
  void Function(LivePeer peer, {required bool replaced})? onUp;

  final _acks = <String, _Pending<Map<String, Object?>>>{};
  final _calls = <String, _Pending<RpcResult>>{};
  final _events = StreamController<Map<String, Object?>>.broadcast();
  int _cmdSeq = 0;
  int _rpcSeq = 0;

  /// Streamed RPC `event {sub, data}` frames from connected phones.
  Stream<Map<String, Object?>> get events => _events.stream;

  /// Whether [device] is live and advertises RPC [method] (version >= 1).
  bool supports(String device, String method) =>
      (_peers[device]?.can[method] ?? 0) >= 1;

  /// The advertised RPC methods for [device] (or empty if not live / v1).
  Map<String, int> capabilitiesOf(String device) =>
      Map.unmodifiable(_peers[device]?.can ?? const {});

  /// Send [device] an RPC `call {id, m, p}` and await its `result`.
  /// On timeout, or once [cancel] completes, sends `cancel {id}` so the
  /// phone stops work.
  Future<RpcResult> call(
    String device,
    String method, [
    Map<String, Object?> params = const {},
    Duration timeout = const Duration(seconds: 15),
    String? id,
    Future<void>? cancel,
  ]) async {
    final p = _peers[device];
    if (p == null) {
      return const RpcResult.err('offline', 'The phone is not live');
    }
    final callId = (id != null && id.isNotEmpty) ? id : 'r${++_rpcSeq}';
    if (_calls.containsKey(callId)) {
      return const RpcResult.err('bad_args', 'Duplicate call id');
    }
    final pending = _calls[callId] = _Pending<RpcResult>(device, p);
    p.send({'t': 'call', 'id': callId, 'm': method, 'p': params});
    unawaited(
      cancel?.then((_) {
        if (pending.completer.isCompleted) return;
        p.send({'t': 'cancel', 'id': callId});
        pending.completer.complete(
          const RpcResult.err('cancelled', 'Nobody waits for it now'),
        );
      }),
    );
    try {
      return await pending.completer.future.timeout(timeout);
    } on TimeoutException {
      p.send({'t': 'cancel', 'id': callId});
      return const RpcResult.err('timeout', 'The phone did not answer');
    } finally {
      _calls.remove(callId);
    }
  }

  /// Ask [device] to cancel an in-flight RPC call or subscription [id].
  bool cancel(String device, String id) {
    final p = _peers[device];
    if (p == null || id.isEmpty) return false;
    p.send({'t': 'cancel', 'id': id});
    return true;
  }

  /// Send [device] a legacy command (`{op, ...}`) and wait for its ack:
  /// `{ok, error?}`. No socket, or no answer in [timeout], is an error,
  /// never a command queued for later.
  Future<Map<String, Object?>> command(
    String device,
    Map<String, Object?> cmd, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final p = _peers[device];
    if (p == null) return {'ok': false, 'error': 'The phone is not live'};
    final id = 'c${++_cmdSeq}';
    final pending = _acks[id] = _Pending<Map<String, Object?>>(device, p);
    p.send({...cmd, 't': 'cmd', 'id': id});
    try {
      final a = await pending.completer.future.timeout(timeout);
      return {'ok': a['ok'] == true, 'error': ?a['error']};
    } on TimeoutException {
      return {'ok': false, 'error': 'The phone did not answer'};
    } finally {
      _acks.remove(id);
    }
  }

  /// Tell every phone that [what] ("transfers", "library", "update") is
  /// waiting. Nothing happens without a socket: the heartbeat picks it up.
  /// [except] is the phone that caused it and already knows.
  void poke(String what, {String? except}) {
    for (final p in _peers.values) {
      if (p.device == except) continue;
      p.send({'t': 'poke', 'what': what});
    }
  }

  /// Drop every socket (pairing reset, phone connection off, quit).
  Future<void> closeAll([String reason = 'Closed']) async {
    final all = _peers.values.toList();
    _peers.clear();
    for (final p in all) {
      _failPendingFor(p.device);
    }
    await Future.wait([for (final p in all) p._ws.close(1000, reason)]);
    if (all.isNotEmpty) onChange?.call();
  }

  /// Drop [device]'s socket (it was removed from the household).
  Future<void> closeDevice(String device, [String reason = 'Removed']) async {
    final p = _peers.remove(device);
    if (p == null) return;
    _failPendingFor(device);
    await p._ws.close(1000, reason);
    onChange?.call();
  }

  Map<String, Object?> toJson() {
    final first = _peers.values.fold<LivePeer?>(
      null,
      (a, p) => a == null || p.since.isBefore(a.since) ? p : a,
    );
    final mergedCan = <String, int>{};
    for (final p in _peers.values) {
      for (final e in p.can.entries) {
        final prev = mergedCan[e.key];
        if (prev == null || e.value > prev) mergedCan[e.key] = e.value;
      }
    }
    return {
      'up': up,
      'since': first?.since.millisecondsSinceEpoch,
      'devices': [for (final p in _peers.values) p.device],
      'can': mergedCan,
    };
  }
}

class _Pending<T> {
  _Pending(this.device, this.peer);
  final String device;

  /// The socket it went out on.
  final LivePeer peer;
  final completer = Completer<T>();
}

class LivePeer {
  LivePeer._(this.device, this.deviceId, this.ip, this._ws)
    : since = DateTime.now();
  final String? deviceId;
  final String device, ip;
  final WebSocket _ws;
  final DateTime since;

  /// Closes this socket once a newer one has replaced it.
  Timer? _retire;
  DateTime? lastFrame;
  int version = 0;

  /// Its hello has come (or came over the socket this one replaced).
  bool greeted = false;

  /// Versioned RPC methods advertised by this phone (link protocol 2).
  Map<String, int> can = const {};

  /// The phone stops answering soon after its screen locks (an iPhone, by
  /// its hello): songs played from it are copied ahead, whole.
  bool sleeps = false;

  /// The phone's network is metered (mobile data, or Wi-Fi marked so), by
  /// its hello and `net` frames (5.3 stream quality).
  bool metered = false;

  /// What the phone's network lets through ([p2pReach]: facts, no
  /// address), by its hello and `net` frames (5.3 direct first).
  Map<String, Object?>? reach;

  /// The close frame, once the socket has closed.
  int? get closeCode => _ws.closeCode;
  String? get closeReason => _ws.closeReason;

  void send(Map<String, Object?> frame) {
    if (_ws.readyState != WebSocket.open) return;
    try {
      _ws.add(jsonEncode(frame));
    } catch (_) {}
  }
}
