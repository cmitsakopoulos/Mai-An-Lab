import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:maian_native/maian_native.dart';

import '../data/library_repository.dart';
import '../library/library_pictures.dart';
import '../library/track_menu.dart' show sidecarCover;
import '../sync/companion_client.dart';

/// How filling in stands, as Settings → Metadata shows it: this phone's own,
/// or the computer's when that does it for the household.
class FactsView {
  const FactsView({
    required this.on,
    this.state = 'idle',
    this.by,
    this.reached = true,
    this.now,
    this.songs = 0,
    this.waiting = 0,
    this.filled = 0,
    this.ids = 0,
    this.covers = 0,
    this.pictures = 0,
    this.artists = 0,
    this.left = 0,
    this.leftTo = const [],
    this.recent = const [],
    this.art = const [],
    this.artistFacts = const [],
    this.looked = 0,
  });

  factory FactsView.of(Map<String, Object?> j, {String? by}) {
    int n(String k) => (j[k] as num?)?.toInt() ?? 0;
    List<Map<String, Object?>> list(String k) => [
      for (final r in j[k] as List? ?? const [])
        if (r is Map) r.cast<String, Object?>(),
    ];
    return FactsView(
      on: j['on'] == true,
      state: '${j['state'] ?? 'idle'}',
      by: by,
      now: j['now'] as String?,
      songs: n('songs'),
      waiting: n('waiting'),
      filled: n('filled'),
      ids: n('ids'),
      covers: n('covers'),
      pictures: n('pictures'),
      artists: n('artists'),
      left: n('left'),
      leftTo: [for (final d in j['leftTo'] as List? ?? const []) '$d'],
      looked: n('looked'),
      recent: list('recent'),
      art: list('art'),
      artistFacts: list('artistFacts'),
    );
  }

  final bool on;

  /// Songs of the first look ([firstLook]), fewer in a small library.
  int get firstOf => min(firstLook, looked + waiting);

  /// Turning its wheels, or about to: not paused, waiting or done.
  bool get busy =>
      on &&
      (state == 'working' ||
          state == 'covers' ||
          (state == 'idle' && waiting > 0));

  /// `idle`, `working`, `covers` (a computer reads the files' covers first),
  /// `waiting` (the services can't answer), `wifi` (left for Wi-Fi) or `review` (waits for someone to look at the first results).
  final String state;

  /// The computer that does it instead of this phone.
  final String? by;

  /// Whether that computer answers now: its switch and its list are there
  /// only then.
  final bool reached;
  final String? now;
  final int songs, waiting, looked, filled;

  /// Songs that got only an ID, which shows nowhere.
  final int ids;

  /// Covers and artists' pictures found, and artists whose genres or country
  /// were.
  final int covers, pictures, artists;

  /// Covers not looked for yet: the files of the devices called [leftTo] may
  /// have them.
  final int left;
  final List<String> leftTo;

  /// The newest ones filled in (core `recentFills`).
  final List<Map<String, Object?>> recent;

  /// The newest covers and pictures found (core `foundArt`).
  final List<Map<String, Object?>> art;

  /// The artists with found genres or country (core `foundArtists`).
  final List<Map<String, Object?>> artistFacts;
}

/// What Home shows: whether to switch it on, how the first songs are coming
/// along, or whether what they brought is fine.
enum FactsAsk { turnOn, first, look }

/// The small copy of the cover the song file [path] shows: its own, else its
/// folder's.
Future<ArtPicture?> fileCoverOf(String path) async {
  final r = await MaianNative.smallCover(
    path: path,
    sidecar: await sidecarCover(path),
    maxPx: kThumbPx,
    maxBytes: kThumbMaxBytes,
  );
  return r == null
      ? null
      : ArtPicture(r.bytes, width: r.width, height: r.height);
}

