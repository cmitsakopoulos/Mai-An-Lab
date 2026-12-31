import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/host_vpn.dart';
import 'package:mai_an_core/soulseek.dart';

/// The line protocol to one host engine process (HOST.md): JSON objects,
/// one per line, both ways. A seam so the mapping below runs in tests
/// without a process.
abstract class HostEngineLink {
  /// Every line from the engine, decoded. Closes when the socket does.
  Stream<Map<String, Object?>> get frames;

  void send(Map<String, Object?> frame);

  /// Ends the socket and the process. Safe to call twice.
  Future<void> close();
}

/// The engine binary started with `--socket`, bound to the VPN guard
/// (`--network vpn`), downloading into [downloads].
class ProcessEngineLink implements HostEngineLink {
  ProcessEngineLink._(this._process, this._socket, this._private) {
    _frames = _socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .map((line) => (jsonDecode(line) as Map).cast<String, Object?>())
        .asBroadcastStream();
  }

  final Process _process;
  final Socket _socket;
  final Directory _private;
  late final Stream<Map<String, Object?>> _frames;
  bool _closed = false;

  static Future<ProcessEngineLink> start(
    String binary,
    Directory downloads,
    int version,
  ) async {
    final directory = await privateTempDir('maian-');
    final path = '${directory.path}/engine.sock';
    Process? process;
    try {
      process = await Process.start(binary, [
        '--socket',
        path,
        '--network',
        'vpn',
        '--downloads',
        downloads.absolute.path,
      ]);
      // Read to the end, so the engine never blocks; the first line says why
      // when it does not start.
      String? why;
      final said = process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .forEach((line) => why ??= line);
      final line = await process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .firstWhere((_) => true, orElse: () => '')
          .timeout(const Duration(seconds: 12));
      if (line.isEmpty) {
        await said.timeout(const Duration(seconds: 2), onTimeout: () {});
        throw SoulseekEngineException(
          'The Soulseek engine did not start${why == null ? '.' : ': $why'}',
        );
      }
      final ready = jsonDecode(line)['ready'];
      if (ready['engineVersion'] != version ||
          ready['apiVersion'] != 2 ||
          ready['network'] != 'guarded' ||
          ready['socket'] != path ||
          ready['pid'] != process.pid) {
        throw SoulseekEngineException(
          'Update the Soulseek engine on this computer.',
        );
      }
      final socket = await Socket.connect(
        InternetAddress(path, type: InternetAddressType.unix),
        0,
        timeout: const Duration(seconds: 5),
      );
      return ProcessEngineLink._(process, socket, directory);
    } catch (_) {
      process?.kill(ProcessSignal.sigkill);
      await process?.exitCode;
      await directory.delete(recursive: true);
      rethrow;
    }
  }

  @override
  Stream<Map<String, Object?>> get frames => _frames;

  @override
  void send(Map<String, Object?> frame) {
    if (!_closed) _socket.writeln(jsonEncode(frame));
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    // The socket is the engine's attach: closing it ends the session and
    // the process exits on its own (HOST.md §2).
    _socket.destroy();
    await _process.exitCode.timeout(
      const Duration(seconds: 3),
      onTimeout: () {
        _process.kill(ProcessSignal.sigkill);
        return _process.exitCode;
      },
    );
    if (await _private.exists()) await _private.delete(recursive: true);
  }
}

/// [SoulseekEngine] in the Companion (5.2 F8, D25): the same interface the
/// phone's binder transport implements, over the host engine's socket, so
/// the shared session runs unchanged on both.
///
/// One engine process per session: [connect] starts it, [disconnect] or
/// the engine's own end stops it. The VPN guard is the platform's
/// ([HostSoulseekPlatform.guard]); the engine trusts the VPN only while
/// this renews its lease (every 4 s, HOST.md §4), and the guard's loss
/// ends the session here too, not only through the platform.
class HostSoulseekEngine implements SoulseekEngine {
  HostSoulseekEngine({
    required this.launch,
    required this.guard,
    this.serverHost = 'server.slsknet.org',
    this.renewEvery = const Duration(seconds: 4),
    this.callTimeout = const Duration(seconds: 30),
  });

  final Future<HostEngineLink> Function() launch;
  final HostVpnGuard Function() guard;

