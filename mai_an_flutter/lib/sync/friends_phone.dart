import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart' show DeviceRole;
import 'package:mai_an_core/friends.dart';
import 'package:mai_an_core/household_logins.dart' show HouseholdKey;
import 'package:sqlite3/sqlite3.dart';

import '../data/catalogue_sync.dart' show catalogueOf;
import '../data/library_repository.dart';
import 'friend_link.dart';
import 'household_login_bridge.dart';
import 'p2p_link.dart';
import 'remote_link.dart' show SecretVault;

/// The phone's friends (PLAN_FRIENDS F1), the same as the Companion's.
///
/// The catalogue lives on the library's database isolate, so the friend
/// runtime runs there too ([LibraryRepository.friends]); this side keeps
/// the friend key (its secret sealed in prefs, never sent anywhere but the
/// library), hands over the household key, and holds what the Friends page
/// shows. A friend never wakes the phone (Q5): the endpoint runs while the
/// app does, and only while there are friends or an invite is showing.
class PhoneFriends extends ChangeNotifier {
  PhoneFriends({
    required this.repository,
    required this.logins,
    required Object? Function(String) pref,
    required Future<void> Function(String, Object?) savePref,
    this.vault,
    this.relay,
    P2pLib? Function()? lib,
    Future<void>? ready,
  }) : _pref = pref,
       _savePref = savePref,
       _libOf = lib ?? P2pLib.platform,
       _ready = ready ?? Future.value();

  final LibraryRepository? Function() repository;
  final HouseholdLoginBridge logins;
  final Object? Function(String) _pref;
  final Future<void> Function(String, Object?) _savePref;
  final SecretVault? vault;

  /// The household's own relay, or null for n0's.
  final String? Function()? relay;
  final P2pLib? Function() _libOf;

  /// Completes once the library has opened (main's `library.load()`). On a
  /// cold launch a friend link can arrive first; it waits for this rather
  /// than finding no repository.
  final Future<void> _ready;

  /// [_ready], never throwing: a library that failed to open leaves no
  /// repository, and [inspect] says Friends is unavailable.
  Future<void> whenReady() => _ready.then((_) {}, onError: (_) {});

  static const idPref = 'friend_id';
  static const secretPref = 'friend_secret';

  P2pLib? _lib;
  bool _libTried = false;
  P2pLib? get lib {
    if (!_libTried) {
      _libTried = true;
      _lib = _libOf();
    }
    return _lib;
  }

  /// What the Friends page shows (the Companion's `/api/friends`).
  Map<String, Object?> state = const {'available': false};
  Timer? _timer;
  String? _secret;
  bool _acting = false;
  bool previewing = false;
  static const _notReady = FriendActionRefused(
    'Friends is unavailable. Check the library and try again.',
  );

  /// Read only. A preview never creates keys, advances the outbox, registers
  /// this device, or starts the endpoint.
  Future<Map<String, Object?>> inspect() async {
    await whenReady();
    final repo = repository();
    if (repo == null ||
        !repo.writable ||
        lib == null ||
        FriendLib.of(lib!) == null) {
      throw _notReady;
    }
    return repo.friends(_inspect);
  }

  Future<Map<String, Object?>>? _ticking;

  /// Starts the periodic upkeep.
  void begin({Duration every = const Duration(seconds: 15)}) {
    _timer ??= Timer.periodic(every, (_) => unawaited(tick()));
    unawaited(tick());
  }

  /// Brings the roster, the endpoint and the outbox up to date, and the
  /// page's state with them. Calls in flight are shared.
  Future<void> tick() async {
    if (_acting) return;
    try {
      if (_pref(idPref) == null && _pref(secretPref) == null) {
        _show(await inspect());
        return;
      }
      await (_ticking ??= _call(
        null,
        const {},
      ).whenComplete(() => _ticking = null));
    } catch (e) {
      _show(const {'available': false});
    }
  }

  /// Runs a Friends page action ([friendAction]); throws
  /// [FriendActionRefused] in the words the page shows.
  Future<Map<String, Object?>> act(
    String action, [
    Map<String, Object?> body = const {},
  ]) async {
    if (_acting) {
      throw const FriendActionRefused('Another action is in progress.');
    }
    _acting = true;
    try {
      await _ticking;
      if (action == 'name') {
        await inspect();
        await logins.ensureKey();
      }
      final r = await _call(action, body);
      if (r['available'] != true) throw _notReady;
      if (r['refused'] case final String why) {
        throw FriendActionRefused(why, (r['status'] as num?)?.toInt() ?? 409);
      }
      return r;
    } finally {
      _acting = false;
    }
  }

  /// The household key moved to an older one: the identity follows.
  Future<void> reseal(HouseholdKey from, HouseholdKey to) async {
    try {
      await _call('reseal', {'from': from.encode(), 'to': to.encode()});
    } catch (e) {
      debugPrint('friends reseal: ${e.runtimeType}');
    }
  }

  Future<({String id, String secret})?> _keys() async {
    final l = lib;
    if (l == null) return null;
    final id = _pref(idPref);
    var secret = _secret;
    if (secret == null) {
      final stored = _pref(secretPref);
      if (stored is String && stored.isNotEmpty) {
        try {
          secret = vault == null ? stored : await vault!.open(stored);
        } catch (_) {}
      }
    }
    if (id is String && isKeyHex(id) && secret != null) {
      return (id: id, secret: _secret = secret);
    }
    // Never replace an existing identity when Keychain is unavailable.
    if (id != null || _pref(secretPref) != null) throw _notReady;
    final k = l.keygen();
    final newId = k['id'], newSecret = k['secret'];
    if (newId is! String || newSecret is! String) return null;
    await _savePref(
      secretPref,
      vault == null ? newSecret : await vault!.seal(newSecret),
    );
    await _savePref(idPref, newId);
    return (id: newId, secret: _secret = newSecret);
  }

