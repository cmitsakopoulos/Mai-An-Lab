import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/host_vpn.dart';
import 'package:mai_an_core/sources/source_config.dart';
import 'package:mai_an_core/search_result.dart';

import 'addressed_download_runner.dart';

/// A single API v2 engine process. The authenticated controller owns its
/// socket until the last file, cancellation or loss of VPN coverage.
class HostSoulseek {
  HostSoulseek._(this._process, this._socket, this._private) {
    _socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) {
            try {
              _receive(jsonDecode(line) as Map<String, dynamic>);
            } catch (_) {
              abort(
                const DownloadFailure(
                  'engineProtocol',
                  'Invalid reply from the Soulseek engine.',
                ),
              );
            }
          },
          onDone: () => abort(_lost),
          onError: (Object _) => abort(_lost),
        );
  }

  static const _lost = DownloadFailure(
    'engineStopped',
    'The Soulseek engine stopped.',
  );
  static const _vpn = DownloadFailure(
    'vpnLost',
    'The VPN on the download device stopped.',
  );
  final Process _process;
  final Socket _socket;
  final Directory _private;
  final _pending = <int, Completer<Map<String, dynamic>>>{};
  int _sequence = 0;
  int _file = 0;
  Completer<String>? _transfer;
  void Function(int bytes)? _progress;
  DownloadFailure? _failure;
  Timer? _renew;
  StreamSubscription<VpnVerdict>? _watch;

  bool get failed => _failure != null;

  static Future<HostSoulseek> start(
    String binary,
    Directory downloads,
    int version,
  ) async {
    final directory = await Directory('/tmp').createTemp('maian-');
    final path = directory.path + '/engine.sock';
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
      unawaited(process.stderr.drain<void>());
      final line = await process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 12));
      final ready = jsonDecode(line)['ready'];
      if (ready['engineVersion'] != version ||
          ready['apiVersion'] != 2 ||
          ready['network'] != 'guarded' ||
          ready['socket'] != path ||
          ready['pid'] != process.pid) {
        throw const DownloadFailure(
          'engineVersion',
          'Update the Soulseek engine on the download device.',
        );
      }
      final socket = await Socket.connect(
        InternetAddress(path, type: InternetAddressType.unix),
        0,
        timeout: const Duration(seconds: 5),
      );
      return HostSoulseek._(process, socket, directory);
    } catch (_) {
      process?.kill(ProcessSignal.sigkill);
      await process?.exitCode;
      await directory.delete(recursive: true);
      rethrow;
    }
  }

  Future<Map<String, dynamic>> call(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    if (_failure case final failure?) throw failure;
    final seq = ++_sequence;
    final result = _pending[seq] = Completer<Map<String, dynamic>>();
    try {
      _socket.writeln(jsonEncode({'seq': seq, 'method': method, 'args': args}));
      final data = await result.future.timeout(const Duration(seconds: 30));
      if (data['error'] case final String error) {
        throw DownloadFailure('engine', error);
      }
      return data;
    } finally {
      _pending.remove(seq);
    }
  }

  void _receive(Map<String, dynamic> frame) {
    if (frame['cb'] == 'onEnded') {
      abort(
        DownloadFailure(
          'sessionEnded',
          frame['message'] ?? 'The Soulseek session ended.',
        ),
      );
      return;
    }
    if (frame['cb'] == 'onTransfer' && frame['id'] == _file) {
      final pending = _transfer;
      if (pending == null || pending.isCompleted) return;
      final update = frame['json'] as Map;
      if (update['bytes'] case final int count) _progress?.call(count);
      switch (update['state']) {
        case 'completed':
          pending.complete(update['localPath'] as String);
        case 'failed':
        case 'cancelled':
        case 'paused':
          pending.completeError(
            DownloadFailure(
              'peer',
              update['message'] ?? 'The peer stopped the download.',
            ),
          );
      }
      return;
    }
    if (frame['seq'] case final int seq) {
      _pending.remove(seq)?.complete(frame['result'] as Map<String, dynamic>);
    }
  }

  Future<void> login(
    HostVpnGuard guard,
    Map<String, Object?> credentials,
    List<Map<String, Object?>> parts,
  ) async {
    final info = await call('apiVersion');
    if (info['apiVersion'] != 2 ||
        info['network'] != 'guarded' ||
        info['guardLeaseSeconds'] != 15) {
      throw const DownloadFailure(
        'engineGuard',
        'Update the host engine for VPN support.',
      );
    }
    _watch = guard.verdicts.listen((event) {
      if (!event.ok) abort(_vpn);
    });
    final verdict = await guard.check();
    if (!verdict.ok) throw _vpn;
    final address = await guard.resolveIPv4('server.slsknet.org');
    for (final part in parts) {
      await call('setShares', part);
    }
    await call('setClientVersion', {'version': kSoulseekDefaultClientVersion});
    await call('setUploadLimits', {
      'wifi': credentials['upload_slots_wifi'] ?? 3,
      'cellular': credentials['upload_slots_cellular'] ?? 1,
    });
    Future<void> renew() async {
      if (!(await guard.check()).ok) throw _vpn;
      await call('vpnGuard', {'ok': true});
    }

    await renew();
    _renew = Timer.periodic(const Duration(seconds: 4), (_) {
      unawaited(renew().catchError((Object _) => abort(_vpn)));
    });
    await call('connect', {
      'username': credentials['username'],
      'password': credentials['password'],
      'listenPort': credentials['listen_port'],
      'networkId': '${verdict.interfaceName}/${verdict.localAddress}',
      'serverAddress': address.address,
    });
  }

  Future<String> getFile(SearchResult item, void Function(int) progress) async {
    final pending = _transfer = Completer<String>();
    _progress = progress;
    try {
      final reply =
          call('download', {
            'id': ++_file,
            'username': item.peer!.username,
            'filename': item.filename,
            'size': item.size,
          }).then<void>(
            (_) {},
            onError: (Object error) {
              if (!pending.isCompleted) pending.completeError(error);
            },
          );
      final file = await pending.future;
      await reply;
      return file;
    } finally {
      _transfer = null;
      _progress = null;
    }
  }

  void abort(DownloadFailure reason) {
    if (_failure != null) return;
    _failure = reason;
    _renew?.cancel();
    _socket.destroy();
    for (final pending in _pending.values) {
      pending.completeError(reason);
    }
    _pending.clear();
    final file = _transfer;
    if (file != null && !file.isCompleted) file.completeError(reason);
  }

  Future<void> close() async {
    abort(_lost);
    await _watch?.cancel();
    await _process.exitCode.timeout(
      const Duration(seconds: 3),
      onTimeout: () {
        _process.kill(ProcessSignal.sigkill);
        return _process.exitCode;
      },
    );
    await _private.delete(recursive: true);
  }
}
