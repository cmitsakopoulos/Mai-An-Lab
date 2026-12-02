import 'dart:collection';
import 'dart:math';
import 'dart:typed_data';

/// The outcome of an RPC `call` sent to the phone over the live link
/// (link protocol 2).
class RpcResult {
  const RpcResult.ok([this.data])
    : ok = true,
      code = null,
      error = null,
      details = null;

  const RpcResult.err(this.code, this.error, {this.details})
    : ok = false,
      data = null;

  final bool ok;
  final Object? data;
  final String? code;
  final String? error;
  final Object? details;

  /// HTTP status for the Mac UI's `/api/rpc/call` endpoint.
  int get httpStatus {
    if (ok) return 200;
    return switch (code) {
      'bad_args' => 400,
      'denied' => 403,
      'not_found' => 404,
      'conflict' => 409,
      'cancelled' => 499,
      'unavailable' || 'offline' => 503,
      'timeout' => 504,
      _ => 500,
    };
  }

  Map<String, Object?> toJson() => ok
      ? {'ok': true, if (data != null) 'data': data}
      : {
          'ok': false,
          'code': code ?? 'internal',
          'error': error ?? 'RPC failed',
          'details': ?details,
        };
}

class RpcBlob {
  RpcBlob({
    required this.handle,
    required this.bytes,
    required this.contentType,
    required this.createdAt,
  });

  final String handle;
  final Uint8List bytes;
  final String contentType;
  final DateTime createdAt;
}

/// Short-lived bounded blob store for large RPC payloads fetched by handle
/// over REST (link protocol 2), keeping the live WebSocket lean.
class RpcBlobStore {
  RpcBlobStore({
    this.maxTotalBytes = 64 << 20,
    this.maxBlobBytes = 16 << 20,
    this.ttl = const Duration(minutes: 15),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  static final handlePattern = RegExp(r'^[A-Za-z0-9_-]{8,64}$');

  final int maxTotalBytes;
  final int maxBlobBytes;
  final Duration ttl;
  final DateTime Function() _now;
  final _blobs = LinkedHashMap<String, RpcBlob>();
  int _totalBytes = 0;

  static final _rng = Random.secure();
  static const _alphabet =
      'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-';

  int get count => _blobs.length;
  int get totalBytes => _totalBytes;

  static String generateHandle([int len = 24]) =>
      String.fromCharCodes([
        for (var i = 0; i < len; i++)
          _alphabet.codeUnitAt(_rng.nextInt(_alphabet.length)),
      ]);

  /// Store [bytes] under [handle] (generated if omitted). Throws
  /// [FormatException] for invalid handles or oversized blobs.
  RpcBlob put(
    Uint8List bytes, {
    String contentType = 'application/octet-stream',
    String? handle,
  }) {
    _evictExpired();
    if (bytes.length > maxBlobBytes) {
      throw FormatException(
        'Payload too large (${bytes.length} bytes, max $maxBlobBytes)',
      );
    }
    final h = (handle == null || handle.isEmpty) ? generateHandle() : handle;
    if (!handlePattern.hasMatch(h)) {
      throw const FormatException('Invalid blob handle');
    }
    final prev = _blobs.remove(h);
    if (prev != null) _totalBytes -= prev.bytes.length;

    while (_blobs.isNotEmpty && _totalBytes + bytes.length > maxTotalBytes) {
      final oldest = _blobs.remove(_blobs.keys.first)!;
      _totalBytes -= oldest.bytes.length;
    }

    final ct = contentType.trim().isEmpty
        ? 'application/octet-stream'
        : contentType.trim();
    final blob = RpcBlob(
      handle: h,
      bytes: bytes,
      contentType: ct,
      createdAt: _now(),
    );
    _blobs[h] = blob;
    _totalBytes += bytes.length;
    return blob;
  }

  RpcBlob? get(String handle) {
    if (!handlePattern.hasMatch(handle)) return null;
    _evictExpired();
    final b = _blobs.remove(handle);
    if (b == null) return null;
    // Touch LRU order.
    _blobs[handle] = b;
    return b;
  }

  bool remove(String handle) {
    final prev = _blobs.remove(handle);
    if (prev == null) return false;
    _totalBytes -= prev.bytes.length;
    return true;
  }

  void clear() {
    _blobs.clear();
    _totalBytes = 0;
  }

  void _evictExpired() {
    final cutoff = _now().subtract(ttl);
    final dead = <String>[];
    for (final e in _blobs.entries) {
      if (e.value.createdAt.isBefore(cutoff)) dead.add(e.key);
    }
    for (final k in dead) {
      final b = _blobs.remove(k);
      if (b != null) _totalBytes -= b.bytes.length;
    }
  }
}
