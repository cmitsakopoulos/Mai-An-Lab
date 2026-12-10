import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'stream_cache.dart';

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

/// One file streamed from other devices (5.0 D2.5): the parts the player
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
