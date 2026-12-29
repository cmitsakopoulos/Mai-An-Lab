import 'dart:async';
import 'dart:convert';

import '../catalogue.dart';
import 'cards.dart';
import 'match.dart';
import 'protocol.dart';
import 'service.dart';
import 'store.dart';

/// What this device's player is doing, as the host reports it: the song
/// (its uid, null when nothing from the library plays), the position at
/// the moment of the report, and whether it plays.
class PlayerNow {
  const PlayerNow({
    this.songUid,
    this.posMs = 0,
    this.playing = false,
    this.at,
    this.stopped = false,
    this.streams = false,
  });
  final String? songUid;
  final int posMs;
  final bool playing;

  /// When [posMs] was read, by this device's clock. A report waits its turn
  /// behind other work; without this the wait would look like drift. Null:
  /// just now.
  final int? at;

  /// The listener stopped the player: not the same as a song that ran out.
  final bool stopped;

  /// Songs that only the household's other devices hold can play here now.
  final bool streams;

  static PlayerNow fromJson(Map<String, Object?> v) => PlayerNow(
    songUid: v['song_uid'] is String ? v['song_uid'] as String : null,
    posMs: (v['pos'] as num?)?.toInt() ?? 0,
    playing: v['playing'] == true,
    at: (v['at'] as num?)?.toInt(),
    stopped: v['stopped'] == true,
    streams: v['streams'] == true,
  );
}

enum ListenOrderKind { load, seek, play, pause }

/// What the host's player should do now to stay with the leader. [at] is
/// when [posMs] was right (this device's clock): a host applying it later
/// adds the time since while playing.
class ListenOrder {
  const ListenOrder(
    this.kind, {
    this.songUid,
    this.posMs = 0,
    this.playing = false,
    this.at = 0,
  });
  final ListenOrderKind kind;
  final String? songUid;
  final int posMs;
  final bool playing;
  final int at;

  Map<String, Object?> toJson() => {
    'op': kind.name,
    if (songUid != null) 'song_uid': songUid,
    'pos': posMs,
    'playing': playing,
    'at': at,
  };
}

/// The answer to a report: an order, if any, and how soon to report again
/// (null: only when the player changes).
class ListenStep {
  const ListenStep({this.order, this.everyMs});
  final ListenOrder? order;
  final int? everyMs;

  Map<String, Object?> toJson() => {
    'order': order?.toJson(),
    'every_ms': everyMs,
  };
}

/// A now-playing entry is current this long after it came (playing),
/// or after it said paused.
const kNowFreshPlayingMs = 12 * 60 * 1000;
const kNowFreshPausedMs = 30 * 60 * 1000;

/// While playing, now playing is sent again this often even unchanged.
const kNowHeartbeatMs = 5 * 60 * 1000;

/// A follower that hasn't pinged for this long is dropped.
const kFollowerSilentMs = 45 * 1000;

/// Followers ping their leader this often.
const kListenPingMs = 10 * 1000;

/// Drift past this is corrected with a seek, at most once per
/// [kListenSeekGapMs]. A seek is heard, and nobody hears both houses at once:
/// it takes two reports in a row, unless it is past [kListenLostMs].
const kListenDriftMs = 400;
const kListenLostMs = 1500;
const kListenSeekGapMs = 3000;

/// Corrections closer together than this don't help (a slow player, a poor
/// link): each one allows twice the drift before the next.
const kListenCalmMs = 30 * 1000;

/// How long a song has to load before it is asked for once more, and then
/// given up.
const kListenLoadMs = 6000;

/// How long asking to join may take.
const kListenJoinWait = Duration(seconds: 12);

/// How listening along goes here: `loading`, `on`, `held` (paused here),
/// or `waiting` (their song can't play here; the next one may).
enum ListenStatus { loading, on, held, waiting }

/// The note on the card left for a song the follower doesn't have (Q7).
const kListenMissedNote = 'Played while you listened along';

class _Follower {
  _Follower(this.friend, this.back, this.seen);
  final String friend;

  /// They granted us listen-along too: they can take the lead.
  final bool back;
  int seen;
}

class _LeaderState {
  _LeaderState(this.song, this.pos, this.playing, this.at, this.seq);
  final ForeignSong? song;
  final int pos;
  final bool playing;

