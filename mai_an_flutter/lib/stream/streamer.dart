import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart' show CopyRule, SongCopy, pickCopy;

import 'song_stream.dart';
import 'stream_cache.dart';

/// The Stream setting (5.0 D2.5): whether a song this phone hasn't got
/// plays from the device that has it.
enum StreamMode {
  off('off', 'Off', 'Songs not on this phone must be downloaded first.'),
  wifi('wifi', 'On Wi-Fi only', 'Not over mobile data.'),
  always('always', 'Always', 'Over mobile data too: it costs data.');

  const StreamMode(this.wire, this.label, this.line);
  final String wire;
  final String label;
  final String line;

  static const pref = 'stream_mode';

  static StreamMode parse(Object? v) =>
      values.firstWhere((m) => m.wire == v, orElse: () => StreamMode.wifi);
}

/// The cache's size limits offered, in bytes.
const streamCacheLimits = [500 << 20, 1 << 30, 2 << 30, 5 << 30, 10 << 30];
const _limitPref = 'stream_cache_limit';
const _defaultLimit = 2 << 30;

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

/// What plays for a streamed song: the phone's own file when it has one
/// now, else [copy] from [sources] (the device holding it first, then
/// others with the very same file).
class StreamPlan {
  const StreamPlan({this.copy, this.localPath, this.sources = const []});
  final SongCopy? copy;
  final String? localPath;
  final List<RangeSource> sources;

  /// The cache's name for the file: its hash, else its location and path.
  String get key => cacheKey(copy!);
}

String cacheKey(SongCopy c) {
  final sha = c.sha;
  if (sha != null && sha.isNotEmpty) return sha;
  return 'f${sha1.convert(utf8.encode('${c.locationUid}\n${c.path}'))}';
}

