import 'dart:async';
import 'dart:math';

import 'package:mai_an_lab/soulseek/soulseek_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';

/// In-process stand-in for the engine APK: plausible, deterministic search
/// responses and downloads that run on timers. It opens no sockets, writes
/// no files and every username starts with `sim_`, so nothing it shows can
/// be mistaken for the real network.
class SimulatedSoulseekEngine implements SoulseekEngine {
  SimulatedSoulseekEngine({
    this.speed = 1.0,
    this.searchWindow = const Duration(seconds: 8),
  });

  /// Time multiplier for tests (0.01 runs everything 100x faster).
  final double speed;
  final Duration searchWindow;

  bool _connected = false;
  bool _draining = false;
  final _open = <StreamController<Object>>{};

  /// Downloads whose bytes are moving right now.
  final _moving = <StreamController<Object>>{};
  final _ended = StreamController<EngineEnd>.broadcast();

  /// The networkId the last [connect] was bound to (tests check it).
  String? boundNetworkId;

  Duration _d(int ms) => Duration(microseconds: (ms * 1000 * speed).round());

  @override
  Future<void> connect({
    required String username,
    required String password,
    required int listenPort,
    required String networkId,
    EngineSetup setup = const EngineSetup(),
  }) async {
    if (networkId.isEmpty) {
      throw SoulseekEngineException('No VPN network to bind to.');
    }
    await Future<void>.delayed(_d(700));
    if (password == 'wrong') {
      throw SoulseekEngineException('Login rejected (simulated).');
    }
    boundNetworkId = networkId;
    _draining = false;
    _connected = true;
  }

  @override
  Stream<EngineEnd> get ended => _ended.stream;

  @override
  Future<void> setDraining(bool on) async {
    _draining = on;
    _checkDrained();
  }

  void _checkDrained() {
    if (_connected && _draining && _moving.isEmpty) {
      unawaited(_end(const EngineEnd(EngineEndReason.drained)));
    }
  }

  /// The engine ending the session itself (tests use it to stand in for the
  /// engine process dying or seeing the VPN go).
  Future<void> simulateEnd(EngineEnd end) => _end(end);

  Future<void> _end(EngineEnd end) async {
    if (!_connected) return;
    await disconnect();
    _ended.add(end);
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
    _draining = false;
    _moving.clear();
    for (final c in [..._open]) {
      if (!c.isClosed) {
        c.addError(SoulseekEngineException('Disconnected'));
        // Not awaited: a controller nobody listens to never finishes closing.
        unawaited(c.close());
      }
    }
    _open.clear();
  }

  @override
  Stream<SoulseekResponse> search(String query) {
    final out = StreamController<SoulseekResponse>();
    if (!_connected) {
      out.addError(SoulseekEngineException('Not connected'));
      out.close();
      return out.stream;
    }
    _open.add(out);
    final rng = Random(query.toLowerCase().hashCode);
    final peers = 6 + rng.nextInt(18);
    final timers = <Timer>[];
    for (var i = 0; i < peers; i++) {
      // Responses trickle in, most in the first few seconds.
      final at = 250 + (pow(rng.nextDouble(), 2) * 6000).round();
      timers.add(
        Timer(_d(at), () {
          if (!out.isClosed) out.add(_fakeResponse(query, i, rng));
        }),
      );
    }
    timers.add(
      Timer(
        Duration(microseconds: (searchWindow.inMicroseconds * speed).round()),
        () {
          _open.remove(out);
          if (!out.isClosed) out.close();
        },
      ),
    );
    out.onCancel = () {
      for (final t in timers) {
        t.cancel();
      }
      _open.remove(out);
    };
    return out.stream;
  }

  /// API version 2's features aren't simulated (yet).
  @override
  Future<Map<String, Object?>> call(
    String method, [
    Map<String, Object?> args = const {},
  ]) async => throw SoulseekEngineException('Not simulated: $method');

  @override
  Stream<EngineEvent> get events => const Stream.empty();

