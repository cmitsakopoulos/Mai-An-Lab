/// One set of Soulseek logins for the household (5.2 H):
/// entered once on any phone or Companion, the same on every one.
///
/// Each login is a cell in the catalogue's sync log (entity
/// `household_login`, key = the source), so it travels with every sync
/// round, through any device, and the newest change wins like any other
/// catalogue change. The cell holds the login sealed with AES-256-GCM under
/// the **household key**, which phones and the computers that can check
/// their VPN hold (a server too since 5.3); any other only relays the
/// cells. Backups, exports and state bundles carry only the sealed text.
///
/// The key passes between two devices when they connect
/// (`POST /api/v1/household-key`), wrapped under the token they paired
/// with. When two keys meet, both keep the older ([HouseholdKey.keep]) and
/// re-seal what they can read ([HouseholdLogins.reseal]), so a household
/// that grew from two halves ends up with one key.
library;

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:sqlite3/sqlite3.dart';

import 'provider_credentials.dart';
import 'src/catalogue.dart';
import 'src/sync.dart' show SyncEngine;

final _aes = DartAesGcm.with256bits();

List<int> _seal(List<int> key, List<int> plain, String aad) => _aes
    .encryptSync(
      plain,
      secretKeyData: SecretKeyData(key),
      aad: utf8.encode(aad),
    )
    .concatenation();

List<int>? _open(List<int> key, List<int> sealed, String aad) {
  try {
    final box = SecretBox.fromConcatenation(
      sealed,
      nonceLength: _aes.nonceLength,
      macLength: _aes.macAlgorithm.macLength,
    );
    return _aes.decryptSync(
      box,
      secretKeyData: SecretKeyData(key),
      aad: utf8.encode(aad),
    );
  } catch (_) {
    return null;
  }
}

/// The key the household's logins are sealed with.
class HouseholdKey {
  HouseholdKey._(this.id, this.created, this.bytes);

  /// Names the key (from its bytes), so a cell says which key sealed it.
  final String id;

  /// When it was made (ms since the epoch): the older key is kept.
  final int created;
  final List<int> bytes;

  static String _idOf(List<int> bytes) =>
      sha256.convert(bytes).toString().substring(0, 16);

  factory HouseholdKey.generate({DateTime? now, Random? random}) {
    final r = random ?? Random.secure();
    final bytes = List<int>.generate(32, (_) => r.nextInt(256));
    return HouseholdKey._(
      _idOf(bytes),
      (now ?? DateTime.now()).millisecondsSinceEpoch,
      bytes,
    );
  }

  String encode() => jsonEncode({
    'id': id,
    'created': created,
    'key': base64Url.encode(bytes),
  });

  /// Null for anything that isn't a key [encode] wrote.
  static HouseholdKey? decode(String? text) {
    if (text == null || text.isEmpty) return null;
    try {
      final m = jsonDecode(text);
      if (m is! Map || m['created'] is! int || m['key'] is! String) {
        return null;
      }
      final bytes = base64Url.decode(m['key'] as String);
      if (bytes.length != 32 || m['id'] != _idOf(bytes)) return null;
      return HouseholdKey._(m['id'] as String, m['created'] as int, bytes);
    } catch (_) {
      return null;
    }
  }

  /// The key two devices both keep when theirs differ: the older one, then
  /// the smaller id, so every device picks the same whichever meets first.
  static HouseholdKey keep(HouseholdKey a, HouseholdKey b) {
    if (a.created != b.created) return a.created < b.created ? a : b;
    return a.id.compareTo(b.id) <= 0 ? a : b;
  }

  /// The wrapping key for a device paired with [token] (its bearer key).
  static List<int> _wrapKey(String token) =>
      sha256.convert(utf8.encode('mai-an household key\u0000$token')).bytes;

  /// This key sealed for the device holding [token], for the wire.
  String wrapFor(String token) =>
      base64Url.encode(_seal(_wrapKey(token), utf8.encode(encode()), 'hk'));

