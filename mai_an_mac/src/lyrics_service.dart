import 'dart:async';

import 'package:mai_an_core/catalogue.dart';

/// Lyrics on the Companion (5.1): it looks them up for every device and
/// keeps them in the catalogue (`song_lyrics`), so the phone receives a
/// ready row through sync and never asks LRCLIB itself while a computer is
/// there. Nothing is looked up in the background unless asked: a song's
/// lyrics when they are opened, or the whole library when the listener
/// starts that pass.
class LyricsService {
  LyricsService(this.cat, {required String version, LrcLib? lib, this.onStored})
    : lib = lib ?? LrcLib(userAgent: 'MaiAnCompanion/$version');

  final Catalogue cat;
  final LrcLib lib;

  /// Called after lyrics were kept (the page and the phone hear of it).
  final void Function()? onStored;

  /// One LRCLIB request at a time.
  var _chain = Future<void>.value();
  final _inFlight = <int, Future<SongLyrics?>>{};

  Future<T> _serial<T>(Future<T> Function() body) {
    final done = Completer<T>();
    _chain = _chain.then((_) async {
      try {
        done.complete(await body());
      } catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }

  /// The lyrics of song [id]: kept ones, else looked up (when [fetch]) and
  /// kept. [force] asks LRCLIB again even when some are kept; a miss then
  /// leaves what was there. Throws [LyricsLookupError] when LRCLIB can't be
  /// asked.
  Future<SongLyrics?> forSong(
    int id, {
    bool fetch = true,
    bool force = false,
    bool notify = true,
  }) {
    final have = storedLyrics(cat.db, id);
    if (!fetch || (!force && have != null && !have.stale)) {
      return Future.value(have);
    }
    return _inFlight[id] ??= () async {
      try {
        final q = lyricsQueryOf(cat.db, id);
        if (q == null) return have;
        final got = await _serial(
          () => lib.find(
            title: q.title,
            artist: q.artist,
            album: q.album,
            seconds: q.seconds,
          ),
        );
        if (have != null && have.found && !got.found) return have;
        storeLyrics(cat.db, id, got);
        _covCache = null;
        if (notify) onStored?.call();
        return got;
      } finally {
        _inFlight.remove(id);
      }
    }();
  }

  /// Lyrics typed or pasted in: LRC if it has times. Empty says the song
  /// has none (never looked up again); [status] `'instrumental'` marks it so.
  SongLyrics set(int id, String text, {String? status}) {
    final l = status == 'instrumental'
        ? SongLyrics(
            status: 'instrumental',
            source: 'manual',
            fetched: DateTime.now().millisecondsSinceEpoch / 1000,
          )
        : SongLyrics.fromText(text, source: 'manual');
    storeLyrics(cat.db, id, l);
    _covCache = null;
    onStored?.call();
    return l;
  }

  // ── The whole library ──

  bool _running = false;
  int _done = 0, _total = 0, _found = 0;
  String? _error;
  Map<String, int>? _covCache;
  DateTime _covAt = DateTime.fromMillisecondsSinceEpoch(0);

  Map<String, int> _coverage() {
    final now = DateTime.now();
    final cached = _covCache;
    if (cached != null &&
        (_running && now.difference(_covAt) < const Duration(seconds: 4))) {
      return cached;
    }
    final next = lyricsCoverage(cat.db);
    _covCache = next;
    _covAt = now;
    return next;
  }

  Map<String, Object?> status() => {
    ..._coverage(),
    'running': _running,
    'done': _done,
    'total': _total,
    'foundNow': _found,
    'error': ?_error,
  };

  /// Looks up every song that has none yet, a second apart; stops on
  /// [stopLibrary] or when LRCLIB can't be reached.
  void startLibrary() {
    if (_running) return;
    final ids = songsWantingLyrics(cat.db);
    _running = true;
    _done = 0;
    _found = 0;
    _total = ids.length;
    _error = null;
    unawaited(_runLibrary(ids));
  }

  void stopLibrary() => _running = false;

  Future<void> _runLibrary(List<int> ids) async {
    var sinceNotice = 0;
    try {
      for (final id in ids) {
        if (!_running) break;
        SongLyrics? l;
        for (var attempt = 0; ; attempt++) {
          try {
            l = await forSong(id, notify: false);
            break;
          } on LyricsLookupError catch (e) {
            if (e.busy && attempt < 2) {
              await Future<void>.delayed(const Duration(seconds: 20));
              continue;
            }
            rethrow;
          }
        }
        _done++;
        if (l != null && l.found) {
          _found++;
          if (++sinceNotice >= 25) {
            sinceNotice = 0;
            onStored?.call();
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 600));
      }
    } on LyricsLookupError catch (e) {
      _error = e.message;
    } finally {
      _running = false;
      _covCache = null;
      onStored?.call();
    }
  }

  void close() => lib.close();
}
