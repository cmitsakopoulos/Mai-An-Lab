import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart'
    show CopyChoice, FormatProfile, QualityMenu, SongLyrics, StreamStatus;

import '../data/library_repository.dart';
import 'autoplay.dart';
import 'dsp.dart';
import 'computer_remote.dart';
import 'play_queue.dart';
import 'playback_backend.dart';
import '../stream/stream_path.dart';
import 'queue_entry.dart';
import 'queue_store.dart';

/// One removal from the queue that can still be taken back
/// ([PlayerController.undoRemoval]).
class QueueUndo {
  QueueUndo._(this._rows, this._set, {this.title = '', String? refused})
    : _refused = refused;
  final RemovedRows _rows;

  /// The song removed, when it was one.
  final String title;

  /// The recommendation this removal told Auto-Play not to offer again.
  final String? _refused;
  final int _set;
  bool _used = false;

  /// How many songs were removed.
  int get length => _rows.length;
}

/// A place songs may play (5.0 D2.7's plays-on menu): this phone, or a
/// Companion; [why] greys it.
typedef PlayPlace = ({String name, String detail, bool here, String? why});

/// Playback state for every screen: the queue, the transport, shuffle and
/// repeat, persistence. Port of the Android half of utils/audio_engine.py
/// plus the playback parts of main.py (`_play_track_core`, the shuffle
/// toggle, `cycle_repeat`, queue/position saving and session restore).
///
/// In the Flet app the queue lived in Python and the player in Dart, and an
/// epoch/ack protocol kept the two in step across a process boundary. Here
/// both share an isolate, but queue edits still reach the native playlist
/// asynchronously, so the same discipline survives in small form:
///
///  * every edit changes [queue] synchronously and queues ONE backend op;
///    ops run strictly in order ([_op]);
///  * a full playlist push supersedes ops queued before it (its snapshot
///    already contains their effect);
///  * the player's own index changes (auto-advance, notification skips) are
///    adopted only while no op is pending, and only when the row at that
///    index is the track the player says is playing;
///  * once the ops drain, a length or identity mismatch triggers a full
///    re-push (rate-limited), keeping the audible track and position.

class PlayerController extends ChangeNotifier {
  PlayerController({
    required this.backend,
    required this.store,
    required this.prefs,
    required this.libraryTracks,
    this.dspConfig,
  });

  final PlaybackBackend backend;
  final QueueStore store;
  final Prefs prefs;

  /// Every library track, for shuffle (which plays the whole library).
  final Future<List<Track>> Function() libraryTracks;

  /// config.toml `[dsp]`, re-read on each track change as Flet's
  /// `reapply_dsp` does. Null: no per-track sound settings.
  final Future<DspConfig> Function()? dspConfig;

  final PlayQueue queue = PlayQueue();

  /// Auto-play, when the app has one (set before [init]).
  AutoPlay? autoplay;

  /// At the end of the queue, ask auto-play for more instead of stopping
  /// (engine `continues_at_end`). Set by [AutoPlay.enabled].
  bool continuesAtEnd = false;

  /// Path of the row the queue is on ('' when empty).
  String get currentPath => queue.current?.path ?? '';

  /// Whether the file at [path] can't be swapped for another now. One that
  /// keeps its name only while it plays or is opened next to it; one whose
  /// name changes ([moves]) while it is in the queue at all.
  bool needsFile(String path, {required bool moves}) => moves
      ? queue.entries.any((e) => e.path == path)
      : [
          queue.current,
          for (final by in const [-1, 1])
            if (queue.neighbour(by, shuffleIndices) case final i?)
              queue.entries[i],
        ].any((e) => e?.path == path);

  // ── Quality and plays-on (5.0 D2.7), set by the app ──

  /// The quality menu for the row at [path]: every copy of its song.
  Future<List<CopyChoice>> Function(String path)? copyChoices;

  /// Plays the row at [path] from the copy chosen, for this play only.
  Future<void> Function(String path, CopyChoice choice)? chooseCopy;

  /// The streaming quality list for the row at [path] (5.3); null when
  /// the row doesn't stream.
  Future<QualityMenu?> Function(String path)? qualityMenu;

  /// The household's default for a smaller copy, as this phone plays it.
  FormatProfile Function()? smallerFormat;

  /// Picks the streaming quality (5.3), kept for the songs that follow;
  /// null goes back to the setting. The row at [path] plays again at it.
  Future<void> Function(String path, FormatProfile? quality)? pickQuality;

  /// How the row playing streams (5.3): what it waits for, how much of it
  /// is here. Null when it doesn't stream.
  StreamStatus? Function()? streamStatus;

  /// What the row at [path] streams as, "Opus 192", when that is the
  /// Optimised copy; null for the file as it is.
  String? Function(String path)? streamsAs;

  /// Tells when either of those, or the menus, may have changed.
  Listenable? streamChanges;

  /// How many bits per second the song takes at the moment heard; 0 or null
  /// when that isn't known. Android and iOS can tell.
  Future<int?> Function()? liveBitrate;

  /// Where songs may play: this phone first, then each Companion.
  List<PlayPlace> Function()? playPlaces;

  /// Asks again where songs may play, as the plays-on menu opens (5.0
  /// D2.9: whether the computer's page is open).
  Future<void> Function()? refreshPlaces;

  /// Plays on [place] (5.0 D2.9): hands over to a Companion, or brings it
  /// back here. What went wrong, or null.
  Future<String?> Function(PlayPlace place)? playOn;

  // ── Lyrics (5.1), set by the app ──

  /// The lyrics of the row at [path]: kept, or looked up ([force]: again).
  /// Null when the song can't have any (not in the library).
  Future<SongLyrics?> Function(String path, {bool force})? lyricsOf;

  /// Keeps [text] as the lyrics of the row at [path] (LRC or plain; empty
  /// says it has none).
  Future<SongLyrics?> Function(String path, String text)? setLyrics;

  /// The computer songs play on, while they do (5.0 D2.9).
  ComputerRemote? computer;

  /// The playing row is now another song (a quality choice ends).
  void Function(String path)? onTrackChange;

  /// Plays the row now playing from another copy of its song (5.0 D2.7:
  /// the quality menu), this play only, from the same place and in the same
  /// state. The row stays the same row: its path, art, place in the queue
  /// (shuffled or not) and what the computer shows. Only where the sound
  /// comes from changes: [streamUid] streams the song (the streamer's pin
  /// says which copy), null plays the row's own file again. A streamed row
  /// always streams; its source is made again, for the new pin. [again]: so
  /// is that of the row's own file. False when nothing is playing.
  bool playCurrentFrom(String? streamUid) {
    final cur = queue.current;
    if (cur == null) return false;
    final i = queue.currentIndex;
    final streamed = streamedSong(cur.path) != null;
    final from = streamed ? null : streamUid;
    if (!streamed && from == null && cur.playFrom == null) {
      return true;
    }
    final row = from == cur.playFrom
        ? cur
        : QueueEntry({
            ...({...cur.data}..remove(kPlayFrom)),
            kPlayFrom: ?from,
          });
    queue.replace(i, row);
    if (from != null) _playingFrom = true;
    sought(); // The bitrate is of the copy before.
    swaps.value++;
    if (!_needsPush) _op(() => backend.swapSource(i, row));
    _show(row);
    _queueMutated();
    notifyListeners();
    return true;
  }

