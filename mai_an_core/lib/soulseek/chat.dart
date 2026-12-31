import 'dart:async';

import 'notifier.dart';

import 'engine.dart';
import 'models.dart';
import 'store.dart';

/// A room in the server's list.
class SoulseekRoomInfo {
  const SoulseekRoomInfo(this.name, this.users);
  final String name;
  final int users;
}

/// One line in the joined room: a message, or someone joining or leaving.
class SoulseekRoomLine {
  const SoulseekRoomLine({
    required this.username,
    required this.time,
    this.text,
    this.joined,
  });
  final String username;
  final DateTime time;

  /// The message; null for a join or leave line.
  final String? text;

  /// True joined, false left; null for a message.
  final bool? joined;
}

/// What `userInfo` says about another user.
class SoulseekUserInfo {
  const SoulseekUserInfo({
    required this.username,
    required this.presence,
    required this.privileged,
    this.files,
    this.folders,
    this.averageSpeed,
    this.description,
    this.uploadSlots,
    this.queueLength,
    this.hasFreeUploadSlot,
    this.infoError,
  });

  final String username;

  /// `online`, `away` or `offline`.
  final String presence;
  final bool privileged;

  /// The share size and upload speed the server knows for them.
  final int? files;
  final int? folders;

  /// Bytes per second.
  final int? averageSpeed;
  final String? description;
  final int? uploadSlots;
  final int? queueLength;
  final bool? hasFreeUploadSlot;

  /// Why only the status is known (the user didn't answer).
  final String? infoError;

  static SoulseekUserInfo fromJson(String username, Map<String, Object?> m) =>
      SoulseekUserInfo(
        username: username,
        presence: switch (m['presence']) {
          'online' => 'online',
          'away' => 'away',
          _ => 'offline',
        },
        privileged: m['privileged'] == true,
        files: (m['files'] as num?)?.toInt(),
        folders: (m['folders'] as num?)?.toInt(),
        averageSpeed: (m['averageSpeed'] as num?)?.toInt(),
        description: m['description'] as String?,
        uploadSlots: (m['uploadSlots'] as num?)?.toInt(),
        queueLength: (m['queueLength'] as num?)?.toInt(),
        hasFreeUploadSlot: m['hasFreeUploadSlot'] as bool?,
        infoError: m['infoError'] as String?,
      );
}

/// M4 in Mai-An (docs/SOULSEEK_M3_M4_PLAN.md): private messages, one chat
/// room, the wishlist, privileges, other users' info and shares. Built
/// discreetly (Q3): it lives inside the Soulseek sheet, never interrupts,
/// and shows new things only as unread counts.
///
/// [SoulseekSession] owns the session and hands this its engine's events;
/// everything here needs a session the user started, except reading the
/// stored messages and editing the wishlist.
class SoulseekChat extends Notifier {
  SoulseekChat({
    required this.store,
    required SoulseekEngine? Function() engine,
    required bool Function() online,
    DateTime Function()? now,
  }) : _engine = engine,
       _online = online,
       _now = now ?? DateTime.now {
    store.addListener(notifyListeners);
  }

  final SoulseekStore store;
  final SoulseekEngine? Function() _engine;
  final bool Function() _online;
  final DateTime Function() _now;

  static const maxRoomLines = 500;
  static const maxHitsPerTerm = 250;

  // ── Privileges ───────────────────────────────────────────────────────

  /// Days of privileges left, as the server said this session; null when
  /// unknown.
  int? get privilegeDays => _privilegeDays;
  int? _privilegeDays;

  // ── Rooms ────────────────────────────────────────────────────────────

  List<SoulseekRoomInfo> get rooms => List.unmodifiable(_rooms);
  var _rooms = <SoulseekRoomInfo>[];

  String? get joinedRoom => _joinedRoom;
  String? _joinedRoom;
  int get roomUserCount => _roomUsers.length;
  List<SoulseekRoomLine> get roomLines => List.unmodifiable(_roomLines);
  final _roomUsers = <String>{};
  final _roomLines = <SoulseekRoomLine>[];

  /// Room messages since the room page was last open.
  int get roomUnread => _roomUnread;
  int _roomUnread = 0;
  bool _roomOpen = false;

  // ── Wishlist ─────────────────────────────────────────────────────────

  final _hits = <String, List<SoulseekResponse>>{};
  final _hitKeys = <String, Set<String>>{};
  final _newHits = <String, int>{};

  /// What the wishlist found for [term] this app run.
  List<SoulseekResponse> hitsFor(String term) =>
      List.unmodifiable(_hits[term] ?? const []);

  /// Files found for [term] since the user last looked.
  int newHitsFor(String term) => _newHits[term] ?? 0;
  int get newHitCount => _newHits.values.fold(0, (a, b) => a + b);

  // ── Browsing ─────────────────────────────────────────────────────────

  final _browses = <int, StreamController<SoulseekResponse>>{};
  int _nextBrowse = 0;

  /// Everything new the sheet's badge counts.
  int get badgeCount => store.unreadCount + _roomUnread + newHitCount;