  /// The key [wrapFor] sealed for [token]; null when it isn't one.
  static HouseholdKey? unwrap(Object? wrapped, String token) {
    if (wrapped is! String || wrapped.isEmpty || token.isEmpty) return null;
    try {
      final plain = _open(_wrapKey(token), base64Url.decode(wrapped), 'hk');
      return plain == null ? null : decode(utf8.decode(plain));
    } catch (_) {
      return null;
    }
  }
}

/// What the household holds for one source.
class HouseholdLoginCell {
  const HouseholdLoginCell({
    required this.source,
    required this.clock,
    required this.origin,
    this.keyId,
    this.sealed,
  });

  final String source;

  /// The sync clock of the change: its order among changes.
  final String clock;

  /// The device that made the change.
  final String origin;

  /// The key that sealed it; null when the login was removed.
  final String? keyId;
  final String? sealed;

  bool get removed => sealed == null;

  /// When the change was made.
  DateTime? get when {
    final ms = int.tryParse(clock.split('-').first);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }
}

/// The household's logins in [catalogue]'s sync log.
class HouseholdLogins {
  HouseholdLogins(this.catalogue) {
    if (catalogue.sync == null) {
      throw StateError('Attach catalogue sync before reading logins');
    }
  }

  final Catalogue catalogue;
  Database get _db => catalogue.db;

  static const entity = 'household_login';
  static const sources = ['soulseek'];

  /// Services removed in 5.3 (Qobuz, Deezer): their sealed logins are
  /// cleared everywhere by [dropRemoved].
  static const removedSources = ['qobuz', 'deezer'];

  /// Clears any login still held for a [removedSources] service; the
  /// clearing syncs like any other change. Returns how many were cleared.
  int dropRemoved() {
    var n = 0;
    for (final s in removedSources) {
      final c = cell(s);
      if (c == null || c.removed) continue;
      _setCell(s, '');
      n++;
    }
    return n;
  }

  HouseholdLoginCell? cell(String source) {
    final r = _db.select(
      'SELECT value, clock, origin FROM sync_log '
      "WHERE entity = ? AND key = ? AND field = ''",
      [entity, source],
    ).firstOrNull;
    if (r == null) return null;
    Object? value;
    try {
      value = jsonDecode(r['value'] as String? ?? 'null');
      if (value is String && value.isNotEmpty) value = jsonDecode(value);
    } catch (_) {
      value = null;
    }
    final m = value is Map ? value : null;
    return HouseholdLoginCell(
      source: source,
      clock: r['clock'] as String,
      origin: r['origin'] as String,
      keyId: m?['k'] is String ? m!['k'] as String : null,
      sealed: m?['b'] is String ? m!['b'] as String : null,
    );
  }

  /// The login for [source], when there is one [key] can open.
  Map<String, Object?>? read(String source, HouseholdKey? key) {
    final c = cell(source);
    if (key == null || c == null || c.removed || c.keyId != key.id) {
      return null;
    }
    try {
      final plain = _open(key.bytes, base64Url.decode(c.sealed!), source);
      if (plain == null) return null;
      return parseProviderCredentials(source, jsonDecode(utf8.decode(plain)));
    } catch (_) {
      return null;
    }
  }

  /// Sets the household's login for [source] (null removes it). A login
  /// equal to the one held changes nothing, so devices don't ping-pong.
  /// Returns whether a change was written.
  bool write(String source, Map<String, Object?>? login, HouseholdKey key) {
    if (!sources.contains(source)) throw ArgumentError.value(source);
    final c = cell(source);
    if (login == null) {
      if (c == null || c.removed) return false;
      _setCell(source, '');
      return true;
    }
    final valid = parseProviderCredentials(source, login);
    if (valid == null) throw const FormatException('Invalid login');
    final held = read(source, key);
    if (held != null && _same(held, valid)) return false;
    final sealed = _seal(key.bytes, utf8.encode(jsonEncode(valid)), source);
    _setCell(source, jsonEncode({'k': key.id, 'b': base64Url.encode(sealed)}));
    return true;
  }