  /// A row may be streaming another copy ([kPlayFrom]).
  bool _playingFrom = false;

  /// The copy picked was for that play: once another row plays, the row
  /// plays its own file again. After the edit under way has queued its own
  /// op, so the index below is the player's too.
  void _endPlayFrom() {
    if (!_playingFrom || _endingPlayFrom) return;
    _endingPlayFrom = true;
    scheduleMicrotask(() {
      _endingPlayFrom = false;
      final at = queue.currentIndex;
      var still = false;
      for (var i = 0; i < queue.length; i++) {
        final r = queue.entries[i];
        if (r.playFrom == null) continue;
        if (i == at) {
          still = true;
          continue;
        }
        final plain = QueueEntry({...r.data}..remove(kPlayFrom));
        queue.replace(i, plain);
        if (!_needsPush) _op(() => backend.swapSource(i, plain));
      }
      _playingFrom = still;
    });
  }

  bool _endingPlayFrom = false;

  Repeat _repeat = Repeat.none;
  Repeat get repeat => _repeat;
  bool get shuffle => queue.shuffle;

  bool playing = false;
  Processing processing = Processing.idle;
  Duration duration = Duration.zero;

  /// Position, ticked once a second while playing and visible. Separate from
  /// [notifyListeners] so the slider can rebuild alone.
  final ValueNotifier<Duration> position = ValueNotifier(Duration.zero);

  /// Counts the seeks asked for, however short, songs started over and changes
  /// of copy ([playCurrentFrom]).
  /// [position] alone can't tell a short one from the player correcting its
  /// time. Only the iPhone's live bitrate listens.
  final ValueNotifier<int> seeks = ValueNotifier(0);

  /// Counts the changes of copy alone ([playCurrentFrom]).
  final ValueNotifier<int> swaps = ValueNotifier(0);

  /// A seek was asked for: here, or from the system past this controller.
  void sought() {
    if (!_disposed) seeks.value++;
  }

  /// Where playback really is: the player's own position when nothing is
  /// pending ([position] isn't ticked in the background).
  Duration get livePosition => (_pending > 0 || _needsPush || stopped)
      ? position.value
      : backend.position;

  /// Whether the song's time is moving: playing, loaded and not buffering.
  bool get advancing =>
      playing &&
      _pending == 0 &&
      !_needsPush &&
      !stopped &&
      backend.processing == Processing.ready;

  /// Whether the app is on screen. Clocks and animations stop with it.
  ValueListenable<bool> get onScreen => _onScreen;
  final _onScreen = ValueNotifier(true);

  /// Resolved cover for the playing row (a local file), if any.
  String? art;

  /// Play position → row while shuffling (the player owns the order).
  List<int> shuffleIndices = const [];

  /// After stop(): nothing is loaded, but the queue is kept (engine.stop).
  bool stopped = false;

  /// One-line messages for the snackbar (Flet's show_snackbar).
  final StreamController<String> _messages = StreamController.broadcast();
  Stream<String> get messages => _messages.stream;

  /// Set while the controller has never had anything to show.
  bool get hasEverPlayed => _lastShown != null;
  QueueEntry? _lastShown;

  /// The row shown as now playing; the last one when [stopped].
  QueueEntry? get nowPlaying => stopped ? _lastShown : queue.current;

  StreamSubscription<void>? _changesSub;
  StreamSubscription<PlaybackFailure>? _failSub;
  StreamSubscription<Listen>? _listenSub;
  Timer? _ticker;
  bool _foreground = true;

  // ── startup ──────────────────────────────────────────────────────────────

  Future<void> init() async {
    backend.setPaths(
      ledgerPath: store.ledgerPath,
      resumePath: store.nativeResumePath,
    );
    await prefs.load();
    queue.shuffle = prefs.getBool('is_shuffle');
    final ap = autoplay;
    if (ap != null) {
      ap.enabled = prefs.getBool('play_similar_mode');
      // Saved both on by an older build: Auto-Play is the one shown as on.
      if (ap.enabled && queue.shuffle) disableShuffleOrder();
      unawaited(ap.loadHistory());
    }
    _repeat = Repeat.parse(prefs['repeat_mode']);
    _op(_sendRepeat);
    backend.remoteControls = (next: next, previous: previous);
    _changesSub = backend.changes.listen((_) => _onBackendChange());
    _failSub = backend.failures.listen(_onFailure);
    _listenSub = backend.listens.listen(
      (l) => autoplay?.onListen(l.path, l.listenedS, l.durationS),
    );
    await restore();
    _positionSaveLoop();
  }

  /// `_restore_queue_state_async` + `restore_queue`: the saved queue at the
  /// saved row and offset, loaded but not playing.
  Future<void> restore() async {
    final loaded = await store.loadResume();
    if (loaded == null) return;
    final (saved, at) = loaded;
    _autoplayHeld = saved.autoplayHeld;
    autoplay?.restoreHeldJson(saved.autoplayHeld);
    _routeBack = saved.routeBack;
    autoplay?.back = RouteBack.fromJson(saved.routeBack);
    final change = queue.set(saved.queue, at.index);
    if (change is! Reload) return;
    store.held = true;
    _show(queue.current);
    // A restore is not a track change (Flet's `restoring` flag).
    _changedPath = queue.current?.path;
    _applyDsp();
    position.value = _secs(at.position);
    duration = _secs(at.duration);
    playing = false;
    stopped = false;
    // A missing file isn't preloaded (its load would only fail); the first
    // play pushes instead. Flet skipped the push and then couldn't play.
    final at0 = queue.current!.path;
    final handedOver = prefs[ComputerRemote.key] is Map;
    if (!handedOver &&
        (streamedSong(at0) != null || await File(at0).exists())) {
      _push(queue.currentIndex, autoplay: false, seekTo: position.value);
    } else {
      _needsPush = true;
    }
    if (!handedOver) autoplay?.resume(currentPath);
    notifyListeners();
  }

  // ── what the screens call ────────────────────────────────────────────────

  /// `_play_track_core` for a tap in a track list. [context] is the list as
  /// shown (sorted and filtered); [generalView] is the unfiltered library
  /// list, where a track already queued is just jumped to.
  Future<void> playTrack(
    Track target, {
    required List<Track> context,
    bool generalView = false,
    String? source,
  }) async {
    final remote = computer;
    if (generalView && queue.isNotEmpty) {
      final existing = queue.entries.indexWhere(
        (t) => t.path == target.playPath,
      );
      if (existing >= 0) {
        if (remote != null && remote.active) {
          await selectQueueRow(existing);
          return;
        }
        playTrackAt(existing);
        _userChose(target.playPath);
        return;
      }
    }
    if (queue.shuffle && remote?.active != true) {
      // Shuffle plays from the ENTIRE library.
      final lib = [
        for (final t in await libraryTracks()) QueueEntry.fromTrack(t),
      ];
      var idx = lib.indexWhere((t) => t.path == target.playPath);
      if (idx < 0) {
        lib.insert(0, QueueEntry.fromTrack(target));
        idx = 0;
      }
      _setQueue(lib, idx);
      return;
    }
    final items = [
      for (final t in context) QueueEntry.fromTrack(t, source: source),
    ];
    final idx = items.indexWhere((t) => t.path == target.playPath);
    if (items.isEmpty) {
      _messages.add('No playable media found.');
      return;
    }
    if (idx < 0) {
      _messages.add('Track not found in current view.');
      return;
    }
    if (remote != null && remote.active) {
      final (rows, start) = PlayQueue.playable(items, idx);
      if (rows.isEmpty || await remote.select(rows, start)) return;
      return playTrack(
        target,
        context: context,
        generalView: generalView,
        source: source,
      );
    }
    _setQueue(items, idx);
    _userChose(target.playPath);
  }

