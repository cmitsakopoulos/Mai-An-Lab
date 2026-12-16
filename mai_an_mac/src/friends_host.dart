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
  Future<void> tick() async {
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
      _sub = rt.changes.listen((_) {
        _rev++;
        onChange?.call();
      });
    }
    await rt.tick();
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
    if (_rt == null) 'available': false,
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

/// The invite as JSON for the page: the link and its QR code.
Map<String, Object?> friendInviteJson(String link, P2pLib? lib) {
  String? svg;
  try {
    svg = lib?.qrSvg(link);
  } catch (_) {}
  return {'link': link, 'svg': ?svg};
}

/// [e] as the words the Friends card shows.
String friendErrorText(Object e) => switch (e) {
  FriendNameNeeded() => 'Name your household first',
  FriendProtocolError(reason: 'not_open') =>
    'That invite has run out or was closed. Ask for a new one.',
  FriendProtocolError(reason: 'self') => "That's this household's own invite",
  FriendProtocolError(reason: 'not_an_invite') =>
    "That isn't a Mai An friend invite",
  FriendProtocolError(reason: 'bad_roster') => "That invite couldn't be checked",
  FriendProtocolError(:final reason) => 'Refused: $reason',
  FriendUnreachable() =>
    "Couldn't reach them. The device that showed the invite must be online.",
  StateError(:final message) => message,
  _ => '$e',
};