  /// The leader's clock when [pos] was right.
  final int at;
  final int seq;

  Map<String, Object?> toJson() => {
    'song': song?.toJson(),
    'pos': pos,
    'playing': playing,
    'at': at,
    'seq': seq,
  };

  static _LeaderState? fromJson(Object? v) {
    if (v is! Map) return null;
    final pos = v['pos'], at = v['at'], seq = v['seq'];
    if (pos is! num || at is! num || seq is! num) return null;
    return _LeaderState(
      v['song'] == null ? null : ForeignSong.fromJson(v['song']),
      pos.toInt().clamp(0, 36000000),
      v['playing'] == true,
      at.toInt(),
      seq.toInt(),
    );
  }
}

class _Following {
  _Following(this.friend, this.device, this.state);
  final String friend;
  final String device;
  _LeaderState state;
  final samples = <(int rtt, int offset)>[];
  int offset = 0;
  int lastPing = 0;
  int failures = 0;

  /// The leader state seq whose play/pause was already ordered.
  int applied = -1;

  /// The song this device was told to load, when, how often, and what played
  /// before; [arrived] once the player had it.
  String? loaded;
  int loadAt = 0;
  int loads = 0;
  String? before;
  bool arrived = false;

  /// Songs that would not load here.
  final failed = <String>{};

  int lastSeek = 0;
  bool drifted = false;

  /// Corrections that didn't last, and when the last one was.
  int tries = 0;
  int correctedAt = 0;

  /// How long a seek takes to be heard here, learned from the last ones.
  int lead = 0;
  int learnFrom = -1;

  /// The listener paused here: nothing starts to play again before they do.
  bool paused = false;

  ListenStatus status = ListenStatus.loading;
  final missed = <String>{};

  void sample(int t0, int t1, int t3) {
    samples.add((t3 - t0, t1 - (t0 + t3) ~/ 2));
    if (samples.length > 8) samples.removeAt(0);
    final best = [...samples]..sort((a, b) => a.$1.compareTo(b.$1));
    final offs = [for (final s in best.take(3)) s.$2]..sort();
    offset = offs[offs.length ~/ 2];
  }
}

/// Now playing and listening along (Friends plan, F4). Only song
/// identities and timing cross between households: each side plays its
/// own copy, or nothing.
class FriendListen {
  FriendListen(this.store, this.service, {this.plays = true, this.log});

  final FriendStore store;
  final FriendService service;

  /// Whether this device plays music (a server doesn't): it can't follow.
  final bool plays;
  final void Function(String)? log;

  /// Friends hear what plays when it changes, no more than that: one who is
  /// away isn't tried again and again ([FriendsRuntime.sparing]).
  bool sparing = false;

  /// Something changed that the host's player should act on now: report.
  void Function()? onWake;

  /// Something the listener should be told, in words.
  void Function(String text)? onNote;

  /// The pages' state changed.
  void Function()? onChange;

  Catalogue get _cat => store.cells.catalogue;

  // ── This device's player ──

  PlayerNow _now = const PlayerNow();
  int _nowAt = 0;
  ForeignSong? _song;
  String? _songOf;

  /// What friends were last told, per friend: (song uid, playing, when).
  final _told = <String, (String?, bool, int)>{};

  final _followers = <String, _Follower>{};
  _LeaderState? _lead;
  int _seq = 0;
  _Following? _following;

  /// Who this device is asking to join, while the answer is awaited.
  String? _joining;

  String? _note;
  int _noteSeq = 0;

  bool get following => _following != null;
  bool get leading => _followers.isNotEmpty;

  /// Whether friends may need this device itself, now: a listen-along runs,
  /// or it plays and a friend sees that (they may join in).
  bool get live =>
      following ||
      leading ||
      (_now.playing &&
          store.friends.any(
            (f) => f.isFriend && (f.grants.nowPlaying || f.grants.listenAlong),
          ));

  ForeignSong? _songFor(String? uid) {
    if (uid != _songOf) {
      _songOf = uid;
      _song = uid == null ? null : ForeignSong.fromCatalogue(_cat, uid);
    }
    return _song;
  }

  void _say(String text) {
    _note = text;
    _noteSeq++;
    try {
      onNote?.call(text);
    } catch (_) {}
    onChange?.call();
  }

