import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

/// Native identity storage on Android (Keystore) and iOS (Keychain).
///
/// On iOS the default slot is the remote link's pairing identity; the
/// household key and the friend identity use [MobileSecretVault.household]
/// and [MobileSecretVault.friend] so sealing one never replaces another.
class MobileSecretVault implements SecretVault {
  const MobileSecretVault({
    MethodChannel channel = const MethodChannel('mai_an/app'),
  }) : _ch = channel,
       _slot = 'Secret';
  const MobileSecretVault.household()
    : _ch = const MethodChannel('mai_an/app'),
      _slot = 'Household';
  const MobileSecretVault.friend()
    : _ch = const MethodChannel('mai_an/app'),
      _slot = 'Friend';

  /// iOS: provider logins, in their own Keychain item (AppDelegate).
  const MobileSecretVault.providers()
    : _ch = const MethodChannel('mai_an/provider_vault'),
      _slot = 'Secret';

  final MethodChannel _ch;
  final String _slot;

  @override
  Future<String> seal(String plain) async =>
      (await _ch.invokeMethod<String>('seal$_slot', plain))!;
  @override
  Future<String?> open(String sealed) =>
      _ch.invokeMethod<String>('open$_slot', sealed);
}

class RemoteLink extends ChangeNotifier {
  RemoteLink({
    required this.lib,
    required Object? Function(String) pref,
    required Future<void> Function(String, Object?) savePref,
    this.vault,
    this.requireSecureStorage = false,
    Future<void> Function(String url)? relayProbe,
    DateTime Function()? clock,
  }) : _pref = pref,
       _savePref = savePref,
       _relayProbe = relayProbe ?? probeRelay,
       _now = clock ?? DateTime.now;

  /// Where the key is sealed; null keeps it as plain prefs (tests, desktop).
  final SecretVault? vault;
  final bool requireSecureStorage;
  String? _cached;
  Future<String>? _loadingSecret;

  /// Null where the library isn't packaged (desktop, tests): then this
  /// does nothing.
  final P2pLib? lib;
  final Object? Function(String) _pref;
  final Future<void> Function(String, Object?) _savePref;

  P2pTunnel? _tunnel;
  StreamSubscription<Map<String, Object?>>? _events;

  /// The tunnel's path events as they happen (5.1 N1; see
  /// [P2pTunnel.events]).
  void Function(Map<String, Object?> event)? onEvent;

  /// The OS says the network changed: iroh re-checks its paths now.
  Future<void> networkChanged() async => _tunnel?.networkChanged();
  Future<P2pTunnel?>? _starting;
  int _gen = 0;
  String? lastError;

  final Future<void> Function(String url) _relayProbe;
  final DateTime Function() _now;
  DateTime? _since;

  /// The last relay check (A7): `{ok, url, at, error}`, or null.
  Map<String, Object?>? relayCheck;
  bool _checking = false;

  /// While the tunnel can't reach the Mac, the relay is checked this
  /// often, the first time after [relayCheckAfter].
  static const relayCheckEvery = Duration(minutes: 1);
  static const relayCheckAfter = Duration(seconds: 15);

  /// n0's relays: how long without a home relay counts as none reachable.
  static const homeRelayGrace = Duration(seconds: 30);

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
          ? "Remote link: the computer is on n0's relays"
          : 'Remote link: the computer uses the relay at $next',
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

  /// 5.3 direct first: each computer's own addresses (LAN and public, v4
  /// and v6, with its tunnel port), as it last reported them over the link:
  /// `{"<p2p id>": {"addrs": ["ip:port", …], "at": ms}}`. Every dial carries
  /// them, so the first packet can go straight to the computer and the
  /// relay is only the fallback. Kept on this phone alone, never sent
  /// anywhere public.
  static const addrsPref = 'p2p_addrs';

  /// At most this many addresses per computer.
  static const maxAddrs = 16;

  Map<String, Object?> _addrBook() {
    final v = _pref(addrsPref);
    if (v is! String || v.isEmpty) return {};
    try {
      final m = jsonDecode(v);
      return m is Map<String, Object?> ? m : {};
    } catch (_) {
      return {};
    }
  }

