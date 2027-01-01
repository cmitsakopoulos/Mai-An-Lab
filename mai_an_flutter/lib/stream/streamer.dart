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
        SmallerFor,
        StreamCache,
        StreamDevice,
        StreamFailed,
        StreamNotNow,
        StreamPlan,
        StreamSmaller,
        SwapWant,
        QualityMenu,
        StreamQuality,
        StreamStage,
        StreamStatus,
        StreamWatch,
        cachedCopy,
        clearlyAbove,
        convertedCopy,
        copyAbove,
        copyChoices,
        copyTier,
        freeNameFor,
        isLosslessFile,
        pickCopy,
        planFill,
        planStream,
        sameFile,
        streamKey;

import '../data/scan_writes.dart' show ScannedTrack;
import '../downloads/file_names.dart' show cleanFilename;
import '../scan/ios_folders.dart';
import '../scan/library_folder.dart' show iosGrantForOperation;
import '../sync/swap_copy.dart';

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

/// How each device's copies reach this phone, for the quality menu (5.3
/// R8): "via Studio" when another computer fetches them.
Map<String, String> streamRoutes(List<StreamDevice> devices) => {
  for (final d in devices)
    if (d.connected && d.name.contains(' via '))
      d.uid: 'via ${d.name.substring(d.name.indexOf(' via ') + 5)}',
};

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
    required List<StreamDevice> Function({bool fill}) devices,
    required this.metered,
    this.songInfo,
    this.myName,
    this.myId,
    this.serverUid,
    required Object? Function(String) pref,
    required Future<void> Function(String, String) savePref,
  }) : _reach = devices,
       _pref = pref,
       _savePref = savePref;

  final StreamCache cache;
  final Future<({String title, String? artist})?> Function(int songId)?
  songInfo;
  final String Function()? myName;
  final String? Function()? myId;

  /// The household's server, asked first when it has the song.
  final String? Function()? serverUid;
  final activity = StreamActivity();

  /// Reports each stream for the link journal, which the computer keeps
  /// too (5.3: remote streams failed with no trace). Set by main.
  StreamWatch? watch;

  /// How this phone reaches the computer now, in the log's words.
  String Function()? route;

  /// Waits up to the time given for the link to a computer, true once it
  /// is up: a song opened while it comes back waits for it (5.3 C3). Set
  /// by main.
  Future<bool> Function(Duration)? waitLink;

  /// Says the song waits for the link ([waitLink]), so the tap isn't
  /// silent for those seconds. Set by main.
  void Function(String message)? onLinkWait;

  @visibleForTesting
  static Duration linkWait = const Duration(seconds: 8);

  final Future<List<SongCopy>> Function(String uid) copies;
  final List<StreamDevice> Function({bool fill}) _reach;

  /// The devices a song can stream from now. One whose music drive is away
  /// is asked for its smaller copies ([smaller]).
  List<StreamDevice> devices() => smaller.of(_reach());

  /// The computers that lately couldn't send a file itself.
  final smaller = SmallerFor();
  final Future<bool> Function() metered;
  final Object? Function(String) _pref;
  final Future<void> Function(String, String) _savePref;

  StreamMode get mode => StreamMode.parse(_pref(StreamMode.pref));

  Future<void> setMode(StreamMode m) async {
    await _savePref(StreamMode.pref, m.wire);
    notifyListeners();
  }

  /// Stream quality (5.3): the one chosen for Wi-Fi and for mobile data,
  /// the household's default, and the player's pick.
  StreamQuality get quality =>
      StreamQuality.read(_pref, iphone: Platform.isIOS);

  /// What songs stream in on Wi-Fi, or on mobile data ([metered]). There the
  /// household's default is followed when it is what was picked. Changing
  /// the setting clears the player's pick.
  Future<void> setFormat(FormatProfile f, {required bool metered}) async {
    await _savePref(
      metered ? StreamQuality.meteredPref : StreamQuality.unmeteredPref,
      metered && f == quality.smaller ? StreamQuality.follows : f.wire,
    );
    await _savePref(StreamQuality.pickPref, '');
    notifyListeners();
  }

  /// Where the phone streams over now: relayed or direct, metered or not.
  /// Set by main; null counts as the home network.
  ({bool relayed, bool metered})? Function()? network;

  /// Says the player's pick was cleared, and why (an OS notification).
  /// Set by main.
  void Function(String message)? onPickCleared;

  /// Says songs stream smaller because only the relay connects (an
  /// OS notification), once each time the path falls back to it. Set by
  /// main.
  void Function(String message)? onRelayOnly;
  bool _relaySaid = false;

  /// The path to the computer is direct again, or the link is gone: the
  /// next relay-only stretch is said again.
  void relayIs(bool relayed) {
    if (!relayed) _relaySaid = false;
  }

  /// [p] streams smaller than the setting alone would, because only the
  /// relay connects: said once per stretch (5.3).
  void _sayRelayOnly(StreamPlan p) {
    final n = _net;
    if (_relaySaid || !n.relayed || p.variant == null || quality.pick != null) {
      return;
    }
    if (quality.setting(metered: n.metered) != null) return;
    _relaySaid = true;
    onRelayOnly?.call(
      'Only the relay reaches the computer now, so songs stream as '
      '${p.label}. They go back to your setting once a direct connection '
      'forms.',
    );
  }

  static const _pickMeteredPref = 'stream_quality_override_metered';

  ({bool relayed, bool metered}) get _net =>
      network?.call() ?? (relayed: false, metered: false);

  /// What the setting alone gives here now: null for originals.
  FormatProfile? get settingNow =>
      quality.settings.capFor(relayed: _net.relayed, metered: _net.metered);

  /// The quality songs stream at here now: the player's pick, else
  /// [settingNow]. Null: originals.
  FormatProfile? get qualityNow {
    final n = _net;
    return quality.capFor(relayed: n.relayed, metered: n.metered);
  }

  /// The player's quality list (5.3): the original and smaller copies, the one in
  /// use ticked, each with what it is for the song [uid]; the pick, when
  /// there is one, says so. While a copy is pinned for this play, none is
  /// ticked: the pinned copy plays as it is.
  QualityMenu qualityMenu({String? uid}) {
    final from = uid == null ? null : _from[uid];
    FormatProfile? sends;
    for (final d in devices()) {
      if (d.connected && (from == null || d.uid == from.device)) {
        sends ??= d.makes;
      }
    }
    return quality.menu(
      relayed: _net.relayed,
      metered: _net.metered,
      pinned: uid != null && pinned(uid) != null,
      copy: from == null || from.here ? null : from,
      offers: [
        for (final f in FormatProfile.smallerFormats)
          if (!Platform.isIOS || !f.isOpus) f,
      ],
      sends: sends,
    );
  }

  /// Picks the quality in the player (5.3): kept for the songs that
  /// follow, until it is picked again, the setting changes, or the phone
  /// moves between a metered network and an unmetered one. Null: back to
  /// the setting.
  Future<void> pickQuality(FormatProfile? f) async {
    _here.clear();
    await _savePref(StreamQuality.pickPref, f?.wire ?? '');
    await _savePref(_pickMeteredPref, f == null ? '' : '${_net.metered}');
    notifyListeners();
  }

  /// The network changed: a pick made on a metered network ends on an
  /// unmetered one, and the other way round, with a notification.
  Future<void> networkIs({required bool metered}) async {
    if (quality.pick == null) return;
    final was = '${_pref(_pickMeteredPref) ?? ''}';
    if (was.isEmpty || was == '$metered') return;
    await _savePref(StreamQuality.pickPref, '');
    await _savePref(_pickMeteredPref, '');
    notifyListeners();
    final set = settingNow;
    onPickCleared?.call(
      metered
          ? 'Back to your streaming setting: you\'re on a metered network '
                'now, songs stream as ${StreamQuality.words(set)}.'
          : 'Back to your streaming setting: you\'re on Wi-Fi now, songs '
                'stream as ${set == null ? 'originals' : StreamQuality.words(set)}.',
    );
  }

  // ── The original, for songs kept small (5.3) ──

  static const originalsHerePref = 'play_originals';

  /// Switch: Play the original when connected. A song this phone keeps as a
  /// small copy plays from the better file another device holds, while that
  /// costs nothing: linked directly, and not on a metered network.
  bool get playOriginals => '${_pref(originalsHerePref) ?? ''}' == 'true';

  Future<void> setPlayOriginals(bool on) async {
    await _savePref(originalsHerePref, '$on');
    notifyListeners();
  }

  /// The song of this phone's file at a path. Set by main.
  Future<String?> Function(String path)? songAt;

  /// How long the original may take to start before the phone's own copy
  /// plays: a drive at rest takes longer to wake, and is awake for the next.
  @visibleForTesting
  static Duration originalWait = const Duration(seconds: 4);

  /// This phone's files whose original plays now.
  final _originals = <String>{};
  bool playsOriginal(String path) => _originals.contains(path);

  /// The phone's own copy of [path] was asked for, this play only.
  String? _ownAsked;
  void askOwn(String path) => _ownAsked = path;

  /// The original plays no more for [path].
  void endOriginal(String path) {
    if (_originals.remove(path)) notifyListeners();
  }

  /// The better file another device holds of the song at [path], opened, or
  /// null: then the phone's own plays. Never throws, and never waits long.
  Future<(StreamPlan, SongStream)?> openOriginal(String path) async {
    endOriginal(path);
    if (!playOriginals || _ownAsked == path) return null;
    final opening = _openOriginal(path);
    try {
      final o = await opening.timeout(originalWait);
      if (o == null) return null;
      _originals.add(path);
      notifyListeners();
      return o;
    } on TimeoutException {
      // Comes too late: let go of.
      unawaited(
        opening.then((o) {
          if (o != null) release(o.$1.key);
        }, onError: (_) {}),
      );
      return null;
    } catch (e) {
      debugPrint('The original of a song here: $e');
      return null;
    }
  }

  Future<(StreamPlan, SongStream)?> _openOriginal(String path) async {
    if (_net.relayed || _net.metered || await whyNot() != null) return null;
    if (quality.pick?.transcodes ?? false) return null;
    if (await _metered()) return null;
    final uid = await songAt?.call(path);
    if (uid == null || pinned(uid) != null) return null;
    final list = await copies(uid);
    final own = list.where((c) => c.here && c.path == path).firstOrNull;
    if (own == null) return null;
    final better = [
      for (final c in list)
        if (!c.here &&
            isLosslessFile({'codec': c.codec}) &&
            clearlyAbove(copyTier(c), copyTier(own)))
          c,
    ];
    if (better.isEmpty) return null;
    final StreamPlan p;
    try {
      p = planStream(better, devices: devices(), prefer: preferred);
    } on StreamFailed {
      return null; // None of its holders is connected.
    }
    // Made smaller on the way it would be no better.
    if (p.variant != null || p.sources.isEmpty) return null;
    cache.busy.add(p.key);
    try {
      final s = await _openStream(p, readAhead: _readAhead);
      _streams[p.key] = s;
      _playsFrom(uid, p);
      unawaited(_trim());
      return (p, s);
    } catch (_) {
      cache.busy.remove(p.key);
      rethrow;
    }
  }

  /// The device a stream asks first: the household's server when there is
  /// one, else none (the best copy). A slow link gives way to a fast one.
  /// (5.3 C6: this was the Stream from first setting; pinning a computer
  /// covers the rest.)
  String? get preferred => serverUid?.call();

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
      return 'Streaming is off. Turn it on in Settings → Devices & Sync → '
          'Stream songs.';
    }
    if (mode == StreamMode.wifi && await _metered()) {
      return 'Streaming is set to Wi-Fi only, and this phone is on mobile '
          'data. To stream here too, set Stream songs to Always.';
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
        final dir = await _keepDir(uid, root);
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

  // ── Fill (5.3 H3) ──

  /// Brings the song [uid] onto this phone and keeps it in [format]: the
  /// copy whole in the cache when there is one, else the best copy a
  /// connected device holds, made smaller by that device when it can
  /// (fewer bytes over the link), streamed in the background and kept. A
  /// song playing from a stream goes first: the fill waits while it isn't
  /// whole. [again]: a better copy for a song held here already (an
  /// upgrade), so neither a file here nor the cache settles it. True when
  /// a file was kept. Throws [StreamNotNow] when no device that holds it
  /// is reachable now, and [StreamFailed] when it can't be had.
  Future<bool> fill(
    String uid, {
    FormatProfile format = FormatProfile.original,
    bool again = false,
  }) async {
    _stopped.remove(uid);
    final all = await copies(uid);
    if (!again) {
      if (all.any((c) => c.here)) return false;
      if ((await keep([uid], format: format)).contains(uid)) return true;
    }
    final devs = _reach(fill: true);
    final p = planFill(all, devices: devs, target: format);
    // This phone makes no Opus or MP3 file itself: a computer does, or the
    // song waits for one that can, rather than come many times as large.
    if (format.byComputer && p.variant == null && copyAbove(p.copy!, format)) {
      throw StreamNotNow(
        '${p.copy!.deviceName} can\'t make the ${format.shortLabel} copy now',
      );
    }
    try {
      return await _fillWith(uid, p, format);
    } on StreamFailed catch (e) {
      if (p.variant == null || format.byComputer || StreamNotNow.by(e)) rethrow;
      // The device couldn't make the smaller copy: the file as it is, made
      // smaller here when it is kept.
      debugPrint('Fill: converted copy failed, the original: $e');
      return _fillWith(uid, planFill(all, devices: devs), format);
    }
  }

  /// A song played from a stream that isn't whole yet: the fill waits.
  bool get _playerStreaming {
    final s = _streams[_playing];
    return s != null && !s.done;
  }

  @visibleForTesting
  static Duration fillWait = const Duration(seconds: 1);

  /// Songs told to stop while they were being fetched ([stopFill]).
  final _stopped = <String>{};

  /// Lets go of [uid] if [fill] is fetching it: at its next part, with
  /// [StreamNotNow]. What is here of it stays in the cache for the next time.
  void stopFill(String uid) => _stopped.add(uid);

  /// How much of a song [fill] fetches is here, 0 to 1.
  void Function(String uid, double part)? onFill;

  Future<bool> _fillWith(String uid, StreamPlan p, FormatProfile f) async {
    await _bring(p, uid: uid);
    if (_stopped.remove(uid)) throw const StreamNotNow('Cancelled');
    if (p.variant == null) return (await keep([uid], format: f)).contains(uid);
    return _keepWhole(uid, p.key, convertedCopy(p.copy!, f));
  }

  /// Fetches [p] into the cache whole, in the background.
  Future<void> _bring(StreamPlan p, {String? uid}) async {
    final key = p.key;
    if (key == _playing || key == _ahead) {
      throw const StreamNotNow('Playing now: kept once it is whole');
    }
    cache.busy.add(key);
    try {
      final s = await _openStream(p, fill: true);
      try {
        var tries = 0;
        bool stop() {
          if (uid != null && s.total > 0) {
            onFill?.call(uid, s.fetched / s.total);
          }
          return _playerStreaming || _stopped.contains(uid);
        }

        while (!await s.fill(stop: stop)) {
          if (_stopped.remove(uid)) throw const StreamNotNow('Cancelled');
          if (_playerStreaming) {
            await Future<void>.delayed(fillWait);
          } else if (++tries > 1) {
            // Fetched whole, yet it didn't check out: not kept.
            throw const StreamFailed('The copy fetched did not check out');
          }
        }
        watch?.end(key);
      } catch (e) {
        watch?.fail(key, e is StreamFailed ? e.message : '$e');
        rethrow;
      }
    } finally {
      cache.busy.remove(key);
    }
  }

  // ── Smaller files here (5.3) ──

  /// Whether the player needs the file at this path, which gets another
  /// name ([moves]) or keeps it. Set by main.
  bool Function(String path, {required bool moves})? inUse;

  File get _swapNote => File('${cache.dir.path}.swap');

  /// Clears up after a [swap] the app was stopped in ([mendSwap]).
  Future<String?> mendSwaps(Future<bool> Function(String path) listed) =>
      mendSwap(_swapNote, listed);

  /// Puts a copy in [format] in the place of the larger file here [w] names.
  /// A connected computer has to hold the lossless file, which is asked for
  /// first, and makes the copy from it; the file here goes only once the copy
  /// is here whole and [commit] has listed it ([swapCopy]). Returns the new
  /// path. Throws [StreamNotNow] when it can't be done now, and
  /// [SwapRefused] or [StreamFailed] when it can't be done.
  Future<String> swap(
    SwapWant w, {
    required FormatProfile format,
    required Future<void> Function(ScannedTrack track) commit,
  }) async {
    final moves = !w.path.endsWith('.${format.extension}');
    void unused() {
      if (inUse?.call(w.path, moves: moves) ?? false) {
        throw const StreamNotNow('The player needs the file now');
      }
    }

    unused();
    final all = await copies(w.uid);
    final here = [
      for (final c in all)
        if (c.here) c,
    ];
    if (here.length != 1 || here.single.path != w.path) {
      throw const SwapRefused('The library changed meanwhile');
    }
    final devs = _reach(fill: true);
    for (final d in devs) {
      if (!d.connected || d.fetchConverted == null) continue;
      final c = all
          .where(
            (c) =>
                !c.here &&
                c.device == d.uid &&
                c.lossless &&
                copyAbove(c, format) &&
                (c.size ?? 0) > 0 &&
                c.duration != null &&
                (c.duration! - w.duration).abs() <= 2,
          )
          .firstOrNull;
      if (c == null) continue;
      // The lossless file itself, not only a copy made from it before: its
      // last bytes are read where it is.
      final size = c.size!;
      final end = await d.fetch(c, size - 1, 1);
      if (end.total != size || end.bytes.length != 1) {
        throw SwapRefused('${d.name} no longer has the file it lists');
      }
      final p = planFill([c], devices: [d], target: format);
      if (p.variant == null) continue;
      await _bring(p);
      final made = await cache.finished(p.key);
      if (made == null) throw const StreamFailed('The copy is not whole');
      try {
        unused();
        final path = await swapCopy(
          made: made,
          old: w.path,
          size: w.size,
          seconds: w.duration,
          format: format,
          note: _swapNote,
          commit: commit,
        );
        await scan?.call(path);
        if (path != w.path) await scan?.call(w.path);
        return path;
      } finally {
        await cache.drop(p.key);
      }
    }
    throw const StreamNotNow('No computer that holds it lossless is in reach');
  }

  /// Keeps the cache entry [key], whole, as the song [uid]'s file [as]:
  /// moved into the download folder under its artist and album, joined to
  /// its song, scanned.
  Future<bool> _keepWhole(String uid, String key, SongCopy as) async {
    final dirOf = receiveDir, joinIt = join;
    if (dirOf == null || joinIt == null) return false;
    final root = await dirOf();
    final grant = await iosGrantForOperation(root);
    final dir = await _keepDir(uid, root);
    if (grant == null) await Directory(dir).create(recursive: true);
    final dest = freeNameFor(dir, as);
    final moved = await cache.take(
      key,
      dest,
      publish: grant == null
          ? null
          : (source) async => File(
              await IosFolders.publish(
                grant,
                source.path,
                dest.substring(root.length + 1).split('/'),
              ),
            ),
    );
    if (moved == null) return false;
    await joinIt(moved.path, uid, as, await moved.length(), null);
    await scan?.call(moved.path);
    notifyListeners();
    return true;
  }

  Future<String> _keepDir(String uid, String root) async {
    final f = await folders?.call(uid);
    return f == null || f.artist.isEmpty || f.album.isEmpty
        ? root
        : '$root/${cleanFilename(f.artist)}/${cleanFilename(f.album)}';
  }

  // ── The quality menu (5.0 D2.7) ──

  ({String uid, SongCopy copy})? _pin;

  /// Plays [copy] for the song [uid], this play only: cleared when another
  /// song plays.
  void pin(String uid, SongCopy copy) => _pin = (uid: uid, copy: copy);
  void unpin() {
    _pin = null;
    _ownAsked = null;
  }

  SongCopy? pinned(String uid) => _pin?.uid == uid ? _pin!.copy : null;

  /// The copy each song streamed last played from.
  final Map<String, SongCopy> _from = {};

  /// What the file is that the song [uid] last streamed from, "FLAC 24/96".
  String? fileOf(String uid) => _from[uid]?.label;

  /// Songs streaming as a converted copy now (5.3 R7), with its label.
  final Map<String, String> _converted = {};

  /// What the song [uid] streams as, "Opus 192", when it isn't the file as
  /// it is (5.3).
  String? playsAs(String uid) => pinned(uid) == null ? _converted[uid] : null;

  // ── How the song playing does (5.3) ──

  /// The song being opened, and what it waits for.
  ({String uid, StreamStatus status})? _opening;

  /// The stream each song was last opened as.
  final Map<String, StreamPlan> _plans = {};

  void _stage(String uid, StreamStage? stage, [StreamPlan? p]) {
    if (stage == null) {
      if (_opening?.uid == uid) _opening = null;
      return;
    }
    _opening = (
      uid: uid,
      status: StreamStatus(
        stage: stage,
        from: p?.sources.firstOrNull?.name ?? p?.copy?.deviceName ?? _awaited,
        original: p != null && p.variant == null,
        file: p?.copy?.label,
        into: p?.variant == null ? null : p!.label,
      ),
    );
    // The player shows it at once: a copy can be ready in a second.
    notifyListeners();
  }

  /// The first part of [copy] is on the way, [got] of [of] bytes here. For
  /// the song being opened: its smaller copy is made then, and what is
  /// left of the wait is the connection's.
  void arrives(SongCopy copy, int got, int of) {
    final o = _opening, p = o == null ? null : _plans[o.uid]?.copy;
    if (o == null || p == null || streamKey(p) != streamKey(copy)) return;
    final made = o.status.stage == StreamStage.converting;
    _opening = (uid: o.uid, status: o.status.arriving(got, of));
    // How far it is, the player asks by itself.
    if (made) notifyListeners();
  }

  /// The device waited for while none is connected, as named by its copies.
  String _awaited = '';

  /// How the song [uid] does at [position]: what it waits for, in words,
  /// and how much of it is here. [waiting]: the player stands still. Null:
  /// it isn't streamed.
  StreamStatus? status(
    String uid, {
    Duration position = Duration.zero,
    bool waiting = false,
  }) {
    if (_opening case final o? when o.uid == uid) return o.status;
    final p = _plans[uid];
    final s = p == null ? null : _streams[p.key];
    if (s == null) return null;
    final from = p!.sources.firstOrNull?.name ?? p.copy!.deviceName;
    if (waiting && !s.done && !devices().any((d) => d.connected)) {
      return StreamStatus(
        stage: StreamStage.linking,
        from: from,
        original: p.variant == null,
        file: p.copy?.label,
        until: s.readyFraction(position.inMilliseconds / 1000),
      );
    }
    return StreamStatus.playing(
      s,
      position: position.inMilliseconds / 1000,
      waiting: waiting,
      original: p.variant == null,
      file: p.copy?.label,
    );
  }

  void _playsFrom(String uid, StreamPlan p) {
    _from[uid] = p.copy!;
    _plans
      ..remove(uid)
      ..[uid] = p;
    if (_plans.length > 50) _plans.remove(_plans.keys.first);
    if (p.variant != null) {
      _converted[uid] = p.label;
    } else {
      _converted.remove(uid);
    }
  }

  /// The quality menu for the song [uid]: every copy, the one playing
  /// ([path]: the phone's own file, or a `song:` row) ticked, those that
  /// can't play greyed with why.
  Future<List<CopyChoice>> choices(String uid, {String? path}) async {
    final list = await copies(uid);
    final devs = devices();
    final pick = pickCopy(
      list,
      reachable: {
        for (final d in devs)
          if (d.connected) d.uid,
      },
      present: (c) => File(c.path).existsSync(),
      rule: CopyRule.here,
    );
    // The copy picked first: a row of this phone's file keeps its path
    // while it streams another copy.
    var playing =
        pinned(uid) ??
        (path != null && playsOriginal(path) ? _from[uid] : null);
    if (playing == null) {
      for (final c in list) {
        if (c.here && c.path == path) playing = c;
      }
    }
    playing ??= _from[uid];
    final why = await whyNot();
    return [
      for (final ch in copyChoices(
        pick,
        playing: playing,
        here: 'This phone',
        routes: streamRoutes(devs),
      ))
        if (!ch.copy.here &&
            ch.why == null &&
            why != null &&
            await cache.finished(streamKey(ch.copy)) == null)
          CopyChoice(ch.copy, ch.title, ch.detail, ch.chosen, why)
        else if (!ch.copy.here &&
            ch.why != null &&
            await cache.finished(streamKey(ch.copy)) != null)
          CopyChoice(ch.copy, ch.title, '${ch.detail} · saved', ch.chosen, null)
        else if (ch.chosen &&
            _converted.containsKey(uid) &&
            pinned(uid) == null)
          // Playing as a smaller copy: ticked, saying so. The file as
          // it is comes from Original above (5.3: one way there).
          CopyChoice(
            ch.copy,
            ch.title,
            '${ch.detail}\nPlaying as ${_converted[uid]}',
            true,
            ch.why,
          )
        else
          ch,
    ];
  }

  /// What would play for the song [uid].
  /// [original]: the file as it is, never a converted copy (5.3 R7).
  Future<StreamPlan> plan(String uid, {bool original = false}) async =>
      planStream(
        await copies(uid),
        devices: devices(),
        pin: pinned(uid),
        original: original,
        prefer: preferred,
      );

  /// What plays for the song [uid] now, and whether it is whole in the
  /// cache (then it plays whatever the setting, and with no device
  /// reachable). Throws [StreamFailed] with the reason when it can't play.
  Future<({StreamPlan plan, bool cached})> prepare(
    String uid, {
    bool original = false,
  }) async {
    try {
      return await _prepare(uid, original: original);
    } catch (e) {
      // Refused before any part was asked for (Wi-Fi only, no copy, not
      // connected): said with the song, for the journal (5.3).
      final w = watch;
      if (w != null) {
        String? title;
        try {
          final id = (await copies(uid)).firstOrNull?.songId;
          if (id != null) title = (await songInfo?.call(id))?.title;
        } catch (_) {}
        w.fail('song:$uid', e is StreamFailed ? e.message : '$e', {
          'song': title ?? uid,
          'to': 'this phone',
          'via': route?.call(),
        });
      }
      rethrow;
    }
  }

  Future<({StreamPlan plan, bool cached})> _prepare(
    String uid, {
    bool original = false,
    bool waited = false,
  }) async {
    final list = await copies(uid);
    StreamPlan? p;
    StreamFailed? failed;
    try {
      p = planStream(
        list,
        devices: devices(),
        pin: pinned(uid),
        original: original,
        prefer: preferred,
      );
    } on StreamFailed catch (e) {
      failed = e;
    }
    if (p?.localPath != null) return (plan: p!, cached: false);
    // Brought here whole for a link at rest: it plays as it came. Without a
    // link nothing else says which copy that was.
    if (_here[uid] case final h?
        when !original &&
            pinned(uid) == null &&
            (p == null || _inBursts || p.key == h.key)) {
      if (await cache.finished(h.key) != null) return (plan: h, cached: true);
      _here.remove(uid);
    }
    // A copy already whole in the cache: the one chosen, else any other.
    final pin = pinned(uid);
    for (final c in [
      ?p?.copy,
      for (final c in list)
        if (pin == null || sameFile(c, pin)) c,
    ]) {
      if (c.here || await cache.finished(streamKey(c)) == null) continue;
      final same =
          p != null &&
          p.variant == null &&
          p.copy!.sha != null &&
          p.copy!.sha == c.sha;
      return (
        plan: StreamPlan(copy: c, sources: same ? p.sources : const []),
        cached: true,
      );
    }
    // The converted copy, whole from an earlier play (5.3 R7).
    if (p != null && p.variant != null && await cache.finished(p.key) != null) {
      return (plan: p, cached: true);
    }
    // The link is on its way back (the app just opened, the path
    // changed): the song waits for it a moment instead of failing (5.3 C3).
    final wait = waitLink;
    if (failed != null &&
        !waited &&
        wait != null &&
        mode != StreamMode.off &&
        !devices().any((d) => d.connected) &&
        !(mode == StreamMode.wifi && await _metered())) {
      onLinkWait?.call('Waiting for the computer…');
      _awaited = list.where((c) => !c.here).firstOrNull?.deviceName ?? '';
      _stage(uid, StreamStage.linking);
      if (await wait(linkWait)) {
        return _prepare(uid, original: original, waited: true);
      }
    }
    if (failed != null) throw failed;
    final why = await whyNot();
    if (why != null) throw StreamFailed(why);
    return (plan: p!, cached: false);
  }

  /// Opens the song [uid] to stream. Throws [StreamFailed] with the reason
  /// when it can't.
  Future<(StreamPlan, SongStream?)> open(String uid) async {
    try {
      return await _open(uid);
    } finally {
      _stage(uid, null);
    }
  }

  /// Kept this far ahead of what the player asked for, so a tunnel or a
  /// change of network isn't heard (5.3).
  static const _readAhead = 90;

  Future<(StreamPlan, SongStream?)> _open(String uid) async {
    final (:plan, :cached) = await prepare(uid);
    var p = plan;
    _playsFrom(uid, p);
    if (p.localPath != null) return (p, null);
    if (!cached) _sayRelayOnly(p);
    var key = p.key;
    cache.busy.add(key);
    _streams[_playing]?.stopReadAhead();
    _playing = key;
    final asked = <String>{};
    final away = smaller.noted;
    var small = false;
    SongStream s;
    while (true) {
      try {
        _stage(
          uid,
          p.variant == null || cached
              ? StreamStage.starting
              : StreamStage.converting,
          p,
        );
        s = await _openStream(p, readAhead: _readAhead);
        break;
      } catch (e) {
        final as = p.variant;
        // The drive with the file is away: the computer's smaller copy
        // plays, or another device's, whatever was asked for (5.3).
        if (as == null && !small && smaller.noted != away) {
          small = true;
          cache.busy.remove(key);
          if (pinned(uid) != null) unpin();
          p = (await prepare(uid)).plan;
          _playsFrom(uid, p);
          if (p.localPath != null) return (p, null);
          key = p.key;
          cache.busy.add(key);
          _playing = key;
          continue;
        }
        if (as == null || StreamSmaller.by(e)) rethrow;
        asked.add(as);
        debugPrint('The copy as $as failed: $e');
        cache.busy.remove(key);
        // A computer without that encoder makes another copy; one that can
        // make none sends the file as it is, which may pause on this link
        // (5.3 R7).
        var next = (await prepare(uid)).plan;
        if (next.localPath == null &&
            (next.variant == null || asked.contains(next.variant))) {
          next = (await prepare(uid, original: true)).plan;
        }
        p = next;
        _playsFrom(uid, p);
        if (p.localPath != null) return (p, null);
        key = p.key;
        cache.busy.add(key);
        _playing = key;
      }
    }
    _streams[key] = s;
    notifyListeners();
    unawaited(_trim());
    if (_inBursts) unawaited(_bringPlaying());
    return (p, s);
  }

  Future<SongStream> _openStream(
    StreamPlan p, {
    bool ahead = false,
    bool fill = false,
    int readAhead = 0,
  }) async {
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
    final song = title.isNotEmpty
        ? title
        : copy.path.split(RegExp(r'[/\\]')).last;
    watch?.start(key, {
      'song': song,
      'from': p.sources.isEmpty ? copy.deviceName : p.sources.first.name,
      'to': 'this phone',
      'via': route?.call(),
      'quality': p.variant == null ? p.label : '${p.label} from ${copy.label}',
      if (ahead) 'ahead': true,
      if (fill) 'for': 'fill',
      if (p.sources.length > 1) 'sources': p.sources.length,
    });
    final SongStream s;
    try {
      s = await SongStream.open(
        cache,
        key,
        sources: p.sources,
        durationSeconds: copy.duration,
        readAheadSeconds: readAhead,
        sha: p.sha,
        ext: p.ext,
        onFetched: (bytes, ms, from, total) {
          watch?.part(key, bytes, ms);
          activity.record(
            id: StreamActivity.idFor(key, destination),
            song: song,
            artist: artist,
            from: from.name,
            to: to,
            format: p.label,
            bytes: bytes,
            total: total,
            durationMs: ms,
          );
        },
      );
    } catch (e) {
      watch?.fail(key, e is StreamFailed ? e.message : '$e');
      rethrow;
    }
    // Already in the cache from an earlier play: nothing moved yet.
    if (s.fetched == 0) watch?.end(key);
    return s;
  }

  /// Streams open now, by cache key (for D2.10's Activity).
  final Map<String, SongStream> _streams = {};
  Map<String, SongStream> get streams => Map.unmodifiable(_streams);
  String? _playing;

  /// A part the player asked for couldn't be fetched (mid-song).
  void readFailed(String key, Object e) =>
      watch?.fail(key, e is StreamFailed ? e.message : '$e');

  /// The song played before is no longer in use.
  void release(String key) {
    if (key == _playing || key == _ahead) return;
    _noteHere(key);
    cache.busy.remove(key);
    _streams.remove(key)?.stopReadAhead();
  }

  Future<void> _trim() async {
    try {
      await cache.trim(limit);
    } catch (_) {}
  }

  // ── In bursts, for a link that can rest (5.3) ──

  /// Whether songs come here whole and in one go, the one playing and the
  /// next, so that the link rests in between: out of sight, over the
  /// internet. Trickling in as they play they would keep the mobile radio
  /// on. Set by main.
  bool Function()? inBursts;
  bool get _inBursts => inBursts?.call() ?? false;

  /// Brings the link back for a song fetched in a burst, true once it is up
  /// and what it costs is known. Set by main.
  Future<bool> Function()? burstLink;

  /// The songs wanted are here: the link may rest. Set by main.
  void Function()? onBurst;

  /// A song longer than this (a mix) trickles in as it plays: skipped, it
  /// would be too much mobile data for nothing.
  static const burstMost = 60 << 20;

  /// One came whole and didn't check out: not fetched so again and again.
  String? _bad;

  /// Whether the rest of the song playing is still to be brought here.
  bool get _playingToCome {
    final s = _streams[_playing];
    return s != null && !s.done && s.total <= burstMost && _playing != _bad;
  }

  /// Songs whole on this phone, as they came.
  final _here = <String, StreamPlan>{};

  /// A next song that can't be had now, with the link up: not waited for.
  String? _cant;

  void _keepNote(String uid, StreamPlan p) {
    _here
      ..remove(uid)
      ..[uid] = p;
    if (_here.length > 50) _here.remove(_here.keys.first);
  }

  void _noteHere(String key) {
    if (!(_streams[key]?.done ?? false)) return;
    for (final e in _plans.entries) {
      if (e.value.localPath == null && e.value.key == key) {
        _keepNote(e.key, e.value);
        return;
      }
    }
  }

  bool _isHere(String uid) {
    if (_here.containsKey(uid)) return true;
    final p = _plans[uid];
    if (p == null) return false;
    return p.localPath != null || (_streams[p.key]?.done ?? false);
  }

  /// Whether the song [playing] or the [next] one still has to come over
  /// the link (each null when it doesn't stream).
  bool needsLink(String? playing, String? next) {
    if (mode == StreamMode.off) return false;
    return playing != null && !_isHere(playing) ||
        next != null && next != _cant && !_isHere(next);
  }

  /// Out of sight with the link up: fetches what is still missing of the
  /// song playing and of [next].
  void goOn(String? next) {
    if (!_inBursts) return;
    unawaited(_bringPlaying());
    if (next != null && next != _cant && !_isHere(next) && _aheadNow != next) {
      unawaited(prefetch(next));
    }
  }

  String? _bringing;
  Future<void> _brought = Future.value();

  /// The rest of the song playing, now.
  Future<void> _bringPlaying() {
    if (!_playingToCome) return Future.value();
    final key = _playing!, s = _streams[key]!;
    if (_bringing == key) return _brought;
    _bringing = key;
    return _brought = () async {
      try {
        final whole = await s.fetchRest(
          stop: () => key != _playing || !_inBursts,
          onBad: () => _bad = key,
        );
        if (whole) {
          _noteHere(key);
          onBurst?.call();
        }
      } finally {
        if (_bringing == key) _bringing = null;
      }
    }();
  }

  String? _ahead;
  int _aheadRun = 0;

  /// The song [prefetch] is at.
  String? _aheadNow;

  /// How long the next song waits for the one playing over a slow link,
  /// and how often it looks (5.3 R4).
  @visibleForTesting
  static Duration aheadWait = const Duration(seconds: 45),
      aheadPoll = const Duration(seconds: 1);

  /// Fetches the song [uid] whole, ahead of its turn, when streaming is
  /// allowed and the phone is not on mobile data, or gets its songs
  /// [inBursts]. One at a time: a newer call stops the one before.
  Future<void> prefetch(String uid) async {
    final run = ++_aheadRun;
    _aheadNow = uid;
    try {
      await _prefetch(uid, run);
    } finally {
      if (run == _aheadRun) _aheadNow = null;
    }
  }

  Future<void> _prefetch(String uid, int run) async {
    final was = _ahead;
    _ahead = null;
    if (was != null && was != _playing) cache.busy.remove(was);
    _cant = null;
    final burst = _inBursts;
    if (burst) {
      if (_here[uid] case final h? when await cache.finished(h.key) != null) {
        return;
      }
      _here.remove(uid);
      // The song playing comes first, whole.
      await _bringPlaying();
      // Its part didn't come: tried again before this one, a little later
      // ([goOn]).
      if (run != _aheadRun || _inBursts && _playingToCome) return;
      if (mode == StreamMode.wifi && await _metered()) {
        _cant = uid;
        return;
      }
      if (!(await burstLink?.call() ?? true) || run != _aheadRun) return;
    }
    if (await whyNot() != null || !burst && await _metered()) return;
    try {
      final p = await plan(uid);
      if (run != _aheadRun) return;
      if (p.localPath != null) {
        _cant = uid; // On this phone: nothing to wait for.
        return;
      }
      final key = p.key;
      if (await cache.finished(key) != null) {
        _keepNote(uid, p);
        if (burst) onBurst?.call();
        return;
      }
      // Over a slow link (the relay) the song playing gets it first: the
      // next one waits until that is whole, or [aheadWait] (5.3 R4).
      final slowFrom = {
        for (final d in devices())
          if (d.slow) d.uid,
      };
      if (p.sources.any((r) => slowFrom.contains(r.device))) {
        final until = DateTime.now().add(aheadWait);
        while (run == _aheadRun && DateTime.now().isBefore(until)) {
          final now = _streams[_playing];
          if (now == null || now.done) break;
          await Future<void>.delayed(aheadPoll);
        }
        if (run != _aheadRun) return;
      }
      _ahead = key;
      cache.busy.add(key);
      final s = await _openStream(p, ahead: true);
      if (burst && s.total > burstMost) {
        _cant = uid;
        return;
      }
      try {
        final whole = await s.fill(stop: () => run != _aheadRun);
        watch?.end(key);
        if (whole) _keepNote(uid, p);
        if (whole && burst) onBurst?.call();
        if (!whole && run == _aheadRun) _cant = uid; // It didn't check out.
      } catch (e) {
        watch?.fail(key, e is StreamFailed ? e.message : '$e');
        rethrow;
      }
    } catch (e) {
      debugPrint('Fetching ahead failed: $e');
      // No device has it, or one said no. A link that dropped is no answer:
      // asked again ([goOn]).
      if (run == _aheadRun &&
          e is StreamFailed &&
          !StreamNotNow.by(e) &&
          (e.cause == null || e.cause is StreamFailed)) {
        _cant = uid;
      }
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
    _here.clear();
    notifyListeners();
    return n;
  }
}
