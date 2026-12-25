import 'dart:async';

import 'art.dart';
import 'artists.dart';
import 'engine.dart';
import 'fill.dart';
import 'judge.dart';
import 'sources.dart';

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
    this.onChange,
    this.before,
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

  /// Fetches the pictures the matcher finds; without it none are.
  final ArtWeb Function()? art;

  /// Whether it may work now (switched on, the app in sight, nobody else
  /// doing it). Asked before every song.
  final Future<bool> Function() allowed;

  /// Whether to stop here until someone has looked at what the first songs
  /// brought ([firstLook]). Asked before every song.
  final Future<bool> Function()? review;

  /// The state below changed.
  final void Function()? onChange;

  /// How long to wait when the sources can't be reached; doubled each time,
  /// up to half an hour.
  final Duration pause;

  /// How often to look for new songs once done.
  final Duration look;

  /// `idle`, `working`, `waiting` (the sources are busy or out of reach) or
  /// `review` (waits for someone to look at the first results).
  String state = 'idle';

  /// This session: songs looked up, songs filled in.
  int done = 0, filled = 0;
  String? now;

  Timer? _timer;
  bool _running = false, _again = false, _closed = false;
  int _pauses = 0;

  /// So many songs in a row that a source couldn't answer for: stop asking
  /// for a while.
  static const tooMany = 4;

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
      final end = await _pass();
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
      schedule(_again ? Duration.zero : wait);
    }
  }

  bool get _off => _closed || _stopped;

  /// The [state] it ends in.
  Future<String> _pass() async {
    await before?.call();
    if (_off || !await allowed()) return 'idle';
    if (await review?.call() ?? false) return 'review';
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
        await for (final f in (_asking = m ??= matcher()).matchAll(songs)) {
          if (_off || !await allowed()) return 'idle';
          tried.add(f.query.id);
          // Nobody answered at all: that is the connection, not the song.
          if (f.best.isEmpty && f.unavailable.isNotEmpty) {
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
      return ArtistAnswer(uid, await m.artist(id), known: true);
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
