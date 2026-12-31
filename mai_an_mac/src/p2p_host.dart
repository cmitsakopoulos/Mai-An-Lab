import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'home.dart';
import 'os/os.dart';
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
/// * **QR pairing** (A2) pairs a phone from anywhere: [openPairing] shows a
///   code with this Mac's id and a one-time secret (5 minutes, single use).
///   While it's open, keys that aren't paired may connect, but their streams
///   reach only [_pairingSocket], never the server. The phone proves it holds
///   the secret; its key is pinned, and it gets the token.
/// * **Relay** (A6, D1): n0's public relays by default, or a self-hosted
///   iroh-relay ([setRelay]). The pairing code, the enroll reply and the
///   ping carry it to the phone, and a phone on the live link is told just
///   before the Mac moves. With one set, nothing of n0's is used.
class P2pHost {
  P2pHost({
    required this.settings,
    required this.dispatch,
    this.log,
    this.onChange,
    this.onPaired,
    this.onRelayChanging,
    this.libraryCandidates,
    this.deny,
    this.computers,
  });

  final Settings settings;
  final void Function(HttpRequest) dispatch;
  final void Function(String)? log;
  final void Function()? onChange;

  /// A phone paired by QR code: what it's told (token, server name).
  final Map<String, Object?> Function(String name, String? uid)? onPaired;

  /// The relay is about to change to this (null: n0's): tell a connected
  /// phone, which then follows.
  final void Function(String? relay)? onRelayChanging;

  /// How long a connected phone is given to hear of a relay change before
  /// the Mac moves.
  static const relayHeadsUp = Duration(milliseconds: 1500);

  /// Where to look for libmaian_p2p (.dylib, .so) (tests); by default next to the
  /// binary (the .app) and in the repo's maian_p2p/target/release.
  final List<String>? libraryCandidates;

  /// Keys the tunnel refuses even while pairing is open: every friend
  /// device key the household holds (PLAN_FRIENDS section 5).
  final Set<String> Function()? deny;

  /// The household's other computers let in beside the phone (5.3), by the
  /// key each dials with ([PeerLink]). They need their own device key for
  /// every request, as at home.
  final Set<String> Function()? computers;
  String? _gateSent;

  /// Who is refused, or which computers are let in, may have changed: tell
  /// the tunnel, starting or stopping it when that is what it takes.
  Future<void> refreshGate() async {
    if (_lib == null || _http == null || _lists() == _gateSent) return;
    await _serial(_applyGate);
  }

  String _lists() => jsonEncode([_denyList(), _computerList()]);

  List<String> _computerList() => [
    for (final k in computers?.call() ?? const <String>{})
      if (RegExp(r'^[0-9a-f]{64}$').hasMatch(k)) k,
  ]..sort();

  List<String> _denyList() =>
      (deny?.call() ?? const <String>{}).toList()..sort();

  P2pLib? _lib;
  HttpServer? _http;
  P2pTunnel? _tunnel;
  String? _error;

  /// The tunnel's path events as they happen (5.1 N1; [P2pTunnel.events]).
  void Function(Map<String, Object?> event)? onEvent;
  Future<void>? _busy;
  ServerSocket? _pairingSocket;
  _Pairing? _pairing;
  Timer? _pairingTimer;

  /// How long a pairing code is good for.
  static const pairingLifetime = Duration(minutes: 5);

  /// Wrong secrets before the code is withdrawn.
  static const maxPairingFailures = 5;

  /// While the paired phone isn't connected, the relay it would come
  /// through is checked this often (only while someone looks: [toJson]).
  static const relayCheckEvery = Duration(minutes: 1);

  /// A failed relay check is tried once more after this, before it counts.
  static const relayRetryAfter = Duration(seconds: 3);

  /// n0's relays: how long after the start a missing home relay counts as
  /// none reachable.
  static const homeRelayGrace = Duration(seconds: 30);

