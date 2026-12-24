import 'dart:async';
import 'dart:convert';

import 'identity.dart' show isKeyHex;
import 'protocol.dart';
import 'roster.dart';
import 'shares.dart' show FriendShares;
import 'store.dart';

/// How the service reaches a friend's device: the Rust friend endpoint on
/// devices, a loopback in tests.
abstract interface class FriendTransport {
  /// Sends [body] to the device with friend key [key] and returns its
  /// reply. Throws when it can't be reached.
  Future<List<int>> request(String key, List<int> body, {String? relay});
}

/// What adding a friend starts from: a QR code or link carrying the
/// household's signed roster, a one-time token for the add window, and the
/// device whose window it is (the token lives only there).
class FriendInvite {
  const FriendInvite({required this.roster, required this.token, this.device});

  final Roster roster;
  final String token;

  /// The friend key of the device that showed the invite; null in links
  /// made before the field existed (then every device is tried).
  final String? device;

  static const scheme = 'maian://friend';

  String toUri() {
    final r = base64Url.encode(utf8.encode(jsonEncode(roster.toJson())));
    final d = device == null ? '' : '&d=$device';
    return '$scheme?v=1&t=$token$d&r=${r.replaceAll('=', '')}';
  }

  static final _embeddedUriRe = RegExp(
    r'''(?:^|[\s(<"'\[\u201c\u2018])(maian://friend\?[^\s<>"'()\[\]]+)''',
  );

  /// Extracts a `maian://friend?...` URI from [text], tolerating surrounding
  /// share text such as `"Add me as a friend on Mai An (...): maian://friend?..."`.
  static String? extractUri(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    final match = _embeddedUriRe.firstMatch(trimmed);
    if (match == null) return null;
    var candidate = match.group(1)!;
    while (candidate.isNotEmpty &&
        const {
          '.',
          ',',
          ';',
          ':',
          '!',
          '?',
        }.contains(candidate[candidate.length - 1])) {
      candidate = candidate.substring(0, candidate.length - 1);
    }
    return candidate.isEmpty ? null : candidate;
  }

  /// The shape only; [FriendService.addFromInvite] verifies the roster.
  /// Accepts either a bare `maian://friend?...` URI or share text containing
  /// an embedded invite URI.
  static FriendInvite? parse(String text) {
    final extracted = extractUri(text);
    if (extracted == null) return null;
    final uri = Uri.tryParse(extracted);
    if (uri == null ||
        uri.scheme != 'maian' ||
        uri.host != 'friend' ||
        uri.queryParameters['v'] != '1') {
      return null;
    }
    final t = uri.queryParameters['t'], r = uri.queryParameters['r'];
    final d = uri.queryParameters['d'];
    if (d != null && !isKeyHex(d)) return null;
    if (t == null || !RegExp(r'^[0-9a-f]{16,64}$').hasMatch(t) || r == null) {
      return null;
    }
    try {
      final roster = Roster.fromJson(
        jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(r)))),
      );
      if (roster == null || (d != null && !roster.hasDevice(d))) return null;
      return FriendInvite(roster: roster, token: t, device: d);
    } catch (_) {
      return null;
    }
  }
}

/// A feature's handler for one message type from a friend; [peer] is the
/// device key iroh authenticated.
typedef FriendHandler =
    Future<FriendMessage> Function(
      FriendRecord friend,
      FriendMessage m,
      String peer,
    );

/// One entry of the friend log: refusals, drops and roster changes, shown
/// in a friend's details.
class FriendLogEntry {
  const FriendLogEntry(this.at, this.peer, this.what, {this.friend});
  final int at;
  final String peer;
  final String what;
  final String? friend;
}

/// The friend protocol on one device (Friends plan, F0). Incoming
/// messages come to [handle] with the device key iroh authenticated;
/// outgoing ones go through [transport]. Only allowlisted types are acted
/// on, only from devices on a friend's signed roster.
class FriendService {
  FriendService(
    this.store, {
    required this.transport,
    this.caps = FriendCap.all,
    FriendRateLimit? limits,
    this.raceStagger = const Duration(milliseconds: 1500),
  }) : limits = limits ?? FriendRateLimit(now: store.nowAsDate);

  final FriendStore store;
  final FriendTransport transport;
  final List<String> caps;
  final FriendRateLimit limits;

  /// Delay before trying the next roster device in [send] `race` mode when
  /// the preferred device has not answered yet.
  final Duration raceStagger;
  final _handlers = <String, FriendHandler>{};
  final log = <FriendLogEntry>[];

  String? _addToken;
  int _addUntil = 0;

  /// Called after something friends changed arrived (refresh the screens).
  void Function()? onChange;

  /// Called when any inbound request arrives from a known friend household
  /// (P2 §7.3: trigger immediate delivery of queued items waiting for them).
  void Function(String identity)? onPeerHeard;

  /// When each friend was last heard from or reached by this device, ms.
  /// Kept in memory: written down, every message would be one more change
  /// for the household to sync.
  final seen = <String, int>{};

  void _sawPeer(String identity, String device) {
    seen[identity] = store.nowMs;
    _answered[identity] = device;
  }

