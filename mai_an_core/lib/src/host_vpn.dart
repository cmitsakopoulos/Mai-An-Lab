import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'host_vpn_native.dart';
import 'host_vpn_platform.dart';

class VpnVerdict {
  const VpnVerdict._(
    this.ok,
    this.interfaceName,
    this.localAddress,
    this.reason,
  );
  final bool ok;
  final String? interfaceName, localAddress;
  final String reason;
}

/// One guard per job. Loss of coverage or monitoring permanently revokes the
/// job's clients. A manual retry creates a fresh guard.
final class HostVpnGuard {
  HostVpnGuard() : this._(inspectHostVpn, vpnNetworkMonitor);

  HostVpnGuard._(
    this._inspect,
    this._monitorScript, {
    int dnsPort = 53,
    Duration interval = const Duration(seconds: 3),
  }) : _dnsPort = dnsPort,
       _interval = interval;

  final Future<VpnPath> Function() _inspect;
  final String _monitorScript;
  final int _dnsPort;
  final Duration _interval;
  final _events = StreamController<VpnVerdict>.broadcast();
  final _clients = <HttpClient>{};
  final _relays = <_Relay>{};
  VpnPath? _path;
  VpnVerdict? _failure;
  Process? _monitor;
  Timer? _timer;
  Future<VpnVerdict>? _checking;
  bool _closed = false;
  Stream<VpnVerdict> get verdicts => _events.stream;

  Future<VpnVerdict> check() =>
      _checking ??= _check().whenComplete(() => _checking = null);

  Future<VpnVerdict> _check() async {
    try {
      _requireLive();
      if (_monitor == null) await _startMonitor();
      final path = await _inspect();
      _requireLive();
      if (_path != null && path != _path) {
        throw StateError('The VPN network changed during the job.');
      }
      if (_path == null) {
        final probe = await Process.run('/usr/bin/python3', [
          '-I',
          '-c',
          vpnSocketHelper,
          'probe',
          path.name,
          path.index.toString(),
          path.address,
        ]);
        if (probe.exitCode != 0) {
          throw StateError(
            'VPN socket binding failed: ${probe.stderr.toString().trim()}',
          );
        }
      }
      _requireLive();
      final result = VpnVerdict._(true, path.name, path.address, '');
      if (_path == null) _events.add(result);
      _path = path;
      _timer ??= Timer.periodic(_interval, (_) => unawaited(check()));
      return result;
    } catch (error) {
      return _invalidate(
        error is StateError ? error.message : error.toString(),
      );
    }
  }

