import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;

import '../catalogue.dart';
import 'cells.dart';
import 'match.dart';
import 'protocol.dart';
import 'store.dart';

/// Most rows a shared playlist sends; past this the friend sees the first
/// ones and a note that the list was cut.
const kSharedRowsMax = 800;

/// Bytes the rows of one `share_rows` may take (the message cap is 256 KiB).
const kSharedRowsBytes = 220 * 1024;

/// Most edits in one `share_offer`.
const kShareOpsMax = 200;

/// Playlists one friend may have shared with this household.
const kSharedCopiesMax = 200;

/// A friend's clock this far ahead of ours is taken as now (plan §8).
const kShareClockSkew = Duration(minutes: 5);

/// Live smart rules a friend may evaluate on their own library. A seed walk
/// is a snapshot of songs (and its seed is a path here): it goes as rows.
const _liveKinds = {
  'mostPlayed',
  'recentlyAdded',
  'recentlyPlayed',
  'neverPlayed',
  'genre',
};

/// The parts of a smart rule another household may see: never a path.
Map<String, Object?>? shareableRule(Object? raw) {
  Object? m = raw;
  if (m is String) {
    try {
      m = jsonDecode(m);
    } catch (_) {
      return null;
    }
  }
  if (m is! Map || !_liveKinds.contains(m['kind'])) return null;
  final size = m['size'];
  final genre = m['genre'];
  return {
    'kind': m['kind'],
    'size': size is num ? size.toInt().clamp(1, 500) : 25,
    if (genre is String && genre.trim().isNotEmpty)
      'genre': genre.trim().length > 100
          ? genre.trim().substring(0, 100)
          : genre.trim(),
  };
}

/// One line for a shared rule ("Most played · 25 songs").
String describeRule(Map<String, Object?> r) {
  final size = r['size'];
  return switch (r['kind']) {
    'genre' => '${r['genre'] ?? 'Genre'} · newest $size',
    'mostPlayed' => 'Most played · $size songs',
    'recentlyAdded' => 'Recently added · $size songs',
    'recentlyPlayed' => 'Recently played · $size songs',
    'neverPlayed' => 'Never played · $size songs',
    _ => 'Smart playlist',
  };
}

final _uidRe = RegExp(r'^[0-9a-f]{32}$');
final _colorRe = RegExp(r'^#[0-9A-Fa-f]{6}$');

String? _title(Object? v) {
  if (v is! String) return null;
  final t = v.trim();
  if (t.isEmpty) return null;
  return t.length > 120 ? t.substring(0, 120) : t;
}

/// One entry of a shared playlist as it goes between households.
class SharedRow {
  const SharedRow(this.id, this.song, this.pos);
  final String id;
  final ForeignSong song;
  final double pos;

  Map<String, Object?> toJson() => {
    'id': id,
    'song': song.toJson(),
    'pos': pos,
  };

  static SharedRow? fromJson(Object? v) {
    if (v is! Map) return null;
    final id = v['id'], pos = v['pos'];
    final song = ForeignSong.fromJson(v['song']);
    if (id is! String || !_uidRe.hasMatch(id) || song == null) return null;
    if (pos is! num || !pos.isFinite) return null;
    return SharedRow(id, song, pos.toDouble());
  }
}

/// A shared playlist as the owner sends it (`share_rows`): identities only.
class SharedPlaylist {
  const SharedPlaylist({
    required this.playlist,
    required this.title,
    required this.rows,
    this.color,
    this.rule,
    this.editable = false,
    this.cut = false,
    this.at = 0,
  });

  /// The owner's playlist uid.
  final String playlist;
  final String title;
  final String? color;

  /// A live smart rule ([shareableRule]); such a playlist is never editable.
  final Map<String, Object?>? rule;
  final bool editable;
  final List<SharedRow> rows;

  /// More rows than were sent.
  final bool cut;

  /// The owner's last change, ms (a stale device's older copy loses).
  final int at;

  Map<String, Object?> toJson() => {
    'playlist': playlist,
    'title': title,
    'color': ?color,
    'rule': ?rule,
    'editable': editable,
    'rows': [for (final r in rows) r.toJson()],
    if (cut) 'cut': true,
    'at': at,
  };

