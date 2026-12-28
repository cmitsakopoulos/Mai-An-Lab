import 'dart:math';

import 'package:mai_an_core/catalogue.dart' show deviceKeyHash, newDeviceKey;

import 'home.dart';

/// One key per paired device (5.0 C.1), so one can be removed without
/// pairing every other again.
///
/// Pairing gives the device a random key; only its SHA-256 is kept, in
/// the settings (`device_keys`), with who it is: a name, a kind (`phone`
/// or `computer`), its catalogue id when it said, and when it was paired
/// and last seen. The one shared key from before 5.0 still works for the
/// phones that hold it, until pairing is reset.
class DeviceKeys {
  DeviceKeys(this.settings, {DateTime Function()? clock, Random? random})
    : _clock = clock ?? DateTime.now,
      _random = random ?? Random.secure();

  final Settings settings;
  final DateTime Function() _clock;
  final Random _random;

  static const _key = 'device_keys';

  /// Names the phone that pairs with the shared key from before 5.0 (it
  /// has no key of its own) for [setWake] and [wakeOf].
  static const sharedId = 'shared-token';
  static const _sharedWake = 'shared_key_wake';

  /// Goes up when a device is paired or removed.
  int rev = 0;

  Map<String, Map<String, Object?>> get _all {
    final v = settings.get(_key);
    return {
      if (v is Map)
        for (final e in v.entries)
          if (e.value is Map)
            '${e.key}': Map<String, Object?>.from(e.value as Map),
    };
  }

  void _save(Map<String, Map<String, Object?>> all) {
    settings.set(_key, all);
    rev++;
  }

  /// A new key for a device called [name]. A device that says its
  /// catalogue id ([uid]) and pairs again replaces its old key.
  String issue({required String name, String kind = 'phone', String? uid}) {
    final key = newDeviceKey(_random);
    adopt(deviceKeyHash(key), name: name, kind: kind, uid: uid);
    return key;
  }

  /// Takes a key by its [hash] alone: one made here, or one a device made
  /// itself and had introduced (`Joining`).
  void adopt(
    String hash, {
    required String name,
    String kind = 'phone',
    String? uid,
  }) {
    final now = _clock().toUtc().toIso8601String();
    final all = _all;
    // Its wake ticket is the phone's, not the key's: it stays.
    Object? wake;
    if (uid != null && uid.isNotEmpty) {
      all.removeWhere((_, d) {
        if (d['uid'] != uid) return false;
        wake ??= d['wake'];
        return true;
      });
    }
    all[hash] = {
      'name': name,
      'kind': kind,
      'uid': ?(uid == null || uid.isEmpty ? null : uid),
      'paired': now,
      'seen': now,
      'wake': ?wake,
    };
    _save(all);
  }

  /// The device holding [key], if it is paired here; marks it seen (at
  /// most once a minute: every request asks).
  Map<String, Object?>? check(String key) {
    if (key.isEmpty) return null;
    final h = deviceKeyHash(key);
    final all = _all;
    final d = all[h];
    if (d == null) return null;
    final now = _clock();
    final seen = DateTime.tryParse('${d['seen']}') ?? DateTime(0);
    if (now.difference(seen) > const Duration(minutes: 1)) {
      d['seen'] = now.toUtc().toIso8601String();
      settings.set(_key, all);
    }
    return {
      'id': h.substring(0, 12),
      for (final f in d.entries)
        if (f.key != 'wake') f.key: f.value,
    };
  }

  /// The paired devices, last seen first. `id` names one for [remove];
  /// `wakeable` says a phone gave its wake ticket (never shown itself).
  List<Map<String, Object?>> list() {
    final out = [
      for (final e in _all.entries)
        {
          'id': e.key.substring(0, 12),
          for (final f in e.value.entries)
            if (f.key != 'wake') f.key: f.value,
          if (e.value['wake'] is Map) 'wakeable': true,
        },
    ];
    out.sort((a, b) => '${b['seen']}'.compareTo('${a['seen']}'));
    return out;
  }

  /// Removes the device [id] names (from [list]); whether one was there.
  bool remove(String id) {
    if (id.length < 12) return false;
    final all = _all;
    final n = all.length;
    all.removeWhere((h, _) => h.startsWith(id));
    if (all.length == n) return false;
    _save(all);
    return true;
  }

  /// Removes the device with catalogue id [uid]; whether one was there.
  bool removeUid(String uid) {
    final all = _all;
    final n = all.length;
    all.removeWhere((_, d) => d['uid'] == uid);
    if (all.length == n) return false;
    _save(all);
    return true;
  }

  void removeAll() {
    settings.set(_sharedWake, null);
    _save({});
  }

  /// Keeps the wake ticket device [id] gave, and its gateway (5.1 N3);
  /// null [ticket] forgets it. Whether the device is paired here.
  ///
  /// A ticket names one phone, so one key holds it: a phone paired again
  /// takes it along from the key it had, or it would be woken twice.
  bool setWake(String id, String? ticket, {String? gateway}) {
    if (id == sharedId) {
      final none = ticket == null || ticket.isEmpty || gateway == null;
      if (!none && _all.values.any((d) => _ticketOf(d['wake']) == ticket)) {
        settings.set(_sharedWake, null);
        return true;
      }
      settings.set(
        _sharedWake,
        none ? null : {'ticket': ticket, 'gateway': gateway},
      );
      return true;
    }
    final all = _all;
    final h = all.keys.where((k) => k.startsWith(id)).firstOrNull;
    if (h == null || id.length < 12) return false;
    if (ticket == null || ticket.isEmpty || gateway == null) {
      if (all[h]!.remove('wake') == null) return true;
    } else {
      for (final d in all.values) {
        if (_ticketOf(d['wake']) == ticket) d.remove('wake');
      }
      if (_ticketOf(settings.get(_sharedWake)) == ticket) {
        settings.set(_sharedWake, null);
      }
      all[h]!['wake'] = {'ticket': ticket, 'gateway': gateway};
    }
    settings.set(_key, all);
    return true;
  }

  /// Device [id]'s wake ticket and gateway, when it gave them.
  ({String ticket, String gateway})? wakeOf(String id) {
    if (id.length < 12) return null;
    ({String ticket, String gateway})? of(Object? w) =>
        w is Map && w['ticket'] is String && w['gateway'] is String
        ? (ticket: w['ticket'] as String, gateway: w['gateway'] as String)
        : null;
    if (id == sharedId) return of(settings.get(_sharedWake));
    for (final e in _all.entries) {
      if (e.key.startsWith(id)) return of(e.value['wake']);
    }
    return null;
  }

  static Object? _ticketOf(Object? wake) => wake is Map ? wake['ticket'] : null;

  /// The ids of the phones that can be woken, the shared key's included;
  /// one per ticket (settings from before 5.3 may hold one twice).
  List<String> wakeablePhones() {
    final seen = <String>{};
    return [
      for (final id in [
        for (final d in list())
          if (d['kind'] == 'phone' && d['wakeable'] == true) '${d['id']}',
        sharedId,
      ])
        if (wakeOf(id) case final w? when seen.add(w.ticket)) id,
    ];
  }
}