  void on(String type, FriendHandler h) {
    if (!FriendType.requests.contains(type) ||
        FriendType.capFor(type) == null) {
      throw ArgumentError('not a feature message: $type');
    }
    _handlers[type] = h;
  }

  void _log(String peer, String what, {String? friend}) {
    log.add(FriendLogEntry(store.nowMs, peer, what, friend: friend));
    if (log.length > 200) log.removeRange(0, log.length - 200);
  }

  // ── Add window & persistent invites ──

  bool get legacyWindowOpen => _addToken != null && store.nowMs < _addUntil;

  /// True while either a legacy in-memory add window or any household-synced
  /// persistent invite is active: every capable device opens its gate under
  /// the Rust stranger budget (PLAN_FRIENDS P1).
  bool get addWindowOpen => legacyWindowOpen || store.activeInvites.isNotEmpty;

  /// Opens the add window and returns the invite to show as a QR code or
  /// link. Needs this household's roster.
  /// [device] is this device's friend key, so the scanner knows where the
  /// window is open.
  FriendInvite openAddWindow({
    Duration ttl = const Duration(minutes: 10),
    String? device,
  }) {
    final r = store.roster;
    if (r == null) throw StateError('No roster yet');
    if (device != null && !r.hasDevice(device)) {
      throw StateError('This device is not on the roster yet');
    }
    _addToken = store.newId();
    _addUntil = store.nowMs + ttl.inMilliseconds;
    return FriendInvite(roster: r, token: _addToken!, device: device);
  }

  void closeAddWindow() {
    _addToken = null;
    _addUntil = 0;
  }

  /// What the Rust friend endpoint should let in.
  Map<String, Object?> get gate => {
    'allow': store.allowedKeys.toList()..sort(),
    'open': addWindowOpen,
  };

  // ── Incoming ──

  /// Answers one request from device [peer] (its key, authenticated by
  /// iroh). Never throws.
  Future<List<int>> handle(String peer, List<int> bytes) async {
    try {
      return (await _handle(peer, bytes)).encode();
    } on FriendProtocolError catch (e) {
      _log(peer, 'refused: ${e.reason}');
      return FriendMessage.error(e.reason).encode();
    } catch (e) {
      _log(peer, 'failed: $e');
      return FriendMessage.error('failed').encode();
    }
  }

  Future<FriendMessage> _handle(String peer, List<int> bytes) async {
    if (!limits.take(peer)) throw const FriendProtocolError('rate_limited');
    final m = FriendMessage.decode(bytes);
    if (!FriendType.requests.contains(m.type)) {
      throw FriendProtocolError(
        FriendType.replies.contains(m.type) ? 'not_a_request' : 'unknown_type',
      );
    }
    if (m.type == FriendType.addRequest) return _addRequest(peer, m);

    var f = store.friendByDevice(peer);
    if (f == null) {
      // A known friend's new device presenting a newer roster or rotation.
      f = await _introduce(peer, m);
      if (f == null) throw const FriendProtocolError('unknown_peer');
    }
    if (m.type == FriendType.addAccept) return _addAccept(f, m);
    if (m.type == FriendType.addCancel) return _addCancel(f, m);
    if (!f.isFriend) throw const FriendProtocolError('not_friends');
    seen[f.identity] = store.nowMs;
    onPeerHeard?.call(f.identity);

    f = f.copyWith(lastSeen: store.nowMs);
    switch (m.type) {
      case FriendType.hello:
        f = await _takeRoster(f, m.body['roster'], peer) ?? f;
        final theirCaps = [
          if (m.body['caps'] case final List l)
            for (final c in l.take(32))
              if (c is String && c.length <= 40) c,
        ];
        store.putFriend(f.copyWith(caps: theirCaps));
        onChange?.call();
        return FriendMessage.ok({
          'v': kFriendProtocolVersion,
          'caps': caps,
          if (store.roster case final r?) 'roster': r.toJson(),
        });
      case FriendType.roster:
        store.putFriend(await _takeRoster(f, m.body['roster'], peer) ?? f);
        onChange?.call();
        return FriendMessage.ok();
      case FriendType.rotate:
        await _rotate(f, m.body['rotation'], peer);
        return FriendMessage.ok();
      case FriendType.ping:
        return FriendMessage.ok({'t': store.nowMs});
    }
    final cap = FriendType.capFor(m.type);
    final h = _handlers[m.type];
    if (cap == null || !caps.contains(cap) || h == null) {
      throw const FriendProtocolError('unsupported');
    }
    return h(f, m, peer);
  }

  Future<FriendRecord?> _introduce(String peer, FriendMessage m) async {
    if (m.type == FriendType.rotate) {
      final rot = IdentityRotation.fromJson(m.body['rotation']);
      final held = rot == null ? null : store.friend(rot.from);
      if (held == null || !rot!.roster.hasDevice(peer)) return null;
      return await _rotate(held, m.body['rotation'], peer);
    }
    final r = Roster.fromJson(m.body['roster']);
    if (r == null || !r.hasDevice(peer)) return null;
    final held = store.friend(r.identity);
    if (held == null) return null;
    final updated = await _takeRoster(held, m.body['roster'], peer);
    if (updated == null) return null;
    store.putFriend(updated);
    _log(
      peer,
      'new device, roster ${updated.roster.version}',
      friend: held.identity,
    );
    return updated;
  }