  /// `autoplay.on_user_chose`, after the track-change hook has run.
  void _userChose(String path) =>
      scheduleMicrotask(() => autoplay?.onUserChose(path));

  /// A queue row tapped by the listener, on the selected playback device.
  Future<void> selectQueueRow(int index) async {
    if (index < 0 || index >= queue.length) return;
    final remote = computer;
    if (remote != null &&
        remote.active &&
        await remote.select(List.of(queue.entries), index)) {
      return;
    }
    playTrackAt(index);
  }

  /// Plays [rows] from [start], on the selected playback device.
  Future<void> playRows(List<QueueEntry> rows, int start) async {
    final remote = computer;
    if (remote != null && remote.active && await remote.select(rows, start)) {
      return;
    }
    setQueueEntries(rows, startIndex: start);
  }

  /// [op] for whatever plays: the computer while it does, else this phone.
  /// For those that don't show the player: the computer's page, the
  /// assistant.
  void command(String op, [Duration to = Duration.zero]) {
    final remote = computer;
    if (remote != null && remote.active) {
      unawaited(remote.systemCommand(op, ms: to.inMilliseconds));
      return;
    }
    switch (op) {
      case 'play':
        play();
      case 'pause':
        pause();
      case 'toggle':
        toggle();
      case 'next':
        next();
      case 'previous':
        previous();
      case 'seek':
        seek(to);
    }
  }

  /// Keep the queue the Companion accepted for its next handback. Loading
  /// a paused playlist on the phone can still fetch audio, so defer the
  /// native playlist and track-change hooks until playback returns here.
  Future<void> keepComputerQueue(List<QueueEntry> rows, int start) {
    _queueSet++;
    queue.set(rows, start);
    _completedTerminal = false;
    _needsPush = true;
    final current = queue.current!;
    _show(current);
    position.value = Duration.zero;
    duration = _secs(current.duration);
    art = backend.artFor(current.src);
    notifyListeners();
    return saveQueue();
  }

  /// The queue as the computer has it while it plays, [rows] when they
  /// changed, and the song it is at. Loaded only once playback returns here,
  /// like [keepComputerQueue]. [fresh]: another queue, not this one edited.
  void followComputer(int at, {List<QueueEntry>? rows, bool fresh = false}) {
    final was = queue.current;
    if (rows != null) {
      if (fresh) _queueSet++;
      queue.set(rows, at);
      _queueMutated();
    } else if (at == queue.currentIndex) {
      return;
    } else {
      queue.currentIndex = at;
      unawaited(_savePosition());
    }
    _completedTerminal = false;
    _needsPush = true;
    // A shuffled queue lies in the order it plays in from here on.
    _inOrder = queue.shuffle;
    if (_inOrder) shuffleIndices = const [];
    final current = queue.current;
    if (current != null && !identical(current, was)) {
      _show(current);
      if (current.path != was?.path) position.value = Duration.zero;
      duration = _secs(current.duration);
      art = backend.artFor(current.src);
    }
    notifyListeners();
  }

  /// Whether the shuffled queue is in play order already ([followComputer]).
  bool _inOrder = false;

  void playTrackAt(int index) {
    if (index < 0 || index >= queue.length) return;
    _completedTerminal = false;
    queue.currentIndex = index;
    _syncForCurrent();
    if (_needsPush || stopped) {
      _push(index, autoplay: true);
    } else {
      _skip(index);
    }
  }

  void toggle() {
    if (queue.isEmpty) return;
    if (_completedTerminal || _needsPush || stopped) {
      play();
      return;
    }
    if (playing) {
      pause();
    } else {
      play();
    }
  }

  /// `audio_engine.play()`: resume playback, or push the queue if stopped,
  /// completed or never loaded.
  void play() {
    if (queue.isEmpty) return;
    if (_completedTerminal || _needsPush || stopped) {
      // A finished queue replays from the top; a stopped or never-loaded one
      // loads where it is.
      final start = _completedTerminal ? 0 : queue.currentIndex;
      _completedTerminal = false;
      final seekTo = _needsPush ? position.value : Duration.zero;
      queue.currentIndex = start;
      _syncForCurrent(keepPosition: _needsPush);
      _push(start, autoplay: true, seekTo: seekTo);
      return;
    }
    _op(backend.play);
  }

  /// `audio_engine.pause()`.
  void pause() => _op(backend.pause);

  // ── Listening along with a friend (F4) ──

  /// The listener's own queue from the song they were on, while a friend
  /// picks the songs; null otherwise.
  List<QueueEntry>? _own;
  bool _ownShuffle = false, _ownAutoplay = false;
  int _friendSet = -1;
  Duration _ownAt = Duration.zero;

  /// Whether a friend picks the songs now.
  bool get followsFriend => _own != null;

  /// Plays [row], the friend's song, from [at]. It stands alone: no shuffle,
  /// repeat or Auto-Play carries on behind it when it ends a moment before
  /// theirs does. The own queue is kept for [unfollow].
  void followSong(
    QueueEntry row, {
    required Duration at,
    required bool playing,
  }) {
    final next = [
      for (final r in queue.entries.skip(queue.currentIndex))
        if (!r.autoplay) r,
    ];
    if (_own case final own?) {
      // Songs the listener added meanwhile; the first is the friend's.
      if (_friendSet == _queueSet) own.addAll(next.skip(1));
    } else {
      _own = queue.shuffle ? [] : next;
      _ownAt = stopped ? position.value : livePosition;
      _ownShuffle = queue.shuffle;
      _ownAutoplay = autoplay?.enabled ?? false;
      if (_ownAutoplay) autoplay!.enabled = false;
      queue.shuffle = false;
    }
    _completedTerminal = false;
    queue.set([row], 0);
    _friendSet = ++_queueSet;
    _syncForCurrent();
    position.value = at;
    _queueMutated();
    _push(0, autoplay: playing, seekTo: at);
    notifyListeners();
  }

  /// The listener picks again: the song goes on, and what they had is next.
  /// If they chose something else meanwhile, that stays.
  void unfollow() {
    final own = _own;
    if (own == null) return;
    _own = null;
    _op(_sendRepeat);
    final chose = _friendSet != _queueSet;
    if (!chose && own.isNotEmpty) _apply(queue.extend(own));
    if (_ownShuffle) unawaited(shuffleLibrary());
    if (_ownAutoplay) {
      final ap = autoplay!..enabled = true;
      chose ? ap.start(currentPath) : ap.resume(currentPath);
    }
    notifyListeners();
  }

