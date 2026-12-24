import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

import '../../household_logins.dart' show HouseholdKey;
import '../catalogue.dart';
import '../roles.dart';
import 'cells.dart';
import 'identity.dart';
import 'protocol.dart' show FriendType;
import 'roster.dart';

/// The cells friend data lives in (Friends plan, section 6). All are
/// household-only: synced between the household's devices, never sent over
/// the friend link.
abstract final class FriendEntity {
  /// key `self`: the identity key, sealed under the household key.
  static const identity = 'friend_identity';

  /// key `self`: this household's latest signed roster.
  static const roster = 'friend_roster';

  /// key = device uid: that device's device friend key, role and relay.
  static const device = 'friend_device';

  /// key = friend identity: one friend (or a pending request).
  static const friend = 'friend';

  /// key `out:<id>` or `in:<friend>:<id>`: inbox and outbox.
  static const message = 'friend_message';

  /// key `<playlist uid>|<friend identity>`: a playlist shared with a friend.
  static const share = 'friend_share';

  /// key `<friend identity>|<their playlist uid>`: a playlist a friend
  /// shared with this household (F3), kept as they last sent it.
  static const copy = 'friend_copy';

  /// key = friend identity: what they last said is playing (F4), with the
  /// device to listen along with and when it came (this household's clock).
  static const now = 'friend_now';

  /// key `self`: household-wide friend settings (Relay only).
  static const settings = 'friend_settings';

  /// key = invite id (16 hex, never the token): a household-synced,
  /// revocable friend invitation holding SHA-256(token) and the sealed
  /// token (PLAN_FRIENDS P1).
  static const invite = 'friend_invite';

  /// key `<invite id>|<requester identity>`: grow-only set of households
  /// that used an invite, so concurrent arrivals merge without lost counts.
  static const inviteUse = 'friend_invite_use';

  static const all = [
    identity,
    roster,
    device,
    friend,
    message,
    share,
    copy,
    now,
    settings,
    invite,
    inviteUse,
  ];
}

/// Default persistent invite lifetime: 7 days (with 1 day / 7 days / until
/// turned off options).
const kFriendInviteDefaultTtl = Duration(days: 7);

/// Default per-invite request cap (one person accepted per link, up to 3
/// distinct requesting households before the link stops accepting).
const kFriendInviteCap = 3;

/// Device capability flag recorded in `friend_device` cells indicating this
/// device can verify household-synced `friend_invite` cells (P1).
const kFriendDeviceCapInvites2 = 'invites2';

/// Maximum invite label length.
const kFriendInviteLabelMax = 60;

/// State of a household-synced friend invitation.
enum FriendInviteState {
  active,
  revoked,
  done;

  static FriendInviteState parse(Object? v) => switch (v) {
    'revoked' => revoked,
    'done' => done,
    _ => active,
  };
}

/// One household-synced, revocable invitation (`friend_invite` cell).
class FriendInviteRecord {
  const FriendInviteRecord({
    required this.id,
    required this.tokenHash,
    required this.createdBy,
    required this.createdAt,
    required this.expiresAt,
    this.sealedToken,
    this.keyId,
    this.cap = kFriendInviteCap,
    this.label = '',
    this.state = FriendInviteState.active,
  });

  final String id;

  /// SHA-256(token) as 64-char lowercase hex. Any household device (including
  /// a server without the household key) verifies incoming tokens against this.
  final String tokenHash;

  /// AES-GCM sealed token under the household key (AAD `friend_invite|<id>`),
  /// so phones and Companions can reconstruct the link/QR without storing the
  /// raw secret at rest.
  final String? sealedToken;
  final String? keyId;
  final String createdBy;
  final int createdAt;

  /// Epoch ms when this invite expires, or `0` for "until turned off".
  final int expiresAt;
  final int cap;
  final String label;
  final FriendInviteState state;

  bool get neverExpires => expiresAt <= 0;

  bool isExpired(int nowMs) => expiresAt > 0 && nowMs >= expiresAt;

  bool isActive(int nowMs) =>
      state == FriendInviteState.active && !isExpired(nowMs);

  String effectiveState(int nowMs) {
    if (state == FriendInviteState.revoked) return 'revoked';
    if (state == FriendInviteState.done) return 'done';
    if (isExpired(nowMs)) return 'expired';
    return 'active';
  }

  FriendInviteRecord copyWith({
    String? sealedToken,
    String? keyId,
    FriendInviteState? state,
    String? label,
  }) => FriendInviteRecord(
    id: id,
    tokenHash: tokenHash,
    sealedToken: sealedToken ?? this.sealedToken,
    keyId: keyId ?? this.keyId,
    createdBy: createdBy,
    createdAt: createdAt,
    expiresAt: expiresAt,
    cap: cap,
    label: label ?? this.label,
    state: state ?? this.state,
  );

  Map<String, Object?> toJson() => {
    'h': tokenHash,
    if (sealedToken != null) 'ts': sealedToken,
    if (keyId != null) 'k': keyId,
    'by': createdBy,
    'at': createdAt,
    'exp': expiresAt,
    'cap': cap,
    if (label.isNotEmpty) 'label': label,
    'state': state.name,
  };

