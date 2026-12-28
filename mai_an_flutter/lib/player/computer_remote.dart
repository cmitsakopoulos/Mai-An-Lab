import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart'
    show DeviceRecord, DeviceRole, FormatProfile, QualityMenu, QualityMenuJson;

import '../data/library_repository.dart' show Track;
import '../stream/stream_path.dart' show streamPath, streamedSong;
import '../sync/companion_client.dart' show ComputerPlayerRefused;
import 'autoplay.dart' show RouteLeft;
import 'player_controller.dart';
import 'queue_entry.dart';
import 'queue_store.dart' show Prefs;

/// The connected computer's player, as the phone reaches it (5.0 D2.9):
/// `GET /api/v1/player` and `POST /api/v1/player`, and what its song can
/// play in: `GET /api/v1/player/choices` (5.3).
typedef ComputerPlayerLink = ({
  String uid,
  String name,
  Future<Map<String, Object?>> Function() state,
  Future<Map<String, Object?>> Function() choices,
  Future<void> Function(Map<String, Object?> cmd) send,
});

/// A copy of the song the computer plays: [here] on that computer, or on
/// [device]. [why]: why it can't play now.
typedef ComputerCopy = ({
  String loc,
  String path,
  String title,
  int? size,
  String device,
  bool here,
  bool phone,
  bool chosen,
  String? why,
});

/// What the computer can play its song in (5.3): its copies, and the
/// streaming quality while the song comes from a phone.
typedef ComputerChoices = ({List<ComputerCopy> copies, QualityMenu? quality});

/// The plays-on menu (5.0 D2.9): this phone, then each Companion of the
/// household. Only the one connected can play, and only while its page is
/// open ([open]); a server never appears (nothing plays there).
List<PlayPlace> playPlacesFor(
  List<DeviceRecord> household, {
  String? connected,
  String? connectedName,
  bool? open,
}) {
  final companions = [
    for (final d in household)
      if (d.role == DeviceRole.companion) (uid: d.uid, name: d.name),
  ];
  // Connected to a Companion the household list doesn't have yet.
  if (connected != null &&
      connectedName != null &&
      open != null &&
      !household.any((d) => d.uid == connected)) {
    companions.add((uid: connected, name: connectedName));
  }
  return [
    (name: 'This phone', detail: 'Play here', here: true, why: null),
    for (final d in companions)
      (
        name: d.name.isEmpty ? 'A computer' : d.name,
        detail: 'Play here',
        here: false,
        why: d.uid != connected
            ? 'Connect to ${d.name.isEmpty ? 'it' : d.name} to play there'
            : open == true
            ? null
            : 'Open Mai An on ${d.name.isEmpty ? 'it' : d.name} to play there',
      ),
  ];
}