  /// The addresses known for the computer [mac] (default: the one dialled).
  List<String> knownAddrs([String? mac]) {
    final id = mac ?? macId;
    if (id == null) return const [];
    final e = _addrBook()[id];
    final list = e is Map ? e['addrs'] : null;
    return [
      for (final a in list is List ? list : const [])
        if (a is String && p2pAddr(a) != null) a,
    ];
  }

  /// Computer [mac] says its addresses are [addrs] (from its ping or the
  /// live link). Stored for its next dial; a running tunnel to it learns
  /// them at once. Anything that isn't an "ip:port" is dropped.
  Future<void> useAddrs(Object? mac, Object? addrs) async {
    if (!available || mac is! String || mac.isEmpty || addrs is! List) return;
    final clean = <String>[];
    for (final a in addrs) {
      final n = a is String ? p2pAddr(a) : null;
      if (n != null && !clean.contains(n)) clean.add(n);
      if (clean.length >= maxAddrs) break;
    }
    final before = knownAddrs(mac);
    if (listEquals(before, clean)) return;
    final book = _addrBook()
      ..[mac] = {'addrs': clean, 'at': _now().millisecondsSinceEpoch};
    // Computers this phone no longer pairs with fall out after a while.
    _prune(book);
    await _savePref(addrsPref, jsonEncode(book));
    if (mac == macId) {
      try {
        _tunnel?.setKnown(clean);
      } on P2pError catch (e) {
        debugPrint('Remote link: set addresses: $e');
      }
    }
  }

  /// The addresses in a computer's ping (`p2p.addrs`, 5.3), and what its
  /// network lets through.
  Future<void> addrsFromPing(Map<String, Object?> ping) async {
    final p = ping['p2p'];
    if (p is! Map || !p.containsKey('addrs')) return;
    useReach(p['reach']);
    await useAddrs(p['id'], p['addrs']);
  }

  /// What the computer's network lets through (`p2pReach`: facts, no
  /// address), for the status line (5.3 direct first). Null until it
  /// says; kept for this run only.
  Map<String, Object?>? macReach;

  void useReach(Object? r) {
    if (r is Map) macReach = Map.of(r).cast();
  }

  /// Keeps the book small: entries older than 90 days go, newest 8 stay.
  void _prune(Map<String, Object?> book) {
    final now = _now().millisecondsSinceEpoch;
    const keep = 8, maxAge = Duration(days: 90);
    int at(Object? e) => e is Map && e['at'] is int ? e['at'] as int : 0;
    book.removeWhere((_, e) => now - at(e) > maxAge.inMilliseconds);
    if (book.length > keep) {
      final ids = book.keys.toList()
        ..sort((a, b) => at(book[b]).compareTo(at(book[a])));
      for (final id in ids.skip(keep)) {
        book.remove(id);
      }
    }
  }

  String? get myId {
    final v = _pref('companion_p2p_id');
    return v is String && v.isNotEmpty ? v : null;
  }

  bool get enrolled => available && macId != null;

  /// The tunnel's loopback port while it runs.
  int? get port => _tunnel?.localPort;

  /// Whether the tunnel is running or starting.
  bool get active => _tunnel != null || _starting != null;

  /// The tunnel's state (see maian_p2p `Tunnel::status`), or empty.
  Map<String, Object?> status() => _tunnel?.status() ?? const {};

  /// The computer the tunnel is connected to (its key), or null.
  String? get peer {
    final p = status()['peer'];
    return p is String && p.isNotEmpty ? p : null;
  }

  /// The other computers to dial along with [macId], best first: the first
  /// to answer is the one the tunnel stays with ([peer]). Set by the sync
  /// manager.
  List<String> Function()? alsoDial;
  static const maxAlso = 3;

  /// How many computers the running tunnel dials at once; null when it
  /// isn't running, or its library dials only one.
  int? get dialsAtOnce => (status()['dials'] as num?)?.toInt();

