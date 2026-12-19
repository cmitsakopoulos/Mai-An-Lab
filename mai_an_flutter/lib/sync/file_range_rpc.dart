import 'dart:io';

import 'package:mai_an_core/catalogue.dart' show maxRangeBytes;

import 'link_cost.dart';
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
/// - On a costly link (relay, mobile data) the first part (`start: 0`)
///   without `confirmed: true` answers `{needsConfirm, title, message,
///   confirm, cancel}` as `play.send` did (5.0 D2.6): the computer asks
///   and calls again; the later parts of a song agreed to aren't asked.
class FileRangeService {
  FileRangeService({
    required this.find,
    required this.upload,
    this.cost,
    this.onKeep,
  });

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

  /// The link's cost now and what the setting says about it; null: never
  /// asks.
  final Future<(LinkCost?, HeavyVerdict)> Function()? cost;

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
    final up = upload();
    if (up == null) {
      throw const RpcException(
        RpcException.unavailable,
        'The phone isn\'t connected to the computer',
      );
    }
    final f = await find(sha: sha, loc: loc, path: path);
    final at = f?['path'];
    if (at is! String || !File(at).existsSync()) {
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
      final ask = cost;
      if (start == 0 && p['confirmed'] != true && ask != null) {
        final (c, verdict) = await ask();
        if (c != null && verdict != HeavyVerdict.go) {
          return {
            'needsConfirm': true,
            'title': 'Stream from the phone?',
            'message': c.notice(total),
            'confirm': 'Stream',
            'cancel': 'Not now',
          };
        }
      }
      await raf.setPosition(start);
      final n = [
        length,
        maxRangeBytes,
        total - start,
      ].reduce((a, b) => a < b ? a : b);
      final bytes = await raf.read(n);
      final handle = await up(bytes);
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
