import 'dart:convert';

import '../roles.dart';
import 'cells.dart' show canonicalJson;
import 'identity.dart';

/// Caps on what a roster may hold, so a friend can't hand over a huge one.
const kRosterMaxDevices = 32;
const kFriendNameMax = 80;
const kRelayUrlMax = 300;

String _clip(Object? s, int max) {
  final t = s is String ? s.trim() : '';
  return t.length > max ? t.substring(0, max) : t;
}

/// One device of a household that friends may dial or be dialed by.
class RosterDevice {
  const RosterDevice({required this.key, required this.role, this.relay});

  /// Its device friend key (iroh endpoint id, hex). Never its tunnel key.
  final String key;
  final DeviceRole role;

  /// Its relay when self-hosted; null for n0's.
  final String? relay;

  Map<String, Object?> toJson() => {
    'key': key,
    'role': role.name,
    if (relay != null) 'relay': relay,
  };

  static RosterDevice? fromJson(Object? v) {
    if (v is! Map || !isKeyHex(v['key'])) return null;
    final relay = v['relay'];
    if (relay != null &&
        (relay is! String ||
            relay.length > kRelayUrlMax ||
            !(relay.startsWith('https://') || relay.startsWith('http://')))) {
      return null;
    }
    return RosterDevice(
      key: v['key'] as String,
      role: DeviceRole.parse(v['role'], fallback: DeviceRole.phone),
      relay: relay as String?,
    );
  }
}

/// A household's signed list of device friend keys (Friends plan,
/// section 5). Friends accept a new one only with a higher version and a
/// valid signature from the same identity key.
class Roster {
  Roster._({
    required this.identity,
    required this.name,
    required this.version,
    required this.issuedAt,
    required this.devices,
    required this.signature,
  });

  /// The identity public key (hex): who the household is.
  final String identity;
  final String name;
  final int version;
  final int issuedAt;
  final List<RosterDevice> devices;
  final String signature;

  static List<int> _signed({
    required String identity,
    required String name,
    required int version,
    required int issuedAt,
    required List<RosterDevice> devices,
  }) => utf8.encode(
    canonicalJson({
      'kind': 'maian.roster.v1',
      'identity': identity,
      'name': name,
      'version': version,
      'issued_at': issuedAt,
      'devices': [for (final d in devices) d.toJson()],
    }),
  );

  static Future<Roster> sign(
    FriendIdentity id, {
    required String name,
    required int version,
    required List<RosterDevice> devices,
    DateTime? now,
  }) async {
    final n = _clip(name, kFriendNameMax);
    final seen = <String>{};
    final list = [
      for (final d in devices)
        if (seen.add(d.key)) d,
    ];
    if (list.length > kRosterMaxDevices) {
      throw ArgumentError('too many devices');
    }
    final at = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final sig = await id.sign(
      _signed(
        identity: id.publicHex,
        name: n,
        version: version,
        issuedAt: at,
        devices: list,
      ),
    );
    return Roster._(
      identity: id.publicHex,
      name: n,
      version: version,
      issuedAt: at,
      devices: List.unmodifiable(list),
      signature: sig,
    );
  }

  Future<bool> verify() => FriendIdentity.verify(
    identity,
    _signed(
      identity: identity,
      name: name,
      version: version,
      issuedAt: issuedAt,
      devices: devices,
    ),
    signature,
  );

  bool hasDevice(String key) => devices.any((d) => d.key == key);

  RosterDevice? device(String key) {
    for (final d in devices) {
      if (d.key == key) return d;
    }
    return null;
  }

  /// Devices in the order to dial them: always-on roles first (server, then
  /// Companion, then phone).
  List<RosterDevice> get dialOrder {
    int rank(DeviceRole r) => switch (r) {
      DeviceRole.server => 0,
      DeviceRole.companion => 1,
      DeviceRole.phone => 2,
    };
    return [...devices]..sort((a, b) => rank(a.role) - rank(b.role));
  }

