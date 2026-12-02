import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// The USB link's wire format: TCP streams multiplexed over the one bulk
/// pipe pair of an Android Open Accessory (AOA) session. AOA is what wired
/// Android Auto runs on, so it needs no USB debugging. The phone's half is
/// mai_an_flutter/android/app/src/main/kotlin/…/UsbLink.kt: keep the two in
/// step.
///
/// The phone listens on a loopback port and sends an OPEN for every
/// connection its app makes there; the Mac connects each one to its own
/// phone-facing server on 127.0.0.1. To the server the phone is a loopback
/// client, which is what `adb reverse` used to produce, so pairing, the
/// heartbeat, transfers and the live link all run unchanged.
///
/// Frame: type u8 · stream u32 BE · length u32 BE · payload. A lone 0x00
/// byte between frames is padding: a USB transfer whose length is a
/// multiple of the endpoint's packet size only ends at the next short
/// packet, so a sender pads such a batch by one byte instead.
///
/// HELLO carries the magic 'MAIA' in its stream field and a JSON payload
/// `{"aoa":1,"reply":bool,"name":str}`. Each side starts a session by
/// sending one (reply false) and answers a non-reply HELLO with a reply.
/// Until it hears a HELLO a side is not live: it skips bytes until it finds
/// one, which also resynchronises after the other end restarted mid-frame.
/// Every HELLO that is not a reply starts a new session (all streams reset).
///
/// Flow control: per stream, at most [AoaWire.window] bytes may be unacked;
/// the receiver ACKs (u32 count) once it has handed the bytes to its socket.
/// CLOSE means "no more data from me" (a half-close, after the data before
/// it); RESET drops the stream at once. PING keeps an idle session alive:
/// [AoaMux.deadAfter] without a byte from the peer ends the session. BYE
/// ends it on purpose (the Mac stopping).
abstract final class AoaWire {
  static const pad = 0,
      hello = 1,
      open = 2,
      data = 3,
      close = 4,
      reset = 5,
      ack = 6,
      ping = 7,
      bye = 8;
  static const helloMagic = 0x4D414941; // 'MAIA'
  static const header = 9;

  /// DATA payloads are at most this long, so a frame fits one batch.
  static const maxChunk = 16000;
  static const maxPayload = 65536;
  static const maxHello = 4096;
  static const window = 256 * 1024;

  /// The largest USB transfer a side sends: the phone's accessory driver
  /// reads 16 KiB at a time.
  static const batch = 16384;
  static const packet = 512;
}

class _Stream {
  _Stream(this.id);
  final int id;
  Socket? sock;
  StreamSubscription<Uint8List>? sub;

  /// DATA (and a CLOSE) that arrived before the socket connected.
  final pending = <Uint8List>[];
  bool pendingClose = false;

  /// Writes to the socket, one after another (IOSink refuses `add` while a
  /// flush is pending).
  Future<void> writes = Future.value();
  int inflight = 0;
  bool paused = false;
  bool localDone = false, remoteDone = false, dead = false;
}

/// One end of the multiplexer, transport-agnostic: feed it what the pipe
/// delivered ([receive]) and send what [takeBatch] gives whenever
/// [onOutbox] says there is something. The Mac's end answers OPENs with
/// [connect]; the phone's end (here only for tests) accepts on [listen].
class AoaMux {
  AoaMux({
    required this.name,
    this.connect,
    this.onOutbox,
    this.onLive,
    this.log,
    this.pingEvery = const Duration(seconds: 5),
    this.deadAfter = const Duration(seconds: 15),
    this.helloEvery = const Duration(seconds: 2),
  });

  /// Ours, sent in HELLO (the Mac's name, or the phone's model).
  final String name;
  final Future<Socket> Function()? connect;
  final void Function()? onOutbox;
  final void Function(bool live, String? peer)? onLive;
  final void Function(String)? log;
  final Duration pingEvery, deadAfter, helloEvery;

  bool live = false;
  String? peer;
  bool _up = false;

  final _out = <Uint8List>[];
  Uint8List _in = Uint8List(64 * 1024);
  int _inLen = 0;
  final _streams = <int, _Stream>{};
  int _nextId = 1;
  Timer? _timer;
  final _clock = Stopwatch()..start();
  Duration _lastRx = Duration.zero, _lastTx = Duration.zero;
  ServerSocket? _server;

  int bytesIn = 0, bytesOut = 0;
  int get streams => _streams.length;
  bool get hasOutbox => _out.isNotEmpty;

  // ── session ───────────────────────────────────────────────────────────────

