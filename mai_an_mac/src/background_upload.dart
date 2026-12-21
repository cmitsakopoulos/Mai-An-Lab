import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as aead;

/// Only the foreground request uses the paired connection. The background
/// HTTP service can follow redirects or outlive the network it started on.
/// It gets a single-use random id and sealed bytes, never a bearer token.
class UploadTicket {
  UploadTicket(
    this.owner,
    String token,
    this.size,
    this.path,
    this.meta,
    this.cacheOnly,
    this.created,
  ) : id = base64Url.encode(
        List.generate(24, (_) => Random.secure().nextInt(256)),
      ) {
    final mac = Hmac(sha256, utf8.encode(token));
    key = aead.SecretKey(
      mac.convert(utf8.encode('mai-an-upload-v1:$id')).bytes,
    );
    receipt = mac.convert(utf8.encode('mai-an-received-v1:$id')).toString();
  }

  final String id, path;
  final Map<String, Object?> owner, meta;
  final bool cacheOnly;
  final int size;
  final DateTime created;
  late final aead.SecretKey key;
  late final String receipt;
  static const block = 256 * 1024;
  static const limit = 256 << 20;
  int get wireLength => size + ((size + block - 1) ~/ block) * 16;

  /// A fresh key per ticket, sequential 96-bit nonces. The foreground
  /// reservation fixes the exact number and size of all records.
  Stream<List<int>> open(Stream<List<int>> body) async* {
    final cipher = aead.Chacha20.poly1305Aead();
    var remaining = size, index = 0, used = 0;
    final buffer = Uint8List(block + 16);
    await for (final data in body) {
      var offset = 0;
      while (offset < data.length) {
        if (remaining == 0) throw const FormatException('Long upload');
        final count = min(block, remaining);
        final n = min(data.length - offset, count + 16 - used);
        buffer.setRange(used, used + n, data, offset);
        used += n;
        offset += n;
        if (used == count + 16) {
          final nonce = (ByteData(
            12,
          )..setUint64(4, index++)).buffer.asUint8List();
          final box = aead.SecretBox(
            Uint8List.sublistView(buffer, 0, count),
            nonce: nonce,
            mac: aead.Mac(buffer.sublist(count, count + 16)),
          );
          yield await cipher.decrypt(box, secretKey: key);
          remaining -= count;
          used = 0;
        }
      }
    }
    if (remaining != 0) throw const FormatException('Short upload');
  }
}

class BackgroundUploads {
  final _tickets = <String, UploadTicket>{};
  static const lifetime = Duration(hours: 1);
  void _prune() {
    final now = DateTime.now();
    _tickets.removeWhere((_, t) => now.difference(t.created) >= lifetime);
  }

  UploadTicket? issue(
    Map<String, Object?> owner,
    String token,
    int size,
    String path,
    Map<String, Object?> meta,
    bool cacheOnly,
  ) {
    _prune();
    if (size <= 0 || size > UploadTicket.limit || _tickets.length >= 128)
      return null;
    final t = UploadTicket(
      owner,
      token,
      size,
      path,
      meta,
      cacheOnly,
      DateTime.now(),
    );
    _tickets[t.id] = t;
    return t;
  }

  UploadTicket? take(String? id) {
    _prune();
    return _tickets.remove(id);
  }
}
