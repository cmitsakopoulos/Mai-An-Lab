import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Companion v3: the live link. One WebSocket per paired phone, opened by
/// the phone (the Mac never connects to it). It only removes the wait: a
/// `poke` tells the phone something is ready, and the phone fetches it over
/// the REST endpoints it already uses.
///
/// Frames are JSON text, `{"t": <type>, ...}`.
///   Mac → phone: hello {v}, poke {what}, cmd {id, op, ...}, pong,
///                watch {on} (a Companion page is open, or none is),
///                p2p {relay} (the remote link moves to this relay now)
///   phone → Mac: hello {v, device}, now {...}, queue {...}, ack {id, ok},
///                ping
/// A phone that lets go on purpose closes with 1000 and says why
/// (`background`, `idle`, `sync-off`, `unpaired`, `reachable-off:<why>`):
/// see phone_away.dart.
class LiveLink {
  LiveLink({
    this.onChange,
    this.onFrame,
    this.log,
    this.pingInterval = const Duration(seconds: 20),
  });

  static const version = 1;

  /// Something the page shows changed (a socket came or went).
  final void Function()? onChange;

  /// A frame from a phone, other than hello and ping (steps 3 and 4).
  final void Function(LivePeer peer, Map<String, Object?> frame)? onFrame;
  final void Function(String)? log;

  /// WebSocket pings: a phone that stops answering is dropped after one
  /// missed interval (dart:io closes the socket).
  final Duration pingInterval;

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

  /// Upgrade [req] (already authorized) to the link for [device]. A second
  /// socket from the same phone replaces the first. [via] says where it
  /// came from as the page shows it (`remote` for the tunnel); the
  /// socket's address by default.
  Future<void> accept(HttpRequest req, String device, {String? via}) async {
    final ip = via ?? req.connectionInfo?.remoteAddress.address ?? '';
    final ws = await WebSocketTransformer.upgrade(req);
    ws.pingInterval = pingInterval;
    final peer = LivePeer._(device, ip, ws);
    final old = _peers[device];
    _peers[device] = peer;
    if (old != null) {
      unawaited(old._ws.close(4000, 'Replaced by a newer connection'));
    } else {
      log?.call('Live link up with $device');
    }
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
        peer.version = (f['v'] as num?)?.toInt() ?? 0;
      case 'ping':
        peer.send({'t': 'pong'});
      case 'ack':
        final c = _acks.remove('${f['id']}');
        c?.complete(f);
      default:
        onFrame?.call(peer, f);
    }
  }

  void _gone(LivePeer peer) {
    if (!identical(_peers[peer.device], peer)) return; // replaced
    _peers.remove(peer.device);
    final why = peer.closeCode == 1000 ? peer.closeReason ?? '' : 'lost';
    log?.call(
      'Live link down with ${peer.device}${why.isEmpty ? '' : ' ($why)'}',
    );
    onDown?.call(peer);
    onChange?.call();
  }

  /// A phone's socket closed (not replaced): what it shared is stale.
  /// [LivePeer.closeCode] and [LivePeer.closeReason] say why: the phone
  /// closes with 1000 and its reason (A7); no code means it was lost.
  void Function(LivePeer peer)? onDown;

  final _acks = <String, Completer<Map<String, Object?>>>{};
  int _cmdSeq = 0;

  /// Send [device] a command (`{op, ...}`) and wait for its ack:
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
    final c = _acks[id] = Completer<Map<String, Object?>>();
    p.send({...cmd, 't': 'cmd', 'id': id});
    try {
      final a = await c.future.timeout(timeout);
      return {'ok': a['ok'] == true, 'error': ?a['error']};
    } on TimeoutException {
      return {'ok': false, 'error': 'The phone did not answer'};
    } finally {
      _acks.remove(id);
    }
  }

  /// Tell every phone that [what] ("transfers", "library", "update") is
  /// waiting. Nothing happens without a socket: the heartbeat picks it up.
  void poke(String what) {
    for (final p in _peers.values) {
      p.send({'t': 'poke', 'what': what});
    }
  }

  /// Drop every socket (pairing reset, phone connection off, quit).
  Future<void> closeAll([String reason = 'Closed']) async {
    final all = _peers.values.toList();
    _peers.clear();
    await Future.wait([for (final p in all) p._ws.close(1000, reason)]);
    if (all.isNotEmpty) onChange?.call();
  }

  Map<String, Object?> toJson() {
    final first = _peers.values.fold<LivePeer?>(
      null,
      (a, p) => a == null || p.since.isBefore(a.since) ? p : a,
    );
    return {
      'up': up,
      'since': first?.since.millisecondsSinceEpoch,
      'devices': [for (final p in _peers.values) p.device],
    };
  }
}

class LivePeer {
  LivePeer._(this.device, this.ip, this._ws) : since = DateTime.now();
  final String device, ip;
  final WebSocket _ws;
  final DateTime since;
  DateTime? lastFrame;
  int version = 0;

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
