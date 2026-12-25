import 'dart:async';

import 'art.dart';
import 'artists.dart';
import 'engine.dart';
import 'fill.dart';
import 'judge.dart';
import 'sources.dart';

/// One song as it is looked up: where each source is with it ([OnStep]), and
/// in the end what came of it.
class SongLook {
  SongLook(this.song);
  final SongQuery song;
  final steps = <String, String>{};

  /// `found`, `known` (which song it is, but nothing people see was missing
  /// or found), `unknown` (nobody has it), `later` (a source was away) or ''
  /// while it is looked up.
  String result = '';

  /// What was filled in: the fields people see with their values, and
  /// `cover`, `picture` and `artist` (its genres or country) as true.
  Map<String, Object> got = const {};

  /// Fields that wait for a person ([factOffers]).
  List<String> unsure = const [];

  Map<String, Object?> toJson() => {
    'song': song.id,
    'title': song.title,
    'artist': song.artist,
    'album': song.album,
    'steps': steps,
    if (result.isNotEmpty) 'result': result,
    if (got.isNotEmpty) 'got': got,
    if (unsure.isNotEmpty) 'unsure': unsure,
  };
}

/// The background pass (5.3): looks up the songs that lack something, one
/// after the other, and has the answers applied. The database is reached
/// through [next] and [apply] only (the phone's is in another isolate).
class FactFiller {
  FactFiller({
    required this.next,
    required this.apply,
    required this.matcher,
    required this.allowed,
    this.review,
    this.onEnd,
    this.onChange,
    this.onLive,
    this.before,
    this.lend,
    this.art,
    this.pause = const Duration(minutes: 2),
    this.look = const Duration(minutes: 15),
  });

  /// The next songs to look up, at most `limit` ([songsToFill]).
  final Future<List<SongQuery>> Function(int limit) next;

  /// Applies one answer ([applyFill]).
  final Future<int> Function(FillPlan plan) apply;
  final SongMatcher Function() matcher;

  /// Done first in every pass, whether or not looking up is allowed: the
  /// files' own covers ([CoverKeeper.run]).
  final Future<void> Function()? before;

  /// Has joint names take what their lead has ([lendToJoint]): before anything
  /// is looked up, and after a pass that brought something.
  final Future<int> Function()? lend;

  /// Fetches the pictures the matcher finds; without it none are.
  final ArtWeb Function()? art;

  /// Whether it may work now (switched on, the app in sight, nobody else
  /// doing it). Asked before every song.
  final Future<bool> Function() allowed;

  /// Whether to stop here until someone has looked at what the first songs
  /// brought ([firstLook]). Asked before every song.
  final Future<bool> Function()? review;

  /// A pass ended, however it did: what it changed can be told now.
  final void Function()? onEnd;

  /// The state below changed.
  final void Function()? onChange;

  /// [looking] or [last] changed: often, several times a song.
  final void Function()? onLive;

  /// The songs being looked up, the next to finish first, and the last ones
  /// finished, newest first.
  final looking = <SongLook>[], last = <SongLook>[];
  static const keepLast = 6;

  /// [looking] and [last] for a page or a phone, with [done] to tell when
  /// there is more to read.
  Map<String, Object?> live() => {
    'done': done,
    'looking': [for (final l in looking) l.toJson()],
    'last': [for (final l in last) l.toJson()],
  };

  void _step(SongQuery q, String source, String step) {
    if (_off) return;
    var l = looking.where((l) => l.song.id == q.id).firstOrNull;
    if (l == null) looking.add(l = SongLook(q));
    l.steps[source] = step;
    onLive?.call();
  }

  /// The song [q] is done with; [came] says what of it.
  void _finished(SongQuery q, void Function(SongLook l)? came) {
    final i = looking.indexWhere((l) => l.song.id == q.id);
    final l = i < 0 ? SongLook(q) : looking.removeAt(i);
    if (came != null) {
      came(l);
      last.insert(0, l);
      if (last.length > keepLast) last.removeLast();
    }
    onLive?.call();
  }

  /// What [plan] came to; [n] is what [apply] says was filled in.
  static void _came(SongLook l, FillPlan plan, int n) {
    final got = <String, Object>{
      for (final e in plan.fills.entries)
        if (kShownFields.contains(e.key)) e.key: e.value,
      for (final a in plan.art)
        if (a.picture != null)
          a.uid == l.song.coverFor ? 'cover' : 'picture': true,
      if (plan.artist?.facts != null) 'artist': true,
    };
    final ids = plan.fills.keys.where((f) => !kShownFields.contains(f)).length;
    // Something wasn't used after all: said without saying what.
    final all = n == got.length + ids;
    l.got = all ? got : const {};
    l.result = n > ids
        ? 'found'
        : plan.verdict == Verdict.later
        ? 'later'
        : plan.verdict == Verdict.unknown
        ? 'unknown'
        : 'known';
    l.unsure = [
      for (final f in plan.offers.keys)
        if (!plan.fills.containsKey(f)) f,
    ];
  }

  /// How long to wait when the sources can't be reached; doubled each time,
  /// up to half an hour.
  final Duration pause;

  /// How often to look for new songs once done.
  final Duration look;

  /// `idle`, `working`, `waiting` (the sources are busy or out of reach) or
  /// `review` (waits for someone to look at the first results).
  String state = 'idle';

  /// This session: songs looked up; songs filled in and joint names lent to.
  int done = 0, filled = 0;
  String? now;

  Timer? _timer;
  bool _running = false, _again = false, _closed = false;
  int _pauses = 0;

  /// So many songs in a row that a source couldn't answer for: stop asking
  /// for a while.
  static const tooMany = 4;