  /// Strict: anything malformed is dropped, sizes capped.
  static SharedPlaylist? fromJson(Object? v) {
    if (v is! Map) return null;
    final uid = v['playlist'];
    final title = _title(v['title']);
    if (uid is! String || !_uidRe.hasMatch(uid) || title == null) return null;
    final rows = v['rows'];
    if (rows is! List) return null;
    final rule = shareableRule(v['rule']);
    final color = v['color'];
    final at = v['at'];
    return SharedPlaylist(
      playlist: uid,
      title: title,
      color: color is String && _colorRe.hasMatch(color) ? color : null,
      rule: rule,
      editable: rule == null && v['editable'] == true,
      rows: [for (final r in rows.take(kSharedRowsMax)) ?SharedRow.fromJson(r)],
      cut: v['cut'] == true || rows.length > kSharedRowsMax,
      at: at is int && at > 0 ? at : 0,
    );
  }
}

/// One change a friend asks for on an editable playlist (`share_offer`).
/// Only entries, order and title: never the owner or who it's shared with.
sealed class ShareOp {
  const ShareOp();

  Map<String, Object?> toJson();

  static ShareOp? fromJson(Object? v) {
    if (v is! Map) return null;
    final id = v['id'], pos = v['pos'];
    final idOk = id is String && _uidRe.hasMatch(id);
    final posOk = pos is num && pos.isFinite;
    switch (v['op']) {
      case 'title':
        final t = _title(v['title']);
        return t == null ? null : ShareTitle(t);
      case 'add':
        final song = ForeignSong.fromJson(v['song']);
        if (song == null || !posOk) return null;
        return ShareAdd(song, pos.toDouble());
      case 'remove':
        return idOk ? ShareRemove(id) : null;
      case 'move':
        return idOk && posOk ? ShareMove(id, pos.toDouble()) : null;
    }
    return null;
  }
}

class ShareTitle extends ShareOp {
  const ShareTitle(this.title);
  final String title;
  @override
  Map<String, Object?> toJson() => {'op': 'title', 'title': title};
}

class ShareAdd extends ShareOp {
  const ShareAdd(this.song, this.pos);
  final ForeignSong song;
  final double pos;
  @override
  Map<String, Object?> toJson() => {
    'op': 'add',
    'song': song.toJson(),
    'pos': pos,
  };
}

class ShareRemove extends ShareOp {
  const ShareRemove(this.id);
  final String id;
  @override
  Map<String, Object?> toJson() => {'op': 'remove', 'id': id};
}

class ShareMove extends ShareOp {
  const ShareMove(this.id, this.pos);
  final String id;
  final double pos;
  @override
  Map<String, Object?> toJson() => {'op': 'move', 'id': id, 'pos': pos};
}

/// What a friend's offer did: how many changes were made and dropped.
typedef ShareOutcome = ({int applied, int dropped});

/// Shared playlists (Friends plan, F3), both sides:
/// - as owner, this household's playlists shared with friends: the
///   snapshot each friend gets ([snapshot], [due], [markSent]) and the
///   edits an editable share takes from them ([applyOffer]);
/// - as receiver, the copies friends shared here
///   ([FriendEntity.copy]), matched against this library, editable when
///   the owner allows, kept as **No longer shared** when they stop (Q12).
class FriendShares {
  FriendShares(this.store);
  final FriendStore store;

  FriendCells get _cells => store.cells;
  Catalogue get _cat => store.catalogue;

  // ── Owner side ──

  /// The playlist's uid from a uid or a catalogue id.
  String? playlistUid(Object? ref) {
    if (ref is String && _uidRe.hasMatch(ref)) {
      return _cat.db.select('SELECT uid FROM playlists WHERE uid = ?', [
            ref,
          ]).firstOrNull?['uid']
          as String?;
    }
    final id = ref is num ? ref.toInt() : int.tryParse('$ref');
    if (id == null) return null;
    return _cat.db.select('SELECT uid FROM playlists WHERE id = ?', [
          id,
        ]).firstOrNull?['uid']
        as String?;
  }

  Map<String, Object?>? _playlist(String uid) => _cat.db.select(
    'SELECT id, uid, name, color, smart FROM playlists WHERE uid = ?',
    [uid],
  ).firstOrNull;

  /// Whether the playlist was deleted here (not just not synced yet).
  bool _deleted(String uid) => _cat.db.select(
    "SELECT 1 FROM sync_log WHERE entity = 'playlist' AND key = ? "
    "AND field = '!'",
    [uid],
  ).isNotEmpty;

