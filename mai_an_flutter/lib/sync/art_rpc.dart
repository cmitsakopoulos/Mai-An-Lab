import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../library/artist_pictures.dart';
import 'rpc.dart';

/// Covers for the Mac (Companion 3.3, step 1e): `art.covers {paths}`.
///
/// For each track path the phone finds the cover the player would show
/// (embedded art, then the folder's cover file), uploads it once over REST
/// (`POST /api/v1/now/art`, the same store the now-playing cover uses) and
/// answers `{covers: {path: key | null}}`. The Mac keeps the path → key map
/// and asks again only for paths it has no cover for, so the phone keeps no
/// state. The key hashes the cover file's path, size and time, so an album's
/// art is stored once however many of its tracks are asked for, and new art
/// gets a new key.
///
/// `art.artists {names}` (4.2.0) does the same for artist pictures, found
/// online by [artists]. Names it had no time to look up are left out of the
/// answer, so the Mac asks for them again.
class RemoteArtService {
  RemoteArtService({
    required this.resolve,
    required this.upload,
    this.artists,
    this.lookupBudget = const Duration(seconds: 20),
  });

  final ArtistPictures? artists;

  /// Online lookups start only within this long of the call.
  final Duration lookupBudget;

  /// Names per call.
  static const maxNames = 40;

  /// The cover file for a track path, or null when it has none.
  final Future<String?> Function(String path) resolve;

  /// Sends a cover to the Mac; throws when the Mac can't be reached.
  final Future<void> Function(String key, List<int> bytes) upload;

  /// Paths per call: a shelf or a page of the library.
  static const maxPaths = 60;

  /// Covers above this are skipped (the app's are a few dozen kB).
  static const maxBytes = 1 << 20;

  /// The cover file's path, size and time: a cover rewritten in place (new
  /// artwork from the Mac's tag editor) gets a new key, so the Mac fetches
  /// it instead of showing the old one.
  static String keyFor(String file) {
    var stamp = '';
    try {
      final st = File(file).statSync();
      if (st.type != FileSystemEntityType.notFound) {
        stamp = '|${st.size}|${st.modified.millisecondsSinceEpoch}';
      }
    } catch (_) {}
    return sha1.convert(utf8.encode(file + stamp)).toString().substring(0, 20);
  }

  void registerRpc(RpcRegistry rpc) {
    rpc.registerAll([
      RpcMethod(name: 'art.covers', handler: (p, _) => covers(p)),
      if (artists != null)
        RpcMethod(name: 'art.artists', handler: (p, _) => artistPictures(p)),
    ]);
  }

  Future<void> _send(String key, File f) async {
    try {
      await upload(key, await f.readAsBytes());
    } on RpcException {
      rethrow;
    } catch (e) {
      throw RpcException(
        RpcException.unavailable,
        'Could not send pictures to the computer: $e',
      );
    }
  }

  Future<Map<String, Object?>> artistPictures(
    Map<String, Object?> params,
  ) async {
    final pics = artists!;
    final raw = params['names'];
    if (raw is! List) {
      throw const RpcException(RpcException.badArgs, 'Missing names');
    }
    final names = <String>{
      for (final n in raw)
        if (n is String && n.trim().isNotEmpty && n.length <= 300) n,
    }.take(maxNames);
    final started = DateTime.now();
    final out = <String, String?>{};
    final sent = <String>{};
    for (final name in names) {
      String? file = pics.known(name);
      if (file == null && !pics.knownMissing(name)) {
        // Out of time: left out, so the Mac asks again.
        if (DateTime.now().difference(started) > lookupBudget) continue;
        file = await pics.fileFor(name);
        if (file == null && !pics.knownMissing(name)) continue;
      }
      if (file == null) {
        out[name] = null;
        continue;
      }
      final f = File(file);
      if (!f.existsSync() || f.lengthSync() > maxBytes) {
        out[name] = null;
        continue;
      }
      final key = keyFor(file);
      if (sent.add(key)) await _send(key, f);
      out[name] = key;
    }
    return {'covers': out};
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
            'Could not send covers to the computer: $e',
          );
        }
        sent.add(key);
      }
      out[path] = key;
    }
    return {'covers': out};
  }
}