  /// Resolved through the VPN's own DNS and handed to the engine. Null
  /// keeps the engine's built-in address (the loopback fixture server).
  final String? serverHost;
  final Duration renewEvery;
  final Duration callTimeout;

  static int _nextId = 1;
  int _sequence = 0;

  HostEngineLink? _link;
  StreamSubscription<Map<String, Object?>>? _frameSub;
  StreamSubscription<VpnVerdict>? _verdictSub;
  Timer? _renew;
  bool _inSession = false;

  final _pending = <int, Completer<Map<String, Object?>>>{};
  final _ended = StreamController<EngineEnd>.broadcast();
  final _events = StreamController<EngineEvent>.broadcast();
  final _searches = <int, StreamController<SoulseekResponse>>{};
  final _downloads = <int, StreamController<TransferUpdate>>{};

  @override
  Stream<EngineEnd> get ended => _ended.stream;

  @override
  Stream<EngineEvent> get events => _events.stream;

  @override
  Future<void> connect({
    required String username,
    required String password,
    required int listenPort,
    required String networkId,
    EngineSetup setup = const EngineSetup(),
  }) async {
    if (_link != null) {
      throw SoulseekEngineException('Already connected.');
    }
    _inSession = true;
    try {
      final link = _link = await launch();
      _frameSub = link.frames.listen(
        _onFrame,
        onError: (Object _) => _lost(),
        onDone: _lost,
      );
      final info = await call('apiVersion');
      if (info['apiVersion'] != 2 ||
          info['network'] != 'guarded' ||
          info['guardLeaseSeconds'] != 15) {
        throw SoulseekEngineException(
          'Update the Soulseek engine on this computer for VPN support.',
        );
      }
      final g = guard();
      _verdictSub = g.verdicts.listen((v) {
        if (!v.ok) _end(EngineEndReason.network, v.reason);
      });
      await _renewLease(g);
      _renew = Timer.periodic(renewEvery, (_) {
        _renewLease(g).catchError((Object e) {
          _end(EngineEndReason.network, '$e');
        });
      });
      for (final part in setup.shareParts) {
        await call('setShares', part);
      }
      await call('setClientVersion', {'version': setup.clientVersion});
      await call('setUploadLimits', {
        'wifi': setup.uploadSlotsWifi,
        'cellular': setup.uploadSlotsCellular,
      });
      try {
        await call('setWishlist', {'terms': setup.wishlist});
      } on SoulseekEngineException catch (e) {
        soulseekLog('Soulseek setWishlist: $e');
      }
      final server = serverHost;
      final address = server == null ? null : await g.resolveIPv4(server);
      await call('connect', {
        'username': username,
        'password': password,
        'listenPort': listenPort,
        'networkId': networkId,
        'serverAddress': ?address?.address,
      });
    } catch (e) {
      _inSession = false;
      await _shut();
      if (e is SoulseekEngineException) rethrow;
      throw SoulseekEngineException(e is StateError ? e.message : '$e');
    }
  }

  Future<void> _renewLease(HostVpnGuard g) async {
    final verdict = await g.check();
    if (!verdict.ok) throw SoulseekEngineException(verdict.reason);
    await call('vpnGuard', {'ok': true});
  }

  @override
  Future<void> disconnect() async {
    final wasIn = _inSession;
    _inSession = false;
    if (wasIn && _link != null) {
      try {
        await call('disconnect').timeout(const Duration(seconds: 5));
      } catch (e) {
        // Closing the socket below ends the session anyway.
        soulseekLog('Soulseek engine disconnect: $e');
      }
    }
    await _shut();
  }

  @override
  Future<void> setDraining(bool on) async {
    await call('setDraining', {'on': on});
  }

  @override
  Stream<SoulseekResponse> search(String query) {
    final id = _nextId++;
    late final StreamController<SoulseekResponse> c;
    c = StreamController<SoulseekResponse>(
      onListen: () => call('search', {
        'id': id,
        'query': query,
      }).then<void>((_) {}, onError: (Object e) => _finish(_searches, id, e)),
      onCancel: () {
        if (_searches.remove(id) != null) {
          unawaited(_quiet('cancelSearch', {'id': id}));
        }
      },
    );
    _searches[id] = c;
    return c.stream;
  }

