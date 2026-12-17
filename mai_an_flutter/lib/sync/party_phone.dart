import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/party.dart';

import '../data/library_repository.dart';
import 'discovery.dart' show resolveLocalIp;
import 'p2p_link.dart';

/// What the player is doing, for the party: the song's uid, where it is,
/// and the uids queued after it.
typedef PartyPlayerNow = ({
  String? songUid,
  int posMs,
  int? durMs,
  bool playing,
  List<String> upcoming,
});

/// The phone's party queue (PLAN_FRIENDS F5), the same as the Companion's:
/// guests on the Wi-Fi open a page this phone serves while the party is on,
/// search the library by name, add songs to the end of the queue here and
/// vote to skip. Nothing but song names leaves the phone. The page's port
/// is open only during the party.
class PhoneParty extends ChangeNotifier {
  PhoneParty({
    required this.repository,
    required Future<String> Function() deviceName,
    P2pLib? Function()? lib,
    Future<String> Function()? localIp,
    this.port = 0,
  }) : _deviceName = deviceName,
       _libOf = lib ?? P2pLib.platform,
       _localIp = localIp ?? resolveLocalIp;

  final LibraryRepository? Function() repository;
  final Future<String> Function() _deviceName;
  final P2pLib? Function() _libOf;
  final Future<String> Function() _localIp;

  /// The port to serve on; 0 picks a free one.
  final int port;

  /// The player as it is now; set by the app shell, which has it.
  Future<PartyPlayerNow> Function()? playerNow;

  /// Adds song [uid] to the end of the queue, from guest [by]; false when
  /// it can't play here.
  Future<bool> Function(String uid, String by)? addSong;

  /// Skips to the next song (the guests voted).
  void Function()? skip;

  /// Says when the party runs out.
  void Function(String title, String body)? onNote;

  late final host = PartyHost(_Lib(this), name: 'the host')
    ..onChange = notifyListeners;

  HttpServer? _server;
  Timer? _timer;
  bool _busy = false;

  bool get on => host.on;

  Map<String, Object?> toJson() => host.toJson();

  /// Starts a party: opens the page's port and shows its link.
  Future<void> start({
    int hours = 4,
    PartyRules rules = const PartyRules(),
  }) async {
    host.name = await _deviceName();
    final ip = await _localIp();
    if (ip == '127.0.0.1') {
      throw const PartyRefused(
        'Join a Wi-Fi network first: guests reach the '
        'party through it',
      );
    }
    var s = _server;
    if (s == null) {
      s = _server = await HttpServer.bind(InternetAddress.anyIPv4, port)
        ..autoCompress = false;
      s.listen(_serve, onError: (_) {});
    }
    final room = host.start(hours: hours, rules: rules);
    final url = 'http://$ip:${s.port}/party/${room.token}';
    host.url = url;
    try {
      host.svg = _libOf()?.qrSvg(url);
    } catch (_) {}
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => report());
    notifyListeners();
    unawaited(report());
  }

  Future<void> _serve(HttpRequest req) async {
    if (PartyWeb.claims(req.uri.path)) return host.web.handle(req);
    try {
      req.response.statusCode = 404;
      await req.response.close();
    } catch (_) {}
  }

  /// A host action from the Friends page: `rules`, `remove`, `longer`.
  void action(String action, Map<String, Object?> args) {
    host.action(action, args);
  }

  /// Ends the party and closes the page's port.
  Future<void> stop() async {
    host.stop();
    _timer?.cancel();
    _timer = null;
    final s = _server;
    _server = null;
    await s?.close(force: true);
    notifyListeners();
  }

  /// Tells the party what plays; adds what guests sent and skips when
  /// they voted. Runs every 2 s while the party is on, and on changes.
  Future<void> report() async {
    if (_busy) return;
    if (host.expired()) {
      await stop();
      onNote?.call('The party is over', 'Its link no longer works');
      return;
    }
    final room = host.room;
    final now = playerNow;
    if (room == null || now == null) return;
    _busy = true;
    try {
      final p = await now();
      final step = room.report(
        PartyNow(
          songUid: p.songUid,
          posMs: p.posMs,
          durMs: p.durMs,
          playing: p.playing,
          upcoming: p.upcoming,
        ),
      );
      for (final a in step.add) {
        final ok = await addSong?.call(a.songUid, a.guest) ?? false;
        if (!ok) room.notAdded(a.songUid);
      }
      if (step.skip) skip?.call();
    } catch (e) {
      debugPrint('Party: $e');
    } finally {
      _busy = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(_server?.close(force: true));
    super.dispose();
  }
}

class _Lib implements PartyLibrary {
  _Lib(this.p);
  final PhoneParty p;

  @override
  Future<List<PartySong>> search(String words, int limit) async =>
      await p.repository()?.partySearch(words, limit) ?? const [];

  @override
  Future<Map<String, PartySong>> songs(List<String> uids) async =>
      await p.repository()?.partySongs(uids) ?? const {};
}
