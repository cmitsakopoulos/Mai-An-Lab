import 'dart:async';
import 'dart:convert';

import '../../household_logins.dart' show HouseholdKey;
import '../roles.dart';
import 'cards.dart';
import 'chats.dart';
import 'presets.dart';
import 'listen.dart';
import 'protocol.dart';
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
      listen.heartbeat();
      if (_rosterToPush && store.roster != null) {
        _rosterToPush = false;
        await service.pushRoster(store.roster!, acceptedOnly: invitationsOnly);
      }
      final due = store.nowMs - _lastDeliver >= deliverEvery.inMilliseconds;
      if (!invitationsOnly && (deliverNow || due)) {
        _lastDeliver = store.nowMs;
        if (await service.deliver() > 0) _changed();
        await _pushShares();
      }
    } catch (e) {
      log?.call('friends: $e');
    }
  });

  /// The OS says the network changed: the friend endpoint re-checks its
  /// paths now, a dead one is replaced, and while [online] the outbox is
  /// tried at once (a request or an acceptance waiting for this moment
  /// goes now, not at the next [deliverEvery]).
  Future<void> networkChanged({bool online = true}) async {
    if (_closed) return;
    final ep = _endpoint;
    if (ep != null && !ep.stopped) {
      try {
        await ep.networkChanged();
      } catch (e) {
        log?.call('friends: network change: $e');
      }
    }
    await tick(deliverNow: online);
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
    if (cards.receive(f, m.id, card)) {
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
    if (chats.receive(f, m.id, t)) {
      _changed();
      try {
        onText?.call(f.identity, f.name, t);
      } catch (_) {}
    }
    return FriendMessage.ok();
  }

  /// Sends [text] to [friend]. Returns whether it went now (otherwise it
  /// waits in the outbox like a card).
  Future<bool> sendText(String friend, String text) async {
    final m = chats.queue(friend, text);
    await tick(deliverNow: true);
    _changed();
    return store
        .messages(outgoing: true)
        .any((r) => r.key == m.key && r.delivered);
  }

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
    if (presets.receive(f, m.id, p)) {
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
    Map<String, Object?> preset,
  ) async {
    final queued = presets.queue(friends, preset);
    await tick(deliverNow: true);
    _changed();
    final keys = {for (final m in queued) m.key};
    return store
        .messages(outgoing: true)
        .where((m) => keys.contains(m.key) && m.delivered)
        .length;
  }

  // ── Shared playlists (F3) ──

  /// Sends each friend the latest of what is shared with them, and revokes
  /// shares of playlists deleted here.
  Future<void> _pushShares() async {
    final due = shares.due();
    for (final s in due.gone) {
      shares.revoke(s);
    }
    if (due.gone.isNotEmpty) await service.deliver();
    final down = <String>{};
    for (final (share, snap, digest) in due.send) {
      if (down.contains(share.friend)) continue;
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
  }) async {
    final queued = cards.queue(friends, songUid, note: note, startMs: startMs);
    await tick(deliverNow: true);
    _changed();
    final keys = {for (final m in queued) m.key};
    return store
        .messages(outgoing: true)
        .where((m) => keys.contains(m.key) && m.delivered)
        .length;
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
    if (!invitationsOnly) {
      final f = await service.addFromInvite(inv);
      await tick();
      _changed();
      return f;
    }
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
    try {
      return await service.addFromInvite(inv);
    } finally {
      // A refused or unreachable first request removed the provisional
      // record: close the endpoint again and restore its gate.
      await tick();
      _changed();
    }
  }

  Future<void> accept(String identity) async {
    await tick();
    if (!invitationsOnly) {
      await service.accept(identity);
      await tick(deliverNow: true);
      _changed();
      return;
    }
    // Answer the asking household directly and report a failure, rather
    // than queue an add-accept for background retries.
    final f = store.friend(identity);
    if (f == null || f.state != FriendState.pendingIn) {
      throw const FriendProtocolError('not_asked');
    }
    // A friend synced in before this household's roster: nothing to send.
    final own = store.roster;
    if (own == null) throw StateError('Not ready yet');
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
    return {
      'available': available,
      'running': running,
      'error': _error,
      'can_sign': canSign,
      'name': store.householdName,
      'identity': store.identityPublic,
      'devices': r?.devices.length ?? 0,
      'relay_only': store.relayOnly,
      'notify': {
        'off': [...store.notices.off],
        'muted': [...store.notices.muted],
      },
      'rotate_suggested': store.rotateSuggested,
      'inviting': service.addWindowOpen,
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
            'cards':
                f.isFriend &&
                (f.caps.isEmpty || f.caps.contains(FriendCap.songCard)),
            'playlists':
                f.isFriend &&
                (f.caps.isEmpty || f.caps.contains(FriendCap.sharedPlaylist)),
            'presets':
                f.isFriend &&
                (f.caps.isEmpty || f.caps.contains(FriendCap.presets)),
            // Only a build that listed it can take messages (5.3).
            'messages': f.isFriend && f.caps.contains(FriendCap.message),
            'waiting': store
                .messages(outgoing: true)
                .where((m) => m.friend == f.identity && m.waiting)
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