  static int _wall(Object? clock) => clock is String && clock.length >= 13
      ? int.tryParse(clock.substring(0, 13)) ?? 0
      : 0;

  int _changedAt(String entity, String key, [String? field]) => _wall(
    _cat.db.select(
      'SELECT MAX(clock) AS c FROM sync_log WHERE entity = ? AND key = ?'
      '${field == null ? '' : " AND field IN ('', ?)"}',
      [entity, key, ?field],
    ).first['c'],
  );

  /// What [friend] gets of playlist [uid], or null when it's gone.
  SharedPlaylist? snapshot(String uid, {bool editable = false}) {
    final p = _playlist(uid);
    if (p == null) return null;
    final rule = shareableRule(p['smart']);
    final rows = <SharedRow>[];
    var bytes = 0;
    var cut = false;
    var at = _changedAt('playlist', uid);
    for (final r in _cat.db.select(
      'SELECT e.uid AS euid, e.position, s.uid AS suid FROM playlist_entries e '
      'JOIN songs s ON s.id = e.song_id WHERE e.playlist_id = ? '
      'ORDER BY e.position, e.id',
      [p['id']],
    )) {
      if (rows.length >= kSharedRowsMax) {
        cut = true;
        break;
      }
      final song = ForeignSong.fromCatalogue(_cat, r['suid'] as String);
      if (song == null) continue;
      final row = SharedRow(
        r['euid'] as String,
        song,
        (r['position'] as num).toDouble(),
      );
      bytes += jsonEncode(row.toJson()).length;
      if (bytes > kSharedRowsBytes) {
        cut = true;
        break;
      }
      rows.add(row);
      final c = _changedAt('entry', row.id);
      if (c > at) at = c;
    }
    return SharedPlaylist(
      playlist: uid,
      title: _title(p['name']) ?? 'Untitled Playlist',
      color: p['color'] is String && _colorRe.hasMatch(p['color'] as String)
          ? p['color'] as String
          : null,
      rule: rule,
      editable: rule == null && editable,
      rows: rows,
      cut: cut,
      at: at,
    );
  }

  static String digest(SharedPlaylist s) =>
      sha256.convert(utf8.encode(canonicalJson(s.toJson()))).toString();

  /// The shares whose friend hasn't got the latest snapshot, each with it,
  /// and the shares of playlists deleted here (to revoke).
  ({List<(FriendShare, SharedPlaylist, String)> send, List<FriendShare> gone})
  due() {
    final send = <(FriendShare, SharedPlaylist, String)>[];
    final gone = <FriendShare>[];
    for (final s in store.shares()) {
      final f = store.friend(s.friend);
      if (f == null || !f.isFriend) continue;
      final snap = snapshot(s.playlist, editable: s.editable);
      if (snap == null) {
        if (_deleted(s.playlist)) gone.add(s);
        continue;
      }
      final d = digest(snap);
      if (d != _shareCell(s)?['sent']) send.add((s, snap, d));
    }
    return (send: send, gone: gone);
  }

  Map<String, Object?>? _shareCell(FriendShare s) =>
      _cells.read(FriendEntity.share, '${s.playlist}|${s.friend}');

  /// The friend has [digest] of the share now.
  void markSent(FriendShare s, String digest) {
    final held = _shareCell(s);
    if (held == null) return;
    _cells.write(FriendEntity.share, '${s.playlist}|${s.friend}', {
      ...held,
      'sent': digest,
    });
  }

  /// Shares playlist [uid] with exactly [friends] (identity → editable):
  /// new ones are added, missing ones revoked (the friend keeps a copy).
  /// Returns how many friends it is shared with now.
  int setShares(String uid, Map<String, bool> friends) {
    final p = _playlist(uid);
    if (p == null) throw StateError('That playlist is no longer here');
    final smart = shareableRule(p['smart']) != null;
    for (final id in friends.keys) {
      final f = store.friend(id);
      if (f == null || !f.isFriend) throw StateError('Not a friend');
    }
    for (final s in store.shares(playlist: uid)) {
      if (!friends.containsKey(s.friend)) revoke(s);
    }
    for (final e in friends.entries) {
      final held = store.shares(playlist: uid, friend: e.key).firstOrNull;
      final editable = e.value && !smart;
      if (held == null || held.editable != editable) {
        store.share(uid, e.key, editable: editable);
      }
    }
    return friends.length;
  }