  /// Same devices and name: no new version is needed.
  bool sameContent(String otherName, List<RosterDevice> others) {
    if (_clip(otherName, kFriendNameMax) != name) return false;
    String k(List<RosterDevice> l) =>
        canonicalJson([for (final d in l) d.toJson()]..sort(
          (a, b) => '${a['key']}'.compareTo('${b['key']}'),
        ));
    return k(devices) == k(others);
  }

  Map<String, Object?> toJson() => {
    'identity': identity,
    'name': name,
    'version': version,
    'issued_at': issuedAt,
    'devices': [for (final d in devices) d.toJson()],
    'sig': signature,
  };

  /// The shape only; call [verify] before trusting it.
  static Roster? fromJson(Object? v) {
    if (v is! Map) return null;
    final id = v['identity'], version = v['version'], at = v['issued_at'];
    final list = v['devices'], sig = v['sig'];
    if (!isKeyHex(id) ||
        version is! int ||
        version < 0 ||
        at is! int ||
        list is! List ||
        list.length > kRosterMaxDevices ||
        sig is! String ||
        sig.length > 200) {
      return null;
    }
    final name = v['name'];
    if (name is! String || name.length > kFriendNameMax) return null;
    final devices = <RosterDevice>[];
    final seen = <String>{};
    for (final d in list) {
      final dev = RosterDevice.fromJson(d);
      if (dev == null || !seen.add(dev.key)) return null;
      devices.add(dev);
    }
    return Roster._(
      identity: id as String,
      name: name,
      version: version,
      issuedAt: at,
      devices: List.unmodifiable(devices),
      signature: sig,
    );
  }

  /// [incoming] when it may replace [held]: a valid signature, the same
  /// identity, and a higher version. Null otherwise.
  static Future<Roster?> accept(Roster? held, Roster incoming) async {
    if (held != null) {
      if (incoming.identity != held.identity) return null;
      if (incoming.version <= held.version) return null;
    }
    return await incoming.verify() ? incoming : null;
  }
}

/// A key rotation (Friends plan, section 5): the old identity names the new
/// one, both sign, and the new roster comes with it.
class IdentityRotation {
  IdentityRotation._(this.from, this.to, this.roster, this.sigOld, this.sigNew);

  final String from;
  final String to;
  final Roster roster;
  final String sigOld;
  final String sigNew;

  static List<int> _bytes(String from, String to, Roster roster) =>
      utf8.encode(
        canonicalJson({
          'kind': 'maian.rotate.v1',
          'from': from,
          'to': to,
          'roster': roster.toJson(),
        }),
      );

  static Future<IdentityRotation> make(
    FriendIdentity old,
    FriendIdentity fresh,
    Roster roster,
  ) async {
    if (roster.identity != fresh.publicHex) {
      throw ArgumentError('roster must be signed by the new identity');
    }
    final b = _bytes(old.publicHex, fresh.publicHex, roster);
    return IdentityRotation._(
      old.publicHex,
      fresh.publicHex,
      roster,
      await old.sign(b),
      await fresh.sign(b),
    );
  }

  Map<String, Object?> toJson() => {
    'from': from,
    'to': to,
    'roster': roster.toJson(),
    'sig_old': sigOld,
    'sig_new': sigNew,
  };

  static IdentityRotation? fromJson(Object? v) {
    if (v is! Map || !isKeyHex(v['from']) || !isKeyHex(v['to'])) return null;
    final r = Roster.fromJson(v['roster']);
    if (r == null || r.identity != v['to']) return null;
    if (v['sig_old'] is! String || v['sig_new'] is! String) return null;
    return IdentityRotation._(
      v['from'] as String,
      v['to'] as String,
      r,
      v['sig_old'] as String,
      v['sig_new'] as String,
    );
  }

  /// Whether both keys signed it and the roster is valid.
  Future<bool> verify() async {
    final b = _bytes(from, to, roster);
    return await FriendIdentity.verify(from, b, sigOld) &&
        await FriendIdentity.verify(to, b, sigNew) &&
        await roster.verify();
  }
}