  // ── Calls ────────────────────────────────────────────────────────────

  Future<Map<String, Object?>> _call(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    final engine = _engine();
    if (engine == null || !_online()) {
      throw SoulseekEngineException('Go online in Soulseek first.');
    }
    final reply = await engine.call(method, args);
    if (_engine() != engine) {
      throw SoulseekEngineException('The Soulseek session changed.');
    }
    return reply;
  }

  /// Soulseek messages are one line: line breaks become spaces (servers
  /// drop a message with one, silently).
  static String oneLine(String text) =>
      text.replaceAll(RegExp(r'\s*[\r\n]+\s*'), ' ').trim();

  Future<void> sendMessage(String username, String text) async {
    final t = oneLine(text);
    if (t.isEmpty) return;
    await _call('sendMessage', {'username': username, 'message': t});
    await store.addOutgoing(username, t, _now());
  }

  Future<List<SoulseekRoomInfo>> refreshRooms({bool force = false}) async {
    final r = await _call('roomList', {'refresh': force});
    _rooms = [
      for (final x in (r['rooms'] as List?) ?? const [])
        if (x is Map && x['name'] is String)
          SoulseekRoomInfo(
            x['name'] as String,
            (x['users'] as num?)?.toInt() ?? 0,
          ),
    ];
    notifyListeners();
    return rooms;
  }

  /// Joins [room], leaving the one joined before (one at a time).
  Future<void> joinRoom(String room) async {
    final r = await _call('joinRoom', {'room': room});
    _joinedRoom = room;
    _roomUsers
      ..clear()
      ..addAll(((r['users'] as List?) ?? const []).whereType<String>());
    _roomLines.clear();
    _roomUnread = 0;
    notifyListeners();
  }

  Future<void> leaveRoom() async {
    final room = _joinedRoom;
    if (room == null) return;
    _clearRoom();
    notifyListeners();
    try {
      await _call('leaveRoom', {'room': room});
    } on SoulseekEngineException catch (e) {
      soulseekLog('Soulseek leaveRoom: $e');
    }
  }

  Future<void> sayInRoom(String text) async {
    final room = _joinedRoom;
    final t = oneLine(text);
    if (room == null || t.isEmpty) return;
    // The server echoes it to the whole room, us included: it shows up
    // from the roomMessage event.
    await _call('sayInRoom', {'room': room, 'message': t});
  }

  /// The room page is open: its messages aren't news.
  void roomPageOpen(bool open) {
    _roomOpen = open;
    if (open && _roomUnread > 0) {
      _roomUnread = 0;
      notifyListeners();
    }
  }

  Future<SoulseekUserInfo> userInfo(String username) async =>
      SoulseekUserInfo.fromJson(
        username,
        await _call('userInfo', {'username': username}),
      );

  Future<void> refreshPrivileges() async {
    final r = await _call('privileges');
    _privilegeDays = (r['days'] as num?)?.toInt();
    notifyListeners();
  }

  /// [username]'s shared files, as search answers; the stream ends when
  /// the browse does. Cancel the subscription to stop it.
  Stream<SoulseekResponse> browse(String username) =>
      _files('browse', {'username': username});

  /// One [folder] of [username]'s share, whole: a search only answers with
  /// the files that matched its words. Fails on an engine without it.
  Stream<SoulseekResponse> folder(String username, String folder) =>
      _files('folder', {'username': username, 'folder': folder});

  Stream<SoulseekResponse> _files(String method, Map<String, Object?> args) {
    final id = ++_nextBrowse;
    late final StreamController<SoulseekResponse> out;
    out = StreamController<SoulseekResponse>(
      onListen: () async {
        try {
          await _call(method, {'id': id, ...args});
        } catch (e) {
          _browses.remove(id);
          if (!out.isClosed) {
            out.addError(e);
            unawaited(out.close());
          }
        }
      },
      onCancel: () {
        if (_browses.remove(id) != null) {
          unawaited(
            _engine()
                ?.call('cancelBrowse', {'id': id})
                .then<void>((_) {}, onError: (Object _) {}),
          );
        }
      },
    );
    _browses[id] = out;
    return out.stream;
  }

  /// Adds a saved search and tells the engine. Returns why not, or null.
  Future<String?> addWishlist(String term) async {
    final why = await store.addWishlist(term);
    if (why == null) await _pushWishlist();
    return why;
  }

  Future<void> removeWishlist(String term) async {
    await store.removeWishlist(term);
    _hits.remove(term);
    _hitKeys.remove(term);
    _newHits.remove(term);
    notifyListeners();
    await _pushWishlist();
  }

  /// The user looked at [term]'s hits.
  void sawHits(String term) {
    if (_newHits.remove(term) != null) notifyListeners();
  }

  Future<void> _pushWishlist() async {
    if (!_online()) return; // sent with the next login
    try {
      await _call('setWishlist', {'terms': store.wishlist});
    } on SoulseekEngineException catch (e) {
      soulseekLog('Soulseek setWishlist: $e');
    }
  }

  // ── The engine's events ──────────────────────────────────────────────

