import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Companion v3: the phone's end of the live link, one WebSocket it opens to
/// the Mac (`GET /api/v1/live`). The Mac pokes it when a transfer, a
/// playlist edit or an update is waiting; the phone then fetches it over
/// the REST endpoints it already uses, so the socket only removes the wait.
///
/// While wanted it reconnects with backoff (1, 2, 5, then every 15 s);
/// [stop] ends it and leaves no timer behind.
class LiveLink {
  LiveLink({
    required this.url,
    required this.headers,
    required this.onFrame,
    this.onState,
    this.onGoodbye,
    this.capabilities,
    this.device = '',
    this.sleeps = false,
    this.metered,
    this.reach,
    Future<WebSocket> Function(String url, Map<String, String> headers)?
    connect,
    this.backoff = defaultBackoff,
    this.pingInterval = const Duration(seconds: 20),
    this.closeWait = const Duration(seconds: 1),
  }) : _connect = connect ?? _defaultConnect;

  static const version = 2;

  static const defaultBackoff = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 15),
  ];

  final String url;
  final Map<String, String> headers;
  final String device;

  /// Versioned RPC methods advertised in `hello.can` (link protocol 2).
  final Map<String, int> Function()? capabilities;

  /// This phone stops answering soon after its screen locks (an iPhone),
  /// said in `hello`: the computer then copies the songs it will play from
  /// here whole, ahead, while the phone answers. An Android phone keeps
  /// serving, so the computer just streams.
  final bool sleeps;

  /// This phone's network is metered (mobile data, or Wi-Fi the system
  /// marks metered), said in `hello` and in `net` frames ([sendNet]): the
  /// computer counts a stream as metered when either end is (5.3).
  final bool Function()? metered;

  /// What this phone's network lets through (`p2pReach`: facts, no
  /// address), said in `hello` and `net` frames for the computer's status
  /// line (5.3 direct first).
  final Map<String, Object?>? Function()? reach;

  /// A frame from the Mac other than hello and pong. [reconnected] is true
  /// for the hello of every connection after the first, when a poke may
  /// have been missed while the socket was down.
  final void Function(Map<String, Object?> frame) onFrame;

  /// The link came up (true) or went down (false).
  final void Function(bool up, {required bool reconnected})? onState;

  /// The computer closed the link on purpose and said why (`sleep`,
  /// `quit`, …). Comes before [onState]; stopping the link here ends it
  /// without a reconnect.
  final void Function(String why)? onGoodbye;

  final Future<WebSocket> Function(String, Map<String, String>) _connect;
  final List<Duration> backoff;
  final Duration pingInterval;

  /// How long [stop] waits for the close to reach the Mac.
  final Duration closeWait;

  static Future<WebSocket> _defaultConnect(
    String url,
    Map<String, String> headers,
  ) => WebSocket.connect(
    url,
    headers: headers,
  ).timeout(const Duration(seconds: 5));

  WebSocket? _ws;
  Timer? _retry;
  bool _running = false;
  int _failures = 0;
  int _connects = 0;
  int _gen = 0;
  int _peerVersion = 0;

  bool get running => _running;
  bool get up => _ws?.readyState == WebSocket.open;

  /// The Mac's live-link version from its `hello` frame (0 until received).
  int get peerVersion => _peerVersion;

  /// Pending reconnect (tests: no zombie timers after [stop]).
  bool get retryPending => _retry?.isActive ?? false;

  void start() {
    if (_running) return;
    _running = true;
    _failures = 0;
    unawaited(_open(_gen));
  }

  /// Ends the link. [why] goes to the Mac in the close frame, so its page
  /// can say why the phone left (A7): `background`, `idle`, `sync-off`,
  /// `unpaired`, `reachable-off:<why>`; `Bye` says nothing in particular.
  /// Completes once the Mac has the close, or after [closeWait].
  Future<void> stop([String why = 'Bye']) async {
    if (!_running) return;
    _running = false;
    _gen++;
    _retry?.cancel();
    _retry = null;
    final ws = _ws;
    _ws = null;
    if (ws != null) {
      onState?.call(false, reconnected: false);
      try {
        await ws.close(1000, why).timeout(closeWait);
      } catch (_) {}
    }
  }

  void send(Map<String, Object?> frame) {
    final ws = _ws;
    if (ws == null || ws.readyState != WebSocket.open) return;
    try {
      ws.add(jsonEncode(frame));
    } catch (_) {}
  }

  /// Says whether this phone's network is metered now (5.3).
  /// [reach] too, when known.
  void sendNet({required bool metered}) {
    if (!up) return;
    send({'t': 'net', 'metered': metered, 'reach': ?reach?.call()});
  }

  /// Push an updated versioned method map while the socket is open.
  void sendCapabilities(Map<String, int> methods) {
    if (!up) return;
    send({'t': 'can', 'methods': methods});
  }

  Future<void> _open(int gen) async {
    WebSocket ws;
    try {
      ws = await _connect(url, headers);
    } catch (_) {
      if (gen == _gen) _scheduleRetry(gen);
      return;
    }
    if (gen != _gen || !_running) {
      unawaited(ws.close(1000).catchError((_) {}));
      return;
    }
    ws.pingInterval = pingInterval;
    _ws = ws;
    _peerVersion = 0;
    final reconnected = _connects++ > 0;
    var announced = false;
    final caps = capabilities?.call();
    send({
      't': 'hello',
      'v': version,
      'device': device,
      if (caps != null && caps.isNotEmpty) 'can': caps,
      if (sleeps) 'sleeps': true,
      if (metered?.call() == true) 'metered': true,
      'reach': ?reach?.call(),
    });
    ws.listen(
      (data) {
        if (gen != _gen || data is! String) return;
        Map<String, Object?> f;
        try {
          final v = jsonDecode(data);
          if (v is! Map<String, Object?>) return;
          f = v;
        } catch (_) {
          return;
        }
        if (f['t'] == 'hello') {
          _peerVersion = (f['v'] as num?)?.toInt() ?? 1;
          // Only a link that came all the way up resets the backoff: one
          // the Mac closes right after the upgrade retries slower each time.
          _failures = 0;
          if (!announced) {
            announced = true;
            onState?.call(true, reconnected: reconnected);
          }
          return;
        }
        if (f['t'] == 'pong') return;
        onFrame(f);
      },
      onDone: () => _dropped(gen, ws, announced),
      onError: (_) => _dropped(gen, ws, announced),
      cancelOnError: true,
    );
  }

  void _dropped(int gen, WebSocket ws, bool announced) {
    if (gen != _gen || !identical(_ws, ws)) return;
    final why = ws.closeCode == 1000 ? ws.closeReason ?? '' : '';
    if (why.isNotEmpty) onGoodbye?.call(why);
    if (gen != _gen) return; // Stopped by it.
    _ws = null;
    if (announced) onState?.call(false, reconnected: false);
    _scheduleRetry(gen);
  }

  void _scheduleRetry(int gen) {
    if (!_running || gen != _gen) return;
    final wait = backoff[_failures.clamp(0, backoff.length - 1)];
    _failures++;
    _retry?.cancel();
    _retry = Timer(wait, () {
      _retry = null;
      if (_running && gen == _gen) unawaited(_open(gen));
    });
  }
}