  static FriendInviteRecord? fromJson(String id, Map<String, Object?> m) {
    final h = m['h'];
    if (h is! String || !isKeyHex(h)) return null;
    final capRaw = (m['cap'] as num?)?.toInt() ?? kFriendInviteCap;
    return FriendInviteRecord(
      id: id,
      tokenHash: h,
      sealedToken: m['ts'] is String ? m['ts'] as String : null,
      keyId: m['k'] is String ? m['k'] as String : null,
      createdBy: m['by'] is String ? m['by'] as String : '',
      createdAt: (m['at'] as num?)?.toInt() ?? 0,
      expiresAt: (m['exp'] as num?)?.toInt() ?? 0,
      cap: capRaw.clamp(1, 50),
      label: m['label'] is String ? m['label'] as String : '',
      state: FriendInviteState.parse(m['state']),
    );
  }
}

/// One household's use of a [FriendInviteRecord] (`friend_invite_use` cell).
class FriendInviteUse {
  const FriendInviteUse({
    required this.inviteId,
    required this.requester,
    required this.at,
    required this.deviceUid,
    required this.name,
  });

  final String inviteId;
  final String requester;
  final int at;
  final String deviceUid;
  final String name;

  Map<String, Object?> toJson() => {
    'invite': inviteId,
    'requester': requester,
    'at': at,
    'dev': deviceUid,
    'name': name,
  };
}

/// One `friend_device` cell entry with its capabilities and online heartbeat.
class FriendDeviceEntry {
  const FriendDeviceEntry({
    required this.uid,
    required this.device,
    this.caps = const [],
    this.onlineAt,
  });

  final String uid;
  final RosterDevice device;
  final List<String> caps;
  final int? onlineAt;

  bool get supportsInvites2 => caps.contains(kFriendDeviceCapInvites2);
}

/// Held per friend: past these, new messages are refused (section 5).
const kFriendOutboxCap = 500;
const kFriendInboxCap = 5000;

/// The inbox from one friend is full of unread items: nothing can make
/// room, so the sender is told (`too_many`) instead of losing it (C2).
class FriendInboxFull implements Exception {
  const FriendInboxFull();
  @override
  String toString() => 'too_many';
}

enum FriendState {
  /// They asked; we haven't accepted.
  pendingIn,

  /// We asked; they haven't accepted.
  pendingOut,
  friend;

  static FriendState parse(Object? v) => switch (v) {
    'pending_in' => pendingIn,
    'pending_out' => pendingOut,
    _ => friend,
  };

  String get wire => switch (this) {
    pendingIn => 'pending_in',
    pendingOut => 'pending_out',
    friend => 'friend',
  };
}

/// What a friend may see and do (Q1, Q10). Everything off by default but
/// song cards; playlists are granted one by one ([FriendStore.share]).
class FriendGrants {
  const FriendGrants({
    this.cards = true,
    this.library = false,
    this.nowPlaying = false,
    this.listenAlong = false,
    this.taste = false,
  });

  /// They may send song cards.
  final bool cards;

  /// They may see the whole list of songs (opt-in, Q1).
  final bool library;

  /// They see what's playing here.
  final bool nowPlaying;

  /// They may lead a listen-along here (and see the timing).
  final bool listenAlong;

  /// They see your top artists and most played songs, and how your
  /// tastes match (F6). Counts and song names only.
  final bool taste;

  FriendGrants copyWith({
    bool? cards,
    bool? library,
    bool? nowPlaying,
    bool? listenAlong,
    bool? taste,
  }) => FriendGrants(
    cards: cards ?? this.cards,
    library: library ?? this.library,
    nowPlaying: nowPlaying ?? this.nowPlaying,
    listenAlong: listenAlong ?? this.listenAlong,
    taste: taste ?? this.taste,
  );

  Map<String, Object?> toJson() => {
    'cards': cards,
    'library': library,
    'now_playing': nowPlaying,
    'listen_along': listenAlong,
    'taste': taste,
  };

  static FriendGrants fromJson(Object? v) {
    if (v is! Map) return const FriendGrants();
    return FriendGrants(
      cards: v['cards'] != false,
      library: v['library'] == true,
      nowPlaying: v['now_playing'] == true,
      listenAlong: v['listen_along'] == true,
      taste: v['taste'] == true,
    );
  }
}

/// Default expiry for an undelivered or unanswered outgoing add request when
/// the invite's own expiry isn't known (PLAN_FRIENDS P2 §7.1).
const kPendingAddDefaultExpiry = Duration(days: 30);

/// Requester-side delivery and retry metadata for an outgoing friend request
/// (`pending_out`, PLAN_FRIENDS P2 §7.2). Serialized under optional `ask` on
/// [FriendRecord]; older builds ignore it.
class FriendAskState {
  const FriendAskState({
    this.inviteDevice,
    required this.firstAt,
    this.lastAt,
    this.tries = 0,
    this.lastError,
    this.expiresAt,
    this.failed,
    this.delivered = false,
  });

  /// Preferred device key (`d=`) from the invite link.
  final String? inviteDevice;
  final int firstAt;
  final int? lastAt;
  final int tries;

