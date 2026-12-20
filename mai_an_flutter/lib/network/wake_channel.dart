import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Wake-ups (PLAN_5.1_NETWORK.md, N3): how a computer in the household
/// reaches this phone while it sleeps, with no connection of the app's own.
///
/// The phone registers with Mai An's wake gateway (wake_gateway/), which
/// gives it the Firebase options to start with and, for its Firebase
/// token, a *wake ticket*: the token sealed so only the gateway can open
/// it. The ticket goes to the computers this phone is paired with, and
/// nowhere else; one that needs the phone posts it to the gateway, which
/// has Firebase send an empty "wake up". The phone then opens its link,
/// takes what waits for it, and sleeps again. No song, file or catalogue
/// data goes through Google: only that this phone was woken, and when.
///
/// [WakeChannel] is the one seam: Firebase is its first way in; UnifiedPush
/// may be another, without touching the rest.

/// The wake gateway Mai An uses unless the setting `wake_gateway` names
/// another (wake_gateway/ in this repo, deployed to Cloudflare). Empty means
/// nothing registers, and the phone is simply not wakeable.
const kWakeGateway = 'https://maian-wake.maian-wake-gateway.workers.dev';

/// The phone's side of Firebase (Wake.kt).
abstract interface class WakePlatform {
  /// Starts Firebase with [options]; this phone's token, or null.
  Future<String?> setup(Map<String, Object?> options);

  /// `{woken: bool, at: epoch ms}`: whether this start is a wake.
  Future<Map<String, Object?>> state();

  /// What the wake's card shows ([WakeSession.card]): its state
  /// (reaching, connected, busy), title, text and, when busy, the job.
  Future<void> status(Map<String, Object?> card);

  /// The work after a wake is done: the card goes, leaving [summary]
  /// ("Studio Mac was connected for 4 min") for a few seconds.
  Future<void> done({String summary = ''});

  /// Still working: the wake's own time limit starts again (it ends
  /// itself a few minutes after the last of these, should Dart stop).
  Future<void> keep();

  set onWoken(void Function()? f);
  set onToken(void Function(String token)? f);

  /// The card's Disconnect button.
  set onDisconnect(void Function()? f);
}

class AndroidWake implements WakePlatform {
  AndroidWake() {
    _ch.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'woken':
          _onWoken?.call();
        case 'token':
          if (call.arguments case final String t) _onToken?.call(t);
        case 'disconnect':
          _onDisconnect?.call();
      }
    });
  }

  static const _ch = MethodChannel('mai_an/wake');
  void Function()? _onWoken;
  void Function(String)? _onToken;
  void Function()? _onDisconnect;

  @override
  set onDisconnect(void Function()? f) => _onDisconnect = f;
  @override
  set onWoken(void Function()? f) => _onWoken = f;
  @override
  set onToken(void Function(String)? f) => _onToken = f;
  @override
  Future<String?> setup(Map<String, Object?> options) =>
      _ch.invokeMethod<String>('setup', options);
  @override
  Future<Map<String, Object?>> state() async {
    final v = await _ch.invokeMethod<Object?>('state');
    return v is Map ? v.map((k, v) => MapEntry('$k', v)) : const {};
  }

  @override
  Future<void> status(Map<String, Object?> card) =>
      _ch.invokeMethod<void>('status', card);
  @override
  Future<void> done({String summary = ''}) =>
      _ch.invokeMethod<void>('done', summary);

  @override
  Future<void> keep() => _ch.invokeMethod<void>('keep');
}

/// JSON over HTTPS to the gateway: (status, reply). Faked in tests.
typedef GatewayCall =
    Future<(int, Map<String, Object?>)> Function(
      String method,
      Uri url, [
      Map<String, Object?>? body,
    ]);

/// What a wake channel gives the rest of the app.
abstract interface class WakeChannel implements Listenable {
  /// This phone's ticket and the gateway it is for, once registered.
  String? get ticket;
  String? get gateway;

  /// This start of the app is a wake (until [finish]).
  bool get woken;

  /// Registers (again when the token changed); whether there is a ticket.
  Future<bool> register();

  /// Gives the ticket to the computer [computer] names, once per ticket,
  /// through [post] (false: that computer can't wake phones).
  Future<void> offerTo(
    String computer,
    Future<bool> Function(String? ticket, String? gateway) post,
  );

  /// Shows what the wake is doing on its card ([WakePlatform.status]).
  void say(Map<String, Object?> card);

  /// Still in use: the wake goes on.
  void keep();

  /// The work after a wake is done; [summary] stays a few seconds.
  Future<void> finish({String summary = ''});

  /// The card's Disconnect button was tapped.
  set onDisconnect(void Function()? f);
}

