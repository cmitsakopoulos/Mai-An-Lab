import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart'
    show
        CopyChoice,
        FormatProfile,
        QualityMenu,
        QualityMenuJson,
        StreamQuality,
        StreamStage,
        StreamStatus;

import '../data/library_repository.dart' show Track;
import '../player/playback_backend.dart' show Repeat;
import '../player/player_controller.dart';
import '../player/queue_entry.dart';
import 'rpc.dart';

/// What the Mac may see of the player and do with it.
abstract interface class RemotePlayer implements Listenable {
  QueueEntry? get nowPlaying;
  bool get playing;
  bool get shuffle;
  Repeat get repeat;
  bool get autoplay;
  String? get autoplayGenre;

  /// Another route was taken, and there is a queue to go back to.
  bool get onRoute;

  /// Where playback really is (the UI's position isn't ticked in the
  /// background).
  Duration get position;
  Duration get duration;

  /// The playing track's cover, a local file, if any.
  String? get art;

  /// Ticks while the UI shows the position; a seek moves it too.
  ValueListenable<Duration> get positionTicks;

  void play();
  void pause();
  void toggle();
  void next();
  void previous();
  void seek(Duration to);

  /// The phone's own Shuffle button (the whole library, shuffled).
  void toggleShuffle();

  /// The phone's own Repeat button: none → one → all.
  void cycleRepeat();

  /// Turn Auto-Play on or off.
  void setAutoplay(bool on);

  /// Play [path] and start Auto-Play radio from it. Returns false if missing.
  Future<bool> startRadio(String path);
}

/// [RemotePlayer] over the app's [PlayerController].
class PlayerRemote implements RemotePlayer {
  PlayerRemote(this.p, {this.lookupTrack});
  final PlayerController p;
  final Future<Track?> Function(String path)? lookupTrack;

  @override
  void addListener(VoidCallback l) {
    p.addListener(l);
    p.autoplay?.addListener(l);
  }

  @override
  void removeListener(VoidCallback l) {
    p.removeListener(l);
    p.autoplay?.removeListener(l);
  }

  @override
  QueueEntry? get nowPlaying => p.nowPlaying;
  @override
  bool get playing => p.playing;
  @override
  bool get shuffle => p.shuffle;
  @override
  Repeat get repeat => p.repeat;
  @override
  bool get autoplay => p.autoplay?.enabled ?? false;
  @override
  String? get autoplayGenre => p.autoplay?.currentGenre;
  @override
  bool get onRoute => p.autoplay?.back != null;
  @override
  Duration get position => p.livePosition;
  @override
  Duration get duration => p.duration;
  @override
  String? get art => p.art;
  @override
  ValueListenable<Duration> get positionTicks => p.position;
  @override
  void play() => p.command('play');
  @override
  void pause() => p.command('pause');
  @override
  void toggle() => p.command('toggle');
  @override
  void next() => p.command('next');
  @override
  void previous() => p.command('previous');
  @override
  void seek(Duration to) => p.command('seek', to);
  @override
  void toggleShuffle() => unawaited(p.toggleShuffle());
  @override
  void cycleRepeat() => p.cycleRepeat();
  @override
  void setAutoplay(bool on) => p.autoplay?.setMode(on);

  @override
  Future<bool> startRadio(String path) async {
    final ap = p.autoplay;
    if (ap == null || path.isEmpty) return false;
    final found = await lookupTrack?.call(path);
    if (found != null) {
      ap.startRadio(found);
      return true;
    }
    final inQueue = p.queue.entries.where((e) => e.path == path).toList();
    if (inQueue.isNotEmpty) {
      final q = inQueue.first;
      ap.startRadio(
        Track(
          id: 0,
          path: q.path,
          title: q.title,
          artist: q.artist,
          album: q.album,
          duration: q.duration,
          format: '',
        ),
      );
      return true;
    }
    return false;
  }
}

