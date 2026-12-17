import 'dart:math';

import '../catalogue.dart';

/// Party queue (PLAN_FRIENDS F5): guests in the room add songs from the
/// host's library to the host's queue and vote to skip, from a web page the
/// host serves on the LAN. Nothing but song names goes to a guest: no file,
/// stream, cover art or library path. Songs are known to guests by ids this
/// room makes up, never by their path or uid.

/// A song as a guest sees it.
class PartySong {
  const PartySong({
    required this.uid,
    this.title,
    this.artist,
    this.album,
    this.durMs,
  });

  final String uid;
  final String? title;
  final String? artist;
  final String? album;
  final int? durMs;

  Map<String, Object?> guestJson(String id) => {
    'id': id,
    'title': title ?? 'Unknown song',
    'artist': artist ?? '',
    if (album != null) 'album': album,
    if (durMs != null) 'dur': durMs,
  };
}

/// What the host's library offers a party: songs with a file on this
/// device, found by words, and names for songs by uid.
abstract interface class PartyLibrary {
  Future<List<PartySong>> search(String words, int limit);
  Future<Map<String, PartySong>> songs(List<String> uids);
}

/// [PartyLibrary] over a catalogue, while it's open: songs with a file of
/// their own here (not another device's copy).
class CataloguePartyLibrary implements PartyLibrary {
  CataloguePartyLibrary(this.cat);
  final Catalogue? Function() cat;

  @override
  Future<List<PartySong>> search(String words, int limit) async {
    final c = cat();
    return c == null ? const [] : partySearch(c, words, limit: limit);
  }

  @override
  Future<Map<String, PartySong>> songs(List<String> uids) async {
    final c = cat();
    return c == null ? const {} : partySongs(c, uids);
  }
}

String _localFile(int? location) =>
    "EXISTS (SELECT 1 FROM files f WHERE f.song_id = s.id "
    "AND f.origin IS NOT 'mirror'"
    "${location == null ? '' : ' AND f.location_id = $location'})";

PartySong _song(Map<String, Object?> r) => PartySong(
  uid: r['uid']! as String,
  title: r['title'] as String?,
  artist: r['artist'] as String?,
  album: r['album'] as String?,
  durMs: r['duration'] is num ? ((r['duration']! as num) * 1000).round() : null,
);

/// Songs with a file here matching every word of [words] in their title,
/// artist or album; with no words, the newest. [location]: only files in
/// that location (the phone's own).
List<PartySong> partySearch(
  Catalogue cat,
  String words, {
  int limit = 50,
  int? location,
}) {
  final ws = words
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .take(6)
      .toList();
  final where = [
    _localFile(location),
    for (final _ in ws)
      "(lower(coalesce(s.title,'') || ' ' || coalesce(s.artist,'') || ' ' || "
          "coalesce(s.album,'')) LIKE ? ESCAPE '\\')",
  ].join(' AND ');
  String like(String w) =>
      '%${w.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_')}%';
  final order = ws.isEmpty
      ? 's.created DESC'
      : 'lower(s.artist), lower(s.album), s.disc_no, s.track_no, lower(s.title)';
  return cat.db
      .select(
        'SELECT s.uid, s.title, s.artist, s.album, s.duration FROM songs s '
        'WHERE $where ORDER BY $order LIMIT ?',
        [...ws.map(like), limit.clamp(1, 200)],
      )
      .map(_song)
      .toList();
}

/// [uids] that are songs here, with their names.
Map<String, PartySong> partySongs(Catalogue cat, List<String> uids) {
  final out = <String, PartySong>{};
  for (var i = 0; i < uids.length; i += 200) {
    final part = uids.sublist(i, min(uids.length, i + 200));
    final rows = cat.db.select(
      'SELECT s.uid, s.title, s.artist, s.album, s.duration FROM songs s '
      'WHERE s.uid IN (${List.filled(part.length, '?').join(',')})',
      part,
    );
    for (final r in rows) {
      final s = _song(r);
      out[s.uid] = s;
    }
  }
  return out;
}

/// What a host may allow at a party.
class PartyRules {
  const PartyRules({this.add = true, this.skip = true, this.perGuest = 3});

  /// Guests may add songs.
  final bool add;

  /// Guests may vote to skip.
  final bool skip;

  /// Songs one guest may have waiting at a time.
  final int perGuest;

  factory PartyRules.fromJson(Map<String, Object?> j) => PartyRules(
    add: j['add'] != false,
    skip: j['skip'] != false,
    perGuest: ((j['per_guest'] as num?)?.toInt() ?? 3).clamp(1, 20),
  );

