import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/formats.dart';
import 'package:mai_an_core/search_result.dart' show AudioQuality;
import 'package:mai_an_core/catalogue.dart'
    show
        CopyChoice,
        CopyRule,
        StreamActivity,
        SongCopy,
        SongStream,
        StreamCache,
        StreamDevice,
        StreamFailed,
        StreamPlan,
        cachedCopy,
        copyChoices,
        freeNameFor,
        pickCopy,
        planStream,
        sameFile,
        streamKey;

import '../downloads/file_names.dart' show cleanFilename;
import '../scan/ios_folders.dart';
import '../scan/library_folder.dart' show iosGrantForOperation;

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

/// Streaming on the phone (5.0 D2.5): the setting, the cache, choosing a
/// copy, opening it, and the next song fetched ahead.
class SongStreamer extends ChangeNotifier {
  SongStreamer({
    required this.cache,
    required this.copies,
    required this.devices,
    required this.metered,
    this.songInfo,
    this.myName,
    this.myId,
    required Object? Function(String) pref,
    required Future<void> Function(String, String) savePref,
  }) : _pref = pref,
       _savePref = savePref;

  final StreamCache cache;
  final Future<({String title, String? artist})?> Function(int songId)?
  songInfo;
  final String Function()? myName;
  final String? Function()? myId;
  final activity = StreamActivity();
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

  // ── Keep on this phone from the cache (5.0 D2.8) ──

  /// Where kept songs go (the download folder), the artist and album they
  /// go under, how one joins its song, and the media scan: set by main.
  Future<String> Function()? receiveDir;
  Future<({String artist, String album})?> Function(String uid)? folders;
  Future<void> Function(
    String path,
    String uid,
    SongCopy copy,
    int size,
    String? sha,
  )?
  join;
  Future<void> Function(String path)? scan;
  Future<void> Function(
    File file,
    String uid,
    String destination,
    FormatProfile format,
  )?
  convertKept;
  void Function(String message)? onKeepNote;

  /// Keeps on this phone the songs of [uids] whole in the cache: each is
  /// moved into the download folder, under its artist and album, and joins
  /// its song at once with the hash the cache checked, so nothing is
  /// fetched again. The uids kept.
  Future<Set<String>> keep(
    Iterable<String> uids, {
    FormatProfile format = FormatProfile.original,
  }) async {
    final dirOf = receiveDir, joinIt = join;
    final out = <String>{};
    if (dirOf == null || joinIt == null) return out;
    String? root;
    String? grant;
    for (final uid in uids) {
      try {
        final hit = await cachedCopy(cache, await copies(uid));
        if (hit == null) continue;
        if (root == null) {
          root = await dirOf();
          grant = await iosGrantForOperation(root);
        }
        final f = await folders?.call(uid);
        final dir = f == null || f.artist.isEmpty || f.album.isEmpty
            ? root
            : '$root/${cleanFilename(f.artist)}/${cleanFilename(f.album)}';
        final key = streamKey(hit.copy);
        final sha = (await cache.find(key))?.sha;
        final folderId = grant;
        if (folderId == null) await Directory(dir).create(recursive: true);
        final dest = freeNameFor(dir, hit.copy);
        final plan = planTransferConversion(
          source: AudioQuality(
            extension: hit.copy.format,
            lossless: hit.copy.lossless,
            bitDepth: hit.copy.bitDepth,
            sampleRate: hit.copy.sampleRate,
            bitRate: hit.copy.bitrate,
          ),
          targetFormat: format,
          senderHasFfmpeg: false,
          receiverIsPhone: convertKept != null,
        );
        if (plan.convertOnReceiver && folderId != null) {
          onKeepNote?.call(
            'Keeping original audio in the selected Files folder.',
          );
        } else if (plan.convertOnReceiver && convertKept != null) {
          await convertKept!(hit.file, uid, dest, plan.target);
          out.add(uid);
          continue;
        }
        if (plan.reason != null) onKeepNote?.call(plan.reason!);
        final moved = await cache.take(
          key,
          dest,
          publish: folderId == null
              ? null
              : (source) async => File(
                  await IosFolders.publish(
                    folderId,
                    source.path,
                    dest.substring(root!.length + 1).split('/'),
                  ),
                ),
        );
        if (moved == null) continue;
        await joinIt(moved.path, uid, hit.copy, await moved.length(), sha);
        await scan?.call(moved.path);
        out.add(uid);
      } catch (e) {
        debugPrint('Keep from the cache: $e');
        onKeepNote?.call('Could not keep the cached copy: $e');
      }
    }
    if (out.isNotEmpty) notifyListeners();
    return out;
  }

  // ── The quality menu (5.0 D2.7) ──