  Future<Map<String, Object?>> _call(
    String? action,
    Map<String, Object?> body,
  ) async {
    final repo = repository();
    if (repo == null || !repo.writable) throw _notReady;
    final keys = await _keys();
    if (keys == null) {
      _show(const {'available': false});
      return state;
    }
    final r = await repo.friends(
      _job(
        keys.id,
        keys.secret,
        (await logins.key())?.encode(),
        relay?.call(),
        lib!.path,
        action,
        jsonEncode(body),
      ),
    );
    final shown = Map<String, Object?>.of(r)
      ..remove('refused')
      ..remove('status')
      ..remove('link')
      ..remove('svg')
      ..remove('added');
    _show(shown);
    return r;
  }

  void _show(Map<String, Object?> s) {
    if (jsonEncode(s) == jsonEncode(state)) return;
    state = s;
    notifyListeners();
  }

  /// Stops the endpoint (the app is closing).
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    final repo = repository();
    if (repo == null || !repo.writable) return;
    try {
      await repo.friends(_stopJob());
    } catch (_) {}
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

// ── On the database isolate ──
//
// Built in top-level functions so the closures carry only strings.

Future<Map<String, Object?>> _inspect(Database db) async {
  final store = FriendStore(catalogueOf(db));
  return {
    'available': true,
    'name': store.householdName,
    'identity': store.identityPublic,
    'relay_only': store.relayOnly,
    'friends': [
      for (final f in store.friends)
        {
          'identity': f.identity,
          'name': f.name,
          'state': f.state.name,
          'grants': f.grants.toJson(),
        },
    ],
  };
}

Future<Map<String, Object?>> Function(Database) _job(
  String id,
  String secret,
  String? key,
  String? relay,
  String libPath,
  String? action,
  String body,
) =>
    (db) => _run(db, id, secret, key, relay, libPath, action, body);

Future<Map<String, Object?>> Function(Database) _stopJob() => (db) async {
  final w = _held[db];
  _held[db] = null;
  await w?.rt.close();
  return const {};
};

final _held = Expando<_WorkerFriends>('friends');

class _WorkerFriends {
  _WorkerFriends(this.lib, this.id);
  final P2pLib lib;
  final String id;
  late final FriendsRuntime rt;
  HouseholdKey? key;
  String? relay;
  String? secret;
}

Future<Map<String, Object?>> _run(
  Database db,
  String id,
  String secret,
  String? key,
  String? relay,
  String libPath,
  String? action,
  String body,
) async {
  var w = _held[db];
  if (w != null && w.id != id) {
    // A new friend key (the old secret was lost): start over with it.
    _held[db] = null;
    await w.rt.close();
    w = null;
  }
  if (w == null) {
    final p2p = P2pLib.open([libPath]);
    if (p2p == null) return const {'available': false};
    final made = w = _WorkerFriends(p2p, id);
    final friendLib = FriendLib.of(p2p);
    made.rt = FriendsRuntime(
      store: FriendStore(catalogueOf(db)),
      deviceKey: id,
      role: DeviceRole.phone,
      householdKey: () => made.key,
      relay: () => made.relay,
      invitationsOnly: true,
      start: friendLib == null
          ? null
          : ({required allow, required open, required relayOnly}) async =>
                _Port(
                  await friendLib.start(
                    secret: made.secret!,
                    allow: allow,
                    open: open,
                    relay: made.relay,
                    relayOnly: relayOnly,
                  ),
                ),
    );
    _held[db] = made;
  }
  w
    ..key = HouseholdKey.decode(key)
    ..relay = relay
    ..secret = secret;
  final rt = w.rt;
  // A phone makes the household key when it names the household.
  Map<String, Object?> shown() => {...rt.toJson(), 'can_sign': true};
  final args = (jsonDecode(body) as Map).cast<String, Object?>();
  switch (action) {
    case null:
      await rt.tick();
      return shown();
    case 'reseal':
      final from = HouseholdKey.decode(args['from'] as String?);
      final to = HouseholdKey.decode(args['to'] as String?);
      if (from != null && to != null) await rt.store.reseal(from, to);
      await rt.tick();
      return shown();
  }
  try {
    // A phone joining a named household must first receive its key via
    // pairing. Refused here so it crosses the DbWorker as a refusal.
    if (action == 'add' && w.key == null) {
      throw const FriendActionRefused('Sync your household key first.');
    }
    final extra = await friendAction(rt, action, args, qrSvg: w.lib.qrSvg);
    await rt.tick();
    return {...shown(), ...extra};
  } on FriendActionRefused catch (e) {
    return {...shown(), 'refused': e.message, 'status': e.status};
  }
}

/// maian_p2p's friend endpoint as the runtime's port.
class _Port implements FriendEndpointPort {
  _Port(this._ep);
  final FriendEndpoint _ep;

  @override
  String get id => _ep.id;

  @override
  bool get stopped => _ep.stopped;

  @override
  void set(Map<String, Object?> gate) {
    try {
      _ep.set(gate);
    } on FriendHandleLost {
      throw const FriendEndpointGone();
    }
  }

  @override
  void serve(Future<List<int>> Function(String, List<int>) handler) =>
      _ep.serve(handler);

  @override
  Future<List<int>> request(
    String key,
    List<int> body, {
    String? relay,
  }) async {
    try {
      return await _ep.request(key, body, relay: relay);
    } on FriendHandleLost {
      throw const FriendEndpointGone();
    }
  }

  @override
  Future<void> stop() => _ep.stop();
}