/// Plays on a Companion (5.0 D2.9): the phone hands its queue, from the
/// playing song on, to the computer's page, pauses here, and works the
/// computer's player until it takes it back, at the song and second the
/// computer reached.
///
/// A handover rides through (5.1): a link that drops for a moment, or a
/// page that reconnects, preserves the selected destination. It is kept in
/// [prefs], so a phone that restarts (an update, a crash) takes the
/// computer's player back in hand if it still plays what was handed over.
class ComputerRemote extends ChangeNotifier {
  ComputerRemote(
    this.player, {
    required this.link,
    this.phoneName = 'the phone',
    this.every = const Duration(seconds: 1),
    this.grace = const Duration(seconds: 20),
    this.prefs,
    this.allowReturnStream,
    this.songsAt,
    this.songOf,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final PlayerController player;

  /// The connected Companion's player, or null with none connected.
  final ComputerPlayerLink? Function() link;

  /// This phone, as the computer says who handed it over.
  final String phoneName;

  /// How often the computer is asked what it plays.
  final Duration every;

  /// How long the Mac must report its page closed before handover ends.
  final Duration grace;

  /// How long it may say so of a handover from before a restart, which it
  /// hasn't confirmed yet.
  static const _unconfirmedGrace = Duration(seconds: 3);

  /// Where the handover is kept across restarts ([key]).
  final Prefs? prefs;
  final Future<bool> Function(String uid, String title)? allowReturnStream;

  /// This phone's songs by path, and by id: for those put on at the computer.
  final Future<Map<String, Track>> Function(List<String> paths)? songsAt;
  final Future<Track?> Function(String uid)? songOf;
  static const key = 'computer_handover';

  final DateTime Function() _clock;

  /// Since when the computer has been unheard or its page closed.
  DateTime? _lostSince;
  bool _foreground = true;
  int _session = 0;
  int _read = 0;
  bool _reading = false;
  String? _uid;
  Future<void> _sent = Future.value();

  /// The most songs handed over at once.
  static const most = 500;

  /// The computer it plays on now, or null: it plays here.
  String? on;

  /// Whether the connected Companion's page is open (it plays in there),
  /// as it said last; null: not asked yet.
  bool? open;

  /// What the computer said it plays last (`title`, `artist`, `pos`,
  /// `dur` in ms, `playing`, `i`: its place in what was handed over).
  Map<String, Object?>? get now => _now0;
  Map<String, Object?>? _now0;
  set now(Map<String, Object?>? value) {
    final was = _now0;
    final guess = livePosition;
    _now0 = value;
    _heardAt = _clock();
    _heardPos = _reported(value);
    // Two reports of one song rarely agree with the time between them to
    // the millisecond. Drift towards the computer's time instead of
    // stepping back and forth around it.
    final off = _heardPos - guess;
    if (was != null &&
        _runs(was) &&
        _runs(value) &&
        was['i'] == value!['i'] &&
        was['title'] == value['title'] &&
        off.abs() < const Duration(milliseconds: 600)) {
      _heardPos = guess + off * 0.25;
    }
  }

  /// Told whenever the computer says where its song is, about once a second.
  /// The remote's own listeners are only told when something else changed, so
  /// the pages aren't built again for the time alone.
  Listenable get time => _time;
  final _time = _Beat();

  DateTime? _heardAt;
  Duration _heardPos = Duration.zero;

  static Duration _reported(Map<String, Object?>? n) =>
      Duration(milliseconds: (n?['pos'] as num?)?.round() ?? 0);
  static bool _runs(Map<String, Object?>? n) =>
      n?['playing'] == true && n?['loading'] != true;

  /// Whether the computer's song is moving on, as far as this phone knows.
  bool get advancing => active && !_reconnecting && _runs(_now0);

  /// Where the computer's song is now, between two reports. It stops
  /// guessing after a few seconds without one.
  Duration get livePosition {
    final at = _heardAt;
    if (at == null || !advancing) return _heardPos;
    final since = _clock().difference(at);
    if (since.isNegative) return _heardPos;
    final to = _heardPos + (since < _guessFor ? since : _guessFor);
    final end = (_now0?['dur'] as num?)?.round() ?? 0;
    return end > 0 && to.inMilliseconds > end
        ? Duration(milliseconds: end)
        : to;
  }

  static const _guessFor = Duration(seconds: 4);

  /// The queue index handed over from.
  int _start = 0;
  Timer? _poll;

  bool get active => on != null;
  bool _reconnecting = false;
  bool _verifyingHandover = false;
  bool get reconnecting => active && _reconnecting;

  /// A missed player-state request is not a failed transport. While iOS
  /// still lets us run, retain the live link to the confirmed output.
  /// A saved selection alone never holds a link to an unverified Mac.
  bool get hasConfirmedLink =>
      active && !_verifyingHandover && open == true && link()?.uid == _uid;

  Object get _state => (
    on,
    open,
    _reconnecting,
    _verifyingHandover,
    _activatingPhone,
    _start,
    _picks,
  );

  // ── The computer's queue ──
  // Whoever plays has the queue. While the computer does, this phone's is
  // kept the same as the one there, and what is changed here is changed
  // there. An older computer doesn't tell its queue: then this phone only
  // knows the place in what it handed over.

  /// The handover this phone made last, as the computer repeats it.
  String? _key;
  DateTime? _handedAt;

  /// The computer's queue this phone's is the same as now, the place in it,
  /// and which thing put on there it belongs to. Null: not told yet.
  String? _rev;
  int _at = 0;
  Object? _play;

  /// Whether the last report was of a song in this phone's queue.
  bool _bound = false;

  /// The songs of [_rev], as the computer calls them.
  List<String> _paths = const [];
  int _from = 0;

  /// How many songs at the end of the own queue were too many to hand over.
  int _rest = 0;

  /// The last change of the queue made here, and when: until the computer
  /// has it, its reports are from before.
  int _edit = 0;
  DateTime? _editedAt;

  /// The queue known here, for the computer to send another one whole.
  String get queueRev => _unsure ? '' : _rev ?? '';

  /// A change made here never arrived: the computer's queue is asked for.
  bool _unsure = false;

  /// Whether the computer tells its queue at all: an older one doesn't.
  bool get tellsQueue => active && (_tells || _rev != null);
  bool _tells = false;

  /// The queue was changed here before the computer's was known.
  bool _early = false;

  /// Whether this phone's queue is the computer's, both ways.
  bool get mirrors => active && _rev != null;

  void _unbind() {
    _rev = _play = null;
    _at = _from = 0;
    _bound = false;
    _paths = const [];
    _editedAt = null;
    _early = _unsure = false;
  }

  static String _newKey() =>
      DateTime.now().microsecondsSinceEpoch.toRadixString(36);

  static Map<String, Object?>? _map(Object? v) =>
      v is Map ? v.cast<String, Object?>() : null;
  static List<Map<String, Object?>> _maps(Object? v) => [
    if (v is List)
      for (final m in v)
        if (m is Map) m.cast<String, Object?>(),
  ];

  /// Whether the page still plays for this phone, as [report] has it.
  bool _ours(Map<String, Object?> report) => switch (report['q']) {
    {'key': final Object? key} when _key != null => key == _key,
    _ => report['i'] is int,
  };

  /// Brings this phone's queue to where the computer's is. False when the
  /// [report] is from before the last handover: it says nothing.
  Future<bool> _follow(
    Map<String, Object?> answer,
    Map<String, Object?> report,
    bool Function() current,
  ) async {
    final q = _map(report['q']);
    final rev = q?['rev'], at = q?['at'];
    if (q == null || _key == null || rev is! String || at is! int) return true;
    _tells = true;
    if (q['key'] != _key) {
      _bound = false;
      final since = _handedAt;
      return since == null || _clock().difference(since) > _settles * 2;
    }
    _awaitingSelection = null;
    // On its way to this phone the queue stands still.
    if (player.movingTo.value != null && !_catchingUp) {
      _bound = rev == _rev && at == _at;
      return true;
    }
    final edited = _editedAt;
    final waits = edited != null && ((q['edit'] as num?) ?? 0) < _edit;
    if (waits && _rev != null) {
      _moveTo(at);
      if (_clock().difference(edited) < _settles) return true;
      _editedAt = null;
      _unsure = true;
    }
    if (rev != _rev || _unsure) {
      final queue = _map(answer['queue']);
      if (queue == null || queue['rev'] != rev) {
        _bound = false;
        return true;
      }
      if (_early && _rev == null && queue['handed'] == true) {
        // It has what was handed over; this phone's queue is ahead of it.
        _early = false;
        _rev = rev;
        _play = queue['play'];
        _from = (queue['from'] as num?)?.toInt() ?? 0;
        _at = at;
        // Where its song is by now: a change here may have moved it along.
        final rows = player.queue.entries, i = player.queue.currentIndex;
        final to = rows.indexWhere((r) => r.path == report['path'], i);
        player.followComputer(to < 0 ? i : to);
        _heardThere();
        queueEdited();
      } else {
        if (!await _takeQueue(queue, at, current)) return false;
        _editedAt = null;
        _unsure = false;
      }
    } else {
      _moveTo(at);
    }
    _bound = true;
    return true;
  }

  void _moveTo(int at) {
    final to = player.queue.currentIndex + at - _at;
    if (at == _at || to < 0 || to >= player.queue.length) return;
    _at = at;
    player.followComputer(to);
    _heardThere();
  }

  void _heardThere() {
    final ap = player.autoplay;
    ap?.heardThere(player.queue.current?.path ?? '');
    // Enough for a long while: a locked phone can't add more.
    ap?.prefillForBackground();
  }

  /// Takes over the computer's [queue], at its song [at]: this phone's own
  /// rows where it has them, looked up where it doesn't.
  Future<bool> _takeQueue(
    Map<String, Object?> queue,
    int at,
    bool Function() current,
  ) async {
    final told = _maps(queue['rows']);
    final from = (queue['from'] as num?)?.toInt() ?? 0;
    if (at < from || at - from >= told.length) return false;
    final ap = player.autoplay, b = ap?.back;
    final own = List.of(player.queue.entries);
    // Still what this phone handed over, or what was put on there before.
    final same = _play == null
        ? queue['handed'] == true
        : queue['play'] == _play;
    final base = _rev == null ? _start : player.queue.currentIndex - _at;
    final before = same ? own.take(math.max(0, base + from)).toList() : own;
    final mine = same ? own.skip(before.length).toList() : <QueueEntry>[];
    var rest = same && queue['cleared'] != true ? _rest : 0;
    final to = b == null || b.shuffled ? own : b.rows;
    rest = math.min(rest, to.length);
    final tail = to.sublist(to.length - rest);

    final pool = <String, List<QueueEntry>>{};
    for (final r in [...mine, ...?b?.rows, ...?ap?.left?.songs, ...before]) {
      (pool[r.path] ??= []).add(r);
    }
    final left = _map(queue['left']);
    final homeTold = _maps(queue['home']), leftTold = _maps(left?['songs']);
    final all = [...told, ...homeTold, ...leftTold];
    final found = await _lookUp([
      for (final m in all)
        if (!pool.containsKey(m['path'])) m,
    ]);
    if (!current() || !listEquals(own, player.queue.entries)) return false;
    final used = Set<QueueEntry>.identity();
    // The same song can be there twice: once of Auto-Play's, once the
    // listener's own.
    QueueEntry rowOf(Map<String, Object?> m, {bool? auto}) {
      final path = '${m['path']}';
      final have = pool[path] ??= [found[path] ?? _builtRow(m)];
      final free = have.where((r) => !used.contains(r));
      final r =
          free.where((r) => auto == null || r.autoplay == auto).firstOrNull ??
          free.firstOrNull ??
          QueueEntry(have.first.data);
      used.add(r);
      return r;
    }

    final on = queue['on'] as String?;
    final continues = (ap?.enabled ?? false) || on != null;
    QueueEntry tagged(int at0, Map<String, Object?> m) {
      final route = m['route'] == true;
      final own = !route && (on != null || m['own'] == true);
      final r = rowOf(
        m,
        auto: route
            ? true
            : own
            ? false
            : null,
      );
      if (route) {
        return r.autoplay
            ? r
            : QueueEntry(
                {...r.data}
                  ..remove(kQueued)
                  ..[kAutoplay] = true,
              );
      }
      // Auto-Play adds behind the listener's own.
      final mark = own && r.autoplay || !r.autoplay && continues && !r.queued;
      if (!mark || at0 < at) return r;
      return r.autoplay ? r.asQueued() : r.withTags({kQueued: true});
    }

    final rows = [for (final (k, m) in told.indexed) tagged(from + k, m)];
    final home = [for (final m in homeTold) rowOf(m)];
    final gone = [for (final m in leftTold) rowOf(m)];
    final kept = same ? before : const <QueueEntry>[];
    final away = on != null && b?.shuffled != true;
    final next = [...kept, ...rows, if (!away) ...tail];
    if (away) home.addAll(tail);
    final index = kept.length + at - from;
    final was = player.queue.current;
    final mineNow = [for (final r in own) r.path];
    final fresh = !same;
    player.followComputer(
      index,
      rows: listEquals(next, own) ? null : next,
      fresh: fresh,
    );
    final leftAt = (left?['at'] as num?)?.toInt();
    final atRow = leftAt == null ? -1 : kept.length + leftAt - from;
    ap?.follow(
      on: on,
      home: home,
      left: left == null || gone.isEmpty || atRow < 0 || atRow >= next.length
          ? null
          : RouteLeft(label: '${left['label']}', songs: gone, at: next[atRow]),
      fresh: fresh,
    );
    if (_editedAt != null &&
        !listEquals(mineNow, [for (final r in next) r.path])) {
      player.say('The queue changed on ${this.on} too. Try that again.');
    }
    final first = _rev == null;
    _rev = queue['rev'] as String;
    _play = queue['play'];
    _at = at;
    _from = from;
    _paths = [for (final m in told) '${m['path']}'];
    _start = kept.length - from;
    _rest = rest;
    unawaited(_saveHandover());
    if (first || !identical(player.queue.current, was)) _heardThere();
    return true;
  }

  /// This phone's songs for the reported [rows], by what they are called.
  Future<Map<String, QueueEntry>> _lookUp(
    List<Map<String, Object?>> rows,
  ) async {
    final out = <String, QueueEntry>{};
    if (rows.isEmpty) return out;
    try {
      final files = await songsAt?.call([
        for (final m in rows)
          if (streamedSong('${m['path']}') == null) '${m['path']}',
      ]);
      for (final m in rows) {
        final path = '${m['path']}', uid = m['uid'] ?? streamedSong(path);
        if (out.containsKey(path)) continue;
        final t =
            files?[path] ?? (uid is String ? await songOf?.call(uid) : null);
        if (t == null) continue;
        final row = QueueEntry.fromTrack(t);
        // Not on this phone: it comes from where it is.
        out[path] = t.path.isEmpty
            ? row.withTags({'path': streamPath('$uid')})
            : row;
      }
    } catch (e) {
      debugPrint('ComputerRemote: looking its songs up failed: $e');
    }
    return out;
  }

  static QueueEntry _builtRow(Map<String, Object?> m) {
    final uid = m['uid'], path = '${m['path']}';
    return QueueEntry({
      'path': uid is String && uid.isNotEmpty ? streamPath(uid) : path,
      'track_title': ?m['title'],
      'artist_name': ?m['artist'],
      'album_title': ?m['album'],
      if (m['dur'] case final num ms when ms > 0) 'duration': ms / 1000,
    });
  }

  /// Something in this phone's queue changed: what comes next there is now
  /// what comes next here. Several at once go as one.
  void queueEdited() {
    if (!active) return;
    if (_rev == null) {
      _early = true;
      return;
    }
    _edit = _after(_edit);
    _editedAt = _clock();
    final edit = _edit, session = _session;
    _sent = _sent.then((_) async {
      if (session != _session || edit != _edit || !mirrors) return;
      final l = link(), q = player.queue;
      if (l == null || l.uid != _uid || q.isEmpty) return;
      final rows = q.entries, i = q.currentIndex;
      final paths = [for (final r in rows.skip(i).take(most)) r.path];
      _rest = _tooMany(rows, i);
      try {
        await l.send({
          'op': 'requeue',
          'rev': _rev,
          'edit': edit,
          'at': _at,
          'paths': paths,
          'fork': ?_fork(rows, i, paths.length),
        });
      } catch (e) {
        // The computer's queue stands.
        if (session != _session) return;
        _editedAt = null;
        player.say(_say(e));
      }
    });
  }

  /// How many of the own queue's songs don't fit in a handover from [at].
  int _tooMany(List<QueueEntry> rows, int at) {
    final b = player.autoplay?.back;
    final n = b == null || b.shuffled
        ? rows.length - at
        : b.rows.where((r) => !b.heard.contains(r.path)).length;
    return math.max(0, n - most);
  }

  /// Whether [paths] is what the computer plays from its song on, as this
  /// phone's queue has it.
  bool holds(List<String> paths) =>
      mirrors &&
      _bound &&
      listEquals(paths, _paths.skip(_at - _from).take(paths.length).toList());

  bool _catchingUp = false;

  /// The queue as it is there, before it comes here.
  Future<void> catchUp() async {
    if (!active) return;
    _catchingUp = true;
    try {
      await _sent;
      await _tick(force: true);
    } finally {
      _catchingUp = false;
    }
  }

  /// Nothing of what was handed over can play there: it plays on here.
  void _refused() {
    final playing = now?['playing'] == true, name = on;
    acceptedPhoneOutput();
    player.say('None of these songs can play on $name.');
    if (playing) player.play();
  }

  /// What the computer says of its streaming quality: null from one that
  /// takes no pick from a phone (before 5.3), else whether one holds.
  bool? _picks;

  /// Whether the quality there can be picked from here.
  bool get canPick => active && !_verifyingHandover && _picks != null;

  /// A streaming quality was picked for the computer, and its song streams
  /// in it.
  bool get picked =>
      canPick &&
      _picks == true &&
      now?['from'] == 'phone' &&
      now?['chosen'] != true;

  void _hearPicks(Map<String, Object?> s) => _picks = switch (s['choices']) {
    {'yours': final bool yours} => yours,
    _ => null,
  };

  /// What the computer's song can play in. Null, said on the screen, when
  /// the computer didn't answer.
  Future<ComputerChoices?> choices() async {
    final l = link();
    if (!active || l == null || l.uid != _uid) {
      player.say('Waiting for ${on ?? 'the computer'} to reconnect');
      return null;
    }
    try {
      return _readChoices(await l.choices());
    } catch (e) {
      player.say(_say(e));
      return null;
    }
  }

  static ComputerChoices _readChoices(Map<String, Object?> r) {
    String text(Object? v) => v is String ? v : '';
    return (
      copies: [
        for (final c in r['copies'] as List? ?? const [])
          if (c is Map)
            (
              loc: text(c['loc']),
              path: text(c['path']),
              title: text(c['title']),
              size: (c['size'] as num?)?.toInt(),
              device: text(c['device_name']),
              here: c['here'] == true,
              phone: c['kind'] == 'phone',
              chosen: c['chosen'] == true,
              why: c['why'] as String?,
            ),
      ],
      quality: QualityMenuJson.read(r['quality']),
    );
  }

  /// Picks the streaming quality on the computer, for the songs that follow
  /// too; null lets its app choose again. The song plays on meanwhile.
  Future<void> pickQuality(FormatProfile? f) =>
      cmd('quality', {'quality': f?.wire});

  /// Plays the computer's song from [c], for this play only.
  Future<void> pickCopy(ComputerCopy c) =>
      cmd('copy', {'loc': c.loc, 'path': c.path});

  /// What the computer plays, without where in the song it is.
  Map<String, Object?>? get _song => switch (_now0) {
    final n? => {...n}..remove('pos'),
    null => null,
  };

  /// Whether two reports say the same, down to what they hold.
  static bool _same(Object? a, Object? b) => switch ((a, b)) {
    (final Map<Object?, Object?> x, final Map<Object?, Object?> y) =>
      x.length == y.length &&
          x.keys.every((k) => y.containsKey(k) && _same(x[k], y[k])),
    (final List<Object?> x, final List<Object?> y) =>
      x.length == y.length &&
          [
            for (var i = 0; i < x.length; i++) _same(x[i], y[i]),
          ].every((s) => s),
    _ => a == b,
  };

  /// [_state] and [_song] when the listeners were last told.
  (Object, Map<String, Object?>?)? _told;

  @override
  void notifyListeners() {
    _told = (_state, _song);
    super.notifyListeners();
    _time.tell();
    _findCovers();
  }

  /// The song whose cover was last looked up, and the one after it.
  String? _coversOf;

  /// This phone finds covers as it plays songs. The computer's it has to be
  /// asked for, with the next one so that it is there in time.
  void _findCovers() {
    if (!active) return;
    final at = now == null ? player.queue.currentIndex : currentQueueIndex;
    final rows = [
      if (at == null)
        ?reportedRow
      else if (at >= 0)
        ...player.queue.entries.skip(at).take(2),
    ];
    final of = rows.map((row) => row.src).join('\n');
    if (rows.isEmpty || of == _coversOf) return;
    _coversOf = of;
    for (final row in rows) {
      if (player.backend.artFor(row.src) != null) continue;
      unawaited(
        player.backend.findArt(row).then((_) {
          if (_coversOf != of || !active) return;
          if (player.backend.artFor(row.src) != null) notifyListeners();
        }),
      );
    }
  }

  /// The song the computer plays as a row of this phone's, to look up its
  /// cover and words by: also one that isn't in the phone's queue (picked on
  /// the computer). The computer's own files mean nothing here, so those go
  /// by the song's uid.
  QueueEntry? get reportedRow {
    final n = active ? now : null;
    final path = n?['path'], uid = n?['uid'];
    if (n == null || path is! String || path.isEmpty) return null;
    final of = (path, uid, n['title'], n['artist'], n['album']);
    if (_reportedOf == of) return _reportedRow;
    _reportedOf = of;
    return _reportedRow = QueueEntry({
      'path': uid is String && uid.isNotEmpty && !File(path).existsSync()
          ? streamPath(uid)
          : path,
      'track_title': ?n['title'],
      'artist_name': ?n['artist'],
      'album_title': ?n['album'],
    });
  }

  Object? _reportedOf;
  QueueEntry? _reportedRow;

  void _invalidateReads() {
    _read++;
    _reading = false;
  }

  void _newSession() {
    _session++;
    _invalidateReads();
    _poll?.cancel();
    _poll = null;
    _lostSince = null;
    _unbind();
  }

  void _pollWhenVisible() {
    _poll?.cancel();
    if (_foreground && active) {
      _poll = Timer.periodic(every, (_) => unawaited(_tick()));
    }
  }

  /// While the phone is locked, the Mac owns playback. Time spent locked
  /// doesn't count as a series of missed replies from its player.
  void setForeground(bool visible) {
    if (_foreground == visible) return;
    _foreground = visible;
    _invalidateReads();
    _poll?.cancel();
    _poll = null;
    _lostSince = null;
    if (visible) {
      _pollWhenVisible();
      unawaited(linkChanged());
    }
  }

  /// A new transport can reach the same paired Mac after unlock.
  Future<void> linkChanged() async {
    _invalidateReads();
    if (!_foreground) {
      if (active && link()?.uid != _uid) _lost(closed: false);
      return;
    }
    if (active) {
      await _tick();
    } else {
      await resume();
    }
  }

  /// Asks the connected Companion whether its page is open.
  Future<void> refresh() async {
    if (!_foreground) return;
    if (active) return _tick(force: true);
    final l = link();
    if (l == null) {
      open = null;
      return;
    }
    final read = ++_read;
    try {
      final s = await l.state();
      if (read != _read || link()?.uid != l.uid) return;
      open = s['open'] == true;
      _restore(l, s);
    } catch (_) {
      if (read == _read) open = null;
    }
  }

  /// Restores a handover after process restart or reconnect.
  Future<void> resume() async {
    final h = prefs?[key];
    if (active || !_foreground || h is! Map) return;
    // After iOS reclaimed the process, discovery can take longer than
    // rebuilding the controls. Restore the destination before accepting taps.
    if (h['uid'] case final String uid when uid.isNotEmpty) {
      final l = link();
      if (l != null && l.uid != uid) return;
      _adopt(h, uid, l?.name ?? '${h['on'] ?? 'computer'}', null);
      await _tick(force: true);
      return;
    }
    await refresh();
  }

  void _restore(ComputerPlayerLink l, Map<String, Object?> s) {
    final h = prefs?[key];
    if (h is! Map || active) return;
    // Older builds saved only the display name.
    if (h['uid'] != null ? l.uid != h['uid'] : l.name != h['on']) return;
    final n = _now(s);
    if (s['open'] != true || n == null) return;
    _hearPicks(s);
    _adopt(h, l.uid, l.name, n);
    if (!_ours(n)) _forget();
  }

  void _adopt(
    Map<Object?, Object?> h,
    String uid,
    String name,
    Map<String, Object?>? n,
  ) {
    final next = h['nextOnPhone'];
    _phoneNext = [
      if (next is List)
        for (final row in next)
          if (row is Map && row['path'] is String)
            QueueEntry(row.cast<String, Object?>()),
    ];
    _newSession();
    on = name;
    _uid = uid;
    _reconnecting = n == null;
    _verifyingHandover = n == null;
    _start = (h['start'] as num?)?.toInt() ?? 0;
    _rest = (h['rest'] as num?)?.toInt() ?? 0;
    _key = h['key'] as String?;
    open = n == null ? null : true;
    now = n;
    _pollWhenVisible();
    notifyListeners();
  }

  static Map<String, Object?>? _now(Map<String, Object?> s) =>
      s['now'] is Map ? (s['now'] as Map).cast<String, Object?>() : null;

  /// Hands the queue over from the playing song: same second, same
  /// play or pause. Returns what went wrong, or null.
  Future<String?> handOver({bool Function()? cancelled}) =>
      player.moveOutput<String?>(
        'Playback is already moving',
        (current) async {
          final l = link();
          if (l == null) return 'Not connected to a computer';
          final q = player.queue;
          final i = q.currentIndex;
          if (q.isEmpty || i < 0 || i >= q.length) {
            return 'Nothing to hand over';
          }
          final song = q.entries[i];
          // Shuffled, in the order it plays in: that is what comes next there.
          final order = player.shuffleIndices;
          final shuffled = q.shuffle && order.length == q.length;
          final rows = [
            if (shuffled) ...[
              for (final k in order) q.entries[k],
            ] else
              ...q.entries,
          ];
          final at = shuffled ? order.indexOf(i) : i;
          final paths = [for (final e in rows.skip(at).take(most)) e.path];
          if (paths.any((path) => path.isEmpty || path == 'song:')) {
            return 'A song in the queue is missing. Sync it first.';
          }
          final pos = player.livePosition;
          final wasPlaying = player.playing;
          final session = _session, key = _newKey();
          try {
            await l.send({
              'op': 'play_paths',
              'key': key,
              'paths': paths,
              'start': 0,
              'at': pos.inMilliseconds / 1000,
              'paused': !wasPlaying,
              'from': phoneName,
              'fork': ?_fork(rows, at, paths.length),
            });
          } catch (e) {
            return _say(e);
          }
          // A v1 delivery acknowledgement cannot safely be undone with a blind
          // stop. A newer command might already own the computer.
          if (session != _session ||
              link()?.uid != l.uid ||
              !current() ||
              cancelled?.call() == true) {
            unawaited(_takeBack(l, key));
            return 'Check playback on ${l.name}';
          }
          _newSession();
          _uid = l.uid;
          _picks = null;
          if (wasPlaying) player.pause();
          _reconnecting = false;
          _verifyingHandover = false;
          _key = key;
          _handedAt = _clock();
          _rest = _tooMany(rows, at);
          _start = at;
          on = l.name;
          open = true;
          _lostSince = null;
          if (shuffled) player.followComputer(at, rows: rows);
          unawaited(_saveHandover());
          now = {
            'path': song.path,
            'title': song.title,
            'artist': song.artist,
            'album': song.album,
            'pos': pos.inMilliseconds,
            'dur': player.duration.inMilliseconds,
            'playing': wasPlaying,
            'i': 0,
          };
          _pollWhenVisible();
          notifyListeners();
          return null;
        },
        toComputer: true,
        before: player.settling ? _tapFirst : null,
      );

  /// A song just tapped is the one to hand over. One that takes long, as over
  /// a slow network, isn't waited for.
  Future<void> _tapFirst() =>
      player.settled.timeout(const Duration(seconds: 2), onTimeout: () {});

  /// The handover [key] came too late: this phone went on with something
  /// else. Only a computer that says it has that one is told to stop it, by
  /// its key: a newer one there is left alone.
  static Future<void> _takeBack(ComputerPlayerLink l, String key) async {
    try {
      for (var k = 0; k < 6; k++) {
        final q = _map(_now(await l.state())?['q']);
        if (q?['key'] == key) return await l.send({'op': 'stop', 'key': key});
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    } catch (_) {}
  }

  /// The way back to the own queue and the route left last, so the computer's
  /// road shows them too. An older one ignores it. `route`: which of the
  /// [count] songs sent from [at] on belong to the route. Null when there is
  /// nothing to tell, or the way back is the shuffled library, which only
  /// this phone can shuffle again.
  Map<String, Object?>? _fork(List<QueueEntry> q, int at, int count) {
    final ap = player.autoplay;
    final b = ap?.back, left = ap?.left;
    if ((b == null && left == null) || b?.shuffled == true) return null;
    List<String> paths(Iterable<QueueEntry> rows) => [
      for (final r in rows.take(most))
        if (r.path.isNotEmpty && r.path != 'song:') r.path,
    ];
    return {
      if (b != null) ...{
        'on': b.label,
        'home': paths(b.rows.where((r) => !b.heard.contains(r.path))),
        'route': [
          for (var k = 1; k < count; k++)
            if (q[at + k].autoplay) k,
        ],
      },
      if (left != null)
        'left': {'label': left.label, 'songs': paths(left.songs)},
    };
  }

  static String _say(Object e) =>
      e is ComputerPlayerRefused ? e.message : 'The computer didn\'t answer';

  Future<void> _tick({bool force = false, bool system = false}) async {
    if (!active || (!_foreground && !system) || (_reading && !force)) return;
    final l = link();
    if (l == null || l.uid != _uid) return _lost(closed: false);
    final read = ++_read;
    _reading = true;
    try {
      final s = await l.state();
      if (read != _read || link()?.uid != l.uid) return;
      if (s['open'] != true) return _lost(closed: _foreground);
      final reported = _now(s);
      // The page briefly has no row while resolving a selection. Keep
      // metadata for the usual grace interval, without inventing a song.
      if (reported == null) {
        if (_key != null && _map(s['refused'])?['key'] == _key) {
          return _refused();
        }
        return _lost(closed: _foreground);
      }
      if (_verifyingHandover) {
        if (!_ours(reported)) return _forget();
        _verifyingHandover = false;
      }
      _reconnecting = false;
      _lostSince = null;
      open = true;
      _hearPicks(s);
      bool current() => read == _read && active && link()?.uid == l.uid;
      final fits = await _follow(s, reported, current);
      if (!current()) return;
      if (fits && _acceptSelectionReport(reported)) {
        now = _afterCommand(reported);
      }
      final told = _told;
      if (told != null && told.$1 == _state && _same(told.$2, _song)) {
        _time.tell();
      } else {
        notifyListeners();
      }
    } catch (_) {
      if (read == _read) _lost(closed: false);
    } finally {
      if (read == _read) _reading = false;
    }
  }

  /// Keep the selected output across a lost network. Consecutive replies
  /// confirming that the Mac page closed can end the handover.
  void _lost({required bool closed}) {
    if (closed) {
      final t = _clock();
      final since = _lostSince ??= t;
      if (t.difference(since) >=
          (_verifyingHandover ? _unconfirmedGrace : grace)) {
        _forget();
        return;
      }
    } else {
      _lostSince = null;
    }
    if (!_reconnecting) {
      _reconnecting = true;
      notifyListeners();
    }
  }

  // Temporarily route system audio locally while the decoder starts. The
  // remote selection remains intact if iOS refuses activation.
  bool _activatingPhone = false;
  bool get activatingPhone => _activatingPhone;
  void activatePhone(bool value) {
    if (_activatingPhone == value) return;
    _activatingPhone = value;
    notifyListeners();
  }

  /// The Companion requested local playback. It will stop its own player
  /// after the acknowledgement. Do not send a second stop back over the link.
  void acceptedPhoneOutput() {
    _newSession();
    _uid = null;
    on = null;
    now = null;
    _reconnecting = false;
    _verifyingHandover = false;
    _awaitingSelection = null;
    _activatingPhone = false;
    unawaited(prefs?.set(key, null));
    notifyListeners();
    _applyPhoneNext();
  }

  void _forget() {
    // Play goes on here from where it was there.
    if (mirrors) player.position.value = livePosition;
    _newSession();
    _uid = null;
    on = null;
    open = false;
    _verifyingHandover = false;
    _applyPhoneNext();
    unawaited(prefs?.set(key, null));
    notifyListeners();
  }

  /// Works the computer's player: toggle, next, previous, seek (`ms`).
  Future<void> cmd(String op, [Map<String, Object?> extra = const {}]) =>
      _command(op, extra, system: false);

  /// Only an explicit system media action may send while the UI is hidden.
  /// Never resume a saved handover or take over another device from here.
  Future<void> systemCommand(String op, {int? ms}) async {
    if (_verifyingHandover ||
        !const {
          'previous',
          'next',
          'pause',
          'play',
          'toggle',
          'seek',
        }.contains(op)) {
      return;
    }
    if (op == 'seek' && (ms == null || ms < 0)) return;
    await _command(op, {if (op == 'seek') 'ms': ms}, system: true);
  }

  Future<void> _command(
    String op,
    Map<String, Object?> extra, {
    required bool system,
  }) async {
    if (!active || (!_foreground && !system)) return;
    final session = _session;
    final target = _uid;
    // Preserve tap order across separate HTTP requests. A slow state poll
    // must never hold up a command or repaint an older track afterwards.
    final sent = _sent = _sent.then((_) async {
      if (session != _session) return;
      if (_verifyingHandover) {
        if (op == 'toggle') {
          if (!await _confirmed()) return player.toggle();
          if (session != _session) return;
        } else if (link() != null) {
          await _tick(force: true);
          if (session != _session || _verifyingHandover) return;
        }
      }
      final l = link();
      if (l == null || l.uid != target) {
        player.say('Waiting for $on to reconnect');
        _lost(closed: false);
        return;
      }
      _invalidateReads();
      _asked = null;
      final n = now, nr = _nr = _after(_nr);
      // Shown at once, not after the computer's next report.
      if (n != null && op == 'toggle') {
        now = {
          ...n,
          'pos': livePosition.inMilliseconds,
          'playing': n['playing'] != true,
        };
        notifyListeners();
      } else if (n != null && op == 'seek' && extra['ms'] is num) {
        now = {...n, 'pos': extra['ms']};
        notifyListeners();
      }
      try {
        await l.send({'op': op, ...extra, 'nr': nr});
        if (session == _session && n != null) {
          _asked = switch (op) {
            'toggle' => (
              at: _clock(),
              nr: nr,
              of: n,
              playing: now?['playing'],
              ms: null,
            ),
            'seek' => (
              at: _clock(),
              nr: nr,
              of: n,
              playing: null,
              ms: (extra['ms'] as num?)?.round(),
            ),
            _ => null,
          };
        }
      } catch (e) {
        if (session == _session) {
          if (op == 'toggle' || op == 'seek') now = n;
          player.say(_say(e));
          notifyListeners();
        }
      }
    });
    await sent;
    if (session == _session && identical(sent, _sent)) {
      await _tick(force: true, system: system);
    }
  }

  /// The seek or pause sent last. The computer takes a command before its
  /// page has carried it out, so its next report can still be from before,
  /// and the time or the button would jump back. The page says which number
  /// it carried out last (`did`); an older one doesn't, and gets [_settles].
  ({DateTime at, int nr, Map<String, Object?> of, Object? playing, int? ms})?
  _asked;
  int _nr = 0;

  /// The number after [last], also after a restart of the app.
  int _after(int last) => math.max(last + 1, _clock().millisecondsSinceEpoch);
  static const _settles = Duration(seconds: 3);

  /// [report], with what was just asked for in place of what was before it.
  Map<String, Object?> _afterCommand(Map<String, Object?> report) {
    final asked = _asked;
    if (asked == null) return report;
    final since = _clock().difference(asked.at);
    final same = const [
      'path',
      'i',
      'title',
    ].every((k) => report[k] == asked.of[k]);
    final done = (_map(report['q'])?['did'] as num? ?? 0) >= asked.nr;
    if (!same || done || since > _settles) {
      _asked = null;
      return report;
    }
    if (asked.ms case final to?) {
      final pos = (report['pos'] as num?)?.round() ?? 0;
      final least = to - 1500, most = to + since.inMilliseconds + 1500;
      if (pos < least || pos > most) {
        return {...report, 'pos': livePosition.inMilliseconds};
      }
    } else if (report['playing'] != asked.playing) {
      return {
        ...report,
        'playing': asked.playing,
        'pos': livePosition.inMilliseconds,
      };
    }
    _asked = null;
    return report;
  }

  // Listener requests for this phone while the Mac has the queue. Insert
  // them after the actual returning row, even if the Mac advances first.
  List<QueueEntry> _phoneNext = [];

  void queueNextOnPhone(QueueEntry row) {
    _phoneNext.insert(0, row.asQueued());
    unawaited(_saveHandover());
  }

  Future<void> _saveHandover() async {
    await prefs?.set(key, {
      'on': on,
      'uid': _uid,
      'start': _start,
      'key': ?_key,
      if (_rest > 0) 'rest': _rest,
      if (_phoneNext.isNotEmpty)
        'nextOnPhone': [for (final row in _phoneNext) row.data],
    });
  }

  void _applyPhoneNext() {
    if (_phoneNext.isEmpty) return;
    final rows = _phoneNext;
    _phoneNext = [];
    if (player.queue.isEmpty) {
      unawaited(player.keepComputerQueue(rows, 0));
    } else {
      player.insertAfter(rows);
    }
  }

  /// The phone queue row that the computer reports, including duplicate
  /// tracks. A locally edited queue may no longer contain that row.
  int? get currentQueueIndex => !active
      ? null
      : now?['q'] is Map && _key != null
      ? (_bound ? player.queue.currentIndex : null)
      : _indexOfReport(now);

  int? _indexOfReport(Map<String, Object?>? report) {
    final i = report?['i'];
    if (i is! int || i < 0) return null;
    final index = _start + i;
    if (index < 0 || index >= player.queue.length) return null;
    final path = report?['path'];
    if (path is String && path != player.queue.entries[index].path) return null;
    return index;
  }

  // The HTTP request is acknowledged before the browser finishes resolving
  // the songs. Its previous player report can still be in the server cache.
  ({int session, DateTime at, Map<String, Object?>? previous})?
  _awaitingSelection;

  bool _acceptSelectionReport(Map<String, Object?>? report) {
    final pending = _awaitingSelection;
    if (pending == null || pending.session != _session) return true;
    final elapsed = _clock().difference(pending.at);
    if (elapsed < const Duration(seconds: 5)) {
      final index = _indexOfReport(report);
      if (index == null) return false;
      // Replaying the same row also resets its clock. The last cached
      // position for its previous play may still be many seconds ahead.
      final previous = pending.previous;
      if (report?['path'] != null &&
          report?['path'] == previous?['path'] &&
          report?['i'] == previous?['i'] &&
          (previous?['pos'] as num? ?? 0) > 1500 &&
          (report?['pos'] as num? ?? 0) > elapsed.inMilliseconds + 1500) {
        return false;
      }
    }
    _awaitingSelection = null;
    return true;
  }

  /// For a press that must play something: whether the computer still has
  /// the handover from before a restart. When it says no, or can't be asked,
  /// the handover is over and the press is this phone's.
  Future<bool> _confirmed() async {
    final session = _session, name = on;
    if (link() != null) {
      await _tick(force: true).timeout(_unconfirmedGrace, onTimeout: () {});
    }
    if (session != _session) return active;
    if (!_verifyingHandover) return true;
    final asked = _lostSince != null; // it said that nothing plays there
    _forget();
    if (!asked) player.say('$name didn’t answer: playing here');
    return false;
  }

  /// Play a new selection on the same Companion. Save the matching phone
  /// queue only once the command has been accepted by that Companion.
  /// False when nothing plays there after all: then it is for this phone.
  Future<bool> select(List<QueueEntry> rows, int start) async {
    if (!active) return false;
    if (!_foreground || start < 0 || start >= rows.length) return true;
    final session = _session, target = _uid;
    var here = false;
    final sent = _sent = _sent.then((_) async {
      if (session != _session) {
        here = !active;
        return;
      }
      if (_verifyingHandover) {
        here = !await _confirmed();
        if (here || session != _session) return;
      }
      final l = link();
      if (l == null || l.uid != target) {
        player.say('Waiting for $on to reconnect');
        _lost(closed: false);
        return;
      }
      final first = rows[start], key = _newKey();
      // A song of the queue leaves the way back as it is; anything else is
      // another queue.
      final same = listEquals(rows, player.queue.entries);
      if (!same) player.autoplay?.follow(fresh: true, from: first.path);
      final count = math.min(most, rows.length - start);
      _invalidateReads();
      try {
        await l.send({
          'op': 'play_paths',
          'key': key,
          'replaceHandover': true,
          'paths': [for (final row in rows.skip(start).take(most)) row.path],
          'start': 0,
          'at': 0,
          'paused': false,
          'from': phoneName,
          if (same) 'fork': ?_fork(rows, start, count),
        });
      } catch (e) {
        if (session == _session) player.say(_say(e));
        return;
      }
      if (session != _session || link()?.uid != target) return;
      _invalidateReads();
      _unbind();
      _key = key;
      _handedAt = _clock();
      _rest = _tooMany(rows, start);
      _start = start;
      _awaitingSelection = (session: session, at: _clock(), previous: now);
      now = {
        'path': first.path,
        'title': first.title,
        'artist': first.artist,
        'album': first.album,
        'pos': 0,
        'dur': (first.duration * 1000).round(),
        'playing': true,
        'i': 0,
      };
      try {
        await Future.wait([
          player.keepComputerQueue(rows, start),
          _saveHandover(),
        ]);
      } catch (_) {
        if (session == _session) {
          player.say('Couldn’t save the queue on this phone');
        }
      }
      if (session == _session) notifyListeners();
    });
    await sent;
    if (session == _session && identical(sent, _sent)) await _tick(force: true);
    return !here;
  }

  // Follow command identity and selection, not ticking position updates.
  bool Function() selectionGuard() {
    final session = _session, sent = _sent, uid = link()?.uid;
    Object? place() => (now?['i'], _map(now?['q'])?['at']);
    final path = now?['path'], index = place(), playing = now?['playing'];
    return () =>
        session == _session &&
        identical(sent, _sent) &&
        uid == link()?.uid &&
        path == now?['path'] &&
        index == place() &&
        playing == now?['playing'];
  }

  /// The computer can't be reached or its page closed: this phone still
  /// takes over, from the last song and second it heard of. The stop is
  /// best effort, inside the lease so it can't reach a newer handover.
  Future<bool> _leaveUnreachable(int session) async {
    final sent = _sent, target = _uid, name = on ?? 'The computer';
    final index = currentQueueIndex;
    final last = now;
    var ok = true;
    if (index == null) {
      acceptedPhoneOutput(); // nothing known to play: only let go of it
    } else {
      final row = player.queue.entries[index];
      final uid = streamedSong(row.path);
      if (uid != null) {
        final allow = allowReturnStream;
        if (allow == null || !await allow(uid, row.title)) return false;
      }
      ok = await player.takeFromComputer(
        List.of(player.queue.entries),
        Duration(milliseconds: (last?['pos'] as num?)?.round() ?? 0),
        start: index,
        paused: last?['playing'] != true,
        returningFrom: this,
        cancelled: () => session != _session || !identical(sent, _sent),
      );
    }
    if (!ok) {
      if (session == _session) player.say('Couldn’t start playing here');
      return false;
    }
    var stopped = false;
    final l = link();
    if (l != null && l.uid == target) {
      try {
        await l.send({'op': 'stop'}).timeout(const Duration(seconds: 3));
        stopped = true;
      } catch (_) {}
    }
    if (!stopped) {
      player.say('$name didn’t answer: it may still be playing there');
    }
    return true;
  }

  /// Back to this phone: it stops there, and plays here from the song and
  /// second it reached (playing or paused as it was there).
  Future<void> bringBack() async {
    await player.moveOutput<bool>(false, before: catchUp, (current) async {
      final session = _session, l = link();
      if (!active) return false;
      if (reconnecting || l == null || l.uid != _uid) {
        return _leaveUnreachable(session);
      }
      final unchanged = selectionGuard();
      final index = currentQueueIndex;
      if (index == null) {
        player.say('The song on the computer changed. Move it from there.');
        return false;
      }
      final row = player.queue.entries[index];
      final uid = streamedSong(row.path);
      if (uid != null) {
        final allow = allowReturnStream;
        if (allow == null || !await allow(uid, row.title)) return false;
      }
      if (!current() || !unchanged()) return false;
      final ok = await player.takeFromComputer(
        List.of(player.queue.entries),
        Duration(milliseconds: (now?['pos'] as num?)?.round() ?? 0),
        start: index,
        paused: now?['playing'] != true,
        returningFrom: this,
        cancelled: () => !unchanged(),
        stopRemote: () => l.send({'op': 'stop'}),
      );
      if (!ok && session == _session) player.say('Check playback on ${l.name}');
      return ok;
    });
  }

  @override
  void dispose() {
    _foreground = false;
    _coversOf = null;
    _newSession();
    super.dispose();
  }
}

class _Beat extends ChangeNotifier {
  void tell() => notifyListeners();
}
