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
        () =>
            lib.lookupFunction<
              Pointer<Utf8> Function(Int64, Int64, Int32),
              Pointer<Utf8> Function(int, int, int)
            >('maian_p2p_events'),
      ),
      _netChange = _optional(
        () => lib.lookupFunction<Int32 Function(Int64), int Function(int)>(
          'maian_p2p_network_change',
        ),
      ),
      _setKnown = _optional(
        () =>
            lib.lookupFunction<
              Pointer<Utf8> Function(Int64, Pointer<Utf8>),
              Pointer<Utf8> Function(int, Pointer<Utf8>)
            >('maian_p2p_set_known'),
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
  final Pointer<Utf8> Function(int, Pointer<Utf8>)? _setKnown;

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

  /// Dial side (5.3 direct first): the Mac's addresses changed; the next
  /// dial carries [addrs] ("ip:port"). Does nothing with an older library.
  void setKnown(List<String> addrs) {
    final f = _lib._setKnown;
    if (_stopped || f == null) return;
    final c = jsonEncode(addrs).toNativeUtf8();
    try {
      final r = _lib._call(f(handle, c));
      if (r['error'] case final e?) throw P2pError('$e');
    } finally {
      malloc.free(c);
    }
  }

  /// The tunnel's path events as they happen (5.1 N1): `{seq, at (epoch
  /// ms), kind, ...}` with kind `conn.up`, `conn.down`, `path.open`,
  /// `path.closed`, `path.selected`, `path.lagged`, `net.change`, and
  /// since 5.3 `dial.done` (`known`, `ms`), `path.direct` (`after_ms`,
  /// `from`: connect/net.change, `addr`), `path.relayed` (`waited_ms`),
  /// `own.addrs` and `known.addrs` (`addrs`); path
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

/// [s] as a canonical "ip:port" ("[v6]:port" for IPv6), or null when it
/// isn't one: a host name, port 0, or the unspecified address.
String? p2pAddr(String s) {
  final t = s.trim();
  final i = t.lastIndexOf(':');
  if (i <= 0) return null;
  final port = int.tryParse(t.substring(i + 1));
  if (port == null || port <= 0 || port > 65535) return null;
  var host = t.substring(0, i);
  final v6 = host.startsWith('[') && host.endsWith(']');
  if (v6) host = host.substring(1, host.length - 1);
  final parsed = InternetAddress.tryParse(host);
  if (parsed == null) return null;
  // The canonical spelling, so one address is stored once.
  final ip = InternetAddress.fromRawAddress(parsed.rawAddress);
  if (ip.address == '0.0.0.0' || ip.address == '::') return null;
  if (ip.type == InternetAddressType.IPv6) {
    if (!v6) return null;
    return '[${ip.address}]:$port';
  }
  return '${ip.address}:$port';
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

/// Why this end's network keeps links on a relay, from iroh's network
/// check in a [P2pTunnel.status] (`net`, 5.3 R2), or null when nothing on
/// this side stands in the way (or no check has run yet). On an [iphone] a
/// cable alone carries nothing: Personal Hotspot does.
String? p2pWhyRelayed(Map<String, Object?> status, {bool iphone = false}) {
  final net = status['net'];
  if (net is! Map) return null;
  if (net['captive_portal'] == true) {
    return 'This network wants a sign-in first (a captive portal)';
  }
  if (net['udp_v4'] != true && net['udp_v6'] != true) {
    return 'This network blocks UDP, so only the relay gets through';
  }
  if (_sharesPublicIp(net['global_v4'], status['peer_addrs'])) {
    return 'This network keeps devices apart (client isolation), so they '
        'meet through the relay. '
        '${iphone ? "The computer on this phone's Personal Hotspot" : 'A USB cable, or a hotspot one of them joins,'} '
        'is much faster';
  }
  if (net['symmetric'] == true) {
    return 'The router here gives every connection a new port (symmetric '
        'NAT), so direct links rarely work';
  }
  return null;
}

/// What this end's network lets through, for the other end's status line
/// (5.3 direct first): facts only, never an address, so it can ride the
/// household's own link. Null before iroh's first network check.
Map<String, Object?>? p2pReach(Map<String, Object?> status) {
  final net = status['net'];
  if (net is! Map) return null;
  final pm = status['portmap'];
  return {
    'v4': net['udp_v4'] == true,
    'v6': net['udp_v6'] == true,
    'strict': net['symmetric'] == true,
    if (pm is Map && pm['probed'] != false) 'opened': pm['mapped'] == true,
  };
}

/// "router opened its port, IPv4 and IPv6" from a [p2pReach].
String p2pReachWords(Map<Object?, Object?> r) {
  final v4 = r['v4'] == true, v6 = r['v6'] == true;
  if (!v4 && !v6) return 'UDP blocked';
  final nat = r['opened'] == true
      ? 'router opened its port'
      : r['strict'] == true
      ? 'strict NAT'
      : 'NAT';
  final ip = v4 && v6
      ? 'IPv4 and IPv6'
      : v6
      ? 'IPv6 only'
      : 'IPv4 only';
  return '$nat, $ip';
}

/// One plain line on how the link reached [name] (5.3 direct first):
/// "Reached Studio Mac directly at its home address", or "Through the
/// relay: Studio Mac's router didn't let us in (this phone: NAT, IPv4
/// only; Studio Mac: NAT, IPv4 and IPv6)". [peer] is the other end's
/// [p2pReach], when it said; [here] names this end; [far] says where a
/// direct path from outside reached it. [weak]: song parts come too slowly
/// over it (`LinkPace.weak`). Null while not connected.
String? p2pDialLine(
  Map<String, Object?> status, {
  required String name,
  Map<Object?, Object?>? peer,
  String here = 'this phone',
  String far = 'at its home address',
  bool weak = false,
  bool iphone = false,
}) {
  final relayed = p2pRelayed(status);
  if (relayed == null) return null;
  if (!relayed) {
    final sel = (status['path'] as Map?)?['selected'];
    final addr = sel is Map ? '${sel['addr'] ?? ''}' : '';
    final v6 = addr.startsWith('[') || ':'.allMatches(addr).length > 1;
    final where = p2pOutsideAddr(status) != null ? far : 'on the same network';
    return 'Reached $name directly $where${v6 ? ' over IPv6' : ''}'
        '${weak ? ', but the connection is weak' : ''}';
  }
  final mine = p2pReach(status);
  final strict = mine?['strict'] == true && peer?['strict'] == true;
  final blocked = peer != null && peer['v4'] != true && peer['v6'] != true;
  final why = blocked
      ? "$name's network blocks UDP"
      : strict
      ? 'both sides are behind strict NAT'
      : switch (p2pWhyRelayed(status, iphone: iphone)) {
          final w? => '${w[0].toLowerCase()}${w.substring(1)}',
          null when peer?['strict'] == true =>
            "$name's router gives every connection a new port (strict NAT)",
          null when peer != null && peer['opened'] != true =>
            "$name's router didn't let us in",
          null => 'no direct path yet',
        };
  final facts = [
    if (mine != null) '$here: ${p2pReachWords(mine)}',
    if (peer != null) '$name: ${p2pReachWords(peer)}',
  ];
  return 'Through the relay: $why'
      '${facts.isEmpty ? '' : ' (${facts.join('; ')})'}';
}

/// What keeps a link on the relay, in a few words, and what gets past it.
typedef RelayTip = ({String title, String detail});

/// The [RelayTip] for a link that stays relayed ([name] and [peer] as in
/// [p2pDialLine]), or null when the network check found nothing to act on.
/// On an [iphone] a cable alone carries nothing: Personal Hotspot does.
RelayTip? p2pRelayTip(
  Map<String, Object?> status, {
  required String name,
  Map<Object?, Object?>? peer,
  bool iphone = false,
}) {
  final net = status['net'];
  if (p2pRelayed(status) != true || net is! Map) return null;
  if (net['captive_portal'] == true) {
    return (
      title: 'This network wants you to sign in',
      detail: 'Open a web page to sign in. Until then the link is slow.',
    );
  }
  if (p2pKeptApart(status)) {
    return (
      title: 'This Wi-Fi keeps your devices apart',
      detail: iphone
          ? 'Songs play in lower quality. For full speed turn on Personal '
                'Hotspot and let $name join it, or switch this phone to '
                'mobile data.'
          : 'Songs play in lower quality. For full speed plug in the USB '
                'cable, let $name join this phone\'s hotspot, or switch this '
                'phone to mobile data.',
    );
  }
  if (net['udp_v4'] != true && net['udp_v6'] != true) {
    return (
      title: 'This network blocks direct links',
      detail: iphone
          ? 'Songs play in lower quality. Another network, or $name on this '
                'phone\'s Personal Hotspot, gives full speed.'
          : 'Songs play in lower quality. Another network, or the USB cable, '
                'gives full speed.',
    );
  }
  if (peer == null) return null;
  if (peer['v4'] != true && peer['v6'] != true) {
    return (
      title: '$name\'s network blocks direct links',
      detail: 'Songs play in lower quality until $name is on another network.',
    );
  }
  if (peer['opened'] == true) return null;
  return (
    title: '$name\'s router doesn\'t let this phone in',
    detail:
        'Songs play in lower quality. If the router is yours, turn on UPnP '
        'on it, or forward the port the Companion shows in its settings.',
  );
}

/// Whether both ends sit behind the same public address and still can't
/// reach each other: a Wi-Fi that keeps its devices apart. Opening a port
/// on a router doesn't help there.
bool p2pKeptApart(Map<String, Object?> status) {
  final net = status['net'];
  return net is Map &&
      (net['udp_v4'] == true || net['udp_v6'] == true) &&
      _sharesPublicIp(net['global_v4'], status['peer_addrs']);
}

/// Whether the peer is seen at our own public IPv4 address: both behind
/// the same router, yet relayed.
bool _sharesPublicIp(Object? mine, Object? peer) {
  String? host(Object? a) {
    if (a is! String) return null;
    final i = a.lastIndexOf(':');
    return i > 0 && !a.startsWith('[') ? a.substring(0, i) : null;
  }

  final me = host(mine);
  return me != null && peer is List && peer.any((a) => host(a) == me);
}

/// Where an iroh-relay at [url] says it is up. iroh writes its relays with
/// the DNS root dot (`….iroh.link.`), which no certificate names: without
/// it, or the check fails on a relay that works.
Uri p2pRelayPing(String url) {
  final u = Uri.parse(url);
  return u.replace(
    host: u.host.replaceFirst(RegExp(r'\.$'), ''),
    path: '${u.path.replaceFirst(RegExp(r'/+$'), '')}/ping',
  );
}

bool _isLocalOrPrivateRelayHost(String host) {
  final h = host.toLowerCase();
  if (h == 'localhost' || h == '::1') return true;
  final ip = InternetAddress.tryParse(h);
  if (ip == null) return false;
  if (ip.isLoopback || ip.isLinkLocal) return true;
  final b = ip.rawAddress;
  if (ip.type == InternetAddressType.IPv4 && b.length == 4) {
    return b[0] == 10 ||
        (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
        (b[0] == 192 && b[1] == 168);
  }
  if (ip.type == InternetAddressType.IPv6 && b.length == 16) {
    return (b[0] & 0xfe) == 0xfc; // fc00::/7 unique local
  }
  return false;
}

/// A self-hosted iroh-relay's URL as both sides keep it (plan A6), or null
/// when [text] isn't one: https:// (or http:// for loopback/LAN only), a
/// host, no query. Trailing slashes go.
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
  if (u.scheme == 'http' && !_isLocalOrPrivateRelayHost(u.host)) return null;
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
/// [device]: this phone's catalogue id, as when pairing with the PIN.
/// Throws [P2pError] for an error reply or a dropped line.
Future<Map<String, Object?>> p2pPair(
  int port, {
  required String secret,
  required String deviceName,
  String? device,
  Duration timeout = const Duration(seconds: 30),
}) async {
  final sock = await Socket.connect(
    InternetAddress.loopbackIPv4,
    port,
  ).timeout(timeout);
  try {
    sock.write(
      '${jsonEncode({'secret': secret, 'device_name': deviceName, 'device': ?device})}\n',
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

/// The peer's address when the link is direct from a public address (5.3
/// R3): the other end came in from outside the home network, so the port
/// forward (or automatic opening) works. Null otherwise.
String? p2pOutsideAddr(Map<String, Object?> status) {
  if (p2pRelayed(status) != false) return null;
  final sel = (status['path'] as Map?)?['selected'];
  final raw = sel is Map ? '${sel['addr'] ?? ''}' : '';
  final m = RegExp(
    r'(\d+\.\d+\.\d+\.\d+)|\[?([0-9a-fA-F:]+:[0-9a-fA-F:]+)\]?',
  ).firstMatch(raw);
  final host = m?.group(1) ?? m?.group(2);
  final ip = host == null ? null : InternetAddress.tryParse(host);
  if (ip == null || ip.isLoopback || ip.isLinkLocal) return null;
  if (ip.type == InternetAddressType.IPv4) {
    final b = ip.rawAddress;
    final private =
        b[0] == 10 ||
        (b[0] == 172 && b[1] >= 16 && b[1] < 32) ||
        (b[0] == 192 && b[1] == 168) ||
        (b[0] == 100 && b[1] >= 64 && b[1] < 128);
    if (private) return null;
  } else if ((ip.rawAddress[0] & 0xfe) == 0xfc) {
    return null;
  }
  return host;
}

/// Whether direct paths have worked, per network (5.3 R2): one entry per
/// public IPv4 address this end was seen at, the newest first, at most
/// [max]. Kept as JSON in a pref. Pure, so both ends can use it.
class PathHistory {
  const PathHistory(this.entries);

  static const max = 10;

  /// `{net, kind, direct, links, connects, last}` maps.
  final List<Map<String, Object?>> entries;

  static PathHistory parse(Object? v) {
    if (v is! String || v.isEmpty) return const PathHistory([]);
    try {
      final l = jsonDecode(v);
      if (l is! List) return const PathHistory([]);
      return PathHistory([
        for (final e in l)
          if (e is Map && e['net'] is String) Map<String, Object?>.from(e),
      ]);
    } catch (_) {
      return const PathHistory([]);
    }
  }

  String encode() => jsonEncode(entries);

  /// The network [status] is on: its public IPv4 address without the port.
  static String? networkOf(Map<String, Object?> status) {
    final net = status['net'];
    final v4 = net is Map ? net['global_v4'] : null;
    if (v4 is! String || v4.isEmpty) return null;
    final i = v4.lastIndexOf(':');
    return i > 0 ? v4.substring(0, i) : v4;
  }

  /// [status] noted: a new link on this network counts once, and a direct
  /// path marks it. Null when nothing changed. [kind]: "Wi-Fi" or "mobile
  /// data", when known.
  PathHistory? note(
    Map<String, Object?> status, {
    String? kind,
    required DateTime now,
  }) {
    final relayed = p2pRelayed(status);
    final net = networkOf(status);
    if (relayed == null || net == null) return null;
    final connects = status['connects'] is num
        ? (status['connects']! as num).toInt()
        : 0;
    final i = entries.indexWhere((e) => e['net'] == net);
    final old = i < 0 ? null : entries[i];
    final e = <String, Object?>{
      'net': net,
      'kind': kind ?? old?['kind'] ?? '',
      'direct': old?['direct'] == true || !relayed,
      'links':
          ((old?['links'] as num?)?.toInt() ?? 0) +
          (old?['connects'] == connects ? 0 : 1),
      'connects': connects,
      'last': now.millisecondsSinceEpoch,
    };
    if (old != null &&
        old['direct'] == e['direct'] &&
        old['links'] == e['links'] &&
        old['kind'] == e['kind']) {
      return null;
    }
    return PathHistory(
      [
        e,
        for (final o in entries)
          if (o['net'] != net) o,
      ].take(max).toList(),
    );
  }

  /// What the history says while [status] is relayed: never direct from
  /// this network (after two links or more), or from any network yet.
  /// Null when there is nothing worth saying.
  String? line(Map<String, Object?> status) {
    if (p2pRelayed(status) != true) return null;
    final net = networkOf(status);
    final here = entries.where((e) => e['net'] == net).firstOrNull;
    final tried = [
      for (final e in entries)
        if (((e['links'] as num?) ?? 0) > 0) e,
    ];
    if (tried.length >= 2 && !tried.any((e) => e['direct'] == true)) {
      return 'never direct from any of ${tried.length} networks yet: the '
          'computer may need its remote port forwarded';
    }
    if (here == null) return null;
    final links = (here['links'] as num?)?.toInt() ?? 0;
    if (here['direct'] == true) return 'direct from this network before';
    if (links >= 2) return 'never direct from this network ($links links)';
    return null;
  }
}
