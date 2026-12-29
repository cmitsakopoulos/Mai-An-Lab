import 'dart:async';
import 'dart:convert';

import '../../household_logins.dart' show HouseholdKey;
import '../roles.dart';
import 'cards.dart';
import 'chats.dart';
import 'identity.dart' show friendSafetyCodeOrNull;
import 'presets.dart';
import 'listen.dart';
import 'protocol.dart';
import 'roster.dart';
import 'service.dart';
import 'shares.dart';
import 'store.dart';
import 'taste.dart';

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

  /// The OS says the network changed (another Wi-Fi, mobile data, a VPN,
  /// the computer woke): the endpoint re-checks its paths now instead of
  /// finding out at its next probe. A handle the library no longer knows
  /// shows as [stopped] afterwards (the runtime then starts a new one).
  Future<void> networkChanged();

  /// Live endpoint diagnostics (`online`, `home_relay`, `last_dial`,
  /// `dials`, `strangers`) from maian_p2p's `status()`. Empty when
  /// unavailable or in loopback tests.
  Map<String, Object?> status();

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
    service.onPeerHeard = _heard;
    cards = FriendCards(store);
    service.on(FriendType.songCard, _takeCard);
    chats = FriendChats(store);
    service.on(FriendType.message, _takeText);
    shares = FriendShares(store);
    service.on(FriendType.shareRows, _takeRows);
    service.on(FriendType.shareRevoke, _takeRevoke);
    service.on(FriendType.shareOffer, _takeOffer);
    listen =
        FriendListen(store, service, plays: role != DeviceRole.server, log: log)
          ..onChange = _changed
          ..onWake = (() => onListenWake?.call())
          ..onNote = ((t) => onListenNote?.call(t));
    service.on(FriendType.nowPlaying, listen.takeNowPlaying);
    service.on(FriendType.listen, listen.takeListen);
    taste = FriendTaste(store, service);
    service.on(FriendType.taste, taste.takeTaste);
    presets = FriendPresets(store);
    service.on(FriendType.preset, _takePreset);
  }

  final FriendStore store;

  /// A device that only answers invitations it was shown: it never
  /// delivers a synced outbox or retries an acceptance in the background,
  /// and pushes new rosters only to accepted friends. Off by default, so
  /// the phone and the Companion keep the full runtime.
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
  late final FriendCards cards;
  late final FriendChats chats;
  late final FriendShares shares;
  late final FriendListen listen;
  late final FriendTaste taste;
  late final FriendPresets presets;

  /// A friend sent a preset (for a notification): their name and it.
  void Function(String from, SoundPreset preset)? onPreset;

  /// Listening along needs the player to report now (F4).
  void Function()? onListenWake;

  /// Something about listening along to tell the listener, in words.
  void Function(String text)? onListenNote;

  /// A friend shared a playlist (for a notification): their name, its title.
  void Function(String from, String title)? onShared;

  /// A friend sent a song (for a notification): their name and the card.
  void Function(String from, SongCard card)? onCard;

  /// A friend sent a message (for a notification): who (identity and
  /// name) and the text.
  void Function(String friend, String from, FriendText text)? onText;

  /// Fires after anything the Friends pages show changed.
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;

  FriendEndpointPort? _endpoint;
  bool? _endpointRelayOnly;
  String? _gateSent;
  String? _error;
  bool _rosterToPush = false;
  int? _rosterSeen;
  int _lastDeliver = 0;
  int _lastHandshakeDeliver = 0;
  Future<void> _queue = Future.value();
  Timer? _ticker;
  bool _closed = false;

  /// Foreground retry backoff for pending handshakes (P2 §7.3):
  /// 15 s, 30 s, 1 min, 2 min, then 5 min.
  static const _handshakeBackoffMs = [15000, 30000, 60000, 120000, 300000];

  bool _handshakeDue() {
    final waiting = store
        .messages(outgoing: true)
        .where((m) => m.waiting && FriendType.handshake.contains(m.type))
        .toList();
    if (waiting.isEmpty) return false;
    var minTries = waiting.first.tries;
    for (final m in waiting) {
      if (m.tries < minTries) minTries = m.tries;
    }
    final idx = minTries.clamp(0, _handshakeBackoffMs.length - 1);
    return store.nowMs - _lastHandshakeDeliver >= _handshakeBackoffMs[idx];
  }

  bool get available => start != null;
  bool get running => _endpoint?.stopped == false;

  /// Why the endpoint isn't running when it should be, or null.
  String? get error => _error;

  /// Whether this device can sign rosters and add friends: it has the
  /// household key and isn't the server.
  bool get canSign => role != DeviceRole.server && householdKey() != null;

  /// The inbox changed here (read, deleted): pages show the new count.
  void inboxChanged() => _changed();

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
  /// stopped or re-gated, expired pending adds cleaned up, and the outbox
  /// tried when due (or [deliverNow], or on endpoint start).
  ///
  /// Two parts. What this device does on its own runs one at a time and is
  /// quick. Reaching friends can take half a minute each when they are
  /// away, so it runs beside everything else, one lane per friend: nobody
  /// waits for someone else's sleeping phone. With [wait] false this
  /// returns before that second part is done (pages do: what changes is
  /// told by [changes]).
  Future<void> tick({bool deliverNow = false, bool wait = true}) =>
      _tick(deliverNow: deliverNow, wait: wait);

  Future<void> _tick({
    bool deliverNow = false,
    bool wait = true,
    bool untriedOnly = false,
    bool arrived = false,
    Set<String>? only,
  }) async {
    Future<void> Function()? reach;
    await _serial(() async {
      reach = await _upkeep(deliverNow, untriedOnly, arrived, only);
    });
    final going = reach?.call();
    if (going == null) return;
    wait ? await going : unawaited(going);
  }

  /// The local half of a tick. Returns the half that reaches friends, or
  /// null when there is nobody to reach.
  Future<Future<void> Function()?> _upkeep(
    bool deliverNow,
    bool untriedOnly,
    bool arrived,
    Set<String>? only,
  ) async {
    if (_closed) return null;
    try {
      if (service.expirePendingAdds()) _changed();
      store.registerDevice(
        store.deviceUid,
        key: deviceKey,
        role: role,
        relay: relay?.call(),
        caps: const [kFriendDeviceCapInvites2],
        onlineAt: running ? store.nowMs : null,
      );
      await _sign();
      // A roster another of our devices signed: a device friends don't know
      // yet can't tell them about itself, so the ones they know do.
      final version = store.roster?.version;
      if (_rosterSeen != null && version != null && version != _rosterSeen) {
        _rosterToPush = true;
      }
      _rosterSeen = version ?? _rosterSeen;
      final wasRunning = running;
      if ((standIn != null || sparing) &&
          (_toSend(deliverNow) || _visitDue())) {
        _need();
      }
      await _applyEndpoint();
      if (_endpoint == null) return null;
      final justStarted = !wasRunning && running;
      // Record online_at once the endpoint has started on this tick too.
      store.registerDevice(
        store.deviceUid,
        key: deviceKey,
        role: role,
        relay: relay?.call(),
        caps: const [kFriendDeviceCapInvites2],
        onlineAt: store.nowMs,
      );
      listen.heartbeat();
      Roster? roster;
      if (_rosterToPush && store.roster != null) {
        _rosterToPush = false;
        roster = store.roster;
      }
      final immediate = deliverNow || justStarted;
      final due = store.nowMs - _lastDeliver >= deliverEvery.inMilliseconds;
      final everything = !invitationsOnly && (immediate || due);
      final handshakes =
          immediate || due && !invitationsOnly || _handshakeDue();
      final all = !untriedOnly && only == null;
      if (everything && all) _lastDeliver = store.nowMs;
      if (handshakes && all) _lastHandshakeDeliver = store.nowMs;
      // Say we are here, so what friends hold for us comes now and not at
      // their next round. Not when a computer of ours answers for us, nor
      // more than once in [_helloEveryMs].
      final hail =
          (justStarted || arrived) &&
          !invitationsOnly &&
          standIn == null &&
          store.nowMs - _lastHail >= _helloEveryMs;
      if (hail) _lastHail = store.nowMs;
      if (roster == null && !handshakes && !hail) return null;
      return () => _reach(
        roster: roster,
        // P2 §7.4: an iPhone (invitationsOnly) delivers handshakes ONLY
        // (add_request, add_accept, add_cancel), never feature traffic.
        types: everything ? null : FriendType.handshake,
        deliver: handshakes,
        untriedOnly: untriedOnly && !justStarted,
        only: justStarted ? null : only,
        hail: hail,
      );
    } catch (e) {
      log?.call('friends: $e');
      return null;
    }
  }

  static const _helloEveryMs = 5 * 60 * 1000;
  int _lastHail = 0;

  /// The half of a tick that goes to friends, everyone at once.
  Future<void> _reach({
    required Roster? roster,
    required Set<String>? types,
    required bool deliver,
    required bool untriedOnly,
    required Set<String>? only,
    required bool hail,
  }) async {
    try {
      final waiting = <String>{};
      if (deliver) {
        for (final m in store.messages(outgoing: true)) {
          if (!m.waiting || types != null && !types.contains(m.type)) continue;
          if (only != null && !only.contains(m.friend)) continue;
          if (untriedOnly &&
              _tried.contains(m.key) &&
              !FriendType.handshake.contains(m.type)) {
            continue;
          }
          waiting.add(m.friend);
        }
      }
      await Future.wait([
        for (final f in store.friends)
          if (waiting.contains(f.identity) ||
              hail && f.isFriend ||
              roster != null && (f.isFriend || !invitationsOnly))
            _lane(
              f.identity,
              roster: roster,
              deliver: waiting.contains(f.identity),
              types: types,
              hello: hail && f.isFriend,
            ),
      ]);
      if (deliver && types == null && only == null) {
        await _pushShares(untriedOnly: untriedOnly);
      }
    } catch (e) {
      log?.call('friends: $e');
    }
  }

  /// Messages this device has had a go at since it started.
  final _tried = <String>{};
  final _lanes = <String, _Lane>{};

  /// Everything on its way to one friend, one thing after another. Asked
  /// again while busy, it goes round once more for what came meanwhile.
  Future<void> _lane(
    String friend, {
    Roster? roster,
    bool deliver = true,
    Set<String>? types,
    bool hello = false,
  }) {
    final l = _lanes[friend] ??= _Lane();
    l.again = true;
    l.roster = roster ?? l.roster;
    l.hello |= hello;
    if (deliver) {
      l.handshakes = true;
      if (types == null) {
        l.features = true;
        l.slow ??= Timer(patience, () => _stillTrying(friend, l));
      }
    }
    return l.running ??= _runLane(friend, l);
  }

  /// How long a message says "sending" before it says it waits for them. A
  /// dial to a phone that sleeps takes up to 16 s to give up; it goes on.
  Duration patience = const Duration(seconds: 4);

  void _stillTrying(String friend, _Lane l) {
    l.slow = null;
    if (_closed) return;
    var any = false;
    for (final m in store.messages(friend: friend, outgoing: true)) {
      if (!m.waiting || FriendType.handshake.contains(m.type)) continue;
      if (store.markTried(m)) any = true;
    }
    if (any) _changed();
  }

  Future<void> _runLane(String friend, _Lane l) async {
    // Let the caller hold the future before the first step.
    await null;
    try {
      while (l.again && !_closed) {
        final roster = l.roster;
        final hello = l.hello, all = l.features, any = l.handshakes;
        l
          ..again = false
          ..roster = null
          ..hello = false
          ..features = false
          ..handshakes = false;
        if (roster != null) await service.pushRoster(roster, only: friend);
        if (any) {
          for (final m in store.messages(friend: friend, outgoing: true)) {
            if (m.waiting) _tried.add(m.key);
          }
          if (await service.deliver(
                only: friend,
                onlyTypes: all ? null : FriendType.handshake,
              ) >
              0) {
            _changed();
          }
        }
        final f = store.friend(friend);
        if (hello && roster == null && f != null && f.isFriend) {
          try {
            await service.hello(f);
            _changed();
          } catch (_) {
            // Nobody there: they hear of us when they come.
          }
        }
      }
    } catch (e) {
      log?.call('friends: $e');
    } finally {
      l.slow?.cancel();
      _lanes.remove(friend);
    }
  }

  /// A friend's device just spoke, so it is awake: what waits for them goes
  /// now. Only theirs: other friends are no nearer than they were.
  void _heard(String friend) {
    if (_closed) return;
    unawaited(tick());
    final waits = store
        .messages(friend: friend, outgoing: true)
        .any(
          (m) =>
              m.waiting &&
              (!invitationsOnly || FriendType.handshake.contains(m.type)),
        );
    if (waits) {
      unawaited(
        _lane(friend, types: invitationsOnly ? FriendType.handshake : null),
      );
    }
  }

  /// Household catalogue sync arrived from another device (P2 §7.3): pick up
  /// new invites and requests, and deliver what this device hasn't tried
  /// yet. What it has tried waits for its turn, or every sync of the
  /// household would dial friends who are away. Messages written, read or
  /// delivered by the other device are on the pages at once.
  Future<void> syncArrived({bool wait = true}) {
    _changed();
    return _tick(deliverNow: true, wait: wait, untriedOnly: true);
  }

  /// Someone opened the app here: the outbox goes now, and friends hear we
  /// are here (what they hold for us comes back at once).
  Future<void> arrived({bool wait = true}) =>
      _tick(deliverNow: true, wait: wait, arrived: true);

  /// The OS says the network changed: the friend endpoint re-checks its
  /// paths now, a dead one is replaced, and while [online] the outbox is
  /// tried at once (a request or an acceptance waiting for this moment
  /// goes now, not at the next [deliverEvery]).
  Future<void> networkChanged({bool online = true, bool wait = true}) async {
    if (_closed) return;
    final ep = _endpoint;
    if (ep != null && !ep.stopped) {
      try {
        await ep.networkChanged();
      } catch (e) {
        log?.call('friends: network change: $e');
      }
    }
    await tick(deliverNow: online, wait: wait);
  }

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
      start != null &&
      !_closed &&
      (store.friends.isNotEmpty ||
          service.addWindowOpen ||
          service.parting > 0) &&
      !_resting;

  /// A phone out of sight and linked to one of its computers: that
  /// computer's device id, else null. The computer answers friends for the
  /// household and what they send reaches the phone by library sync, so the
  /// phone's own endpoint, a second radio user, rests until it has something
  /// to send.
  String? standIn;

  /// A phone out of sight on mobile data: an open endpoint never lets its
  /// radio rest. It rests with no computer standing in too, and while music
  /// plays that friends may see: it opens for what there is to send (each
  /// song that starts, when they see it), and for a visit every
  /// [visitEveryMs], when they hear that it is here and send what they hold.
  /// A listen-along keeps it up.
  bool get sparing => listen.sparing;
  set sparing(bool v) => listen.sparing = v;

  /// How often a [sparing] phone that nothing answers for looks in.
  static const visitEveryMs = 15 * 60 * 1000;

  /// When the endpoint last went to rest, or was last due a visit.
  int _restedAt = 0;

  bool _visitDue() {
    if (!sparing || running || _answered) return false;
    if (store.nowMs - _restedAt < visitEveryMs) return false;
    _restedAt = store.nowMs;
    return true;
  }

  /// How long an endpoint opened for a send stays up after the last one.
  static const restAfterMs = 30 * 1000;
  int _neededAt = 0;

  /// Closes the endpoint when its time is up, rather than at the host's
  /// next round.
  Timer? _restTimer;

  void _restLater() {
    _restTimer?.cancel();
    _restTimer = null;
    if (_closed || _endpoint == null || !_mayRest) return;
    final left = restAfterMs - (store.nowMs - _neededAt);
    _restTimer = Timer(
      Duration(milliseconds: left.clamp(0, restAfterMs) + 200),
      () => unawaited(tick()),
    );
  }

  /// Something is about to be sent: the endpoint may not rest yet.
  void _need() => _neededAt = store.nowMs;

  bool get _resting => _mayRest && store.nowMs - _neededAt >= restAfterMs;

  bool get _mayRest {
    if (service.addWindowOpen || listen.following || listen.leading) {
      return false;
    }
    return sparing || !listen.live && _answered;
  }

  /// Whether a computer answers friends for this phone now.
  bool get _answered => standIn != null && _standsIn(standIn!);

  /// Whether household device [uid] is a computer that runs friends: it is
  /// on the roster and its endpoint was up within the last day. (That it is
  /// up now is known from the link to it.)
  bool _standsIn(String uid) => store.deviceEntries.any(
    (d) =>
        d.uid == uid &&
        d.device.role != DeviceRole.phone &&
        d.onlineAt != null &&
        store.nowMs - d.onlineAt! < 24 * 60 * 60 * 1000,
  );

  /// Whether this tick has something for a friend, worth opening a resting
  /// endpoint for: a new roster, or messages waiting and their turn come.
  bool _toSend(bool deliverNow) {
    if (_rosterToPush) return true;
    if (!store.messages(outgoing: true).any((m) => m.waiting)) return false;
    final every = sparing ? visitEveryMs : deliverEvery.inMilliseconds;
    return deliverNow || store.nowMs - _lastDeliver >= every || _handshakeDue();
  }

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
      _restLater();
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
      _restedAt = store.nowMs;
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

  // ── Song cards (F2) ──

  Future<FriendMessage> _takeCard(
    FriendRecord f,
    FriendMessage m,
    String _,
  ) async {
    if (!f.grants.cards) throw const FriendProtocolError('not_allowed');
    if (m.id.isEmpty) throw const FriendProtocolError('malformed');
    final card = SongCard.fromJson(m.body);
    if (card == null) throw const FriendProtocolError('bad_card');
    if (_keep(() => cards.receive(f, m.id, card))) {
      _changed();
      try {
        onCard?.call(f.name, card);
      } catch (_) {}
    }
    return FriendMessage.ok();
  }

  // ── Messages (Together T0) ──

  /// Messages ride the song-cards grant: both are things a friend sends.
  Future<FriendMessage> _takeText(
    FriendRecord f,
    FriendMessage m,
    String _,
  ) async {
    if (!f.grants.cards) throw const FriendProtocolError('not_allowed');
    if (m.id.isEmpty) throw const FriendProtocolError('malformed');
    final t = FriendText.fromJson(m.body);
    if (t == null) throw const FriendProtocolError('bad_message');
    if (_keep(() => chats.receive(f, m.id, t))) {
      _changed();
      try {
        onText?.call(f.identity, f.name, t);
      } catch (_) {}
    }
    return FriendMessage.ok();
  }

  /// Keeps an incoming item; a full inbox is told to the sender (C2).
  bool _keep(bool Function() take) {
    try {
      return take();
    } on FriendInboxFull {
      throw const FriendProtocolError('too_many');
    }
  }

  /// Sends [text] to [friend]. Returns whether it went now (otherwise it
  /// waits in the outbox like a card). With [wait] false it only queues
  /// it and returns false at once; delivery runs behind (C4). [id] as in
  /// [FriendStore.queue].
  Future<bool> sendText(
    String friend,
    String text, {
    bool wait = true,
    String? id,
  }) async {
    final m = chats.queue(friend, text, id: id);
    _changed();
    return await _sendNow([m], wait) > 0;
  }

  /// Sends what was just queued and returns how much of it went. Without
  /// [wait] nothing is waited for; with it, no longer than [sendWait]: the
  /// answer is then "goes when they're online", and it keeps trying.
  Future<int> _sendNow(List<FriendMessageRecord> queued, bool wait) async {
    // Only to those it is for; the tick opens the endpoint when it rests.
    _need();
    final going = _tick(
      deliverNow: true,
      only: {for (final m in queued) m.friend},
    );
    if (!wait) {
      unawaited(going);
      return 0;
    }
    await going.timeout(sendWait, onTimeout: () {});
    _changed();
    return queued.where((m) => store.message(m.key)?.delivered ?? false).length;
  }

  /// The longest a page waits to say whether a song went or is held.
  static const sendWait = Duration(seconds: 6);

  // ── Presets (F7) ──

  /// Presets ride the song-cards grant: both are things a friend sends.
  Future<FriendMessage> _takePreset(
    FriendRecord f,
    FriendMessage m,
    String _,
  ) async {
    if (!f.grants.cards) throw const FriendProtocolError('not_allowed');
    if (m.id.isEmpty) throw const FriendProtocolError('malformed');
    final p = SoundPreset.fromJson(m.body);
    if (p == null) throw const FriendProtocolError('bad_preset');
    if (_keep(() => presets.receive(f, m.id, p))) {
      _changed();
      try {
        onPreset?.call(f.name, p);
      } catch (_) {}
    }
    return FriendMessage.ok();
  }

  /// Sends [preset] to each of [friends], like [sendSong]. Returns how
  /// many went now.
  Future<int> sendPreset(
    List<String> friends,
    Map<String, Object?> preset, {
    bool wait = true,
  }) {
    final queued = presets.queue(friends, preset);
    _changed();
    return _sendNow(queued, wait);
  }

  // ── Shared playlists (F3) ──

  /// Sends each friend the latest of what is shared with them, and revokes
  /// shares of playlists deleted here.
  /// With [untriedOnly], not what this device has already tried to send:
  /// that waits for the next round.
  Future<void> _pushShares({bool untriedOnly = false}) async {
    if (_sharing) {
      _shareAgain = true;
      return;
    }
    _sharing = true;
    try {
      do {
        _shareAgain = false;
        await _pushSharesNow(untriedOnly);
      } while (_shareAgain && !_closed);
    } finally {
      _sharing = false;
    }
  }

  bool _sharing = false, _shareAgain = false;
  final _triedShares = <String>{};

  Future<void> _pushSharesNow(bool untriedOnly) async {
    final due = shares.due();
    for (final s in due.gone) {
      shares.revoke(s);
    }
    await Future.wait([
      for (final friend in {for (final s in due.gone) s.friend}) _lane(friend),
    ]);
    final down = <String>{};
    for (final (share, snap, digest) in due.send) {
      if (down.contains(share.friend)) continue;
      final first = _triedShares.add(
        '${share.friend}|${share.playlist}|$digest',
      );
      if (untriedOnly && !first) continue;
      var f = store.friend(share.friend);
      if (f == null || !f.isFriend) continue;
      try {
        if (f.caps.isEmpty) f = await service.hello(f);
        if (!f.caps.contains(FriendCap.sharedPlaylist)) continue;
        final reply = await service.send(
          f,
          FriendMessage(FriendType.shareRows, body: snap.toJson()),
        );
        if (reply.type == FriendType.ok) {
          shares.markSent(share, digest);
        } else {
          log?.call('friends: share refused: ${reply.body['reason']}');
          if (reply.body['reason'] == 'too_many') {
            shares.markSent(share, digest);
          }
        }
      } on FriendUnreachable {
        down.add(share.friend);
      } catch (e) {
        log?.call('friends: share: $e');
      }
    }
  }

  Future<FriendMessage> _takeRows(
    FriendRecord f,
    FriendMessage m,
    String _,
  ) async {
    final s = SharedPlaylist.fromJson(m.body);
    if (s == null) throw const FriendProtocolError('malformed');
    if (shares.receive(f, s)) {
      try {
        onShared?.call(f.name, s.title);
      } catch (_) {}
    }
    _changed();
    return FriendMessage.ok();
  }

  Future<FriendMessage> _takeRevoke(
    FriendRecord f,
    FriendMessage m,
    String _,
  ) async {
    final p = m.body['playlist'];
    if (p is! String) throw const FriendProtocolError('malformed');
    shares.ended(f.identity, p);
    _changed();
    return FriendMessage.ok();
  }

  Future<FriendMessage> _takeOffer(
    FriendRecord f,
    FriendMessage m,
    String _,
  ) async {
    final r = shares.applyOffer(f, m.id, m.body);
    if (r.dropped > 0) {
      log?.call('friends: ${f.name}: ${r.dropped} playlist change(s) dropped');
    }
    if (r.applied > 0) {
      _changed();
      // Everyone it's shared with (the editor too) gets the new version.
      unawaited(tick(deliverNow: true));
    }
    return FriendMessage.ok({'applied': r.applied, 'dropped': r.dropped});
  }

  /// Shares playlist [ref] (uid or id) with exactly [friends] (identity →
  /// editable) and sends it now where it can.
  Future<int> setShares(Object? ref, Map<String, bool> friends) async {
    final uid = shares.playlistUid(ref);
    if (uid == null) throw StateError('That playlist is no longer here');
    final n = shares.setShares(uid, friends);
    await tick(deliverNow: true);
    _changed();
    return n;
  }

  /// Changes a copy a friend lets this household edit, and sends it.
  Future<void> editShared(String key, Map<String, Object?> change) async {
    shares.edit(key, change);
    _changed();
    await tick(deliverNow: true);
  }

  /// Sends [songUid] to each of [friends], now when they're reachable,
  /// otherwise held: any device of the household tries again (section 5).
  /// Returns how many went now.
  Future<int> sendSong(
    List<String> friends,
    String songUid, {
    String? note,
    int? startMs,
    bool wait = true,
  }) {
    final queued = cards.queue(friends, songUid, note: note, startMs: startMs);
    _changed();
    return _sendNow(queued, wait);
  }

  // ── Actions for the Friends pages ──

  /// Adding friends and rotating happen on a phone or Companion: the
  /// devices people use, which hold the household key.
  void _mustSign() {
    if (role == DeviceRole.server) {
      throw StateError('Use a phone or Companion of this household');
    }
    // Naming makes the household key on a device that never had one, so
    // a missing name is asked for first.
    if (store.householdName == null) throw const FriendNameNeeded();
    if (householdKey() == null) throw const FriendKeyNeeded();
  }

  /// Names this household for friends; a new roster goes to them.
  Future<void> setName(String name) async {
    if (name.trim().isEmpty) return;
    store.householdName = name;
    await tick();
    _changed();
  }

  /// Picks the best `d` device key for a new 4-field `maian://friend` link:
  /// prefers a capable server, then a capable Companion (preferring one that
  /// reported online recently), then this device. Old clients (iPhone b44,
  /// 5.3) dial only `d`, so preferring an always-on capable device helps them
  /// automatically without an update (PLAN_FRIENDS P1 §7.1).
  String _bestInviteDevice(Roster r) {
    final entries = {for (final e in store.deviceEntries) e.device.key: e};
    bool capable(RosterDevice d) {
      if (d.key == deviceKey) return true;
      return entries[d.key]?.supportsInvites2 ?? false;
    }

    int score(RosterDevice d) {
      final roleScore = switch (d.role) {
        DeviceRole.server => 300,
        DeviceRole.companion => 200,
        DeviceRole.phone => 100,
      };
      final onlineAt = d.key == deviceKey
          ? (running ? store.nowMs : null)
          : entries[d.key]?.onlineAt;
      final recent =
          onlineAt != null && (store.nowMs - onlineAt) < 24 * 60 * 60 * 1000;
      return roleScore + (recent ? 50 : 0) + (d.key == deviceKey ? 10 : 0);
    }

    final candidates = [
      for (final d in r.devices)
        if (capable(d)) d,
    ];
    if (candidates.isEmpty) return deviceKey;
    candidates.sort((a, b) => score(b).compareTo(score(a)));
    return candidates.first.key;
  }

  /// Whether this household has an always-on capable device (server or
  /// Companion) on the roster that can answer invites while phones sleep.
  bool get hasAlwaysOnDevice {
    final r = store.roster;
    if (r == null) return false;
    final entries = {for (final e in store.deviceEntries) e.device.key: e};
    return r.devices.any((d) {
      if (d.role != DeviceRole.companion && d.role != DeviceRole.server) {
        return false;
      }
      return d.key == deviceKey || (entries[d.key]?.supportsInvites2 ?? false);
    });
  }

  String _inviteUri(Roster r, String token) => FriendInvite(
    roster: r,
    token: token,
    device: _bestInviteDevice(r),
  ).toUri();

  /// Creates a persistent, household-synced, revocable invite (default 7 days,
  /// cap 3 requests, one accepted person per link) and returns its record and
  /// 4-field `maian://friend` link. Pass [ttl] = `null` or `Duration.zero` for
  /// "until turned off".
  Future<({FriendInviteRecord invite, String link})> createInvite({
    Duration? ttl = kFriendInviteDefaultTtl,
    String? label,
    int cap = kFriendInviteCap,
  }) async {
    if (start == null) throw StateError('This build has no friend link');
    _mustSign();
    await tick();
    final r = store.roster;
    if (r == null || !r.hasDevice(deviceKey)) {
      throw StateError('Not ready yet');
    }
    final hk = householdKey()!;
    final created = store.createInvite(
      key: hk,
      ttl: ttl,
      label: label,
      cap: cap,
    );
    await tick();
    if (!running) {
      // Never hand out an invite when this device's friend link failed to start.
      store.revokeInvite(created.record.id);
      await tick();
      _changed();
      throw StateError("Couldn't start the friend link. Try again.");
    }
    _changed();
    return (invite: created.record, link: _inviteUri(r, created.token));
  }

  /// Creates a persistent invite and returns its link (shown as a QR code too).
  Future<String> invite({
    Duration? ttl = kFriendInviteDefaultTtl,
    String? label,
    int cap = kFriendInviteCap,
  }) async => (await createInvite(ttl: ttl, label: label, cap: cap)).link;

  /// Revokes a single persistent invite household-wide.
  Future<void> revokeInvite(String id) async {
    if (!store.revokeInvite(id)) return;
    await tick();
    _changed();
  }

  /// Revokes [id] and creates a fresh invite preserving its label, lifetime
  /// choice, and cap.
  Future<({FriendInviteRecord invite, String link})> regenerateInvite(
    String id,
  ) async {
    final old = store.invite(id);
    if (old == null) throw StateError('No such invitation');
    final Duration? ttl = old.neverExpires
        ? null
        : Duration(
            milliseconds: (old.expiresAt - old.createdAt).clamp(
              60000,
              365 * 86400000,
            ),
          );
    store.revokeInvite(id);
    return createInvite(ttl: ttl, label: old.label, cap: old.cap);
  }

  /// Closes any legacy in-memory window and revokes all currently active
  /// household invites.
  Future<void> closeInvite() async {
    service.closeAddWindow();
    for (final inv in store.activeInvites) {
      store.revokeInvite(inv.id);
    }
    await tick();
    _changed();
  }

  /// View of household invitations for phone and Companion UIs, active first.
  List<Map<String, Object?>> invitesView() {
    final now = store.nowMs;
    final hk = householdKey();
    final r = store.roster;
    final all = store.invites;
    // Active first (newest first), then inactive (newest first).
    all.sort((a, b) {
      final aa = a.isActive(now) ? 0 : 1;
      final ba = b.isActive(now) ? 0 : 1;
      if (aa != ba) return aa.compareTo(ba);
      return b.createdAt.compareTo(a.createdAt);
    });
    return [
      for (final inv in all)
        () {
          final uses = store.inviteUses(inv.id);
          final active = inv.isActive(now);
          String? link;
          if (active && r != null && hk != null) {
            final tok = store.unsealInviteToken(inv, hk);
            if (tok != null) link = _inviteUri(r, tok);
          }
          return {
            'id': inv.id,
            'label': inv.label,
            'created_at': inv.createdAt,
            'expires_at': inv.expiresAt,
            'never_expires': inv.neverExpires,
            'cap': inv.cap,
            'state': inv.effectiveState(now),
            'active': active,
            'uses': uses.length,
            'used_by': [
              for (final u in uses)
                {'name': u.name, 'at': u.at, 'requester': u.requester},
            ],
            'link': ?link,
          };
        }(),
    ];
  }

  /// Adds the household behind an invite link someone showed. Returns the
  /// pending friend; throws a [FriendProtocolError] or [FriendUnreachable].
  Future<FriendRecord> add(String link) async {
    final inv = FriendInvite.parse(link);
    if (inv == null) throw const FriendProtocolError('not_an_invite');
    _mustSign();
    await tick();
    if (store.roster == null) throw StateError('Not ready yet');
    if (!invitationsOnly) {
      final f = await service.addFromInvite(inv);
      _lastDeliver = store.nowMs;
      _lastHandshakeDeliver = store.nowMs;
      await tick();
      _changed();
      return f;
    }
    final existing = store.friend(inv.roster.identity);
    // Mutual-link rendezvous works on invitationsOnly too: if they already
    // asked us (`pendingIn`), let addFromInvite promote directly to friend.
    // Also allow replacing a failed outgoing request with a fresh invite link.
    final canReplace =
        existing == null ||
        existing.state == FriendState.pendingIn ||
        (existing.state == FriendState.pendingOut &&
            existing.ask?.failed != null);
    if (!canReplace) {
      throw const FriendProtocolError('duplicate');
    }
    final own = store.roster!;
    if (own.identity != store.identityPublic ||
        !own.hasDevice(deviceKey) ||
        await store.identity(householdKey()) == null ||
        !await own.verify()) {
      throw const FriendProtocolError('bad_roster');
    }
    try {
      final f = await service.addFromInvite(inv);
      _lastHandshakeDeliver = store.nowMs;
      return f;
    } finally {
      await tick();
      _changed();
    }
  }

  /// Accepts a pending request (marking any source invite done, queueing
  /// `add_accept`, and trying immediately — async on every platform including
  /// `invitationsOnly` so offline requesters finish automatically, P2 §7.4).
  Future<void> accept(String identity) async {
    await tick();
    final f = store.friend(identity);
    if (f == null || f.state != FriendState.pendingIn) {
      if (invitationsOnly) throw const FriendProtocolError('not_asked');
      return;
    }
    if (invitationsOnly && store.roster == null) {
      throw StateError('Not ready yet');
    }
    await service.accept(identity);
    _lastHandshakeDeliver = store.nowMs;
    await tick();
    _changed();
  }

  /// Withdraws an outgoing pending request (drops queued `add_request`, sends
  /// best-effort `add_cancel`, and deletes the pending record).
  Future<void> cancelRequest(String identity) async {
    await service.cancelRequest(identity);
    await tick();
    _changed();
  }

  /// When [f] was last in touch: with this device, or with another of the
  /// household as they wrote it down.
  int? lastSeen(FriendRecord f) {
    final here = service.seen[f.identity];
    final held = f.lastSeen;
    return here == null || held != null && held > here ? held : here;
  }

  /// Per friend, what waits to go and a stamp that differs whenever
  /// anything in the thread did: a message more or less, delivered, read,
  /// refused. The state carries it, so an open chat knows when to look.
  Map<String, ({int waiting, String stamp})> _threads(FriendStore store) {
    final waiting = <String, int>{}, stamp = <String, int>{};
    for (final m in store.messages()) {
      if (m.outgoing && m.waiting) {
        waiting[m.friend] = (waiting[m.friend] ?? 0) + 1;
      }
      if (!kChatTypes.contains(m.type)) continue;
      var h = stamp[m.friend] ?? 17;
      final parts =
          '${m.key} ${m.deliveredAt} ${m.read} ${m.refused} ${m.tries > 0} '
          '${m.body['not_uid']}';
      for (final c in parts.codeUnits) {
        h = (h * 31 + c) & 0x3fffffffffff;
      }
      stamp[m.friend] = h;
    }
    return {
      for (final f in {...waiting.keys, ...stamp.keys})
        f: (waiting: waiting[f] ?? 0, stamp: (stamp[f] ?? 0).toRadixString(36)),
    };
  }

  /// Triggers an immediate retry of waiting handshake/outbox items.
  Future<void> retryPending([String? identity]) async {
    await _tick(
      deliverNow: true,
      only: identity == null || identity.isEmpty ? null : {identity},
    );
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
    listen.forget(identity);
    taste.forget(identity);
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
    final updated = f.copyWith(grants: grants);
    store.putFriend(updated);
    listen.grantsChanged(updated, f.grants);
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
    final shared = shares.incoming();
    final epStatus = running
        ? (_endpoint?.status() ?? const {})
        : const <String, Object?>{};
    final epDials = epStatus['dials'] is Map
        ? (epStatus['dials'] as Map).cast<String, Object?>()
        : const <String, Object?>{};
    final ownId = store.identityPublic;
    final invites = invitesView();
    final threads = _threads(store);
    return {
      'available': available,
      'running': running,
      'error': _error,
      'can_sign': canSign,
      'name': store.householdName,
      'identity': ownId,
      'devices': r?.devices.length ?? 0,
      'has_always_on': hasAlwaysOnDevice,
      'relay_only': store.relayOnly,
      'endpoint': {
        'online': epStatus['online'] == true,
        'home_relay': epStatus['home_relay'],
        'last_dial': epStatus['last_dial'],
        'strangers': epStatus['strangers'] ?? 0,
      },
      'notify': {
        'off': [...store.notices.off],
        'muted': [...store.notices.muted],
      },
      'rotate_suggested': store.rotateSuggested,
      'inviting': service.addWindowOpen,
      'invites': invites,
      'unread': cards.unread,
      'chat_unread': chats.unread(),
      'presets_new': presets.unread,
      'shared_new': shared.where((c) => c['new'] == true).length,
      'can_add_shared': shared.any(
        (c) => c['editable'] == true && c['state'] == 'shared',
      ),
      // Whether the player should report: someone may see what plays
      // here, or a listen-along is on (never on a server).
      'listen_on':
          role != DeviceRole.server &&
          (listen.following ||
              listen.leading ||
              store.friends.any((f) => f.isFriend && f.grants.nowPlaying)),
      'now': listen.nowPlaying(),
      'listen': listen.toJson(),
      'friends': [
        for (final f in store.friends..sort(_byName))
          () {
            final viaInv = f.via == null ? null : store.invite(f.via!);
            final viaUses = f.via == null ? 0 : store.inviteUses(f.via!).length;
            return {
              'identity': f.identity,
              'name': f.name,
              'household': f.roster.name,
              'state': f.state.name,
              'grants': f.grants.toJson(),
              'devices': f.roster.devices.length,
              'roster_devices': [
                for (final d in f.roster.devices)
                  {
                    'key': d.key,
                    'role': d.role.name,
                    if (epDials[d.key] != null) 'last_dial': epDials[d.key],
                  },
              ],
              'added_at': f.addedAt,
              'last_seen': lastSeen(f),
              'safety_code': friendSafetyCodeOrNull(ownId, f.identity),
              if (f.via != null) 'via': f.via,
              if (viaInv != null && viaInv.label.isNotEmpty)
                'via_label': viaInv.label,
              if (viaUses > 0) 'via_uses': viaUses,
              if (f.ask != null) 'ask': f.ask!.toJson(),
              if (f.state == FriendState.pendingOut)
                'pending_status': f.ask?.failed != null
                    ? 'failed'
                    : (f.ask?.delivered == true || f.ask == null
                          ? 'waiting_accept'
                          : 'waiting_peer'),
              'caps': f.caps,
              'cards':
                  f.isFriend &&
                  (f.caps.isEmpty || f.caps.contains(FriendCap.songCard)),
              'playlists':
                  f.isFriend &&
                  (f.caps.isEmpty || f.caps.contains(FriendCap.sharedPlaylist)),
              'presets':
                  f.isFriend &&
                  (f.caps.isEmpty || f.caps.contains(FriendCap.presets)),
              // Only a build that listed it can take messages (5.3); null
              // while their caps aren't known yet: writing is fine, the
              // first delivery asks (C1).
              'messages': !f.isFriend
                  ? false
                  : f.caps.isEmpty
                  ? null
                  : f.caps.contains(FriendCap.message),
              'waiting': threads[f.identity]?.waiting ?? 0,
              'chat': threads[f.identity]?.stamp ?? '',
            };
          }(),
      ],
    };
  }

  static int _byName(FriendRecord a, FriendRecord b) =>
      a.name.toLowerCase().compareTo(b.name.toLowerCase());

  Future<void> close() async {
    _closed = true;
    _ticker?.cancel();
    _restTimer?.cancel();
    for (final l in _lanes.values) {
      l.slow?.cancel();
    }
    await _queue;
    final ep = _endpoint;
    _endpoint = null;
    await ep?.stop();
    // What was on its way ends with the endpoint; don't wait for long.
    await Future.wait([
      for (final l in [..._lanes.values]) ?l.running,
    ]).timeout(const Duration(seconds: 2), onTimeout: () => const []);
    await _changes.close();
  }
}