  /// Said when a button would change songs that a friend picks.
  static const friendPicks =
      'Your friend picks the songs. Leave to choose your own.';

  void next() {
    if (queue.isEmpty) return;
    if (followsFriend && _friendSet == _queueSet && queue.length == 1) {
      _messages.add(friendPicks);
      return;
    }
    _completedTerminal = false;
    if (_repeat == Repeat.one) {
      if (_needsPush || stopped) {
        _syncForCurrent();
        _push(queue.currentIndex, autoplay: true);
        return;
      }
      sought();
      _op(() async {
        await backend.seek(Duration.zero);
        await backend.play();
      });
      return;
    }
    var target = queue.neighbour(1, shuffleIndices);
    if (target == null && _repeat == Repeat.all) {
      target = (queue.shuffle && shuffleIndices.isNotEmpty)
          ? shuffleIndices.first
          : 0;
      target = target.clamp(0, queue.length - 1);
    }
    if (target != null) {
      playTrackAt(target);
      return;
    }
    if (continuesAtEnd) {
      autoplay?.onQueueDry();
    } else {
      stop();
    }
  }

  void previous() {
    if (followsFriend && _friendSet == _queueSet && queue.length == 1) {
      _messages.add(friendPicks);
      return;
    }
    // The player's own position when nothing is pending: [position] isn't
    // ticked in the background, where the notification's Previous lands.
    final at = (_pending > 0 || _needsPush || stopped)
        ? position.value
        : backend.position;
    if (at > const Duration(seconds: 3)) {
      seek(Duration.zero);
      return;
    }
    if (queue.isEmpty) return;
    _completedTerminal = false;
    final target = queue.neighbour(-1, shuffleIndices);
    if (target != null) playTrackAt(target);
  }

  /// Clamped half a second short of the end, so a scrub can't complete the
  /// track (which auto-advances: "scrubbing skips the song").
  void seek(Duration target) {
    sought();
    var t = target < Duration.zero ? Duration.zero : target;
    if (duration > Duration.zero) {
      final max = duration - const Duration(milliseconds: 500);
      if (t > max) t = max < Duration.zero ? Duration.zero : max;
    }
    // A deferred seek has no backend op to advance the handoff generation.
    // Count the intent even if repeated scrubs end at the original offset.
    if (_needsPush || stopped) {
      _gen++;
      position.value = t;
      return; // applied by the push on first play
    }
    // Under way first: who hears of the new position reads [livePosition].
    _op(() => backend.seek(t));
    position.value = t;
  }

  void seekBy(Duration delta) => seek(position.value + delta);

  void stop() {
    _op(backend.stop);
    _needsPush = true;
    stopped = true;
    queue.currentIndex = 0;
    playing = false;
    position.value = Duration.zero;
    duration = Duration.zero;
    notifyListeners();
  }

  void queueNext(Track t) => _apply(queue.queueNext(QueueEntry.fromTrack(t)));
  void queueLast(Track t) => _apply(queue.queueLast(QueueEntry.fromTrack(t)));

  /// A party guest's song: next, behind those guests sent before.
  Future<void> queueGuest(Track t) async {
    // The order after the edits before this one.
    await settled;
    _apply(queue.queueSoon(QueueEntry.fromTrack(t), shuffleIndices));
  }

  /// The rows to come, in the order they play.
  Iterable<QueueEntry> get comingUp {
    final order = shuffleIndices, rows = queue.entries;
    if (!queue.shuffle || order.length != rows.length) {
      return rows.skip(queue.currentIndex + 1);
    }
    return order
        .skip(order.indexOf(queue.currentIndex) + 1)
        .map((i) => rows[i]);
  }

  void queueLastMany(List<Track> ts) => _apply(
    queue.queueLastMany([for (final t in ts) QueueEntry.fromTrack(t)]),
  );

  // Entry-level queue edits (`audio_engine.set_queue`, `queue_last`,
  // `queue_next`, `queue_last_many`, `remove_from_queue`), for callers
  // (e.g. AssistantPlayer) that already hold engine-shaped rows.
  bool receivingFromComputer = false;

  // One lease covers lookup, consent and delivery in both directions. Transport
  // edits stay responsive and supersede the lease, including a seek on the
  // same row. Natural progress alone must not invalidate it.
  bool _movingOutput = false;

  /// Where the music is on its way to while it moves: true for the
  /// computer, false for this phone; null when it stays where it is.
  ValueListenable<bool?> get movingTo => _movingTo;
  final _movingTo = ValueNotifier<bool?>(null);

  /// Completes when the music isn't on its way anywhere: a change of the
  /// queue meanwhile would call the move off.
  Future<void> get arrived async {
    while (_movingTo.value != null) {
      final moved = Completer<void>();
      void tell() => moved.isCompleted ? null : moved.complete();
      _movingTo.addListener(tell);
      await moved.future;
      _movingTo.removeListener(tell);
    }
  }

  Future<T> moveOutput<T>(
    T busy,
    Future<T> Function(bool Function()) run, {
    bool toComputer = false,
    Future<void> Function()? before,
  }) async {
    if (_movingOutput || _disposed) return busy;
    _movingOutput = true;
    _movingTo.value = toComputer;
    try {
      // The queue may still change in this, not after it.
      if (before != null) await before();
    } catch (_) {
      _movingOutput = false;
      if (!_disposed) _movingTo.value = null;
      rethrow;
    }
    final gen = _gen, index = queue.currentIndex, wasPlaying = playing;
    final rows = List.of(queue.entries);
    final remote = computer;
    bool current() =>
        !_disposed &&
        _gen == gen &&
        index == queue.currentIndex &&
        playing == wasPlaying &&
        identical(computer, remote) &&
        listEquals(rows, queue.entries);
    try {
      return await run(current);
    } finally {
      _movingOutput = false;
      if (!_disposed) _movingTo.value = null;
    }
  }