  /// "direct · 4 ms", "relayed · 80 ms", "connecting", or null when the
  /// tunnel isn't running.
  String? get pathLabel {
    if (_tunnel == null) return null;
    return p2pPathLabel(status()) ?? 'connecting';
  }

  /// Whether direct paths worked, per network (5.3 R2).
  static const historyPref = 'p2p_paths_seen';
  PathHistory get history => PathHistory.parse(_pref(historyPref));

  /// Notes the path in use in [history]; [kind] names the network
  /// ("Wi-Fi", "mobile data") when known.
  Future<void> notePath({String? kind}) async {
    if (_tunnel == null) return;
    final next = history.note(status(), kind: kind, now: _now());
    if (next != null) await _savePref(historyPref, next.encode());
  }

  /// What the history says while relayed, or null.
  String? get historyLine => _tunnel == null ? null : history.line(status());

  /// This phone's iroh secret key: sealed by [vault] when there is one (a
  /// plain one from before is sealed and wiped on first use). A sealed key
  /// that no longer opens makes a new identity: the Mac learns it again at
  /// the next enroll or QR pairing.
  Future<String> _secret() async {
    if (_cached case final c? when myId != null) return c;
    final pending = _loadingSecret ??= _loadSecret();
    try {
      return await pending;
    } finally {
      if (identical(_loadingSecret, pending)) _loadingSecret = null;
    }
  }