  /// Seals again under [to] each login [from] can open: [from] is being
  /// given up for the household's older key. Returns how many moved.
  int reseal(HouseholdKey from, HouseholdKey to) {
    if (from.id == to.id) return 0;
    var n = 0;
    for (final s in sources) {
      final login = read(s, from);
      if (login != null && write(s, login, to)) n++;
    }
    return n;
  }

  static bool _same(Map<String, Object?> a, Map<String, Object?> b) =>
      jsonEncode(_sorted(a)) == jsonEncode(_sorted(b));

  static Map<String, Object?> _sorted(Map<String, Object?> m) => {
    for (final k in (m.keys.toList()..sort())) k: m[k],
  };

  void _setCell(String source, String value) {
    final engine = catalogue.sync! as SyncEngine;
    _db.execute('SAVEPOINT household_login');
    try {
      final clock = engine.clock();
      _db.execute("UPDATE sync_state SET v = v + 1 WHERE k = 'seq'");
      _db.execute(
        "DELETE FROM sync_log WHERE entity = ? AND key = ? AND field = ''",
        [entity, source],
      );
      _db.execute(
        'INSERT INTO sync_log (origin,seq,entity,key,field,value,clock) '
        "SELECT ?,v,?,?,'',?,? FROM sync_state WHERE k = 'seq'",
        [engine.deviceUid, entity, source, jsonEncode(value), clock],
      );
      _db.execute('RELEASE household_login');
    } catch (_) {
      _db.execute('ROLLBACK TO household_login');
      _db.execute('RELEASE household_login');
      rethrow;
    }
  }
}

/// What a device that keeps its own copy of the logins (a phone's
/// settings) last brought together with the household's cell for one
/// source: the hash of its own login then ([loginHash]) and the cell's
/// clock then.
class LoginMark {
  const LoginMark({this.hash, this.clock});
  final String? hash;
  final String? clock;

  Map<String, Object?> toJson() => {'h': hash, 'c': clock};

  static LoginMark? fromJson(Object? v) => v is Map
      ? LoginMark(
          hash: v['h'] is String ? v['h'] as String : null,
          clock: v['c'] is String ? v['c'] as String : null,
        )
      : null;
}

/// A login's fingerprint for [LoginMark]: only what the household shares
/// (a phone's own Soulseek port and slots stay its own). Null for none.
String? loginHash(String source, Map<String, Object?>? login) {
  final valid = login == null ? null : parseProviderCredentials(source, login);
  if (valid == null) return null;
  final shared = source == 'soulseek'
      ? {'username': valid['username'], 'password': valid['password']}
      : valid;
  return sha256
      .convert(utf8.encode(jsonEncode(HouseholdLogins._sorted(shared))))
      .toString();
}

/// What a device with its own copy does for one source this round.
enum LoginStep {
  /// Already the same.
  nothing,

  /// Its own login changed: it becomes the household's (or is removed
  /// everywhere when it was cleared).
  publish,

  /// The household's changed: it replaces its own.
  apply,

  /// The household's was removed: it clears its own.
  remove,

  /// The household's is sealed with a key it hasn't got yet.
  wait,
}

/// The rule (5.2 F11, D26): a change made here goes out; a newer one from
/// elsewhere comes in; the first time, the household's wins unless there is
/// none (then a login here becomes it). A login never cleared here is never
/// published as a removal.
LoginStep householdLoginStep({
  required String? localHash,
  required LoginMark? last,
  required HouseholdLoginCell? cell,
  required String? cellHash,
}) {
  final readable = cellHash != null;
  if (last == null) {
    if (cell == null || cell.removed) {
      return localHash != null ? LoginStep.publish : LoginStep.nothing;
    }
    if (!readable) return LoginStep.wait;
    return cellHash == localHash ? LoginStep.nothing : LoginStep.apply;
  }
  if (localHash != last.hash) return LoginStep.publish;
  if (cell == null || cell.clock == last.clock) return LoginStep.nothing;
  if (cell.removed) {
    return localHash == null ? LoginStep.nothing : LoginStep.remove;
  }
  if (!readable) return LoginStep.wait;
  return cellHash == localHash ? LoginStep.nothing : LoginStep.apply;
}
