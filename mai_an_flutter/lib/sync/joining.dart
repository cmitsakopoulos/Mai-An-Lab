import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart'
    show DeviceRecord, DeviceRole, WaitingKeys;

import '../data/library_repository.dart';
import 'companion_client.dart';
import 'known_computers.dart';

/// Pair once (5.3 H2), the phone's half: it asks every computer of the
/// household it has no key for to let it in, through the shared library
/// (`Introductions`), and tries those keys on the home network until they do.
/// The PIN of one computer is enough.
class PhoneJoining {
  PhoneJoining({
    required this.known,
    required Object? Function(String key) read,
    required Future<void> Function(String key, Object? value) write,
    required this.client,
    required Duration Function() now,
  }) : _read = read,
       _write = write,
       _now = now;

  final KnownComputers known;
  final Object? Function(String key) _read;
  final Future<void> Function(String key, Object? value) _write;
  final Future<CompanionClient> Function(String host, int port, String key)
  client;
  final Duration Function() _now;

  /// Its keys nobody let in yet, and the computers it was unpaired from here:
  /// those it doesn't ask again, their PIN brings them back.
  static const keysPref = 'companion_join_keys',
      unpairedPref = 'companion_unpaired';

  Map<String, String>? _keys;
  Future<void> _saved = Future.value();
  late final _waiting = WaitingKeys(() => _keys ??= _load(), (v) {
    _keys = v;
    _saved = _write(keysPref, jsonEncode(v));
  });

  Object? _json(String pref) {
    try {
      return jsonDecode('${_read(pref) ?? ''}');
    } catch (_) {
      return null;
    }
  }

  Map<String, String> _load() => {
    if (_json(keysPref) case final Map<Object?, Object?> m)
      for (final e in m.entries) '${e.key}': '${e.value}',
  };

  Set<String> get _unpaired => {
    if (_json(unpairedPref) case final List<Object?> l)
      for (final u in l) '$u',
  };

  /// Whether this phone waits for computer [uid] to let it in.
  bool waitsFor(String uid) => _waiting.all.containsKey(uid);

  static const _soonest = Duration(seconds: 4), _latest = Duration(minutes: 5);
  Duration _wait = _soonest;
  Duration? _next;
  bool _asking = false;

  /// The library says who is in the household now: asks the computers this
  /// phone can't use yet. Written in the library, so the next sync, which the
  /// change starts, carries it.
  Future<void> meet(
    LibraryRepository repo,
    List<DeviceRecord> household,
    String? self,
  ) async {
    if (self == null || !repo.writable || known.all.isEmpty) return;
    // One paired before 5.0 didn't say its id: known by its name.
    final names = {
      for (final k in known.all)
        if (k.uid.isEmpty) k.name,
    };
    final before = _waiting.all.keys.toSet();
    final at = _waiting.knockAt(
      household.where((d) => !names.contains(d.name)),
      self: self,
      have: {for (final k in known.all) k.uid},
      not: _unpaired,
    );
    // Its keys first: a hash whose key was lost helps nobody.
    await _saved;
    for (final k in at.entries) {
      await repo.knock(k.key, k.value);
    }
    if (at.keys.any((u) => !before.contains(u))) {
      _wait = _soonest;
      _next = _now() + _wait;
    }
  }

  /// Paired with [uid] by its PIN or its code: nothing to wait for.
  Future<void> paired(String uid, LibraryRepository? repo) async {
    if (uid.isEmpty) return;
    if (_unpaired case final u when u.contains(uid)) {
      await _write(unpairedPref, jsonEncode([...u]..remove(uid)));
    }
    if (!waitsFor(uid)) return;
    _waiting.drop(uid);
    if (repo != null && repo.writable) await repo.knock(uid, null);
  }

  /// Unpaired from [uid] by hand, on this phone.
  Future<void> unpaired(String uid) async {
    if (uid.isEmpty) return;
    await _write(unpairedPref, jsonEncode({..._unpaired, uid}.toList()));
  }

  bool get due =>
      !_asking &&
      _waiting.all.isNotEmpty &&
      (_next == null || _now() >= _next!);