  /// One M4 event. True when it was one of ours.
  bool onEvent(EngineEvent e) {
    final d = e.data;
    switch (e.type) {
      case 'message':
        unawaited(_onMessage(d));
      case 'roomMessage':
        final user = d['username'];
        if (d['room'] != _joinedRoom || user is! String) return true;
        _roomLine(
          SoulseekRoomLine(
            username: user,
            time: _time(d['timestamp']),
            text: '${d['message'] ?? ''}',
          ),
        );
        if (!_roomOpen) _roomUnread++;
        notifyListeners();
      case 'roomUser':
        final user = d['username'];
        if (d['room'] != _joinedRoom || user is! String) return true;
        final joined = d['joined'] == true;
        if (joined) {
          _roomUsers.add(user);
        } else {
          _roomUsers.remove(user);
        }
        _roomLine(
          SoulseekRoomLine(username: user, time: _now(), joined: joined),
        );
        notifyListeners();
      case 'privileges':
        _privilegeDays = (d['days'] as num?)?.toInt();
        notifyListeners();
      case 'wishlistResult':
        _onWishlistHit(d);
      case 'browse':
        final c = _browses[(d['id'] as num?)?.toInt()];
        final r = c == null ? null : parseSoulseekResponse(d);
        if (r != null && !c!.isClosed) c.add(r);
      case 'browseDone':
        final c = _browses.remove((d['id'] as num?)?.toInt());
        if (c == null || c.isClosed) return true;
        if (d['error'] case final String why when why.isNotEmpty) {
          c.addError(SoulseekEngineException(why));
        }
        unawaited(c.close());
      default:
        return false;
    }
    return true;
  }

  /// Stored first, then acknowledged: if Mai-An dies in between, the
  /// server sends it again at the next login and the id keeps it single.
  Future<void> _onMessage(Map<String, Object?> d) async {
    final id = (d['id'] as num?)?.toInt();
    final user = d['username'];
    final text = d['message'];
    if (id == null || user is! String || user.isEmpty || text is! String) {
      return;
    }
    try {
      await store.addIncoming(
        SoulseekMessage(
          username: user,
          text: text,
          time: _time(d['timestamp']),
          incoming: true,
          serverId: id,
        ),
      );
    } catch (e) {
      // Not stored: not acknowledged either, so it comes again.
      soulseekLog('Soulseek message not stored: $e');
      return;
    }
    if (_online()) {
      await _ack(id);
    } else {
      // Replayed messages arrive while the login finishes.
      _pendingAcks.add(id);
    }
  }

  final _pendingAcks = <int>[];

  Future<void> _ack(int id) async {
    try {
      await _call('ackMessage', {'id': id});
    } catch (e) {
      // Unacknowledged: the server sends it again next login.
      soulseekLog('Soulseek ackMessage: $e');
    }
  }

  /// The session is online: acknowledge what arrived during the login, and
  /// make sure the engine has the current wishlist.
  void sessionOnline() {
    final acks = [..._pendingAcks];
    _pendingAcks.clear();
    for (final id in acks) {
      unawaited(_ack(id));
    }
  }

  void _onWishlistHit(Map<String, Object?> d) {
    final term = d['term'];
    final r = parseSoulseekResponse(d);
    if (term is! String || r == null || !store.wishlist.contains(term)) return;
    final list = _hits.putIfAbsent(term, () => []);
    if (list.length >= maxHitsPerTerm) return;
    final keys = _hitKeys.putIfAbsent(term, () => {});
    final fresh = [
      for (final f in r.files)
        if (keys.add('${r.username}|${f.filename}')) f,
    ];
    if (fresh.isEmpty) return;
    list.add(
      SoulseekResponse(
        username: r.username,
        files: fresh,
        hasFreeUploadSlot: r.hasFreeUploadSlot,
        uploadSpeed: r.uploadSpeed,
        queueLength: r.queueLength,
      ),
    );
    _newHits[term] = (_newHits[term] ?? 0) + fresh.length;
    notifyListeners();
  }

  void _roomLine(SoulseekRoomLine line) {
    _roomLines.add(line);
    if (_roomLines.length > maxRoomLines) {
      _roomLines.removeRange(0, _roomLines.length - maxRoomLines);
    }
  }

  DateTime _time(Object? ms) =>
      ms is num ? DateTime.fromMillisecondsSinceEpoch(ms.toInt()) : _now();

  void _clearRoom() {
    _joinedRoom = null;
    _roomUsers.clear();
    _roomLines.clear();
    _roomUnread = 0;
  }

  /// The session ended: the room and browses end with it. Wishlist hits
  /// and messages stay.
  void sessionEnded() {
    _clearRoom();
    _rooms = [];
    _pendingAcks.clear();
    for (final c in _browses.values) {
      if (!c.isClosed) {
        c.addError(SoulseekEngineException('Soulseek went offline.'));
        unawaited(c.close());
      }
    }
    _browses.clear();
    notifyListeners();
  }

  bool _disposed = false;
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    store.removeListener(notifyListeners);
    super.dispose();
  }
}