  String _name(String identity) =>
      store.friend(identity)?.name ?? 'A former friend';

  /// The host's player now. Sends now playing where it changed, keeps
  /// followers in step, and when following answers with what to do.
  ListenStep report(PlayerNow now) {
    final t = store.nowMs;
    _now = now;
    _nowAt = (now.at ?? t).clamp(t - 10000, t);
    _songFor(now.songUid);
    _dropSilent(t);
    _pushNowPlaying(t);
    if (_followers.isNotEmpty) _pushState(t);
    final f = _following;
    if (f == null) {
      return ListenStep(everyMs: _followers.isNotEmpty ? 2000 : null);
    }
    if (t - f.lastPing >= kListenPingMs) unawaited(_ping(f));
    final was = f.status;
    final o = _follow(f, now, t);
    if (_following == null) return ListenStep(order: o);
    if (f.status != was) onChange?.call();
    // In step there is little to look after: what the leader does is pushed.
    final calm = o == null && f.status != ListenStatus.loading && !f.drifted;
    return ListenStep(order: o, everyMs: calm ? 3000 : 1000);
  }

  /// Called every few minutes: the now-playing heartbeat, silent
  /// followers.
  void heartbeat() {
    final t = store.nowMs;
    _dropSilent(t);
    _pushNowPlaying(t);
  }

  // ── Now playing ──

  void _pushNowPlaying(int t) {
    final uid = _song == null ? null : _now.songUid;
    final playing = uid != null && _now.playing;
    for (final f in store.friends) {
      if (!f.isFriend || !f.grants.nowPlaying) continue;
      if (f.caps.isNotEmpty && !f.caps.contains(FriendCap.nowPlaying)) {
        continue;
      }
      final last = _told[f.identity];
      final changed = last == null || last.$1 != uid || last.$2 != playing;
      final due = playing && last != null && t - last.$3 >= kNowHeartbeatMs;
      if (last == null && uid == null) continue;
      if (!changed && !due) continue;
      _told[f.identity] = (uid, playing, t);
      unawaited(_sendNow(f, uid == null ? null : _song, playing));
    }
  }

  Future<void> _sendNow(FriendRecord f, ForeignSong? song, bool playing) async {
    try {
      var fr = f;
      if (fr.caps.isEmpty) fr = await service.hello(fr);
      if (!fr.caps.contains(FriendCap.nowPlaying)) return;
      await service.send(
        fr,
        FriendMessage(
          FriendType.nowPlaying,
          body: {
            'song': song?.toJson(),
            'playing': playing,
            'listen': fr.grants.listenAlong,
          },
        ),
      );
    } on FriendUnreachable {
      // Best effort: the next change or heartbeat tries again.
      if (!sparing) _told.remove(f.identity);
    } catch (e) {
      log?.call('friends: now playing: $e');
    }
  }

  /// A friend's grants changed: tell them nothing plays when now playing
  /// was turned off, end their listening when listen-along was.
  void grantsChanged(FriendRecord f, FriendGrants before) {
    if (before.nowPlaying && !f.grants.nowPlaying) {
      if (_told.remove(f.identity) != null) unawaited(_sendNow(f, null, false));
    } else if (before.listenAlong != f.grants.listenAlong ||
        (!before.nowPlaying && f.grants.nowPlaying)) {
      _told.remove(f.identity);
      _pushNowPlaying(store.nowMs);
    }
    if (before.listenAlong && !f.grants.listenAlong) {
      for (final e in [..._followers.entries]) {
        if (e.value.friend != f.identity) continue;
        _followers.remove(e.key);
        unawaited(_tell(f, e.key, {'op': 'end'}));
      }
      onChange?.call();
    }
  }

  /// A friend was removed: whatever was going on with them stops.
  void forget(String identity) {
    _told.remove(identity);
    _followers.removeWhere((_, v) => v.friend == identity);
    if (_following?.friend == identity) _following = null;
    store.cells.write(FriendEntity.now, identity, null);
    onChange?.call();
  }