  /// Transient last delivery issue (`offline`, `unknown_token`, `busy`), or null.
  final String? lastError;

  /// Epoch ms when this pending request expires; null defaults to 30 days.
  final int? expiresAt;

  /// Final refusal reason (`expired`, `revoked`, `used`, `not_open`), if any.
  final String? failed;

  /// True once the inviter acknowledged receipt of `add_request`.
  final bool delivered;

  bool isExpired(int nowMs) {
    final limit =
        expiresAt ?? (firstAt + kPendingAddDefaultExpiry.inMilliseconds);
    return limit > 0 && nowMs >= limit;
  }

  FriendAskState copyWith({
    String? inviteDevice,
    int? lastAt,
    int? tries,
    String? lastError,
    bool clearLastError = false,
    int? expiresAt,
    String? failed,
    bool? delivered,
  }) => FriendAskState(
    inviteDevice: inviteDevice ?? this.inviteDevice,
    firstAt: firstAt,
    lastAt: lastAt ?? this.lastAt,
    tries: tries ?? this.tries,
    lastError: clearLastError ? null : (lastError ?? this.lastError),
    expiresAt: expiresAt ?? this.expiresAt,
    failed: failed ?? this.failed,
    delivered: delivered ?? this.delivered,
  );

  Map<String, Object?> toJson() => {
    if (inviteDevice != null && inviteDevice!.isNotEmpty)
      'invite_d': inviteDevice,
    'first': firstAt,
    'last': ?lastAt,
    if (tries > 0) 'tries': tries,
    'last_error': ?lastError,
    'exp': ?expiresAt,
    'failed': ?failed,
    if (delivered) 'delivered': true,
  };

  static FriendAskState? fromJson(Object? v) {
    if (v is! Map) return null;
    final first = (v['first'] as num?)?.toInt();
    if (first == null) return null;
    return FriendAskState(
      inviteDevice: v['invite_d'] is String ? v['invite_d'] as String : null,
      firstAt: first,
      lastAt: (v['last'] as num?)?.toInt(),
      tries: (v['tries'] as num?)?.toInt() ?? 0,
      lastError: v['last_error'] is String ? v['last_error'] as String : null,
      expiresAt: (v['exp'] as num?)?.toInt(),
      failed: v['failed'] is String ? v['failed'] as String : null,
      delivered: v['delivered'] == true,
    );
  }
}

/// One friend household as this household keeps it.
class FriendRecord {
  const FriendRecord({
    required this.identity,
    required this.name,
    required this.roster,
    this.state = FriendState.friend,
    this.grants = const FriendGrants(),
    this.addedAt = 0,
    this.caps = const [],
    this.lastSeen,
    this.via,
    this.ask,
  });

  final String identity;

  /// The name shown here (starts as theirs, may be renamed here).
  final String name;
  final Roster roster;
  final FriendState state;
  final FriendGrants grants;
  final int addedAt;

  /// What their side said it can do in its last hello.
  final List<String> caps;
  final int? lastSeen;

  /// Which household invite id created this incoming request, if any (P1).
  final String? via;

  /// Requester-side delivery/retry metadata for `pendingOut` (P2).
  final FriendAskState? ask;

  bool get isFriend => state == FriendState.friend;

  FriendRecord copyWith({
    String? name,
    Roster? roster,
    FriendState? state,
    FriendGrants? grants,
    List<String>? caps,
    int? lastSeen,
    String? identity,
    String? via,
    FriendAskState? ask,
    bool clearAsk = false,
  }) => FriendRecord(
    identity: identity ?? this.identity,
    name: name ?? this.name,
    roster: roster ?? this.roster,
    state: state ?? this.state,
    grants: grants ?? this.grants,
    addedAt: addedAt,
    caps: caps ?? this.caps,
    lastSeen: lastSeen ?? this.lastSeen,
    via: via ?? this.via,
    ask: clearAsk ? null : (ask ?? this.ask),
  );

  Map<String, Object?> toJson() => {
    'name': name,
    'roster': roster.toJson(),
    'state': state.wire,
    'grants': grants.toJson(),
    'added_at': addedAt,
    if (caps.isNotEmpty) 'caps': caps,
    if (lastSeen != null) 'last_seen': lastSeen,
    if (via != null && via!.isNotEmpty) 'via': via,
    if (ask != null) 'ask': ask!.toJson(),
  };

  static FriendRecord? fromJson(String identity, Map<String, Object?> m) {
    final roster = Roster.fromJson(m['roster']);
    if (roster == null || roster.identity != identity) return null;
    return FriendRecord(
      identity: identity,
      name: m['name'] is String ? m['name'] as String : roster.name,
      roster: roster,
      state: FriendState.parse(m['state']),
      grants: FriendGrants.fromJson(m['grants']),
      addedAt: (m['added_at'] as num?)?.toInt() ?? 0,
      caps: [
        if (m['caps'] case final List l)
          for (final c in l)
            if (c is String) c,
      ],
      lastSeen: (m['last_seen'] as num?)?.toInt(),
      via: m['via'] is String && (m['via'] as String).isNotEmpty
          ? m['via'] as String
          : null,
      ask: FriendAskState.fromJson(m['ask']),
    );
  }
}

