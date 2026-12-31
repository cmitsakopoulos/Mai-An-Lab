import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/widgets.dart';
import 'package:just_audio/just_audio.dart';
import 'package:mai_an_core/song_match.dart' show kArtChosen;
import 'package:maian_native/maian_native.dart';

import '../library/library_pictures.dart';
import '../library/song_cover.dart' show SongCovers;
import '../stream/stream_path.dart';
import 'dsp.dart';
import 'ios_audio_activation.dart';
import 'play_queue.dart';
import 'playback_backend.dart';
import 'queue_entry.dart';

/// Starts the media service (notification, lockscreen, headset buttons) with
/// the mobile audio session configuration.
///
/// The stock Equalizer is built only where DynamicsProcessing is missing
/// (below Android 9). Built anyway, it can fail to exist when a play comes
/// before the player has its audio session (the app restarted mid-playback
/// by an update, a computer sending play at once), and just_audio then
/// fails every play of that process.
Future<AudioPlayerHandler> startAudioService() async {
  final stockEq = Platform.isAndroid && !await MaianNative.eqHasDynamics();
  return _initAudioService(stockEq);
}

Future<AudioPlayerHandler> _initAudioService(bool stockEq) async {
  late final AudioPlayerHandler local;
  await AudioService.init<AudioHandler>(
    builder: () {
      local = AudioPlayerHandler(stockEq: stockEq);
      return local.systemOutput ?? local;
    },
    config: const AudioServiceConfig(
      // Same channel id as the Flet app: after cutover the user's notification
      // settings for it carry over.
      androidNotificationChannelId:
          'com.example.flet_audio_service.channel.audio',
      androidNotificationChannelName: 'Audio Playback',
      // false: EVERY playing→paused edge would otherwise drop the foreground and
      // the wakelock, including the ones nobody chose (a transient focus loss, a
      // playlist reload). The backgrounded app was then frozen, and getting the
      // foreground back from the background is refused on Android 12+. The
      // handler's idle timer releases the service after a long pause instead.
      androidStopForegroundOnPause: false,
      // Monochrome, shipped by the shared Kotlin plugin (res/drawable).
      androidNotificationIcon: 'drawable/ic_stat_playback',
      artDownscaleWidth: 512,
      artDownscaleHeight: 512,
    ),
  );
  return local;
}

