import 'dart:async';

import 'package:mai_an_core/catalogue.dart';

import 'device_keys.dart';
import 'home.dart';
import 'peers.dart';

/// Pair once (5.3 H2): this computer's half of [Introductions].
///
/// It lets in the devices another computer of the household was paired with,
/// and has itself let in by the computers it was not paired with. Both go
/// through the shared catalogue, so either side may be off meanwhile, and
/// each of two computers does its own half: they are peers both ways once
/// both have.
class Joining {
  Joining({
    required this.settings,
    required this.keys,
    required this.peers,
    required this.engine,
    this.onLetIn,
    this.log,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Settings settings;
  final DeviceKeys keys;
  final Peers peers;

  /// The catalogue's sync engine; null while it isn't open.
  final SyncEngine? Function() engine;

  /// A device was let in here that this computer wasn't paired with.
  final void Function(String name, String kind)? onLetIn;
  final void Function(String)? log;
  final DateTime Function() _clock;

  late final WaitingKeys _waiting = WaitingKeys(
    () => settings.get('join_keys'),
    (v) => settings.set('join_keys', v),
  );

  /// The hashes taken before, so that a key ended here later (Reset pairing)
  /// isn't taken again from what the catalogue still says.
  static const _taken = 'join_taken';

  /// Asked again after this long, longer each time: the other may be off, or
  /// may not have heard yet.
  static const _soonest = Duration(seconds: 3), _latest = Duration(minutes: 5);
  Duration _wait = _soonest;
  DateTime _next = DateTime(0);
  Future<void>? _asking;
  bool _met = false;

  /// It asks now, perhaps over the remote link.
  bool get busy => _asking != null;

  /// Whether this computer waits for computer [uid] to let it in.
  bool waitsFor(String uid) => _waiting.all.containsKey(uid);

  /// The catalogue may say something new: lets in who asks, and asks where
  /// this computer has no key.
  void meet() {
    final e = engine();
    if (e == null) return;
    _met = true;
    _letIn(e);
    final before = _waiting.all.keys.toSet();
    final at = _waiting.knockAt(
      householdDevices(e.cat),
      self: e.deviceUid,
      have: {
        for (final p in peers.all)
          if (!p.refused) p.uid,
      },
    );
    var said = false;
    for (final k in at.entries) {
      said = e.knock(k.key, k.value) || said;
    }
    if (at.keys.any((u) => !before.contains(u))) _soon();
    if (said) peers.changed();
  }

  void _letIn(SyncEngine e) {
    final asks = e.knocks();
    final taken = {if (settings.get(_taken) case final List<Object?> l) ...l};
    if (asks.every((k) => taken.contains(k.hash))) return;
    for (final k in asks) {
      if (taken.contains(k.hash)) continue;
      final kind = k.kind == 'phone' ? 'phone' : 'computer';
      keys.adopt(k.hash, name: k.name, kind: kind, uid: k.uid);
      log?.call(
        'Household: ${k.name} may connect: it was paired with another of '
        'your computers',
      );
      onLetIn?.call(k.name, kind);
      // It heard of this computer, so it likely let it in as well.
      if (waitsFor(k.uid)) _soon();
    }
    settings.set(_taken, [for (final k in asks) k.hash]);
  }

  /// This computer was paired with [uid] by its PIN: nothing to wait for.
  void paired(String uid) {
    _waiting.drop(uid);
    engine()?.knock(uid, null);
  }

  /// Pairing was reset: the keys it waits with are dropped too.
  void reset() => _waiting.write({});

  void _soon() {
    _wait = _soonest;
    _next = _clock().add(_wait);
  }

  /// Called every few seconds: tries the computers it waits for when due.
  void tick() {
    if (!_met) meet();
    if (_asking != null || _waiting.all.isEmpty) return;
    if (_clock().isBefore(_next)) return;
    unawaited(ask());
  }

  /// Tries every computer this one waits for, now.
  Future<void> ask() => _asking ??= _ask().whenComplete(() {
    _asking = null;
    _wait = _wait * 2 > _latest ? _latest : _wait * 2;
    _next = _clock().add(_wait);
  });

  Future<void> _ask() async {
    final e = engine();
    if (e == null) return;
    await Future.wait([
      for (final w in _waiting.all.entries)
        if (deviceRecord(e.cat, w.key) case final d?) _askOne(d, w.value),
    ]);
  }

  Future<void> _askOne(DeviceRecord d, String key) async {
    for (final a in d.addrs) {
      if (await _askAt(d, key, a)) return;
    }
    // Not on this network: over the remote link, if it takes computers (5.3).
    // It knows this one's key from the household's records.
    if (d.addrs.isEmpty) return;
    final via = await peers.linkTo?.call(d.uid, const []);
    if (via != null) await _askAt(d, key, d.addrs.first, via: via);
  }

  /// Asks [d] at [a], or over the link at local port [via]; whether that is
  /// settled.
  Future<bool> _askAt(DeviceRecord d, String key, String a, {int? via}) async {
    try {
      final (host, port) = parseAddress(a);
      final said = via == null
          ? await peers.ask(host, port, key)
          : await peers.ask('127.0.0.1', via, key);
      if (said['uid'] != d.uid || said['authorized'] != true) return false;
      // Paired by hand, or forgotten, while it was asked.
      if (_waiting.all[d.uid] != key) return true;
      _waiting.drop(d.uid);
      final p = peers.joined(
        uid: d.uid,
        name: '${said['name'] ?? d.name}',
        host: host,
        port: port,
        key: key,
        role: DeviceRole.parse(said['role']),
        via: via,
      );
      unawaited(peers.syncOne(p));
      return true;
    } on PeerError {
      return false;
    }
  }
}