  /// Stage playback before releasing the old output. On failure restore the
  /// backend inside the same op, before a newer skip or seek can run.
  Future<bool> takeFromComputer(
    List<QueueEntry> rows,
    Duration at, {
    required bool paused,
    required bool Function() cancelled,
    int start = 0,
    ComputerRemote? returningFrom,
    Future<void> Function()? stopRemote,
  }) async {
    if (rows.isEmpty || receivingFromComputer || cancelled() || _disposed) {
      return false;
    }
    final previous = List.of(queue.entries);
    final index = queue.currentIndex, shuffle = queue.shuffle;
    final pos = livePosition,
        resume = playing,
        loaded = !_needsPush && !stopped;
    final output = returningFrom ?? computer;
    receivingFromComputer = true;
    var accepted = false;
    final gen = _gen + 1;
    bool stale() =>
        _disposed ||
        _gen != gen ||
        cancelled() ||
        index != queue.currentIndex ||
        !listEquals(previous, queue.entries);
    bool exact() =>
        backend.currentIndex == start && backend.idAt(start) == rows[start].src;
    try {
      _op(() async {
        if (stale()) return;
        try {
          await backend.setPlaylist(
            rows,
            start,
            autoplay: false,
            shuffle: shuffle,
            inOrder: shuffle && _inOrder && returningFrom != null,
          );
          if (stale() || !exact()) return;
          if (at > Duration.zero) await backend.seek(at);
          if (stale() || !exact()) return;
          if (!paused) {
            output?.activatePhone(true);
            await backend.play();
          } else if (backend.playing) {
            await backend.pause();
          }
          if (stale() || !exact() || backend.playing == paused) return;
          if (stopRemote != null) {
            await stopRemote();
            if (stale() || !exact()) return;
          }
          if (returningFrom == null) {
            _queueSet++;
            queue.set(rows, start);
          } else {
            queue.currentIndex = start;
          }
          _needsPush = _inOrder = false;
          stopped = false;
          _completedTerminal = false;
          position.value = at;
          _syncForCurrent(keepPosition: true);
          accepted = true;
          output?.acceptedPhoneOutput();
          _queueMutated();
          // After a restart on the computer, restore() left this for now.
          if (returningFrom != null && (autoplay?.anchor.isEmpty ?? false)) {
            autoplay?.resume(currentPath);
          }
        } catch (_) {
          // The caller reports refusal and keeps its output.
        } finally {
          if (!accepted && !_disposed && _pushFloor <= gen) {
            output?.activatePhone(false);
            try {
              if (backend.playing) await backend.pause();
              if (loaded && previous.isNotEmpty) {
                await backend.setPlaylist(
                  previous,
                  index,
                  autoplay: false,
                  shuffle: shuffle,
                  keepListen: true,
                );
                if (pos > Duration.zero) await backend.seek(pos);
                if (resume && !stopped) await backend.play();
              } else {
                await backend.stop();
              }
            } catch (_) {
              _needsPush = true;
              await backend.stop();
            }
          }
        }
      });
      notifyListeners();
      await settled;
      return accepted;
    } finally {
      receivingFromComputer = false;
      if (!_disposed) {
        output?.activatePhone(false);
        notifyListeners();
      }
    }
  }

  void setQueueEntries(List<QueueEntry> rows, {int startIndex = 0}) =>
      _setQueue(rows, startIndex);
  void queueNextEntry(QueueEntry row) => _apply(queue.queueNext(row));
  void queueLastEntry(QueueEntry row) => _apply(queue.queueLast(row));
  void queueLastEntries(List<QueueEntry> rows) =>
      _apply(queue.queueLastMany(rows));

  void removeAt(int index) {
    if (index < 0 || index >= queue.length) return;
    final row = queue.entries[index];
    _apply(queue.removeAt(index));
    if (row.autoplay) autoplay?.reject(row.path);
  }

  /// library.py `_enqueue_network_tracks` (the selection bar's Play and Add
  /// to Queue): an ordered block. [replace] plays it now, non-destructively:
  /// shuffle order off, the block right after the playing row and a jump to
  /// its head, so the rest of the queue and auto-play survive. Otherwise it
  /// is Add to Queue (last of the listener's picks), without a jump. An empty
  /// queue just becomes the block. Returns how many tracks went in.
  int playBlock(List<Track> tracks, {required bool replace}) {
    final rows = [
      for (final t in tracks)
        if (t.playPath.isNotEmpty) QueueEntry.fromTrack(t),
    ];
    if (rows.isEmpty) return 0;
    if (replace && queue.shuffle) disableShuffleOrder();
    if (queue.isEmpty) {
      _setQueue(rows, 0);
    } else if (replace) {
      final start = queue.currentIndex + 1;
      insertAfter(rows);
      if (computer?.active == true) {
        unawaited(selectQueueRow(start));
      } else if (_needsPush || stopped) {
        // Nothing loaded to skip in: load the queue at the block.
        _completedTerminal = false;
        queue.currentIndex = start;
        _syncForCurrent();
        _push(start, autoplay: true);
        notifyListeners();
      } else {
        playTrackAt(start);
      }
    } else {
      _apply(queue.queueLastMany(rows));
    }
    return rows.length;
  }

  /// A song this phone hasn't got, streamed from the device that has it
  /// (5.0 D2.5): played now, right after the playing row, or queued next
  /// when [next]. False when it has no song id.
  bool playStreamed(Track t, {bool next = false}) {
    final uid = t.songUid;
    if (uid == null || uid.isEmpty) return false;
    final row = QueueEntry.fromTrack(t).withTags({'path': streamPath(uid)});
    if (next) {
      _apply(queue.queueNext(row));
      return true;
    }
    if (queue.shuffle) disableShuffleOrder();
    if (queue.isEmpty) {
      _setQueue([row], 0);
    } else {
      final start = queue.currentIndex + 1;
      insertAfter([row]);
      if (_needsPush || stopped) {
        _completedTerminal = false;
        queue.currentIndex = start;
        _syncForCurrent();
        _push(start, autoplay: true);
        notifyListeners();
      } else {
        playTrackAt(start);
      }
    }
    return true;
  }

  /// main.py `_delete_track`'s queue half: stop if [path] is playing, then
  /// drop every row of it.
  void removePath(String path) {
    if (path.isEmpty) return;
    if (!stopped && currentPath == path) stop();
    final rows = [
      for (final (i, r) in queue.entries.indexed)
        if (r.path == path) i,
    ];
    if (rows.isNotEmpty) removeIndices(rows);
  }

  /// Remove one row (identity: the same song can be queued twice).
  /// Removing a recommendation is a "not this" for the current station,
  /// reported after the removal so the top-up sees the gap.
  QueueUndo? removeRow(QueueEntry row) {
    final i = queue.indexOfRow(row);
    if (i == null) return null;
    final undo = QueueUndo._(
      queue.note([i]),
      _queueSet,
      title: row.title,
      refused: row.autoplay ? row.path : null,
    );
    _apply(queue.removeAt(i));
    if (row.autoplay) autoplay?.reject(row.path);
    return undo;
  }

  // Engine edits auto-play makes (audio_engine.remove_indices,
  // queue_after_current, replace_rows, queue_extend).
  void removeIndices(List<int> indices) => _apply(queue.removeIndices(indices));
  void insertAfter(List<QueueEntry> rows, {int? afterIndex}) =>
      _apply(queue.insertAfterCurrent(rows, afterIndex: afterIndex));
  void replaceRows(List<int> indices, List<QueueEntry> rows) =>
      _apply(queue.replaceRows(indices, rows));
  void extend(List<QueueEntry> rows) => _apply(queue.extend(rows));

  /// A one-line message for the snackbar.
  void say(String message) => _messages.add(message);

  /// `audio_engine.is_shuffle = value`: switch play order in place without
  /// swapping the library queue for the set-aside one (unlike [toggleShuffle]).
  /// Turning it on turns Auto-Play off: only one of them orders the queue.
  void setShuffleOrder(bool value) {
    if (value && (autoplay?.enabled ?? false)) autoplay!.setMode(false);
    if (queue.shuffle == value) return;
    queue.shuffle = value;
    unawaited(prefs.set('is_shuffle', value));
    if (computer?.active == true) {
      if (value) _swapQueue(List.of(queue.entries), queue.currentIndex);
      return notifyListeners();
    }
    _op(() => backend.setShuffle(value));
    notifyListeners();
  }