/// Filling in what songs lack on the phone (5.3): the same matcher as the
/// Companion's, in the same catalogue. A computer that does it goes first;
/// without one the phone does, while the app is on the screen and not on
/// mobile data. The covers of the files on this phone only the phone can
/// read: it keeps small copies of them, whoever does the looking up.
///
/// Off until someone switches it on, here or at the computer: where there is
/// no computer, the phone's Home asks once. After the first songs
/// ([firstLook]) it stops until someone has looked at what they brought.
class SongFacts extends ChangeNotifier {
  SongFacts({
    required this.repository,
    required this.companion,
    required this.enabled,
    required this.setEnabled,
    required this.inSight,
    required this.reloadLibrary,
    required this.told,
    required this.tell,
    required String userAgent,
    this.refreshStations,
    Future<bool> Function()? metered,
    SongMatcher Function()? matcher,
    ArtWeb Function()? art,
    Future<ArtPicture?> Function(String path)? fileCover,
  }) : _metered = metered,
       _was = enabled() {
    final keeper = fileCover == null
        ? null
        : CoverKeeper(
            next: (skip) async =>
                await repository()?.coversToCheck(skip) ?? const [],
            cover: fileCover,
            keep: (c, p) => repository()!.keepFileCover(c, p),
            finished: () => repository()!.allCoversChecked(),
            allowed: _mayRead,
            onKept: (_) => _picturesMoved(),
          );
    filler = FactFiller(
      before: keeper?.run,
      art: art ?? () => ArtWeb(userAgent: userAgent),
      next: (n) async => await repository()?.songsToFill(n) ?? const [],
      apply: (p) => repository()!.applyFill(p),
      matcher: matcher ?? () => SongMatcher.standard(userAgent: userAgent),
      allowed: _allowed,
      review: _reviewing,
      onChange: _moved,
    );
  }

  /// Well behind the launch.
  static const bootDelay = Duration(seconds: 45);

  final LibraryRepository? Function() repository;

  /// The linked computer, or null.
  final CompanionClient? Function() companion;
  final bool Function() enabled;
  final Future<bool> Function(bool on) setEnabled;

  /// The app is on the screen.
  final bool Function() inSight;
  final Future<void> Function() reloadLibrary;

  /// Auto-Play made to follow the artists' genres.
  final Future<void> Function()? refreshStations;

  /// What was answered here and is remembered: [_answered], [_seen].
  final bool Function(String key) told;
  final void Function(String key) tell;
  static const _answered = 'facts_answered', _seen = 'facts_seen';

  final Future<bool> Function()? _metered;

  late final FactFiller filler;
  FactsView? view;

  /// What Home's card asks now ([refreshAsk]); null for no card.
  FactsAsk? ask;
  int songs = 0;
  bool _onMobile = false, _disposed = false;
  int _reloadedAt = 0, _shownAt = 0;

  void schedule([Duration delay = const Duration(seconds: 10)]) {
    filler.schedule(delay);
    unawaited(refreshAsk());
  }

  Future<bool> _reviewing() async {
    if (told(_seen)) return false;
    final repo = repository();
    return repo != null && (await repo.factsAsk()).looked >= firstLook;
  }

  /// Reads whether Home has something to ask. Never throws.
  Future<void> refreshAsk() async {
    final repo = repository();
    if (_disposed || repo == null || !repo.writable) return;
    try {
      FactsAsk? now;
      if (enabled() && !told(_answered)) tell(_answered); // in Settings
      if (!(enabled() ? told(_seen) : told(_answered)) &&
          await repo.factsElsewhere() == null) {
        final a = await repo.factsAsk();
        songs = a.songs;
        if (enabled()) {
          if (a.looked >= firstLook) {
            now = FactsAsk.look;
          } else if ((await repo.factsStatus())['waiting'] case final int n
              when n > 0) {
            now = FactsAsk.first;
          }
        } else if (a.songs > 0 && !a.computer) {
          now = FactsAsk.turnOn;
        }
      }
      if (_disposed || now == ask) return;
      // Its counts and pictures.
      if (now == FactsAsk.first ||
          now == FactsAsk.look && view?.state != 'review') {
        await refresh();
      }
      ask = now;
      if (!_disposed) notifyListeners();
    } catch (e) {
      debugPrint('Missing details: $e');
    }
  }

  /// The files' covers may be read: it is switched on, here or at the
  /// computer that does it.
  Future<bool> _mayRead() async {
    final repo = repository();
    if (_disposed || repo == null || !repo.writable || !inSight()) return false;
    return (await repo.factsElsewhere())?.on ?? enabled();
  }

  /// A whole cover may be fetched for the player.
  Future<bool> mayFetchCover() async =>
      await _mayRead() && !(await _metered?.call() ?? false);

  int? _artists;

  /// The library was loaded again: genres of artists may have come with it,
  /// from here or from another device. Never throws.
  Future<void> artistsMoved() async {
    final repo = repository();
    if (_disposed || repo == null || !repo.writable) return;
    try {
      final was = _artists, now = _artists = await repo.foundArtists();
      if (was != null && was != now) await refreshStations?.call();
    } catch (e) {
      debugPrint('Missing details: $e');
    }
  }

