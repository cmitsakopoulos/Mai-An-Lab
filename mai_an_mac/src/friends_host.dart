import 'dart:async';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/friends.dart';
import 'package:mai_an_core/household_logins.dart';

import 'home.dart';
import 'shared.dart';

/// Friends on this computer (PLAN_FRIENDS F1): its own friend key, kept in
/// the settings next to the tunnel's, and the [FriendsRuntime] the phone
/// runs too. The runtime is made once the catalogue opens and made again
/// when this computer's role changes (a server can't sign rosters).
class FriendsHost {
  FriendsHost({
    required this.settings,
    required this.catalogue,
    required this.role,
    required this.householdKey,
    required this.libraryCandidates,
    this.relay,
    this.log,
    this.onChange,
    this.onCard,
    this.onPreset,
    this.onShared,
    this.onListenNote,
    this.onText,
  });

  final Settings settings;
  final Catalogue? Function() catalogue;
  final DeviceRole Function() role;
  final HouseholdKey? Function() householdKey;
  final List<String> Function() libraryCandidates;
  final String? Function()? relay;
  final void Function(String)? log;

  /// Something the Friends card shows changed, or the tunnel's deny list.
  final void Function()? onChange;

  /// A friend sent a song.
  final void Function(String from, SongCard card)? onCard;

  /// A friend sent an EQ or Punch preset (F7).
  final void Function(String from, SoundPreset preset)? onPreset;

  /// A friend shared a playlist.
  final void Function(String from, String title)? onShared;

  /// Something about listening along, in words.
  final void Function(String text)? onListenNote;

  /// A friend wrote (Together T0): their identity, name and the message.
  final void Function(String identity, String from, FriendText text)? onText;

  int _wake = 0;

  /// Bumped when the page player should report now (listening along).
  int get listenWake => _wake;

  /// Whether the page player reports to the friends runtime: someone may
  /// see what plays here, or a listen-along is on.
  bool get listenOn {
    final rt = _rt;
    if (rt == null || role() == DeviceRole.server) return false;
    if (_listenRev != _rev) {
      _listenRev = _rev;
      _listenOn =
          rt.listen.following ||
          rt.listen.leading ||
          rt.store.friends.any((f) => f.isFriend && f.grants.nowPlaying);
    }
    return _listenOn;
  }

  int _listenRev = -1;
  bool _listenOn = false;

  FriendsRuntime? _rt;
  DeviceRole? _rtRole;
  StreamSubscription<void>? _sub;
  P2pLib? _p2p;
  FriendLib? _lib;
  bool _libTried = false;
  int _rev = 0;

  /// Bumped on every change, for the page's state (`friends.rev`).
  int get rev => _rev;

  FriendsRuntime? get runtime => _rt;

  /// Song cards not opened yet.
  int get unread => _rt?.cards.unread ?? 0;

  /// Unread messages and cards across chats (Together T6).
  int get chatUnread => _rt?.chats.unread() ?? 0;

  /// Friend requests waiting for an answer.
  int get requests =>
      _rt?.store.friends
          .where((f) => f.state == FriendState.pendingIn)
          .length ??
      0;

  /// Whether there is a friend to send a song to.
  bool get canSend => _rt?.store.friends.any((f) => f.isFriend) ?? false;

  int _sharedRev = -1;
  ({int unseen, bool editable}) _shared = (unseen: 0, editable: false);

  /// Shared playlists from friends: how many changed since last opened, and
  /// whether one lets this household add songs. Worked out once per [rev].
  ({int unseen, bool editable}) get shared {
    final rt = _rt;
    if (rt == null) return (unseen: 0, editable: false);
    if (_sharedRev != _rev) {
      _sharedRev = _rev;
      try {
        final inc = rt.shares.incoming();
        _shared = (
          unseen: inc.where((c) => c['new'] == true).length,
          editable: inc.any(
            (c) => c['editable'] == true && c['state'] == 'shared',
          ),
        );
      } catch (_) {
        _shared = (unseen: 0, editable: false);
      }
    }
    return _shared;
  }

  int _hubRev = -1;
  ({int friends, String? lastName, String? last}) _hub = (
    friends: 0,
    lastName: null,
    last: null,
  );

  /// The Hub's tiles (PLAN_5.3_HUB_POLISH H3): how many friends, and the
  /// newest chat line. Worked out once per [rev].
  ({int friends, String? lastName, String? last}) get hubFacts {
    final rt = _rt;
    if (rt == null) return (friends: 0, lastName: null, last: null);
    if (_hubRev != _rev) {
      _hubRev = _rev;
      try {
        final n = rt.store.friends.where((f) => f.isFriend).length;
        String? name, last;
        for (final c in rt.chats.list()) {
          if (c['last'] case final String l when l.isNotEmpty) {
            name = c['last_out'] == true ? 'You' : '${c['name'] ?? ''}';
            last = l;
            break;
          }
        }
        _hub = (friends: n, lastName: name, last: last);
      } catch (_) {
        _hub = (friends: 0, lastName: null, last: null);
      }
    }
    return _hub;
  }