  /// Tries every computer it waits for at the addresses its record says;
  /// each that lets it in is a [KnownComputer] from then on, and goes to
  /// [joined] with what it said.
  Future<void> ask(
    List<DeviceRecord> household, {
    required Future<KnownComputer> Function(
      CompanionClient c,
      Map<String, Object?> info,
      KnownComputer k,
    )
    joined,
  }) async {
    if (_asking) return;
    _asking = true;
    try {
      final found = await Future.wait([
        for (final d in household)
          if (_waiting.all[d.uid] case final key?) _askOne(d, key, joined),
      ]);
      for (final k in found.nonNulls) {
        // Paired by hand, forgotten or unpaired while it was asked.
        if (_waiting.all[k.uid] != k.token) continue;
        await known.remember(k);
        _waiting.drop(k.uid);
        debugPrint('Household: ${k.name} let this phone in');
      }
    } finally {
      _asking = false;
      _wait = _wait * 2 > _latest ? _latest : _wait * 2;
      _next = _now() + _wait;
    }
  }

  Future<KnownComputer?> _askOne(
    DeviceRecord d,
    String key,
    Future<KnownComputer> Function(
      CompanionClient c,
      Map<String, Object?> info,
      KnownComputer k,
    )
    joined,
  ) async {
    for (final a in d.addrs) {
      final i = a.lastIndexOf(':');
      final port = int.tryParse(a.substring(i + 1));
      if (i <= 0 || port == null) continue;
      try {
        final c = await client(a.substring(0, i), port, key);
        final info = await c.ping(timeout: const Duration(seconds: 2));
        if (info['uid'] != d.uid || info['authorized'] != true) continue;
        return await joined(
          c,
          info,
          KnownComputer(
            token: key,
            name: '${info['name'] ?? d.name}',
            uid: d.uid,
            host: c.host,
            port: port,
            paired: DateTime.now().millisecondsSinceEpoch,
            role: DeviceRole.parse(info['role']).name,
          ),
        );
      } catch (_) {
        continue;
      }
    }
    return null;
  }
}

/// A computer paired with this phone alone is news to the others: the phone
/// stays with the new one, so it goes round the rest once with what the
/// library says now (H2). From then on the computers know each other.
class PhoneNews {
  PhoneNews({
    required Object? Function(String key) read,
    required Future<void> Function(String key, Object? value) write,
    required Duration Function() now,
  }) : _read = read,
       _write = write,
       _now = now;

  final Object? Function(String key) _read;
  final Future<void> Function(String key, Object? value) _write;
  final Duration Function() _now;

  /// The computers still to visit (uid → visits left).
  static const pref = 'companion_news';

  /// The first visit brings the news; the second what the new computer and
  /// the visited one wrote for each other meanwhile.
  static const _visits = 2;

  static const soonest = Duration(seconds: 4), _latest = Duration(minutes: 5);
  Duration _wait = soonest;
  Duration? _next;
  bool _going = false;

  late final Map<String, int> _owed = _load();

  Map<String, int> _load() {
    try {
      return {
        for (final e in (jsonDecode('${_read(pref)}') as Map).entries)
          if (e.value case final int n) '${e.key}': n,
      };
    } catch (_) {
      return {};
    }
  }

  Set<String> get owed => _owed.keys.toSet();

  /// The visits left, all told.
  int get left => _owed.values.fold(0, (a, b) => a + b);

  /// Paired just now with [uid]: the [others] are to hear of it.
  Future<void> paired(String uid, Iterable<KnownComputer> others) async {
    for (final k in others) {
      if (k.uid.isNotEmpty && k.uid != uid) _owed[k.uid] = _visits;
    }
    if (_owed.isEmpty) return;
    _wait = soonest;
    _next = _now() + _wait;
    await _write(pref, jsonEncode(_owed));
  }

  bool get due =>
      !_going && _owed.isNotEmpty && (_next == null || _now() >= _next!);

  /// Goes to each of [known] still to hear it: [visit] says whether it did.
  Future<void> tell(
    List<KnownComputer> known,
    Future<bool> Function(KnownComputer k) visit,
  ) async {
    if (_going) return;
    _going = true;
    var told = false;
    try {
      // Unpaired meanwhile: nothing owed.
      _owed.removeWhere((uid, _) => !known.any((k) => k.uid == uid));
      for (final uid in _owed.keys.toList()) {
        if (!await visit(known.firstWhere((k) => k.uid == uid))) continue;
        told = true;
        final left = (_owed[uid] ?? 0) - 1;
        left > 0 ? _owed[uid] = left : _owed.remove(uid);
      }
      await _write(pref, jsonEncode(_owed));
    } finally {
      _going = false;
      // One that is off is asked less and less often.
      _wait = told
          ? soonest
          : _wait * 2 > _latest
          ? _latest
          : _wait * 2;
      _next = _now() + _wait;
    }
  }
}
