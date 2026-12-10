import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'catalogue.dart';
import 'copies.dart';
import 'stream_cache.dart';

/// The cache's name for a copy's file (5.0 D2.5): its hash, else its
/// location and path.
String streamKey(SongCopy c) {
  final sha = c.sha;
  if (sha != null && sha.isNotEmpty) return sha;
  return 'f${sha1.convert(utf8.encode('${c.locationUid}\n${c.path}'))}';
}

/// A part of a file from the device holding it, with the file's size.
typedef RangeFetch =
    Future<({Uint8List bytes, int total})> Function(int start, int length);

/// A device holding a copy of the file, and how to get parts of it.
class RangeSource {
  const RangeSource(this.device, this.name, this.fetch);
  final String device;
  final String name;
  final RangeFetch fetch;
}

/// No device could send the part asked for.
class StreamFailed implements Exception {
  const StreamFailed(this.message);
  final String message;
  @override
  String toString() => message;
}

/// One file streamed from other devices (5.0 D2.5, D2.6: the phone and
/// the computer alike): the parts the player
/// asks for come from the cache when they are there, else from the first
/// source that answers, and go into the cache as they come. When a source
/// fails the next one (a copy with the same hash) carries on from the same
/// byte. Once every byte is there the file is checked against its hash.
class SongStream {
  SongStream._(this.entry, this.sources, this.chunk);

  /// Opens [key] in [cache]. When the cache doesn't know the file yet the
  /// first part is fetched to learn its size.
  static Future<SongStream> open(
    StreamCache cache,
    String key, {
    required List<RangeSource> sources,
    String? sha,
    String ext = '',
    int chunk = 512 << 10,
  }) async {
    final known = await cache.find(key);
    if (known != null && (known.sha == sha || known.done)) {
      return SongStream._(known, sources, chunk).._touch();
    }
    final s = SongStream._(null, sources, chunk);
    final first = await s._fetch(0, chunk);
    s.entry = await cache.open(key, total: first.total, sha: sha, ext: ext);
    await s.entry!.write(0, first.bytes);
    await s._finishIfWhole();
    return s;
  }

  CacheEntry? entry;
  final List<RangeSource> sources;
  final int chunk;
  int _at = 0;

  /// Bytes fetched from other devices by this stream.
  int fetched = 0;

  /// The device sending now.
  RangeSource? get from => _at < sources.length ? sources[_at] : null;

  /// Why the last source was dropped, when one was.
  String? lastError;

  CacheEntry get _e => entry!;
  int get total => _e.total;
  bool get done => _e.done;

  void _touch() => unawaited(_e.touch());

  /// The bytes `[start, end)`, as they come.
  Stream<List<int>> read(int start, int end) async* {
    end = math.min(end, total);
    var at = start;
    while (at < end) {
      final held = _e.heldUntil(at);
      if (held != null) {
        final to = math.min(held, end);
        yield await _e.read(at, to);
        at = to;
        continue;
      }
      // Fetch a whole chunk (up to the next part held) even when less is
      // asked for: the rest fills the cache.
      final want = math.min(chunk, _e.nextHeld(at) - at);
      final got = await _fetch(at, want);
      await _e.write(at, got.bytes);
      final to = math.min(at + got.bytes.length, end);
      yield Uint8List.sublistView(got.bytes, 0, to - at);
      at = to;
    }
    await _finishIfWhole();
  }

  /// Fetches every part not held yet (the next song, ahead).
  Future<bool> fill({bool Function()? stop}) async {
    var at = 0;
    while (at < total) {
      if (stop?.call() ?? false) return false;
      final held = _e.heldUntil(at);
      if (held != null) {
        at = held;
        continue;
      }
      final want = math.min(chunk, _e.nextHeld(at) - at);
      final got = await _fetch(at, want);
      await _e.write(at, got.bytes);
      at += got.bytes.length;
    }
    return _finishIfWhole();
  }

  Future<bool> _finishIfWhole() async {
    if (entry == null || !_e.whole || _e.done) return _e.done;
    return _e.finish();
  }

  Future<({Uint8List bytes, int total})> _fetch(int start, int length) async {
    while (_at < sources.length) {
      final s = sources[_at];
      try {
        final r = await s.fetch(start, length);
        if (entry != null && r.total != total) {
          throw StreamFailed('${s.name} has a different file');
        }
        if (r.bytes.isEmpty) throw StreamFailed('${s.name} sent nothing');
        fetched += r.bytes.length;
        return r;
      } catch (e) {
        lastError = '$e';
        _at++;
      }
    }
    throw StreamFailed(
      sources.isEmpty
          ? 'No device that has it is reachable'
          : 'No device could send it${lastError == null ? '' : ' ($lastError)'}',
    );
  }
}

/// A device copies can come from, and how to ask it for a part of one.
class StreamDevice {
  const StreamDevice({
    required this.uid,
    required this.name,
    required this.fetch,
    this.connected = false,
  });
  final String uid;
  final String name;

  /// In touch now (the computer in use): the copy chosen comes from one of
  /// these. The others are only tried when it stops answering.
  final bool connected;
  final Future<({Uint8List bytes, int total})> Function(
    SongCopy copy,
    int start,
    int length,
  )
  fetch;
}