  /// [f] with the roster in [raw] when it is newer and valid.
  Future<FriendRecord?> _takeRoster(
    FriendRecord f,
    Object? raw,
    String peer,
  ) async {
    final r = Roster.fromJson(raw);
    if (r == null) return null;
    final ok = await Roster.accept(f.roster, r);
    if (ok == null) return null;
    _log(peer, 'roster ${ok.version}', friend: f.identity);
    // Their devices changed: always-on ones first again.
    _answered.remove(f.identity);
    return f.copyWith(roster: ok);
  }

  Future<FriendRecord?> _rotate(
    FriendRecord f,
    Object? raw,
    String peer,
  ) async {
    final rot = IdentityRotation.fromJson(raw);
    if (rot == null || rot.from != f.identity || !await rot.verify()) {
      throw const FriendProtocolError('bad_rotation');
    }
    final moved = f.copyWith(identity: rot.to, roster: rot.roster);
    // Messages and shares follow the new key.
    for (final s in store.shares(friend: f.identity)) {
      store.share(s.playlist, rot.to, editable: s.editable);
    }
    FriendShares(store).moveCopies(f.identity, rot.to);
    store.removeFriend(f.identity);
    store.putFriend(moved);
    _log(peer, 'identity rotated', friend: rot.to);
    onChange?.call();
    return moved;
  }

  Future<FriendMessage> _addRequest(String peer, FriendMessage m) async {
    final token = m.body['token'];
    if (token is! String || token.isEmpty) {
      throw const FriendProtocolError('not_open');
    }
    final inv = store.inviteByToken(token);
    if (inv != null) {
      return _addRequestPersistent(peer, m, inv);
    }
    // Legacy 5.3 in-memory add window fallback (24-hex token).
    if (legacyWindowOpen && token == _addToken) {
      return _addRequestLegacy(peer, m);
    }
    // P1 persistent invites use 32-hex tokens: if not yet in local cells,
    // answer unknown_token (retryable while household sync catches up).
    if (token.length >= 32) {
      throw const FriendProtocolError('unknown_token');
    }
    throw const FriendProtocolError('not_open');
  }

  Future<FriendMessage> _addRequestPersistent(
    String peer,
    FriendMessage m,
    FriendInviteRecord inv,
  ) async {
    final now = store.nowMs;
    if (inv.state == FriendInviteState.revoked) {
      throw const FriendProtocolError('revoked');
    }
    if (inv.isExpired(now)) {
      throw const FriendProtocolError('expired');
    }
    final r = Roster.fromJson(m.body['roster']);
    if (r == null || !r.hasDevice(peer) || !await r.verify()) {
      throw const FriendProtocolError('bad_roster');
    }
    if (r.identity == store.identityPublic) {
      throw const FriendProtocolError('self');
    }
    // Re-check invite state after async signature verification.
    final latest = store.invite(inv.id);
    if (latest == null || latest.state == FriendInviteState.revoked) {
      throw const FriendProtocolError('revoked');
    }
    if (latest.isExpired(store.nowMs)) {
      throw const FriendProtocolError('expired');
    }
    final alreadyUsed = store.hasInviteUse(latest.id, r.identity);
    if (!alreadyUsed) {
      if (latest.state == FriendInviteState.done) {
        throw const FriendProtocolError('used');
      }
      if (store.inviteUses(latest.id).length >= latest.cap) {
        throw const FriendProtocolError('used');
      }
      store.recordUse(latest.id, requester: r.identity, name: r.name);
    }

    final held = store.friend(r.identity);
    var mutual = false;
    if (held != null && held.isFriend) {
      store.putFriend(await _takeRoster(held, m.body['roster'], peer) ?? held);
    } else if (held?.state == FriendState.pendingOut) {
      mutual = true;
      store.removePendingMessages(r.identity, type: FriendType.addRequest);
      store.putFriend(
        held!.copyWith(
          roster: (await Roster.accept(held.roster, r)) ?? r,
          state: FriendState.friend,
          via: latest.id,
          clearAsk: true,
        ),
      );
      store.markInviteDone(latest.id);
      store.queue(r.identity, FriendType.addAccept, {
        if (store.roster case final o?) 'roster': o.toJson(),
      });
      onPeerHeard?.call(r.identity);
    } else if (held?.state == FriendState.pendingIn && alreadyUsed) {
      // Idempotent retry: refresh roster if newer without duplicating state.
      store.putFriend(await _takeRoster(held!, m.body['roster'], peer) ?? held);
    } else {
      store.putFriend(
        FriendRecord(
          identity: r.identity,
          name: r.name,
          roster: r,
          state: FriendState.pendingIn,
          addedAt: store.nowMs,
          via: latest.id,
        ),
      );
    }
    _log(peer, 'add request', friend: r.identity);
    onChange?.call();
    return FriendMessage.ok({
      if (store.roster case final o?) 'roster': o.toJson(),
      if (latest.expiresAt > 0) 'exp': latest.expiresAt,
      if (mutual) 'mutual': true,
    });
  }

