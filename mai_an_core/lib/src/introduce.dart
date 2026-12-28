import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'household.dart';
import 'sync.dart';

/// Joining once (5.3 H2): a device paired with one computer of the household
/// becomes known to the others without their PINs.
///
/// It makes a key of its own for each computer it has none for and writes the
/// key's SHA-256, never the key, in its own record ([Introductions.knock]).
/// That record goes round with every sync, also through devices that know
/// neither side, so a computer that was off hears of it when it is back. The
/// computer takes the hash as if it had paired the device itself
/// ([Introductions.knocks]): only the device can show the key to it, and no
/// device in between ever sees it.
///
/// Who may write in the library is who was paired, so nobody gets in that a
/// PIN hasn't let in. A forgotten device is not listened to
/// ([SyncEngine.isDeviceGone]).
extension Introductions on SyncEngine {
  /// The field of a `device` that holds the hash of its key for one
  /// computer. A build that doesn't know it keeps it and passes it on.
  static const field = 'knock:';

  /// Writes in this device's record that [computer] may let it in with the
  /// key [hash] is of; null takes that back. Whether anything changed.
  bool knock(String computer, String? hash) {
    if (computer == deviceUid) return false;
    final old = db.select(
      "SELECT value FROM sync_log WHERE entity = 'device' AND key = ? "
      'AND field = ?',
      [deviceUid, '$field$computer'],
    ).firstOrNull;
    final value = hash == null ? null : jsonEncode(hash);
    if (old == null ? value == null : old['value'] == value) return false;
    logOwnField('$field$computer', value);
    return true;
  }

  /// The devices that ask this one to let them in, none that was forgotten.
  List<({String uid, String name, String kind, String hash})> knocks() => [
    for (final r in db.select(
      'SELECT d.uid, d.name, d.kind, l.value FROM sync_log l '
      "JOIN devices d ON d.uid = l.key WHERE l.entity = 'device' "
      // Only what a device says of itself counts.
      'AND l.field = ? AND l.origin = l.key AND l.key <> ? '
      'AND l.value IS NOT NULL ORDER BY d.uid',
      ['$field$deviceUid', deviceUid],
    ))
      if (!isDeviceGone(r['uid'] as String))
        if (_hashIn(r['value']) case final hash?)
          (
            uid: r['uid'] as String,
            name: '${r['name']}',
            kind: '${r['kind']}',
            hash: hash,
          ),
  ];

  static String? _hashIn(Object? json) {
    try {
      final v = jsonDecode('$json');
      return v is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(v) ? v : null;
    } catch (_) {
      return null;
    }
  }
}

/// A new key for a device to show: 32 random bytes.
String newDeviceKey([Random? random]) {
  final r = random ?? Random.secure();
  return base64Url
      .encode(List.generate(32, (_) => r.nextInt(256)))
      .replaceAll('=', '');
}

/// What a computer keeps of a device's key, and what goes round the household.
String deviceKeyHash(String key) => sha256.convert(utf8.encode(key)).toString();

/// The keys this device made for computers that haven't let it in yet, in its
/// own settings through [read] and [write] (computer's uid → key).
class WaitingKeys {
  WaitingKeys(this.read, this.write);

  final Object? Function() read;
  final void Function(Map<String, String> keys) write;

  Map<String, String> get all => switch (read()) {
    final Map<Object?, Object?> m => {
      for (final e in m.entries)
        if (e.value case final String k when k.isNotEmpty) '${e.key}': k,
    },
    _ => {},
  };

  /// The hash to [Introductions.knock] with at each computer of [devices]
  /// that lets devices in this way. [self] is this device, [have] the
  /// computers it has a working key for, [not] those it was unpaired from by
  /// hand. Keys for any other computer are dropped.
  Map<String, String> knockAt(
    Iterable<DeviceRecord> devices, {
    required String self,
    Set<String> have = const {},
    Set<String> not = const {},
    Random? random,
  }) {
    final old = all;
    final keys = {
      for (final d in devices)
        if (!d.isPhone &&
            d.uid != self &&
            d.can.contains(DeviceCan.joins) &&
            !have.contains(d.uid) &&
            !not.contains(d.uid))
          d.uid: old[d.uid] ?? newDeviceKey(random),
    };
    if (keys.length != old.length || keys.keys.any((u) => old[u] == null)) {
      write(keys);
    }
    return {for (final e in keys.entries) e.key: deviceKeyHash(e.value)};
  }

  /// [computer] let this device in, or it was paired with its PIN after all.
  void drop(String computer) {
    final keys = all;
    if (keys.remove(computer) != null) write(keys);
  }
}
