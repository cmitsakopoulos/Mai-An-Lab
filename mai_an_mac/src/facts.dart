import 'dart:io';
import 'dart:math';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_match.dart';

import 'ffmpeg.dart';
import 'home.dart';

/// Filling in what songs lack (5.3), and covers and artists' pictures: the
/// Companion does it for every device of the household (core `song_match`),
/// one song after the other, and sync carries the result. A phone does it
/// only when no computer says it does ([DeviceCan.facts] in its record).
///
/// Off until someone switches it on: Home asks once ([card]). After the first
/// songs ([firstLook]) it stops and shows what they brought, until someone
/// says to go on.
class FactsService {
  FactsService(
    this._home,
    this._settings, {
    required String version,
    this.onChange,
    this.onSwitch,
    this.ffmpeg,
    bool Function()? onMains,
    SongMatcher Function()? matcher,
    ArtWeb Function()? art,
  }) : _onMains = onMains ?? _always {
    final agent = 'MaiAnCompanion/$version'; // the app, never whose it is
    covers = CoverKeeper(
      next: (skip) async => coversToCheck(_cat.db, skip: skip),
      cover: fileCover,
      keep: (c, p) async => _own(() => keepFileCover(_cat, c, p)),
      finished: () async {
        if (coversChecked(_cat.db)) return;
        allCoversChecked(_cat.db);
        onSwitch?.call();
      },
      // Another computer that does the looking up can't read these files.
      allowed: () async => !_closed && ffmpeg?.call() != null && wanted,
      onKept: (_) => onChange?.call(),
    );
    filler = FactFiller(
      before: _readCovers,
      art: art ?? () => ArtWeb(userAgent: agent),
      next: (n) async => songsToFill(_cat.db, limit: n, fresh: !_onMains()),
      apply: (p) async => _own(() => applyFill(_cat, p)),
      lend: () async => _own(() => lendToJoint(_cat)),
      review: () async => reviewing,
      matcher: matcher ?? () => SongMatcher.standard(userAgent: agent),
      allowed: () async => on && instead == null,
      onEnd: () => _wrote = 0,
      onChange: () => onChange?.call(),
    );
  }

  final MaiAnHome _home;
  final Settings _settings;
  Catalogue get _cat => _home.catalogue;
  late final FactFiller filler;
  late final CoverKeeper covers;
  bool _closed = false;

  /// How many changes the pass under way made to the library. The household
  /// hears of them once it ends, not song by song; anything else is told at
  /// once.
  int get untold => filler.busy ? _wrote : 0;
  int _wrote = 0;

  T _own<T>(T Function() write) {
    int at() => _home.sync.vector()[_home.sync.deviceUid] ?? 0;
    final before = at();
    final r = write();
    _wrote += at() - before;
    return r;
  }

  /// Whether this computer runs on mains power. On its battery only new songs
  /// are looked up; asking again about the others waits.
  final bool Function() _onMains;
  static bool _always() => true;

  /// Reads the files' covers; without it they stay in the files only.
  final Ffmpeg? Function()? ffmpeg;

  /// The page has something new to show.
  final void Function()? onChange;

  /// It was switched on or off: this computer's record says so.
  final void Function()? onSwitch;

  bool get on => _settings.get('auto_facts') == true;

  /// Switched off here, which holds for the household's phones too. Never
  /// answered is neither: a phone may then do it itself.
  bool get refused => _settings.get('auto_facts') == false;

  /// Waits for someone to look at what the first songs brought.
  bool get reviewing =>
      on &&
      _settings.get('auto_facts_seen') != true &&
      songsLooked(_cat.db) >= firstLook;

  /// Switched on, here or at the device that does it.
  bool get wanted => instead?.can.contains(DeviceCan.facts) ?? on;

  /// The other device that does it, if one does.
  DeviceRecord? get instead =>
      fillsInstead(_cat.db, self: _home.sync.deviceUid, willing: on);

  /// Takes the job when it was given to this computer, here or on another
  /// device: once each time, so that switching it off afterwards holds. And
  /// lets go of it when another device got it.
  void settle() {
    final p = factsPick(_cat.db);
    if (_settings.get('facts_pick') == p.at || p.at == 0) return;
    _settings.set('facts_pick', p.at);
    if (p.uid != _home.sync.deviceUid) {
      if (instead != null) {
        filler.stop();
      } else if (_started) {
        filler.schedule();
      }
      return onChange?.call();
    }
    // What was found before, wherever, was seen.
    if ((fillCounts(_cat.db)['filled'] as int) > 0) {
      _settings.set('auto_facts_seen', true);
    }
    setOn(true);
    if (_started) filler.schedule();
    onChange?.call();
  }

  /// Files whose cover was looked at in this pass, null when none is.
  int? _coversRead;

  Future<void> _readCovers() async {
    settle();
    try {
      await covers.run();
    } finally {
      if (_coversRead != null) {
        _coversRead = null;
        onChange?.call();
      }
    }
  }

  /// The small copy of the cover the song file [path] shows: its own, else
  /// its folder's.
  Future<ArtPicture?> fileCover(String path) async {
    final ff = ffmpeg?.call();
    if (ff == null) return null;
    final read = _coversRead = (_coversRead ?? 0) + 1;
    if (read % 25 == 1) onChange?.call();
    final folder = File(path).parent.path;
    final out = File('${_home.tmp.path}/thumb_$pid.jpg');
    for (final src in [
      path,
      for (final n in const ['cover', 'folder', 'front'])
        for (final x in const ['jpg', 'png']) '$folder/$n.$x',
    ]) {
      if (src != path && !File(src).existsSync()) continue;
      // A picture with a lot in it needs more bytes: a little coarser then.
      for (final quality in const [4, 9]) {
        if (!await ff.coverJpeg(
          src,
          out.path,
          max: kThumbPx,
          quality: quality,
        )) {
          break;
        }
        final bytes = out.readAsBytesSync();
        out.deleteSync();
        if (bytes.length > kThumbMaxBytes) continue;
        final size = await ff.pictureSize(src);
        return ArtPicture(bytes, width: size?.width, height: size?.height);
      }
    }
    return null;
  }

