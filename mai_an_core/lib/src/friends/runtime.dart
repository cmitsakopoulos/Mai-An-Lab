import 'dart:async';
import 'dart:convert';

import '../../household_logins.dart' show HouseholdKey;
import '../roles.dart';
import 'actions.dart' show FriendActionRefused;
import 'protocol.dart';
import 'service.dart';
import 'store.dart';

/// The friend endpoint as the runtime needs it: maian_p2p's on devices
/// (`FriendEndpoint` in friend_link.dart, wrapped in one line), a loopback
/// in tests.
abstract interface class FriendEndpointPort implements FriendTransport {
  /// This device's friend key, as the endpoint runs it.
  String get id;

  /// Who is let in: `{"allow": [keys], "open": bool}`.
  void set(Map<String, Object?> gate);

  /// Answers friends' requests with [handler] until [stop].
  void serve(Future<List<int>> Function(String peer, List<int> body) handler);

  /// True once the endpoint is gone: [stop] was called, or the library
  /// dropped it underneath (its handle became unknown). The runtime then
  /// starts a new one instead of holding a dead handle.
  bool get stopped;

  Future<void> stop();
}

/// What a [FriendEndpointPort]'s [FriendEndpointPort.set] or
/// [FriendTransport.request] throws when the library no longer knows its
/// handle: nothing was sent, so the runtime starts a new endpoint and may
/// send once more.
class FriendEndpointGone implements Exception {
  const FriendEndpointGone();
  @override
  String toString() => 'friend link stopped';
}

/// Starts this device's friend endpoint with its own friend key (the host
/// keeps the secret; it never reaches the runtime).
typedef FriendEndpointStart =
    Future<FriendEndpointPort> Function({
      required List<String> allow,
      required bool open,
      required bool relayOnly,
    });

/// One device's friends, the same on the phone and the Companion: keeps
/// this device on the household's roster, signs a new roster when the
/// devices change (phones and Companions only: the server can't open the
/// identity), runs the friend endpoint only while the household has
/// friends or an invite is showing, delivers the outbox, and offers the
/// actions the Friends pages call.
class FriendsRuntime {
  FriendsRuntime({
    required this.store,
    required this.deviceKey,
    required this.role,
    required this.householdKey,
    this.start,
    this.relay,
    List<String> caps = const [],
    this.deliverEvery = const Duration(minutes: 5),
    this.log,
    this.invitationsOnly = false,
  }) {
    service = FriendService(store, transport: _Forward(this), caps: caps);
    service.onChange = _changed;
  }

  final FriendStore store;

  /// Invitation-only phones must not deliver a synced outbox or retry an
  /// acceptance in the background. Other hosts retain upstream behaviour.
  final bool invitationsOnly;

  /// This device's friend key (public): what goes on the roster.
  final String deviceKey;
  final DeviceRole role;

  /// The household key when this device has it (never on a server).
  final HouseholdKey? Function() householdKey;

  /// Null when the library has no friend endpoint (built before 5.3): the
  /// pages still show, adding says why it can't.
  final FriendEndpointStart? start;

  /// A self-hosted relay friends should reach this device through.
  final String? Function()? relay;

  /// How often the outbox is tried while friends are offline.
  final Duration deliverEvery;
  final void Function(String)? log;

  late final FriendService service;

  /// Fires after anything the Friends pages show changed.
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;

  FriendEndpointPort? _endpoint;
  bool? _endpointRelayOnly;
  String? _gateSent;
  String? _error;
  bool _rosterToPush = false;
  int _lastDeliver = 0;
  Future<void> _queue = Future.value();
  Timer? _windowEnd;
  Timer? _ticker;
  bool _closed = false;

  bool get available => start != null;
  bool get running => _endpoint?.stopped == false;

  /// Why the endpoint isn't running when it should be, or null.
  String? get error => _error;

  /// Whether this device can sign rosters and add friends: it has the
  /// household key and isn't the server.
  bool get canSign => role != DeviceRole.server && householdKey() != null;