  Future<FriendMessage> _addRequestLegacy(String peer, FriendMessage m) async {
    final r = Roster.fromJson(m.body['roster']);
    if (r == null || !r.hasDevice(peer) || !await r.verify()) {
      throw const FriendProtocolError('bad_roster');
    }
    // Re-check legacy window after async verify.
    if (!legacyWindowOpen || m.body['token'] != _addToken) {
      throw const FriendProtocolError('not_open');
    }
    if (r.identity == store.identityPublic) {
      throw const FriendProtocolError('self');
    }
    final held = store.friend(r.identity);
    var mutual = false;
    if (held != null && held.isFriend) {
      // Already friends: take the roster if newer.
      store.putFriend(await _takeRoster(held, m.body['roster'], peer) ?? held);
    } else {
      mutual = held?.state == FriendState.pendingOut;
      if (mutual) {
        store.removePendingMessages(r.identity, type: FriendType.addRequest);
      }
      store.putFriend(
        FriendRecord(
          identity: r.identity,
          name: r.name,
          roster: r,
          // Both scanned each other: that is consent from both sides.
          state: mutual ? FriendState.friend : FriendState.pendingIn,
          addedAt: store.nowMs,
        ),
      );
      if (mutual) {
        store.queue(r.identity, FriendType.addAccept, {
          if (store.roster case final o?) 'roster': o.toJson(),
        });
        onPeerHeard?.call(r.identity);
      }
    }
    _log(peer, 'add request', friend: r.identity);
    onChange?.call();
    return FriendMessage.ok({
      if (store.roster case final o?) 'roster': o.toJson(),
      if (mutual) 'mutual': true,
    });
  }

  Future<FriendMessage> _addAccept(FriendRecord f, FriendMessage m) async {
    if (f.state == FriendState.friend) return FriendMessage.ok();
    if (f.state != FriendState.pendingOut) {
      throw const FriendProtocolError('not_asked');
    }
    final updated = await _takeRoster(f, m.body['roster'], '') ?? f;
    store.removePendingMessages(f.identity, type: FriendType.addRequest);
    store.putFriend(
      updated.copyWith(state: FriendState.friend, clearAsk: true),
    );
    onChange?.call();
    return FriendMessage.ok();
  }

  /// Requester withdrew a pending incoming request (PLAN_FRIENDS P2 §7.1).
  Future<FriendMessage> _addCancel(FriendRecord f, FriendMessage m) async {
    if (f.state == FriendState.pendingIn) {
      store.removeFriend(f.identity);
      _log('', 'add cancelled', friend: f.identity);
      onChange?.call();
    }
    return FriendMessage.ok();
  }

  // ── Outgoing ──

  /// Per friend, the device key that answered last (memory only).
  final Map<String, String> _answered = {};

  /// Sends [m] to [f]'s devices, always-on first (or [prefer] first when
  /// given), and returns the first reply. With [race] true, dials [prefer]
  /// first and starts each next device if the current one fails or stays
  /// quiet past [raceStagger], so an always-on Companion answers while the
  /// inviting phone sleeps. Throws [FriendUnreachable] when none answered.
  Future<FriendMessage> send(
    FriendRecord f,
    FriendMessage m, {
    String? only,
    String? prefer,
    bool race = false,
  }) async {
    final bytes = m.encode();
    // The device that answered last goes first (5.3 fixes C11): their
    // Companion may be asleep, and dialing it first cost every message a
    // full timeout before their phone got it.
    prefer ??= only == null ? _answered[f.identity] : null;
    final List<RosterDevice> order;
    if (only != null) {
      order = [?f.roster.device(only)];
    } else if (prefer != null && f.roster.device(prefer) != null) {
      order = [
        f.roster.device(prefer)!,
        for (final d in f.roster.dialOrder)
          if (d.key != prefer) d,
      ];
    } else {
      order = f.roster.dialOrder;
    }
    if (race && order.isNotEmpty) {
      return _sendRace(f.identity, order, bytes, prefer: prefer);
    }
    Object? last;
    for (final d in order) {
      try {
        final reply = await transport.request(d.key, bytes, relay: d.relay);
        final decoded = FriendMessage.decode(reply);
        _sawPeer(f.identity, d.key);
        return decoded;
      } catch (e) {
        last = e;
        if (_answered[f.identity] == d.key) _answered.remove(f.identity);
      }
    }
    throw FriendUnreachable(f.identity, last);
  }

  static const _finalAddRefusals = {
    'revoked',
    'expired',
    'used',
    'self',
    'bad_roster',
  };