/// One message in the inbox or outbox.
class FriendMessageRecord {
  const FriendMessageRecord({
    required this.key,
    required this.friend,
    required this.outgoing,
    required this.type,
    required this.id,
    required this.body,
    required this.at,
    this.deliveredAt,
    this.read = false,
    this.tries = 0,
    this.refused,
  });

  /// Its cell key.
  final String key;
  final String friend;
  final bool outgoing;
  final String type;
  final String id;
  final Map<String, Object?> body;

  /// Created (outgoing) or received (incoming), ms.
  final int at;
  final int? deliveredAt;
  final bool read;
  final int tries;

  /// Why the friend turned it down for good (it is no longer tried).
  final String? refused;

  bool get delivered => deliveredAt != null;

  /// Still to go: not delivered and not turned down.
  bool get waiting => deliveredAt == null && refused == null;

  Map<String, Object?> toJson() => {
    'friend': friend,
    'dir': outgoing ? 'out' : 'in',
    'type': type,
    'id': id,
    'body': body,
    'at': at,
    if (deliveredAt != null) 'delivered_at': deliveredAt,
    if (read) 'read': true,
    if (tries > 0) 'tries': tries,
    'refused': ?refused,
  };

  static FriendMessageRecord? fromJson(String key, Map<String, Object?> m) {
    if (m['friend'] is! String || m['type'] is! String || m['id'] is! String) {
      return null;
    }
    return FriendMessageRecord(
      key: key,
      friend: m['friend'] as String,
      outgoing: m['dir'] == 'out',
      type: m['type'] as String,
      id: m['id'] as String,
      body: m['body'] is Map
          ? (m['body'] as Map).cast<String, Object?>()
          : const {},
      at: (m['at'] as num?)?.toInt() ?? 0,
      deliveredAt: (m['delivered_at'] as num?)?.toInt(),
      read: m['read'] == true,
      tries: (m['tries'] as num?)?.toInt() ?? 0,
      refused: m['refused'] is String ? m['refused'] as String : null,
    );
  }
}

/// A playlist shared with a friend (F3).
class FriendShare {
  const FriendShare({
    required this.playlist,
    required this.friend,
    this.editable = false,
    this.since = 0,
  });
  final String playlist;
  final String friend;
  final bool editable;
  final int since;
}

final _aes = DartAesGcm.with256bits();

/// The household's friend data in [catalogue]'s sync log.
class FriendStore {
  FriendStore(this.catalogue, {DateTime Function()? now, Random? random})
    : cells = FriendCells(catalogue),
      _now = now ?? DateTime.now,
      _random = random ?? Random.secure();

  final Catalogue catalogue;
  final FriendCells cells;
  final DateTime Function() _now;
  final Random _random;

  int get nowMs => _now().millisecondsSinceEpoch;
  DateTime nowAsDate() => _now();
  String get deviceUid => cells.deviceUid;

  String newId() => hex(List<int>.generate(12, (_) => _random.nextInt(256)));

  String newInviteId() =>
      hex(List<int>.generate(8, (_) => _random.nextInt(256)));

  /// 128-bit random token (32 hex) for household-wide persistent invites.
  String newInviteToken() =>
      hex(List<int>.generate(16, (_) => _random.nextInt(256)));

  static String hashInviteToken(String token) =>
      crypto.sha256.convert(utf8.encode(token)).toString();

  // ── Identity ──

  /// The identity sealed in the cell, when [key] opens it. A server (no
  /// household key) always gets null.
  Future<FriendIdentity?> identity(HouseholdKey? key) async {
    final m = cells.read(FriendEntity.identity, 'self');
    if (key == null || m == null || m['k'] != key.id || m['b'] is! String) {
      return null;
    }
    try {
      final box = SecretBox.fromConcatenation(
        base64Url.decode(m['b'] as String),
        nonceLength: _aes.nonceLength,
        macLength: _aes.macAlgorithm.macLength,
      );
      final plain = _aes.decryptSync(
        box,
        secretKeyData: SecretKeyData(key.bytes),
        aad: utf8.encode(FriendEntity.identity),
      );
      return FriendIdentity.decodeSecret(utf8.decode(plain));
    } catch (_) {
      return null;
    }
  }

  /// Whether an identity cell exists, readable here or not.
  bool get hasIdentity => cells.read(FriendEntity.identity, 'self') != null;

  void _writeIdentity(FriendIdentity id, HouseholdKey key) {
    final sealed = _aes
        .encryptSync(
          utf8.encode(id.encodeSecret()),
          secretKeyData: SecretKeyData(key.bytes),
          aad: utf8.encode(FriendEntity.identity),
        )
        .concatenation();
    cells.write(FriendEntity.identity, 'self', {
      'k': key.id,
      'b': base64Url.encode(sealed),
      'pub': id.publicHex,
    });
  }

  /// The identity, made on first use. Null when one exists that [key]
  /// can't open yet (sealed under a key this device hasn't got).
  Future<FriendIdentity?> ensureIdentity(HouseholdKey key) async {
    final held = await identity(key);
    if (held != null) return held;
    if (hasIdentity) return null;
    final id = await FriendIdentity.generate(now: _now(), random: _random);
    _writeIdentity(id, key);
    return id;
  }