  @override
  Stream<TransferUpdate> download(String username, SoulseekFile file) {
    final id = _nextId++;
    late final StreamController<TransferUpdate> c;
    c = StreamController<TransferUpdate>(
      onListen: () => call('download', {
        'id': id,
        'username': username,
        'filename': file.filename,
        'size': file.size,
      }).then<void>((_) {}, onError: (Object e) => _finish(_downloads, id, e)),
      onCancel: () {
        if (_downloads.remove(id) != null) {
          unawaited(_quiet('cancelDownload', {'id': id}));
        }
      },
    );
    _downloads[id] = c;
    return c.stream.map((update) {
      // A malformed completion must fail the owning job. Without a path
      // the Mac cannot file it, and the engine has closed the stream.
      if (update.state == TransferState.completed &&
          (update.bytes != file.size ||
              update.localPath?.trim().isNotEmpty != true)) {
        return const TransferUpdate(
          TransferState.failed,
          message: 'The downloaded file is missing or incomplete.',
        );
      }
      return update;
    });
  }

  @override
  Future<Map<String, Object?>> call(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    final link = _link;
    if (link == null) {
      throw SoulseekEngineException('The Soulseek engine is not running.');
    }
    final json = jsonEncode(args);
    if (utf8.encode(json).length > maxCallArgsBytes) {
      throw SoulseekEngineException(
        'Too much to send to the Soulseek engine at once.',
      );
    }
    final seq = ++_sequence;
    final reply = _pending[seq] = Completer<Map<String, Object?>>();
    try {
      link.send({'seq': seq, 'method': method, 'args': args});
      final result = await reply.future.timeout(callTimeout);
      final error = result['error'];
      if (error is String && error.isNotEmpty) {
        throw SoulseekEngineException(error);
      }
      return result;
    } on TimeoutException {
      throw SoulseekEngineException(
        'The Soulseek engine did not answer $method.',
      );
    } finally {
      _pending.remove(seq);
    }
  }

  /// The engine's `Calls.MaxArgsBytes`, as on the phone.
  static const maxCallArgsBytes = 64 * 1024;

  Future<void> _quiet(String method, [Map<String, Object?>? args]) async {
    try {
      await call(method, args ?? const {});
    } catch (e) {
      soulseekLog('Soulseek engine $method: $e');
    }
  }

  void _onFrame(Map<String, Object?> f) {
    final id = (f['id'] as num?)?.toInt();
    switch (f['cb']) {
      case null:
        final seq = (f['seq'] as num?)?.toInt();
        final result = f['result'];
        _pending
            .remove(seq)
            ?.complete(
              result is Map
                  ? result.cast<String, Object?>()
                  : {'error': 'The Soulseek engine sent an unreadable reply.'},
            );
      case 'onSearchResponse':
        final c = _searches[id];
        final r = c == null ? null : parseSoulseekResponse(f['json']);
        if (r != null) c!.add(r);
      case 'onSearchDone':
        final err = '${f['error'] ?? ''}';
        _finish(
          _searches,
          id,
          err.isEmpty ? null : SoulseekEngineException(err),
        );
      case 'onTransfer':
        final c = _downloads[id];
        final u = c == null ? null : parseSoulseekTransfer(f['json']);
        if (u == null) return;
        c!.add(u);
        if (u.state.isFinished) _finish(_downloads, id);
      case 'onEnded':
        final end = EngineEnd.fromWire(f['reason'], f['message']);
        _end(end.reason, end.message);
      case 'onEvent':
        final type = f['type'];
        final data = f['json'];
        if (!_inSession || type is! String || data is! Map) return;
        _events.add(EngineEvent(type, data.cast<String, Object?>()));
    }
  }

  /// The socket closed under a live session: the process is gone.
  void _lost() => _end(
    EngineEndReason.died,
    'The Soulseek engine on this computer stopped.',
  );

  /// The session ended from the engine's side (or the VPN's): tell the
  /// session once, then stop the process.
  void _end(EngineEndReason reason, [String? message]) {
    if (!_inSession) return;
    _inSession = false;
    if (reason == EngineEndReason.network) {
      // Revoke the lease at once rather than letting it run out.
      _link?.send({
        'seq': ++_sequence,
        'method': 'vpnGuard',
        'args': {'ok': false, 'message': ?message},
      });
    }
    _closeAll();
    _ended.add(EngineEnd(reason, message));
    unawaited(_shut());
  }

