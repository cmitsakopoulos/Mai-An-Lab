import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'os/os.dart';

/// The other music apps that may play the library over Subsonic.
///
/// Each app gets a password of its own, made here and never chosen, so one
/// can be cut off without the rest and nobody types one they use elsewhere.
/// It only opens what [Subsonic] answers: listening, never this computer's
/// page or a device's link. Subsonic apps sign in with `md5(password+salt)`,
/// so unlike every other key here the password itself has to be kept: in a
/// file only this user can read.
class MusicApps {
  MusicApps(this.file, {DateTime Function()? clock, Random? random})
    : _clock = clock ?? DateTime.now,
      _random = random ?? Random.secure() {
    _load();
  }

  final File file;
  final DateTime Function() _clock;
  final Random _random;

  /// The user name shown to type. Any is taken: the password says who it is.
  static const user = 'maian';

  /// Easy to read out and type on a phone: none that look alike.
  static const _alphabet = 'abcdefghjkmnpqrstuvwxyz';
  static const passwordLength = 16;
  static const _max = 50;

  final _apps = <Map<String, Object?>>[];

  /// Goes up when an app is added, removed or heard from anew.
  int rev = 0;

  /// The apps, as the page shows them: no passwords.
  List<Map<String, Object?>> list() => [
    for (final a in _apps)
      {
        for (final k in const ['id', 'name', 'client', 'created', 'seen'])
          k: ?a[k],
      },
  ];

  /// A new app called [name], with its password: the only time it is shown.
  ({String id, String password}) add(String name) {
    final n = name.trim();
    if (n.isEmpty) throw const FormatException('Give the app a name');
    if (n.length > 60) throw const FormatException('The name is too long');
    if (_apps.length >= _max) {
      throw const FormatException('Remove an app first');
    }
    final id = _pick('0123456789abcdef', 12);
    final password = _pick(_alphabet, passwordLength);
    _apps.add({'id': id, 'name': n, 'password': password, 'created': _now()});
    _changed();
    return (id: id, password: password);
  }

  bool remove(String id) {
    final had = _apps.length;
    _apps.removeWhere((a) => a['id'] == id);
    if (_apps.length == had) return false;
    _changed();
    return true;
  }

  /// The app whose password is [password], as typed or `enc:`-hex.
  Map<String, Object?>? byPassword(String password) {
    var p = password;
    if (p.startsWith('enc:')) {
      try {
        final h = p.substring(4);
        p = utf8.decode([
          for (var i = 0; i + 1 < h.length; i += 2)
            int.parse(h.substring(i, i + 2), radix: 16),
        ]);
      } on FormatException {
        return null;
      }
    }
    return _find((mine) => _same(mine, p));
  }

  /// The app that made [token] from its password and [salt].
  Map<String, Object?>? byToken(String token, String salt) {
    final t = token.toLowerCase();
    return _find(
      (mine) => _same(md5.convert(utf8.encode('$mine$salt')).toString(), t),
    );
  }

  Map<String, Object?>? _find(bool Function(String password) ok) {
    for (final a in _apps) {
      if (ok('${a['password']}')) return a;
    }
    return null;
  }

  /// [app] asked for something, calling itself [client].
  void heard(Map<String, Object?> app, String? client) {
    final c = client == null || client.trim().isEmpty
        ? null
        : client.trim().substring(0, min(40, client.trim().length));
    final last = DateTime.tryParse('${app['seen']}');
    final fresh =
        last != null && _clock().difference(last) < const Duration(hours: 1);
    if (fresh && (c == null || c == app['client'])) return;
    app['seen'] = _now();
    if (c != null) app['client'] = c;
    _changed();
  }

  String _now() => _clock().toUtc().toIso8601String();

  String _pick(String from, int n) =>
      List.generate(n, (_) => from[_random.nextInt(from.length)]).join();

  /// Equal, in a time that doesn't say how far they agree.
  static bool _same(String a, String b) {
    if (a.length != b.length) return false;
    var d = 0;
    for (var i = 0; i < a.length; i++) {
      d |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return d == 0;
  }

  void _changed() {
    rev++;
    file.parent.createSync(recursive: true);
    if (!file.existsSync()) {
      // Private before anything goes in.
      file.writeAsStringSync('[]');
      HostOs.current.restrictToOwner(file);
    }
    file.writeAsStringSync(jsonEncode(_apps));
  }

  void _load() {
    try {
      for (final a in jsonDecode(file.readAsStringSync()) as List) {
        if (a is Map && a['password'] is String) {
          _apps.add(Map<String, Object?>.from(a));
        }
      }
    } catch (_) {}
  }
}

/// Whether [a] is on a home network, a VPN of one's own, or this computer:
/// Subsonic isn't encrypted, so it is never answered from the internet.
bool isNearAddress(InternetAddress a) {
  if (a.isLoopback || a.isLinkLocal) return true;
  var b = a.rawAddress;
  if (b.length == 16) {
    final mapped =
        b.take(10).every((x) => x == 0) && b[10] == 255 && b[11] == 255;
    if (!mapped) return b[0] & 0xfe == 0xfc;
    b = b.sublist(12);
    if (b[0] == 127) return true;
  }
  return b[0] == 10 ||
      (b[0] == 172 && b[1] >= 16 && b[1] < 32) ||
      (b[0] == 192 && b[1] == 168) ||
      (b[0] == 169 && b[1] == 254) ||
      (b[0] == 100 && b[1] >= 64 && b[1] < 128);
}