  /// Stops sharing: the cell goes and the friend is told (Q12: they keep a
  /// copy marked No longer shared).
  void revoke(FriendShare s) {
    store.unshare(s.playlist, s.friend);
    try {
      store.queue(s.friend, FriendType.shareRevoke, {'playlist': s.playlist});
    } on StateError catch (_) {
      // Their outbox is full: the copy stays shared-looking until they
      // hear from us again. Nothing else to do.
    }
  }

  /// Who playlist [uid] is shared with, for the Share sheet.
  Map<String, Object?> sharing(String uid) {
    final p = _playlist(uid);
    if (p == null) throw StateError('That playlist is no longer here');
    final held = {for (final s in store.shares(playlist: uid)) s.friend: s};
    final rule = shareableRule(p['smart']);
    return {
      'playlist': uid,
      'title': p['name'],
      'smart': rule != null,
      'rule': rule == null ? null : describeRule(rule),
      'friends': [
        for (final f in store.friends)
          if (f.isFriend)
            {
              'identity': f.identity,
              'name': f.name,
              'shared': held.containsKey(f.identity),
              'editable': held[f.identity]?.editable ?? false,
              'can':
                  f.caps.isEmpty || f.caps.contains(FriendCap.sharedPlaylist),
              'sent': held[f.identity] == null
                  ? null
                  : _shareCell(held[f.identity]!)?['sent'] != null,
            },
      ],
    };
  }

  /// This household's shared playlists, for the Friends page.
  List<Map<String, Object?>> outgoing() {
    final names = {for (final f in store.friends) f.identity: f.name};
    final by = <String, List<FriendShare>>{};
    for (final s in store.shares()) {
      (by[s.playlist] ??= []).add(s);
    }
    final out = <Map<String, Object?>>[];
    for (final e in by.entries) {
      final p = _playlist(e.key);
      if (p == null) continue;
      out.add({
        'playlist': e.key,
        'id': p['id'],
        'title': p['name'],
        'with': [
          for (final s in e.value)
            {
              'identity': s.friend,
              'name': names[s.friend] ?? 'A former friend',
              'editable': s.editable,
            },
        ],
      });
    }
    out.sort(
      (a, b) => '${a['title']}'.toLowerCase().compareTo(
        '${b['title']}'.toLowerCase(),
      ),
    );
    return out;
  }

  /// Applies a friend's offer to an editable share, newest wins with the
  /// clock clamped. Anything outside the grant or the share is dropped.
  /// Throws [FriendProtocolError] for the refusals the friend should stop
  /// retrying.
  ShareOutcome applyOffer(FriendRecord f, String id, Map<String, Object?> b) {
    final uid = b['playlist'];
    if (uid is! String || !_uidRe.hasMatch(uid)) {
      throw const FriendProtocolError('malformed');
    }
    final share = store.shares(playlist: uid, friend: f.identity).firstOrNull;
    final p = share == null ? null : _playlist(uid);
    if (share == null || p == null) {
      throw const FriendProtocolError('not_shared');
    }
    if (!share.editable || shareableRule(p['smart']) != null) {
      throw const FriendProtocolError('read_only');
    }
    final cell = _shareCell(share) ?? const {};
    final seen = [
      if (cell['seen'] case final List l)
        for (final x in l)
          if (x is String) x,
    ];
    if (id.isNotEmpty && seen.contains(id)) return (applied: 0, dropped: 0);
    final rawOps = b['ops'];
    if (rawOps is! List || rawOps.length > kShareOpsMax) {
      throw const FriendProtocolError('malformed');
    }
    final now = store.nowMs;
    var at = b['at'] is int ? b['at']! as int : now;
    if (at > now + kShareClockSkew.inMilliseconds) at = now;

    var applied = 0, dropped = 0;
    final pid = p['id'] as int;
    final db = _cat.db;
    db.execute('SAVEPOINT friend_offer');
    try {
      for (final raw in rawOps) {
        final op = ShareOp.fromJson(raw);
        final ok = switch (op) {
          null => false,
          ShareTitle(:final title) => () {
            if (_changedAt('playlist', uid, 'name') > at) return false;
            db.execute('UPDATE playlists SET name = ? WHERE id = ?', [
              title,
              pid,
            ]);
            return true;
          }(),
          ShareAdd(:final song, :final pos) => () {
            final sid = _songFor(song);
            db.execute(
              'INSERT INTO playlist_entries '
              '(uid, playlist_id, song_id, position) VALUES (?, ?, ?, ?)',
              [_cat.newUid(), pid, sid, pos],
            );
            return true;
          }(),
          ShareRemove(:final id) => () {
            if (!_inPlaylist(id, pid)) return false;
            if (_changedAt('entry', id) > at) return false;
            db.execute('DELETE FROM playlist_entries WHERE uid = ?', [id]);
            return true;
          }(),
          ShareMove(:final id, :final pos) => () {
            if (!_inPlaylist(id, pid)) return false;
            if (_changedAt('entry', id) > at) return false;
            db.execute(
              'UPDATE playlist_entries SET position = ? WHERE uid = ?',
              [pos, id],
            );
            return true;
          }(),
        };
        ok ? applied++ : dropped++;
      }
      if (id.isNotEmpty) {
        final held = _shareCell(share);
        if (held != null) {
          _cells.write(FriendEntity.share, '$uid|${f.identity}', {
            ...held,
            'seen': [...seen, id].reversed.take(50).toList().reversed.toList(),
          });
        }
      }
      db.execute('RELEASE friend_offer');
    } catch (_) {
      db.execute('ROLLBACK TO friend_offer');
      db.execute('RELEASE friend_offer');
      rethrow;
    }
    return (applied: applied, dropped: dropped);
  }