  Future<void> _shut() async {
    _renew?.cancel();
    _renew = null;
    await _verdictSub?.cancel();
    _verdictSub = null;
    final link = _link;
    _link = null;
    await _frameSub?.cancel();
    _frameSub = null;
    for (final p in _pending.values) {
      if (!p.isCompleted) {
        p.completeError(SoulseekEngineException('The session ended.'));
      }
    }
    _pending.clear();
    _closeAll();
    await link?.close();
  }

  void _finish<T>(Map<int, StreamController<T>> m, int? id, [Object? error]) {
    final c = m.remove(id);
    if (c == null) return;
    if (error != null) c.addError(error);
    unawaited(c.close());
  }

  void _closeAll() {
    for (final id in [..._searches.keys]) {
      _finish(_searches, id);
    }
    for (final id in [..._downloads.keys]) {
      _finish(_downloads, id);
    }
  }
}

/// [SoulseekPlatform] in the Companion: the VPN guard stands in for
/// Android's network callback, and the Companion's own notices for the
/// phone's cards.
///
/// One guard per session: the gate's check makes a fresh one when there's
/// no session (a failed guard stays failed, HostVpnGuard), the session
/// watches it while online, and going offline closes it.
class HostSoulseekPlatform implements SoulseekPlatform {
  HostSoulseekPlatform({
    required this.identity,
    HostVpnGuard Function()? newGuard,
    this.onStatus,
    this.onAlert,
  }) : _newGuard = newGuard ?? HostVpnGuard.new;

  final Future<EngineIdentity> Function() identity;
  final HostVpnGuard Function() _newGuard;

  /// The Companion's "Soulseek is online" line; null clears it.
  final void Function(({String title, String content})? status)? onStatus;

  /// A notice for a state change (macOS notification, the page's toast).
  final void Function(String title, String content)? onAlert;

  HostVpnGuard? _guard;
  bool _guardFailed = false;
  bool _watching = false;
  StreamSubscription<VpnVerdict>? _guardSub;
  final _changes = StreamController<NetworkStatus>.broadcast();
  final _actions = StreamController<String>.broadcast();

  /// The guard of the session that is starting or online.
  HostVpnGuard get guard => _guard ??= _openGuard();

  HostVpnGuard _openGuard() {
    final g = _newGuard();
    _guardFailed = false;
    _guardSub = g.verdicts.listen((v) {
      if (!v.ok) _guardFailed = true;
      if (_watching) _changes.add(_status(v));
    });
    return g;
  }

  Future<void> _dropGuard() async {
    final g = _guard;
    _guard = null;
    await _guardSub?.cancel();
    _guardSub = null;
    await g?.close();
  }

  static NetworkStatus _status(VpnVerdict v) => v.ok
      ? NetworkStatus(
          known: true,
          vpn: true,
          internet: true,
          validated: true,
          networkId: '${v.interfaceName}/${v.localAddress}',
        )
      : const NetworkStatus(known: true);

  @override
  Future<NetworkStatus> networkStatus() async {
    // Before a session a failed guard is replaced; during one it stays
    // failed, so the session can't mistake a new tunnel for its own.
    if (_guardFailed && !_watching) await _dropGuard();
    return _status(await guard.check());
  }

  @override
  Stream<NetworkStatus> get networkChanges => _changes.stream;

  @override
  Future<void> watchNetwork(bool on) async {
    _watching = on;
    if (!on) await _dropGuard();
  }

  /// The Companion's window and notices are how it shows it is online.
  @override
  Future<NotificationHealth> notificationHealth() async =>
      const NotificationHealth(
        enabled: true,
        statusChannelOk: true,
        alertsChannelOk: true,
      );

  @override
  Future<void> openNotificationSettings() async {}

  @override
  Future<void> showStatus({
    required String title,
    required String content,
  }) async => onStatus?.call((title: title, content: content));

  @override
  Future<void> clearStatus() async => onStatus?.call(null);

  @override
  Future<void> alert({required String title, required String content}) async =>
      onAlert?.call(title, content);

  @override
  Future<EngineIdentity> engineIdentity() => identity();

  @override
  Stream<String> get actions => _actions.stream;

  /// A button on the Companion's page or menu (`offline`: Go offline).
  void act(String action) => _actions.add(action);
}
