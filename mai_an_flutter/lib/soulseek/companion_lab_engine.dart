import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show MethodChannel;

import 'soulseek_engine.dart';
import 'soulseek_models.dart';
import 'iphone_file_destination.dart';
import 'soulseek_native_engine.dart';

const companionLabHost = String.fromEnvironment('COMPANION_LAB_HOST');
const companionLabCertificate = String.fromEnvironment('COMPANION_LAB_CERT');
const companionLabConfigured =
    companionLabHost != '' && companionLabCertificate != '';

/// The pinned certificate and address come from the Mac's fixture at build
/// time. Only a per-phone Companion key ever leaves the controller.
class CompanionLabPairing {
  CompanionLabPairing(this.host, Uint8List der, {String? pairedDeviceKey})
    : _mac = sha256.convert([...utf8.encode(host), 0, ...der]).toString(),
      _key = pairedDeviceKey,
      _http = HttpClient() {
    if (InternetAddress.tryParse(host)?.type != InternetAddressType.IPv4 ||
        der.isEmpty) {
      throw ArgumentError('Expected the selected Mac and its certificate.');
    }
    // Both HTTP framing and WebSocket upgrade run over this verified TLS
    // socket. Check the actual leaf even if the OS already trusts its issuer.
    _http.connectionFactory = (uri, proxyHost, proxyPort) async {
      if (uri.host != host ||
          !{47360, 47380}.contains(uri.port) ||
          proxyHost != null) {
        throw StateError('Unexpected Companion endpoint.');
      }
      final tcp = await Socket.startConnect(host, uri.port);
      final verified = () async {
        final raw = await tcp.socket;
        try {
          final tls = await SecureSocket.secure(
            raw,
            host: host,
            context: SecurityContext(withTrustedRoots: false),
            onBadCertificate: (cert) => listEquals(cert.der, der),
          ).timeout(const Duration(seconds: 5));
          if (!listEquals(tls.peerCertificate?.der, der)) {
            tls.destroy();
            throw const HandshakeException('Wrong Companion certificate.');
          }
          return tls;
        } catch (_) {
          raw.destroy();
          rethrow;
        }
      }();
      return ConnectionTask.fromSocket(verified, tcp.cancel);
    };
    _http.findProxy = (_) => 'DIRECT';
    _http.connectionTimeout = const Duration(seconds: 5);
  }
  final String host;
  final HttpClient _http;
  String? _key;
  bool get paired => _key != null;
  final String _mac;
  static const _storage = MethodChannel('mai_an/app');
  Future<bool> restore() async {
    _key = await _storage.invokeMethod<String>('previewPairingRead', {
      'mac': _mac,
    });
    return _key != null;
  }

  Future<void> remember() => _storage.invokeMethod<void>('previewPairingSave', {
    'mac': _mac,
    'key': _key,
  });
  Future<void> forget() async {
    _key = null;
    await _storage.invokeMethod<void>('previewPairingForget', {'mac': _mac});
  }

  Future<void> pair(String pin) async {
    _key = null;
    final req = await _http.postUrl(Uri.http('$host:47360', '/api/v1/pair'));
    req.followRedirects = false;
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({'pin': pin, 'device_name': 'iPhone Soulseek lab'}));
    final res = await req.close().timeout(const Duration(seconds: 6));
    final body = await res.transform(utf8.decoder).join();
    if (res.statusCode != 200) {
      if (res.statusCode == 403) {
        throw const FormatException(
          'Code rejected. Open Soulseek Pairing Code on your Mac, click Refresh, and enter the current four digits.',
        );
      }
      throw const FormatException(
        'Pairing is unavailable. Check that Private iPhone Companion is running and try again.',
      );
    }
    final token = (jsonDecode(body) as Map)['token'];
    if (token is! String || token.isEmpty) {
      throw const FormatException('Missing device key.');
    }
    _key = token;
  }

  Future<WebSocket> open({bool live = false}) async {
    final key = _key;
    if (key == null) throw StateError('Pair this iPhone with the Mac first.');
    return WebSocket.connect(
      live ? 'ws://$host:47380/live/session' : 'ws://$host:47360/lab/session',
      headers: {'authorization': 'Bearer $key'},
      customClient: _http,
      compression: CompressionOptions.compressionOff,
    );
  }

  void dispose() {
    _key = null;
    _http.close(force: true);
  }
}