  bool _inPlaylist(String entry, int pid) => _cat.db.select(
    'SELECT 1 FROM playlist_entries WHERE uid = ? AND playlist_id = ?',
    [entry, pid],
  ).isNotEmpty;

  /// The song [s] is in this library, or a new song without files (grey,
  /// "Nowhere", with Find this) made from what the friend said.
  int _songFor(ForeignSong s) {
    final m = matchForeign(_cat, s);
    if (m.songUid != null) {
      final id = _cat.songIdByUid(m.songUid!);
      if (id != null) return id;
    }
    return _cat.insertSyncedSong(_cat.newUid(), {
      'title': s.title,
      'artist': s.artist,
      'album': ?s.album,
      'isrc': ?s.isrc,
      'mb_recording': ?s.mbRecording,
    }, duration: s.duration);
  }

  // ── Receiver side ──

  static String copyKey(String friend, String playlist) => '$friend|$playlist';

  /// Keeps what [f] shared. Returns true when it's new here (not an
  /// update), for a notification.
  bool receive(FriendRecord f, SharedPlaylist s) {
    final key = copyKey(f.identity, s.playlist);
    final held = _cells.read(FriendEntity.copy, key);
    if (held != null) {
      if (held['state'] == 'left') return false;
      final heldAt = held['at'];
      if (heldAt is int && s.at > 0 && s.at < heldAt) return false;
    } else if (_cells.all(FriendEntity.copy, prefix: '${f.identity}|').length >=
        kSharedCopiesMax) {
      throw const FriendProtocolError('too_many');
    }
    // This household's changes still on their way go on top, so an older
    // snapshot crossing them doesn't undo them on screen.
    final (rows, title) = _pending(f.identity, s);
    _cells.write(FriendEntity.copy, key, {
      ...s.toJson(),
      'title': title,
      'rows': [for (final r in rows) r.toJson()],
      'friend': f.identity,
      'state': 'shared',
      'got': held?['got'] ?? store.nowMs,
      'updated': store.nowMs,
      if (held?['seen_at'] case final int seen) 'seen_at': seen,
    });
    return held == null || held['state'] == 'ended';
  }

  (List<SharedRow>, String) _pending(String friend, SharedPlaylist s) {
    final waiting =
        store
            .messages(friend: friend, outgoing: true)
            .where(
              (m) =>
                  m.waiting &&
                  m.type == FriendType.shareOffer &&
                  m.body['playlist'] == s.playlist,
            )
            .toList()
          ..sort((a, b) => a.at.compareTo(b.at));
    final rows = [...s.rows];
    var title = s.title;
    for (final m in waiting) {
      for (final raw in (m.body['ops'] as List?) ?? const []) {
        switch (ShareOp.fromJson(raw)) {
          case ShareTitle(title: final t):
            title = t;
          case ShareAdd(:final song, :final pos):
            rows.add(SharedRow(_cat.newUid(), song, pos));
          case ShareRemove(:final id):
            rows.removeWhere((r) => r.id == id);
          case ShareMove(:final id, :final pos):
            final i = rows.indexWhere((r) => r.id == id);
            if (i >= 0) rows[i] = SharedRow(id, rows[i].song, pos);
          case null:
        }
      }
    }
    rows.sort((a, b) => a.pos.compareTo(b.pos));
    return (rows, title);
  }