  /// A pass is under way: what it changes is told to other devices once it
  /// ends ([onEnd]), not song by song.
  bool get busy => _running;

  /// Works through what is due, after [delay], then looks again every [look].
  void schedule([Duration delay = Duration.zero]) {
    if (_closed) return;
    if (_running) {
      _again = true;
      return;
    }
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(run()));
  }

  /// It was switched off: what is being asked is dropped at once, and the
  /// answers on their way with it.
  void stop() {
    _stopped = true;
    _asking?.close();
    _fetching?.close();
    if (looking.isEmpty) return;
    looking.clear();
    if (!_closed) onLive?.call();
  }

  bool _stopped = false;
  SongMatcher? _asking;
  ArtWeb? _fetching;

  void _say(String s, [String? song]) {
    if (_closed || (state == s && now == song)) return;
    state = s;
    now = song;
    onChange?.call();
  }

  /// One pass. Never throws.
  Future<void> run() async {
    if (_running || _closed) return;
    _timer?.cancel();
    _running = true;
    _again = _stopped = false;
    var wait = look;
    try {
      final before = filled;
      final end = await _pass();
      if (filled > before && !_off && await allowed()) await _lend();
      if (end == 'waiting') {
        wait = pause * (1 << _pauses.clamp(0, 4));
        if (wait > const Duration(minutes: 30)) {
          wait = const Duration(minutes: 30);
        }
        _pauses++;
      } else {
        _pauses = 0;
      }
      _say(end);
    } catch (_) {
      _say('idle'); // the library closed; looked at again later
    } finally {
      _running = false;
      if (!_closed) onEnd?.call();
      schedule(_again ? Duration.zero : wait);
    }
  }

  Future<void> _lend() async {
    final n = await lend?.call() ?? 0;
    if (n == 0) return;
    filled += n;
    if (!_closed) onChange?.call();
  }

  bool get _off => _closed || _stopped;

  /// The [state] it ends in.
  Future<String> _pass() async {
    await before?.call();
    if (_off || !await allowed()) return 'idle';
    if (await review?.call() ?? false) return 'review';
    await _lend();
    final tried = <int>{};
    // Albums and artists settled in this pass: their other songs in the same
    // batch still ask.
    final settled = <String>{};
    SongMatcher? m;
    ArtWeb? web;
    var silent = 0;
    try {
      while (true) {
        final songs = [
          for (final q in await next(40 + tried.length))
            if (!tried.contains(q.id)) q,
        ];
        if (songs.isEmpty) return 'idle';
        _say('working');
        await for (final f in (_asking = m ??= matcher()).matchAll(
          songs,
          onStep: _step,
        )) {
          if (_off || !await allowed()) return 'idle';
          tried.add(f.query.id);
          // Nobody answered at all: that is the connection, not the song.
          if (f.best.isEmpty && f.unavailable.isNotEmpty) {
            _finished(f.query, null);
            if (++silent >= tooMany) return 'waiting';
            continue;
          }
          final plan = FillPlan.of(
            f,
            art: art == null
                ? const []
                : await _artOf(f, _fetching = web ??= art!(), settled),
            artist: await _artistOf(f, m, settled),
          );
          // Switched off while these were fetched: nothing more is changed.
          if (_off || !await allowed()) return 'idle';
          final r = await apply(plan);
          done++;
          if (r > 0) filled++;
          _finished(f.query, (l) => _came(l, plan, r));
          silent = f.verdict == Verdict.later ? silent + 1 : 0;
          _pauses = silent == 0 ? 0 : _pauses;
          now = '${f.query.artist} – ${f.query.title}';
          onChange?.call();
          if (silent >= tooMany) return 'waiting';
          if (await review?.call() ?? false) return 'review';
        }
      }
    } finally {
      _asking = null;
      _fetching = null;
      if (looking.isNotEmpty) {
        looking.clear();
        if (!_closed) onLive?.call();
      }
      m?.close();
      web?.close();
    }
  }

  /// What is known about the artist of [f], where that is wanted and the song
  /// says who it is.
  static Future<ArtistAnswer?> _artistOf(
    SongFinding f,
    SongMatcher m,
    Set<String> settled,
  ) async {
    final uid = f.query.factsFor;
    if (uid == null || settled.contains(artistFactsKey(uid))) return null;
    final id = f.artistId;
    if (id == null) {
      return ArtistAnswer(uid, null, later: f.unavailable.isNotEmpty);
    }
    settled.add(artistFactsKey(uid));
    try {
      return ArtistAnswer(
        uid,
        await m.artist(id),
        known: true,
        own: f.artistOwn,
      );
    } on SourceUnavailable {
      return ArtistAnswer(uid, null, later: true);
    }
  }

  /// The pictures [f] leads to, fetched.
  static Future<List<ArtAnswer>> _artOf(
    SongFinding f,
    ArtWeb web,
    Set<String> settled,
  ) async {
    final out = <ArtAnswer>[];
    for (final (uid, urls) in [
      (f.query.coverFor, f.covers),
      (f.query.pictureFor, [?f.artistPicture]),
    ]) {
      if (uid == null || settled.contains(uid)) continue;
      ArtPicture? p;
      // A source that didn't answer may have had it.
      var later = f.unavailable.isNotEmpty;
      for (final url in urls) {
        try {
          p = await web.small(url);
        } on SourceUnavailable {
          later = true;
        }
        if (p != null) break;
      }
      if (p != null || later) settled.add(uid);
      out.add(ArtAnswer(uid, p, later: p == null && later));
    }
    return out;
  }

  void close() {
    _closed = true;
    _timer?.cancel();
    stop();
  }
}
