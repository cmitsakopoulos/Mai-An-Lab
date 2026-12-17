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

  /// This phone's EQ and Punch presets that can be sent (F7); set at
  /// startup from the sound settings.
  Future<List<Map<String, Object?>>> Function()? sendablePresets;

  /// Saves a friend's EQ preset here, or uses their Punch settings (F7).
  Future<void> Function(Map<String, Object?> preset)? usePreset;

  /// Opens the Together tab (from Settings → Friends).
  VoidCallback? openTogether;

  /// Says when friends send presets.
  void Function(int fresh)? onNewPresets;

  /// Says when friends share playlists or change shared ones.
  void Function(int fresh)? onNewShared;

  /// The player as it is now (F4): its path ('' when nothing), the song's
  /// uid when it streams, the position and whether it plays.
  ({String path, String? songUid, int posMs, bool playing}) Function()?
  playerNow;

  /// Carries out a listen-along order (`op`, `song_uid`, `pos`,
  /// `playing`); [ageMs] since `pos` was right.
  Future<void> Function(Map<String, Object?> order, int ageMs)? obey;

  /// Says something about listening along (someone joined, it ended).
  void Function(String text)? onListenNote;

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
      ..remove('held')
      ..remove('taste')
      ..remove('songs')
      ..remove('chats')
      ..remove('thread');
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
    final wasPresets = (state['presets_new'] as num?)?.toInt();
    final nowPresets = (s['presets_new'] as num?)?.toInt() ?? 0;
    if (wasPresets != null && nowPresets > wasPresets) {
      onNewPresets?.call(nowPresets - wasPresets);
    }
    final wasNote = ((state['listen'] as Map?)?['note'] as Map?)?['seq'];
    final note = (s['listen'] as Map?)?['note'] as Map?;
    if (note != null && wasNote != null && note['seq'] != wasNote) {
      onListenNote?.call('${note['text']}');
    } else if (note != null && wasNote == null && state.containsKey('listen')) {
      onListenNote?.call('${note['text']}');
    }
    final wasOn = state['listen_on'] == true;
    state = s;
    notifyListeners();
    if (!wasOn && s['listen_on'] == true) unawaited(report());
  }

  // ── The player, for now playing and listening along (F4) ──

  Timer? _reportSoon;
  Timer? _reportNext;
  bool _reporting = false;
  bool _reportAgain = false;

  /// The player changed: tell the friends runtime soon.
  void playerChanged() {
    if (state['listen_on'] != true || _reportSoon != null) return;
    _reportSoon = Timer(const Duration(milliseconds: 300), () {
      _reportSoon = null;
      unawaited(report());
    });
  }

  /// Tells the friends runtime what plays here and carries out what it
  /// answers while listening along. Then again as often as it asks, or
  /// every 10 s while playing (followers join a leader between changes).
  Future<void> report() async {
    if (state['listen_on'] != true) return;
    final now = playerNow?.call();
    if (now == null) return;
    if (_reporting) {
      _reportAgain = true;
      return;
    }
    _reporting = true;
    _reportNext?.cancel();
    int? every;
    try {
      final repo = repository();
      final keys = await _keys();
      if (repo == null || !repo.writable || keys == null) return;
      final r = await repo.friends(
        _job(
          keys.id,
          keys.secret,
          (await logins.key())?.encode(),
          relay?.call(),
          lib!.path,
          'player',
          jsonEncode({
            'path': now.path,
            'song_uid': ?now.songUid,
            'pos': now.posMs,
            'playing': now.playing,
          }),
        ),
      );
      every = (r['every_ms'] as num?)?.toInt();
      if (r['listen'] case final Map<String, Object?> l) {
        _show({...state, 'listen': l});
      }
      if (r['order'] case final Map<String, Object?> o) {
        // Worked out on this phone's clock, a moment ago.
        final at = (o['at'] as num?)?.toInt() ?? 0;
        final age = DateTime.now().millisecondsSinceEpoch - at;
        await obey?.call(o, age.clamp(0, 5000));
      }
    } catch (e) {
      debugPrint('friends player: ${e.runtimeType}');
    } finally {
      _reporting = false;
    }
    if (_reportAgain) {
      _reportAgain = false;
      unawaited(report());
      return;
    }
    every ??= now.playing ? 10000 : null;
    if (every != null) {
      _reportNext = Timer(Duration(milliseconds: every), () {
        unawaited(report());
      });
    }
  }

  /// Stops the endpoint (the app is closing).
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    _reportSoon?.cancel();
    _reportNext?.cancel();
    final repo = repository();
    if (repo == null || !repo.writable) return;
    try {
      await repo.friends(_stopJob());
    } catch (_) {}
  }

  @override
  void dispose() {
    _timer?.cancel();
    _reportSoon?.cancel();
    _reportNext?.cancel();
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
      caps: const [
        FriendCap.songCard,
        FriendCap.sharedPlaylist,
        FriendCap.nowPlaying,
        FriendCap.listenAlong,
        FriendCap.taste,
        FriendCap.presets,
        FriendCap.message,
      ],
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
  // The player's report (F4): light, several times a minute at most.
  if (action == 'player') {
    final path = args['path'];
    final uid =
        args['song_uid'] as String? ??
        (path is String && path.isNotEmpty ? songUidAtJob(db, path) : null);
    final step = rt.listen.report(
      PlayerNow(
        songUid: uid,
        posMs: (args['pos'] as num?)?.toInt() ?? 0,
        playing: args['playing'] == true && uid != null,
      ),
    );
    return {...step.toJson(), 'listen': rt.listen.toJson()};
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