  /// `audio_engine.is_shuffle = False`: play order back to queue order,
  /// keeping the queue (auto-play turning on).
  void disableShuffleOrder() => setShuffleOrder(false);

  /// Moves a row. A recommendation moved among the listener's own picks
  /// ([pick]) becomes one of them, so Auto-Play no longer replaces it.
  void moveRow(int from, int to, {bool pick = false}) {
    if (pick && queue.entries[from].autoplay) {
      queue.replace(from, queue.entries[from].asQueued());
    }
    _apply(queue.move(from, to));
  }

  /// Empties the queue and stops. The queue sheet's Clear is [clearNext].
  void clearQueue() => _apply(queue.clear());

  /// Whether [clearNext] has anything to take out.
  bool get canClearNext => queue.clearable().isNotEmpty;

  /// Takes out what is still to come and leaves the playing song alone.
  /// Null when there was nothing to clear.
  QueueUndo? clearNext() {
    final rows = queue.clearable();
    if (rows.isEmpty) return null;
    final undo = QueueUndo._(queue.note(rows), _queueSet);
    removeIndices(rows);
    return undo;
  }

  /// Whether [undo] still belongs to this queue: playing something else
  /// replaces the queue, and the old songs have no place in the new one.
  bool canUndo(QueueUndo undo) => !undo._used && undo._set == _queueSet;

  void undoRemoval(QueueUndo undo) {
    if (!canUndo(undo)) return;
    undo._used = true;
    if (undo._refused case final path?) autoplay?.forgive(path);
    _apply(queue.putBack(undo._rows));
    // A shuffled player scatters new rows over its whole order, the played
    // part included. A fresh order puts them all ahead again.
    if (queue.shuffle && !_needsPush) _op(() => backend.setShuffle(true));
  }

  /// `_toggle_shuffle_async`. On: the current queue is set aside
  /// (.cache/queue_regular.json) and the whole library plays shuffled,
  /// starting from the current track. Off: the set-aside queue comes back,
  /// positioned on the current track.
  Future<void> toggleShuffle() async {
    final on = !queue.shuffle;
    if (on && (autoplay?.back?.shuffled ?? false)) {
      // On another route, taken while shuffling: this is the way back.
      return autoplay!.goBack();
    }
    if (on && (autoplay?.enabled ?? false)) autoplay!.setMode(false);
    if (on) {
      unawaited(_savePartition('queue_regular.json'));
      return shuffleLibrary();
    }
    unawaited(prefs.set('is_shuffle', false));
    final cur = queue.current;
    unawaited(_savePartition('queue_shuffle.json'));
    final regular = await store.loadPartition('queue_regular.json');
    queue.shuffle = false;
    if (regular == null || regular.queue.isEmpty) {
      if (computer?.active != true) _op(() => backend.setShuffle(false));
      notifyListeners();
      return;
    }
    final rows = List.of(regular.queue);
    var found = cur == null ? -1 : rows.indexWhere((t) => t.path == cur.path);
    if (found < 0) {
      found = regular.index.clamp(0, rows.length);
      if (cur != null) rows.insert(found, cur);
    }
    _swapQueue(rows, found);
  }

  /// The whole library, shuffled, from the current track on. The queue it
  /// replaces is [toggleShuffle]'s to keep.
  Future<void> shuffleLibrary() async {
    final lib = [
      for (final t in await libraryTracks()) QueueEntry.fromTrack(t),
    ];
    // Auto-Play was turned on while the library was read: it was asked last.
    if (_disposed || (autoplay?.enabled ?? false)) return;
    final cur = queue.current;
    unawaited(prefs.set('is_shuffle', true));
    queue.shuffle = true;
    if (lib.isEmpty) {
      if (computer?.active != true) _op(() => backend.setShuffle(true));
      notifyListeners();
      return;
    }
    var found = 0;
    if (cur != null) {
      found = lib.indexWhere((t) => t.path == cur.path);
      if (found < 0) {
        lib.insert(0, cur);
        found = 0;
      }
    }
    _swapQueue(lib, found);
    unawaited(_savePartition('queue_shuffle.json'));
  }

  void cycleRepeat() {
    _repeat = Repeat.values[(_repeat.index + 1) % Repeat.values.length];
    _op(_sendRepeat);
    unawaited(prefs.set('repeat_mode', _repeat.name));
    notifyListeners();
  }

  /// Called from the app's lifecycle listener.
  void setForeground(bool foreground) {
    if (_foreground == foreground) return;
    _foreground = foreground;
    _onScreen.value = foreground;
    computer?.setForeground(foreground);
    if (foreground) {
      // Nothing was ticked while hidden.
      _onBackendChange();
      if (!playing) {
        position.value = livePosition;
      }
    } else {
      // Nothing may refill auto-play while hidden for long: queue enough to
      // ride it out.
      if (computer?.active != true) autoplay?.prefillForBackground();
      unawaited(_savePosition());
    }
    _syncTicker();
  }

  // ── queue → backend ──────────────────────────────────────────────────────

  bool _completedTerminal = false;
  bool _needsPush = false;
  Object? _autoplayHeld, _routeBack;

  /// Counts the queues there have been, for [canUndo].
  int _queueSet = 0;

  void _setQueue(List<QueueEntry> rows, int start) {
    _queueSet++;
    _completedTerminal = _inOrder = false;
    final change = queue.set(rows, start);
    _syncForCurrent();
    _queueMutated();
    if (change is Reload) _push(change.start, autoplay: true);
  }

  /// Replaces the queue around the track that is playing without
  /// interrupting it (shuffle on/off). Flet's set_queue here restarted the
  /// track from 0:00 and started playback even when paused; the port keeps
  /// the position and the play/pause state (PORT_MAP §7).
  void _swapQueue(List<QueueEntry> rows, int start) {
    if (computer case final c? when c.active) {
      // The computer plays rows as they lie, so they are shuffled here.
      final now = rows[start];
      final to = queue.shuffle
          ? [now, ...rows.where((r) => !identical(r, now)).toList()..shuffle()]
          : rows;
      followComputer(queue.shuffle ? 0 : start, rows: to, fresh: true);
      return c.queueEdited();
    }
    _queueSet++;
    _inOrder = false;
    final keep = position.value;
    final wasPlaying = playing;
    final change = queue.set(rows, start);
    _queueMutated();
    notifyListeners();
    if (change is Reload) {
      _push(change.start, autoplay: wasPlaying, seekTo: keep, keepListen: true);
    }
  }

  void _apply(QueueChange change) {
    switch (change) {
      case NoChange():
        return;
      case Emptied():
        stop();
      case Reload(:final start):
        _completedTerminal = false;
        _syncForCurrent();
        _push(start, autoplay: true);
      case Splice(:final edits):
        // Removing the playing row moves the shown track along with the
        // player (provisional; the player's index is adopted after the op).
        _syncForCurrent(keepPosition: true);
        // Nothing is loaded (stopped, or a restored track missing on disk):
        // the first play pushes the whole queue, edits included.
        if (!_needsPush) _op(() => backend.splice(edits));
      case Move(:final from, :final to):
        if (!_needsPush) _op(() => backend.move(from, to));
    }
    _queueMutated();
    notifyListeners();
    // The computer has the queue while it plays: it changes there too.
    computer?.queueEdited();
  }