  Future<FriendMessage> takeNowPlaying(
    FriendRecord f,
    FriendMessage m,
    String peer,
  ) async {
    final raw = m.body['song'];
    final song = raw == null ? null : ForeignSong.fromJson(raw);
    if (raw != null && song == null) {
      throw const FriendProtocolError('malformed');
    }
    store.cells.write(
      FriendEntity.now,
      f.identity,
      song == null
          ? null
          : {
              'song': song.toJson(),
              'playing': m.body['playing'] == true,
              'listen': m.body['listen'] == true,
              'device': peer,
              'at': store.nowMs,
            },
    );
    onChange?.call();
    return FriendMessage.ok();
  }

  /// What friends are playing, fresh only, each matched here.
  List<Map<String, Object?>> nowPlaying() {
    final t = store.nowMs;
    final out = <Map<String, Object?>>[];
    for (final e in store.cells.all(FriendEntity.now).entries) {
      final f = store.friend(e.key);
      if (f == null || !f.isFriend) continue;
      final v = e.value;
      final song = ForeignSong.fromJson(v['song']);
      final at = (v['at'] as num?)?.toInt() ?? 0;
      final playing = v['playing'] == true;
      if (song == null) continue;
      if (t - at > (playing ? kNowFreshPlayingMs : kNowFreshPausedMs)) {
        continue;
      }
      final listen =
          v['listen'] == true &&
          (f.caps.isEmpty || f.caps.contains(FriendCap.listenAlong));
      out.add({
        'friend': f.identity,
        'name': f.name,
        'song': song.toJson(),
        'playing': playing,
        'at': at,
        'match': matchForeign(_cat, song).toJson(),
        'can_listen': plays && listen && _following?.friend != f.identity,
      });
    }
    out.sort((a, b) => (b['at']! as int).compareTo(a['at']! as int));
    return out;
  }

  // ── Leading ──

  _LeaderState _stateNow(int t) {
    final song = _song;
    final l = _lead;
    final pos = _now.posMs + (_now.playing ? t - _nowAt : 0);
    if (l != null &&
        jsonEncode(l.song?.toJson()) == jsonEncode(song?.toJson()) &&
        l.playing == _now.playing) {
      final expected = l.pos + (l.playing ? t - l.at : 0);
      if ((expected - pos).abs() <= 1000) return l;
    }
    return _lead = _LeaderState(song, pos, _now.playing, t, ++_seq);
  }

  void _pushState(int t) {
    final prev = _lead;
    final s = _stateNow(t);
    if (identical(prev, s)) return;
    for (final e in [..._followers.entries]) {
      final f = store.friend(e.value.friend);
      if (f == null) continue;
      unawaited(_tell(f, e.key, {'op': 'state', 'state': s.toJson()}));
    }
  }

  void _dropSilent(int t) {
    final gone = [
      for (final e in _followers.entries)
        if (t - e.value.seen > kFollowerSilentMs) e.key,
    ];
    for (final k in gone) {
      _followers.remove(k);
    }
    if (gone.isNotEmpty) onChange?.call();
  }

  Future<FriendMessage?> _tell(
    FriendRecord f,
    String device,
    Map<String, Object?> body,
  ) async {
    try {
      return await service.send(
        f,
        FriendMessage(FriendType.listen, body: body),
        only: device,
      );
    } catch (e) {
      return null;
    }
  }

  /// Stops leading: every follower is told it ended.
  Future<void> stopLeading() async {
    final all = [..._followers.entries];
    _followers.clear();
    _lead = null;
    onChange?.call();
    // Nothing here waits for them: one who is away finds out by asking.
    for (final e in all) {
      if (store.friend(e.value.friend) case final f?) {
        unawaited(_tell(f, e.key, {'op': 'end'}));
      }
    }
  }

  /// Hands the lead to follower [device]: it leads from here on, the other
  /// followers are told it ended, and this device follows it.
  Future<void> handOver(String device) async {
    final fo = _followers[device];
    if (fo == null) throw StateError('They are no longer listening along');
    if (!fo.back) throw StateError('They haven\'t allowed you to follow them');
    final f = store.friend(fo.friend);
    if (f == null) throw StateError('Not a friend');
    final reply = await _tell(f, device, {'op': 'handover'});
    if (reply == null) throw StateError('${f.name} can\'t be reached');
    if (reply.type != FriendType.ok) {
      throw StateError('${f.name} didn\'t take the lead');
    }
    _followers.remove(device);
    await stopLeading();
    await _join(f, device);
  }

  // ── Following ──