class FirebaseWake extends ChangeNotifier implements WakeChannel {
  FirebaseWake(
    this._platform, {
    required Object? Function(String key) pref,
    required Future<void> Function(String key, Object? value) savePref,
    GatewayCall? call,
    String defaultGateway = kWakeGateway,
  }) : _pref = pref,
       _savePref = savePref,
       _call = call ?? _https,
       _default = defaultGateway {
    _platform.onWoken = _onWoken;
    _platform.onToken = (_) => unawaited(register(force: true));
  }

  @override
  set onDisconnect(void Function()? f) => _platform.onDisconnect = f;

  final WakePlatform _platform;
  final Object? Function(String) _pref;
  final Future<void> Function(String, Object?) _savePref;
  final GatewayCall _call;
  final String _default;

  /// Called on a wake, whether at start ([init]) or while running.
  void Function()? onWoken;

  @override
  bool woken = false;
  String _said = '';

  @override
  String? get ticket {
    final t = _pref('wake_ticket');
    return t is String && t.isNotEmpty ? t : null;
  }

  @override
  String? get gateway {
    final g = _pref('wake_gateway');
    final s = g is String && g.trim().isNotEmpty ? g.trim() : _default;
    if (s.isEmpty) return null;
    return s.endsWith('/') ? s : '$s/';
  }

  /// Whether this start is a wake; then registers in the background.
  Future<void> init() async {
    try {
      final s = await _platform.state();
      if (s['woken'] == true) _onWoken();
    } catch (e) {
      debugPrint('wake state: $e');
    }
    unawaited(register());
  }

  void _onWoken() {
    woken = true;
    notifyListeners();
    onWoken?.call();
  }

  bool _registering = false;

  @override
  Future<bool> register({bool force = false}) async {
    final g = gateway;
    if (g == null || _registering) return ticket != null;
    _registering = true;
    try {
      final base = Uri.parse(g);
      final (cs, config) = await _call('GET', base.resolve('config'));
      if (cs != 200 || '${config['appId'] ?? ''}'.isEmpty) return false;
      final token = await _platform.setup(config);
      if (token == null || token.isEmpty) return false;
      final tokenHash = sha256.convert(utf8.encode(token)).toString();
      if (!force &&
          ticket != null &&
          _pref('wake_token_hash') == tokenHash &&
          _pref('wake_ticket_gateway') == g) {
        return true;
      }
      final (rs, reply) = await _call('POST', base.resolve('register'), {
        'token': token,
      });
      final t = reply['ticket'];
      if (rs != 200 || t is! String || t.isEmpty) return false;
      await _savePref('wake_ticket', t);
      await _savePref('wake_token_hash', tokenHash);
      await _savePref('wake_ticket_gateway', g);
      // A new ticket: every computer is told again.
      await _savePref('wake_offered', const <String>[]);
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('wake register: $e');
      return false;
    } finally {
      _registering = false;
    }
  }

  @override
  Future<void> offerTo(
    String computer,
    Future<bool> Function(String? ticket, String? gateway) post,
  ) async {
    final t = ticket;
    if (t == null) return;
    final mark = sha256.convert(utf8.encode('$computer|$t')).toString();
    final was = _pref('wake_offered');
    final offered = [if (was is List) ...was.map((e) => '$e')];
    if (offered.contains(mark) || !_offering.add(mark)) return;
    try {
      final ok = await post(t, _pref('wake_ticket_gateway') as String?);
      // An older computer: asked again after an update, not every minute.
      offered.add(mark);
      if (offered.length > 20) offered.removeRange(0, offered.length - 20);
      await _savePref('wake_offered', offered);
      if (!ok) debugPrint('wake: $computer can not wake phones yet');
    } catch (e) {
      debugPrint('wake offer: $e');
    } finally {
      _offering.remove(mark);
    }
  }

  final _offering = <String>{};

  @override
  void say(Map<String, Object?> card) {
    final key = jsonEncode(card);
    if (!woken || key == _said) return;
    _said = key;
    unawaited(_platform.status(card).catchError((_) {}));
  }

  @override
  void keep() {
    if (woken) unawaited(_platform.keep().catchError((_) {}));
  }

  @override
  Future<void> finish({String summary = ''}) async {
    if (!woken) return;
    woken = false;
    _said = '';
    notifyListeners();
    try {
      await _platform.done(summary: summary);
    } catch (_) {}
  }

  static Future<(int, Map<String, Object?>)> _https(
    String method,
    Uri url, [
    Map<String, Object?>? body,
  ]) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await c.openUrl(method, url);
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      final resp = await req.close().timeout(const Duration(seconds: 20));
      final text = await resp.transform(utf8.decoder).join();
      Map<String, Object?> j = const {};
      try {
        final v = jsonDecode(text);
        if (v is Map) j = v.map((k, v) => MapEntry('$k', v));
      } catch (_) {}
      return (resp.statusCode, j);
    } finally {
      c.close(force: true);
    }
  }
}