/// Reuses the Android bridge's v2 search and transfer streams. Credentials,
/// forwarded ports and phone share configuration are never sent to the host.
class CompanionLabEngine extends NativeSoulseekEngine
    implements CompanionCommunity {
  @override
  String? get communityScope => (wire as _LabWire).communityScope;
  CompanionLabEngine(
    CompanionLabPairing pairing,
    Directory music, {
    bool live = false,
  }) : super(wire: _LabWire(pairing, music, live));
  @override
  Future<void> connect({
    required String username,
    required String password,
    required int listenPort,
    required String networkId,
    EngineSetup setup = const EngineSetup(),
  }) async {
    attachWire();
    try {
      await (wire as _LabWire).open();
    } catch (_) {
      await disconnect();
      rethrow;
    }
  }
}

class _IncomingFile {
  _IncomingFile(this.file);
  final SoulseekFile file;
  Directory? staging;
  RandomAccessFile? output;
  int received = 0;

  void start(Directory folder) {
    staging = folder.createTempSync('.soulseek-part-');
    output = File('${staging!.path}/data.part').openSync(mode: FileMode.write);
  }

  void chunk(Map<String, Object?> frame) {
    final encoded = frame['data'] as String;
    if (frame['offset'] != received ||
        encoded.isEmpty ||
        encoded.length > 174764) {
      throw const FormatException('Invalid file chunk.');
    }
    final bytes = base64Decode(encoded);
    if (bytes.length > 128 * 1024 || bytes.length > file.size - received) {
      throw const FormatException('The peer sent more data than advertised.');
    }
    output!.writeFromSync(bytes);
    received += bytes.length;
  }

  String finish(int size) {
    if (size != file.size || received != size) {
      throw const FormatException('Incomplete download.');
    }
    output!.flushSync();
    output!.closeSync();
    output = null;
    final pending = staging!;
    final name = file.safeRelativePath!.split('/').last;
    File('${pending.path}/data.part').renameSync('${pending.path}/$name');
    final published = pending.renameSync(
      '${pending.parent.path}/Soulseek-${pending.path.split('.soulseek-part-').last}',
    );
    staging = null;
    return '${published.path}/$name';
  }

