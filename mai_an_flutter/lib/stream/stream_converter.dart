import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;

import '../convert/transcoder.dart';
import '../sync/rpc.dart';

typedef _Request = ({Completer<String> result, void Function(File)? open});

/// The phone's smaller copies for the computer's player (5.3 stream
/// quality): one of its own files converted whole to AAC 320, 256 or 192,
/// kept for the parts that follow, the last [keep] of them. Throws
/// [RpcException] when it can't now (a CD copy, a low battery off the
/// charger, the conversion failed): the computer then plays the file as it
/// is.
class StreamConverter {
  StreamConverter({
    required this.dir,
    required this.toAac,
    this.battery,
    this.keep = 4,
  }) {
    if (keep < 1) throw RangeError.range(keep, 1, null, 'keep');
  }

  final Directory dir;

  /// Converts [src] to AAC at [kbps] into [dst].
  final Future<TranscodeOutcome> Function(String src, String dst, int kbps)
  toAac;

  /// The battery now; null: never refuses for it.
  final Future<TranscodeBatteryStatus?> Function()? battery;
  final int keep;

  final _making = <String, List<_Request>>{};

  // File times can tie even across several requests. Remember actual use
  // in insertion order, including hits, for at most [keep] distinct copies.
  final _recent = <String>{};

  void _touch(String path) {
    _recent.remove(path);
    _recent.add(path);
    if (_recent.length > keep) _recent.remove(_recent.first);
  }

  /// The path of [path] converted to [as]. A later request can evict it.
  /// For a range, [open] takes its own handle synchronously while the
  /// cache still protects this copy, on both hits and publication.
  Future<String> convert(
    String path,
    FormatProfile as, {
    void Function(File)? open,
  }) async {
    final kbps = switch (as) {
      FormatProfile.high ||
      FormatProfile.aac256 ||
      FormatProfile.aac192 => as.bitrateKbps!,
      _ => throw const RpcException(
        RpcException.unavailable,
        'The phone converts to AAC only',
      ),
    };
    final f = File(path);
    final st = f.statSync();
    final name = sha1
        .convert(
          utf8.encode('$path|${st.size}|${st.modified.toIso8601String()}'),
        )
        .toString()
        .substring(0, 20);
    final out = File('${dir.path}/$name-$kbps.m4a');
    if (out.existsSync()) {
      out.setLastModifiedSync(DateTime.now());
      _touch(out.path);
      open?.call(out);
      return out.path;
    }
    final requests = _making.putIfAbsent(out.path, () => []);
    final result = Completer<String>();
    requests.add((result: result, open: open));
    if (requests.length == 1) unawaited(_make(path, out, kbps));
    return result.future;
  }

  Future<void> _make(String path, File out, int kbps) async {
    try {
      final part = await _encode(path, out, kbps);
      part.renameSync(out.path);
      _touch(out.path);
      _trim();
    } catch (e, stack) {
      for (final request in _making.remove(out.path)!) {
        request.result.completeError(e, stack);
      }
      return;
    }
    // Share one encode, never a seek position. Open every waiting range
    // before yielding to another trim. One failed open affects only its RPC.
    for (final request in _making.remove(out.path)!) {
      try {
        request.open?.call(out);
        request.result.complete(out.path);
      } catch (e, stack) {
        request.result.completeError(e, stack);
      }
    }
  }

  Future<File> _encode(String path, File out, int kbps) async {
    final b = await battery?.call();
    if (b != null && b.isLow && !b.plugged) {
      throw const RpcException(
        RpcException.unavailable,
        'The phone\'s battery is low: it sends songs as they are',
      );
    }
    await dir.create(recursive: true);
    final part = '${out.path}.part';
    final r = await toAac(path, part, kbps);
    if (!r.ok) {
      try {
        File(part).deleteSync();
      } catch (_) {}
      throw RpcException(
        RpcException.unavailable,
        r.reason ?? 'The phone couldn\'t convert it',
      );
    }
    return File(part);
  }

  // Only our completed copies can be evicted, never an arbitrary M4A.
  static final _copyName = RegExp(r'^[0-9a-f]{20}-[0-9]+\.m4a$');

  /// Keeps the newest [keep] copies. The bridges stage each conversion
  /// beside its output as a hidden `.<name>.<job>.part.m4a`: one may be in
  /// flight now, so those are neither counted nor removed here.
  void _trim() {
    final all = [
      for (final e in dir.listSync(followLinks: false))
        if (e is File && _copyName.hasMatch(e.uri.pathSegments.last)) e,
    ];
    if (all.length <= keep) return;
    // Never evict the copy we're returning. For copies from a previous
    // run we only have timestamps, with the path breaking ties.
    final older = all.where((f) => !_recent.contains(f.path)).toList()
      ..sort((a, b) {
        final byTime = a.lastModifiedSync().compareTo(b.lastModifiedSync());
        return byTime != 0 ? byTime : a.path.compareTo(b.path);
      });
    for (final f in older.take(all.length - keep)) {
      try {
        f.deleteSync();
      } catch (_) {}
    }
  }
}