  void _changed() {
    if (!_changes.isClosed) _changes.add(null);
  }

  Future<T> _serial<T>(Future<T> Function() f) {
    final r = _queue.then((_) => f());
    _queue = r.then((_) {}, onError: (_) {});
    return r;
  }

  /// Starts the periodic work. Call [tick] too after the catalogue syncs.
  void begin() {
    _ticker ??= Timer.periodic(deliverEvery, (_) => unawaited(tick()));
    unawaited(tick());
  }

  /// Brings everything up to date: this device on the roster, a new
  /// roster signed and pushed when it changed, the endpoint started,
  /// stopped or re-gated, and the outbox tried when due (or [deliverNow]).
  Future<void> tick({bool deliverNow = false}) => _serial(() async {
    if (_closed) return;
    try {
      store.registerDevice(
        store.deviceUid,
        key: deviceKey,
        role: role,
        relay: relay?.call(),
      );
      await _sign();
      await _applyEndpoint();
      if (_endpoint == null) return;
      if (_rosterToPush && store.roster != null) {
        _rosterToPush = false;
        await service.pushRoster(store.roster!, acceptedOnly: invitationsOnly);
      }
      final due = store.nowMs - _lastDeliver >= deliverEvery.inMilliseconds;
      if (!invitationsOnly && (deliverNow || due)) {
        _lastDeliver = store.nowMs;
        if (await service.deliver() > 0) _changed();
      }
    } catch (e) {
      log?.call('friends: $e');
    }
  });

  Future<void> _sign() async {
    final hk = householdKey();
    if (hk == null || role == DeviceRole.server) return;
    final name = store.householdName;
    if (name == null) return;
    final id = await store.ensureIdentity(hk);
    if (id == null) return;
    final before = store.roster;
    final r = await store.refreshRoster(id, name);
    if (r == null) return;
    _rosterToPush = true;
    // A device dropped from the roster may still know the identity key:
    // suggest rotating it (section 5, "A removed household member").
    if (before != null &&
        before.identity == r.identity &&
        before.devices.any((d) => !r.hasDevice(d.key))) {
      store.rotateSuggested = true;
    }
    _changed();
  }

  bool get _wanted =>
      start != null && (store.friends.isNotEmpty || service.addWindowOpen);

  Future<void>? _applying;

  /// One at a time: a tick and a send that starts the endpoint may race.
  Future<void> _applyEndpoint() async {
    for (var busy = _applying; busy != null; busy = _applying) {
      await busy;
    }
    final done = Completer<void>();
    _applying = done.future;
    try {
      await _applyEndpointNow();
    } finally {
      _applying = null;
      done.complete();
    }
  }

  /// Forgets [ep], which the library dropped, so the next apply starts a
  /// new endpoint.
  void _forget(FriendEndpointPort ep) {
    if (!identical(_endpoint, ep)) return;
    _endpoint = null;
    _gateSent = null;
    log?.call('friends: endpoint stopped underneath; restarting');
    _changed();
  }

  Future<void> _applyEndpointNow({bool retry = true}) async {
    final relayOnly = store.relayOnly;
    final ep = _endpoint;
    if (ep != null && ep.stopped) _forget(ep);
    final live = _endpoint;
    if (live != null && (!_wanted || relayOnly != _endpointRelayOnly)) {
      _endpoint = null;
      _gateSent = null;
      await live.stop();
    }
    if (_wanted && _endpoint == null) {
      final g = service.gate;
      try {
        final started = await start!(
          allow: [for (final k in g['allow']! as List) k as String],
          open: g['open']! as bool,
          relayOnly: relayOnly,
        );
        if (started.id != deviceKey) {
          await started.stop();
          throw StateError('friend key mismatch');
        }
        started.serve(service.handle);
        _endpoint = started;
        _endpointRelayOnly = relayOnly;
        _gateSent = jsonEncode(g);
        _error = null;
      } catch (e) {
        _error = '$e';
        log?.call('friends: endpoint: $e');
      }
      _changed();
    }
    final now = _endpoint;
    if (now != null) {
      final g = service.gate;
      final s = jsonEncode(g);
      if (s != _gateSent) {
        try {
          now.set(g);
        } on FriendEndpointGone {
          // A handle the library no longer knows: start a new endpoint
          // (once) rather than keep a dead one.
          _forget(now);
          if (!retry) rethrow;
          return _applyEndpointNow(retry: false);
        }
        _gateSent = s;
      }
    }
  }