  Map<String, Object?> toJson() => {
    'add': add,
    'skip': skip,
    'per_guest': perGuest,
  };
}

/// What the host's player is doing, as it reports to the room.
class PartyNow {
  const PartyNow({
    this.songUid,
    this.posMs = 0,
    this.durMs,
    this.playing = false,
    this.upcoming = const [],
  });

  final String? songUid;
  final int posMs;
  final int? durMs;
  final bool playing;

  /// The songs queued after this one, in order.
  final List<String> upcoming;
}

/// The room's answer to a report: songs for the host to add to the end of
/// its queue, and whether the guests voted to skip this one.
class PartyStep {
  const PartyStep({this.add = const [], this.skip = false});
  final List<PartyAdd> add;
  final bool skip;

  bool get isEmpty => add.isEmpty && !skip;
}

/// A guest's song for the host's queue.
class PartyAdd {
  const PartyAdd(this.songUid, this.guest);
  final String songUid;

  /// The guest's name, for the host's notice.
  final String guest;
}

/// A refusal a guest can read.
class PartyRefused implements Exception {
  const PartyRefused(this.message, [this.status = 409]);
  final String message;
  final int status;
  @override
  String toString() => message;
}

enum _AddState { waiting, sent, played, gone }

class _Entry {
  _Entry(this.n, this.uid, this.guest, this.at);
  final int n;
  final String uid;
  final String guest;
  final int at;
  _AddState state = _AddState.waiting;
  int sentAt = 0;
}

class _Guest {
  _Guest(this.id, this.name, this.seen);
  final String id;
  String name;
  int seen;
  int lastAdd = 0;
  int lastSearch = 0;
  bool removed = false;
}

final _guestId = RegExp(r'^[A-Za-z0-9_-]{16,64}$');

/// Guests seen within this long count for skip votes.
const kPartyActiveMs = 3 * 60 * 1000;

/// Seconds between one guest's adds.
const kPartyAddGapMs = 10 * 1000;

const kPartyMaxGuests = 60;

/// How long the host has to put a song it was sent in its queue before a
/// report without it means the host took it out.
const kPartyQueueGraceMs = 5000;

/// One party: its guests, the songs they added, and the skip votes.
class PartyRoom {
  PartyRoom({
    required this.token,
    required this.lib,
    required this.endsAt,
    this.host = 'The host',
    PartyRules rules = const PartyRules(),
    int Function()? nowMs,
  }) : _rules = rules,
       _now = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// The secret in the party's link.
  final String token;
  final PartyLibrary lib;

  /// The host's device name, on the guest page.
  final String host;
  final int Function() _now;
  int endsAt;
  PartyRules _rules;
  PartyRules get rules => _rules;
  bool _ended = false;

  final _guests = <String, _Guest>{};
  final _entries = <_Entry>[];
  var _n = 0;

  // Guests know songs by these ids, made up here.
  final _ids = <String, String>{}; // uid -> id
  final _uids = <String, String>{}; // id -> uid
  final _names = <String, PartySong>{};
  final _rand = Random.secure();

  PartyNow _now0 = const PartyNow();
  int _reportedAt = 0;
  String? _voteSong;
  final _votes = <String>{};
  bool _skipSent = false;

  /// Bumped on every change a host page shows.
  int rev = 0;

  /// Called when something the host shows changed.
  void Function()? onChange;

  bool get ended => _ended || _now() >= endsAt;

  void end() {
    _ended = true;
    _changed();
  }

  void setRules(PartyRules r) {
    _rules = r;
    if (!r.skip) _votes.clear();
    _changed();
  }

  void _changed() {
    rev++;
    onChange?.call();
  }

  String _idOf(String uid) {
    final had = _ids[uid];
    if (had != null) return had;
    if (_ids.length > 20000) {
      // A long party: forget the ids nobody can still be looking at.
      final keep = {..._entries.map((e) => e.uid), ?_now0.songUid};
      _ids.removeWhere((u, _) => !keep.contains(u));
      _uids.removeWhere((_, u) => !keep.contains(u));
    }
    String id;
    do {
      id = List.generate(10, (_) => _rand.nextInt(36).toRadixString(36)).join();
    } while (_uids.containsKey(id));
    _ids[uid] = id;
    _uids[id] = uid;
    return id;
  }

