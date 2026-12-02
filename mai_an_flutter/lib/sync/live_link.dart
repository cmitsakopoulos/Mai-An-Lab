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
    this.device = '',
    Future<WebSocket> Function(String url, Map<String, String> headers)?
    connect,
    this.backoff = defaultBackoff,
    this.pingInterval = const Duration(seconds: 20),
    this.closeWait = const Duration(seconds: 1),
  }) : _connect = connect ?? _defaultConnect;

  static const version = 1;

  static const defaultBackoff = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 15),
  ];

  final String url;
  final Map<String, String> headers;
  final String device;

  /// A frame from the Mac other than hello and pong. [reconnected] is true
  /// for the hello of every connection after the first, when a poke may
  /// have been missed while the socket was down.
  final void Function(Map<String, Object?> frame) onFrame;

  /// The link came up (true) or went down (false).
  final void Function(bool up, {required bool reconnected})? onState;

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

  bool get running => _running;
  bool get up => _ws?.readyState == WebSocket.open;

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
    _failures = 0;
    final reconnected = _connects++ > 0;
    var announced = false;
    send({'t': 'hello', 'v': version, 'device': device});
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
