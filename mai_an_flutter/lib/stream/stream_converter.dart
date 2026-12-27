import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;

import '../convert/transcoder.dart';
import '../sync/rpc.dart';

typedef _Request = ({Completer<String> result, void Function(File)? open});

/// One conversion under way and the requests waiting for it.
class _Job {
  _Job(this.path, this.out, this.kbps, this.part);

  final String path;
  final File out;
  final int kbps;

  /// Its own name: a stopped conversion of the same song may still be
  /// tidying up when the next one starts.
  final String part;
  final requests = <_Request>[];
  final cancel = TranscodeCancel();
  Timer? unwanted;
}

/// The phone's smaller copies for the computer's player (5.3 stream
/// quality): one of its own files converted whole to AAC 320, 256 or 192,
/// kept for the parts that follow, the last [keep] of them. Throws
/// [RpcException] when it can't now (a CD copy, a low battery off the
/// charger, the conversion failed): the computer then plays the file as it
/// is.
///
/// Phones convert one song at a time, so a conversion nobody waits for any
/// more (the song was skipped) stops as soon as another is asked for, and
/// after [patience] in any case: an ask cut off by a weak link comes back
/// within a few seconds and finds its conversion still going.
class StreamConverter {
  StreamConverter({
    required this.dir,
    required this.toAac,
    this.battery,
    this.keep = 4,
    this.patience = const Duration(seconds: 10),
  }) {
    if (keep < 1) throw RangeError.range(keep, 1, null, 'keep');
  }

  final Directory dir;

  /// Converts [src] to AAC at [kbps] into [dst], until [cancel].
  final Future<TranscodeOutcome> Function(
    String src,
    String dst,
    int kbps,
    TranscodeCancel cancel,
  )
  toAac;

  /// The battery now; null: never refuses for it.
  final Future<TranscodeBatteryStatus?> Function()? battery;
  final int keep;
  final Duration patience;

  final _making = <String, _Job>{};
  int _jobs = 0;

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
  /// When [cancel] completes first, this fails as cancelled at once.
  Future<String> convert(
    String path,
    FormatProfile as, {
    void Function(File)? open,
    Future<void>? cancel,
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
    final going = _making[out.path];
    final job =
        going ??
        (_making[out.path] = _Job(
          path,
          out,
          kbps,
          '${dir.path}/$name-$kbps.${++_jobs}.m4a.part',
        ));
    job.unwanted?.cancel();
    job.unwanted = null;
    final request = (result: Completer<String>(), open: open);
    job.requests.add(request);
    unawaited(cancel?.then((_) => _leave(job, request)));
    for (final other in _making.values.toList()) {
      if (other.requests.isEmpty) _stop(other);
    }
    if (going == null) unawaited(_make(job));
    return request.result.future;
  }

  /// [request] isn't waiting any more. The last one to leave a conversion
  /// ends it: at once when another song waits for its turn.
  void _leave(_Job job, _Request request) {
    if (!job.requests.remove(request)) return;
    request.result.completeError(
      const RpcException(RpcException.cancelled, 'Nobody waits for this song'),
    );
    if (job.requests.isNotEmpty) return;
    if (_making.length > 1) {
      _stop(job);
    } else {
      job.unwanted = Timer(patience, () => _stop(job));
    }
  }

  void _stop(_Job job) {
    job.unwanted?.cancel();
    if (identical(_making[job.out.path], job)) _making.remove(job.out.path);
    job.cancel.cancel();
  }

  /// [job] is over: who waits for it now.
  List<_Request> _over(_Job job) {
    job.unwanted?.cancel();
    if (identical(_making[job.out.path], job)) _making.remove(job.out.path);
    final waiting = job.requests.toList();
    job.requests.clear();
    return waiting;
  }

  Future<void> _make(_Job job) async {
    final out = job.out;
    try {
      final part = await _encode(job);
      part.renameSync(out.path);
      _touch(out.path);
      _trim();
    } catch (e, stack) {
      for (final request in _over(job)) {
        request.result.completeError(e, stack);
      }
      return;
    }
    // Share one encode, never a seek position. Open every waiting range
    // before yielding to another trim. One failed open affects only its RPC.
    for (final request in _over(job)) {
      try {
        request.open?.call(out);
        request.result.complete(out.path);
      } catch (e, stack) {
        request.result.completeError(e, stack);
      }
    }
  }

  Future<File> _encode(_Job job) async {
    final b = await battery?.call();
    if (b != null && b.isLow && !b.plugged) {
      throw const RpcException(
        RpcException.unavailable,
        'The phone\'s battery is low: it sends songs as they are',
      );
    }
    await dir.create(recursive: true);
    final part = job.part;
    final r = await toAac(job.path, part, job.kbps, job.cancel);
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
