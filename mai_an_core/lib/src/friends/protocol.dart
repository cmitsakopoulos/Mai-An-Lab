import 'dart:convert';

/// The friend protocol (Friends plan, section 5: "A separate protocol").
/// Versioned on its own, not with the household link.
const kFriendProtocolVersion = 1;

/// The ALPN the friend endpoint advertises, and the only one.
const kFriendAlpn = 'maian/friends/1';

/// No message, either way, is larger than this.
const kFriendMaxMessage = 256 * 1024;

/// What a side can do, sent in `hello`. A side only sends what the other
/// listed.
abstract final class FriendCap {
  static const songCard = 'song_card';
  static const sharedPlaylist = 'shared_playlist';
  static const nowPlaying = 'now_playing';
  static const listenAlong = 'listen_along';
  static const presets = 'presets';
  static const taste = 'taste';
  static const message = 'message';

  static const all = [
    songCard,
    sharedPlaylist,
    nowPlaying,
    listenAlong,
    presets,
    taste,
    message,
  ];
}

/// Every message type the friend protocol has: the allowlist. Anything else
/// is ignored and logged, never acted on. Nothing here names a file, a
/// path, a stream, a login or a download, and nothing ever will: that is
/// the line between households (section 2).
abstract final class FriendType {
  // Session and identity.
  static const hello = 'hello';
  static const roster = 'roster';
  static const rotate = 'rotate';
  static const addRequest = 'add_request';
  static const addAccept = 'add_accept';
  static const addCancel = 'add_cancel';
  static const ping = 'ping';

  // Features (each behind a capability).
  static const songCard = 'song_card';
  static const shareOffer = 'share_offer';
  static const shareRows = 'share_rows';
  static const shareRevoke = 'share_revoke';
  static const nowPlaying = 'now_playing';
  static const listen = 'listen';
  static const preset = 'preset';
  static const taste = 'taste';
  static const message = 'message';

  // Replies.
  static const ok = 'ok';
  static const error = 'error';

  /// Handshake message types that may be delivered for non-friends and by
  /// invitation-only devices (PLAN_FRIENDS P2 §7.4).
  static const handshake = {addRequest, addAccept, addCancel};

  static const requests = {
    hello,
    roster,
    rotate,
    addRequest,
    addAccept,
    addCancel,
    ping,
    songCard,
    shareOffer,
    shareRows,
    shareRevoke,
    nowPlaying,
    listen,
    preset,
    taste,
    message,
  };

  static const replies = {ok, error};

  /// The capability a request needs the receiver to have listed, if any.
  static String? capFor(String type) => switch (type) {
    songCard => FriendCap.songCard,
    shareOffer || shareRows || shareRevoke => FriendCap.sharedPlaylist,
    nowPlaying => FriendCap.nowPlaying,
    listen => FriendCap.listenAlong,
    preset => FriendCap.presets,
    taste => FriendCap.taste,
    message => FriendCap.message,
    _ => null,
  };
}

class FriendProtocolError implements Exception {
  const FriendProtocolError(this.reason);
  final String reason;
  @override
  String toString() => 'FriendProtocolError($reason)';
}

final _idRe = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

/// One message on the friend link: `{v, type, id, body}`.
class FriendMessage {
  FriendMessage(this.type, {String? id, Map<String, Object?>? body, int? v})
    : id = id ?? '',
      body = body ?? const {},
      v = v ?? kFriendProtocolVersion;

  final int v;
  final String type;

  /// The sender's id for it, so a retry is recognised; '' when none.
  final String id;
  final Map<String, Object?> body;

  bool get known =>
      FriendType.requests.contains(type) || FriendType.replies.contains(type);

  static FriendMessage ok([Map<String, Object?>? body]) =>
      FriendMessage(FriendType.ok, body: body);

  static FriendMessage error(String reason) =>
      FriendMessage(FriendType.error, body: {'reason': reason});

  List<int> encode() {
    final b = utf8.encode(
      jsonEncode({
        'v': v,
        'type': type,
        if (id.isNotEmpty) 'id': id,
        'body': body,
      }),
    );
    if (b.length > kFriendMaxMessage) {
      throw const FriendProtocolError('too_large');
    }
    return b;
  }

  /// Parses [bytes]. Throws [FriendProtocolError] for anything malformed;
  /// an unknown type parses (with [known] false) so it can be logged and
  /// ignored.
  static FriendMessage decode(List<int> bytes) {
    if (bytes.length > kFriendMaxMessage) {
      throw const FriendProtocolError('too_large');
    }
    Object? j;
    try {
      j = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw const FriendProtocolError('malformed');
    }
    if (j is! Map) throw const FriendProtocolError('malformed');
    final v = j['v'], type = j['type'], id = j['id'] ?? '', body = j['body'];
    if (v is! int || v < 1) throw const FriendProtocolError('malformed');
    if (type is! String || type.isEmpty || type.length > 40) {
      throw const FriendProtocolError('malformed');
    }
    if (id is! String || (id.isNotEmpty && !_idRe.hasMatch(id))) {
      throw const FriendProtocolError('malformed');
    }
    if (body != null && body is! Map) {
      throw const FriendProtocolError('malformed');
    }
    return FriendMessage(
      type,
      id: id,
      body: body == null ? const {} : (body as Map).cast<String, Object?>(),
      v: v,
    );
  }
}

/// Per-friend limits (section 5): a token bucket for incoming messages.
class FriendRateLimit {
  FriendRateLimit({
    this.perMinute = 60,
    this.burst = 120,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final int perMinute;
  final int burst;
  final DateTime Function() _now;
  final _buckets = <String, (double, int)>{};

  /// Whether one more message from [who] is allowed now.
  bool take(String who) {
    final t = _now().millisecondsSinceEpoch;
    final (tokens, at) = _buckets[who] ?? (burst.toDouble(), t);
    final refill = (t - at) / 60000 * perMinute;
    final have = (tokens + refill).clamp(0, burst.toDouble()).toDouble();
    if (have < 1) {
      _buckets[who] = (have, t);
      return false;
    }
    _buckets[who] = (have - 1, t);
    return true;
  }
}