  int _gen = 0;
  int _pushFloor = 0;
  int _pending = 0;
  bool _opFailed = false;
  Future<void> _chain = Future.value();

  /// Queue one backend op. Ops run in submission order; an op submitted
  /// before the newest full push is skipped (the push already contains it).
  void _op(Future<void> Function() body, {bool push = false}) {
    final gen = ++_gen;
    if (push) _pushFloor = gen;
    _pending++;
    _chain = _chain.then((_) async {
      try {
        if (gen >= _pushFloor) await body();
      } catch (e) {
        debugPrint('PlayerController: native op failed: $e');
        _opFailed = true;
      } finally {
        _pending--;
        if (_pending == 0) _reconcile();
      }
    });
  }

  Repeat? _sentRepeat;

  /// Repeat as it is now, to the player. Every push sends it too, as it
  /// replaces the ops waiting before it.
  Future<void> _sendRepeat() async {
    final r = followsFriend ? Repeat.none : _repeat;
    if (r == _sentRepeat) return;
    await backend.setRepeat(r);
    _sentRepeat = r;
  }

  void _push(
    int start, {
    required bool autoplay,
    Duration seekTo = Duration.zero,
    bool keepListen = false,
  }) {
    _needsPush = false;
    stopped = false;
    final rows = List.of(queue.entries);
    final shuffle = queue.shuffle, inOrder = shuffle && _inOrder;
    _inOrder = false;
    _op(push: true, () async {
      await _sendRepeat();
      await backend.setPlaylist(
        rows,
        start,
        autoplay: autoplay,
        shuffle: shuffle,
        inOrder: inOrder,
        keepListen: keepListen,
      );
      if (seekTo > Duration.zero) await backend.seek(seekTo);
    });
  }

  void _skip(int index) => _op(() => backend.skipTo(index));

  /// After the op chain drains: the two playlists must agree. A mismatch
  /// means an op failed or was lost; re-push.
  void _reconcile() {
    final failed = _opFailed;
    _opFailed = false;
    if (queue.isEmpty || _needsPush) return;
    if (failed) {
      _resync('queue op failed');
    } else if (backend.length != queue.length) {
      _resync(
        'native playlist has ${backend.length} rows, queue has ${queue.length}',
      );
    } else {
      _onBackendChange();
    }
  }

  static const _resyncCooldown = Duration(seconds: 30);
  static const _verifyDelay = Duration(milliseconds: 1500);
  DateTime? _lastResync;
  bool _resyncDeferred = false;
  bool _verifyPending = false;

  /// `_resync_native`: re-push the whole queue, keeping the audible track
  /// (found by [playingSrc]) and its position. Rate-limited so a fault that
  /// survives the repair can't become a reload loop; a repair inside the
  /// cooldown is deferred, never dropped.
  void _resync(String reason, {String? playingSrc}) {
    if (queue.isEmpty) return;
    final now = DateTime.now();
    final last = _lastResync;
    if (last != null && now.difference(last) < _resyncCooldown) {
      if (_resyncDeferred) return;
      _resyncDeferred = true;
      final floor = _pushFloor;
      debugPrint('PlayerController: divergence ($reason); repair deferred');
      Timer(_resyncCooldown - now.difference(last), () {
        _resyncDeferred = false;
        if (_pushFloor != floor) return; // a push since then re-synced
        _resync(
          '$reason, deferred',
          playingSrc: backend.idAt(backend.currentIndex),
        );
      });
      return;
    }
    _lastResync = now;
    var start = queue.currentIndex;
    var pos = position.value;
    if (playingSrc != null) {
      final found = queue.findSrc(playingSrc, start);
      if (found == null) {
        pos = Duration.zero; // the audible track isn't ours
      } else {
        start = found;
      }
    }
    debugPrint(
      'PlayerController: divergence ($reason); re-pushing ${queue.length} rows at $start',
    );
    if (start != queue.currentIndex) {
      queue.currentIndex = start;
      _syncForCurrent();
    }
    _push(start, autoplay: playing, seekTo: pos, keepListen: true);
  }

  // ── backend → state ──────────────────────────────────────────────────────

  void _onBackendChange() {
    // A staged decoder can report play before the transfer is accepted.
    // It must not clear a deferred queue or replace its saved seek. The
    // committed playlist is reconciled once the op drains.
    if (receivingFromComputer && _pending > 0 && _needsPush) return;
    final wasCompleted = processing == Processing.completed;
    final wasActive = processing != Processing.idle;
    playing = backend.playing;
    processing = backend.processing;
    if (!_inOrder) shuffleIndices = backend.shuffleIndices;
    final d = backend.duration;
    if (d != null && d > Duration.zero) duration = d;

    if (processing == Processing.completed && !wasCompleted) {
      // A finite queue ran out (repeat-all never completes: the player loops).
      playing = false;
      if (continuesAtEnd && autoplay != null) {
        autoplay!.onQueueDry();
      } else {
        _completedTerminal = true;
      }
    }

    if (wasActive &&
        processing == Processing.idle &&
        !playing &&
        _pending == 0 &&
        queue.isNotEmpty) {
      // Stopped outside the controller (notification stop button, swiped-away
      // notification, 10-minute idle release, or player gave up on errors).
      // Force a fresh push on the next play/skip instead of sending commands
      // to an idle/released session.
      stopped = true;
      _needsPush = true;
    } else if (playing && stopped) {
      // Resumed externally (e.g. headset/lockscreen Play button).
      stopped = false;
      _needsPush = false;
    }

    if (_pending == 0 && !_needsPush) _mirrorIndex();

    // Paused, the ticker is off: a seek from outside the app (the
    // notification, lock screen, car) moved the player and the slider
    // stayed where it was. Not while an op of ours is in flight, so our own
    // seek isn't undone by an event from before it.
    if (!playing &&
        _pending == 0 &&
        !_needsPush &&
        processing == Processing.ready) {
      position.value = backend.position;
    }

    final cur = queue.current;
    if (cur != null) art = backend.artFor(cur.src);
    _syncTicker();
    if (_sight != _told) return notifyListeners();
    // Only the time or the buffer moved, which happens several times a second
    // while a song loads. What shows or follows the time listens to
    // [position]; the pages needn't be built again.
    if (playing) position.value = livePosition;
  }

  /// All that listeners can see of what the player reports, its time aside.
  Object get _sight => (
    playing,
    processing,
    advancing,
    stopped,
    duration,
    art,
    // The next cover is made ready as soon as it is known.
    switch (queue.next(shuffleIndices)) {
      final next? => backend.artFor(next.src),
      null => null,
    },
    identityHashCode(shuffleIndices),
    queue.currentIndex,
    identityHashCode(queue.current),
  );

  /// [_sight] when the listeners were last told.
  Object? _told;