  @override
  Stream<TransferUpdate> download(String username, SoulseekFile file) {
    final out = StreamController<TransferUpdate>();
    if (!_connected) {
      out.addError(SoulseekEngineException('Not connected'));
      out.close();
      return out.stream;
    }
    _open.add(out);
    Timer? timer;
    var bytes = 0;
    final rng = Random(file.filename.hashCode);
    // Peers 7 and up have no free slot: they queue us and barely move, which
    // is what "close the app" should pause (D5).
    final peerNo = int.tryParse(username.replaceAll(RegExp(r'\D'), '')) ?? 0;
    var queue = peerNo >= 7 ? 3 + rng.nextInt(20) : 0;
    final fails = peerNo == 5;
    out.add(const TransferUpdate(TransferState.requested));

    void tick() {
      if (out.isClosed) return;
      if (fails) {
        out.add(
          const TransferUpdate(
            TransferState.failed,
            message: 'Peer went offline (simulated)',
          ),
        );
        out.close();
        _open.remove(out);
        return;
      }
      if (queue > 0) {
        out.add(
          TransferUpdate(TransferState.queuedRemotely, queuePosition: queue),
        );
        if (rng.nextDouble() < 0.25) queue--;
        timer = Timer(_d(4000), tick);
        return;
      }
      // ~2-6 MB/s, so a FLAC track takes a few seconds.
      _moving.add(out);
      bytes += 2000000 + rng.nextInt(4000000);
      if (bytes >= file.size) {
        out.add(TransferUpdate(TransferState.transferring, bytes: file.size));
        out.add(TransferUpdate(TransferState.completed, bytes: file.size));
        out.close();
        _open.remove(out);
        _moving.remove(out);
        _checkDrained();
        return;
      }
      out.add(TransferUpdate(TransferState.transferring, bytes: bytes));
      timer = Timer(_d(500), tick);
    }

    timer = Timer(_d(900), tick);
    out.onCancel = () {
      timer?.cancel();
      _open.remove(out);
      if (_moving.remove(out)) _checkDrained();
    };
    return out.stream;
  }

  // ── Fake data ──────────────────────────────────────────────────────────

  static const _titles = [
    'Opening',
    'Northern Lights',
    'Afterglow',
    'Midnight Drive',
    'Paper Boats',
    'Static',
    'Low Tide',
    'Glass House',
    'Undertow',
    'Echoes',
    'Ember',
    'Closing',
  ];

  SoulseekResponse _fakeResponse(String query, int peer, Random rng) {
    final name = query
        .trim()
        .split(RegExp(r'\s+'))
        .map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
        .join(' ');
    final year = 1995 + rng.nextInt(30);
    final kind = rng.nextInt(3); // 0 flac 16/44, 1 flac 24/96, 2 mp3 320
    final ext = kind == 2 ? 'mp3' : 'flac';
    final tag = switch (kind) {
      0 => ' [FLAC]',
      1 => ' [24-96]',
      _ => ' [320]',
    };
    final folder = '@@sim\\Music\\$name\\$name ($year)$tag';
    final count = 6 + rng.nextInt(7);
    final files = <SoulseekFile>[];
    for (var t = 0; t < count; t++) {
      final secs = 150 + rng.nextInt(240);
      final bitRate = switch (kind) {
        0 => 800 + rng.nextInt(300),
        1 => 2500 + rng.nextInt(900),
        _ => 320,
      };
      files.add(
        SoulseekFile(
          filename:
              '$folder\\${(t + 1).toString().padLeft(2, '0')} - '
              '${_titles[(t + peer) % _titles.length]}.$ext',
          size: (bitRate * 1000 / 8 * secs).round(),
          bitRate: bitRate,
          bitDepth: kind == 1 ? 24 : (kind == 0 ? 16 : null),
          sampleRate: kind == 1 ? 96000 : 44100,
          lengthSeconds: secs,
        ),
      );
    }
    final queued = peer >= 7;
    return SoulseekResponse(
      username: 'sim_peer_${peer.toString().padLeft(2, '0')}',
      files: files,
      hasFreeUploadSlot: !queued,
      uploadSpeed: 200000 + rng.nextInt(5000000),
      queueLength: queued ? 3 + rng.nextInt(40) : 0,
    );
  }
}
