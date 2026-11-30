import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// One private message, either way.
class SoulseekMessage {
  const SoulseekMessage({
    required this.username,
    required this.text,
    required this.time,
    required this.incoming,
    this.serverId,
  });

  /// The other user, whichever way it went.
  final String username;
  final String text;
  final DateTime time;
  final bool incoming;

  /// The server's id for an incoming one: a message replayed at the next
  /// login (not acknowledged in time) has the same id and isn't stored
  /// twice.
  final int? serverId;

  Map<String, Object?> toJson() => {
    'u': username,
    't': text,
    'at': time.millisecondsSinceEpoch,
    'in': incoming,
    if (serverId != null) 'id': serverId,
  };

  static SoulseekMessage? fromJson(Object? j) {
    if (j is! Map) return null;
    final u = j['u'], t = j['t'], at = j['at'], inc = j['in'];
    if (u is! String || t is! String || at is! int || inc is! bool) {
      return null;
    }
    return SoulseekMessage(
      username: u,
      text: t,
      time: DateTime.fromMillisecondsSinceEpoch(at),
      incoming: inc,
      serverId: j['id'] as int?,
    );
  }
}

/// One conversation's summary for the Messages list.
class SoulseekConversation {
  const SoulseekConversation(this.username, this.last, this.unread);
  final String username;
  final SoulseekMessage last;
  final int unread;
}

/// Soulseek's own data on the phone (M4, docs/SOULSEEK_M3_M4_PLAN.md):
/// private messages and the wishlist's saved searches. One JSON file in
/// the app's support folder, apart from the library and outside what
/// state export bundles: messages from strangers never leave the phone.
///
/// Every change is written before [addIncoming] returns, because the
/// session acknowledges a message to the server only once it's stored.
class SoulseekStore extends ChangeNotifier {
  SoulseekStore(this.path);

  /// The JSON file. Null keeps everything in memory (tests).
  final String? path;

  static const maxPerConversation = 500;
  static const maxConversations = 200;
  static const maxWishlist = 50;
  static const maxWishlistTermLength = 100;

  final _threads = <String, List<SoulseekMessage>>{};

  /// When each conversation was last opened.
  final _readAt = <String, int>{};
  final _wishlist = <String>[];
  bool _loaded = false;
  Future<void> _writing = Future.value();

  // ── Reading ──────────────────────────────────────────────────────────

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final p = path;
    if (p == null) return;
    try {
      final f = File(p);
      if (!await f.exists()) return;
      final j = jsonDecode(await f.readAsString());
      if (j is! Map) return;
      final threads = j['threads'];
      if (threads is Map) {
        threads.forEach((user, list) {
          if (user is! String || list is! List) return;
          final msgs = [for (final m in list) ?SoulseekMessage.fromJson(m)];
          if (msgs.isNotEmpty) _threads[user] = msgs;
        });
      }
      final read = j['readAt'];
      if (read is Map) {
        read.forEach((u, at) {
          if (u is String && at is int) _readAt[u] = at;
        });
      }
      final wl = j['wishlist'];
      if (wl is List) _wishlist.addAll(wl.whereType<String>());
    } catch (e) {
      // A damaged file starts over rather than blocking Soulseek.
      debugPrint('Soulseek store: $e');
    }
    notifyListeners();
  }

  /// Newest conversation first.
  List<SoulseekConversation> get conversations {
    final list = [
      for (final MapEntry(key: u, value: msgs) in _threads.entries)
        if (msgs.isNotEmpty) SoulseekConversation(u, msgs.last, _unreadIn(u)),
    ];
    list.sort((a, b) => b.last.time.compareTo(a.last.time));
    return list;
  }

  /// Oldest first.
  List<SoulseekMessage> thread(String username) =>
      List.unmodifiable(_threads[username] ?? const []);

  int _unreadIn(String username) {
    final since = _readAt[username] ?? 0;
    return (_threads[username] ?? const [])
        .where((m) => m.incoming && m.time.millisecondsSinceEpoch > since)
        .length;
  }

  int get unreadCount => _threads.keys.fold(0, (n, u) => n + _unreadIn(u));

  List<String> get wishlist => List.unmodifiable(_wishlist);

  // ── Writing ──────────────────────────────────────────────────────────

  /// Stores a message from another user. False when it's one already
  /// stored (replayed by the server); it should still be acknowledged.
  Future<bool> addIncoming(SoulseekMessage m) async {
    await load();
    final list = _threads.putIfAbsent(m.username, () => []);
    if (m.serverId != null &&
        list.any((x) => x.incoming && x.serverId == m.serverId)) {
      return false;
    }
    _add(list, m);
    await _save();
    return true;
  }

  Future<void> addOutgoing(String username, String text, DateTime at) async {
    await load();
    _add(
      _threads.putIfAbsent(username, () => []),
      SoulseekMessage(
        username: username,
        text: text,
        time: at,
        incoming: false,
      ),
    );
    await _save();
  }

  void _add(List<SoulseekMessage> list, SoulseekMessage m) {
    // Kept in time order; a replayed message may be older than the last.
    var i = list.length;
    while (i > 0 && list[i - 1].time.isAfter(m.time)) {
      i--;
    }
    list.insert(i, m);
    if (list.length > maxPerConversation) {
      list.removeRange(0, list.length - maxPerConversation);
    }
    _trimConversations();
  }

  void _trimConversations() {
    if (_threads.length <= maxConversations) return;
    final oldest = conversations.reversed
        .take(_threads.length - maxConversations)
        .map((c) => c.username)
        .toList();
    for (final u in oldest) {
      _threads.remove(u);
      _readAt.remove(u);
    }
  }

  Future<void> markRead(String username, DateTime now) async {
    if (_unreadIn(username) == 0) return;
    _readAt[username] = now.millisecondsSinceEpoch;
    await _save();
  }

  Future<void> deleteConversation(String username) async {
    if (_threads.remove(username) == null) return;
    _readAt.remove(username);
    await _save();
  }

  /// Adds a saved search. Returns why not, or null.
  Future<String?> addWishlist(String term) async {
    await load();
    final t = term.trim();
    if (t.isEmpty) return 'Type something to look for.';
    if (t.length > maxWishlistTermLength) return 'That search is too long.';
    if (_wishlist.any((w) => w.toLowerCase() == t.toLowerCase())) {
      return 'Already on your wishlist.';
    }
    if (_wishlist.length >= maxWishlist) {
      return 'The wishlist holds $maxWishlist searches. Remove one first.';
    }
    _wishlist.add(t);
    await _save();
    return null;
  }

  Future<void> removeWishlist(String term) async {
    if (!_wishlist.remove(term)) return;
    await _save();
  }

  /// Written in turn (never two writes at once), through a temporary
  /// file and a rename, so a crash leaves the old file or the new one.
  Future<void> _save() {
    notifyListeners();
    final p = path;
    if (p == null) return Future.value();
    final json = jsonEncode({
      'threads': {
        for (final MapEntry(key: u, value: msgs) in _threads.entries)
          u: [for (final m in msgs) m.toJson()],
      },
      'readAt': _readAt,
      'wishlist': _wishlist,
    });
    final done = _writing.then((_) async {
      try {
        final tmp = File('$p.tmp');
        await tmp.parent.create(recursive: true);
        await tmp.writeAsString(json, flush: true);
        await tmp.rename(p);
      } catch (e) {
        debugPrint('Soulseek store save: $e');
        rethrow;
      }
    });
    // A failed write fails its caller (no acknowledgement), not the next.
    _writing = done.catchError((Object _) {});
    return done;
  }
}