  void discard() {
    try {
      output?.closeSync();
    } on FileSystemException {
      /* Already closed. */
    }
    output = null;
    final dir = staging;
    staging = null;
    if (dir != null && dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

class _LabWire implements EngineWire {
  _LabWire(this.pairing, this.music, this.live);
  final bool live;
  String? communityScope;
  final replies = <int, Completer<Object?>>{};
  int nextCall = 0;
  final CompanionLabPairing pairing;
  final Directory music;
  final _events = StreamController<Map<String, Object?>>.broadcast();
  @override
  Stream<Map<String, Object?>> get events => _events.stream;
  final _downloads = <int, _IncomingFile>{};
  WebSocket? _socket;
  var _generation = 0;
  bool _draining = false;
  Future<void> open() async {
    final generation = ++_generation;
    final socket = await pairing.open(live: live);
    if (generation != _generation) {
      await socket.close();
      throw StateError('Session cancelled.');
    }
    _socket = socket;
    // dart:io allows one interval for the pong after sending a ping.
    socket.pingInterval = Duration(seconds: live ? 30 : 3);
    final ready = Completer<void>();
    void finish(String reason, String message) {
      if (!ready.isCompleted) {
        ready.completeError(
          live
              ? SoulseekEngineException(message)
              : StateError('Mac engine unavailable.'),
        );
      }
      if (generation != _generation) return;
      _end(
        reason,
        live ? message : 'Mac session ended. Start a new session to reconnect.',
      );
    }

    void lost() => finish('network', 'Lost the local connection to the Mac.');
    void closed() {
      final code = socket.closeCode;
      final detail = socket.closeReason;
      // dart:io sets a local goingAway with a null reason on pong timeout.
      // A received close frame has a decoded reason (possibly empty).
      if (code == WebSocketStatus.abnormalClosure ||
          (code == WebSocketStatus.goingAway && detail == null) ||
          (code == WebSocketStatus.internalServerError &&
              detail == 'keepalive ping timeout')) {
        lost();
      } else {
        // A protected session that the Mac closed cannot be retried
        // as a LAN failure. Only display known public helper messages.
        const safeReasons = {
          'Stopped on the Mac.',
          "Check this iPhone's pairing on the Mac.",
          'The Mac VPN disconnected or changed.',
          'Check the VPN on the Mac.',
          'Check the selected share folder on the Mac.',
        };
        finish(
          'disconnected',
          safeReasons.contains(detail) ? detail! : 'The Mac ended the session.',
        );
      }
    }

    socket.listen(
      (line) {
        if (generation != _generation) return;
        try {
          final e = jsonDecode(line as String) as Map<String, Object?>;
          if (e['kind'] == 'ready' &&
              e['apiVersion'] == NativeSoulseekEngine.apiVersion &&
              (!live || e['network'] == 'public')) {
            final account = e['accountScope'];
            if (live &&
                e['community'] == 1 &&
                account is String &&
                RegExp(r'^[0-9a-f]{64}$').hasMatch(account)) {
              communityScope = '${pairing._mac}/$account';
            }
            if (!ready.isCompleted) ready.complete();
          } else if (e['kind'] == 'reply') {
            replies.remove(e['id'])?.complete(e['json']);
          } else if (e['kind'] == 'fileChunk' ||
              e['kind'] == 'fileEnd' ||
              e['kind'] == 'media') {
            _receive(e);
          } else if (e['kind'] == 'ended') {
            // The helper reports its own protected Soulseek session here.
            // Only a failure of the phone-to-Mac socket permits a LAN retry.
            final message = e['message'];
            finish(
              switch (e['reason']) {
                'kicked' => 'kicked',
                'drained' => 'drained',
                'login' || 'network' || 'disconnected' => 'disconnected',
                _ => 'died',
              },
              message is String && message.isNotEmpty
                  ? message
                  : 'The Mac ended the session.',
            );
          } else {
            final transfer = e['kind'] == 'transfer'
                ? NativeSoulseekEngine.parseTransfer(e['json'])
                : null;
            // Only fileEnd can verify the local bytes and publish a path.
            if (transfer?.state == TransferState.completed) {
              _receive(e);
              return;
            }
            _events.add(e);
            if (transfer?.state.isFinished == true) {
              _downloads.remove(e['id'])?.discard();
              _finishDrain();
            }
          }
        } catch (_) {
          finish('died', 'The Mac sent an invalid session response.');
        }
      },
      onDone: closed,
      onError: (Object error) {
        if (error is SocketException) {
          lost();
        } else {
          finish('died', 'The connection to the Mac could not be verified.');
        }
      },
    );
    await ready.future.timeout(Duration(seconds: live ? 45 : 12));
  }

  void _receive(Map<String, Object?> event) {
    final id = event['id'] as int;
    final transfer = _downloads[id];
    if (transfer == null) return;
    void update(String state, {String? path, String? message}) => _events.add({
      'kind': 'transfer',
      'id': id,
      'json': {
        'state': state,
        'bytes': transfer.received,
        'localPath': path,
        'message': message,
      },
    });
    try {
      if (event['kind'] == 'fileChunk') {
        transfer.chunk(event);
        _socket!.add(
          jsonEncode({
            'method': 'download',
            'id': id,
            'received': transfer.received,
          }),
        );
        update('transferring');
        return;
      }
      if (event['kind'] != 'fileEnd') {
        throw const FormatException(
          'Update the Mac Companion to transfer files.',
        );
      }
      final path = transfer.finish(event['size'] as int);
      _downloads.remove(id);
      update('completed', path: path);
    } catch (error) {
      _downloads.remove(id);
      transfer.discard();
      _socket?.add(jsonEncode({'method': 'cancel', 'id': id}));
      update(
        'failed',
        message: error is FileSystemException
            ? 'Could not write the file. Check free storage on this iPhone.'
            : 'The file transfer was incomplete or the Mac needs updating.',
      );
    }
    _finishDrain();
  }

  void _finishDrain() {
    if (_draining && _downloads.isEmpty) {
      _end('drained', 'No downloads are running.');
    }
  }

  void _end(String reason, String message) {
    unawaited(_close());
    _events.add({'kind': 'ended', 'reason': reason, 'message': message});
  }

  Future<void> _close() async {
    _generation++;
    communityScope = null;
    for (final pending in replies.values) {
      pending.completeError(StateError('Mac session ended.'));
    }
    replies.clear();
    final old = _socket;
    _socket = null;
    for (final file in _downloads.values) {
      file.discard();
    }
    _downloads.clear();
    _draining = false;
    if (old != null) await old.close();
  }

  @override
  Future<Object?> call(String method, [Map<String, Object?>? args]) async {
    final a = args ?? const <String, Object?>{};
    if (method == 'soulseekEngineUnbind' ||
        method == 'soulseekEngineDisconnect') {
      await _close();
      return null;
    }
    final socket = _socket;
    if (socket == null) throw StateError('Mac session offline.');
    final String command;
    switch (method) {
      case 'soulseekEngineCall':
        if (communityScope == null) {
          throw UnsupportedError(
            'Community requires the updated public-network Mac helper.',
          );
        }
        if (replies.length >= 16) {
          throw StateError('Wait for the pending requests.');
        }
        final id = ++nextCall;
        final reply = replies[id] = Completer<Object?>();
        try {
          socket.add(
            jsonEncode({
              'method': 'call',
              'id': id,
              'name': a['method'],
              'args': jsonDecode(a['args'] as String),
            }),
          );
          return await reply.future.timeout(const Duration(seconds: 55));
        } finally {
          replies.remove(id);
        }
      case 'soulseekEngineSearch':
        command = 'search';
      case 'soulseekEngineDownload':
        final file = SoulseekFile(
          filename: a['filename'] as String,
          size: a['size'] as int,
        );
        if (file.size < 0 || file.safeRelativePath == null) {
          throw StateError('Invalid file name or size.');
        }
        final id = a['id'] as int;
        final transfer = _IncomingFile(file);
        _downloads[id] = transfer;
        try {
          final folder = await iphoneFileRoot(file, music);
          await folder.create(recursive: true);
          if (await FileSystemEntity.isLink(folder.path)) {
            throw const FileSystemException('Invalid download directory.');
          }
          await checkIPhoneStorage(folder, file.size);
          if (_downloads[id] != transfer || socket != _socket) return null;
          transfer.start(folder);
        } catch (_) {
          if (_downloads[id] == transfer) _downloads.remove(id);
          transfer.discard();
          rethrow;
        }
        command = 'download';
      case 'soulseekEngineCancelSearch':
      case 'soulseekEngineCancelDownload':
        _downloads.remove(a['id'])?.discard();
        command = 'cancel';
      case 'soulseekEngineSetDraining':
        _draining = a['on'] == true;
        _finishDrain();
        return null;
      default:
        throw UnsupportedError('Unavailable in Companion lab mode.');
    }
    socket.add(
      jsonEncode({
        'method': command,
        ...a,
        if (command == 'download') 'fileStream': 1,
      }),
    );
    return null;
  }
}
