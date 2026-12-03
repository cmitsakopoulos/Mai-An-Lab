import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'rpc.dart';

/// Covers for the Mac (Companion 3.3, step 1e): `art.covers {paths}`.
///
/// For each track path the phone finds the cover the player would show
/// (embedded art, then the folder's cover file), uploads it once over REST
/// (`POST /api/v1/now/art`, the same store the now-playing cover uses) and
/// answers `{covers: {path: key | null}}`. The Mac keeps the path → key map
/// and asks again only for paths it has no cover for, so the phone keeps no
/// state. The key is the cover file's hash, as for the now-playing cover, so
/// an album's art is stored once however many of its tracks are asked for.
class RemoteArtService {
  RemoteArtService({required this.resolve, required this.upload});

  /// The cover file for a track path, or null when it has none.
  final Future<String?> Function(String path) resolve;

  /// Sends a cover to the Mac; throws when the Mac can't be reached.
  final Future<void> Function(String key, List<int> bytes) upload;

  /// Paths per call: a shelf or a page of the library.
  static const maxPaths = 60;

  /// Covers above this are skipped (the app's are a few dozen kB).
  static const maxBytes = 1 << 20;

  static String keyFor(String file) =>
      sha1.convert(utf8.encode(file)).toString().substring(0, 20);

  void registerRpc(RpcRegistry rpc) {
    rpc.registerAll([
      RpcMethod(name: 'art.covers', handler: (p, _) => covers(p)),
    ]);
  }

  Future<Map<String, Object?>> covers(Map<String, Object?> params) async {
    final raw = params['paths'];
    if (raw is! List) {
      throw const RpcException(RpcException.badArgs, 'Missing paths');
    }
    final paths = <String>{
      for (final p in raw)
        if (p is String && p.isNotEmpty) p,
    }.take(maxPaths);
    final out = <String, String?>{};
    final sent = <String>{};
    for (final path in paths) {
      String? file;
      try {
        file = await resolve(path);
      } catch (_) {}
      if (file == null) {
        out[path] = null;
        continue;
      }
      final key = keyFor(file);
      if (!sent.contains(key)) {
        final f = File(file);
        if (!f.existsSync() || f.lengthSync() > maxBytes) {
          out[path] = null;
          continue;
        }
        try {
          await upload(key, await f.readAsBytes());
        } on RpcException {
          rethrow;
        } catch (e) {
          throw RpcException(
            RpcException.unavailable,
            'Could not send covers to the Mac: $e',
          );
        }
        sent.add(key);
      }
      out[path] = key;
    }
    return {'covers': out};
  }
}
