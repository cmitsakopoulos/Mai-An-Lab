import 'dart:io';

import 'package:mai_an_core/catalogue.dart' show StreamWatch, maxRangeBytes;

import 'rpc.dart';

/// One of the phone's own files, found by how another device names it.
typedef OwnFileFinder =
    Future<Map<String, Object?>?> Function({
      String? sha,
      String? loc,
      String? path,
    });

/// Sends [bytes] to the computer for an RPC answer; returns their handle.
typedef BlobUpload = Future<String> Function(List<int> bytes);

/// Any part of one of the phone's files (5.0 D2.4), for a device that
/// streams it: the phone's half of `GET /api/v1/file`, over the link it
/// already has (Wi-Fi, the cable, the remote link alike).
///
/// - `file.range {sha | loc + path, start, length}`: the bytes are staged
///   on the computer (`/api/v1/rpc/blob`) and the answer is `{handle,
///   start, length, total, sha?}`; at most [maxRangeBytes] at a time, as
///   they are on disk. Only files of the phone's own library are read.
/// - On mobile data the phone's Stream songs setting decides, as it does
///   for the songs this phone streams (5.3): unless it says Always, the
///   first part (`start: 0`) answers `{refused: true, message}` and the
///   computer stops there. A relay alone never refuses or asks.
class FileRangeService {
  FileRangeService({
    required this.find,
    required this.upload,
    this.refuse,
    this.refuseFill,
    this.onKeep,
    this.watch,
    this.route,
  });

  /// Reports each song the computer streams from this phone, for the
  /// link journal (5.3): when it starts, the question asked, how fast the
  /// parts go out, and why one couldn't.
  final StreamWatch? watch;

  /// How this phone reaches the computer now, in the log's words.
  final String Function()? route;

  /// A part sent for the computer's queue (`keep: {i, n}`: song i of the n
  /// it copies whole, so they play on while this phone is locked): [path]
  /// and the bytes `[start, start + length)` of [total].
  final void Function(
    Map<String, Object?> keep,
    String path,
    int start,
    int length,
    int total,
  )?
  onKeep;

  final OwnFileFinder find;

  /// The way to the computer now, or null when it isn't connected.
  final BlobUpload? Function() upload;

  /// Why the computer may not stream from this phone now (on mobile data
  /// with Stream songs not set to Always), or null: go. Null: never
  /// refuses.
  final Future<String?> Function()? refuse;

  /// Why the computer may not copy songs from this phone for its fill now
  /// (`bg: true`, 5.3 H3: on mobile data, whatever Stream songs says: a
  /// copy for later waits for Wi-Fi or the cable), or null: go. Null:
  /// [refuse] decides.
  final Future<String?> Function()? refuseFill;

  void registerRpc(RpcRegistry rpc) {
    rpc.register(
      RpcMethod(
        name: 'file.range',
        summarize: (p) => 'start=${p['start']} length=${p['length']}',
        handler: (p, _) => range(p),
      ),
    );
  }

  static String? _str(Object? v) => v is String && v.isNotEmpty ? v : null;

  Future<Map<String, Object?>> range(Map<String, Object?> p) async {
    final sha = _str(p['sha']), loc = _str(p['loc']), path = _str(p['path']);
    final start = p['start'], length = p['length'];
    if ((sha == null && (loc == null || path == null)) ||
        start is! int ||
        length is! int ||
        start < 0 ||
        length <= 0) {
      throw const RpcException(
        RpcException.badArgs,
        'sha or loc and path, start, length',
      );
    }
    final key = 'serve:${sha ?? '$loc/$path'}';
    Map<String, Object?> about([String? at]) => {
      'song': (at ?? path ?? sha ?? '?').split(RegExp(r'[/\\]')).last,
      'from': 'this phone',
      'to': 'the computer',
      'via': route?.call(),
    };
    final up = upload();
    if (up == null) {
      watch?.fail(key, 'not connected to the computer', about());
      throw const RpcException(
        RpcException.unavailable,
        'The phone isn\'t connected to the computer',
      );
    }
    final f = await find(sha: sha, loc: loc, path: path);
    final at = f?['path'];
    if (at is! String || !File(at).existsSync()) {
      watch?.fail(key, 'this phone has no such file now', about());
      throw const RpcException(
        RpcException.notFound,
        'The phone has no such file now',
      );
    }
    final raf = await File(at).open();
    try {
      final total = await raf.length();
      if (start >= total) {
        throw const RpcException(
          RpcException.badArgs,
          'That part is past the end of the file',
        );
      }
      final fill = p['bg'] == true;
      final no = fill ? refuseFill ?? refuse : refuse;
      if (start == 0 && no != null) {
        final why = await no();
        if (why != null) {
          watch?.fail(key, why, about(at));
          return {'refused': true, 'message': why};
        }
      }
      if (start == 0) {
        watch?.start(key, {
          ...about(at),
          'quality': at.split('.').last.toUpperCase(),
          if (p['keep'] != null) 'for': 'queue' else if (fill) 'for': 'fill',
        });
      }
      final sw = Stopwatch()..start();
      await raf.setPosition(start);
      final n = [
        length,
        maxRangeBytes,
        total - start,
      ].reduce((a, b) => a < b ? a : b);
      final bytes = await raf.read(n);
      final String handle;
      try {
        handle = await up(bytes);
      } catch (e) {
        watch?.fail(key, 'sending a part failed: $e', about(at));
        rethrow;
      }
      watch?.part(key, bytes.length, sw.elapsedMilliseconds);
      if (start + bytes.length >= total) watch?.end(key);
      if (p['keep'] case final Map<Object?, Object?> keep) {
        onKeep?.call(
          keep.cast<String, Object?>(),
          at,
          start,
          bytes.length,
          total,
        );
      }
      final known = f!['sha'];
      return {
        'handle': handle,
        'start': start,
        'length': bytes.length,
        'total': total,
        // Said only while the size still agrees, as the computer does.
        if (known is String && f['size'] == total) 'sha': known,
      };
    } finally {
      await raf.close();
    }
  }
}
