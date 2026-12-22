import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'companion_client.dart';
import 'link_protocol.dart';

/// Only direct, paired LAN targets. Loopback tunnels need a live Dart
/// process and a phone must never send its bearer token through URLSession.
class BackgroundUploads {
  BackgroundUploads({bool? ios}) : _ios = ios ?? Platform.isIOS;
  final bool _ios;
  static const _channel = MethodChannel('mai_an/background_uploads');
  static const limit = 256 << 20;
  final _generation = {'play': 0, 'save': 0};

  bool available(CompanionClient c) {
    if (!_ios ||
        !c.backgroundUpload ||
        c.linkBlocked != null ||
        (c.authToken ?? '').isEmpty ||
        c.port < 1 ||
        c.port > 65535) {
      return false;
    }
    final address = InternetAddress.tryParse(c.host);
    if (address == null ||
        address.type != InternetAddressType.IPv4 ||
        c.host != address.address) {
      return false;
    }
    final ip = address.rawAddress;
    return ip[0] == 10 ||
        ip[0] == 192 && ip[1] == 168 ||
        ip[0] == 172 && ip[1] >= 16 && ip[1] <= 31;
  }

  Future<void> cancel({required bool cacheOnly}) async {
    if (!_ios) return;
    final kind = cacheOnly ? 'play' : 'save';
    _generation[kind] = _generation[kind]! + 1;
    try {
      await _channel.invokeMethod<void>('cancel', {'kind': kind});
    } on MissingPluginException {
      // An older embedder has no tasks.
    } on PlatformException {
      // Still prevent pending reservations from starting.
    }
  }

  Future<Map<String, Object?>> send(
    CompanionClient c,
    String path,
    Map<String, Object?> meta, {
    required bool cacheOnly,
    required bool Function() current,
  }) async {
    final kind = cacheOnly ? 'play' : 'save';
    final epoch = _generation[kind];
    final token = c.authToken;
    void check() {
      if (!available(c) ||
          token != c.authToken ||
          epoch != _generation[kind] ||
          !current()) {
        throw StateError('Upload destination changed');
      }
    }

    check();
    final size = await File(path).length();
    if (size <= 0 || size > limit) throw StateError('Unsupported track size');
    check();
    final reservation = await c.reserveUpload(
      path,
      size,
      meta,
      cacheOnly: cacheOnly,
    );
    check();
    if (cacheOnly && reservation['skip'] == true) return {'skip': true};
    final id = reservation['id'];
    if (id is! String || !RegExp(r'^[A-Za-z0-9_-]{32}$').hasMatch(id)) {
      throw const FormatException('Invalid upload reservation');
    }
    final mac = Hmac(sha256, utf8.encode(token!));
    final result = await _channel.invokeMapMethod<String, Object?>('send', {
      'kind': kind,
      'path': path,
      'size': size,
      'id': id,
      'protocol': kLinkProtocol,
      'url': '${c.baseUrl}/api/v1/background/upload',
      'key': Uint8List.fromList(
        mac.convert(utf8.encode('mai-an-upload-v1:$id')).bytes,
      ),
      'receipt': mac.convert(utf8.encode('mai-an-received-v1:$id')).toString(),
    });
    if (result == null || result['status'] != 'ok') {
      throw StateError('Unconfirmed upload');
    }
    return result;
  }

  // Bound both disk pressure and the amount sent speculatively. A refused
  // reservation never turns into a permanent Send or interrupts playback.
  Future<void> keepAhead(
    CompanionClient c,
    Iterable<String> paths,
    bool Function() current,
  ) async {
    if (!available(c) || !current()) return;
    final cancelOld = cancel(cacheOnly: true);
    final epoch = _generation['play'];
    await cancelOld;
    if (epoch != _generation['play'] || !current()) return;
    await Future.wait(
      paths.toSet().take(3).map((path) async {
        try {
          await send(c, path, const {}, cacheOnly: true, current: current);
        } catch (_) {
          // Foreground range streaming remains available.
        }
      }),
    );
  }
}