  Future<String> _loadSecret() async {
    final v = vault;
    if (requireSecureStorage && v == null) {
      throw P2pError('Secure identity storage is unavailable.');
    }
    String? newId;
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
      newId = k['id']! as String;
    }
    if (!fromSealed) {
      if (v != null) {
        try {
          await _savePref('companion_p2p_secret_sealed', await v.seal(s));
          await _savePref('companion_p2p_secret', '');
        } catch (e) {
          if (requireSecureStorage) {
            throw P2pError(
              'Could not save the remote identity in secure storage.',
            );
          }
          debugPrint('Remote link: Keystore unavailable ($e); key kept plain');
          await _savePref('companion_p2p_secret', s);
        }
      } else {
        await _savePref('companion_p2p_secret', s);
      }
    }
    if (newId != null) await _savePref('companion_p2p_id', newId);
    return _cached = s;
  }

  /// The computers that turned this phone away [refusals] times in a row:
  /// they no longer know it (unpaired or forgotten there). Not dialled
  /// again until [askAgain], pairing, or the app's next start: iroh would
  /// knock every 30 s for as long as the phone is on.
  final _refused = <String>{};
  final _refusals = <String, int>{};
  static const refusals = 3;

  bool refusedBy(String mac) => _refused.contains(mac);

  /// Whether the computer this phone dials turned it away.
  bool get refused => macId != null && refusedBy(macId!);

  /// One of the tunnel's events: true when the computer just turned the
  /// phone away for good. A single refusal can be the computer starting.
  bool refusal(Map<String, Object?> e) {
    final mac = e['peer'] is String ? e['peer']! as String : macId;
    if (e['kind'] != 'conn.down' || mac == null || _pairing) return false;
    if (!'${e['why'] ?? ''}'.contains('not paired')) return false;
    final n = _refusals[mac] = (_refusals[mac] ?? 0) + 1;
    if (n < refusals) return false;
    _refusals.remove(mac);
    turnedAwayBy = mac;
    return _refused.add(mac);
  }

  /// The last computer [refusal] gave up on.
  String? turnedAwayBy;

  /// The computer answered over the tunnel: it knows this phone.
  void accepted() {
    _refusals.clear();
    _refused.remove(macId);
  }

  /// The user is looking, or a computer asked for this phone: try them all.
  void askAgain() {
    _refusals.clear();
    _refused.clear();
  }

  bool _pairing = false;

  /// Called on every connection that isn't the tunnel itself: enroll with
  /// a Mac that offers the remote link and doesn't hold this phone's key.
  Future<void> enrollIfNeeded(
    CompanionClient c,
    Map<String, Object?> ping,
  ) async {
    final p = ping['p2p'];
    if (!available || p is! Map) return;
    try {
      await _secret();
      final me = myId;
      if (p['phone'] == me && p['id'] == macId && macId != null) {
        accepted();
        return;
      }
      final r = await c.p2pEnroll(me!);
      final mac = r['id'];
      if (mac is! String || mac.isEmpty) return;
      final changed = mac != macId;
      await _savePref('companion_p2p_mac', mac);
      accepted();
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

  /// Enrolls with a computer this phone isn't on (5.3 H2), so that it can be
  /// reached from anywhere later: its id, or null. The one dialled now stays,
  /// and a computer that serves another phone keeps that one.
  Future<String?> enrollAt(CompanionClient c, Map<String, Object?> ping) async {
    final p = ping['p2p'];
    if (!available || p is! Map) return null;
    try {
      await _secret();
      if (p['phone'] == myId) return p['id'] as String?;
      if (p['phone'] != null) return null;
      return (await c.p2pEnroll(myId!))['id'] as String?;
    } catch (e) {
      debugPrint('Remote link: enroll failed: $e');
      return null;
    }
  }

  /// Pair with the Mac whose code was scanned: on success it is the Mac
  /// this phone dials, and the reply carries `token` and `server_name`.
  /// Throws [P2pError] with a message for the user.
  Future<Map<String, Object?>> pair(
    P2pPairCode code, {
    required String deviceName,
    String? device,
  }) async {
    if (!available) {
      throw P2pError("This phone can't use the remote link.");
    }
    final prev = macId, prevRelay = relay;
    await stop();
    await _savePref('companion_p2p_mac', code.id);
    await _savePref('companion_p2p_relay', code.relay ?? '');
    _pairing = true;
    final was = _refused.remove(code.id);
    try {
      final port = await ensureRunning();
      if (port == null) {
        throw P2pError(lastError ?? "Couldn't start the remote link.");
      }
      final r = await p2pPair(
        port,
        secret: code.secret,
        deviceName: deviceName,
        device: device,
      );
      lastError = null;
      debugPrint('Remote link: paired with ${code.id.substring(0, 10)}…');
      notifyListeners();
      return r;
    } catch (e) {
      await stop();
      await _savePref('companion_p2p_mac', prev ?? '');
      await _savePref('companion_p2p_relay', prevRelay ?? '');
      if (was) _refused.add(code.id);
      rethrow;
    } finally {
      _pairing = false;
    }
  }

  /// Starts the tunnel if enrolled (no-op while it runs); its port, or null.
  Future<int?> ensureRunning() async {
    if (!enrolled || refused) return null;
    if (_tunnel case final t?) return t.localPort;
    final f = _starting ??= _start();
    try {
      final t = await f;
      return t?.localPort;
    } finally {
      if (identical(_starting, f)) _starting = null;
    }
  }

  /// Once per Dart engine: tunnels a previous engine in this process left
  /// running (Android destroys and restarts engines, the process and the
  /// library stay) hold this key, and would fight this one at the relay.
  static bool _swept = false;

  Future<P2pTunnel?> _start() async {
    final gen = _gen;
    try {
      if (!_swept) {
        _swept = true;
        final n = await lib!.stopAll();
        if (n > 0) debugPrint('Remote link: stopped $n left-over tunnel(s)');
      }
      final secret = await _secret();
      if (gen != _gen) return null;
      final t = await lib!.start({
        'secret': secret,
        'dial': macId,
        'listen': '127.0.0.1:0',
        'relay': ?relay,
        // 5.3 direct first: dial the computer where it last said it is.
        'addrs': knownAddrs(),
        // A code scanned to pair is one computer's. An older library
        // ignores this and dials the first alone.
        if (!_pairing)
          'also': [
            for (final id in (alsoDial?.call() ?? const []).take(maxAlso))
              {'id': id, 'addrs': knownAddrs(id)},
          ],
      });
      if (gen != _gen) {
        // stop() was called while starting: tear it down rather than leak it.
        await t.stop();
        return null;
      }
      _tunnel = t;
      _refusals.clear();
      _events = t.events().listen((e) {
        if (!identical(_tunnel, t)) return;
        onEvent?.call(e);
        if (e['kind'] != 'path.open') notifyListeners();
      });
      _since = _now();
      relayCheck = null;
      lastError = null;
      notifyListeners();
      return t;
    } on PlatformException catch (e) {
      lastError = e.message ?? e.code;
      return null;
    } on P2pError catch (e) {
      lastError = e.message;
      debugPrint('Remote link: $e');
      return null;
    }
  }

  /// A cable alone carries nothing on an iPhone: Personal Hotspot does.
  static bool get _iphone => defaultTargetPlatform == TargetPlatform.iOS;

  static String get notKnown =>
      "The computer doesn't know this phone any more. Connect at home or "
      '${_iphone ? "with the computer on this phone's Personal Hotspot" : 'over the cable'}, '
      'or scan its QR code, to pair again.';

  /// Why the tunnel doesn't reach the Mac (A7), for Companion & Sync; null
  /// while it's connected, not running, or still trying for the first time.
  String? get trouble {
    if (refused) return notKnown;
    if (_tunnel == null) return null;
    final s = status();
    if (s['connected'] == true) return null;
    final err = '${s['last_error'] ?? ''}';
    if (err.contains('not paired')) return notKnown;
    final c = relayCheck;
    if (c != null && c['ok'] == false) return '${c['error']}';
    if (err.isEmpty) return null;
    return "The computer doesn't answer. It may be asleep or offline, or Mai An "
        "Companion isn't running on it.";
  }

  /// Checks the relay the tunnel goes through, at most every
  /// [relayCheckEvery], while it can't reach the Mac. The probe loop calls
  /// it.
  Future<void> maybeCheckRelay() async {
    final since = _since;
    if (_tunnel == null || since == null || _checking) return;
    final s = status();
    final now = _now();
    if (s['connected'] == true) {
      relayCheck = null;
      return;
    }
    if (now.difference(since) < relayCheckAfter) return;
    final last = relayCheck?['at'];
    if (last is int &&
        now.difference(DateTime.fromMillisecondsSinceEpoch(last)) <
            relayCheckEvery) {
      return;
    }
    final home = s['home_relay'];
    final url =
        relay ??
        (home is String && home.isNotEmpty
            ? home.replaceFirst(RegExp(r'/+$'), '')
            : null);
    Map<String, Object?> r;
    if (url == null) {
      if (now.difference(since) < homeRelayGrace) return;
      r = {
        'ok': false,
        'error': "This phone can't reach n0's relays. Is it online?",
      };
    } else {
      _checking = true;
      try {
        await _relayProbe(url);
        r = {'ok': true, 'url': url};
      } catch (e) {
        r = {
          'ok': false,
          'url': url,
          'error':
              "The relay at $url doesn't answer, so the computer can't be reached "
              'from away. Wi-Fi at home and '
              '${_iphone ? "the computer on this phone's Personal Hotspot" : 'the cable'} '
              'still work.',
        };
        debugPrint('Remote link: relay check failed: $e');
      } finally {
        _checking = false;
      }
    }
    final changed = relayCheck?['ok'] != r['ok'];
    relayCheck = {...r, 'at': _now().millisecondsSinceEpoch};
    if (changed) notifyListeners();
  }

  /// Whether an iroh-relay answers at [url] (its `/ping`). Throws when not.
  static Future<void> probeRelay(String url) async {
    const t = Duration(seconds: 8);
    final c = HttpClient()..connectionTimeout = t;
    try {
      final req = await c.getUrl(p2pRelayPing(url)).timeout(t);
      final res = await req.close().timeout(t);
      await res.drain<void>().catchError((_) {});
      if (res.statusCode != 200) throw HttpException('${res.statusCode}');
    } finally {
      c.close(force: true);
    }
  }

  /// Ends the tunnel: the phone stops being reachable from afar.
  Future<void> stop() async {
    _gen++;
    final t = _tunnel;
    _tunnel = null;
    _since = null;
    relayCheck = null;
    unawaited(_events?.cancel());
    _events = null;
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
