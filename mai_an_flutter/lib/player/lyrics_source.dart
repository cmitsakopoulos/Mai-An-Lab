import 'dart:async';

import 'package:mai_an_core/catalogue.dart'
    show LrcLib, LyricsLookupError, SongLyrics;

import '../core/app_version.dart';
import '../data/library_repository.dart';
import '../sync/companion_client.dart';

/// Where Now playing gets a song's lyrics (5.1). They are kept in the
/// catalogue (`song_lyrics`), so they reach every device by sync and are
/// never written into the files.
///
/// Kept ones are shown as they are. Otherwise the linked Companion is
/// asked: it looks them up on LRCLIB and keeps them, and sync brings the
/// row here, so the phone does no work of its own. With no Companion the
/// phone asks LRCLIB itself, only for the song opened, and keeps the answer
/// the same way.
class LyricsSource {
  LyricsSource(this._repo, {required this.companion, LrcLib? lib}) : _lib = lib;

  /// The library, while one is open.
  final LibraryRepository? Function() _repo;

  /// The linked Companion's client, or null.
  final CompanionClient? Function() companion;

  LrcLib? _lib;
  LrcLib get _lrclib =>
      _lib ??= LrcLib(userAgent: 'MaiAn/$kAppVersion (Android)');

  final _inFlight = <String, Future<SongLyrics?>>{};

  /// Song [uid]'s lyrics: kept ones, or looked up now when it has none yet
  /// (or a miss grew old). [force] looks again. Null when it can't be
  /// known (not in the library, no title). Throws [LyricsLookupError] when
  /// the lookup failed and nothing is kept.
  Future<SongLyrics?> forSong(String uid, {bool force = false}) async {
    final repo = _repo();
    if (repo == null) return null;
    final have = await repo.lyricsOf(uid);
    if (!force && have != null && !have.stale) return have;
    final key = '$uid|$force';
    return _inFlight[key] ??= _look(repo, uid, have, force).whenComplete(() {
      _inFlight.remove(key); // not returned: whenComplete would wait on it
    });
  }

  Future<SongLyrics?> _look(
    LibraryRepository repo,
    String uid,
    SongLyrics? have,
    bool force,
  ) async {
    final c = companion();
    if (c != null) {
      try {
        final got = await c.lyrics(uid, force: force);
        if (got != null) return got;
      } on LyricsLookupError {
        if (have != null) return have;
        rethrow;
      } catch (_) {
        // The link dropped or the computer is older: ask LRCLIB here.
      }
    }
    final q = await repo.lyricsQuery(uid);
    if (q == null || q.title.isEmpty || q.artist.isEmpty) return have;
    final SongLyrics got;
    try {
      got = await _lrclib.find(
        title: q.title,
        artist: q.artist,
        album: q.album,
        seconds: q.seconds,
      );
    } on LyricsLookupError {
      if (have != null) return have;
      rethrow;
    }
    // A miss doesn't replace words already found.
    if (have != null && have.found && !got.found) return have;
    await repo.storeLyrics(uid, got);
    return got;
  }

  /// Lyrics typed or pasted in: LRC if it has times. Empty says the song
  /// has none (it is not looked up again).
  Future<SongLyrics?> set(String uid, String text) async {
    final l = SongLyrics.fromText(text, source: 'manual');
    final repo = _repo();
    if (repo == null || !await repo.storeLyrics(uid, l)) return null;
    return l;
  }

  void close() => _lib?.close();
}