  Future<FriendMessage> _sendRace(
    String friendId,
    List<RosterDevice> order,
    List<int> bytes, {
    String? prefer,
  }) async {
    final done = Completer<FriendMessage>();
    var nextIndex = 0;
    var inFlight = 0;
    Object? lastError;
    FriendMessage? bestRefusal;
    Timer? stagger;

    bool isFinal(FriendMessage reply, String devKey) {
      final reason = reply.body['reason'];
      if (reason is! String) return false;
      if (_finalAddRefusals.contains(reason)) return true;
      // Legacy not_open is final only when it came from `d` and there are no
      // other devices left to check, or keep trying other devices in case
      // another device holds the synced invite.
      return false;
    }

    int refusalRank(FriendMessage msg) => switch (msg.body['reason']) {
      'revoked' || 'expired' || 'used' || 'self' || 'bad_roster' => 4,
      'not_open' => 3,
      'unknown_token' => 2,
      _ => 1,
    };

    void recordRefusal(FriendMessage reply, String devKey) {
      // PLAN_FRIENDS P2 §7.1: `not_open` is final ONLY when it came from `d`
      // (`prefer`). A legacy 5.3 device on the roster that doesn't know a
      // persistent invite token answers `not_open` — treat that as retryable
      // `unknown_token` so we don't permanently abort while `d` is offline.
      final effective =
          reply.body['reason'] == 'not_open' &&
              prefer != null &&
              devKey != prefer
          ? FriendMessage.error('unknown_token')
          : reply;
      if (bestRefusal == null ||
          refusalRank(effective) > refusalRank(bestRefusal!)) {
        bestRefusal = effective;
      }
    }

    void finishIfExhausted() {
      if (done.isCompleted) return;
      if (inFlight == 0 && nextIndex >= order.length) {
        stagger?.cancel();
        if (bestRefusal != null) {
          done.complete(bestRefusal!);
        } else {
          done.completeError(FriendUnreachable(friendId, lastError));
        }
      }
    }

    late void Function() launchNext;
    launchNext = () {
      if (done.isCompleted || nextIndex >= order.length) return;
      final d = order[nextIndex++];
      inFlight++;
      if (nextIndex < order.length) {
        stagger?.cancel();
        stagger = Timer(raceStagger, launchNext);
      }
      unawaited(
        transport
            .request(d.key, bytes, relay: d.relay)
            .then(
              (raw) {
                inFlight--;
                if (done.isCompleted) return;
                try {
                  final reply = FriendMessage.decode(raw);
                  _sawPeer(friendId, d.key);
                  if (reply.type == FriendType.ok || isFinal(reply, d.key)) {
                    stagger?.cancel();
                    done.complete(reply);
                    return;
                  }
                  recordRefusal(reply, d.key);
                } catch (e) {
                  lastError = e;
                }
                if (nextIndex < order.length) {
                  stagger?.cancel();
                  launchNext();
                } else {
                  finishIfExhausted();
                }
              },
              onError: (Object e) {
                inFlight--;
                if (_answered[friendId] == d.key) _answered.remove(friendId);
                if (done.isCompleted) return;
                lastError = e;
                if (nextIndex < order.length) {
                  stagger?.cancel();
                  launchNext();
                } else {
                  finishIfExhausted();
                }
              },
            ),
      );
    };

    launchNext();
    return done.future;
  }

  /// Adds the household in [invite]: verifies its roster, handles mutual-link
  /// rendezvous when they already asked us (`pendingIn` → immediate accept),
  /// otherwise stores `pendingOut` + durable `add_request` outbox entry and
  /// tries immediate race delivery.
  ///
  /// On transient unreachable / `unknown_token` / `busy`, `pendingOut` and the
  /// outbox entry are KEPT (PLAN_FRIENDS P2 §7.3) so any household device
  /// retries automatically. Final refusals (`revoked`, `expired`, `used`,
  /// `not_open`, `self`, `bad_roster`) and local [FriendLinkDown] throw.
  Future<FriendRecord> addFromInvite(FriendInvite invite) async {
    final r = invite.roster;
    if (!await r.verify()) throw const FriendProtocolError('bad_roster');
    if (r.identity == store.identityPublic) {
      throw const FriendProtocolError('self');
    }
    final own = store.roster;
    if (own == null) throw StateError('No roster yet');
    final held = store.friend(r.identity);

    // Mutual-link rendezvous: they already asked us -> promote to friend now
    // and queue add_accept instead of duplicating an outgoing request.
    if (held != null && held.state == FriendState.pendingIn) {
      final newer = await Roster.accept(held.roster, r);
      if (newer != null) store.putFriend(held.copyWith(roster: newer));
      await accept(held.identity);
      onChange?.call();
      return store.friend(r.identity)!;
    }
    if (held != null && held.isFriend) {
      final newer = await Roster.accept(held.roster, r);
      if (newer != null) store.putFriend(held.copyWith(roster: newer));
      onChange?.call();
      return store.friend(r.identity)!;
    }

    final ask = FriendAskState(
      inviteDevice: invite.device,
      firstAt: store.nowMs,
    );
    var f =
        held?.copyWith(
          roster: (await Roster.accept(held.roster, r)) ?? held.roster,
          ask: ask,
        ) ??
        FriendRecord(
          identity: r.identity,
          name: r.name,
          roster: r,
          state: FriendState.pendingOut,
          addedAt: store.nowMs,
          ask: ask,
        );
    // Keep prior waiting add_request messages intact until the new link is
    // accepted or transiently queued, so rollback on failure never leaves a
    // wedged pendingOut with an empty outbox (B1).
    final priorWaiting = [
      for (final m in store.messages(friend: r.identity, outgoing: true))
        if (m.waiting && m.type == FriendType.addRequest) m,
    ];
    store.putFriend(f);
    final queued = store.queue(r.identity, FriendType.addRequest, {
      'token': invite.token,
      'roster': own.toJson(),
      if (invite.device != null) 'd': invite.device,
    });

    final outcome = await _deliverOneAddRequest(f, queued, interactive: true);
    if (outcome.linkDown case final FriendLinkDown down) {
      if (held == null) {
        store.removeFriend(r.identity);
      } else {
        store.deleteMessage(queued);
        store.putFriend(held);
      }
      throw FriendUnreachable(r.identity, down);
    }
    if (outcome.finalRefusal case final String reason) {
      if (held == null) {
        store.removeFriend(r.identity);
      } else {
        store.markRefused(queued, reason);
        store.putFriend(held);
      }
      throw FriendProtocolError(reason);
    }
    for (final old in priorWaiting) {
      store.deleteMessage(old);
    }
    onChange?.call();
    return store.friend(r.identity) ?? f;
  }