  /// Seals the identity again under [to] ([from] is being given up for the
  /// household's older key, like [HouseholdLogins.reseal]).
  Future<bool> reseal(HouseholdKey from, HouseholdKey to) async {
    if (from.id == to.id) return false;
    final id = await identity(from);
    if (id == null) return false;
    _writeIdentity(id, to);
    // Keep active invites' sealed tokens readable under the new household key.
    for (final inv in invites) {
      if (inv.state != FriendInviteState.active) continue;
      final token = unsealInviteToken(inv, from);
      if (token == null) continue;
      final sealed = _sealInviteToken(inv.id, token, to);
      cells.write(
        FriendEntity.invite,
        inv.id,
        inv.copyWith(sealedToken: sealed, keyId: to.id).toJson(),
      );
    }
    return true;
  }

  /// The identity's public key, readable on every device (the server too).
  String? get identityPublic {
    final p = cells.read(FriendEntity.identity, 'self')?['pub'];
    return isKeyHex(p) ? p as String : null;
  }

  // ── Devices and roster ──

  /// Says this household's device [uid] runs a friend endpoint with [key].
  bool registerDevice(
    String uid, {
    required String key,
    required DeviceRole role,
    String? relay,
    List<String> caps = const [kFriendDeviceCapInvites2],
    int? onlineAt,
  }) {
    if (!isKeyHex(key)) throw ArgumentError.value(key, 'key');
    final held = cells.read(FriendEntity.device, uid);
    final prevOnline = (held?['online_at'] as num?)?.toInt();
    // Avoid churning the sync log on every tick: only bump online_at when
    // absent or at least 5 minutes older.
    final nextOnline = onlineAt == null
        ? prevOnline
        : (prevOnline == null || onlineAt - prevOnline >= 300000
              ? onlineAt
              : prevOnline);
    return cells.write(FriendEntity.device, uid, {
      ...RosterDevice(key: key, role: role, relay: relay).toJson(),
      if (caps.isNotEmpty) 'caps': caps,
      'online_at': ?nextOnline,
    });
  }

  /// Takes device [uid] off the roster (unpaired or removed).
  bool removeDevice(String uid) => cells.write(FriendEntity.device, uid, null);

  /// The household device ids with a roster entry.
  List<String> get deviceUids => [
    for (final e in cells.all(FriendEntity.device).entries)
      if (e.value.isNotEmpty) e.key,
  ];

  List<FriendDeviceEntry> get deviceEntries {
    final out = <FriendDeviceEntry>[];
    for (final e in cells.all(FriendEntity.device).entries) {
      final dev = RosterDevice.fromJson(e.value);
      if (dev == null) continue;
      out.add(
        FriendDeviceEntry(
          uid: e.key,
          device: dev,
          caps: [
            if (e.value['caps'] case final List l)
              for (final c in l)
                if (c is String) c,
          ],
          onlineAt: (e.value['online_at'] as num?)?.toInt(),
        ),
      );
    }
    return out;
  }

  List<RosterDevice> get devices => [
    for (final v in cells.all(FriendEntity.device).values)
      ?RosterDevice.fromJson(v),
  ];

  /// This household's own latest roster.
  Roster? get roster =>
      Roster.fromJson(cells.read(FriendEntity.roster, 'self')?['roster']);

  /// Signs a new roster when the devices or [name] changed, or the held one
  /// isn't [id]'s. Returns the new roster (to push to friends) or null.
  Future<Roster?> refreshRoster(FriendIdentity id, String name) async {
    final held = roster;
    final devs = devices;
    if (held != null &&
        held.identity == id.publicHex &&
        held.sameContent(name, devs)) {
      return null;
    }
    final version = max(
      (held?.identity == id.publicHex ? held!.version : 0) + 1,
      nowMs,
    );
    final r = await Roster.sign(
      id,
      name: name,
      version: version,
      devices: devs,
      now: _now(),
    );
    cells.write(FriendEntity.roster, 'self', {'roster': r.toJson()});
    return r;
  }

  /// Rotates the identity key: a new key, a roster signed by it, and a
  /// statement signed by both for friends. Returns the statement to push.
  Future<IdentityRotation?> rotate(HouseholdKey key, String name) async {
    final old = await identity(key);
    if (old == null) return null;
    final fresh = await FriendIdentity.generate(now: _now(), random: _random);
    final r = await Roster.sign(
      fresh,
      name: name,
      version: max((roster?.version ?? 0) + 1, nowMs),
      devices: devices,
      now: _now(),
    );
    final stmt = await IdentityRotation.make(old, fresh, r);
    _writeIdentity(fresh, key);
    cells.write(FriendEntity.roster, 'self', {'roster': r.toJson()});
    return stmt;
  }

  // ── Settings ──

  /// Keep every friend connection on the relay, so friends never learn
  /// this household's addresses (Q10: on by default). iroh can't keep one
  /// friend on the relay and another direct from the same endpoint, so
  /// this is the household's setting, not each friend's.
  bool get relayOnly =>
      cells.read(FriendEntity.settings, 'self')?['relay_only'] != false;

