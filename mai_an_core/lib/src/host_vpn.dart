import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
  HostVpnGuard() : this._(inspectHostVpn);

  /// The helper beside `maian`; without it there is no VPN check.
  static String get helper =>
      '${File(Platform.resolvedExecutable).parent.path}/maian-vpn';

  HostVpnGuard._(
    this._inspect, {
    String? helper,
    Future<Process> Function()? startFixtureMonitor,
    int dnsPort = 53,
    Duration interval = const Duration(seconds: 3),
  }) : _startFixtureMonitor = startFixtureMonitor,
       _helper = helper ?? HostVpnGuard.helper,
       _dnsPort = dnsPort,
       _interval = interval;

  final Future<VpnPath> Function() _inspect;
  final String _helper;
  final Future<Process> Function()? _startFixtureMonitor;
  final _commands = <Process>{};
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
        await _command([
          'probe',
          path.name,
          path.index.toString(),
          path.address,
        ]);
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

  Future<Process> _startHelper(List<String> args) async {
    _requireLive();
    try {
      return await Process.start(_helper, args);
    } on ProcessException catch (error) {
      final verdict = _invalidate(
        'The Companion VPN helper could not start: ${error.message}. Reinstall the Companion.',
      );
      throw StateError(verdict.reason);
    }
  }

  Future<void> _startMonitor() async {
    if (!File(_helper).existsSync()) {
      throw StateError(
        'The Companion VPN helper is missing. Reinstall the Companion.',
      );
    }
    final process =
        await (_startFixtureMonitor?.call() ?? _startHelper(['monitor']));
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

  Future<String> _command(List<String> args) async {
    _requireLive();
    final process = await _startHelper(args);
    _commands.add(process);
    try {
      _requireLive();
      final result = await Future.wait([
        process.stdout.transform(utf8.decoder).join(),
        process.stderr.transform(utf8.decoder).join(),
      ]).timeout(const Duration(seconds: 30));
      final code = await process.exitCode;
      _requireLive();
      if (code != 0) {
        final reason = result[1].trim();
        if (code == 2) _invalidate(reason);
        throw StateError(reason.isEmpty ? 'The VPN helper stopped.' : reason);
      }
      return result.first.trim();
    } finally {
      _commands.remove(process);
      process.kill(ProcessSignal.sigkill);
    }
  }

  /// Resolves an engine server through this job's verified DNS connection.
  /// The caller must keep the guard alive while using the numeric answer.
  Future<InternetAddress> resolveIPv4(String host) async {
    _requireLive();
    final path = _path;
    if (path == null) {
      throw StateError('Check the host VPN before resolving a server.');
    }
    final ip = await _command([
      'resolve',
      path.name,
      path.index.toString(),
      path.address,
      path.dns,
      _dnsPort.toString(),
      host,
    ]);
    // The answer counts only if the VPN still holds in a check begun after
    // it. One already running may have read the routes before.
    if (_checking case final running?) await running;
    final verdict = await check();
    if (!verdict.ok) throw StateError(verdict.reason);
    final address = InternetAddress.tryParse(ip);
    if (address == null || address.type != InternetAddressType.IPv4) {
      throw StateError('The VPN resolver returned no IPv4 address.');
    }
    // The one address routed around the VPN is never a destination.
    if (path.endpoint.isNotEmpty && address.address == path.endpoint) {
      throw StateError("The server's address is routed around the VPN.");
    }
    return address;
  }

  HttpClient createBoundClient() {
    _requireLive();
    final path = _path;
    if (path == null) {
      throw StateError('Check the host VPN before downloading.');
    }
    // The relay resolves inside the helper, so it can't refuse the address
    // routed around the VPN. Nothing uses it today: stay closed instead.
    if (path.endpoint.isNotEmpty) {
      throw StateError(
        'HTTP downloads need a VPN that routes every public address.',
      );
    }
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    client.connectionFactory = (uri, proxy, proxyPort) async {
      _requireLive();
      if (proxy != null || !['https', 'http'].contains(uri.scheme)) {
        throw StateError('VPN downloads require direct HTTP or HTTPS.');
      }
      final relay = _Relay(_startHelper);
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
    for (final process in _commands) {
      process.kill(ProcessSignal.sigkill);
    }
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
  Future<VpnPath> Function() inspect, {
  String? helper,
  Future<Process> Function()? startMonitor,
  int dnsPort = 53,
  Duration interval = const Duration(seconds: 3),
}) => HostVpnGuard._(
  inspect,
  helper: helper,
  startFixtureMonitor: startMonitor,
  dnsPort: dnsPort,
  interval: interval,
);

/// A folder in /tmp only this user can enter, for a socket. createTemp alone
/// leaves the mode to the umask (775 on Ubuntu). /tmp keeps the path short
/// enough for Darwin's sockaddr_un.
Future<Directory> privateTempDir(String prefix) async {
  final dir = await Directory('/tmp').createTemp(prefix);
  final r = await Process.run('/bin/chmod', ['700', dir.path]);
  if (r.exitCode != 0 || (await dir.stat()).mode & 0x3f != 0) {
    await dir.delete(recursive: true);
    throw StateError('A private folder could not be made in /tmp.');
  }
  return dir;
}

class _Relay {
  _Relay(this.startHelper);
  final Future<Process> Function(List<String>) startHelper;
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
      directory = await privateTempDir('maian-vpn-');
      _check();
      final socketPath = '${directory.path}/socket';
      final process = await startHelper([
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