  /// Withdraws an outgoing pending request: drops queued `add_request`, sends
  /// best-effort `add_cancel` to the peer, and deletes the local pending record.
  Future<void> cancelRequest(String identity) async {
    final f = store.friend(identity);
    if (f == null || f.state != FriendState.pendingOut) return;
    store.removePendingMessages(identity, type: FriendType.addRequest);
    if (f.ask?.delivered == true || f.ask == null) {
      try {
        await send(
          f,
          FriendMessage(FriendType.addCancel, id: store.newId()),
          prefer: f.ask?.inviteDevice,
          race: true,
        );
      } catch (_) {
        // Best-effort: local cancellation still completes immediately.
      }
    }
    store.removeFriend(identity);
    onChange?.call();
  }

  /// Marks any expired undelivered `pendingOut` requests as failed(expired)
  /// so they stop retrying after their invite expiry or 30-day default.
  bool expirePendingAdds() {
    var changed = false;
    final now = store.nowMs;
    for (final f in store.friends) {
      if (f.state != FriendState.pendingOut) continue;
      final ask = f.ask;
      if (ask == null || ask.failed != null) continue;
      if (!ask.isExpired(now)) continue;
      for (final m in store.messages(friend: f.identity, outgoing: true)) {
        if (m.waiting && m.type == FriendType.addRequest) {
          store.markRefused(m, 'expired');
        }
      }
      store.putFriend(f.copyWith(ask: ask.copyWith(failed: 'expired')));
      changed = true;
    }
    return changed;
  }

  /// Goodbyes on their way to somebody no longer held here: the endpoint
  /// stays up for them.
  int parting = 0;

  static const _finalAddRequestRefusals = {
    'expired',
    'revoked',
    'used',
    'not_open',
    'self',
    'bad_roster',
  };

  Future<({bool delivered, String? finalRefusal, FriendLinkDown? linkDown})>
  _deliverOneAddRequest(
    FriendRecord f,
    FriendMessageRecord m, {
    bool interactive = false,
  }) async {
    final token = m.body['token'];
    final prefer = m.body['d'] is String
        ? m.body['d'] as String
        : f.ask?.inviteDevice;
    final own = store.roster;
    if (token is! String || own == null) {
      return (delivered: false, finalRefusal: null, linkDown: null);
    }
    // As the request stands once the answer is in: another attempt may have
    // got through meanwhile, or it was cancelled, and a late failure must
    // not undo that.
    FriendAskState askOf(FriendRecord? now) =>
        now?.ask ??
        f.ask ??
        FriendAskState(inviteDevice: prefer, firstAt: m.at, tries: m.tries);
    ({bool delivered, String? finalRefusal, FriendLinkDown? linkDown})?
    settled() {
      final now = store.message(m.key);
      final friend = store.friend(f.identity);
      final accepted = friend?.isFriend ?? false;
      if (now != null && now.waiting && friend != null && !accepted) {
        return null;
      }
      return (
        delivered: accepted || (now?.delivered ?? false),
        finalRefusal: null,
        linkDown: null,
      );
    }

    try {
      final reply = await send(
        f,
        FriendMessage(
          FriendType.addRequest,
          id: m.id,
          body: {'token': token, 'roster': own.toJson()},
        ),
        prefer: prefer,
        race: true,
      );
      if (reply.type == FriendType.ok) {
        final latest = store.friend(f.identity);
        if (latest == null) {
          // Cancelled while it was on its way: they are told so too.
          parting++;
          unawaited(
            send(
              f,
              FriendMessage(FriendType.addCancel, id: store.newId()),
              prefer: prefer,
              race: true,
            ).then((_) {}, onError: (_) {}).whenComplete(() => parting--),
          );
          return (delivered: false, finalRefusal: null, linkDown: null);
        }
        store.markDelivered(m);
        final taken = await _takeRoster(latest, reply.body['roster'], '');
        var updated = store.friend(f.identity);
        if (taken != null) updated = updated?.copyWith(roster: taken.roster);
        if (updated == null || updated.isFriend) {
          if (updated != null) store.putFriend(updated);
          return (delivered: true, finalRefusal: null, linkDown: null);
        }
        final ask = askOf(updated);
        final exp = (reply.body['exp'] as num?)?.toInt();
        if (reply.body['mutual'] == true) {
          updated = updated.copyWith(state: FriendState.friend, clearAsk: true);
        } else {
          updated = updated.copyWith(
            ask: ask.copyWith(
              lastAt: store.nowMs,
              tries: ask.tries + 1,
              clearLastError: true,
              expiresAt: exp ?? ask.expiresAt,
              delivered: true,
            ),
          );
        }
        store.putFriend(updated);
        return (delivered: true, finalRefusal: null, linkDown: null);
      }
      if (settled() case final done?) return done;
      final latest = store.friend(f.identity)!;
      final ask = askOf(latest);
      final reason = '${reply.body['reason'] ?? 'refused'}';
      if (_finalAddRequestRefusals.contains(reason)) {
        if (!interactive) {
          store.markRefused(m, reason);
          store.putFriend(
            latest.copyWith(
              ask: ask.copyWith(
                lastAt: store.nowMs,
                tries: ask.tries + 1,
                failed: reason,
              ),
            ),
          );
          onChange?.call();
        }
        _log('', 'refused: $reason', friend: f.identity);
        return (delivered: false, finalRefusal: reason, linkDown: null);
      }
      // Retryable protocol refusal (`unknown_token`, `busy`, `rate_limited`).
      store.markTried(m);
      store.putFriend(
        latest.copyWith(
          ask: ask.copyWith(
            lastAt: store.nowMs,
            tries: ask.tries + 1,
            lastError: reason,
          ),
        ),
      );
      if (!interactive && ask.lastError != reason) onChange?.call();
      _log('', 'retryable: $reason', friend: f.identity);
      return (delivered: false, finalRefusal: null, linkDown: null);
    } on FriendUnreachable catch (e) {
      if (settled() case final done?) return done;
      for (
        Object? c = e;
        c != null;
        c = c is FriendUnreachable ? c.cause : null
      ) {
        if (c is FriendLinkDown) {
          return (delivered: false, finalRefusal: null, linkDown: c);
        }
      }
      store.markTried(m);
      final latest = store.friend(f.identity)!;
      final ask = askOf(latest);
      store.putFriend(
        latest.copyWith(
          ask: ask.copyWith(
            lastAt: store.nowMs,
            tries: ask.tries + 1,
            lastError: 'offline',
          ),
        ),
      );
      if (!interactive && ask.lastError != 'offline') onChange?.call();
      return (delivered: false, finalRefusal: null, linkDown: null);
    }
  }