  /// Takes household device [uid] off the friend roster: it was unpaired
  /// here. The next tick signs a roster without it and suggests a new key.
  void forgetDevice(String uid) {
    final rt = _rt;
    if (rt == null || uid == rt.store.deviceUid) return;
    if (rt.store.removeDevice(uid)) unawaited(tick());
  }

  /// Every other household device was unpaired (pairing reset).
  void forgetOtherDevices() {
    final rt = _rt;
    if (rt == null) return;
    var any = false;
    for (final uid in rt.store.deviceUids) {
      if (uid != rt.store.deviceUid && rt.store.removeDevice(uid)) any = true;
    }
    if (any) unawaited(tick());
  }

  /// Tried, and the link library would not load: friends can't run here.
  bool get libraryMissing => _libTried && _p2p == null;

  /// The loaded library, for QR codes.
  P2pLib? get p2p => _p2p;

  /// The friend key's public half, made on first use.
  String? get deviceKey => settings.get('friend_id') as String?;

  FriendLib? get _friendLib {
    if (_libTried) return _lib;
    _libTried = true;
    final p2p = _p2p = P2pLib.open(libraryCandidates());
    return _lib = p2p == null ? null : FriendLib.of(p2p);
  }

  /// Makes (or remakes, after a role change) the runtime once the
  /// catalogue is open, then brings it up to date.
  Future<void> tick({bool wait = true}) async {
    final cat = catalogue();
    if (cat == null) return;
    final r = role();
    if (_rt != null && _rtRole != r) await stop();
    var rt = _rt;
    if (rt == null) {
      final made = _make(cat, r);
      if (made == null) return;
      rt = _rt = made;
      _rtRole = r;
      // Pages that drew "starting" look again.
      _rev++;
      onChange?.call();
      rt.onCard = onCard;
      rt.onPreset = onPreset;
      rt.onShared = onShared;
      rt.onListenNote = onListenNote;
      rt.onText = onText;
      rt.onListenWake = () {
        _wake++;
        onChange?.call();
      };
      _sub = rt.changes.listen((_) {
        _rev++;
        onChange?.call();
      });
    }
    await rt.tick(wait: wait);
  }

  FriendsRuntime? _make(Catalogue cat, DeviceRole r) {
    final lib = _friendLib;
    var id = deviceKey;
    final secret = settings.get('friend_secret');
    if (id == null || secret is! String) {
      final p2p = _p2p;
      // No library: friends can't run here; nothing to register.
      if (p2p == null) return null;
      final k = p2p.keygen();
      if (k['secret'] is! String || k['id'] is! String) return null;
      settings.set('friend_secret', k['secret']);
      settings.set('friend_id', k['id']);
      id = k['id']! as String;
    }
    return FriendsRuntime(
      store: FriendStore(cat),
      deviceKey: id,
      role: r,
      householdKey: householdKey,
      relay: relay,
      log: log,
      // The server never plays (5.0 D2): nothing to show or follow.
      caps: r == DeviceRole.server
          ? const [
              FriendCap.songCard,
              FriendCap.sharedPlaylist,
              FriendCap.taste,
              FriendCap.presets,
              FriendCap.message,
            ]
          : const [
              FriendCap.songCard,
              FriendCap.sharedPlaylist,
              FriendCap.nowPlaying,
              FriendCap.listenAlong,
              FriendCap.taste,
              FriendCap.presets,
              FriendCap.message,
            ],
      start: lib == null
          ? null
          : ({required allow, required open, required relayOnly}) async {
              final ep = await lib.start(
                secret: settings.get('friend_secret')! as String,
                allow: allow,
                open: open,
                relay: relay?.call(),
                relayOnly: relayOnly,
              );
              return _Port(ep);
            },
    );
  }

  /// This computer's network changed or it woke (LinkWatch): the friend
  /// endpoint re-checks its paths, and what waits for friends goes now.
  Future<void> networkChanged({bool online = true}) async =>
      _rt?.networkChanged(online: online);

  /// Household catalogue sync arrived (PLAN_FRIENDS P2): pick up synced
  /// invites or queued handshakes and deliver at once.
  Future<void> syncArrived() async => _rt?.syncArrived();

  /// The household key changed for an older one: the identity follows.
  Future<void> reseal(HouseholdKey from, HouseholdKey to) async {
    final cat = catalogue();
    if (cat == null) return;
    await FriendStore(cat).reseal(from, to);
  }

  /// Friend keys the household tunnel refuses (section 5).
  Set<String> get deniedTunnelKeys => _rt?.deniedTunnelKeys ?? const {};

  /// What the Friends card shows.
  Map<String, Object?> toJson() => {
    ...?_rt?.toJson(),
    // Only a library that would not load is "can't run here"; before the
    // catalogue opens (just after start) the runtime is still coming.
    if (_rt == null && libraryMissing) 'available': false,
    if (_rt == null && !libraryMissing) 'starting': true,
    // A Companion makes the household key when it names the household.
    if (_rt != null) 'can_sign': role() != DeviceRole.server,
    'rev': _rev,
  };

  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    final rt = _rt;
    _rt = null;
    await rt?.close();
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
  Future<List<int>> request(String key, List<int> body, {String? relay}) async {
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