/// The Flet extension's AudioPlayerHandler (flet_audio_service.dart, from
/// line 1122), lifted with the Flet bridge removed. Behaviour is unchanged:
/// resume record, play ledger, now-playing art, skip-on-error, idle release,
/// audio focus. What the Flet `FletAudioService` wrapper did (serialised ops,
/// epochs, events to Python) is now the player controller's job, in the same
/// isolate, so it needs no protocol.
class AudioPlayerHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler
    implements PlaybackBackend {
  // The app always controls its own decoder directly. System commands
  // follow the active output instead, even while the app is hidden.
  late final SwitchAudioHandler? systemOutput = Platform.isIOS
      ? SwitchAudioHandler(this)
      : null;

  /// [stockEq]: build the stock Equalizer, the EQ's fallback on devices
  /// without DynamicsProcessing (see [startAudioService]).
  AudioPlayerHandler({this.stockEq = false}) {
    final effects = <AndroidAudioEffect>[];
    if (Platform.isAndroid) {
      if (stockEq) effects.add(_equalizer);
    }
    if (Platform.isAndroid && stockEq) {
      // It starts off so the two never stack (see _attachEq).
      _equalizer.setEnabled(false);
      _equalizer.parameters
          .then((p) {
            _equalizerParams = p;
            // Gains set before the bands were known (the first track's DSP
            // at startup) land now instead of being dropped.
            _applyStockEq();
            return p.bands;
          })
          .catchError((Object e) {
            debugPrint('AudioPlayerHandler: equalizer parameters failed: $e');
            return <AndroidEqualizerBand>[];
          });
    }
    _player = AudioPlayer(
      // On iOS, use one interruption listener and one session activation.
      // Otherwise just_audio can resume the phone behind the Mac remote.
      handleInterruptions: !Platform.isIOS,
      handleAudioSessionActivation: !Platform.isIOS,
      audioPipeline: AudioPipeline(androidAudioEffects: effects),
    );
    if (Platform.isAndroid) {
      _player.androidAudioSessionIdStream
          .where((id) => id != null && id != 0)
          .distinct()
          .listen((id) => unawaited(_attachEq(id!)));
    }

    // NOT `.pipe(playbackState)`: that holds an addStream open on the subject
    // for the handler's whole life, and any other add() (ours, or
    // audio_service's own on stop/skip) then throws.
    _player.playbackEventStream
        .map(_transformEvent)
        .listen(
          (state) {
            if (!playbackState.isClosed) playbackState.add(state);
          },
          onError: (Object e, StackTrace st) {
            debugPrint('AudioPlayerHandler: playbackState transform error: $e');
          },
        );

    // just_audio says this again on every playback event, up to several times
    // a second while a song loads. The queue goes to the system whole (350 kB
    // for a shuffled library of 1,200 songs), so only when it changed.
    SequenceState? was;
    _player.sequenceStateStream.listen((state) {
      final before = was;
      was = state;
      final sameQueue =
          before != null &&
          identical(before.sequence, state.sequence) &&
          identical(before.shuffleIndices, state.shuffleIndices) &&
          before.shuffleModeEnabled == state.shuffleModeEnabled;
      if (!sameQueue) {
        // whereType: a source with a null/non-MediaItem tag (mid-load
        // sequence swap) would otherwise throw and kill this listener for
        // good.
        queue.add(
          state.effectiveSequence
              .map((source) => source.tag)
              .whereType<MediaItem>()
              .toList(),
        );
      }
      final same = sameQueue && before.currentIndex == state.currentIndex;
      final current = state.currentSource?.tag;
      if (current is MediaItem) {
        if (!same) mediaItem.add(_decorate(current));
        _ledgerOnItem(current);
        // Keyed by item, not index: a reload can keep the index and change
        // the item, and a splice above the playing row the reverse.
        if (current.id != _resumeSrc) {
          _resumeSrc = current.id;
          _saveResume();
        }
        _ensureArt(current);
        final next = _player.nextIndex;
        final seq = _player.sequence;
        if (next != null && next < seq.length) {
          final nextTag = seq[next].tag;
          if (nextTag is MediaItem) {
            _ensureArt(nextTag);
            // The next song, when it streams, is fetched ahead (D2.5).
            if (streamedSong(nextTag.id) case final uid?) {
              _fetchAhead(uid, again: !same);
            }
          }
        }
      }
      _changed();
    });

    // Play ledger inputs. The clock runs only while audio is actually audible
    // (playing AND ready), so pauses, buffering stalls and the post-queue
    // `completed` state (where `playing` stays true) are not counted.
    _player.playerStateStream.listen((s) {
      _ledgerCounting = s.playing && s.processingState == ProcessingState.ready;
      if (_ledgerCounting) {
        _ledgerClock.start();
      } else {
        _ledgerClock.stop();
      }
      // Before the ledger's early return: a repair reload's pause still moves
      // the resume point.
      if (s.playing != _resumePlaying) {
        _resumePlaying = s.playing;
        _saveResume();
      }
      _syncIdleStop(s);
      _changed();
      if (s.processingState == ProcessingState.idle && _ledgerHold) return;
      if (s.processingState == ProcessingState.completed ||
          s.processingState == ProcessingState.idle) {
        _ledgerFinalize();
      }
    });

    // A loop (repeat-one, or repeat-all over one item) replays the SAME item,
    // so the sequence listener sees no change; autoAdvance onto the ledger's
    // own item is the only signal that a fresh listen began.
    _player.positionDiscontinuityStream.listen((d) {
      _changed();
      if (d.reason != PositionDiscontinuityReason.autoAdvance) return;
      final tag = _player.sequenceState.currentSource?.tag;
      if (tag is MediaItem && tag.id == _ledgerItem?.id) {
        _ledgerFinalize();
        _ledgerOnItem(tag);
      }
    });

    _player.currentIndexStream.distinct().listen((_) => _changed());
    _player.durationStream.listen((d) {
      _realDuration(d);
      _changed();
    });

    _player.errorStream.listen(_onPlayerError);
    _player.processingStateStream.listen((state) {
      if (state == ProcessingState.ready) _errorsInRow = 0;
      // A new load after giving up (the user picked another track) starts a
      // fresh count.
      if (state == ProcessingState.loading && _gaveUpOnError) {
        _gaveUpOnError = false;
        _errorsInRow = 0;
      }
    });

    _initAudioSession();
  }

  final bool stockEq;
  final _equalizer = AndroidEqualizer();
  late final AudioPlayer _player;
  AndroidEqualizerParameters? _equalizerParams;

  /// The playlist's shuffle order, kept so [swapSource] can put the new
  /// source where the old one was.
  QueueShuffleOrder _order = QueueShuffleOrder();

  // ignore: deprecated_member_use
  late ConcatenatingAudioSource _playlist = ConcatenatingAudioSource(
    children: [],
    useLazyPreparation: true,
    shuffleOrder: _order,
  );

  final _changes = StreamController<void>.broadcast(sync: true);
  final _failures = StreamController<PlaybackFailure>.broadcast();

  void _changed() {
    if (!_changes.isClosed) _changes.add(null);
  }

  // ── PlaybackBackend ───────────────────────────────────────────────────────

  @override
  Stream<void> get changes => _changes.stream;
  @override
  Stream<PlaybackFailure> get failures => _failures.stream;

  final _listens = StreamController<Listen>.broadcast();
  @override
  Stream<Listen> get listens => _listens.stream;
  @override
  bool get playing => _player.playing;
  @override
  Processing get processing =>
      Processing.values.byName(_player.processingState.name);
  @override
  Duration get position => _player.position;
  @override
  Duration? get duration => _player.duration;

  /// See [PlayerController.liveBitrate].
  Future<int?> currentBitrate() => _player.currentBitrate();
  @override
  int? get currentIndex => _player.currentIndex;
  @override
  List<int> get shuffleIndices =>
      _player.shuffleModeEnabled ? _player.shuffleIndices : const [];
  @override
  int get length => _playlist.children.length;
  @override
  String? artFor(String src) => _artById[src]?.toFilePath();
  @override
  Future<void> findArt(QueueEntry row) => _ensureArt(mediaItemFor(row));

  @override
  void setPaths({required String ledgerPath, required String resumePath}) {
    setPlayLogPath(ledgerPath);
    setResumePath(resumePath);
  }

  @override
  Future<void> setPlaylist(
    List<QueueEntry> items,
    int start, {
    required bool autoplay,
    bool? shuffle,
    bool inOrder = false,
    bool keepListen = false,
  }) async {
    if (shuffle != null) await _player.setShuffleModeEnabled(shuffle);
    await _setPlaylist(
      [for (final e in items) mediaItemFor(e)],
      start,
      inOrder: inOrder,
      keepListen: keepListen,
      autoplay: autoplay,
    );
    // Not awaited: just_audio's play() completes only when playback pauses or
    // ends, which would hold up the caller (and its op chain) for the whole
    // track.
    if (autoplay) unawaited(play());
  }

  @override
  Future<void> splice(List<SpliceEdit> edits) => _spliceQueue(edits);

  @override
  Future<void> move(int from, int to) => moveQueueItem(from, to);

  @override
  Future<void> skipTo(int index, {bool autoplay = true}) async {
    await skipToQueueItem(index);
    if (autoplay) unawaited(play());
  }

  @override
  Future<void> setShuffle(bool enabled) async {
    // Enabling regenerates a fresh order anchored at the current item, so the
    // playing track stays put and the tail is randomised.
    await _player.setShuffleModeEnabled(enabled);
    if (enabled) await _player.shuffle();
  }

  @override
  Future<void> setRepeat(Repeat mode) => setRepeatMode(switch (mode) {
    Repeat.one => AudioServiceRepeatMode.one,
    Repeat.all => AudioServiceRepeatMode.all,
    Repeat.none => AudioServiceRepeatMode.none,
  });

  // ── EQ (Flet: set_eq_band_gain) ──────────────────────────────────────────

  /// The [kEqBands] gains last asked for, re-sent when the EQ (re)attaches.
  List<double> _eqGains = List<double>.filled(kEqBands, 0);

  /// True while DynamicsProcessing runs the EQ; false = the stock
  /// Equalizer's device bands stand in (below Android 9).
  bool _dpEq = false;

  @override
  Future<void> setEqGains(List<double> gains) async {
    _eqGains = eqToBands(gains);
    if (Platform.isIOS) {
      await MaianNative.appleEqSetGains(_eqGains);
      return;
    }
    if (!Platform.isAndroid) return;
    if (_dpEq) {
      await MaianNative.eqSetGains(eqFilterGains(_eqGains));
    } else {
      await _applyStockEq();
    }
  }

  /// The EQ onto a new audio session (just_audio makes one per native
  /// player): DynamicsProcessing when the device has it, else the stock
  /// Equalizer, given the curve at its own band centres.
  Future<void> _attachEq(int session) async {
    final ok = await MaianNative.eqAttach(session, kEqFilterCutoffsHz);
    _dpEq = ok;
    if (stockEq) {
      try {
        await _equalizer.setEnabled(!ok);
      } catch (e) {
        debugPrint('AudioPlayerHandler: stock equalizer toggle failed: $e');
      }
    }
    await setEqGains(_eqGains);
  }

  Future<void> _applyStockEq() async {
    final p = _equalizerParams;
    if (_dpEq || p == null) return;
    for (final b in p.bands) {
      final g = eqCurveAt(kEqCentresHz, _eqGains, b.centerFrequency);
      await b.setGain(g.clamp(p.minDecibels, p.maxDecibels).toDouble());
    }
  }

  // ── MediaItem ─────────────────────────────────────────────────────────────

  /// `AudioEngine._track_to_playlist_item` + the extension's
  /// `_mediaItemFromMap`. Sidecar art is looked up lazily in [_ensureArt],
  /// for the rows that are about to play, not for the whole queue.
  static MediaItem mediaItemFor(QueueEntry e) {
    final ms = (e.duration * 1000).round();
    return MediaItem(
      id: e.src,
      title: e.title,
      artist: e.artist,
      album: e.album,
      duration: ms > 0 ? Duration(milliseconds: ms) : null,
      // Read back by the play ledger; the song to stream instead of the
      // file, by the source builder.
      extras: {'source': e.source, kPlayFrom: ?e.playFrom},
    );
  }

  // ── Playback failures ─────────────────────────────────────────────────────
  // A file that can't play (deleted, moved, storage access revoked, corrupt)
  // leaves ExoPlayer idle. Two problems with that, both fixed here:
  //  * audio_service treats ANY move to idle as a full stop: it tears down the
  //    media service and its notification. While a skip is possible,
  //    _transformEvent reports buffering instead, which keeps the service.
  //  * just_audio's own maxSkipsOnError can't help: the whole queue is ONE
  //    ConcatenatingAudioSource child, so it sees a one-item playlist and just
  //    pauses. An errored player ignores seeks until reloaded, so the skip is
  //    a reload at the next index.
  static const _maxSkipsOnError = 3;
  int _errorsInRow = 0;
  bool _gaveUpOnError = false;

  bool get _canSkipOnError =>
      !_gaveUpOnError &&
      _errorsInRow < _maxSkipsOnError &&
      _player.nextIndex != null;

  /// The row at [index] when it plays another device's file and this phone
  /// has its own.
  OwnFileBehind? _ownBehind(int? index) {
    final rows = _playlist.children;
    if (index == null || index < 0 || index >= rows.length) return null;
    final s = rows[index];
    return s is OwnFileBehind && (s as OwnFileBehind).playsOther
        ? s as OwnFileBehind
        : null;
  }

  void _onPlayerError(PlayerException e) {
    final idx = e.index ?? _player.currentIndex;
    final at = _player.position;
    final failedId = idAt(idx);
    final tag = _player.sequenceState.currentSource?.tag;
    final title = tag is MediaItem ? tag.title : '';
    final artist = tag is MediaItem ? (tag.artist ?? '') : '';
    debugPrint('AudioPlayerHandler: playback error at $idx ($title): $e');
    // A beat first: an error from a source a queue op is replacing clears on
    // its own. Only a player still idle on the same item is a dead track.
    Future.delayed(const Duration(milliseconds: 300), () async {
      if (_player.processingState != ProcessingState.idle) return;
      if (_player.currentIndex != idx ||
          idAt(_player.currentIndex) != failedId) {
        return;
      }
      // The other device's file broke off: on from the same place in the
      // phone's own.
      if (_ownBehind(idx) case final own?) {
        own.useOwn();
        try {
          await _reloadAt(idx!, at: at);
          return;
        } catch (err) {
          debugPrint('AudioPlayerHandler: own file after error: $err');
        }
      }
      var action = 'stopped';
      if (_canSkipOnError) {
        _errorsInRow++;
        try {
          await _reloadAt(_player.nextIndex!);
          action = 'skipped';
        } catch (err) {
          debugPrint('AudioPlayerHandler: skip after error failed: $err');
        }
      }
      if (action == 'stopped') {
        _gaveUpOnError = true;
        try {
          await _player.pause();
        } catch (_) {}
        // Report the idle held back, so audio_service releases the service
        // instead of showing "buffering" forever.
        playbackState.add(
          playbackState.value.copyWith(
            processingState: AudioProcessingState.idle,
            playing: false,
          ),
        );
      }
      _reportPlaybackError(
        e.message ?? 'error ${e.code}',
        title,
        artist,
        action,
      );
    });
  }

  Future<void> _reloadAt(int index, {Duration? at}) async {
    final wasPlaying = _player.playing;
    await _player.setAudioSource(
      _playlist,
      preload: true,
      initialIndex: index,
      initialPosition: at,
    );
    if (wasPlaying && !_player.playing) {
      if (Platform.isIOS) {
        await play();
      } else {
        unawaited(_player.play());
      }
    }
  }

  void _reportPlaybackError(
    String message,
    String title,
    String artist,
    String action,
  ) {
    final heard = _failures.hasListener;
    _failures.add((
      message: message,
      title: title,
      artist: artist,
      action: action,
    ));
    // In the app, the snackbar says it; otherwise a card, since nobody saw the
    // music stop or jump.
    final foreground =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (foreground && heard) return;
    final name = title.isEmpty ? 'a track' : '“$title”';
    MaianNative.showAlert(
      key: 'playback_error',
      icon: 'playback',
      title: action == 'skipped' ? "Couldn't play $name" : 'Playback stopped',
      content: action == 'skipped'
          ? 'Skipped to the next track. The file may have been moved, deleted '
                'or be unreadable.'
          : "Couldn't play $name or the tracks after it. Check that the music "
                'folder is still there and the app can read it.',
      navigateTo: 'home',
    );
  }

  /// Id (= [QueueEntry.src]) of live playlist row [idx], or null. Every child
  /// is a leaf source, so a logical index is a children index. O(1).
  @override
  String? idAt(int? idx) {
    if (idx == null) return null;
    final children = _playlist.children;
    if (idx < 0 || idx >= children.length) return null;
    final child = children[idx];
    if (child is IndexedAudioSource) {
      final tag = child.tag;
      if (tag is MediaItem) return tag.id;
    }
    return null;
  }

  // ── Resume record ─────────────────────────────────────────────────────────
  // Written by the handler because it hears every track change, including
  // background auto-advance. One ~120-byte atomic write per track change and
  // per play/pause; nothing periodic.
  String? _resumePath;
  Future<void> _resumeWrites = Future<void>.value();
  String? _resumeSrc;
  bool _resumePlaying = false;

  void setResumePath(String path) {
    _resumePath = path;
    _saveResume();
  }

  void _saveResume() {
    final path = _resumePath;
    if (path == null) return;
    final idx = _player.currentIndex;
    final src = idAt(idx);
    if (src == null) return;
    final record = jsonEncode({
      'src': src,
      'index': idx,
      'position_ms': _player.position.inMilliseconds,
      'playing': _player.playing,
      'at': _nowSecs(),
    });
    _resumeWrites = _resumeWrites.then((_) async {
      try {
        final tmp = File('$path.tmp');
        await tmp.writeAsString(record, flush: true);
        await tmp.rename(path);
      } catch (e) {
        debugPrint('AudioPlayerHandler: resume record write failed: $e');
      }
    });
  }

  // ── Now-playing artwork ───────────────────────────────────────────────────
  // The plugin's resolveArtwork pulls embedded art (sidecar as fallback) into
  // a downscaled JPEG in the app cache. Done here so it keeps working through
  // background auto-advance. Keyed by item id; null = no art found.
  final Map<String, Uri?> _artById = {};
  final Map<String, Future<void>> _artPending = {};
  final Map<String, String?> _sidecarByFolder = {};

  /// The cache of covers was cleared: the playing item's is resolved again.
  void forgetArt() {
    _artById.clear();
    final cur = mediaItem.value;
    if (cur != null && !_artById.containsKey(cur.id)) _ensureArt(cur);
  }

  /// The library's covers changed (5.3): songs without one of their own may
  /// have one now. The playing song's stays until it is looked up again.
  void libraryCoversChanged() {
    final cur = mediaItem.value;
    _artById.removeWhere((src, _) => src != cur?.id);
    if (cur != null) unawaited(_ensureArt(cur, again: true));
  }

  /// [item] as the system shows it: the resolved art, and the length the
  /// player measured once it has. The item's own length is the library's,
  /// which can be wrong (a misread variable-bitrate MP3, or a file with
  /// no length of its own showing another copy's); the notification's seek
  /// bar then had the wrong length (2026-12-12).
  MediaItem _decorate(MediaItem item) {
    final art = _artById[item.id];
    final len = _lengthById[item.id];
    if (art == null && (len == null || len == item.duration)) return item;
    // copyWith takes an explicit null as "clear it".
    return item.copyWith(
      artUri: art ?? item.artUri,
      duration: len ?? item.duration,
    );
  }

  /// The length the player measured, per item id.
  final Map<String, Duration> _lengthById = {};

  /// The player has the playing item's length: when the system's item
  /// says otherwise (or nothing), it is told the measured one.
  void _realDuration(Duration? d) {
    if (d == null || d <= Duration.zero) return;
    final tag = _player.sequenceState.currentSource?.tag;
    if (tag is! MediaItem) return;
    if (_lengthById.length > 4000) _lengthById.clear();
    _lengthById[tag.id] = d;
    final cur = mediaItem.value;
    if (cur == null || cur.id != tag.id) return;
    final had = cur.duration;
    if (had != null && (had - d).abs() < const Duration(milliseconds: 500)) {
      return;
    }
    mediaItem.add(cur.copyWith(duration: d));
  }

  Future<void> _ensureArt(MediaItem item, {bool again = false}) async {
    final src = item.id;
    if (!again && _artById.containsKey(src)) return;
    if (_artPending[src] case final pending?) return pending;
    final String path;
    if (src.startsWith('file://')) {
      path = srcToPath(src);
    } else if (src.startsWith('/')) {
      path = src;
    } else {
      path = ''; // a stream: only the library may have its cover
    }
    final album = item.album ?? '';
    // Album-level key so one decode serves every track on the album; the file
    // itself when the album is unknown (singles folders etc.).
    final key =
        (SongCovers.alone.contains(path) ||
            album.isEmpty ||
            album == 'Unknown Album' ||
            album == 'Flet Music')
        ? path
        : '${item.artist ?? ''}\u0000$album';
    void show(String? file) {
      if (_artById.length > 4000) _artById.clear();
      _artById[src] = file == null ? null : Uri.file(file);
      final cur = mediaItem.value;
      if (file != null && cur != null && cur.id == src) {
        mediaItem.add(cur.copyWith(artUri: Uri.file(file)));
      }
      _changed();
    }

    return _artPending[src] = () async {
      String? out;
      final kept = await LibraryPictures.coverOf(path.isEmpty ? src : path);
      if (path.isNotEmpty && kept?.origin != kArtChosen) {
        final sidecar = await _sidecarFor(path);
        final resolved = await MaianNative.resolveArtwork(
          path: path,
          sidecar: sidecar,
          key: key,
        );
        // iOS: the folder's cover when the file's own can't be read.
        out = resolved ?? (Platform.isIOS ? sidecar : null);
      }
      if (out == null && kept != null) {
        out = await LibraryPictures.whole(kept, fetch: false);
        if (out == null) {
          out = await LibraryPictures.file(kept.hash);
          // The small one, until the whole one is fetched.
          if (out != null) show(out);
          out = await LibraryPictures.whole(kept, fetch: true) ?? out;
        }
      }
      _artPending.remove(src);
      show(out);
    }();
  }

  /// `AudioEngine._get_artwork_path`'s folder lookup, cached per folder.
  Future<String?> _sidecarFor(String path) async {
    final slash = path.lastIndexOf('/');
    if (slash <= 0) return null;
    final folder = path.substring(0, slash);
    if (_sidecarByFolder.containsKey(folder)) return _sidecarByFolder[folder];
    String? found;
    for (final name in const [
      'cover.jpg',
      'folder.jpg',
      'cover.png',
      'front.jpg',
    ]) {
      try {
        if (await File('$folder/$name').exists()) {
          found = '$folder/$name';
          break;
        }
      } catch (_) {}
    }
    if (_sidecarByFolder.length > 2000) _sidecarByFolder.clear();
    return _sidecarByFolder[folder] = found;
  }

  // ── Play ledger ───────────────────────────────────────────────────────────
  // How long each item was actually heard: one JSON line per finished listen,
  // appended to play_ledger.jsonl. Same format as the Flet app, so its
  // drain (utils/play_ledger.py) ingests either. The port drains it once it
  // writes the database (phase 3); until then lines accumulate on disk.
  static const int _ledgerMinMs = 1000;
  static const int _ledgerPendingCap = 500;
  MediaItem? _ledgerItem;
  // Set while a repair re-push reloads the item already playing: an `idle`
  // seen during that reload must not close the listen.
  bool _ledgerHold = false;
  final Stopwatch _ledgerClock = Stopwatch();
  bool _ledgerCounting = false;
  int _ledgerStartedAt = 0;
  String? _ledgerPath;
  final List<String> _ledgerPending = [];
  Future<void> _ledgerWrites = Future<void>.value();

  static int _nowSecs() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  /// Same id = same listen continuing (queue inserts/moves and shuffle re-emit
  /// the sequence without changing what is playing); a new id closes the
  /// previous listen and opens one.
  void _ledgerOnItem(MediaItem item) {
    if (_ledgerItem != null && _ledgerItem!.id == item.id) {
      _ledgerItem = item;
      return;
    }
    _ledgerFinalize();
    _ledgerItem = item;
    _ledgerStartedAt = _nowSecs();
    if (_ledgerCounting) _ledgerClock.start();
  }

  void _ledgerFinalize() {
    final item = _ledgerItem;
    _ledgerItem = null;
    final ms = _ledgerClock.elapsedMilliseconds;
    _ledgerClock
      ..stop()
      ..reset();
    if (item == null || ms < _ledgerMinMs) return;
    final dur = item.duration?.inMilliseconds ?? 0;
    final path = srcToPath(item.id);
    if (path.isNotEmpty) {
      _listens.add((
        path: path,
        listenedS: ms / 1000.0,
        durationS: dur / 1000.0,
      ));
    }
    _ledgerAppend(
      jsonEncode({
        'id': item.id,
        'ms': ms,
        'dur': dur,
        'start': _ledgerStartedAt,
        'end': _nowSecs(),
        if (item.extras?['source'] case final String src) 'src': src,
      }),
    );
  }

  void _ledgerAppend(String line) {
    final path = _ledgerPath;
    if (path == null) {
      if (_ledgerPending.length < _ledgerPendingCap) _ledgerPending.add(line);
      return;
    }
    _ledgerWrites = _ledgerWrites.then((_) async {
      try {
        await File(
          path,
        ).writeAsString('$line\n', mode: FileMode.append, flush: true);
      } catch (e) {
        debugPrint('AudioPlayerHandler: play-ledger append failed: $e');
      }
    });
  }

  void setPlayLogPath(String path) {
    _ledgerPath = path;
    if (_ledgerPending.isEmpty) return;
    final lines = List<String>.of(_ledgerPending);
    _ledgerPending.clear();
    lines.forEach(_ledgerAppend);
  }

  // ── Idle release ──────────────────────────────────────────────────────────
  // The service stays in the foreground while paused (see the config), which
  // pins the process and holds the wakelock. After this long without audible
  // playback the handler stops and releases it; a reclaimed process
  // cold-starts into the saved queue. A transient interruption never counts.
  static const Duration _idleStopAfter = Duration(minutes: 10);
  Timer? _idleStopTimer;
  bool _holdsService = false;
  bool _transientPause = false;

  void _syncIdleStop(PlayerState s) {
    final audible =
        s.playing &&
        s.processingState != ProcessingState.completed &&
        s.processingState != ProcessingState.idle;
    if (audible) {
      _holdsService = true;
      _idleStopTimer?.cancel();
      _idleStopTimer = null;
      return;
    }
    if (!_holdsService || _transientPause) {
      _idleStopTimer?.cancel();
      _idleStopTimer = null;
      return;
    }
    _idleStopTimer ??= Timer(_idleStopAfter, () {
      _idleStopTimer = null;
      debugPrint(
        'AudioPlayerHandler: idle for $_idleStopAfter, releasing service',
      );
      stop();
    });
  }

  final _iosActivation = IosAudioActivation();
  bool _wasPlayingBeforeInterruption = false;

  Future<void> _initAudioSession() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());

    if (Platform.isIOS) {
      session.becomingNoisyEventStream.listen((_) => unawaited(pause()));
      session.interruptionEventStream.listen((event) {
        if (event.begin) {
          _iosActivation.interrupted(playing: _player.playing);
          _transientPause = _player.playing;
          unawaited(_player.pause());
        } else {
          _transientPause = false;
          if (_iosActivation.resumeIfAllowed(
            allowed: event.type == AudioInterruptionType.pause,
          )) {
            unawaited(play());
          } else {
            _syncIdleStop(_player.playerState);
          }
        }
      });
      return;
    }
    session.interruptionEventStream.listen((event) {
      if (event.type == AudioInterruptionType.duck) {
        _player.setVolume(event.begin ? 0.5 : 1.0);
      } else if (event.type == AudioInterruptionType.pause) {
        // Transient focus loss: Android will hand focus back.
        if (event.begin) {
          _wasPlayingBeforeInterruption = _player.playing;
          // Set before pausing so the paused state doesn't arm the idle timer.
          _transientPause = _wasPlayingBeforeInterruption;
          _player.pause();
        } else {
          _transientPause = false;
          if (_wasPlayingBeforeInterruption) {
            _wasPlayingBeforeInterruption = false;
            _player.play();
          } else {
            _syncIdleStop(_player.playerState);
          }
        }
      } else if (event.type == AudioInterruptionType.unknown && event.begin) {
        // Permanent focus loss (another player took over): no resume is
        // coming, so this pause is idle like a user pause.
        _wasPlayingBeforeInterruption = false;
        _transientPause = false;
        _player.pause();
      }
    });
    // On Android, just_audio still pauses on headphone removal (handleInterruptions
    // defaults to true), as in the Flet app.
  }

  /// A user play/pause supersedes any pending interruption.
  void _clearInterruption() {
    _iosActivation.cancel();
    _transientPause = false;
    _wasPlayingBeforeInterruption = false;
  }

  /// androidCompactActionIndices [0, 1, 3] = previous, play/pause, next
  PlaybackState _transformEvent(PlaybackEvent event) {
    final repeatMode =
        const {
          LoopMode.off: AudioServiceRepeatMode.none,
          LoopMode.one: AudioServiceRepeatMode.one,
          LoopMode.all: AudioServiceRepeatMode.all,
        }[_player.loopMode] ??
        AudioServiceRepeatMode.none;

    return PlaybackState(
      controls: [
        MediaControl.skipToPrevious,
        if (_player.playing) MediaControl.pause else MediaControl.play,
        MediaControl.stop,
        MediaControl.skipToNext,
      ],
      systemActions: const {
        MediaAction.seek,
        MediaAction.skipToPrevious,
        MediaAction.skipToNext,
        MediaAction.setRepeatMode,
      },
      androidCompactActionIndices: const [0, 1, 3],
      // An error leaves the player idle; reporting idle would make
      // audio_service stop the service before _onPlayerError can skip.
      processingState:
          (_player.processingState == ProcessingState.idle &&
              event.errorCode != null &&
              (_canSkipOnError || _ownBehind(_player.currentIndex) != null))
          ? AudioProcessingState.buffering
          : const {
                  ProcessingState.idle: AudioProcessingState.idle,
                  ProcessingState.loading: AudioProcessingState.loading,
                  ProcessingState.buffering: AudioProcessingState.buffering,
                  ProcessingState.ready: AudioProcessingState.ready,
                  ProcessingState.completed: AudioProcessingState.completed,
                }[_player.processingState] ??
                AudioProcessingState.idle,
      playing: _player.playing,
      updatePosition: event.updatePosition,
      // The time that position was taken at: left out, it was stamped now,
      // and the system's bar ran behind by the event's age.
      updateTime: event.updateTime,
      bufferedPosition: event.bufferedPosition,
      speed: _player.speed,
      queueIndex: event.currentIndex,
      repeatMode: repeatMode,
    );
  }

  @override
  Future<void> play() async {
    _clearInterruption();
    if (Platform.isIOS) {
      await _iosActivation.start(
        activate: () async => (await AudioSession.instance).setActive(true),
        local: () => identical(systemOutput?.inner, this),
        play: _playDecoder,
        denied: () {
          _syncIdleStop(_player.playerState);
          _changed();
          _failures.add((
            message: 'Audio is in use. Tap Play to try again.',
            title: '',
            artist: '',
            action: 'paused',
          ));
        },
      );
      return;
    }
    final session = await AudioSession.instance;
    await session.setActive(true);
    _playDecoder();
  }

  void _playDecoder() {
    // Not awaited: just_audio's play() completes only when playback pauses,
    // stops or finishes. Awaiting it here deadlocks PlayerController's
    // serialized _op chain (freezing seek/next/pause/track-change until an
    // external stop completes the future) and holds audio_service's platform
    // channel callback open for the entire track.
    unawaited(
      _player.play().catchError((Object e) {
        debugPrint('AudioPlayerHandler: play failed: $e');
      }),
    );
  }

  @override
  Future<void> pause() {
    _clearInterruption();
    return _player.pause();
  }

  /// Every stop path (the app, the notification's stop button, swiping the
  /// notification away, the idle timer) ends here.
  @override
  Future<void> stop() async {
    _idleStopTimer?.cancel();
    _idleStopTimer = null;
    _clearInterruption();
    await _player.stop();
    await super.stop();
    // audio_service's own stop can't leave the foreground (see
    // releasePlaybackService in the plugin).
    if (_holdsService && Platform.isAndroid) {
      await MaianNative.releasePlaybackService();
    }
    _holdsService = false;
    _changed();
  }

  /// iPhone only: told as a seek starts, whoever asked for it. The lock screen
  /// and a headset seek here, past the player controller.
  void Function()? sought;

  @override
  Future<void> seek(Duration position) async {
    final duration = _player.duration;
    if (duration != null && position >= duration) {
      position = duration - const Duration(milliseconds: 500);
    }
    sought?.call();
    await _player.seek(position);
  }

  RemoteControls? _remote;
  @override
  set remoteControls(RemoteControls? controls) => _remote = controls;

  // audio_service calls these for the notification, lockscreen, headset and
  // car buttons (the app's own skips use skipTo). Moving just_audio directly
  // went behind the controller's back: the queue only caught up when the
  // player's index was mirrored, Previous always left the track (no 3 s
  // restart), and Next at the end of the queue never asked auto-play.
  @override
  Future<void> skipToNext() async {
    final remote = _remote;
    if (remote != null) return remote.next();
    await _player.seekToNext();
  }

  @override
  Future<void> skipToPrevious() async {
    final remote = _remote;
    if (remote != null) return remote.previous();
    await _player.seekToPrevious();
  }

  @override
  Future<void> skipToQueueItem(int index) {
    sought?.call();
    return _player.seek(Duration.zero, index: index);
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    final loopMode =
        const {
          AudioServiceRepeatMode.none: LoopMode.off,
          AudioServiceRepeatMode.one: LoopMode.one,
          AudioServiceRepeatMode.all: LoopMode.all,
        }[repeatMode] ??
        LoopMode.off;
    await _player.setLoopMode(loopMode);
  }

  /// Makes the source of a song streamed from another device (5.0 D2.5);
  /// null when this phone doesn't stream.
  AudioSource Function(String uid, MediaItem item)? streamSource;

  /// Makes the source of one of this phone's own files, null for the plain
  /// one ([OwnFileBehind]).
  AudioSource? Function(String path, MediaItem item)? fileSource;

  /// Fetches a streamed song ahead of its turn.
  void Function(String uid)? streamAhead;

  /// The song after this one when it streams, else null.
  String? get nextStreamed {
    final next = _player.nextIndex, seq = _player.sequence;
    if (next == null || next >= seq.length) return null;
    final tag = seq[next].tag;
    return tag is MediaItem ? streamedSong(tag.id) : null;
  }

  String? _aheadUid;
  final _aheadSince = Stopwatch();

  /// Every ask starts the fetch over, so only for another song or a changed
  /// queue ([again]), and now and then in case the network has come back.
  void _fetchAhead(String uid, {required bool again}) {
    if (!again &&
        uid == _aheadUid &&
        _aheadSince.elapsed < const Duration(minutes: 1)) {
      return;
    }
    _aheadUid = uid;
    _aheadSince
      ..reset()
      ..start();
    streamAhead?.call(uid);
  }

  AudioSource _buildAudioSource(String src, MediaItem item) {
    // A streamed row, or a row of this phone's file playing another
    // device's copy this time ([kPlayFrom]).
    if ((streamedSong(src) ?? item.extras?[kPlayFrom]) case final String uid) {
      final make = streamSource;
      if (make != null) return make(uid, item);
    }
    if (src.startsWith('/') || src.startsWith('file://')) {
      if (fileSource?.call(srcToPath(src), item) case final s?) return s;
    }
    // A bare filesystem path is a local file; AudioSource.uri would treat it
    // as a schemeless network URI and fail to load.
    if (src.startsWith('/')) return _file(src, item);
    if (src.startsWith('file://')) {
      return _file(srcToPath(src), item);
    }
    final uri = Uri.tryParse(src);
    if (uri == null || !uri.hasScheme) return _file(src, item);
    return AudioSource.uri(uri, tag: item);
  }

  /// iOS guesses where a seek lands in a file with no index of its own (MP3,
  /// FLAC, bare AAC) unless asked to work it out, and the lyrics would be off
  /// from there. Android finds out by itself.
  ///
  /// Never ask that of a stream, not even one whole in the cache: its bytes
  /// come from Dart, on the thread that then waits for them, and a jump to a
  /// FLAC could freeze the app (docs/LOG_5.3_FIXES.md, IB3).
  AudioSource _file(String path, MediaItem item) =>
      path.toLowerCase().endsWith('.mp3') ||
          Platform.isIOS && _noIndex.hasMatch(path)
      ? ProgressiveAudioSource(
          Uri.file(path),
          tag: item,
          options: const ProgressiveAudioSourceOptions(
            darwinAssetOptions: DarwinAssetOptions(
              preferPreciseDurationAndTiming: true,
            ),
          ),
        )
      : AudioSource.file(path, tag: item);

  static final _noIndex = RegExp(r'\.(flac|aac)$', caseSensitive: false);

  Future<void> _setPlaylist(
    List<MediaItem> items,
    int startIndex, {
    bool inOrder = false,
    bool keepListen = false,
    bool autoplay = false,
  }) async {
    final sources = [
      for (final item in items) _buildAudioSource(item.id, item),
    ];
    _order = QueueShuffleOrder(inOrder: inOrder);
    // ignore: deprecated_member_use
    _playlist = ConcatenatingAudioSource(
      children: sources,
      useLazyPreparation: true,
      shuffleOrder: _order,
    );
    queue.add(items);
    final clampedStart = items.isEmpty
        ? 0
        : startIndex.clamp(0, items.length - 1);
    if (items.isNotEmpty) mediaItem.add(_decorate(items[clampedStart]));
    _ledgerHold =
        keepListen &&
        items.isNotEmpty &&
        _ledgerItem?.id == items[clampedStart].id;
    try {
      // No stop() first: setAudioSource replaces the source and keeps playing
      // if the player was playing. stop() went through `idle`, which
      // audio_service treats as a full stop. A push that must not play still
      // pauses first.
      if (!autoplay && _player.playing) await _player.pause();
      // initialIndex inside setAudioSource avoids a separate seek being
      // clobbered by the load defaulting back to index 0. preload: true loads
      // the initial child now, so a restored session reaches `ready` (and can
      // take its saved-position seek) without play().
      await _player.setAudioSource(
        _playlist,
        preload: true,
        initialIndex: clampedStart,
      );
    } finally {
      _ledgerHold = false;
    }
    // The shuffle flag persists across setAudioSource, but the new source
    // starts with an identity order. Re-randomise, anchored at the start item.
    if (_player.shuffleModeEnabled && !inOrder) await _player.shuffle();
    _changed();
  }

  /// Queue edits in order on the live source. In place: the player is not
  /// reloaded, so playback continues unless an edit removes the active item
  /// (just_audio then advances). An edit outside the playlist throws, so the
  /// controller repairs instead of silently diverging.
  ///
  /// This and the edits below leave [queue] to the sequence listener: the
  /// player says every edit, and in play order, which [queue] is in.
  Future<void> _spliceQueue(List<SpliceEdit> edits) async {
    for (final e in edits) {
      final n = _playlist.children.length;
      if (e.start < 0 || e.deleteCount < 0 || e.start + e.deleteCount > n) {
        throw RangeError(
          'splice(${e.start}, ${e.deleteCount}) outside playlist of $n',
        );
      }
      if (e.deleteCount > 0) {
        await _playlist.removeRange(e.start, e.start + e.deleteCount);
      }
      if (e.items.isNotEmpty) {
        final items = [for (final t in e.items) mediaItemFor(t)];
        _order.behind = e.behind;
        try {
          await _playlist.insertAll(e.start, [
            for (final item in items) _buildAudioSource(item.id, item),
          ]);
        } finally {
          _order.behind = null;
        }
      }
    }
    _changed();
  }

  /// Swaps row [index]'s source in place (5.0 D2.7: the same song from
  /// another copy). The new source goes in just before the old one, with
  /// the same id, so nothing that follows the playing item sees a change;
  /// the player moves onto it at the same position, and the old one goes.
  /// The shuffle order keeps the row where it was.
  @override
  Future<void> swapSource(int index, QueueEntry row) async {
    final n = _playlist.children.length;
    if (index < 0 || index >= n) {
      throw RangeError('swapSource($index) outside playlist of $n');
    }
    final item = mediaItemFor(row);
    final playingIt = _player.currentIndex == index;
    final at = _player.position;
    _ledgerHold = true;
    try {
      _order.beside = index;
      await _playlist.insert(index, _buildAudioSource(item.id, item));
      if (playingIt) await _player.seek(at, index: index);
      await _playlist.removeAt(index + 1);
    } finally {
      _order.beside = null;
      _ledgerHold = false;
    }
    _changed();
  }

  Future<void> moveQueueItem(int fromIndex, int toIndex) async {
    final n = _playlist.children.length;
    if (fromIndex < 0 || fromIndex >= n) return;
    if (toIndex < 0 || toIndex >= n) return;
    if (fromIndex == toIndex) return;
    // Handles every index-shift case and updates currentIndex if the active
    // source moved. No reload, so playback continues uninterrupted.
    await _playlist.move(fromIndex, toIndex);
    _changed();
  }
}