/// Chooses the copy a streamed song plays from (D2.3's rule): the phone's
/// own file when it is there, else the best one a connected device holds,
/// the smallest on mobile data. Throws [StreamFailed] with the reason when none
/// can play.
StreamPlan planStream(
  List<SongCopy> copies, {
  required List<StreamDevice> devices,
  required bool metered,
  bool Function(String path)? exists,
}) {
  final on = exists ?? (p) => File(p).existsSync();
  final pick = pickCopy(
    copies,
    reachable: {
      for (final d in devices)
        if (d.connected) d.uid,
    },
    present: (c) => on(c.path),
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

/// Streaming on the phone (5.0 D2.5): the setting, the cache, choosing a
/// copy, opening it, and the next song fetched ahead.
class SongStreamer extends ChangeNotifier {
  SongStreamer({
    required this.cache,
    required this.copies,
    required this.devices,
    required this.metered,
    required Object? Function(String) pref,
    required Future<void> Function(String, String) savePref,
  }) : _pref = pref,
       _savePref = savePref;

  final StreamCache cache;
  final Future<List<SongCopy>> Function(String uid) copies;
  final List<StreamDevice> Function() devices;
  final Future<bool> Function() metered;
  final Object? Function(String) _pref;
  final Future<void> Function(String, String) _savePref;

  StreamMode get mode => StreamMode.parse(_pref(StreamMode.pref));

  Future<void> setMode(StreamMode m) async {
    await _savePref(StreamMode.pref, m.wire);
    notifyListeners();
  }

  /// The cache's size limit, in bytes.
  int get limit => int.tryParse('${_pref(_limitPref) ?? ''}') ?? _defaultLimit;

  Future<void> setLimit(int bytes) async {
    await _savePref(_limitPref, '$bytes');
    await cache.trim(bytes);
    notifyListeners();
  }

  /// Why a song can't stream now, in words for the person; null when it
  /// can.
  Future<String?> whyNot() async {
    if (mode == StreamMode.off) {
      return 'Streaming is off. Turn it on under Sync → Streaming.';
    }
    if (mode == StreamMode.wifi && await _metered()) {
      return 'Streaming is set to Wi-Fi only, and this phone is on mobile '
          'data.';
    }
    if (!devices().any((d) => d.connected)) {
      return 'Not connected to a computer.';
    }
    return null;
  }

  Future<bool> _metered() async {
    try {
      return await metered();
    } catch (_) {
      return false;
    }
  }

  /// What would play for the song [uid].
  Future<StreamPlan> plan(String uid) async => planStream(
    await copies(uid),
    devices: devices(),
    metered: await _metered(),
  );

  /// What plays for the song [uid] now, and whether it is whole in the
  /// cache (then it plays whatever the setting, and with no device
  /// reachable). Throws [StreamFailed] with the reason when it can't play.
  Future<({StreamPlan plan, bool cached})> prepare(String uid) async {
    final list = await copies(uid);
    StreamPlan? p;
    StreamFailed? failed;
    try {
      p = planStream(list, devices: devices(), metered: await _metered());
    } on StreamFailed catch (e) {
      failed = e;
    }
    if (p?.localPath != null) return (plan: p!, cached: false);
    // A copy already whole in the cache: the one chosen, else any other.
    for (final c in [?p?.copy, ...list]) {
      if (c.here || await cache.finished(cacheKey(c)) == null) continue;
      final same = p != null && p.copy!.sha != null && p.copy!.sha == c.sha;
      return (
        plan: StreamPlan(copy: c, sources: same ? p.sources : const []),
        cached: true,
      );
    }
    if (failed != null) throw failed;
    final why = await whyNot();
    if (why != null) throw StreamFailed(why);
    return (plan: p!, cached: false);
  }

  /// Opens the song [uid] to stream. Throws [StreamFailed] with the reason
  /// when it can't.
  Future<(StreamPlan, SongStream?)> open(String uid) async {
    final (:plan, cached: _) = await prepare(uid);
    final p = plan;
    if (p.localPath != null) return (p, null);
    final key = p.key;
    cache.busy.add(key);
    _playing = key;
    final s = await SongStream.open(
      cache,
      key,
      sources: p.sources,
      sha: p.copy!.sha,
      ext: p.copy!.format,
    );
    _streams[key] = s;
    notifyListeners();
    unawaited(_trim());
    return (p, s);
  }

  /// Streams open now, by cache key (for D2.10's Activity).
  final Map<String, SongStream> _streams = {};
  Map<String, SongStream> get streams => Map.unmodifiable(_streams);
  String? _playing;

  /// The song played before is no longer in use.
  void release(String key) {
    if (key == _playing || key == _ahead) return;
    cache.busy.remove(key);
    _streams.remove(key);
  }

  Future<void> _trim() async {
    try {
      await cache.trim(limit);
    } catch (_) {}
  }

  String? _ahead;
  int _aheadRun = 0;

  /// Fetches the song [uid] whole, ahead of its turn, when streaming is
  /// allowed and the phone is not on mobile data. One at a time: a newer
  /// call stops the one before.
  Future<void> prefetch(String uid) async {
    final run = ++_aheadRun;
    final was = _ahead;
    _ahead = null;
    if (was != null && was != _playing) cache.busy.remove(was);
    if (await whyNot() != null || await _metered()) return;
    try {
      final p = await plan(uid);
      if (p.localPath != null || run != _aheadRun) return;
      final key = p.key;
      if (await cache.finished(key) != null) return;
      _ahead = key;
      cache.busy.add(key);
      final s = await SongStream.open(
        cache,
        key,
        sources: p.sources,
        sha: p.copy!.sha,
        ext: p.copy!.format,
      );
      await s.fill(stop: () => run != _aheadRun);
    } catch (e) {
      debugPrint('Fetching ahead failed: $e');
    } finally {
      if (run == _aheadRun) {
        final k = _ahead;
        _ahead = null;
        if (k != null && k != _playing) cache.busy.remove(k);
        unawaited(_trim());
      }
    }
  }

  /// Marks the song now playing; the one before may go when space is
  /// needed.
  void nowPlaying(String? key) {
    final was = _playing;
    _playing = key;
    if (was != null && was != key) release(was);
  }

  Future<int> usage() => cache.usage();

  Future<int> clear() async {
    final n = await cache.clear();
    notifyListeners();
    return n;
  }
}