  bool _was;

  /// The settings changed, here or from the computer. Off means now: what is
  /// on its way is dropped.
  void switched() {
    if (enabled() == _was) return;
    _was = !_was;
    _was ? schedule() : filler.stop();
  }

  void _picturesMoved() {
    if (!_disposed) unawaited(LibraryPictures.refresh());
  }

  /// The covers of the files at [paths] were edited.
  Future<void> coversEdited(List<String> paths) async {
    final repo = repository();
    if (repo == null || !repo.writable || paths.isEmpty) return;
    try {
      await repo.fileCoversChanged(paths);
      schedule(const Duration(seconds: 2));
    } catch (e) {
      debugPrint('Missing details: $e');
    }
  }

  Future<bool> _allowed() async {
    _onMobile = false;
    final repo = repository();
    if (repo == null || !repo.writable || !enabled() || !inSight()) {
      return false;
    }
    if (await repo.factsElsewhere() != null) return false;
    if (await _metered?.call() ?? false) {
      _onMobile = true;
      return false;
    }
    return true;
  }

  void _moved() {
    if (_disposed) return;
    // The library shows what was filled in once a pass ends, not per song.
    if (filler.state != 'working' && filler.filled != _reloadedAt) {
      _reloadedAt = filler.filled;
      unawaited(reloadLibrary());
    }
    if (filler.filled >= _shownAt + 25) {
      _shownAt = filler.filled;
      _picturesMoved(); // a long pass shows its covers as it goes
    }
    if (filler.state == 'review' ||
        ask == FactsAsk.first && filler.state != 'working') {
      unawaited(refreshAsk());
    }
    if (hasListeners) unawaited(refresh());
  }

  /// Reads how it stands, after doing what [body] says (see
  /// [CompanionClient.facts]). Throws when a computer that should do it
  /// can't be reached.
  Future<void> act(Map<String, Object?> body) async {
    final repo = repository();
    if (repo == null) return;
    final other = await repo.factsElsewhere();
    if (other != null) {
      final r = await companion()?.facts(body);
      if (r == null) throw StateError('${other.name} can’t be reached now');
      await _show(repo, other, r);
      return;
    }
    if (body['on'] case final bool on) {
      if (!await setEnabled(on)) throw StateError('That couldn’t be saved');
      tell(_answered);
      if (ask == FactsAsk.turnOn) ask = null; // answered: gone at once
      // Switched on again after the first look: that was the answer to it.
      if (on && await _reviewing()) tell(_seen);
      on ? filler.schedule() : filler.stop();
    }
    if (body['go'] == true) {
      tell(_seen);
      filler.schedule();
    }
    if (body['undo'] case final String uid) {
      await repo.undoFills(uid: uid);
    } else if (body['undoAll'] == true) {
      await repo.undoFills();
    }
    if (body.containsKey('undo') || body.containsKey('undoAll')) {
      _picturesMoved();
      unawaited(reloadLibrary());
    }
    await _show(repo, null, null);
    await refreshAsk();
  }

  Future<void>? _reading;

  /// Reads how it stands. Never throws.
  Future<void> refresh() => _reading ??= _read().whenComplete(() {
    _reading = null; // not returned: whenComplete would wait on it
  });

  Future<void> _read() async {
    final repo = repository();
    if (repo == null) return;
    try {
      final other = await repo.factsElsewhere();
      Map<String, Object?>? r;
      if (other != null) {
        try {
          r = await companion()?.facts();
        } catch (_) {
          // Shown as a computer that can't be reached.
        }
      }
      await _show(repo, other, r);
    } catch (e) {
      debugPrint('Missing details: $e');
    }
  }

  Future<void> _show(
    LibraryRepository repo,
    ({String name, bool on})? other,
    Map<String, Object?>? theirs,
  ) async {
    final FactsView v;
    if (other == null) {
      v = FactsView.of({
        ...await repo.factsStatus(),
        'on': enabled(),
        'state': enabled() && await _reviewing()
            ? 'review'
            : _onMobile
            ? 'wifi'
            : filler.state == 'review'
            ? 'idle' // answered: it goes on in a moment
            : filler.state,
        if (filler.state == 'working') 'now': filler.now,
      });
    } else if (theirs == null) {
      v = FactsView(on: other.on, by: other.name, reached: false);
    } else {
      v = FactsView.of(theirs, by: other.name);
    }
    if (_disposed) return;
    view = v;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    filler.close();
    super.dispose();
  }
}