/// What one friend still has to be told ([FriendsRuntime._lane]).
class _Lane {
  Future<void>? running;
  Timer? slow;
  bool again = false;
  bool handshakes = false, features = false, hello = false;
  Roster? roster;
}

/// Sends through the endpoint, starting it first when the household has
/// just made its first (pending) friend.
class _Forward implements FriendTransport {
  _Forward(this._rt);
  final FriendsRuntime _rt;

  @override
  Future<List<int>> request(String key, List<int> body, {String? relay}) async {
    _rt._need();
    for (var attempt = 0; ; attempt++) {
      final before = _rt._endpoint;
      if (before == null || before.stopped) await _rt._applyEndpoint();
      final ep = _rt._endpoint;
      if (ep == null || ep.stopped) {
        throw FriendLinkDown(key, _rt._error ?? 'friend link not running');
      }
      try {
        return await ep.request(key, body, relay: relay);
      } on FriendEndpointGone catch (e) {
        // The library dropped the endpoint before the request left (its
        // handle was unknown): start a new one and send once more.
        _rt._forget(ep);
        if (attempt > 0) throw FriendLinkDown(key, e);
      }
    }
  }
}

/// Adding friends needs the household key on this device: the identity
/// that signs the roster is sealed under it.
class FriendKeyNeeded implements Exception {
  const FriendKeyNeeded();
  @override
  String toString() => "This device doesn't have the household key yet";
}

/// Adding friends needs a name for this household first.
class FriendNameNeeded implements Exception {
  const FriendNameNeeded();
  @override
  String toString() => 'Name your household first';
}