  /// [f] stopped sharing [playlist]: the copy stays, No longer shared.
  void ended(String friend, String playlist) {
    final key = copyKey(friend, playlist);
    final held = _cells.read(FriendEntity.copy, key);
    if (held == null) return;
    if (held['state'] == 'left') {
      _cells.write(FriendEntity.copy, key, null);
      return;
    }
    _cells.write(FriendEntity.copy, key, {
      ...held,
      'state': 'ended',
      'editable': false,
    });
  }

  Map<String, Object?>? _copy(String key) {
    final c = _cells.read(FriendEntity.copy, key);
    return c == null || c['state'] == 'left' ? null : c;
  }

  /// Copies friends shared here, for the Friends page.
  List<Map<String, Object?>> incoming() {
    final names = {for (final f in store.friends) f.identity: f.name};
    final out = <Map<String, Object?>>[];
    for (final e in _cells.all(FriendEntity.copy).entries) {
      final c = e.value;
      if (c['state'] == 'left') continue;
      final rule = shareableRule(c['rule']);
      out.add({
        'key': e.key,
        'friend': c['friend'],
        'from': names[c['friend']] ?? 'A former friend',
        'title': c['title'],
        'color': c['color'],
        'count': (c['rows'] as List?)?.length ?? 0,
        'state': c['state'],
        'editable': c['editable'] == true,
        'rule': rule == null ? null : describeRule(rule),
        'updated': c['updated'],
        'new':
            c['seen_at'] == null ||
            (c['updated'] as int? ?? 0) > (c['seen_at'] as int),
      });
    }
    out.sort(
      (a, b) =>
          ((b['updated'] as int?) ?? 0).compareTo((a['updated'] as int?) ?? 0),
    );
    return out;
  }

  /// How many copies changed since they were last opened.
  int get unseen => incoming().where((c) => c['new'] == true).length;

  /// One copy with every row matched against this library.
  Map<String, Object?> open(String key) {
    final c = _copy(key);
    final s = c == null ? null : SharedPlaylist.fromJson(c);
    if (c == null || s == null) {
      throw StateError('That shared playlist is gone');
    }
    _cells.write(FriendEntity.copy, key, {...c, 'seen_at': store.nowMs});
    final f = store.friend('${c['friend']}');
    return {
      'key': key,
      'friend': c['friend'],
      'from': f?.name ?? 'A former friend',
      'title': s.title,
      'color': s.color,
      'state': c['state'],
      'editable':
          c['state'] == 'shared' && s.editable && (f?.isFriend ?? false),
      'rule': s.rule == null ? null : describeRule(s.rule!),
      'cut': s.cut,
      'rows': [
        for (final r in s.rows)
          {
            'id': r.id,
            ...r.song.toJson(),
            'match': matchForeign(_cat, r.song).toJson(),
          },
      ],
    };
  }

