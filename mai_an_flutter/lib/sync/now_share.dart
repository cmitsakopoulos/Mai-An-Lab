import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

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
}

/// [RemotePlayer] over the app's [PlayerController].
class PlayerRemote implements RemotePlayer {
  PlayerRemote(this.p);
  final PlayerController p;

  @override
  void addListener(VoidCallback l) => p.addListener(l);
  @override
  void removeListener(VoidCallback l) => p.removeListener(l);
  @override
  QueueEntry? get nowPlaying => p.nowPlaying;
  @override
  bool get playing => p.playing;
  @override
  bool get shuffle => p.shuffle;
  @override
  Repeat get repeat => p.repeat;
  @override
  Duration get position => p.livePosition;
  @override
  Duration get duration => p.duration;
  @override
  String? get art => p.art;
  @override
  ValueListenable<Duration> get positionTicks => p.position;
  @override
  void play() => p.play();
  @override
  void pause() => p.pause();
  @override
  void toggle() => p.toggle();
  @override
  void next() => p.next();
  @override
  void previous() => p.previous();
  @override
  void seek(Duration to) => p.seek(to);
  @override
  void toggleShuffle() => unawaited(p.toggleShuffle());
  @override
  void cycleRepeat() => p.cycleRepeat();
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
    _tick?.cancel();
    _debounce?.cancel();
    _tick = _debounce = null;
    _sig = '';
  }

  String _signature() {
    final e = player.nowPlaying;
    return [
      e?.path ?? '',
      player.playing,
      player.shuffle,
      player.repeat.name,
      player.duration.inSeconds,
      player.art ?? '',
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

    rpc.registerAll([
      m('player.play', 'play'),
      m('player.pause', 'pause'),
      m('player.toggle', 'toggle'),
      m('player.next', 'next'),
      m('player.previous', 'previous'),
      m('player.seek', 'seek', summarize: (p) => 'ms=${p['ms']}'),
      m('player.shuffle', 'shuffle', summarize: (p) => 'on=${p['on']}'),
      m('player.repeat', 'repeat', summarize: (p) => 'mode=${p['mode']}'),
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