/// Companion v3 step 3: now playing on the Mac. While the live link is up
/// the phone sends a `now` frame when the track, play/pause, shuffle,
/// repeat or the position (a seek) changes, debounced, plus a position
/// tick every few seconds while playing; the Mac interpolates between. The
/// cover goes once per track over REST. The Mac's `cmd` frames (play,
/// pause, toggle, next, previous, seek) are applied here and acked.
class NowShare {
  NowShare(
    this.player, {
    this.uploadArt,
    this.tick = const Duration(seconds: 5),
    this.debounce = const Duration(milliseconds: 250),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final RemotePlayer player;

  /// The quality menu for the row playing (5.0 D2.7), and playing it from
  /// the copy named by its location and path: the page's quality button
  /// on the phone's player.
  Future<List<CopyChoice>> Function()? copies;
  Future<void> Function(CopyChoice choice)? chooseCopy;

  /// The streaming quality for the row playing (5.3), null when it doesn't
  /// stream, and the pick that holds for the songs after (null: back to
  /// the setting): the page's quality button on the phone's player.
  Future<QualityMenu?> Function()? qualityMenu;
  Future<void> Function(FormatProfile? quality)? pickQuality;

  /// How the row playing streams (5.3), for the page's player: what it
  /// waits for, how much is here, and what it streams as when that is the
  /// smaller copy.
  StreamStatus? Function()? streamStatus;
  String? Function()? streamsAs;

  /// Tells when that changed: another quality was picked, or its copy is
  /// made.
  Listenable? streamChanges;
  Listenable? _heard;

  /// What the row playing's own file is, "FLAC 24/96", when that is known;
  /// without it a file of the phone's goes by its extension.
  String? Function()? fileType;

  /// Sends a cover to the Mac (CompanionClient.postNowArt).
  Future<void> Function(String key, List<int> bytes)? uploadArt;
  final Duration tick, debounce;
  final DateTime Function() _now;

  /// The commands beyond play, pause, toggle, next, previous and seek that
  /// this build takes, sent in each `now` frame: the Mac shows a control
  /// only when the phone has it. `play_paths` is [QueueShare]'s.
  static const can = ['shuffle', 'repeat', 'play_paths'];

  /// Covers above this are not sent (the app's are a few dozen kB).
  static const maxArtBytes = 1 << 20;

  void Function(Map<String, Object?> frame)? _send;
  Timer? _tick, _debounce;
  String _sig = '';
  Duration _sentPos = Duration.zero;
  DateTime _sentAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _sentPlaying = false;

  /// Covers the Mac has (by key) and the one on its way.
  final _artSent = <String>{};
  String? _artPending;

  bool get attached => _send != null;

  /// Whether a Companion page is open on the Mac (its `watch` frame). With
  /// none, the position ticks stop: changes (track, play/pause, a seek)
  /// still go, so the Mac is right when a page opens, and opening one
  /// sends the position at once. A Mac that never says counts as watching.
  bool get watched => _watched;
  bool _watched = true;
  set watched(bool v) {
    if (v == _watched) return;
    _watched = v;
    if (v) _sendNow();
  }

  /// The live link is up: share through [send] until [detach].
  void attach(void Function(Map<String, Object?> frame) send) {
    detach();
    _send = send;
    _watched = true;
    player.addListener(_changed);
    player.positionTicks.addListener(_ticked);
    _heard = streamChanges?..addListener(_changed);
    _tick = Timer.periodic(tick, (_) {
      if (player.playing && _watched) _sendNow();
    });
    _sendNow();
  }

  void detach() {
    if (_send == null) return;
    _send = null;
    player.removeListener(_changed);
    player.positionTicks.removeListener(_ticked);
    _heard?.removeListener(_changed);
    _heard = null;
    _tick?.cancel();
    _debounce?.cancel();
    _tick = _debounce = null;
    _sig = '';
  }

  String _signature() {
    final e = player.nowPlaying, s = streamStatus?.call();
    return [
      e?.path ?? '',
      e?.title,
      e?.album,
      e?.artist,
      player.playing,
      player.shuffle,
      player.repeat.name,
      player.autoplay,
      player.autoplayGenre ?? '',
      player.onRoute,
      player.duration.inSeconds,
      player.art ?? '',
      streamsAs?.call(),
      fileType?.call(),
      s?.stage.name,
      s?.into,
    ].join('|');
  }

  void _changed() {
    if (_signature() != _sig) {
      _soon();
    } else {
      _ticked();
    }
  }

  /// A position that isn't where the last frame said it would be: a seek.
  void _ticked() {
    final expected =
        _sentPos + (_sentPlaying ? _now().difference(_sentAt) : Duration.zero);
    final off = (player.position - expected).abs();
    if (off > const Duration(milliseconds: 1500)) _soon();
  }

  void _soon() {
    if (_send == null) return;
    _debounce?.cancel();
    _debounce = Timer(debounce, _sendNow);
  }

  static String? _extension(String path) =>
      RegExp(r'\.([a-zA-Z0-9]{2,5})$').firstMatch(path)?[1]?.toUpperCase();

  void _sendNow() {
    final send = _send;
    if (send == null) return;
    _debounce?.cancel();
    _debounce = null;
    _sig = _signature();
    final e = player.nowPlaying;
    final pos = player.position;
    _sentPos = pos;
    _sentAt = _now();
    _sentPlaying = player.playing;
    if (e == null) {
      send({
        't': 'now',
        'path': null,
        'can': can,
        'at': _sentAt.millisecondsSinceEpoch,
      });
      return;
    }
    final art = player.art;
    final key = art == null ? null : _artKey(art);
    var dur = player.duration;
    if (dur <= Duration.zero && e.duration > 0) {
      dur = Duration(milliseconds: (e.duration * 1000).round());
    }
    send({
      't': 'now',
      'path': e.path,
      'title': e.title,
      'artist': e.artist,
      'album': e.album,
      'dur': dur.inMilliseconds,
      'pos': pos.inMilliseconds,
      'playing': player.playing,
      'shuffle': player.shuffle,
      'repeat': player.repeat.name,
      'autoplay': player.autoplay,
      if (player.autoplayGenre != null) 'autoplayGenre': player.autoplayGenre,
      if (player.onRoute) 'onRoute': true,
      'format': ?(fileType?.call() ?? _extension(e.path)),
      if (streamStatus?.call() case final s?) ...{
        'stream': s.toJson(),
        'loading': s.waiting || s.stage != StreamStage.playing,
      },
      if (streamsAs?.call() case final small?) ...{
        'optimised': true,
        'label': small,
      },
      // Dynamism's, gone in 5.3; a Companion from before still reads it.
      'loudnessBoost': 0.0,
      'art': key != null && _artSent.contains(key) ? key : null,
      'can': can,
      'at': _sentAt.millisecondsSinceEpoch,
    });
    if (art != null && key != null && !_artSent.contains(key)) {
      unawaited(_sendArt(art, key));
    }
  }

  static String _artKey(String file) =>
      sha1.convert(utf8.encode(file)).toString().substring(0, 20);

  Future<void> _sendArt(String file, String key) async {
    final up = uploadArt;
    if (up == null || _artPending == key) return;
    _artPending = key;
    try {
      final f = File(file);
      if (!f.existsSync() || f.lengthSync() > maxArtBytes) return;
      await up(key, await f.readAsBytes());
      _artSent.add(key);
      // The frame that went out without it: again, now with it.
      if (player.art != null && _artKey(player.art!) == key) _sendNow();
    } catch (e) {
      debugPrint('cover to the Mac: $e');
    } finally {
      if (_artPending == key) _artPending = null;
    }
  }

  /// RPC method names owned by [NowShare] (link protocol 2).
  static const rpcMethodNames = [
    'player.play',
    'player.pause',
    'player.toggle',
    'player.next',
    'player.previous',
    'player.seek',
    'player.shuffle',
    'player.repeat',
    'player.autoplay',
    'player.start_radio',
    'player.copies',
    'player.copy',
    'player.quality',
  ];

  /// Register playback RPC methods on [rpc].
  void registerRpc(RpcRegistry rpc) {
    RpcMethod m(
      String name,
      String op, {
      String Function(Map<String, Object?> p)? summarize,
    }) => RpcMethod(
      name: name,
      version: 1,
      mutates: true,
      summarize: summarize,
      handler: (p, _) {
        _apply(op, p);
        return null;
      },
    );

    Future<List<CopyChoice>> list() async {
      final ask = copies;
      if (ask == null || player.nowPlaying == null) {
        throw const RpcException(RpcException.unavailable, 'Nothing is loaded');
      }
      return ask();
    }

    rpc.registerAll([
      RpcMethod(
        name: 'player.copies',
        version: 1,
        handler: (p, _) async => {
          'path': player.nowPlaying?.path,
          'copies': [for (final c in await list()) c.toJson()],
          'quality': (await qualityMenu?.call())?.toJson(),
        },
      ),
      RpcMethod(
        name: 'player.quality',
        version: 1,
        mutates: true,
        summarize: (p) => 'quality=${p['quality']}',
        handler: (p, _) async {
          final pick = pickQuality;
          final v = p['quality'];
          final f = v == null ? null : StreamQuality.pickOf(v);
          if (pick == null || (v != null && f == null)) {
            throw const RpcException(
              RpcException.notFound,
              'That isn\'t a streaming quality',
            );
          }
          if (await qualityMenu?.call() == null) {
            throw const RpcException(
              RpcException.unavailable,
              'The song playing doesn\'t stream',
            );
          }
          await pick(f);
          _soon();
          return {'ok': true};
        },
      ),
      RpcMethod(
        name: 'player.copy',
        version: 1,
        mutates: true,
        summarize: (p) => 'path=${p['path']}',
        handler: (p, _) async {
          final choose = chooseCopy;
          CopyChoice? pick;
          for (final c in await list()) {
            if (c.copy.locationUid == p['loc'] && c.copy.path == p['path']) {
              pick = c;
            }
          }
          if (pick == null || choose == null) {
            throw const RpcException(
              RpcException.notFound,
              'That copy isn\'t one of this song\'s',
            );
          }
          if (pick.why != null) {
            throw RpcException(RpcException.unavailable, pick.why!);
          }
          await choose(pick);
          _soon();
          return {'ok': true, 'title': pick.title};
        },
      ),
      m('player.play', 'play'),
      m('player.pause', 'pause'),
      m('player.toggle', 'toggle'),
      m('player.next', 'next'),
      m('player.previous', 'previous'),
      m('player.seek', 'seek', summarize: (p) => 'ms=${p['ms']}'),
      m('player.shuffle', 'shuffle', summarize: (p) => 'on=${p['on']}'),
      m('player.repeat', 'repeat', summarize: (p) => 'mode=${p['mode']}'),
      RpcMethod(
        name: 'player.autoplay',
        version: 1,
        mutates: true,
        summarize: (p) => 'on=${p['on']}',
        handler: (p, _) {
          final want = p['on'] is bool ? p['on']! as bool : !player.autoplay;
          player.setAutoplay(want);
          _soon();
          return {
            'autoplay': player.autoplay,
            if (player.autoplayGenre != null)
              'autoplayGenre': player.autoplayGenre,
          };
        },
      ),
      RpcMethod(
        name: 'player.start_radio',
        version: 1,
        mutates: true,
        summarize: (p) => 'path=${p['path']}',
        handler: (p, _) async {
          final path = '${p['path'] ?? player.nowPlaying?.path ?? ''}'.trim();
          if (path.isEmpty) {
            throw const RpcException(
              RpcException.badArgs,
              'Missing track path for radio',
            );
          }
          final ok = await player.startRadio(path);
          if (!ok) {
            throw const RpcException(
              RpcException.notFound,
              'Track not found on the phone',
            );
          }
          _soon();
          return {'ok': true, 'autoplay': player.autoplay, 'path': path};
        },
      ),
    ]);
  }

  /// Apply a playback operation; throws [RpcException] on failure.
  void _apply(String op, Map<String, Object?> f) {
    if (player.nowPlaying == null) {
      throw const RpcException(RpcException.unavailable, 'Nothing is loaded');
    }
    switch (op) {
      case 'play':
        player.play();
      case 'pause':
        player.pause();
      case 'toggle':
        player.toggle();
      case 'next':
        player.next();
      case 'previous':
        player.previous();
      case 'seek':
        final ms = f['ms'];
        if (ms is! num || ms < 0) {
          throw const RpcException(RpcException.badArgs, 'Where to?');
        }
        player.seek(Duration(milliseconds: ms.toInt()));
      case 'shuffle':
        // `on` names the state wanted, so a repeat tap is harmless.
        final on = f['on'];
        if (on is! bool || on != player.shuffle) player.toggleShuffle();
      case 'repeat':
        final want = Repeat.values.asNameMap()[f['mode']];
        if (want == null) {
          player.cycleRepeat();
        } else {
          for (var i = 0; i < Repeat.values.length; i++) {
            if (player.repeat == want) break;
            player.cycleRepeat();
          }
        }
      default:
        throw RpcException(RpcException.notFound, 'Unknown command $op');
    }
    // The Mac hears the result at once, not after the debounce.
    _soon();
  }

  /// A legacy `cmd` frame from a protocol 1 Mac: applied, and the `ack` to
  /// send back.
  Map<String, Object?> handle(Map<String, Object?> f) {
    Map<String, Object?> ack(bool ok, [String? error]) => {
      't': 'ack',
      'id': f['id'],
      'ok': ok,
      'error': ?error,
    };
    try {
      _apply('${f['op'] ?? ''}', f);
      return ack(true);
    } on RpcException catch (e) {
      return ack(false, e.message);
    }
  }
}
