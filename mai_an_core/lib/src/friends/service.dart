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

  /// The shape only; [FriendService.addFromInvite] verifies the roster.
  static FriendInvite? parse(String text) {
    final uri = Uri.tryParse(text.trim());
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
  }) : limits = limits ?? FriendRateLimit(now: store.nowAsDate);

  final FriendStore store;
  final FriendTransport transport;
  final List<String> caps;
  final FriendRateLimit limits;
  final _handlers = <String, FriendHandler>{};
  final log = <FriendLogEntry>[];

  String? _addToken;
  int _addUntil = 0;

  /// Called after something friends changed arrived (refresh the screens).
  void Function()? onChange;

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

  // ── Add window ──

  bool get addWindowOpen => _addToken != null && store.nowMs < _addUntil;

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
    if (!f.isFriend) throw const FriendProtocolError('not_friends');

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
    if (!addWindowOpen || token is! String || token != _addToken) {
      throw const FriendProtocolError('not_open');
    }
    final r = Roster.fromJson(m.body['roster']);
    if (r == null || !r.hasDevice(peer) || !await r.verify()) {
      throw const FriendProtocolError('bad_roster');
    }
    if (r.identity == store.identityPublic) {
      throw const FriendProtocolError('self');
    }
    final held = store.friend(r.identity);
    if (held != null && held.isFriend) {
      // Already friends: take the roster if newer.
      store.putFriend(await _takeRoster(held, m.body['roster'], peer) ?? held);
    } else {
      store.putFriend(
        FriendRecord(
          identity: r.identity,
          name: r.name,
          roster: r,
          // Both scanned each other: that is consent from both sides.
          state: held?.state == FriendState.pendingOut
              ? FriendState.friend
              : FriendState.pendingIn,
          addedAt: store.nowMs,
        ),
      );
    }
    _log(peer, 'add request', friend: r.identity);
    onChange?.call();
    return FriendMessage.ok({
      if (store.roster case final o?) 'roster': o.toJson(),
    });
  }

  Future<FriendMessage> _addAccept(FriendRecord f, FriendMessage m) async {
    if (f.state == FriendState.friend) return FriendMessage.ok();
    if (f.state != FriendState.pendingOut) {
      throw const FriendProtocolError('not_asked');
    }
    final updated = await _takeRoster(f, m.body['roster'], '') ?? f;
    store.putFriend(updated.copyWith(state: FriendState.friend));
    onChange?.call();
    return FriendMessage.ok();
  }

  // ── Outgoing ──

  /// Sends [m] to [f]'s devices, always-on first, and returns the first
  /// reply. Throws [FriendUnreachable] when none answered.
  Future<FriendMessage> send(
    FriendRecord f,
    FriendMessage m, {
    String? only,
  }) async {
    final bytes = m.encode();
    Object? last;
    final order = only == null ? f.roster.dialOrder : [?f.roster.device(only)];
    for (final d in order) {
      try {
        final reply = await transport.request(d.key, bytes, relay: d.relay);
        return FriendMessage.decode(reply);
      } catch (e) {
        last = e;
      }
    }
    throw FriendUnreachable(f.identity, last);
  }

  /// Adds the household in [invite]: verifies its roster, keeps it as
  /// asked, and sends our request. Returns the pending friend.
  Future<FriendRecord> addFromInvite(FriendInvite invite) async {
    final r = invite.roster;
    if (!await r.verify()) throw const FriendProtocolError('bad_roster');
    if (r.identity == store.identityPublic) {
      throw const FriendProtocolError('self');
    }
    final own = store.roster;
    if (own == null) throw StateError('No roster yet');
    final held = store.friend(r.identity);
    var f =
        held ??
        FriendRecord(
          identity: r.identity,
          name: r.name,
          roster: r,
          state: FriendState.pendingOut,
          addedAt: store.nowMs,
        );
    if (held != null && (await Roster.accept(held.roster, r)) != null) {
      f = held.copyWith(roster: r);
    }
    store.putFriend(f);
    final FriendMessage reply;
    try {
      reply = await send(
        f,
        FriendMessage(
          FriendType.addRequest,
          body: {'token': invite.token, 'roster': own.toJson()},
        ),
        only: invite.device,
      );
    } catch (_) {
      if (held == null) store.removeFriend(r.identity);
      rethrow;
    }
    if (reply.type != FriendType.ok) {
      if (held == null) store.removeFriend(r.identity);
      throw FriendProtocolError('${reply.body['reason'] ?? 'refused'}');
    }
    onChange?.call();
    return store.friend(r.identity)!;
  }

  /// Accepts a pending request and tells them.
  Future<void> accept(String identity) async {
    final f = store.friend(identity);
    if (f == null || f.state != FriendState.pendingIn) return;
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
    );
    if (reply.type != FriendType.ok) {
      throw FriendProtocolError('${reply.body['reason'] ?? 'refused'}');
    }
    var updated = await _takeRoster(f, reply.body['roster'], '') ?? f;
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
  /// Returns how many went.
  Future<int> deliver({String? only}) async {
    var n = 0;
    final waiting =
        store
            .messages(outgoing: true)
            .where((m) => m.waiting && (only == null || m.friend == only))
            .toList()
          ..sort((a, b) => a.at.compareTo(b.at));
    final byFriend = <String, List<FriendMessageRecord>>{};
    for (final m in waiting) {
      (byFriend[m.friend] ??= []).add(m);
    }
    for (final e in byFriend.entries) {
      var f = store.friend(e.key);
      if (f == null) continue;
      final needsFriend = e.value.any((m) => m.type != FriendType.addAccept);
      if (needsFriend && !f.isFriend) continue;
      try {
        // Ask again what they can do when a message needs more than they
        // said (they may have updated).
        final missing = e.value.any((m) {
          final cap = FriendType.capFor(m.type);
          return cap != null && !f!.caps.contains(cap);
        });
        if (needsFriend && (f.caps.isEmpty || missing)) f = await hello(f);
        for (final m in e.value) {
          final cap = FriendType.capFor(m.type);
          if (cap != null && !f.caps.contains(cap)) continue; // they can't
          final reply = await send(
            f,
            FriendMessage(m.type, id: m.id, body: m.body),
          );
          if (reply.type == FriendType.ok) {
            store.markDelivered(m);
            n++;
          } else if (_final.contains(reply.body['reason'])) {
            store.markRefused(m, '${reply.body['reason']}');
            _log('', 'refused: ${reply.body['reason']}', friend: f.identity);
          } else {
            store.markTried(m);
            _log('', 'refused: ${reply.body['reason']}', friend: f.identity);
            if (reply.body['reason'] == 'unknown_peer' ||
                reply.body['reason'] == 'not_friends') {
              break;
            }
          }
        }
      } on FriendUnreachable {
        for (final m in e.value) {
          store.markTried(m);
        }
      }
    }
    return n;
  }

  /// Refusals that won't change on a retry.
  static const _final = {
    'not_allowed',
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
  Future<void> pushRoster(Roster r, {bool acceptedOnly = false}) async {
    for (final f in store.friends) {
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