  set relayOnly(bool on) => cells.write(FriendEntity.settings, 'self', {
    ...?cells.read(FriendEntity.settings, 'self'),
    'relay_only': on,
  });

  /// Which friend notices this household gets (Together, T5): kinds
  /// turned off (`message`, `song`, `listen`, `playlist`, `request`) and
  /// friends muted. Shared by the household, so the phone and the
  /// Companion agree.
  ({Set<String> off, Set<String> muted}) get notices {
    final c = cells.read(FriendEntity.settings, 'notify');
    Set<String> set(Object? v) => {
      if (v is List)
        for (final e in v)
          if (e is String) e,
    };
    return (off: set(c?['off']), muted: set(c?['muted']));
  }

  void setNotices({Set<String>? off, Set<String>? muted}) {
    final n = notices;
    cells.write(FriendEntity.settings, 'notify', {
      'off': [...(off ?? n.off)]..sort(),
      'muted': [...(muted ?? n.muted)]..sort(),
    });
  }

  /// What friends see this household called; null until someone names it
  /// (the Friends page asks before the first invite).
  String? get householdName {
    final n = cells.read(FriendEntity.settings, 'name')?['name'];
    return n is String && n.trim().isNotEmpty ? n : null;
  }

  set householdName(String? name) {
    final n = name?.trim() ?? '';
    cells.write(
      FriendEntity.settings,
      'name',
      n.isEmpty ? null : {'name': n.length > 80 ? n.substring(0, 80) : n},
    );
  }

  /// A device left the roster and may still know the identity key: the
  /// Friends page offers rotating it until done or dismissed.
  bool get rotateSuggested =>
      cells.read(FriendEntity.settings, 'rotate')?['suggested'] == true;

  set rotateSuggested(bool on) => cells.write(
    FriendEntity.settings,
    'rotate',
    on ? {'suggested': true} : null,
  );

  // ── Friends ──

  List<FriendRecord> get friends => [
    for (final e in cells.all(FriendEntity.friend).entries)
      ?FriendRecord.fromJson(e.key, e.value),
  ];

  FriendRecord? friend(String identity) {
    final m = cells.read(FriendEntity.friend, identity);
    return m == null ? null : FriendRecord.fromJson(identity, m);
  }

  /// The friend (or pending one) whose roster lists device key [key].
  FriendRecord? friendByDevice(String key) {
    for (final f in friends) {
      if (f.roster.hasDevice(key)) return f;
    }
    return null;
  }

  void putFriend(FriendRecord f) =>
      cells.write(FriendEntity.friend, f.identity, f.toJson());

  /// Removes a friend: their record, every message and share, on every
  /// device of the household (the removal syncs like any delete).
  void removeFriend(String identity) {
    cells.write(FriendEntity.friend, identity, null);
    for (final m in messages(friend: identity)) {
      cells.write(FriendEntity.message, m.key, null);
    }
    for (final s in shares(friend: identity)) {
      cells.write(FriendEntity.share, '${s.playlist}|${s.friend}', null);
    }
    cells.write(FriendEntity.now, identity, null);
    // What they shared stays, No longer shared (Q12).
    for (final e
        in cells.all(FriendEntity.copy, prefix: '$identity|').entries) {
      cells.write(
        FriendEntity.copy,
        e.key,
        e.value['state'] == 'left'
            ? null
            : {...e.value, 'state': 'ended', 'editable': false},
      );
    }
  }

  /// The device keys the friend endpoint lets in: every device of every
  /// friend's (and pending friend's) roster.
  Set<String> get allowedKeys => {
    for (final f in friends)
      for (final d in f.roster.devices) d.key,
  };

  // ── Messages ──

  /// Most items kept from one friend ([kFriendInboxCap]; tests lower it).
  int inboxCap = kFriendInboxCap;

  List<FriendMessageRecord> messages({String? friend, bool? outgoing}) {
    final out = <FriendMessageRecord>[];
    for (final e in cells.all(FriendEntity.message).entries) {
      final m = FriendMessageRecord.fromJson(e.key, e.value);
      if (m == null) continue;
      if (friend != null && m.friend != friend) continue;
      if (outgoing != null && m.outgoing != outgoing) continue;
      out.add(m);
    }
    out.sort((a, b) => b.at.compareTo(a.at));
    return out;
  }

  /// The message in cell [key] as it is now, or null when it was deleted.
  FriendMessageRecord? message(String key) =>
      switch (cells.read(FriendEntity.message, key)) {
        final v? => FriendMessageRecord.fromJson(key, v),
        null => null,
      };

  /// Queues a message for [friend]. Throws [StateError] past the cap. A
  /// page may name it itself with [id] (24 hex digits), so its bubble and
  /// the stored message are one from the start; the same id twice queues
  /// it once.
  FriendMessageRecord queue(
    String friend,
    String type,
    Map<String, Object?> body, {
    String? id,
  }) {
    if (id != null) {
      if (!_messageId.hasMatch(id)) throw ArgumentError.value(id, 'id');
      if (message('out:$id') case final held?) return held;
    }
    final thread = messages(friend: friend);
    final pending = thread.where((m) => m.outgoing && m.waiting).length;
    if (pending >= kFriendOutboxCap) {
      throw StateError('Too many messages waiting for this friend');
    }
    id ??= newId();
    final rec = FriendMessageRecord(
      key: 'out:$id',
      friend: friend,
      outgoing: true,
      type: type,
      id: id,
      body: body,
      at: _after(thread),
    );
    cells.write(FriendEntity.message, rec.key, rec.toJson());
    return rec;
  }

