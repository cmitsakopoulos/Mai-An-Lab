import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:mai_an_core/catalogue.dart'
    show
        FormatProfile,
        StreamQuality,
        GrowingCopy,
        LinkPace,
        StreamWatch,
        maxRangeBytes,
        variantFormat;

import 'rpc.dart';

/// One of the phone's own files, found by how another device names it.
typedef OwnFileFinder =
    Future<Map<String, Object?>?> Function({
      String? sha,
      String? loc,
      String? path,
    });

/// Sends [bytes] to the computer for an RPC answer; returns their handle.
/// Once [cancel] completes it stops sending and fails.
typedef BlobUpload =
    Future<String> Function(List<int> bytes, Future<void>? cancel);

/// What the computer is told when its fill asks for songs on mobile data
/// (5.3 H3). A cable alone carries nothing on an iPhone: Personal Hotspot
/// does.
String get fillWaitsForWifi =>
    'The phone is on mobile data: songs are copied to the computer on Wi-Fi'
    '${defaultTargetPlatform == TargetPlatform.iOS ? ", or with the computer on the phone's Personal Hotspot." : ' or the cable.'}';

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
/// - `as: aac_320k | aac_256k | aac_192k` (version 2, 5.3 stream quality):
///   the parts are of the file converted to that AAC ([convert]); `total`
///   is the converted size. Refused as unavailable when the phone can't
///   convert now: the computer then asks for the file as it is.
/// - `as: opus_192k` (version 3): the same of its Opus copy ([opus]), whose
///   parts go out while the rest of it is still being made.
class FileRangeService {
  FileRangeService({
    required this.find,
    required this.upload,
    this.refuse,
    this.refuseFill,
    this.beforeKeep,
    this.onKeep,
    this.watch,
    this.route,
    this.convert,
    this.opus,
  });

  /// The Opus copy of a lossless song, maybe still growing, and a handle on
  /// it, which is closed here. Null: this phone doesn't make them.
  final Future<({GrowingCopy copy, RandomAccessFile file})> Function(
    String path,
  )?
  opus;

  /// Calls [open] while the AAC is protected from eviction. Stops waiting
  /// when [cancel] completes: the computer went on to another song.
  /// Null: this phone doesn't convert (version 1).
  final Future<String> Function(
    String path,
    FormatProfile as, {
    void Function(File)? open,
    Future<void>? cancel,
  })?
  convert;

  /// Reports each song the computer streams from this phone, for the
  /// link journal (5.3): when it starts, the question asked, how fast the
  /// parts go out, and why one couldn't.
  final StreamWatch? watch;

  /// How this phone reaches the computer now, in the log's words.
  final String Function()? route;

  /// After validation and refusal checks, before the first upload. A resumed
  /// Mac copy can start without a new handover gesture.
  /// Release the request in finally, even if reading or uploading failed.
  final bool Function() Function(String path)? beforeKeep;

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
        version: opus != null
            ? 3
            : convert != null
            ? 2
            : 1,
        summarize: (p) => 'start=${p['start']} length=${p['length']}',
        handler: range,
      ),
    );
  }

  /// How fast parts go out to the computer: weak or not (5.3).
  static LinkPace get pace => LinkPace.of('serve');

  /// The computer stopped waiting for the part (or its link dropped): it is
  /// asked for again, smaller, so nothing more of this one goes out.
  static const _calledOff = RpcException(
    RpcException.cancelled,
    'The computer stopped waiting for this part',
  );

  static String? _str(Object? v) => v is String && v.isNotEmpty ? v : null;

  Future<Map<String, Object?>> range(
    Map<String, Object?> p, [
    RpcContext? call,
  ]) async {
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
    final asWire = _str(p['as']);
    final as = variantFormat(asWire);
    if (asWire != null && as == null) {
      throw const RpcException(
        RpcException.badArgs,
        'as: a format to convert to',
      );
    }
    final make = convert, copies = opus;
    final asOpus = as != null && as.isOpus;
    if (as != null &&
        (asOpus
            ? copies == null || as != StreamQuality.optimised
            : as.byComputer || make == null)) {
      throw const RpcException(
        RpcException.unavailable,
        'This phone sends songs only as they are',
      );
    }
    final key = 'serve:${sha ?? '$loc/$path'}${as == null ? '' : ':$asWire'}';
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
        RpcException.offline,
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
    final fill = p['bg'] == true;
    final no = fill ? refuseFill ?? refuse : refuse;
    if (start == 0 && no != null) {
      final why = await no();
      if (why != null) {
        watch?.fail(key, why, about(at));
        return {'refused': true, 'message': why};
      }
    }
    if (call?.cancelled ?? false) throw _calledOff;
    RandomAccessFile? opened;
    GrowingCopy? growing;
    bool Function()? finish;
    try {
      if (as == null) {
        opened = await File(at).open();
      } else {
        try {
          if (asOpus) {
            final r = await copies!(at);
            opened = r.file;
            growing = r.copy;
          } else {
            await make!(
              at,
              as,
              open: (file) {
                if (call?.cancelled ?? false) return;
                opened = file.openSync();
              },
              cancel: call?.onCancel,
            );
          }
        } catch (e) {
          if (call?.cancelled ?? false) throw _calledOff;
          if (start == 0) watch?.fail(key, 'not converted: $e', about(at));
          rethrow;
        }
      }
      if (call?.cancelled ?? false) throw _calledOff;
      final raf = opened!;
      final total = growing?.size ?? await raf.length();
      if (start >= total) {
        throw const RpcException(
          RpcException.badArgs,
          'That part is past the end of the file',
        );
      }
      if (start == 0) {
        watch?.start(key, {
          ...about(at),
          'quality': as == null
              ? at.split('.').last.toUpperCase()
              : as.transferLabel,
          if (p['keep'] != null) 'for': 'queue' else if (fill) 'for': 'fill',
        });
      }
      final sw = Stopwatch()..start();
      if (p['keep'] case {'i': int i, 'n': int n} when i >= 0 && i < n) {
        finish = beforeKeep?.call(at);
      }
      final n = [
        length,
        maxRangeBytes,
        total - start,
      ].reduce((a, b) => a < b ? a : b);
      if (growing != null) {
        // Not for a computer that went on to another song.
        await Future.any([growing.upTo(start + n), ?call?.onCancel]);
        if (call?.cancelled ?? false) throw _calledOff;
      }
      await raf.setPosition(start);
      final bytes = await raf.read(n);
      if (call?.cancelled ?? false) throw _calledOff;
      final String handle;
      final sent = Stopwatch()..start();
      try {
        handle = await up(bytes, call?.onCancel);
        pace.moved(bytes.length, sent.elapsedMilliseconds);
      } catch (e) {
        if (call?.cancelled ?? false) {
          pace.gaveUp(bytes.length);
          watch?.fail(
            key,
            'the computer stopped waiting for a part of '
            '${bytes.length >> 10} KB after ${sent.elapsed.inSeconds} s',
            about(at),
          );
          throw _calledOff;
        }
        watch?.fail(key, 'sending a part failed: $e', about(at));
        rethrow;
      }
      watch?.part(key, bytes.length, sw.elapsedMilliseconds);
      if (start + bytes.length >= total) watch?.end(key);
      final current = finish?.call() ?? true;
      finish = null;
      if (p['keep'] case final Map<Object?, Object?> keep when current) {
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
        if (as == null && known is String && f['size'] == total) 'sha': known,
      };
    } finally {
      try {
        finish?.call();
      } finally {
        await opened?.close();
      }
    }
  }
}