  /// Accepts a pending request, marks its source invite done (one person per
  /// link), and tells them.
  Future<void> accept(String identity) async {
    final f = store.friend(identity);
    if (f == null || f.state != FriendState.pendingIn) return;
    if (f.via case final invId?) {
      store.markInviteDone(invId);
    }
    store.putFriend(f.copyWith(state: FriendState.friend));
    store.queue(identity, FriendType.addAccept, {
      if (store.roster case final r?) 'roster': r.toJson(),
    });
    await deliver(only: identity);
  }

  /// Turns down a pending request (nothing is sent).
  void decline(String identity) {
    final f = store.friend(identity);
    if (f != null && f.state == FriendState.pendingIn) {
      store.removeFriend(identity);
    }
  }

  /// Says hello: caps and rosters both ways. Returns the friend as updated.
  Future<FriendRecord> hello(FriendRecord f) async {
    final reply = await send(
      f,
      FriendMessage(
        FriendType.hello,
        body: {
          'v': kFriendProtocolVersion,
          'caps': caps,
          if (store.roster case final r?) 'roster': r.toJson(),
        },
      ),
      race: true,
    );
    if (reply.type != FriendType.ok) {
      throw FriendProtocolError('${reply.body['reason'] ?? 'refused'}');
    }
    // As they are now: renamed or removed while this was on its way.
    final now = store.friend(f.identity);
    if (now == null) throw FriendUnreachable(f.identity, 'removed');
    final taken = await _takeRoster(now, reply.body['roster'], '');
    var updated = store.friend(f.identity);
    if (updated == null) throw FriendUnreachable(f.identity, 'removed');
    if (taken != null) updated = updated.copyWith(roster: taken.roster);
    updated = updated.copyWith(
      caps: [
        if (reply.body['caps'] case final List l)
          for (final c in l.take(32))
            if (c is String) c,
      ],
      lastSeen: store.nowMs,
    );
    store.putFriend(updated);
    return updated;
  }