  /// Starts listening along with [identity]'s playing device.
  Future<void> join(String identity) async {
    if (!plays) throw StateError('Nothing plays on the server');
    final f = store.friend(identity);
    if (f == null || !f.isFriend) throw StateError('Not a friend');
    final v = store.cells.read(FriendEntity.now, identity);
    final device = v?['device'];
    if (device is! String || v?['listen'] != true) {
      throw StateError('${f.name} isn\'t sharing listen-along');
    }
    if (_following?.device == device) return;
    if (_joining != null) throw StateError('Already joining');
    _joining = identity;
    onChange?.call();
    try {
      await _join(f, device);
    } finally {
      _joining = null;
      onChange?.call();
    }
  }

  Future<void> _join(FriendRecord f, String device) async {
    if (_followers.isNotEmpty) await stopLeading();
    final prev = _following;
    if (prev != null && prev.device != device) await leave();
    final t0 = store.nowMs;
    final reply = await _tell(f, device, {
      'op': 'join',
      'back': f.grants.listenAlong,
    }).timeout(kListenJoinWait, onTimeout: () => null);
    final t3 = store.nowMs;
    if (reply == null) {
      // An answer still on its way would leave them with a listener who isn't.
      unawaited(_tell(f, device, {'op': 'leave'}));
      // Their phone may be resting: it is there when a song starts.
      final plays = store.cells.read(FriendEntity.now, f.identity)?['playing'];
      throw StateError(
        '${f.name} can\'t be reached right now'
        '${plays == true ? '. Try again when their next song starts' : ''}',
      );
    }
    if (reply.type != FriendType.ok) {
      throw StateError(switch (reply.body['reason']) {
        'not_allowed' => '${f.name} hasn\'t allowed listening along',
        'busy' => '${f.name} is listening along with someone',
        _ => '${f.name} said no',
      });
    }
    final st = _LeaderState.fromJson(reply.body['state']);
    final t1 = reply.body['t'];
    if (st == null || t1 is! num) throw StateError('${f.name} said no');
    final fo = _Following(f.identity, device, st)..lastPing = t3;
    fo.sample(t0, t1.toInt(), t3);
    _following = fo;
    onChange?.call();
    _wake();
    unawaited(() async {
      for (var i = 0; i < 4 && identical(_following, fo); i++) {
        await _ping(fo);
      }
    }());
  }

  /// Stops listening along; the leader is told.
  Future<void> leave() async {
    final fo = _following;
    if (fo == null) return;
    _following = null;
    onChange?.call();
    final f = store.friend(fo.friend);
    if (f != null) unawaited(_tell(f, fo.device, {'op': 'leave'}));
  }

  void _wake() {
    try {
      onWake?.call();
    } catch (_) {}
  }

  Future<void> _ping(_Following fo) async {
    final f = store.friend(fo.friend);
    if (f == null) return;
    fo.lastPing = store.nowMs;
    final t0 = store.nowMs;
    final reply = await _tell(f, fo.device, {'op': 'ping'});
    final t3 = store.nowMs;
    if (!identical(_following, fo)) return;
    if (reply == null) {
      if (++fo.failures >= 4) {
        _following = null;
        _say('Lost ${f.name}: listening along stopped');
      }
      return;
    }
    if (reply.type != FriendType.ok) {
      _following = null;
      _say('${f.name} stopped the listen-along');
      return;
    }
    fo.failures = 0;
    final t1 = reply.body['t'];
    if (t1 is num) fo.sample(t0, t1.toInt(), t3);
    final st = _LeaderState.fromJson(reply.body['state']);
    if (st != null && st.seq != fo.state.seq) {
      fo.state = st;
      _wake();
    }
  }

  /// The listener does something of their own: the leader is told.
  void _tookOver(_Following fo) {
    _following = null;
    final f = store.friend(fo.friend);
    if (f != null) unawaited(_tell(f, fo.device, {'op': 'leave'}));
    _say('You stopped listening along with ${_name(fo.friend)}');
  }