  /// `_mirror_native`: adopt the player's row when it is the one it says is
  /// playing; a mismatch is re-checked after a beat before it counts.
  void _mirrorIndex() {
    final idx = backend.currentIndex;
    if (idx == null || queue.isEmpty) return;
    final src = backend.idAt(idx);
    if (src == null) return;
    if (idx >= queue.length || queue.entries[idx].src != src) {
      if (_verifyPending) return;
      _verifyPending = true;
      Timer(_verifyDelay, () {
        _verifyPending = false;
        if (_pending > 0 || _needsPush || queue.isEmpty) return;
        final i = backend.currentIndex;
        final s = backend.idAt(i);
        if (i == null || s == null) return;
        if (i < queue.length && queue.entries[i].src == s) {
          _mirrorIndex();
        } else {
          _resync('playing track is not the mirrored queue row', playingSrc: s);
        }
      });
      return;
    }
    if (idx != queue.currentIndex) {
      queue.currentIndex = idx;
      _syncForCurrent();
      unawaited(_savePosition());
    }
  }

  void _onFailure(PlaybackFailure f) {
    if (f.action == 'paused') {
      _messages.add(f.message);
      return;
    }
    final name = f.title.isEmpty ? 'a track' : '“${f.title}”';
    _messages.add(
      f.action == 'skipped'
          ? "Couldn't play $name. Skipped to the next track."
          : "Playback stopped: couldn't play $name or the tracks after it.",
    );
  }

  /// `_sync_metadata_for_current`: a new current row shows from 0:00 with
  /// its own duration until the decoder reports.
  void _syncForCurrent({bool keepPosition = false}) {
    _endPlayFrom();
    final cur = queue.current;
    _show(cur);
    _trackChanged(cur?.path);
    if (!keepPosition) {
      sought();
      position.value = Duration.zero;
    }
    if (cur != null) {
      duration = _secs(cur.duration);
      art = backend.artFor(cur.src);
    }
    _applyDsp();
    notifyListeners();
  }

  // ── the EQ, read again as each song starts ───────────────────────────────

  String? _dspPath;
  int _dspGen = 0;

  /// `reapply_dsp`, run when the playing row changes (Flet: from
  /// `_sync_metadata_for_current`). Here it also follows background
  /// auto-advance, which the Flet session missed while torn down.
  void _applyDsp() {
    final loadCfg = dspConfig;
    final cur = queue.current;
    if (loadCfg == null || cur == null || cur.path == _dspPath) return;
    _dspPath = cur.path;
    final gen = ++_dspGen;
    () async {
      try {
        final gains = baseEq(await loadCfg());
        if (gen != _dspGen || _disposed) return;
        await backend.setEqGains(gains);
      } catch (e) {
        debugPrint('PlayerController: applying the EQ failed: $e');
      }
    }();
  }

  String? _changedPath;

  /// `autoplay.on_track_changed` when the current path moves, run once the
  /// edit that moved it has finished (Flet's engine observer).
  void _trackChanged(String? path) {
    if (path == null || path == _changedPath) return;
    _changedPath = path;
    onTrackChange?.call(path);
    if (autoplay != null) {
      scheduleMicrotask(() => autoplay?.onTrackChanged(path));
    }
  }

  void _show(QueueEntry? row) {
    if (row != null) {
      _lastShown = row;
      stopped = false;
    }
  }

  void _syncTicker() {
    final want = playing && _foreground;
    if (want && _ticker == null) {
      position.value = livePosition;
      _tickAtNextSecond();
    } else if (!want && _ticker != null) {
      _ticker!.cancel();
      _ticker = null;
      position.value = livePosition;
    }
  }

  /// Once a second, just as the song's own seconds turn, so "1:43" isn't
  /// shown up to a second late.
  void _tickAtNextSecond([Duration? last]) {
    final at = livePosition;
    // Standing still (buffering): an ordinary second.
    final wait = at == last ? 1000 : 1000 - at.inMilliseconds % 1000 + 5;
    _ticker = Timer(Duration(milliseconds: wait), () {
      position.value = livePosition;
      _tickAtNextSecond(at);
    });
  }

  // ── persistence ──────────────────────────────────────────────────────────

  Timer? _queueSave;
  Timer? _posLoop;

  /// on_queue_mutated → `_schedule_queue_save`: coalesced over 400 ms.
  void _queueMutated() {
    _queueSave?.cancel();
    _queueSave = Timer(const Duration(milliseconds: 400), () {
      unawaited(saveQueue());
    });
  }

  Future<void> saveQueue() {
    final own = _keptOwn;
    return store.saveQueueState(
      queue: List.of(own ?? queue.entries),
      index: own != null ? 0 : queue.currentIndex,
      position: _s(own != null ? _ownAt : position.value),
      duration: own != null ? own.first.duration : _s(duration),
      autoplayHeld: autoplay != null ? autoplay!.heldJson : _autoplayHeld,
      routeBack: autoplay != null ? autoplay!.back?.toJson() : _routeBack,
    );
  }

  /// The listener's own queue while a friend picks the songs: what the next
  /// start of the app finds, not the friend's song.
  List<QueueEntry>? get _keptOwn {
    final own = _own;
    return own != null && own.isNotEmpty && _friendSet == _queueSet
        ? own
        : null;
  }

  Future<void> _savePosition() async {
    if (_keptOwn == null) await _savePositionHere();
  }

  Future<void> _savePositionHere() => store.savePosition(
    queue: List.of(queue.entries),
    index: queue.currentIndex,
    position: _s(position.value),
    duration: _s(duration),
  );

  Future<void> _savePartition(String name) => store.savePartition(
    name,
    queue: List.of(queue.entries),
    index: queue.currentIndex,
    position: _s(position.value),
    duration: _s(duration),
  );

  /// `_position_save_loop`: every 10 s of play, when the track or the
  /// position (by 5 s+) moved. A ~150-byte write; the queue isn't rewritten.
  void _positionSaveLoop() {
    String? lastPath;
    var lastPos = -10.0;
    _posLoop = Timer.periodic(const Duration(seconds: 10), (_) {
      if (queue.isEmpty || !playing || _pending > 0 || _needsPush) return;
      final pos = _s(backend.position);
      final path = queue.current?.path;
      if (path == lastPath && (pos - lastPos).abs() < 5.0) return;
      lastPath = path;
      lastPos = pos;
      position.value = backend.position;
      unawaited(_savePosition());
    });
  }

  static Duration _secs(double s) =>
      Duration(microseconds: (s * Duration.microsecondsPerSecond).round());
  static double _s(Duration d) =>
      d.inMicroseconds / Duration.microsecondsPerSecond;

  /// Whether something pressed is still being carried out ([settled]).
  bool get settling => _pending > 0;

  /// Completes when every queued backend op has run.
  Future<void> get settled async {
    while (true) {
      final c = _chain;
      await c;
      if (identical(c, _chain)) return;
    }
  }

  /// Settles the ops, then writes the queue and waits for every file write.
  Future<void> flush() async {
    await settled;
    _queueSave?.cancel();
    await saveQueue();
    await prefs.flush();
    await store.flush();
  }

  bool _disposed = false;

  @override
  void notifyListeners() {
    if (_disposed) return;
    _told = _sight;
    super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    backend.remoteControls = null;
    _changesSub?.cancel();
    _failSub?.cancel();
    _listenSub?.cancel();
    _ticker?.cancel();
    _queueSave?.cancel();
    _posLoop?.cancel();
    position.dispose();
    seeks.dispose();
    swaps.dispose();
    _onScreen.dispose();
    _messages.close();
    super.dispose();
  }
}