  ({String uid, SongCopy copy})? _pin;

  /// Plays [copy] for the song [uid], this play only: cleared when another
  /// song plays.
  void pin(String uid, SongCopy copy) => _pin = (uid: uid, copy: copy);
  void unpin() => _pin = null;
  SongCopy? pinned(String uid) => _pin?.uid == uid ? _pin!.copy : null;

  /// The copy each song streamed last played from.
  final Map<String, SongCopy> _from = {};

  /// The quality menu for the song [uid]: every copy, the one playing
  /// ([path]: the phone's own file, or a `song:` row) ticked, those that
  /// can't play greyed with why.
  Future<List<CopyChoice>> choices(String uid, {String? path}) async {
    final list = await copies(uid);
    final metered = await _metered();
    final pick = pickCopy(
      list,
      reachable: {
        for (final d in devices())
          if (d.connected) d.uid,
      },
      present: (c) => File(c.path).existsSync(),
      rule: metered ? CopyRule.smallest : CopyRule.here,
    );
    SongCopy? playing;
    for (final c in list) {
      if (c.here && c.path == path) playing = c;
    }
    playing ??= pinned(uid) ?? _from[uid];
    final why = await whyNot();
    return [
      for (final ch in copyChoices(pick, playing: playing, here: 'This phone'))
        if (!ch.copy.here &&
            ch.why == null &&
            why != null &&
            await cache.finished(streamKey(ch.copy)) == null)
          CopyChoice(ch.copy, ch.title, ch.detail, ch.chosen, why)
        else if (!ch.copy.here &&
            ch.why != null &&
            await cache.finished(streamKey(ch.copy)) != null)
          CopyChoice(ch.copy, ch.title, '${ch.detail} · saved', ch.chosen, null)
        else
          ch,
    ];
  }

  /// What would play for the song [uid].
  Future<StreamPlan> plan(String uid) async => planStream(
    await copies(uid),
    devices: devices(),
    metered: await _metered(),
    pin: pinned(uid),
  );

  /// What plays for the song [uid] now, and whether it is whole in the
  /// cache (then it plays whatever the setting, and with no device
  /// reachable). Throws [StreamFailed] with the reason when it can't play.
  Future<({StreamPlan plan, bool cached})> prepare(String uid) async {
    final list = await copies(uid);
    StreamPlan? p;
    StreamFailed? failed;
    try {
      p = planStream(
        list,
        devices: devices(),
        metered: await _metered(),
        pin: pinned(uid),
      );
    } on StreamFailed catch (e) {
      failed = e;
    }
    if (p?.localPath != null) return (plan: p!, cached: false);
    // A copy already whole in the cache: the one chosen, else any other.
    final pin = pinned(uid);
    for (final c in [
      ?p?.copy,
      for (final c in list)
        if (pin == null || sameFile(c, pin)) c,
    ]) {
      if (c.here || await cache.finished(streamKey(c)) == null) continue;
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
    _from[uid] = p.copy!;
    if (p.localPath != null) return (p, null);
    final key = p.key;
    cache.busy.add(key);
    _streams[_playing]?.stopReadAhead();
    _playing = key;
    final s = await _openStream(p);
    _streams[key] = s;
    notifyListeners();
    unawaited(_trim());
    return (p, s);
  }

  Future<SongStream> _openStream(StreamPlan p) async {
    final copy = p.copy!;
    ({String title, String? artist})? info;
    try {
      info = await songInfo?.call(copy.songId);
    } catch (e) {
      debugPrint('Reading the title for stream activity: $e');
    }
    final title = info?.title ?? '';
    final artist = info?.artist;
    final to = myName?.call() ?? 'This phone';
    final destination = myId?.call() ?? to;
    final key = p.key;
    return SongStream.open(
      cache,
      key,
      sources: p.sources,
      durationSeconds: copy.duration,
      sha: copy.sha,
      ext: copy.format,
      onFetched: (bytes, ms, from, total) => activity.record(
        id: StreamActivity.idFor(key, destination),
        song: title.isNotEmpty ? title : copy.path.split(RegExp(r'[/\\]')).last,
        artist: artist,
        from: from.name,
        to: to,
        format: copy.label,
        bytes: bytes,
        total: total,
        durationMs: ms,
      ),
    );
  }

  /// Streams open now, by cache key (for D2.10's Activity).
  final Map<String, SongStream> _streams = {};
  Map<String, SongStream> get streams => Map.unmodifiable(_streams);
  String? _playing;

  /// The song played before is no longer in use.
  void release(String key) {
    if (key == _playing || key == _ahead) return;
    cache.busy.remove(key);
    _streams.remove(key)?.stopReadAhead();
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
      final s = await _openStream(p);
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