  /// Every friend device key held: the household tunnel refuses these,
  /// also while pairing is open (section 5).
  Set<String> get deniedTunnelKeys => {
    for (final f in store.friends)
      for (final d in f.roster.devices) d.key,
    for (final d in store.devices) d.key,
  };

  // ── Actions for the Friends pages ──

  /// Adding friends and rotating happen on a phone or Companion: the
  /// devices people use, which hold the household key.
  void _mustSign() {
    if (!canSign) {
      throw StateError('Use a phone or Companion of this household');
    }
    if (store.householdName == null) throw const FriendNameNeeded();
  }

  /// Names this household for friends; a new roster goes to them.
  Future<void> setName(String name) async {
    if (name.trim().isEmpty) return;
    store.householdName = name;
    await tick();
    _changed();
  }

  /// Opens the add window on this device and returns the invite link
  /// (shown as a QR code too). Fails on a device that can't sign yet.
  Future<String> invite() async {
    if (start == null) throw StateError('This build has no friend link');
    _mustSign();
    await tick();
    if (store.roster == null || !store.roster!.hasDevice(deviceKey)) {
      throw StateError('Not ready yet');
    }
    final inv = service.openAddWindow(device: deviceKey);
    _windowEnd?.cancel();
    _windowEnd = Timer(
      const Duration(minutes: 10, seconds: 1),
      () => unawaited(tick()),
    );
    await tick();
    if (!running) {
      // Never show an invite nobody can reach.
      service.closeAddWindow();
      _windowEnd?.cancel();
      await tick();
      _changed();
      throw StateError("Couldn't start the friend link. Try again.");
    }
    _changed();
    return inv.toUri();
  }

  /// Takes the invite down before it runs out.
  Future<void> closeInvite() async {
    service.closeAddWindow();
    _windowEnd?.cancel();
    await tick();
    _changed();
  }

  /// Adds the household behind an invite link someone showed. Returns the
  /// pending friend; throws a [FriendProtocolError] or [FriendUnreachable].
  Future<FriendRecord> add(String link) async {
    final inv = FriendInvite.parse(link);
    if (inv == null) throw const FriendProtocolError('not_an_invite');
    _mustSign();
    await tick();
    if (store.roster == null) throw StateError('Not ready yet');
    if (invitationsOnly) {
      if (inv.device == null || store.friend(inv.roster.identity) != null) {
        throw const FriendProtocolError('duplicate');
      }
      final own = store.roster!;
      if (own.identity != store.identityPublic ||
          !own.hasDevice(deviceKey) ||
          await store.identity(householdKey()) == null ||
          !await own.verify()) {
        throw const FriendProtocolError('bad_roster');
      }
    }
    try {
      return await service.addFromInvite(inv);
    } finally {
      // A failed first request removed the provisional record. Close the
      // endpoint immediately and restore its gate even on refusal.
      await tick();
      _changed();
    }
  }

  Future<void> accept(String identity) async {
    await tick();
    if (invitationsOnly) {
      final f = store.friend(identity);
      if (f == null || f.state != FriendState.pendingIn) {
        throw const FriendProtocolError('not_asked');
      }
      // A friend synced in before this household's roster: nothing to send.
      final own = store.roster;
      if (own == null) throw const FriendActionRefused('Not ready yet');
      final reply = await service.send(
        f,
        FriendMessage(
          FriendType.addAccept,
          id: store.newId(),
          body: {'roster': own.toJson()},
        ),
      );
      if (reply.type != FriendType.ok) {
        throw const FriendProtocolError('refused');
      }
      final latest = store.friend(identity);
      if (latest?.state == FriendState.pendingIn) {
        store.putFriend(latest!.copyWith(state: FriendState.friend));
      }
    } else {
      await service.accept(identity);
      await tick(deliverNow: true);
    }
    _changed();
  }