  static final _messageId = RegExp(r'^[0-9a-f]{24}$');

  /// Changes message [m] as it is now, not as it was when a send started:
  /// one deleted meanwhile stays deleted, and one that arrived stays
  /// arrived. Returns whether anything changed.
  bool _mark(FriendMessageRecord m, Map<String, Object?> change) {
    final now = message(m.key);
    if (now == null || !now.waiting) return false;
    return cells.write(FriendEntity.message, m.key, {
      ...now.toJson(),
      ...change,
    });
  }

  bool markDelivered(FriendMessageRecord m) =>
      _mark(m, {'delivered_at': nowMs});

  /// The friend said no for good ([reason]): it stops being tried.
  bool markRefused(FriendMessageRecord m, String reason) =>
      _mark(m, {'refused': reason});

  /// It was tried and nobody took it. Handshakes count their tries (their
  /// backoff goes by it). Anything else is only marked the first time: each
  /// mark syncs to the household, whose devices then try too, so counting
  /// kept them all busy for as long as a friend was away.
  bool markTried(FriendMessageRecord m) {
    final tries = message(m.key)?.tries ?? 0;
    if (tries > 0 && !FriendType.handshake.contains(m.type)) return false;
    return _mark(m, {'tries': tries + 1});
  }

  /// Keeps a message from [friend]. Returns false for a repeat (same id).
  /// At the inbox cap the oldest read items from them make room; throws
  /// [FriendInboxFull] when all of them are unread (C2).
  bool receive(
    String friend,
    String type,
    String id,
    Map<String, Object?> body,
  ) {
    final key = 'in:$friend:$id';
    if (cells.clockOf(FriendEntity.message, key) != null) return false;
    final thread = messages(friend: friend);
    final inbox = [
      for (final m in thread)
        if (!m.outgoing) m,
    ]; // newest first
    if (inbox.length >= inboxCap) {
      var over = inbox.length - inboxCap + 1;
      for (final m in inbox.reversed) {
        if (over == 0) break;
        if (!m.read) continue;
        deleteMessage(m);
        over--;
      }
      if (over > 0) throw const FriendInboxFull();
    }
    cells.write(
      FriendEntity.message,
      key,
      FriendMessageRecord(
        key: key,
        friend: friend,
        outgoing: false,
        type: type,
        id: id,
        body: body,
        at: _after(thread),
      ).toJson(),
    );
    return true;
  }

  /// Now, or a millisecond after the newest item of [thread] (newest
  /// first) when that is not earlier: two items never share a time, so a
  /// thread always reads in the order things happened here.
  int _after(List<FriendMessageRecord> thread) {
    final now = nowMs;
    return thread.isNotEmpty && thread.first.at >= now
        ? thread.first.at + 1
        : now;
  }

  void markRead(FriendMessageRecord m) =>
      cells.write(FriendEntity.message, m.key, {...m.toJson(), 'read': true});

  void deleteMessage(FriendMessageRecord m) =>
      cells.write(FriendEntity.message, m.key, null);

  /// Removes waiting outgoing messages for [friend] (optionally matching [type]).
  void removePendingMessages(String friend, {String? type}) {
    for (final m in messages(friend: friend, outgoing: true)) {
      if (m.waiting && (type == null || m.type == type)) {
        cells.write(FriendEntity.message, m.key, null);
      }
    }
  }

  // ── Shares ──

  List<FriendShare> shares({String? friend, String? playlist}) => [
    for (final e in cells.all(FriendEntity.share).entries)
      if (e.key.split('|') case [final p, final f]
          when (friend == null || f == friend) &&
              (playlist == null || p == playlist))
        FriendShare(
          playlist: p,
          friend: f,
          editable: e.value['editable'] == true,
          since: (e.value['since'] as num?)?.toInt() ?? 0,
        ),
  ];

  void share(String playlist, String friend, {bool editable = false}) {
    final held = cells.read(FriendEntity.share, '$playlist|$friend');
    cells.write(FriendEntity.share, '$playlist|$friend', {
      'editable': editable,
      'since': (held?['since'] as num?)?.toInt() ?? nowMs,
    });
  }

  void unshare(String playlist, String friend) =>
      cells.write(FriendEntity.share, '$playlist|$friend', null);

  // ── Persistent household invites (P1) ──

  String _sealInviteToken(String id, String token, HouseholdKey key) {
    final sealed = _aes
        .encryptSync(
          utf8.encode(token),
          secretKeyData: SecretKeyData(key.bytes),
          aad: utf8.encode('${FriendEntity.invite}|$id'),
        )
        .concatenation();
    return base64Url.encode(sealed);
  }