/// What plays for a streamed song: the device's own file when it has one
/// now, else [copy] from [sources] (the device holding it first, then
/// others with the very same file).
class StreamPlan {
  const StreamPlan({this.copy, this.localPath, this.sources = const []});
  final SongCopy? copy;
  final String? localPath;
  final List<RangeSource> sources;

  /// The cache's name for the file: its hash, else its location and path.
  String get key => streamKey(copy!);
}

/// Chooses the copy a streamed song plays from (D2.3's rule): the device's
/// own file when it is there ([exists]), else the best one a connected
/// device holds, the smallest on mobile data ([metered]). [can]: the
/// formats the player decodes (null: any). [pin]: the copy the listener
/// chose in the quality menu (5.0 D2.7), for this play only; copies with
/// its hash still carry on when its device drops. Throws [StreamFailed]
/// with the reason when none can play.
StreamPlan planStream(
  List<SongCopy> copies, {
  required List<StreamDevice> devices,
  required bool metered,
  bool Function(SongCopy)? exists,
  Set<String>? can,
  SongCopy? pin,
}) {
  final on = exists ?? (c) => File(c.path).existsSync();
  final pinned = pin == null
      ? null
      : [
          for (final c in copies)
            if (sameFile(c, pin)) c,
        ];
  final pick = pickCopy(
    pinned != null && pinned.isNotEmpty ? pinned : copies,
    reachable: {
      for (final d in devices)
        if (d.connected) d.uid,
    },
    can: can,
    present: on,
    // The phone's own file first: it needs no network. Then the best on
    // Wi-Fi, the smallest on mobile data.
    rule: metered ? CopyRule.smallest : CopyRule.here,
  );
  final c = pick.copy;
  if (c == null) {
    throw StreamFailed(
      copies.isEmpty ? 'No device has a file of this song' : pick.why!,
    );
  }
  if (c.here) return StreamPlan(copy: c, localPath: c.path);
  final byUid = {for (final d in devices) d.uid: d};
  final same = [
    c,
    if (c.sha case final sha? when sha.isNotEmpty)
      for (final o in copies)
        if (o != c && !o.here && o.sha == sha && byUid.containsKey(o.device)) o,
  ];
  // The device chosen first, then the connected ones, then the rest.
  final head = same.first;
  final tail = same.skip(1).toList()
    ..sort(
      (a, b) =>
          (byUid[b.device]!.connected ? 1 : 0) -
          (byUid[a.device]!.connected ? 1 : 0),
    );
  return StreamPlan(
    copy: c,
    sources: [
      for (final o in [head, ...tail])
        if (byUid[o.device] case final d?)
          RangeSource(d.uid, d.name, (s, n) => d.fetch(o, s, n)),
    ],
  );
}

// ── Keep on this device from the cache (5.0 D2.8) ──

/// The first of [copies] held elsewhere that is whole in [cache], with its
/// file; null when none is.
Future<({SongCopy copy, File file})?> cachedCopy(
  StreamCache cache,
  List<SongCopy> copies,
) async {
  for (final c in copies) {
    if (c.here) continue;
    final f = await cache.finished(streamKey(c));
    if (f != null) return (copy: c, file: f);
  }
  return null;
}

/// A file name in [dir] for [copy] that is free: its own name, else
/// "name (2).ext", and so on.
String freeNameFor(String dir, SongCopy copy) {
  final base = copy.path.split(RegExp(r'[/\\]')).last;
  final name = base.isEmpty ? 'track.${copy.format}' : base;
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final ext = dot > 0 ? name.substring(dot) : '';
  var out = '$dir/$name';
  for (var n = 2; File(out).existsSync(); n++) {
    out = '$dir/$stem ($n)$ext';
  }
  return out;
}

/// Moves [copy]'s finished file out of [cache] to [dest] and joins it to
/// its song at once: a file of [locationId] at [rel], with the facts and
/// the hash the cache already checked, so it counts under the last-copy
/// rule before any scan. Null when it wasn't in the cache.
Future<int?> keepFromCache(
  Catalogue cat,
  StreamCache cache,
  SongCopy copy, {
  required String songUid,
  required int locationId,
  required String rel,
  required String dest,
}) async {
  final key = streamKey(copy);
  final entry = await cache.find(key);
  final checked = entry?.sha;
  final f = await cache.take(key, dest);
  if (f == null) return null;
  return joinKept(
    cat,
    copy,
    songUid: songUid,
    locationId: locationId,
    rel: rel,
    size: await f.length(),
    sha: checked,
  );
}

/// Joins a file kept from the stream cache to its song [songUid] at once:
/// a file of [locationId] at [rel] with [copy]'s facts and the hash [sha]
/// the cache checked. Its file id.
int joinKept(
  Catalogue cat,
  SongCopy copy, {
  required String songUid,
  required int locationId,
  required String rel,
  int? size,
  String? sha,
}) {
  final r = cat.addFile(
    locationId,
    rel,
    songUid: songUid,
    facts: FileFacts(
      codec: copy.codec,
      bitrate: copy.bitrate,
      sampleRate: copy.sampleRate,
      bitDepth: copy.bitDepth,
      size: size ?? copy.size,
      duration: copy.duration,
    ),
  );
  if (sha != null && sha.isNotEmpty) cat.setFileHash(r.fileId, sha);
  return r.fileId;
}