  /// Delivers what waits in the outbox, oldest first, friend by friend.
  /// Any device of the household may run it; receivers drop repeats.
  /// When [onlyTypes] is given, only messages whose type is in [onlyTypes]
  /// are delivered (used by `invitationsOnly` for handshake-only delivery).
  /// Returns how many went.
  Future<int> deliver({String? only, Set<String>? onlyTypes}) async {
    var n = 0;
    final waiting =
        store
            .messages(outgoing: true)
            .where(
              (m) =>
                  m.waiting &&
                  (only == null || m.friend == only) &&
                  (onlyTypes == null || onlyTypes.contains(m.type)),
            )
            .toList()
          ..sort((a, b) => a.at.compareTo(b.at));
    final byFriend = <String, List<FriendMessageRecord>>{};
    for (final m in waiting) {
      (byFriend[m.friend] ??= []).add(m);
    }
    for (final entry in byFriend.entries) {
      var f = store.friend(entry.key);
      if (f == null) continue;
      final handshakes = [
        for (final m in entry.value)
          if (FriendType.handshake.contains(m.type)) m,
      ];
      final features = [
        for (final m in entry.value)
          if (!FriendType.handshake.contains(m.type)) m,
      ];
      // Deliver handshake messages first (allowed for non-friends, race-dialed,
      // with roster refreshed at send time).
      for (final m in handshakes) {
        if (m.type == FriendType.addRequest) {
          if (f!.isFriend) {
            store.markDelivered(m);
            continue;
          }
          final r = await _deliverOneAddRequest(f, m);
          if (r.delivered) {
            n++;
            f = store.friend(entry.key) ?? f;
          }
          continue;
        }
        try {
          final body = m.type == FriendType.addAccept
              ? {
                  ...m.body,
                  if (store.roster case final own?) 'roster': own.toJson(),
                }
              : m.body;
          final reply = await send(
            f!,
            FriendMessage(m.type, id: m.id, body: body),
            race: true,
          );
          if (reply.type == FriendType.ok) {
            store.markDelivered(m);
            n++;
          } else if (reply.body['reason'] == 'not_asked' ||
              _final.contains(reply.body['reason'])) {
            store.markRefused(m, '${reply.body['reason']}');
            _log('', 'refused: ${reply.body['reason']}', friend: f.identity);
          } else {
            store.markTried(m);
            _log('', 'refused: ${reply.body['reason']}', friend: f.identity);
          }
        } on FriendUnreachable {
          store.markTried(m);
        }
      }
      if (features.isEmpty || f == null || !f.isFriend) continue;
      // Marks as tried what is still waiting, and says so once.
      void tried(Iterable<FriendMessageRecord> all) {
        var any = false;
        for (final m in all) {
          if (store.markTried(m)) any = true;
        }
        if (any) onChange?.call();
      }

      try {
        // Ask again what they can do when a message needs more than they
        // said (they may have updated).
        final missing = features.any((m) {
          final cap = FriendType.capFor(m.type);
          return cap != null && !f!.caps.contains(cap);
        });
        if (f.caps.isEmpty || missing) f = await hello(f);
        for (final m in features) {
          final cap = FriendType.capFor(m.type);
          if (cap != null && !f.caps.contains(cap)) continue; // they can't
          // Deleted, or delivered by another device, while earlier ones went.
          if (store.message(m.key)?.waiting != true) continue;
          final reply = await send(
            f,
            FriendMessage(m.type, id: m.id, body: m.body),
            // Their second device is tried while the first stays quiet. Only
            // what is kept by its id: a playlist change taken by two of
            // their devices would be made twice.
            race: _kept.contains(m.type),
          );
          // Each outcome is told as it happens: a page shows it at once.
          if (reply.type == FriendType.ok) {
            if (store.markDelivered(m)) onChange?.call();
            n++;
          } else if (_final.contains(reply.body['reason'])) {
            if (store.markRefused(m, '${reply.body['reason']}')) {
              onChange?.call();
            }
            _log('', 'refused: ${reply.body['reason']}', friend: f.identity);
          } else {
            tried([m]);
            _log('', 'refused: ${reply.body['reason']}', friend: f.identity);
            if (reply.body['reason'] == 'unknown_peer' ||
                reply.body['reason'] == 'not_friends') {
              tried(features);
              break;
            }
          }
        }
      } on FriendUnreachable {
        tried(features);
      } on FriendProtocolError catch (e) {
        // They answered the hello with a refusal (too many requests, a
        // roster still on its way): these wait, and other friends' go on.
        tried(features);
        _log('', 'refused: ${e.reason}', friend: entry.key);
      }
    }
    return n;
  }

  /// What a household stores once per id, however many devices take it.
  static const _kept = {
    FriendType.message,
    FriendType.songCard,
    FriendType.preset,
  };

  /// Refusals that won't change on a retry.
  static const _final = {
    'not_allowed',
    'bad_message',
    'bad_card',
    'bad_preset',
    'malformed',
    'too_large',
    'not_shared',
    'read_only',
    'too_many',
  };

  /// Tells every friend about a new roster (best effort; a later hello
  /// carries it too).
  Future<void> pushRoster(
    Roster r, {
    bool acceptedOnly = false,
    String? only,
  }) async {
    for (final f in store.friends) {
      if (only != null && f.identity != only) continue;
      if (acceptedOnly && !f.isFriend) continue;
      try {
        await send(
          f,
          FriendMessage(FriendType.roster, body: {'roster': r.toJson()}),
        );
      } catch (_) {}
    }
  }

  /// Tells every friend about a key rotation (best effort).
  Future<void> pushRotation(IdentityRotation rot) async {
    for (final f in store.friends.where((f) => f.isFriend)) {
      try {
        await send(
          f,
          FriendMessage(FriendType.rotate, body: {'rotation': rot.toJson()}),
        );
      } catch (_) {}
    }
  }
}

class FriendUnreachable implements Exception {
  const FriendUnreachable(this.friend, this.cause);
  final String friend;
  final Object? cause;
  @override
  String toString() => 'FriendUnreachable($friend: $cause)';
}

/// This device's own friend link isn't running (it couldn't start, or the
/// library dropped it twice): nothing was sent, the other side wasn't
/// tried.
class FriendLinkDown extends FriendUnreachable {
  const FriendLinkDown(super.friend, super.cause);
  @override
  String toString() => 'FriendLinkDown($friend: $cause)';
}