  ListenOrder? _follow(_Following fo, PlayerNow now, int t) {
    final st = fo.state;
    int leaderAt(int when) =>
        (st.pos + (st.playing ? when + fo.offset - st.at : 0)).clamp(
          0,
          36000000,
        );
    final expected = leaderAt(t);
    final song = st.song;
    final match = song == null ? null : _match(song);
    final target = switch (match) {
      ForeignMatch(where: MatchWhere.here, :final songUid?) => songUid,
      ForeignMatch(where: MatchWhere.household, :final songUid?)
          when now.streams =>
        songUid,
      _ => null,
    };

    if (now.songUid != null && now.songUid == fo.loaded) fo.arrived = true;
    if (now.playing) fo.paused = false;
    if (now.stopped && fo.arrived) {
      _tookOver(fo);
      return null;
    }
    // The listener picked something else. A song that never came (what was
    // on before still is) is no choice of theirs.
    if (fo.loaded != null &&
        now.songUid != null &&
        now.songUid != fo.loaded &&
        now.songUid != target &&
        (fo.arrived || now.songUid != fo.before)) {
      _tookOver(fo);
      return null;
    }

    if (target == null || fo.failed.contains(target)) {
      // Q7: nothing to play here; wait for a song this household has, and
      // leave the missed one as a card.
      fo.status = song == null ? ListenStatus.on : ListenStatus.waiting;
      if (song != null && target == null) _missed(fo, song, match!);
      if (fo.applied == st.seq) return null;
      fo
        ..applied = st.seq
        ..loaded = now.songUid ?? ''
        ..arrived = true
        ..loadAt = t;
      return now.playing ? ListenOrder(ListenOrderKind.pause, at: t) : null;
    }

    if (now.songUid != target) {
      if (fo.loaded == target) {
        if (t - fo.loadAt <= kListenLoadMs) return null; // Still loading.
        if (fo.loads >= 2) {
          fo
            ..failed.add(target)
            ..applied = -1;
          _say('${song!.title} won\'t play here: waiting for the next song');
          return _follow(fo, now, t);
        }
      } else {
        fo
          ..loads = 0
          ..before = now.songUid
          ..arrived = false;
      }
      fo
        ..loaded = target
        ..loadAt = t
        ..loads += 1
        ..lastSeek = t
        ..learnFrom = -1
        ..drifted = false
        ..applied = st.seq
        ..status = ListenStatus.loading;
      return ListenOrder(
        ListenOrderKind.load,
        songUid: target,
        posMs: expected,
        playing: st.playing && !fo.paused,
        at: t,
      );
    }
    fo
      ..loaded = target
      ..arrived = true;

    ListenOrder go(ListenOrderKind kind) {
      fo
        ..lastSeek = t
        ..drifted = false
        ..learnFrom = st.playing ? st.seq : -1;
      return ListenOrder(
        kind,
        posMs: expected + (st.playing ? fo.lead : 0),
        playing: st.playing,
        at: t,
      );
    }

    final moved = fo.applied != st.seq;
    if (moved) {
      fo.applied = st.seq;
      if (fo.paused && st.playing) {
        fo.status = ListenStatus.held;
        return null;
      }
      if (now.playing != st.playing) {
        fo.status = ListenStatus.on;
        return go(st.playing ? ListenOrderKind.play : ListenOrderKind.pause);
      }
    } else if (now.playing != st.playing) {
      // The listener paused (or played) on their own: hold until they
      // match the leader again.
      if (t - fo.lastSeek <= 2000) return null;
      // The song ran out here a moment before theirs did: no pause.
      final length = song!.duration;
      final over =
          !now.playing && length != null && expected > length * 1000 - 5000;
      if (!now.playing && !over) fo.paused = true;
      fo.status = over ? ListenStatus.on : ListenStatus.held;
      return null;
    }
    final back = fo.status == ListenStatus.held;
    fo.status = ListenStatus.on;

    // Behind (−) or ahead (+) at the moment the position was read.
    final drift = now.posMs - leaderAt(_nowAt);
    if (fo.learnFrom == st.seq && t - fo.lastSeek >= 900) {
      // What the last seek missed by is what it takes to be heard.
      fo.learnFrom = -1;
      if (drift.abs() < 2500) fo.lead = (fo.lead - drift).clamp(0, 2000);
    }
    final limit = !st.playing
        ? 1000
        : kListenDriftMs << (fo.tries > 3 ? 3 : fo.tries);
    final off = drift.abs();
    if (off <= limit) {
      fo.drifted = false;
      if (t - fo.correctedAt > kListenCalmMs) fo.tries = 0;
      return null;
    }
    // The leader jumped, or the listener comes back: at once.
    if (moved || back) return go(ListenOrderKind.seek);
    if (t - fo.lastSeek <= kListenSeekGapMs) return null;
    if (!fo.drifted && off < limit + kListenLostMs) {
      fo.drifted = true;
      return null;
    }
    fo.tries = t - fo.correctedAt < kListenCalmMs ? fo.tries + 1 : 0;
    fo.correctedAt = t;
    return go(ListenOrderKind.seek);
  }

