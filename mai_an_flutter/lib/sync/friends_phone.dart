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
  final Future<void> _ready;

  /// Completes once the library has opened (or failed to): an invite link
  /// that cold-started the app waits for it, so its request never meets a
  /// database that isn't there yet. Never throws.
  Future<void> whenReady() => _ready.then((_) {}, onError: (_) {});

  /// A friend invitation is on screen: a second link waits its turn
  /// rather than replace it under the user's finger.
  bool previewing = false;

  /// Plays song [uid] (a friend's song card), from [startMs] when given;
  /// set by the app shell, which has the player.
  Future<void> Function(String uid, int? startMs)? playSong;

  /// Opens Search on [query] ("Find this" on a card the library lacks).
  void Function(String query)? findOnline;

  /// Something from a friend worth a notification (Together, T5); the
  /// app shell posts it. Kinds off and muted friends are already left out.
  void Function(FriendNotice n)? onNotice;

  /// Whose chat is open on screen: their messages aren't announced.
  String? chatOnScreen;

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

  /// What the Friends page shows (the Companion's `/api/friends`). Until
  /// the first tick it is starting: "can't run" is only for a library that
  /// would not load.
  Map<String, Object?> state = const {'starting': true};
  Timer? _timer;
  String? _secret;
  bool _mutating = false;
  static const _notReady = FriendActionRefused(
    'Friends is unavailable. Check the library and try again.',
  );
  Future<Map<String, Object?>>? _ticking;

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

  /// Starts the periodic upkeep.
  void begin({Duration every = const Duration(seconds: 15)}) {
    _timer ??= Timer.periodic(every, (_) => unawaited(tick()));
    unawaited(tick());
  }

  /// Brings the roster, the endpoint and the outbox up to date, and the
  /// page's state with them. Calls in flight are shared.
  Future<void> tick() async {
    if (_mutating) return;
    try {
      if (_pref(idPref) == null && _pref(secretPref) == null) {
        final seen = await inspect();
        final friends = seen['friends'] as List?;
        final invites = seen['invites'] as List?;
        if ((friends == null || friends.isEmpty) &&
            (invites == null || invites.isEmpty)) {
          _show(seen);
          return;
        }
      }
      await (_ticking ??= _call(
        null,
        const {},
      ).whenComplete(() => _ticking = null));
    } catch (e) {
      debugPrint('friends: ${e.runtimeType}');
      if (state['starting'] == true) {
        _show(const {'available': false});
      }
    }
  }

  static const _serializedActions = {
    'name',
    'add',
    'accept',
    'invite',
    'revoke',
    'cancel',
    'retry',
  };

  /// The OS says the network changed: the friend endpoint re-checks its
  /// paths now, and while [online] what waits for friends goes at once.
  Future<void> networkChanged({bool online = true}) =>
      _quiet('network', {'online': online});

  Future<void>? _resuming;

  /// The app came on screen: the outbox goes now (an acceptance or a
  /// request queued while the other side was away), instead of at the
  /// next five-minute round, and a dropped endpoint is replaced. A show
  /// while one is in flight shares it.
  Future<void> resumed() => _resuming ??= _quiet(
    'resumed',
    const {},
  ).whenComplete(() => _resuming = null);

  /// Household catalogue sync arrived from another device (PLAN_FRIENDS P2):
  /// pick up synced invites or queued handshakes and deliver at once.
  Future<void> syncArrived() => _quiet('sync', const {});

  /// Runs [action] for upkeep, never throwing (nothing to show).
  Future<void> _quiet(String action, Map<String, Object?> body) async {
    try {
      await _call(action, body);
    } catch (e) {
      debugPrint('friends $action: ${e.runtimeType}');
    }
  }

  /// Runs a Friends page action ([friendAction]); throws
  /// [FriendActionRefused] in the words the page shows.
  Future<Map<String, Object?>> act(
    String action, [
    Map<String, Object?> body = const {},
  ]) async {
    if (action == 'chats' &&
        _pref(idPref) == null &&
        _pref(secretPref) == null) {
      final list = state['friends'] as List?;
      if (list == null || list.isEmpty) return const {'chats': []};
    }
    final exclusive = _serializedActions.contains(action);
    if (exclusive && _mutating) {
      throw const FriendActionRefused('Another action is in progress.');
    }
    if (exclusive) _mutating = true;
    try {
      if (exclusive) await _ticking;
      // The identity is sealed under the household key: a phone that never
      // had one makes it when it names the household.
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
      if (exclusive) _mutating = false;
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
      ..remove('invite')
      ..remove('added')
      ..remove('delivered')
      ..remove('mutual')
      ..remove('accepted')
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
    final prior = state;
    if (s['available'] == true && _replies.isNotEmpty) {
      unawaited(_sendReplies());
    }
    final wasChats = (state['chat_unread'] as num?)?.toInt();
    final nowChats = (s['chat_unread'] as num?)?.toInt();
    if (s['available'] == true && nowChats != null && nowChats != wasChats) {
      // After this state is shown: the chats call shows it again.
      scheduleMicrotask(() => unawaited(_announceChats()));
    }
    final wasShared = (state['shared_new'] as num?)?.toInt();
    final nowShared = (s['shared_new'] as num?)?.toInt() ?? 0;
    if (wasShared != null && nowShared > wasShared && _wants(s, 'playlist')) {
      onNewShared?.call(nowShared - wasShared);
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
    if (prior['available'] == true) {
      _announceRequests(prior, s);
      _announcePlaying(prior, s);
    }
    if (!wasOn && s['listen_on'] == true) unawaited(report());
  }

  // ── Notifications (Together, T5) ──

  /// Unread per friend as last announced; null until the first look,
  /// which only takes note (what came before the app started is counted
  /// in Together, not announced).
  Map<String, int>? _unreadSeen;
  bool _announcing = false;
  bool _announceAgain = false;
  final _playingSince = <String, int>{};

  /// Whether notices of [kind] are on, and from [friend] when given.
  @visibleForTesting
  static bool wants(Map<String, Object?> s, String kind, [String? friend]) =>
      _wants(s, kind, friend);

  static bool _wants(Map<String, Object?> s, String kind, [String? friend]) {
    final n = s['notify'];
    if (n is! Map) return true;
    if ((n['off'] as List?)?.contains(kind) ?? false) return false;
    return friend == null ||
        !((n['muted'] as List?)?.contains(friend) ?? false);
  }

  /// The number Together's tab shows: unread chats and friend requests.
  int get badge =>
      ((state['chat_unread'] as num?)?.toInt() ?? 0) +
      [
        for (final f in (state['friends'] as List?) ?? const [])
          if (f is Map && f['state'] == 'pendingIn') f,
      ].length;

  Future<void> _announceChats() async {
    if (_announcing) {
      _announceAgain = true;
      return;
    }
    _announcing = true;
    try {
      do {
        _announceAgain = false;
        final rows = ((await act('chats'))['chats'] as List?) ?? const [];
        final seen = _unreadSeen;
        final next = <String, int>{};
        for (final r in rows.whereType<Map<Object?, Object?>>()) {
          final id = '${r['identity']}';
          final unread = (r['unread'] as num?)?.toInt() ?? 0;
          next[id] = unread;
          if (seen == null) continue;
          final before = seen[id] ?? 0;
          if (unread == 0 && before > 0) {
            onNotice?.call(FriendNotice.clear(id));
          }
          if (unread <= before || r['last_out'] == true) continue;
          final song = r['last_type'] == FriendType.songCard;
          final kind = song ? 'song' : 'message';
          if (id == chatOnScreen || !_wants(state, kind, id)) continue;
          final name = '${r['name'] ?? 'A friend'}';
          final last = '${r['last'] ?? ''}';
          onNotice?.call(
            FriendNotice(
              kind: kind,
              friend: id,
              title: unread > 1 ? '$name ($unread)' : name,
              body: song
                  ? 'Sent you ${last.replaceFirst('♪ ', '')}'
                  : last.split('\n').first,
              play: r['last_play'] as String?,
            ),
          );
        }
        _unreadSeen = next;
      } while (_announceAgain);
    } catch (e) {
      debugPrint('friends notices: ${e.runtimeType}');
    } finally {
      _announcing = false;
    }
  }

  void _announceRequests(Map<String, Object?> was, Map<String, Object?> now) {
    if (!_wants(now, 'request')) return;
    Set<String> asking(Map<String, Object?> s) => {
      for (final f in (s['friends'] as List?) ?? const [])
        if (f is Map && f['state'] == 'pendingIn') '${f['identity']}',
    };
    final before = asking(was);
    for (final f in (now['friends'] as List?) ?? const []) {
      if (f is! Map || f['state'] != 'pendingIn') continue;
      final id = '${f['identity']}';
      if (before.contains(id)) continue;
      onNotice?.call(
        FriendNotice(
          kind: 'request',
          friend: id,
          title: 'Friends',
          body:
              '${f['name'] ?? f['household'] ?? 'Someone'} wants to be friends',
        ),
      );
    }
  }

  /// A friend starting to play something you can listen along to: at
  /// most once an hour each, so a playlist isn't a stream of notices.
  void _announcePlaying(Map<String, Object?> was, Map<String, Object?> now) {
    final before = {
      for (final x in (was['now'] as List?) ?? const [])
        if (x is Map && x['playing'] == true) '${x['friend']}',
    };
    final t = DateTime.now().millisecondsSinceEpoch;
    for (final x in (now['now'] as List?) ?? const []) {
      if (x is! Map || x['playing'] != true || x['can_listen'] != true) {
        continue;
      }
      final id = '${x['friend']}';
      if (before.contains(id)) continue;
      if (t - (_playingSince[id] ?? 0) <
          const Duration(hours: 1).inMilliseconds) {
        continue;
      }
      if (!_wants(now, 'listen', id)) continue;
      final listen = now['listen'];
      if (listen is Map && (listen['following'] != null)) continue;
      _playingSince[id] = t;
      final song = x['song'] is Map
          ? x['song'] as Map
          : const <Object?, Object?>{};
      onNotice?.call(
        FriendNotice(
          kind: 'listen',
          friend: id,
          title: '${x['name'] ?? 'A friend'} is playing',
          body: [song['title'], song['artist']].whereType<String>().join(' · '),
        ),
      );
    }
  }

  final _replies = <(String, String)>[];

  /// A Reply typed on a message notification: sent now, or once friends
  /// are running.
  Future<void> reply(String identity, String text) async {
    if (text.trim().isEmpty) return;
    _replies.add((identity, text));
    if (state['available'] == true) await _sendReplies();
  }

  Future<void> _sendReplies() async {
    while (_replies.isNotEmpty) {
      final (id, text) = _replies.removeAt(0);
      try {
        await act('chat/send', {'identity': id, 'text': text});
        await act('chat/read', {'identity': id});
      } catch (e) {
        debugPrint('friends reply: ${e.runtimeType}');
      }
    }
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

Future<Map<String, Object?>> _inspect(Database db) async {
  final store = FriendStore(catalogueOf(db));
  final now = store.nowMs;
  return {
    'available': true,
    'can_sign': true,
    'name': store.householdName,
    'identity': store.identityPublic,
    'relay_only': store.relayOnly,
    'friends': [
      for (final f in store.friends)
        {
          'identity': f.identity,
          'name': f.name,
          'household': f.roster.name,
          'state': f.state.name,
          'grants': f.grants.toJson(),
        },
    ],
    'invites': [
      for (final i in store.invites)
        if (i.isActive(now)) {'id': i.id, 'label': i.label},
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
    case 'resumed':
      await rt.tick(deliverNow: true);
      return shown();
    case 'sync':
      await rt.syncArrived();
      return shown();
    case 'network':
      await rt.networkChanged(online: args['online'] != false);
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
      return await _ep.request(
        key,
        body,
        relay: relay,
        waitOnline: const Duration(seconds: 5),
      );
    } on FriendHandleLost {
      throw const FriendEndpointGone();
    }
  }

  @override
  Future<void> networkChanged() => _ep.networkChanged();

  @override
  Map<String, Object?> status() => _ep.status();

  @override
  Future<void> stop() => _ep.stop();
}

/// One friend notification (T5). [clear] takes a friend's card away once
/// their chat is read.
class FriendNotice {
  const FriendNotice({
    required this.kind,
    required this.friend,
    required this.title,
    required this.body,
    this.play,
  });

  const FriendNotice.clear(this.friend)
    : kind = 'clear',
      title = '',
      body = '',
      play = null;

  /// `message`, `song`, `listen`, `request` or `clear`.
  final String kind;
  final String friend;
  final String title;
  final String body;

  /// A song card's song, surely in the library: offer Play.
  final String? play;
}