  /// The pipe opened: start a session (HELLO until the peer answers).
  void linkUp() {
    _up = true;
    _drop('new link');
    _inLen = 0;
    _out.clear();
    _setLive(false);
    _hello(false);
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) => _tick());
  }

  /// The pipe is gone.
  void linkDown() {
    _up = false;
    _timer?.cancel();
    _timer = null;
    _drop('link down');
    _inLen = 0;
    _out.clear();
    _setLive(false);
  }

  /// Tell the peer we are going (best effort: the caller flushes).
  void bye() {
    if (_up && live) _frame(AoaWire.bye, 0);
  }

  Future<void> dispose() async {
    linkDown();
    await _server?.close();
    _server = null;
  }

  void _tick() {
    final now = _clock.elapsed;
    if (live) {
      if (now - _lastRx > deadAfter) {
        log?.call(
          'USB: no word from ${peer ?? 'the phone'} for '
          '${deadAfter.inSeconds} s',
        );
        _goDown();
        return;
      }
      if (now - _lastTx >= pingEvery && _out.isEmpty) _frame(AoaWire.ping, 0);
    } else if (now - _lastTx >= helloEvery && _out.isEmpty) {
      _hello(false);
    }
  }

  void _goDown() {
    _drop('session ended');
    _setLive(false);
  }

  void _setLive(bool v) {
    if (live == v) return;
    live = v;
    if (!v) peer = null;
    onLive?.call(v, peer);
  }

  void _hello(bool reply) => _frame(
    AoaWire.hello,
    AoaWire.helloMagic,
    utf8.encode(jsonEncode({'aoa': 1, 'reply': reply, 'name': name})),
  );

  // ── outbound ──────────────────────────────────────────────────────────────

  void _frame(int type, int id, [List<int>? payload]) {
    final n = payload?.length ?? 0;
    final f = Uint8List(AoaWire.header + n);
    final b = ByteData.sublistView(f);
    f[0] = type;
    b.setUint32(1, id);
    b.setUint32(5, n);
    if (payload != null) f.setRange(AoaWire.header, f.length, payload);
    _out.add(f);
    _lastTx = _clock.elapsed;
    onOutbox?.call();
  }

  static Uint8List _u32(int v) =>
      Uint8List(4)..buffer.asByteData().setUint32(0, v);

  /// The next USB transfer: whole frames up to [max] bytes, padded so its
  /// length is never a multiple of the packet size. Null when idle.
  Uint8List? takeBatch([int max = AoaWire.batch]) {
    if (_out.isEmpty) return null;
    var n = 0, k = 0;
    while (k < _out.length && (k == 0 || n + _out[k].length <= max)) {
      n += _out[k++].length;
    }
    final padded = n % AoaWire.packet == 0;
    final batch = Uint8List(n + (padded ? 1 : 0));
    var o = 0;
    for (final f in _out.take(k)) {
      batch.setRange(o, o + f.length, f);
      o += f.length;
    }
    _out.removeRange(0, k);
    bytesOut += batch.length;
    return batch;
  }

  // ── inbound ───────────────────────────────────────────────────────────────

  void receive(Uint8List bytes) {
    if (!_up) return;
    _lastRx = _clock.elapsed;
    bytesIn += bytes.length;
    if (_inLen + bytes.length > _in.length) {
      final grown = Uint8List(max(_in.length * 2, _inLen + bytes.length));
      grown.setRange(0, _inLen, _in);
      _in = grown;
    }
    _in.setRange(_inLen, _inLen + bytes.length, bytes);
    _inLen += bytes.length;

    final bd = ByteData.sublistView(_in);
    var off = 0;
    while (_up) {
      if (!live) {
        final i = _findHello(off);
        if (i < 0) {
          // Keep a tail that may be the start of a HELLO.
          off = max(off, _inLen - AoaWire.header);
          break;
        }
        off = i;
      }
      if (_inLen - off < 1) break;
      final t = _in[off];
      if (t == AoaWire.pad) {
        off++;
        continue;
      }
      if (_inLen - off < AoaWire.header) break;
      final id = bd.getUint32(off + 1), n = bd.getUint32(off + 5);
      final bad =
          t > AoaWire.bye ||
          n > AoaWire.maxPayload ||
          (t == AoaWire.hello &&
              (id != AoaWire.helloMagic || n > AoaWire.maxHello));
      if (bad) {
        if (live) {
          log?.call('USB: garbled frame (type $t, $n bytes): resyncing');
          _goDown();
        }
        off++;
        continue;
      }
      if (_inLen - off < AoaWire.header + n) break;
      final payload = Uint8List.fromList(
        Uint8List.sublistView(
          _in,
          off + AoaWire.header,
          off + AoaWire.header + n,
        ),
      );
      if (t == AoaWire.hello) {
        if (!_onHello(payload)) {
          off++; // a look-alike inside other bytes
          continue;
        }
      } else if (live) {
        _onFrame(t, id, payload);
      }
      off += AoaWire.header + n;
    }
    if (off > 0) {
      _in.setRange(0, _inLen - off, _in, off);
      _inLen -= off;
    }
  }

  int _findHello(int from) {
    for (var i = from; i + 5 <= _inLen; i++) {
      if (_in[i] == AoaWire.hello &&
          _in[i + 1] == 0x4D &&
          _in[i + 2] == 0x41 &&
          _in[i + 3] == 0x49 &&
          _in[i + 4] == 0x41) {
        return i;
      }
    }
    return -1;
  }

  bool _onHello(Uint8List payload) {
    final Map<String, Object?> j;
    try {
      final v = jsonDecode(utf8.decode(payload));
      if (v is! Map<String, Object?> || v['aoa'] != 1) return false;
      j = v;
    } catch (_) {
      return false;
    }
    final reply = j['reply'] == true;
    final who = j['name'] is String ? j['name'] as String : null;
    if (!reply || !live) _drop('new session');
    if (!reply) _hello(true);
    peer = who;
    if (!live) {
      live = true;
      onLive?.call(true, peer);
    }
    return true;
  }

  void _onFrame(int t, int id, Uint8List p) {
    final s = _streams[id];
    switch (t) {
      case AoaWire.ping:
        break;
      case AoaWire.bye:
        log?.call('USB: ${peer ?? 'the other side'} closed the link');
        _goDown();
      case AoaWire.open:
        _onOpen(id);
      case AoaWire.data:
        if (s == null) {
          _frame(AoaWire.reset, id);
        } else if (s.sock == null) {
          s.pending.add(p);
        } else {
          _write(s, p);
        }
      case AoaWire.close:
        if (s == null) break;
        if (s.sock == null) {
          s.pendingClose = true;
        } else {
          _remoteClose(s);
        }
      case AoaWire.reset:
        if (s != null) _reset(s, tell: false);
      case AoaWire.ack:
        if (s == null || p.length < 4) break;
        s.inflight -= ByteData.sublistView(p).getUint32(0);
        if (s.paused && s.inflight < AoaWire.window) {
          s.paused = false;
          s.sub?.resume();
        }
    }
  }

  // ── streams ───────────────────────────────────────────────────────────────

  void _onOpen(int id) {
    final c = connect;
    if (c == null || _streams.containsKey(id)) {
      _frame(AoaWire.reset, id);
      return;
    }
    final s = _streams[id] = _Stream(id);
    c().then(
      (sock) {
        if (s.dead) {
          sock.destroy();
          return;
        }
        _attach(s, sock);
      },
      onError: (Object e) {
        log?.call('USB: could not reach the server for the phone: $e');
        _reset(s, tell: true);
      },
    );
  }

  /// Phone role (tests): accept loopback connections and tunnel them.
  Future<int> listen() async {
    final srv = _server = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    srv.listen((sock) {
      if (!live) {
        sock.destroy();
        return;
      }
      final id = _nextId++;
      final s = _streams[id] = _Stream(id);
      _frame(AoaWire.open, id);
      _attach(s, sock);
    });
    return srv.port;
  }

  void _attach(_Stream s, Socket sock) {
    s.sock = sock;
    try {
      sock.setOption(SocketOption.tcpNoDelay, true);
    } catch (_) {}
    s.sub = sock.listen(
      (d) {
        if (s.dead) return;
        for (var o = 0; o < d.length; o += AoaWire.maxChunk) {
          _frame(
            AoaWire.data,
            s.id,
            Uint8List.sublistView(d, o, min(o + AoaWire.maxChunk, d.length)),
          );
        }
        s.inflight += d.length;
        if (s.inflight >= AoaWire.window && !s.paused) {
          s.paused = true;
          s.sub?.pause();
        }
      },
      onDone: () {
        if (s.dead) return;
        s.localDone = true;
        _frame(AoaWire.close, s.id);
        _maybeFinish(s);
      },
      onError: (Object _) => _reset(s, tell: true),
      cancelOnError: true,
    );
    for (final p in s.pending) {
      _write(s, p);
    }
    s.pending.clear();
    if (s.pendingClose) _remoteClose(s);
  }

  void _write(_Stream s, Uint8List d) {
    s.writes = s.writes
        .then((_) async {
          if (s.dead) return;
          s.sock!.add(d);
          await s.sock!.flush();
          if (!s.dead) _frame(AoaWire.ack, s.id, _u32(d.length));
        })
        .catchError((Object _) {
          _reset(s, tell: true);
        });
  }

  void _remoteClose(_Stream s) {
    s.remoteDone = true;
    s.writes = s.writes.then((_) {
      if (s.dead) return;
      // Half-close: the peer's reply may still be on its way to us.
      s.sock!.close().catchError((Object _) => s.sock!);
      _maybeFinish(s);
    });
  }

  void _maybeFinish(_Stream s) {
    if (!s.localDone || !s.remoteDone || s.dead) return;
    s.writes.whenComplete(() {
      if (s.dead) return;
      s.dead = true;
      s.sock?.destroy();
      _streams.remove(s.id);
    });
  }

  void _reset(_Stream s, {required bool tell}) {
    if (s.dead) return;
    s.dead = true;
    s.sub?.cancel();
    s.sock?.destroy();
    _streams.remove(s.id);
    if (tell && live) _frame(AoaWire.reset, s.id);
  }

  void _drop(String why) {
    if (_streams.isNotEmpty) {
      log?.call('USB: dropping ${_streams.length} connection(s): $why');
    }
    for (final s in _streams.values.toList()) {
      _reset(s, tell: false);
    }
    _streams.clear();
  }
}