  final _matches = <String, ForeignMatch>{};

  ForeignMatch _match(ForeignSong s) {
    final k = jsonEncode(s.toJson());
    if (_matches.length > 64) _matches.clear();
    return _matches[k] ??= matchForeign(_cat, s);
  }

  void _missed(_Following fo, ForeignSong song, ForeignMatch match) {
    final k = jsonEncode(song.toJson());
    if (!fo.missed.add(k)) return;
    if (match.found) {
      _say(
        '${song.title} is on another of your devices: '
        'waiting for the next song',
      );
      return;
    }
    final f = store.friend(fo.friend);
    if (f == null) return;
    final card = SongCard(song, note: kListenMissedNote);
    try {
      if (store.receive(f.identity, FriendType.songCard, store.newId(), {
        ...card.toJson(),
      })) {
        _say('${song.title} isn\'t in your library: it\'s in your inbox');
      }
    } on FriendInboxFull {
      return;
    }
  }

  // ── Incoming listen messages ──

  Future<FriendMessage> takeListen(
    FriendRecord f,
    FriendMessage m,
    String peer,
  ) async {
    final t = store.nowMs;
    switch (m.body['op']) {
      case 'join':
        if (!f.grants.listenAlong) {
          throw const FriendProtocolError('not_allowed');
        }
        if (_following != null) throw const FriendProtocolError('busy');
        final isNew = !_followers.containsKey(peer);
        _followers[peer] = _Follower(f.identity, m.body['back'] == true, t);
        if (isNew) _say('${f.name} is listening along');
        _wake();
        return FriendMessage.ok({'t': t, 'state': _stateNow(t).toJson()});
      case 'ping':
        final fo = _followers[peer];
        if (fo == null || !f.grants.listenAlong) {
          throw const FriendProtocolError('not_following');
        }
        fo.seen = t;
        return FriendMessage.ok({'t': t, 'state': _stateNow(t).toJson()});
      case 'leave':
        if (_followers.remove(peer) != null) {
          _say('${f.name} stopped listening along');
        }
        return FriendMessage.ok();
      case 'state':
        final fo = _following;
        if (fo == null || fo.device != peer) {
          throw const FriendProtocolError('not_following');
        }
        final st = _LeaderState.fromJson(m.body['state']);
        if (st == null) throw const FriendProtocolError('malformed');
        if (st.seq >= fo.state.seq) {
          fo.state = st;
          _wake();
        }
        return FriendMessage.ok();
      case 'end':
        final fo = _following;
        if (fo != null && fo.device == peer) {
          _following = null;
          _say('${f.name} stopped the listen-along');
        }
        return FriendMessage.ok();
      case 'handover':
        final fo = _following;
        if (fo == null || fo.device != peer) {
          throw const FriendProtocolError('not_following');
        }
        if (!f.grants.listenAlong) {
          throw const FriendProtocolError('not_allowed');
        }
        _following = null;
        _lead = null;
        _say('You lead the listen-along now');
        return FriendMessage.ok();
    }
    throw const FriendProtocolError('malformed');
  }

  /// What the pages show about listening along.
  Map<String, Object?> toJson() {
    final fo = _following;
    return {
      'joining': switch (_joining) {
        final id? => {'friend': id, 'name': _name(id)},
        null => null,
      },
      'following': fo == null
          ? null
          : {
              'friend': fo.friend,
              'name': _name(fo.friend),
              'song': fo.state.song?.toJson(),
              'playing': fo.state.playing,
              'status': fo.status.name,
            },
      'leading': [
        for (final e in _followers.entries)
          {
            'device': e.key,
            'friend': e.value.friend,
            'name': _name(e.value.friend),
            'can_hand_over': e.value.back,
          },
      ],
      'note': _note == null ? null : {'seq': _noteSeq, 'text': _note},
    };
  }
}
