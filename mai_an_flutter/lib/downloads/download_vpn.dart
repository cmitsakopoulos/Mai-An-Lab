import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:mai_an_core/sources.dart';

/// The native lease checks all public routes and DNS, binds each provider
/// socket and closes every relay on VPN loss. Dart keeps the original URL,
/// Host header, TLS handshake and server certificate verification.
class DownloadVpn {
  static const _channel = MethodChannel('mai_an/download_vpn');
  final _id = base64UrlEncode(List<int>.generate(24, (_) => _rng.nextInt(256)));
  static final _rng = Random.secure();
  final _clients = <HttpClient>[];
  bool _closed = false;

  Future<void> start() async {
    if (Platform.isIOS) {
      throw StateError(
        'This iPhone cannot verify the provider VPN and DNS. Choose a protected computer instead.',
      );
    }
    if (!Platform.isAndroid) {
      throw StateError('A verified VPN is required on the download device.');
    }
    await _channel.invokeMethod<void>('start', {'id': _id});
  }

  SourceClient client(String source, SourceConfig config) => buildSourceClient(
    source,
    config,
    http: IoSourceHttpClient(clientFactory: _bound),
  );

  HttpClient _bound() {
    if (_closed) throw StateError('VPN stopped.');
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    client.connectionFactory = (uri, proxy, port) async {
      if (_closed || proxy != null || !['http', 'https'].contains(uri.scheme)) {
        throw StateError('Direct VPN connections only.');
      }
      final endpoint = await _channel.invokeMapMethod<String, Object?>(
        'connect',
        {'id': _id, 'host': uri.host, 'port': uri.port},
      );
      if (endpoint == null || _closed) throw StateError('VPN stopped.');
      final task = await Socket.startConnect(
        InternetAddress.loopbackIPv4,
        endpoint['port']! as int,
      );
      return ConnectionTask.fromSocket(
        task.socket.then((socket) async {
          if (_closed) {
            socket.destroy();
            throw StateError('VPN stopped.');
          }
          socket.add(ascii.encode(endpoint['token']! as String));
          await socket.flush();
          return socket;
        }),
        task.cancel,
      );
    };
    _clients.add(client);
    return client;
  }

  Future<void> close() async {
    _closed = true;
    for (final client in _clients) {
      client.close(force: true);
    }
    await _channel.invokeMethod<void>('stop', {'id': _id});
  }
}
