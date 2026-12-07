import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'os/os.dart';

/// Who may open the control page from another device (5.0 B2).
///
/// A browser signs in once with a one-time **code**: eight letters, good
/// for five minutes and for one sign-in. Only someone who can already
/// reach this computer gets one: the page on this computer itself, `maian
/// page-link` in a shell here, or a paired phone over its link. The
/// sign-in gives the browser a **session**: a random token in an HttpOnly,
/// SameSite=Strict cookie. Only the token's SHA-256 is kept on disk, so the
/// file can't be replayed; a session unused for [idle] ends.
class PageAccess {
  PageAccess(this.file, {DateTime Function()? clock, Random? random})
    : _clock = clock ?? DateTime.now,
      _random = random ?? Random.secure() {
    _load();
  }

  final File file;
  final DateTime Function() _clock;
  final Random _random;

  static const cookieName = 'maian_page';
  static const codeLife = Duration(minutes: 5);
  static const idle = Duration(days: 30);

  /// Letters only, none that look alike (no I, O): easy to read out and
  /// type on a phone.
  static const _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ';
  static const codeLength = 8;

  /// Wrong codes tolerated in [_failWindow] before every open code is
  /// dropped: 24^8 is about 10^11, so guessing needs far more than this.
  static const _maxFailures = 20;
  static const _failWindow = Duration(minutes: 10);

  /// code → when it stops working.
  final _codes = <String, DateTime>{};
  final _failures = <DateTime>[];

  /// SHA-256 of a session token → {name, created, seen} (ISO times).
  final _sessions = <String, Map<String, Object?>>{};

  /// Goes up whenever a browser signs in or out, so the page refreshes its
  /// list.
  int rev = 0;

  /// A fresh code. At most five are open at once: a sixth drops the oldest.
  String newCode() {
    _dropExpiredCodes();
    while (_codes.length >= 5) {
      final oldest = _codes.entries.reduce(
        // Equal times: the first made (the map keeps order).
        (a, b) => b.value.isBefore(a.value) ? b : a,
      );
      _codes.remove(oldest.key);
    }
    final code = List.generate(
      codeLength,
      (_) => _alphabet[_random.nextInt(_alphabet.length)],
    ).join();
    _codes[code] = _clock().add(codeLife);
    return code;
  }

  /// [code] as typed: case, spaces and dashes don't matter.
  static String normalise(String code) =>
      code.toUpperCase().replaceAll(RegExp(r'[^A-Z]'), '');

  /// A session token for [code], or null when the code is wrong, used or
  /// too old. [name] says which browser it is (its User-Agent, shortened).
  String? redeem(String code, {String? name}) {
    _dropExpiredCodes();
    final c = normalise(code);
    if (!_codes.containsKey(c)) {
      final now = _clock();
      _failures
        ..add(now)
        ..removeWhere((t) => now.difference(t) > _failWindow);
      if (_failures.length >= _maxFailures) {
        _codes.clear();
        _failures.clear();
      }
      return null;
    }
    _codes.remove(c);
    final token = base64Url
        .encode(List.generate(32, (_) => _random.nextInt(256)))
        .replaceAll('=', '');
    final now = _clock().toUtc().toIso8601String();
    rev++;
    _sessions[_hash(token)] = {
      'name': _shortName(name),
      'created': now,
      'seen': now,
    };
    _save();
    return token;
  }

  /// Whether [token] is a live session; marks it used.
  bool check(String? token) {
    if (token == null || token.isEmpty) return false;
    final h = _hash(token);
    final s = _sessions[h];
    if (s == null) return false;
    final seen = DateTime.tryParse('${s['seen']}') ?? DateTime(0);
    final now = _clock();
    if (now.difference(seen) > idle) {
      rev++;
      _sessions.remove(h);
      _save();
      return false;
    }
    // Written at most hourly: a page polls far more often.
    if (now.difference(seen) > const Duration(hours: 1)) {
      s['seen'] = now.toUtc().toIso8601String();
      _save();
    }
    return true;
  }

  /// The session token in [cookies] (a request's), if any.
  static String? tokenIn(List<Cookie> cookies) {
    for (final c in cookies) {
      if (c.name == cookieName) return c.value;
    }
    return null;
  }

  /// The signed-in browsers, newest use first. `id` names one for
  /// [signOut]; it is a prefix of the hash, never the token.
  List<Map<String, Object?>> sessions() {
    final now = _clock();
    final out = [
      for (final e in _sessions.entries)
        if (now.difference(
              DateTime.tryParse('${e.value['seen']}') ?? DateTime(0),
            ) <=
            idle)
          {'id': e.key.substring(0, 12), ...e.value},
    ];
    out.sort((a, b) => '${b['seen']}'.compareTo('${a['seen']}'));
    return out;
  }

  void signOut(String id) {
    if (id.length < 12) return;
    rev++;
    _sessions.removeWhere((h, _) => h.startsWith(id));
    _save();
  }

  void signOutAll() {
    rev++;
    _sessions.clear();
    _save();
  }

  /// The [sessions] id of [token]'s session.
  static String? idOf(String? token) =>
      token == null || token.isEmpty ? null : _hash(token).substring(0, 12);

  void _dropExpiredCodes() {
    final now = _clock();
    _codes.removeWhere((_, until) => now.isAfter(until));
  }

  static String _hash(String token) =>
      sha256.convert(utf8.encode(token)).toString();

  /// "Firefox on Linux" from a User-Agent; the raw text is not kept.
  static String _shortName(String? ua) {
    if (ua == null || ua.isEmpty) return 'A browser';
    final browser = ua.contains('Firefox/')
        ? 'Firefox'
        : ua.contains('Edg/')
        ? 'Edge'
        : ua.contains('Chrome/')
        ? 'Chrome'
        : ua.contains('Safari/')
        ? 'Safari'
        : 'A browser';
    final system = ua.contains('Android')
        ? 'Android'
        : ua.contains('iPhone') || ua.contains('iPad')
        ? 'iOS'
        : ua.contains('Mac OS X')
        ? 'macOS'
        : ua.contains('Windows')
        ? 'Windows'
        : ua.contains('Linux')
        ? 'Linux'
        : null;
    return system == null ? browser : '$browser on $system';
  }

  void _load() {
    try {
      final j = jsonDecode(file.readAsStringSync());
      if (j is Map) {
        for (final e in j.entries) {
          if (e.value is Map) {
            _sessions['${e.key}'] = Map<String, Object?>.from(e.value as Map);
          }
        }
      }
    } catch (_) {}
  }

  void _save() {
    try {
      file.parent.createSync(recursive: true);
      if (!file.existsSync()) {
        // Private before anything goes in.
        file.writeAsStringSync('{}');
        HostOs.current.restrictToOwner(file);
      }
      file.writeAsStringSync(jsonEncode(_sessions));
    } catch (_) {}
  }
}