  /// Edits a copy the owner lets this household edit: the change shows
  /// here now and goes to the owner, whose next snapshot is the truth.
  /// Returns the queued message.
  FriendMessageRecord edit(String key, Map<String, Object?> change) {
    final c = _copy(key);
    final s = c == null ? null : SharedPlaylist.fromJson(c);
    if (c == null || s == null) {
      throw StateError('That shared playlist is gone');
    }
    final friend = '${c['friend']}';
    final f = store.friend(friend);
    if (c['state'] != 'shared' || !s.editable || f == null || !f.isFriend) {
      throw StateError('Only the owner can change this playlist');
    }
    final rows = [...s.rows];
    var title = s.title;
    ShareOp? op;
    switch (change['op']) {
      case 'title':
        final t = _title(change['title']);
        if (t == null) throw StateError('Type a name');
        title = t;
        op = ShareTitle(t);
      case 'add':
        final uid = change['song_uid'];
        final song = uid is String
            ? ForeignSong.fromCatalogue(_cat, uid)
            : null;
        if (song == null) {
          throw StateError('That song is no longer in the library');
        }
        final pos = rows.isEmpty ? 1.0 : rows.last.pos + 1;
        rows.add(SharedRow(_cat.newUid(), song, pos));
        op = ShareAdd(song, pos);
      case 'remove':
        final id = change['id'];
        final i = rows.indexWhere((r) => r.id == id);
        if (i < 0) throw StateError('That song is no longer on the playlist');
        rows.removeAt(i);
        op = ShareRemove(id! as String);
      case 'move':
        final id = change['id'], to = change['to'];
        final i = rows.indexWhere((r) => r.id == id);
        if (i < 0 || to is! int) {
          throw StateError('That song is no longer on the playlist');
        }
        final row = rows.removeAt(i);
        final at = to.clamp(0, rows.length);
        final before = at == 0 ? null : rows[at - 1].pos;
        final after = at >= rows.length ? null : rows[at].pos;
        final pos = before == null && after == null
            ? 1.0
            : before == null
            ? after! - 1
            : after == null
            ? before + 1
            : (before + after) / 2;
        rows.insert(at, SharedRow(row.id, row.song, pos));
        op = ShareMove(row.id, pos);
      default:
        throw StateError('Unknown change');
    }
    final m = store.queue(friend, FriendType.shareOffer, {
      'playlist': s.playlist,
      'at': store.nowMs,
      'ops': [op.toJson()],
    });
    _cells.write(FriendEntity.copy, key, {
      ...c,
      'title': title,
      'rows': [for (final r in rows) r.toJson()],
    });
    return m;
  }

  /// Makes the copy one of this household's own playlists: matched songs
  /// as they are, the rest as songs without files (grey, with Find this).
  /// With [asRule] and a smart copy, the rule instead, filled from this
  /// library. A copy no longer shared goes once saved. Returns the new
  /// playlist's uid.
  String save(String key, {bool asRule = false}) {
    final c = _copy(key);
    final s = c == null ? null : SharedPlaylist.fromJson(c);
    if (c == null || s == null) {
      throw StateError('That shared playlist is gone');
    }
    final db = _cat.db;
    final uid = _cat.newUid();
    db.execute('SAVEPOINT friend_save');
    try {
      db.execute(
        'INSERT INTO playlists (uid, name, color, smart, created) '
        'VALUES (?, ?, ?, ?, ?)',
        [
          uid,
          s.title,
          s.color,
          asRule && s.rule != null ? jsonEncode(s.rule) : null,
          (store.nowMs / 1000).round(),
        ],
      );
      final pid = db.lastInsertRowId;
      if (!(asRule && s.rule != null)) {
        var pos = 0.0;
        for (final r in s.rows) {
          db.execute(
            'INSERT INTO playlist_entries '
            '(uid, playlist_id, song_id, position) VALUES (?, ?, ?, ?)',
            [_cat.newUid(), pid, _songFor(r.song), pos += 1],
          );
        }
      }
      if (c['state'] == 'ended') _cells.write(FriendEntity.copy, key, null);
      db.execute('RELEASE friend_save');
    } catch (_) {
      db.execute('ROLLBACK TO friend_save');
      db.execute('RELEASE friend_save');
      rethrow;
    }
    return uid;
  }

  /// Deletes a copy no longer shared; a copy still shared is left (hidden
  /// here; the owner's updates are dropped until they share it again).
  void delete(String key) {
    final c = _cells.read(FriendEntity.copy, key);
    if (c == null) return;
    if (c['state'] == 'shared') {
      _cells.write(FriendEntity.copy, key, {
        'friend': c['friend'],
        'playlist': c['playlist'],
        'state': 'left',
      });
    } else {
      _cells.write(FriendEntity.copy, key, null);
    }
  }

  /// A friend's identity rotated: their copies follow.
  void moveCopies(String from, String to) {
    for (final e in _cells.all(FriendEntity.copy, prefix: '$from|').entries) {
      final playlist = e.key.substring(from.length + 1);
      _cells.write(FriendEntity.copy, copyKey(to, playlist), {
        ...e.value,
        'friend': to,
      });
      _cells.write(FriendEntity.copy, e.key, null);
    }
  }
}
