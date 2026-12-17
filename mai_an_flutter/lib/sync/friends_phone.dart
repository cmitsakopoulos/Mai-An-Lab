import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart' show DeviceRole;
import 'package:mai_an_core/friends.dart';
import 'package:mai_an_core/household_logins.dart' show HouseholdKey;
import 'package:sqlite3/sqlite3.dart';

import '../data/catalogue_sync.dart' show catalogueOf;
import '../data/library_repository.dart';
import '../data/library_sync_jobs.dart' show songUidAtJob;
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
  }) : _pref = pref,
       _savePref = savePref,
       _libOf = lib ?? P2pLib.platform;

  final LibraryRepository? Function() repository;
  final HouseholdLoginBridge logins;
  final Object? Function(String) _pref;
  final Future<void> Function(String, Object?) _savePref;
  final SecretVault? vault;

  /// The household's own relay, or null for n0's.
  final String? Function()? relay;
  final P2pLib? Function() _libOf;

  /// Plays song [uid] (a friend's song card), from [startMs] when given;
  /// set by the app shell, which has the player.
  Future<void> Function(String uid, int? startMs)? playSong;

  /// Opens Search on [query] ("Find this" on a card the library lacks).
  void Function(String query)? findOnline;

  /// Says when song cards arrive; the app shell sends it as a notice.
  void Function(int fresh)? onNewCards;

  /// Plays songs [uids] (a friend's shared playlist) from [index]; set by
  /// the app shell.
  Future<void> Function(List<String> uids, int index)? playSongs;

  /// Says when friends share playlists or change shared ones.
  void Function(int fresh)? onNewShared;

  /// The running app's friends, for screens built without the sync
  /// manager (Now playing); set by the app shell.
  static PhoneFriends? active;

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
  Future<Map<String, Object?>>? _ticking;

  /// Starts the periodic upkeep.
  void begin({Duration every = const Duration(seconds: 15)}) {
    _timer ??= Timer.periodic(every, (_) => unawaited(tick()));
    unawaited(tick());
  }

  /// Brings the roster, the endpoint and the outbox up to date, and the
  /// page's state with them. Calls in flight are shared.
  Future<void> tick() async {
    try {
      await (_ticking ??= _call(
        null,
        const {},
      ).whenComplete(() => _ticking = null));
    } catch (e) {
      debugPrint('friends: ${e.runtimeType}');
    }
  }

  /// Runs a Friends page action ([friendAction]); throws
  /// [FriendActionRefused] in the words the page shows.
  Future<Map<String, Object?>> act(
    String action, [
    Map<String, Object?> body = const {},
  ]) async {
    // The identity is sealed under the household key: a phone that never
    // had one makes it when it names the household.
    if (action == 'name') await logins.ensureKey();
    final r = await _call(action, body);
    if (r['refused'] case final String why) {
      throw FriendActionRefused(why, (r['status'] as num?)?.toInt() ?? 409);
    }
    return r;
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
    // A new friend key: none yet, or the sealed one can't be opened (the
    // Keystore was reset). Friends learn the new one from the next roster.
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
    if (repo == null || !repo.writable) return state;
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
      ..remove('added')
      ..remove('inbox')
      ..remove('sent')
      ..remove('held');
    _show(shown);
    return r;
  }

  void _show(Map<String, Object?> s) {
    if (jsonEncode(s) == jsonEncode(state)) return;
    final was = (state['unread'] as num?)?.toInt();
    final now = (s['unread'] as num?)?.toInt() ?? 0;
    // Not on the first look: cards from before the app started are
    // counted on the Friends page, not announced.
    if (was != null && now > was) onNewCards?.call(now - was);
    final wasShared = (state['shared_new'] as num?)?.toInt();
    final nowShared = (s['shared_new'] as num?)?.toInt() ?? 0;
    if (wasShared != null && nowShared > wasShared) {
      onNewShared?.call(nowShared - wasShared);
    }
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
      caps: const [FriendCap.songCard, FriendCap.sharedPlaylist],
      householdKey: () => made.key,
      relay: () => made.relay,
      log: (m) => debugPrint('friends: $m'),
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
  // The library names a song by its file's path; grey rows by their uid.
  if (action == 'send' && args['song_uid'] == null) {
    final path = args['path'];
    final uid = path is String ? songUidAtJob(db, path) : null;
    if (uid == null) {
      return {
        ...shown(),
        'refused': 'That song is no longer in the library',
        'status': 409,
      };
    }
    args['song_uid'] = uid;
  }
  // Same for a song added to a friend's shared playlist.
  final change = args['change'];
  if (action == 'shared/edit' &&
      change is Map &&
      change['op'] == 'add' &&
      change['song_uid'] == null) {
    final path = change['path'];
    final uid = path is String ? songUidAtJob(db, path) : null;
    if (uid == null) {
      return {
        ...shown(),
        'refused': 'That song is no longer in the library',
        'status': 409,
      };
    }
    args['change'] = {...change.cast<String, Object?>(), 'song_uid': uid}
      ..remove('path');
  }
  try {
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
  void set(Map<String, Object?> gate) => _ep.set(gate);

  @override
  void serve(Future<List<int>> Function(String, List<int>) handler) =>
      _ep.serve(handler);

  @override
  Future<List<int>> request(String key, List<int> body, {String? relay}) =>
      _ep.request(key, body, relay: relay);

  @override
  Future<void> stop() => _ep.stop();
}