  /// The last relay check (A7): `{ok, url, at, error}`, or null.
  Map<String, Object?>? _relayCheck;
  DateTime? _tunnelSince;
  bool _checking = false;

  /// Stands in for [probeRelay] in tests.
  Future<void> Function(String url)? debugProbe;

  /// Tests: make the last relay check [by] older, so the next is due.
  void debugAge(Duration by) {
    final c = _relayCheck, at = c?['at'];
    if (c == null || at is! int) return;
    _relayCheck = {...c, 'at': at - by.inMilliseconds};
  }

  bool get available => _lib != null;
  String? get id => settings.get('p2p_id') as String?;
  String? get phone => settings.get('p2p_phone') as String?;

  /// The self-hosted relay in use, or null for n0's public relays.
  /// The UDP port the remote link listens on (5.3 R3): fixed, so a router
  /// can forward it. 0: any free port.
  static const defaultPort = 48945;
  int get udpPort {
    final v = settings.get('p2p_port');
    return v is int && (v == 0 || (v >= 1024 && v <= 65535)) ? v : defaultPort;
  }

  /// Moves the remote link to UDP [p] (0: any free port). The phone
  /// reconnects by itself: it dials this computer by key, not by port.
  Future<void> setUdpPort(int p) async {
    if (p != 0 && (p < 1024 || p > 65535)) {
      throw const FormatException('A port is 1024 to 65535, or 0 for any');
    }
    if (p == udpPort) return;
    await _serial(() async {
      settings.set('p2p_port', p);
      log?.call(
        p == 0
            ? 'Remote access: on any free UDP port'
            : 'Remote access: on UDP port $p',
      );
      _endPairing();
      await _tunnel?.stop();
      _tunnel = null;
      await _applyGate();
    });
  }

  String? get relay {
    final v = settings.get('p2p_relay');
    return v is String && v.isNotEmpty ? v : null;
  }

  int? get port => _http?.port;

  /// Whether [req] came through the tunnel's listener.
  bool carried(HttpRequest req) {
    final p = _http?.port;
    return p != null && req.connectionInfo?.localPort == p;
  }

  static List<String> defaultCandidates() {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final script = Platform.script.toFilePath();
    final name = HostOs.current.sharedLib('maian_p2p');
    final rel = 'maian_p2p/target/release/$name';
    return [
      '$exeDir/$name',
      // The Linux bundle: bin/maian, lib/libmaian_p2p.so.
      '$exeDir/../lib/$name',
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
      _error = '${HostOs.current.sharedLib('maian_p2p')} not found';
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
    await _applyGate();
  });

  Future<void> stop() => _serial(() async {
    _endPairing();
    await _tunnel?.stop();
    _tunnel = null;
    await _http?.close(force: true);
    _http = null;
  });

  // ── QR pairing ────────────────────────────────────────────────────────────

  /// The open pairing code, or null.
  Map<String, Object?>? get pairing {
    final p = _pairing;
    if (p == null) return null;
    return {
      'text': p.text,
      'expires_at': p.expires.millisecondsSinceEpoch,
      'svg': p.svg,
    };
  }

  /// Show a new pairing code (replacing any open one) for [name], this
  /// Mac's name as the phone will show it. Throws [StateError] when the
  /// remote link can't run.
  Future<Map<String, Object?>> openPairing(String name) async {
    await start();
    final lib = _lib;
    if (lib == null) throw StateError(_error ?? 'Remote link unavailable');
    await _serial(() async {
      _endPairing();
      final r = Random.secure();
      final secret = [
        for (var i = 0; i < 16; i++)
          r.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ].join();
      final text = Uri(
        scheme: 'maian',
        host: 'pair',
        queryParameters: {
          'v': '1',
          'id': id!,
          's': secret,
          'n': name,
          'r': ?relay,
        },
      ).toString();
      final sock = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      sock.listen(_onPairingStream);
      _pairingSocket = sock;
      _pairing = _Pairing(
        secret: secret,
        text: text,
        svg: lib.qrSvg(text),
        expires: DateTime.now().add(pairingLifetime),
      );
      _pairingTimer = Timer(pairingLifetime, () => unawaited(closePairing()));
      log?.call('Pairing code shown (valid for 5 minutes)');
      await _applyGate();
    });
    return pairing!;
  }