  Future<void> _startMonitor() async {
    if (!File('/usr/bin/python3').existsSync()) {
      throw StateError(
        'Host VPN downloads require the system Python 3 runtime.',
      );
    }
    // On a clean Mac /usr/bin/python3 can be a developer-tools launcher.
    // Avoid asking the OS to open its installation dialog during a job.
    if (Platform.isMacOS &&
        (await Process.run('/usr/bin/xcode-select', ['-p'])).exitCode != 0) {
      throw StateError(
        'Host VPN downloads require Python 3 from the Mac command line tools.',
      );
    }
    final process = await Process.start('/usr/bin/python3', [
      '-I',
      '-u',
      '-c',
      _monitorScript,
    ]);
    if (_closed || _failure != null) {
      process.kill(ProcessSignal.sigkill);
      _requireLive();
    }
    _monitor = process;
    final ready = Completer<void>();
    final error = process.stderr.transform(utf8.decoder).join();
    void stop(String reason) {
      _invalidate(reason);
      if (!ready.isCompleted) ready.completeError(StateError(reason));
    }

    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (line == 'READY' && !ready.isCompleted) {
              ready.complete();
            } else if (line == 'CHANGED' && !_closed && _failure == null) {
              stop('The host network changed. Check the VPN and try again.');
              unawaited(_inspectAfterChange());
            } else {
              stop('The host VPN network monitor stopped.');
            }
          },
          onError: (Object e) => stop('VPN monitor failed: $e'),
          onDone: () async {
            stop('VPN network monitoring stopped. ${(await error).trim()}');
          },
        );
    await ready.future.timeout(const Duration(seconds: 5));
  }

  // Re-read the new route and resolver state for diagnostics. The interrupted
  // job stays revoked even if a replacement tunnel is already available.
  Future<void> _inspectAfterChange() async {
    try {
      await _inspect();
    } catch (error) {
      if (!_closed) {
        _failure = VpnVerdict._(
          false,
          null,
          null,
          error is StateError ? error.message : error.toString(),
        );
      }
    }
  }

  void _requireLive() {
    if (_failure case final f?) throw StateError(f.reason);
    if (_closed) throw StateError('The VPN guard is closed.');
  }

  HttpClient createBoundClient() {
    _requireLive();
    final path = _path;
    if (path == null) {
      throw StateError('Check the host VPN before downloading.');
    }
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    client.connectionFactory = (uri, proxy, proxyPort) async {
      _requireLive();
      if (proxy != null || !['https', 'http'].contains(uri.scheme)) {
        throw StateError('VPN downloads require direct HTTP or HTTPS.');
      }
      final relay = _Relay();
      _relays.add(relay);
      final connection = relay.connect(
        uri,
        path,
        _dnsPort,
        () => _relays.remove(relay),
        _invalidate,
      );
      return ConnectionTask.fromSocket(connection, relay.stop);
    };
    _clients.add(client);
    return client;
  }

  VpnVerdict _invalidate(String reason) {
    if (_failure case final previous?) return previous;
    final result = VpnVerdict._(false, null, null, reason);
    _failure = result;
    _stop();
    if (!_closed) _events.add(result);
    return result;
  }

  void _stop() {
    _timer?.cancel();
    _monitor?.kill(ProcessSignal.sigkill);
    for (final relay in _relays.toList()) {
      relay.stop();
    }
    for (final client in _clients) {
      client.close(force: true);
    }
    _clients.clear();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _stop();
    await _events.close();
  }
}

/// Fixture injection is intentionally outside the exported API.
HostVpnGuard testHostVpnGuard(
  Future<VpnPath> Function() inspect,
  String monitor, {
  int dnsPort = 53,
  Duration interval = const Duration(seconds: 3),
}) => HostVpnGuard._(inspect, monitor, dnsPort: dnsPort, interval: interval);

class _Relay {
  Process? _process;
  Socket? _socket;
  bool _stopped = false;

  void stop() {
    _stopped = true;
    _process?.kill(ProcessSignal.sigkill);
    _socket?.destroy();
  }

  void _check() {
    if (_stopped) throw StateError('VPN connection cancelled.');
  }

  Future<Socket> connect(
    Uri uri,
    VpnPath path,
    int dnsPort,
    void Function() done,
    void Function(String) bindingFailed,
  ) async {
    Directory? directory;
    try {
      // Short pathname for the Darwin sockaddr_un limit. createTemp uses 0700.
      directory = await Directory('/tmp').createTemp('maian-vpn-');
      _check();
      final socketPath = '${directory.path}/socket';
      final process = await Process.start('/usr/bin/python3', [
        '-I',
        '-u',
        '-c',
        vpnSocketHelper,
        'relay',
        path.name,
        path.index.toString(),
        path.address,
        socketPath,
        path.dns,
        dnsPort.toString(),
        uri.host,
        uri.port.toString(),
      ]);
      _process = process;
      _check();
      final errors = process.stderr.transform(utf8.decoder).join();
      final ready = await process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .firstWhere((line) => line == 'READY', orElse: () => '')
          .timeout(const Duration(seconds: 29));
      if (ready.isEmpty) {
        final detail = (await errors).trim();
        if (await process.exitCode == 2) {
          bindingFailed('VPN socket binding failed: $detail');
        }
        throw SocketException('VPN connection failed: $detail');
      }
      _check();
      final socket = await Socket.connect(
        InternetAddress(socketPath, type: InternetAddressType.unix),
        0,
      );
      _socket = socket;
      _check();
      if (uri.scheme == 'https') {
        _socket = await SecureSocket.secure(
          socket,
          host: uri.host,
        ).timeout(const Duration(seconds: 15));
        _check();
      }
      unawaited(process.exitCode.then((_) => done()));
      return _socket!;
    } catch (_) {
      stop();
      done();
      rethrow;
    } finally {
      if (directory != null) await directory.delete(recursive: true);
    }
  }
}