  Future<void> decline(String identity) async {
    service.decline(identity);
    await tick();
    _changed();
  }

  /// Removes a friend: everything held about them goes, on every device of
  /// the household, and their devices are cut off.
  Future<void> remove(String identity) async {
    store.removeFriend(identity);
    await tick();
    _changed();
  }

  void rename(String identity, String name) {
    final f = store.friend(identity);
    final n = name.trim();
    if (f == null || n.isEmpty) return;
    store.putFriend(f.copyWith(name: n.length > 80 ? n.substring(0, 80) : n));
    _changed();
  }

  void setGrants(String identity, FriendGrants grants) {
    final f = store.friend(identity);
    if (f == null) return;
    store.putFriend(f.copyWith(grants: grants));
    _changed();
  }

  Future<void> setRelayOnly(bool on) async {
    store.relayOnly = on;
    await tick();
    _changed();
  }

  /// Rotates the identity key and tells every friend (section 5).
  Future<void> rotate() async {
    _mustSign();
    final hk = householdKey()!;
    final rot = await _serial(() => store.rotate(hk, store.householdName!));
    if (rot == null) throw StateError('No identity to rotate');
    store.rotateSuggested = false;
    await tick();
    if (_endpoint != null) await service.pushRotation(rot);
    _changed();
  }

  /// What the Friends pages show: this household, the invite, every
  /// friend with grants and state, and the endpoint's health.
  Map<String, Object?> toJson() {
    final r = store.roster;
    return {
      'available': available,
      'running': running,
      'error': _error,
      'can_sign': canSign,
      'name': store.householdName,
      'identity': store.identityPublic,
      'devices': r?.devices.length ?? 0,
      'relay_only': store.relayOnly,
      'rotate_suggested': store.rotateSuggested,
      'inviting': service.addWindowOpen,
      'friends': [
        for (final f in store.friends..sort(_byName))
          {
            'identity': f.identity,
            'name': f.name,
            'household': f.roster.name,
            'state': f.state.name,
            'grants': f.grants.toJson(),
            'devices': f.roster.devices.length,
            'added_at': f.addedAt,
            'last_seen': f.lastSeen,
            'caps': f.caps,
            'waiting': store
                .messages(outgoing: true)
                .where((m) => m.friend == f.identity && !m.delivered)
                .length,
          },
      ],
    };
  }

  static int _byName(FriendRecord a, FriendRecord b) =>
      a.name.toLowerCase().compareTo(b.name.toLowerCase());

  Future<void> close() async {
    _closed = true;
    _ticker?.cancel();
    _windowEnd?.cancel();
    await _queue;
    final ep = _endpoint;
    _endpoint = null;
    await ep?.stop();
    await _changes.close();
  }
}

/// Sends through the endpoint, starting it first when the household has
/// just made its first (pending) friend.
class _Forward implements FriendTransport {
  _Forward(this._rt);
  final FriendsRuntime _rt;

  @override
  Future<List<int>> request(String key, List<int> body, {String? relay}) async {
    for (var attempt = 0; ; attempt++) {
      final before = _rt._endpoint;
      if (before == null || before.stopped) await _rt._applyEndpoint();
      final ep = _rt._endpoint;
      if (ep == null || ep.stopped) {
        throw FriendUnreachable(key, _rt._error ?? 'friend link not running');
      }
      try {
        return await ep.request(key, body, relay: relay);
      } on FriendEndpointGone catch (e) {
        // The library dropped the endpoint before the request left (its
        // handle was unknown): start a new one and send once more.
        _rt._forget(ep);
        if (attempt > 0) throw FriendUnreachable(key, e);
      }
    }
  }
}

/// Adding friends needs a name for this household first.
class FriendNameNeeded implements Exception {
  const FriendNameNeeded();
  @override
  String toString() => 'Name your household first';
}