  /// Withdraw the pairing code.
  Future<void> closePairing() => _serial(() async {
    if (_pairing == null) return;
    _endPairing();
    await _applyGate();
  });

  void _endPairing() {
    _pairingTimer?.cancel();
    _pairingTimer = null;
    _pairing = null;
    final s = _pairingSocket;
    _pairingSocket = null;
    unawaited(s?.close());
  }

  /// One pairing caller: `peer <id>\n` from the tunnel, then the phone's
  /// `{"secret", "device_name"}\n`; one JSON line back, then close.
  Future<void> _onPairingStream(Socket sock) async {
    Future<void> reply(Map<String, Object?> m) async {
      try {
        sock.write('${jsonEncode(m)}\n');
        await sock.flush();
      } catch (_) {}
      await sock.close().catchError((_) => sock);
      sock.destroy();
    }

    try {
      final bytes = <int>[];
      await for (final chunk in sock.timeout(const Duration(seconds: 15))) {
        bytes.addAll(chunk);
        if (bytes.length > 8192) return await reply({'error': 'Too long'});
        if (bytes.where((c) => c == 10).length >= 2) break;
      }
      final lines = utf8.decode(bytes, allowMalformed: true).split('\n');
      if (lines.length < 2 || !lines[0].startsWith('peer ')) {
        return await reply({'error': 'Bad pairing request'});
      }
      final peer = lines[0].substring(5).trim();
      final body = jsonDecode(lines[1]);
      if (body is! Map) return await reply({'error': 'Bad pairing request'});
      final name = '${body['device_name'] ?? 'Android phone'}';
      // Its catalogue id, as pairing by PIN says it (null from an older app).
      final said = body['device'];
      final uid = said is String && said.isNotEmpty ? said : null;
      Map<String, Object?>? ok;
      await _serial(() async {
        final p = _pairing;
        if (p == null || DateTime.now().isAfter(p.expires)) return;
        if (!_constEq('${body['secret'] ?? ''}', p.secret)) {
          if (++p.failures >= maxPairingFailures) {
            log?.call('Too many wrong pairing codes: code withdrawn');
            _endPairing();
            await _applyGate();
          }
          return;
        }
        if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(peer)) return;
        _endPairing();
        settings.set('p2p_phone', peer);
        log?.call(
          'Remote access: $name paired by QR code '
          '(key ${peer.substring(0, 10)}…)',
        );
        await _applyGate();
        ok = {'status': 'paired', 'id': id, ...?onPaired?.call(name, uid)};
      });
      await reply(ok ?? {'error': 'This pairing code is no longer valid'});
    } catch (_) {
      await reply({'error': 'Bad pairing request'});
    }
  }

  static bool _constEq(String a, String b) {
    if (a.length != b.length) return false;
    var d = 0;
    for (var i = 0; i < a.length; i++) {
      d |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return d == 0;
  }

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
        await _applyGate();
      }
    });
    return {'id': id, 'relay': relay};
  }

  // ── relay (A6) ────────────────────────────────────────────────────────────

  /// Use the self-hosted iroh-relay at [url] instead of n0's, or n0's again
  /// for null or ''. A new relay must answer its `/ping` first, so a typo
  /// doesn't cut the phone off. A phone connected now is told, then the
  /// tunnel restarts on the new relay; a phone away and not connected
  /// learns it only at its next connection at home, over the cable, or by
  /// scanning a new code. An open pairing code is withdrawn (it names the
  /// old relay). Throws [FormatException] for a bad URL and [StateError]
  /// when the relay doesn't answer.
  Future<void> setRelay(String? url) async {
    String? next;
    if (url != null && url.trim().isNotEmpty) {
      next = p2pRelayUrl(url);
      if (next == null) {
        throw const FormatException(
          'Not a relay address: it needs https:// and a host name',
        );
      }
    }
    if (next == relay) return;
    if (next != null) await probeRelay(next);
    final connected = status()['connected'] == true;
    onRelayChanging?.call(next);
    if (connected) await Future<void>.delayed(relayHeadsUp);
    await _serial(() async {
      settings.set('p2p_relay', next);
      log?.call(
        next == null
            ? "Remote access: back on n0's public relays"
            : 'Remote access: using the relay at $next',
      );
      _endPairing();
      await _tunnel?.stop();
      _tunnel = null;
      await _applyGate();
    });
  }

  /// Checks that an iroh-relay answers at [url] (its `/ping`, which every
  /// iroh-relay serves). Throws [StateError] with the reason.
  static Future<void> probeRelay(
    String url, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final c = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await c.getUrl(p2pRelayPing(url)).timeout(timeout);
      final res = await req.close().timeout(timeout);
      await res.drain<void>().catchError((_) {});
      if (res.statusCode != 200) {
        throw StateError(
          "No relay answers at $url (its /ping said ${res.statusCode})",
        );
      }
    } on StateError {
      rethrow;
    } on TimeoutException {
      throw StateError('No relay answers at $url (timed out)');
    } on SocketException catch (e) {
      // After a wake the Mac often has no name lookups for a while: that's
      // this computer offline, not the relay down (5.3 R1).
      if (e.message.contains('host lookup')) {
        throw StateError(
          "This computer can't look up $url right now. Is it online?",
        );
      }
      throw StateError('No relay answers at $url ($e)');
    } catch (e) {
      throw StateError('No relay answers at $url ($e)');
    } finally {
      c.close(force: true);
    }
  }

  /// Unpair: no phone may reach the Mac remotely any more.
  Future<void> forget() => _serial(() async {
    if (phone == null) return;
    settings.set('p2p_phone', null);
    log?.call('Remote access: phone key removed');
    await _applyGate();
  });

  /// Make the tunnel match who may connect: the enrolled phone, and
  /// anyone pairing while a code is shown. Nothing to admit: no tunnel at
  /// all, so nothing can connect.
  Future<void> _applyGate() async {
    final lib = _lib, p = phone, port = _http?.port;
    final pairingPort = _pairingSocket?.port;
    final aside = _computerList();
    final gate = <String, Object?>{
      'allow': [?p],
      'pairing': pairingPort == null ? null : '127.0.0.1:$pairingPort',
      'deny': _denyList(),
      'aside': aside,
    };
    _gateSent = _lists();
    if (lib == null ||
        port == null ||
        (p == null && pairingPort == null && aside.isEmpty)) {
      await _tunnel?.stop();
      _tunnel = null;
      onChange?.call();
      return;
    }
    try {
      final t = _tunnel;
      if (t != null) {
        t.set(gate);
      } else {
        _tunnel = await lib.start({
          'secret': settings.get('p2p_secret'),
          'serve': '127.0.0.1:$port',
          'relay': ?relay,
          'port': udpPort,
          ...gate,
        });
        _tunnelSince = DateTime.now();
        _relayCheck = null;
        // Ends by itself when the tunnel stops.
        _tunnel!.events().listen((e) => onEvent?.call(e));
      }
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

  /// This computer's addresses worth giving its own phones (5.3 direct
  /// first): LAN and public, v4 and v6, with the tunnel's UDP port. They
  /// travel only inside the household's own link (ping, live), never to a
  /// public service, so the phone's next dial can start direct.
  List<String> get shareAddrs => [
    for (final a in (status()['share_addrs'] as List?) ?? const [])
      if (a is String && a.isNotEmpty) a,
  ];

  /// Whether the relay the phone would come through answers (A7), checked
  /// at most every [relayCheckEvery] while the paired phone isn't
  /// connected. Gives the last result: `{ok, url, at, error}`, or null.
  Map<String, Object?>? checkRelay(Map<String, Object?> s, {DateTime? now}) {
    final t = now ?? DateTime.now();
    if (phone == null || _tunnel == null || s['connected'] == true) {
      _relayCheck = null;
      return null;
    }
    final last = _relayCheck?['at'];
    final due =
        last is! int ||
        t.difference(DateTime.fromMillisecondsSinceEpoch(last)) >=
            relayCheckEvery;
    if (_checking || !due) return _relayCheck;
    final home = s['home_relay'];
    final url =
        relay ??
        (home is String && home.isNotEmpty
            ? home.replaceFirst(RegExp(r'/+$'), '')
            : null);
    if (url == null) {
      final since = _tunnelSince;
      if (since != null && t.difference(since) >= homeRelayGrace) {
        _relayCheck = {
          'ok': false,
          'url': null,
          'at': t.millisecondsSinceEpoch,
          'error':
              "This computer isn't connected to any of n0's relays. Is it "
              'online?',
        };
      }
      return _relayCheck;
    }
    _checking = true;
    final probe = debugProbe ?? probeRelay;
    // One failure is tried again a few seconds later before it counts: a
    // Mac just awake, or a moment's loss, isn't a relay down (5.3 R1).
    Future<void> twice(String url) => probe(url).catchError(
      (Object _) => Future<void>.delayed(relayRetryAfter, () => probe(url)),
    );
    unawaited(
      twice(url)
          .then<Map<String, Object?>>(
            (_) => {'ok': true, 'url': url},
            onError: (Object e) => {
              'ok': false,
              'url': url,
              'error': e is StateError ? e.message : '$e',
            },
          )
          .then((r) {
            _checking = false;
            final was = _relayCheck?['ok'];
            _relayCheck = {...r, 'at': DateTime.now().millisecondsSinceEpoch};
            if (was != r['ok'] && r['ok'] == false) {
              log?.call('Remote access: ${r['error']}');
            }
            onChange?.call();
          }),
    );
    return _relayCheck;
  }

  /// The phone came in directly from outside (5.3 R3): noted at most
  /// every ten minutes, as epoch ms in `p2p_outside_seen`.
  void _noteOutside(Map<String, Object?> s) {
    if (p2pOutsideAddr(s) == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final was = settings.get('p2p_outside_seen');
    if (was is int && now - was < 10 * 60 * 1000) return;
    settings.set('p2p_outside_seen', now);
  }

  Map<String, Object?> toJson() {
    final s = status();
    _noteOutside(s);
    return {
      'available': available,
      'id': id,
      'phone': phone,
      'running': _tunnel != null,
      'pairing': pairing,
      'relay': relay,
      'home_relay': s['home_relay'],
      'connected': s['connected'] == true,
      'path': p2pPathLabel(s),
      'error': _error ?? s['last_error'],
      'relay_check': checkRelay(s),
      'udp_port': udpPort,
      'udp_ports': s['udp_ports'],
      'port_error': s['port_error'],
      'net': s['net'],
      'portmap': s['portmap'],
      'why_relayed': p2pWhyRelayed(s),
      // Behind one address and still relayed: no router port helps.
      'kept_apart': p2pRelayed(s) == true && p2pKeptApart(s),
      'outside_seen': settings.get('p2p_outside_seen'),
      'bytes_up': s['bytes_up'],
      'bytes_down': s['bytes_down'],
    };
  }
}

class _Pairing {
  _Pairing({
    required this.secret,
    required this.text,
    required this.svg,
    required this.expires,
  });
  final String secret;
  final String text;
  final String svg;
  final DateTime expires;
  int failures = 0;
}