  /// Begins, a minute after the start. Not by itself: tests and tools make
  /// servers that mustn't go online.
  void start([Duration delay = const Duration(minutes: 1)]) {
    _started = true;
    filler.schedule(delay);
  }

  bool _started = false;

  void setOn(bool v) {
    if (_settings.get('auto_facts') == v) return;
    _settings.set('auto_facts', v);
    // Switched on again after the first look: that was the answer to it.
    if (v && reviewing) _settings.set('auto_facts_seen', true);
    // Off means now: what is on its way is dropped.
    if (!v) filler.stop();
    if (v && _started) filler.schedule();
    onSwitch?.call();
    onChange?.call();
  }

  /// The first results are fine: it goes on.
  void goOn() {
    if (_settings.get('auto_facts_seen') == true) return;
    _settings.set('auto_facts_seen', true);
    if (_started) filler.schedule();
    onChange?.call();
  }

  /// What Home shows now, or null: `{ask: 'on', songs}` until it was answered
  /// once, `{ask: 'first', of, …}` with the [status] while the first songs are
  /// looked up, `{ask: 'look', filled, covers, pictures, artists, art}` after
  /// them. Not
  /// when another computer does it, or was told not to.
  Map<String, Object?>? card() {
    final answered = _settings.get('auto_facts') != null;
    if (answered && (!on || _settings.get('auto_facts_seen') == true) ||
        instead != null) {
      return null;
    }
    final songs =
        _cat.db.select('SELECT COUNT(*) FROM songs').first.columnAt(0) as int;
    if (!answered) return songs == 0 ? null : {'ask': 'on', 'songs': songs};
    final look = reviewing;
    final n = look ? fillCounts(_cat.db) : status();
    final looked = n['looked'] as int, waiting = n['waiting'] as int;
    if (!look && waiting == 0) return null; // nothing (more) to look up
    return {
      'ask': look ? 'look' : 'first',
      if (!look) ...{
        for (final k in const ['state', 'read', 'now', 'looked']) k: ?n[k],
        'of': min(firstLook, looked + waiting),
      },
      for (final k in const ['filled', 'ids', 'covers', 'pictures', 'artists'])
        k: n[k],
      'art': [
        for (final a in foundArt(_cat.db, limit: 8))
          {'hash': a['hash'], 'artist': a['title'] == null},
      ],
    };
  }

  /// Where it stands: the same for the page and for a phone.
  Map<String, Object?> status() {
    final other = instead;
    final counts = fillCounts(_cat.db);
    return {
      'on': other?.can.contains(DeviceCan.facts) ?? on,
      'who': factsWho(_cat.db, self: _home.sync.deviceUid),
      'state': switch (filler.state) {
        _ when other == null && reviewing => 'review',
        'review' => 'idle', // answered: it goes on in a moment
        'idle' when _coversRead != null => 'covers',
        'idle'
            when on &&
                other == null &&
                counts['waiting'] != 0 &&
                !_onMains() &&
                songsToFill(_cat.db, limit: 1, fresh: true).isEmpty =>
          'mains',
        final s => s,
      },
      'read': ?_coversRead,
      'by': ?other?.name,
      'now': ?(filler.state == 'working' ? filler.now : null),
      ...filler.live(),
      ...counts,
    };
  }

  /// The files' covers of these songs were edited.
  void coversChanged(Iterable<int> songs) {
    fileCoversChanged(_cat, songs);
    if (_started && wanted) filler.schedule(const Duration(seconds: 2));
  }

  List<Map<String, Object?>> recent({int limit = 200}) =>
      recentFills(_cat.db, limit: limit);

  /// What the page or a phone asks for: `{on}`, `{go: true}` (the first
  /// results are fine), `{who: uid}` (that device does it from now on, null:
  /// whichever fits), `{undo: …}` or `{undoAll: …}` ([undoAsked]), `{use: uid, field, value}` (one of the [factOffers]) or `{leave:
  /// uid, field}` (it stays blank); with nothing, only how it stands. Answers
  /// [status] with the `recent` songs, the `art` and the `artistFacts` found,
  /// and the `offers`. `{live: true}` is asked often: only the songs being
  /// looked up now ([FactFiller.live]), without reading the library.
  Map<String, Object?> act(Map<String, Object?> b) {
    if (b['live'] == true) {
      return {
        'live': true,
        'on': on,
        'working': filler.state == 'working',
        ...filler.live(),
      };
    }
    if (b['use'] case final String uid) {
      takeOffer(_cat, uid, '${b['field']}', b['value']);
      onChange?.call();
    }
    if (b['leave'] case final String uid) {
      leaveOffer(_cat.db, uid, '${b['field']}');
      onChange?.call();
    }
    if (b.containsKey('who') &&
        pickFacts(_cat, self: _home.sync.deviceUid, uid: b['who'] as String?)) {
      settle();
    }
    if (b['go'] == true) goOn();
    if (b['on'] case final bool v) setOn(v);
    final undone = undoAsked(_cat, b);
    if ((undone ?? 0) > 0) onChange?.call();
    return {
      ...status(),
      'undone': ?undone,
      'recent': recent(),
      'art': foundArt(_cat.db, limit: 200),
      'artistFacts': foundArtists(_cat.db, limit: 200),
      'offers': factOffers(_cat.db, limit: 200),
    };
  }

  void close() {
    _closed = true;
    filler.close();
  }
}