  _Guest _guest(String? id) {
    if (ended) throw const PartyRefused('The party is over', 410);
    if (id == null || !_guestId.hasMatch(id)) {
      throw const PartyRefused('Reload the page to join the party', 400);
    }
    var g = _guests[id];
    if (g == null) {
      if (_guests.length >= kPartyMaxGuests) {
        throw const PartyRefused('The party is full', 429);
      }
      g = _guests[id] = _Guest(id, 'Guest ${_guests.length + 1}', _now());
      _changed();
    }
    if (g.removed) {
      throw const PartyRefused('The host took you off the party', 403);
    }
    g.seen = _now();
    return g;
  }

  /// A guest says their name.
  Map<String, Object?> hello(String? guest, Object? name) {
    final g = _guest(guest);
    final n = name is String
        ? name.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '').trim()
        : '';
    if (n.isNotEmpty) {
      g.name = n.length > 32 ? n.substring(0, 32) : n;
      _changed();
    }
    return {'name': g.name};
  }

  Future<void> _learn(Iterable<String> uids) async {
    final need = uids.where((u) => !_names.containsKey(u)).toSet().toList();
    if (need.isEmpty) return;
    final got = await lib.songs(need);
    for (final u in need) {
      _names[u] = got[u] ?? PartySong(uid: u);
    }
    if (_names.length > 5000) {
      final keep = {
        ..._entries.map((e) => e.uid),
        ?_now0.songUid,
        ..._now0.upcoming,
      };
      _names.removeWhere((u, _) => !keep.contains(u));
    }
  }

  Map<String, Object?> _songJson(String uid) =>
      (_names[uid] ?? PartySong(uid: uid)).guestJson(_idOf(uid));

  int get _active => _guests.values
      .where((g) => !g.removed && _now() - g.seen < kPartyActiveMs)
      .length;

  /// Votes a skip needs: half the guests here, at least two (one alone
  /// can't skip the host's music).
  int get votesNeeded => max(2, (_active / 2).ceil());

  /// What a guest's page shows.
  Future<Map<String, Object?>> state(String? guest) async {
    final g = _guest(guest);
    final now = _now0;
    final next = now.upcoming.take(10).toList();
    await _learn([?now.songUid, ...next, ..._entries.map((e) => e.uid)]);
    final by = <String, String>{
      for (final e in _entries)
        if (e.state == _AddState.sent) e.uid: _guests[e.guest]?.name ?? '',
    };
    final pos = now.playing ? now.posMs + (_now() - _reportedAt) : now.posMs;
    return {
      'host': host,
      'you': g.name,
      'ends_at': endsAt,
      'rules': _rules.toJson(),
      'now': now.songUid == null
          ? null
          : {
              ..._songJson(now.songUid!),
              'pos': now.durMs == null ? pos : min(pos, now.durMs!),
              if (now.durMs != null) 'dur': now.durMs,
              'playing': now.playing,
            },
      'next': [
        for (final u in next) {..._songJson(u), 'by': ?by[u]},
      ],
      'mine': [
        for (final e in _entries.reversed)
          if (e.guest == g.id && e.state != _AddState.gone)
            {..._songJson(e.uid), 'state': e.state.name},
      ].take(10).toList(),
      'votes': _voteSong == now.songUid ? _votes.length : 0,
      'voted': _voteSong == now.songUid && _votes.contains(g.id),
      'need': votesNeeded,
    };
  }

  /// Songs here matching [words].
  Future<Map<String, Object?>> search(String? guest, Object? words) async {
    final g = _guest(guest);
    final t = _now();
    if (t - g.lastSearch < 300) {
      throw const PartyRefused('Slow down a little', 429);
    }
    g.lastSearch = t;
    final w = words is String ? words.trim() : '';
    final found = await lib.search(
      w.length > 100 ? w.substring(0, 100) : w,
      50,
    );
    for (final s in found) {
      _names[s.uid] = s;
    }
    return {
      'songs': [for (final s in found) s.guestJson(_idOf(s.uid))],
    };
  }

  /// A guest adds song [id] (from a search) to the host's queue.
  Future<Map<String, Object?>> add(String? guest, Object? id) async {
    final g = _guest(guest);
    if (!_rules.add) {
      throw const PartyRefused(
        'The host isn\'t taking requests right now',
        403,
      );
    }
    final uid = id is String ? _uids[id] : null;
    if (uid == null) throw const PartyRefused('That song isn\'t here any more');
    final waiting = _entries
        .where(
          (e) =>
              e.guest == g.id &&
              (e.state == _AddState.waiting || e.state == _AddState.sent),
        )
        .toList();
    if (waiting.any((e) => e.uid == uid) ||
        _entries.any(
          (e) =>
              e.uid == uid &&
              (e.state == _AddState.waiting || e.state == _AddState.sent),
        ) ||
        _now0.upcoming.contains(uid)) {
      throw const PartyRefused('That song is already in the queue');
    }
    if (waiting.length >= _rules.perGuest) {
      throw PartyRefused(
        'You have ${waiting.length} songs waiting. '
        'Add more once one of them plays',
        429,
      );
    }
    final t = _now();
    if (t - g.lastAdd < kPartyAddGapMs) {
      throw const PartyRefused(
        'One song at a time: try again in a moment',
        429,
      );
    }
    await _learn([uid]);
    g.lastAdd = t;
    _entries.add(_Entry(++_n, uid, g.id, t));
    if (_entries.length > 500) _entries.removeAt(0);
    _changed();
    return {'added': _songJson(uid)};
  }

  /// A guest votes to skip the song playing now.
  Map<String, Object?> vote(String? guest) {
    final g = _guest(guest);
    if (!_rules.skip) {
      throw const PartyRefused('The host turned skip votes off', 403);
    }
    final song = _now0.songUid;
    if (song == null || !_now0.playing) {
      throw const PartyRefused('Nothing is playing');
    }
    if (_voteSong != song) {
      _voteSong = song;
      _votes.clear();
      _skipSent = false;
    }
    _votes.add(g.id);
    _changed();
    return {'votes': _votes.length, 'need': votesNeeded};
  }

  /// The host's player says what it's doing; the answer says what to add
  /// and whether to skip.
  PartyStep report(PartyNow now) {
    final before = _now0;
    _now0 = now;
    _reportedAt = _now();
    var changed =
        before.songUid != now.songUid ||
        before.playing != now.playing ||
        before.upcoming.length != now.upcoming.length;
    final queued = {...now.upcoming};
    for (final e in _entries) {
      if (e.state == _AddState.waiting || e.state == _AddState.sent) {
        if (now.songUid == e.uid && e.state == _AddState.sent) {
          e.state = _AddState.played;
          changed = true;
        } else if (e.state == _AddState.sent &&
            !queued.contains(e.uid) &&
            now.songUid != e.uid &&
            _now() - e.sentAt > kPartyQueueGraceMs) {
          // The host took it out of the queue.
          e.state = _AddState.gone;
          changed = true;
        }
      }
    }
    if (_voteSong != now.songUid) {
      _voteSong = null;
      _votes.clear();
      _skipSent = false;
    }
    if (ended) {
      if (changed) _changed();
      return const PartyStep();
    }
    final add = <PartyAdd>[];
    for (final e in _entries) {
      if (e.state != _AddState.waiting) continue;
      e.state = _AddState.sent;
      e.sentAt = _now();
      add.add(PartyAdd(e.uid, _guests[e.guest]?.name ?? 'A guest'));
    }
    var skip = false;
    if (_rules.skip &&
        !_skipSent &&
        now.playing &&
        _voteSong == now.songUid &&
        _votes.length >= votesNeeded) {
      skip = _skipSent = true;
    }
    if (changed || add.isNotEmpty || skip) _changed();
    return PartyStep(add: add, skip: skip);
  }

  /// A song the host was told to add couldn't be added.
  void notAdded(String uid) {
    for (final e in _entries) {
      if (e.uid == uid && e.state == _AddState.sent) e.state = _AddState.gone;
    }
    _changed();
  }

  /// The host takes [guest] off the party: their page stops working and
  /// their waiting songs are dropped.
  void remove(String guest) {
    final g = _guests[guest];
    if (g == null) return;
    g.removed = true;
    for (final e in _entries) {
      if (e.guest == guest && e.state == _AddState.waiting) {
        e.state = _AddState.gone;
      }
    }
    _votes.remove(guest);
    _changed();
  }

  /// What the host's page shows.
  Map<String, Object?> hostJson() => {
    'ends_at': endsAt,
    'rules': _rules.toJson(),
    'votes': _votes.length,
    'need': votesNeeded,
    'guests': [
      for (final g in _guests.values)
        if (!g.removed)
          {
            'id': g.id,
            'name': g.name,
            'here': _now() - g.seen < kPartyActiveMs,
            'added': _entries.where((e) => e.guest == g.id).length,
          },
    ],
    'added': [
      for (final e in _entries.reversed.take(30))
        {
          'title': _names[e.uid]?.title ?? 'Unknown song',
          'artist': _names[e.uid]?.artist ?? '',
          'by': _guests[e.guest]?.name ?? '',
          'state': e.state.name,
        },
    ],
  };
}

/// A new party secret: 128 bits, URL-safe.
String newPartyToken() {
  final r = Random.secure();
  const abc =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
  return List.generate(22, (_) => abc[r.nextInt(64)]).join();
}