/// just_audio's shuffle order, except that an insert asked to go [beside] a
/// row goes just before it in the order instead of at random: a source
/// swapped in takes the old one's place, so the songs to come stay as they
/// were. One asked to go [behind] a row plays right after it.
@visibleForTesting
class QueueShuffleOrder extends DefaultShuffleOrder {
  QueueShuffleOrder({this.inOrder = false});

  /// The first songs come shuffled already: they play as they lie.
  final bool inOrder;

  /// The row (an index before the insert) the next insert goes before;
  /// null: at random.
  int? beside;

  /// The row the next insert plays right after; null: at random.
  int? behind;

  @override
  void insert(int index, int count) {
    if (inOrder && indices.isEmpty) {
      indices.addAll([for (var k = 0; k < count; k++) k]);
      return;
    }
    final after = behind != null;
    final at = behind ?? beside;
    if (at == null) return super.insert(index, count);
    beside = behind = null;
    for (var i = 0; i < indices.length; i++) {
      if (indices[i] >= index) indices[i] += count;
    }
    final shifted = at >= index ? at + count : at;
    final pos = indices.indexOf(shifted);
    indices.insertAll(pos < 0 ? indices.length : pos + (after ? 1 : 0), [
      for (var k = 0; k < count; k++) index + k,
    ]);
  }
}