  /// Creates a household-synced, revocable invite cell. Stores SHA-256(token)
  /// so any household device (including a server) can verify requests, plus
  /// the token sealed under [key] so phones/Companions can re-show the link.
  /// Pass [ttl] = `null` or `Duration.zero` for "until turned off".
  ({FriendInviteRecord record, String token}) createInvite({
    required HouseholdKey key,
    Duration? ttl = kFriendInviteDefaultTtl,
    String? label,
    int cap = kFriendInviteCap,
  }) {
    final id = newInviteId();
    final token = newInviteToken();
    final at = nowMs;
    final exp = (ttl == null || ttl <= Duration.zero)
        ? 0
        : at + ttl.inMilliseconds;
    final trimmed = label?.trim() ?? '';
    final clipped = trimmed.length > kFriendInviteLabelMax
        ? trimmed.substring(0, kFriendInviteLabelMax)
        : trimmed;
    final rec = FriendInviteRecord(
      id: id,
      tokenHash: hashInviteToken(token),
      sealedToken: _sealInviteToken(id, token, key),
      keyId: key.id,
      createdBy: deviceUid,
      createdAt: at,
      expiresAt: exp,
      cap: cap.clamp(1, 50),
      label: clipped,
      state: FriendInviteState.active,
    );
    cells.write(FriendEntity.invite, id, rec.toJson());
    return (record: rec, token: token);
  }

  /// Unseals [inv]'s raw token when [key] matches, verifying its SHA-256 hash.
  String? unsealInviteToken(FriendInviteRecord inv, HouseholdKey? key) {
    final ts = inv.sealedToken;
    if (key == null || ts == null || inv.keyId != key.id) return null;
    try {
      final box = SecretBox.fromConcatenation(
        base64Url.decode(ts),
        nonceLength: _aes.nonceLength,
        macLength: _aes.macAlgorithm.macLength,
      );
      final plain = _aes.decryptSync(
        box,
        secretKeyData: SecretKeyData(key.bytes),
        aad: utf8.encode('${FriendEntity.invite}|${inv.id}'),
      );
      final token = utf8.decode(plain);
      return hashInviteToken(token) == inv.tokenHash ? token : null;
    } catch (_) {
      return null;
    }
  }

  List<FriendInviteRecord> get invites {
    final out = <FriendInviteRecord>[];
    for (final e in cells.all(FriendEntity.invite).entries) {
      final inv = FriendInviteRecord.fromJson(e.key, e.value);
      if (inv != null) out.add(inv);
    }
    out.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return out;
  }

  List<FriendInviteRecord> get activeInvites {
    final t = nowMs;
    return [
      for (final inv in invites)
        if (inv.isActive(t)) inv,
    ];
  }

  FriendInviteRecord? invite(String id) {
    final m = cells.read(FriendEntity.invite, id);
    return m == null ? null : FriendInviteRecord.fromJson(id, m);
  }

  FriendInviteRecord? inviteByToken(String token) {
    final h = hashInviteToken(token);
    for (final inv in invites) {
      if (inv.tokenHash == h) return inv;
    }
    return null;
  }

  /// Revokes invite [id] with a tombstone state so the revocation syncs across
  /// every device in the household.
  bool revokeInvite(String id) {
    final inv = invite(id);
    if (inv == null) return false;
    if (inv.state == FriendInviteState.revoked) return false;
    return cells.write(
      FriendEntity.invite,
      id,
      inv.copyWith(state: FriendInviteState.revoked).toJson(),
    );
  }

  /// Marks invite [id] done once a request through it has been accepted
  /// (one person per link by default).
  bool markInviteDone(String id) {
    final inv = invite(id);
    if (inv == null || inv.state != FriendInviteState.active) return false;
    return cells.write(
      FriendEntity.invite,
      id,
      inv.copyWith(state: FriendInviteState.done).toJson(),
    );
  }

  List<FriendInviteUse> inviteUses(String inviteId) {
    final out = <FriendInviteUse>[];
    for (final e
        in cells.all(FriendEntity.inviteUse, prefix: '$inviteId|').entries) {
      final parts = e.key.split('|');
      if (parts.length != 2) continue;
      out.add(
        FriendInviteUse(
          inviteId: parts[0],
          requester: parts[1],
          at: (e.value['at'] as num?)?.toInt() ?? 0,
          deviceUid: e.value['dev'] is String ? e.value['dev'] as String : '',
          name: e.value['name'] is String ? e.value['name'] as String : '',
        ),
      );
    }
    out.sort((a, b) => a.at.compareTo(b.at));
    return out;
  }

  bool hasInviteUse(String inviteId, String requester) =>
      cells.read(FriendEntity.inviteUse, '$inviteId|$requester') != null;

  /// Records that [requester] used [inviteId]. Grow-only and idempotent:
  /// returns false if [requester] was already recorded for [inviteId].
  bool recordUse(
    String inviteId, {
    required String requester,
    required String name,
  }) {
    final key = '$inviteId|$requester';
    if (cells.read(FriendEntity.inviteUse, key) != null) return false;
    cells.write(FriendEntity.inviteUse, key, {
      'at': nowMs,
      'dev': deviceUid,
      'name': name,
    });
    return true;
  }
}
