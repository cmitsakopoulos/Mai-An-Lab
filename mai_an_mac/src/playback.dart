import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:mai_an_core/catalogue.dart';

import 'anew.dart';
import 'ffmpeg.dart';
import 'copy_format.dart';
import 'home.dart';
import 'os/os.dart';
import 'rpc.dart';

/// Play anywhere (Library 4.0 step 2.9): which file plays a song on this
/// Mac, and serving it to the page's player.
///
/// The page names songs by the phone path its rows carry (the Library
/// lists the phone's tracks), or `song:<id>` for a song only the catalogue
/// knows. The best copy on one of this Mac's folders or drives plays
/// (lossless first, then the highest bitrate); a song only another device
/// holds (the phone, another computer) is streamed from it (5.0 D2.6:
/// [prepare] opens it, the page's player asks [serveStream] for the parts
/// it needs, which come from the cache or the holder), else it can't play
/// here, with the reason.
///
/// Formats the browser can't decode (it says which it can) are converted
/// once to FLAC, losslessly, and kept in a small cache.
class MacPlayback {
  MacPlayback(
    this._home, {
    this.ffmpeg,
    this.askPhone,
    this.phoneLive,
    this.phoneRemote,
    this.phoneDirect,
    this.phoneSleeps,
    this.phoneCap,
    this.phoneMakes,
    this.onConverted,
    this.picked,
    this.prefer,
    this.phoneName,
    this.takeBlob,
    this.computers,
    this.wakePhone,
    String Function()? myName,
    StreamActivity? activity,
    this.onStreamChange,
    this.log,
    this.watch,
    this.phoneRoute,
  }) : _myName = myName,
       activity = activity ?? StreamActivity();

  final MaiAnHome _home;
  final Ffmpeg? ffmpeg;
  final String Function()? _myName;

  /// Active streams (5.0 D2.10): shared with the server when passed in.
  final StreamActivity activity;

  /// Called when stream activity or cache usage changes.
  final void Function()? onStreamChange;

  /// Writes a line to the Companion's log (5.3 R9): why a song held
  /// elsewhere was or wasn't streamed.
  final void Function(String line)? log;

  /// Reports each song streamed here from another device (5.3): which
  /// copy, over which route, the first part's time, slow parts, failures.
  final StreamWatch? watch;

  /// How the phone is reached now, in the log's words ("remote, relayed ·
  /// 180 ms", "home Wi-Fi", "cable").
  final String Function()? phoneRoute;

  String get _deviceName => _myName?.call() ?? _home.deviceName;

  /// Calls a method on the live phone, which stops once `cancel` completes.
  final Future<RpcResult> Function(
    String method,
    Map<String, Object?> params,
    Duration timeout, {
    Future<void>? cancel,
  })?
  askPhone;

  /// Whether the phone is there to stream from.
  final bool Function()? phoneLive;

  /// Whether the phone is reached over the remote link (a relay, mobile
  /// data): slow and maybe costly, so little is fetched ahead.
  final bool Function()? phoneRemote;

  /// Whether it is reached over the remote link with no relay between.
  final bool Function()? phoneDirect;

  /// Whether the phone stops answering soon after its screen locks (an
  /// iPhone): only then are its songs copied ahead ([keepAhead]). An
  /// Android phone keeps serving while locked, so its songs just stream.
  /// Null: copied ahead.
  final bool Function()? phoneSleeps;

  /// The highest quality streamed from the phone (5.3 stream quality):
  /// null for originals, the chosen tier on a metered path, a smaller one
  /// when only the relay is left. Above it, a copy on a computer comes
  /// first, else the phone's converted ([phoneMakes]), else its
  /// smallest.
  final FormatProfile? Function()? phoneCap;

  /// The quality picked in the page's player (5.3), null for none.
  final FormatProfile? Function()? picked;

  /// The smaller copy the phone sends (5.3): Opus while it is being made
  /// (its `file.range` version 3), an iPhone or an older app AAC made whole
  /// first (version 2). Null: only its files as they are.
  final FormatProfile? Function()? phoneMakes;

  /// A song the page's player hears streams converted ([StreamPlan.variant])
  /// from the device holding it (5.3: the relay notice).
  final void Function(StreamPlan plan)? onConverted;

  /// Stream from first (5.3 R10): the device asked first, or null for
  /// the best copy.
  final String? Function()? prefer;

  /// The phone's name, for "only on the Pixel".
  final String? Function()? phoneName;

  /// Takes what the phone staged for an RPC answer (and forgets it).
  final RpcBlob? Function(String handle)? takeBlob;

  /// The other computers in the household, to stream from (5.0 D2.6).
  /// `background`: for a fill, not for a song being heard.
  final List<StreamDevice> Function({bool background})? computers;

  /// Wakes a sleeping phone and waits for it (5.1 N3); whether it came.
  final Future<bool> Function(String why)? wakePhone;

  /// When only the sleeping phone has [all]'s song (no copy here, on a
  /// computer reached now, or [pin]ned elsewhere), wake it first.
  Future<void> _wakeIfOnlyOnPhone(
    String ref,
    List<SongCopy> all,
    SongCopy? pin,
  ) async {
    final wake = wakePhone;
    if (wake == null || (phoneLive?.call() ?? false)) return;
    if (pin != null && pin.locationKind != 'phone') return;
    if (!all.any((c) => c.locationKind == 'phone' && !c.here)) return;
    if (all.any((c) => c.here && present(c))) return;
    final reached = {
      for (final d in computers?.call() ?? const <StreamDevice>[])
        if (d.connected) d.uid,
    };
    if (all.any((c) => !c.here && reached.contains(c.device))) return;
    _stages[ref] = StreamStatus(
      stage: StreamStage.waking,
      from: phoneName?.call() ?? 'the phone',
    );
    await wake('a song only on the phone');
  }

  /// Any part of one of the phone's files (5.0 D2.4: its `file.range`),
  /// named by hash [sha] or location id [loc] and [path]: at most
  /// [maxRangeBytes] from [start]. Throws [StreamFailed] with the phone's
  /// reason when it says no, [StateError] when it may send it if asked
  /// again, [StreamDropped] once [drop] completes.
  Future<({List<int> bytes, int total, String? sha})> phoneRange({
    String? sha,
    String? loc,
    String? path,
    required int start,
    required int length,
    Map<String, Object?>? keep,
    bool background = false,
    String? as,
    Future<void>? drop,
  }) async {
    final ask = askPhone, take = takeBlob;
    if (ask == null || take == null) {
      throw StateError('The phone isn\'t connected');
    }
    var dropped = false;
    unawaited(drop?.then((_) => dropped = true));
    final r = await ask(
      'file.range',
      {
        'sha': ?sha,
        'loc': ?loc,
        'path': ?path,
        'start': start,
        'length': length,
        // Fetched whole for the page's queue (keepAhead): the phone holds on
        // with its screen off while these come.
        'keep': ?keep,
        // 5.3 H3: a fill, not a song being heard: the phone sends it only on
        // Wi-Fi or the cable, whatever its Stream songs setting says.
        if (background) 'bg': true,
        // 5.3: the part of the phone's smaller copy.
        'as': ?as,
      },
      Duration(
        seconds: switch (variantFormat(as)) {
          // An AAC copy is made whole before its first part.
          FormatProfile.aac256 when start == 0 => 120,
          // A song being heard, as it is: later than this it is asked for
          // again, smaller, as the phone does. One that may be asleep gets
          // longer.
          null when !background && !(phoneSleeps?.call() ?? false) => 20,
          _ => 30,
        },
      ),
      cancel: drop,
    );
    final d = r.data;
    if (dropped) throw const StreamDropped();
    // Linked, and it didn't come in time (5.3): asked again, smaller. A
    // phone that stops when it locks may just be asleep.
    if (r.code == 'timeout' && !(phoneSleeps?.call() ?? false)) {
      throw PartTimedOut(r.error ?? 'The phone did not answer');
    }
    if (!r.ok || d is! Map) {
      final why = r.error ?? 'The phone couldn\'t send it';
      // Its own "no", which asking again wouldn't change: it has no such
      // file, or can't convert this one (the original plays instead).
      if (const {'not_found', 'bad_args'}.contains(r.code) ||
          (r.code == 'unavailable' && as != null && start == 0)) {
        throw StreamFailed(why);
      }
      throw StateError(why);
    }
    // 5.3: the phone's Stream songs setting said no (on mobile data, not
    // Always). Final: not tried again.
    if (d['refused'] == true) {
      throw StreamRefused('${d['message'] ?? 'The phone said no'}');
    }
    final blob = take('${d['handle']}');
    if (blob == null) throw StateError('The phone\'s answer went missing');
    return (
      bytes: blob.bytes,
      total: (d['total'] as num).toInt(),
      sha: d['sha'] as String?,
    );
  }

  Catalogue get _cat => _home.catalogue;

  Directory get cacheDir => Directory('${_home.root.path}/cache/play');

  /// Converted and streamed copies kept: about 30 MB each.
  static const maxCached = 60;

  /// The song behind a page reference, or null.
  int? songOf(String ref) {
    if (ref.startsWith('song:')) {
      final key = ref.substring(5);
      final id = int.tryParse(key);
      // The phone's streamed songs are `song:<uid>` (D2.9 hands them here).
      if (id == null) return key.isEmpty ? null : _cat.songIdByUid(key);
      return _cat.song(id) != null ? id : null;
    }
    final r = _cat.db.select(
      'SELECT f.song_id FROM files f JOIN locations l ON l.id = f.location_id '
      "WHERE l.kind = 'phone' AND f.path = ? LIMIT 1",
      [ref],
    );
    return r.isEmpty ? null : r.first['song_id'] as int;
  }

  /// This computer's id in the catalogue.
  String get _me => _home.sync.deviceUid;

  /// Whether one of this computer's copies is on disk now.
  static bool present(SongCopy c) {
    final root = c.root;
    if (root == null || c.locationKind == 'phone') return false;
    final p = safePathAt(root, c.path);
    return p != null && File(p).existsSync();
  }

  /// The copy of a file of this computer on its own disk, for while the
  /// drive with the music is away (5.3).
  ({File file, FormatProfile? as})? Function(SongCopy c)? quick;

  /// How the first of this computer's own files among [all] with a quick
  /// copy plays: the file it stands for, and what it is itself.
  ({SongCopy of, String format, bool lossless, String label})? _quickOf(
    Iterable<SongCopy> all,
  ) {
    for (final c in all) {
      if (!c.here || c.root == null) continue;
      if (quick?.call(c) case final q?) {
        return switch (q.as) {
          null => (
            of: c,
            format: c.format,
            lossless: c.lossless,
            label: c.label,
          ),
          final made => (
            of: c,
            format: made.codec!.toLowerCase(),
            lossless: false,
            label: made.transferLabel,
          ),
        };
      }
    }
    return null;
  }

  /// The computers whose music drive is away.
  final smaller = SmallerFor();

  /// This computer's copies of [songId] that are there now, best first
  /// (5.0 D2.3: core's [copiesOf] and [qualityRank]).
  List<SongCopy> copies(int songId) => [
    for (final c in copiesOf(_cat, songId, here: _me))
      if (c.here && present(c)) c,
  ];

  /// Where each reference plays from on this computer. [can] is what the
  /// browser decodes (`flac`, `aac`, `alac`, `mp3`, …). The copy is core's
  /// [pickCopy] among this computer's own (best quality; a format the
  /// browser can't decode is converted when ffmpeg is there, so then any
  /// copy will do).
  List<Map<String, Object?>> resolve(List<String> refs, Set<String> can) {
    final out = <Map<String, Object?>>[];
    for (final ref in refs) {
      final sid = songOf(ref);
      final song = sid == null ? null : _cat.song(sid);
      final item = <String, Object?>{
        'ref': ref,
        'song': sid,
        if (song != null) ...{
          'uid': song['uid'],
          'title': song['title'],
          'artist': song['artist'],
          'album': song['album'],
          'dur': song['duration'],
        },
      };
      final all = sid == null
          ? const <SongCopy>[]
          : copiesOf(_cat, sid, here: _me);
      final pick = pickCopy(
        all,
        can: ffmpeg == null ? can : null,
        present: present,
      );
      final mine = [
        for (final c in all)
          if (c.here && present(c)) c,
      ];
      if (pick.copy case final f?) {
        final fmt = f.format;
        final direct = can.contains(fmt);
        item.addAll({
          'from': 'mac',
          'file': f.fileId,
          'location': f.location,
          'loc': f.locationUid,
          'path': f.path,
          'format': fmt,
          'lossless': f.lossless,
          'label': f.label,
          'dur': f.duration ?? item['dur'],
          'url': '/api/play/file?id=${f.fileId}${direct ? '' : '&as=flac'}',
        });
      } else if (mine.isNotEmpty) {
        final fmt = mine.first.format;
        item.addAll({
          'from': 'mac',
          'file': mine.first.fileId,
          'location': mine.first.location,
          'format': fmt,
          'why':
              'This browser can\'t play ${fmt.toUpperCase()}, '
              'and converting it needs ffmpeg '
              '(${HostOs.current.installHint('ffmpeg')})',
        });
      } else if (_quickOf(all) case final q?
          when ffmpeg != null || can.contains(q.format)) {
        final direct = can.contains(q.format);
        item.addAll({
          'from': 'mac',
          'file': q.of.fileId,
          'location': q.of.location,
          'loc': q.of.locationUid,
          'path': q.of.path,
          'format': q.format,
          'lossless': q.lossless,
          'label': q.label,
          'dur': q.of.duration ?? item['dur'],
          'url': '/api/play/file?id=${q.of.fileId}${direct ? '' : '&as=flac'}',
        });
      } else if (_wholeHere(all) case final c?) {
        // Kept whole here already: plays without its device.
        item.addAll({
          'from': c.locationKind == 'phone' ? 'phone' : 'computer',
          'device': c.deviceName,
          'loc': c.locationUid,
          'path': c.path,
          'format': c.format,
          'lossless': c.lossless,
          'label': c.label,
          'dur': c.duration ?? item['dur'],
          'stream': true,
          'kept': true,
        });
      } else if (sid != null) {
        try {
          final plan = _plan(all, can);
          final c = plan.copy!;
          item.addAll({
            'from': c.locationKind == 'phone' ? 'phone' : 'computer',
            'device': c.deviceName,
            'loc': c.locationUid,
            'path': c.path,
            'format': c.format,
            'lossless': c.lossless,
            'label': c.label,
            'dur': c.duration ?? item['dur'],
            'stream': true,
          });
        } on StreamFailed catch (e) {
          item['why'] = e.message;
        }
      } else {
        item['why'] = 'No copy of it is here now';
      }
      out.add(item);
    }
    _logRefused(out);
    return out;
  }

  /// One line for the songs [resolve] couldn't offer (5.3 R9).
  void _logRefused(List<Map<String, Object?>> items) {
    final l = log;
    if (l == null) return;
    final bad = [
      for (final i in items)
        if (i['why'] != null && i['url'] == null && i['stream'] != true) i,
    ];
    if (bad.isEmpty) return;
    final first = bad.first;
    final what = bad.length == 1
        ? '"${first['title'] ?? first['ref']}"'
        : '${bad.length} songs (first "${first['title'] ?? first['ref']}")';
    l('Can\'t play $what here: ${first['why']}');
  }

  /// A song heard on this Mac: a listen when 30 s or half of it played
  /// (as the phone counts), else an early skip. Returns the event, or null
  /// when there's no such song.
  String? played(
    String ref, {
    required double seconds,
    double? dur,
    String? source,
  }) {
    final sid = songOf(ref);
    if (sid == null || seconds <= 0) return null;
    final listen =
        seconds >= 30 || (dur != null && dur > 0 && seconds >= dur / 2);
    final event = listen ? 'completed' : 'skipped_early';
    _cat.recordPlay(
      sid,
      at: Catalogue.now(),
      event: event,
      seconds: seconds,
      source: source,
      device: 'mac',
    );
    return event;
  }

  // ── Streaming from other devices (5.0 D2.6) ──

  /// Parts of files held elsewhere, as they were streamed.
  late final StreamCache streamCache = StreamCache(
    Directory('${_home.root.path}/cache/stream'),
  );

  /// How much the stream cache keeps: the longest unplayed go first.
  int streamLimit = 5 << 30;

  /// The songs streamed lately, by cache key: their parts are fetched as
  /// the page's player asks for them.
  final _streams = <String, SongStream>{};
  final _opening = <String, Future<SongStream>>{};

  /// How many streams stay open: the one playing, the next, and a few
  /// before.
  static const openStreams = 4;

  /// Bytes fetched from other devices since the start.
  int streamed = 0;

  /// The devices a copy can be streamed from now: the other computers,
  /// and the phone while it is linked. The phone decides by its own Stream
  /// songs setting (5.3 H0): it answers or refuses, it never asks.
  List<StreamDevice> _devices(List<SongCopy> all, {bool background = false}) {
    final out = [...?computers?.call(background: background)];
    if (askPhone != null && (phoneLive?.call() ?? false)) {
      // The link says only the phone's name: each phone's copies are asked
      // of the phone linked now (one phone a computer, as today).
      final phones = {
        for (final c in all)
          if (c.locationKind == 'phone' && !c.here) c.device,
      };
      _phones.addAll(phones);
      final makes = phoneMakes?.call();
      for (final uid in phones) {
        out.add(
          StreamDevice(
            uid: uid,
            name: phoneName?.call() ?? 'the phone',
            connected: true,
            direct: phoneDirect?.call() ?? false,
            // Limited: a copy at the cap elsewhere first, else the
            // smallest (5.3 R4, R8, stream quality).
            cap: phoneCap?.call(),
            fetch: (c, start, length) =>
                _phoneOrUpload(c, start, length, background: background),
            // For the song being heard only: a fill is on Wi-Fi or the
            // cable, and this computer converts what it keeps itself.
            optimised: makes ?? StreamQuality.optimised,
            sends: makes,
            fetchConverted: !background && makes != null
                ? (c, start, length, as) async {
                    final r = await _droppable(
                      streamKey(c),
                      (drop) => phoneRange(
                        sha: c.sha,
                        loc: c.locationUid,
                        path: c.path,
                        start: start,
                        length: length,
                        as: as,
                        drop: drop,
                      ),
                    );
                    return (bytes: _bytes(r.bytes), total: r.total);
                  }
                : null,
          ),
        );
      }
    }
    return background ? out : smaller.of(out);
  }

  // ── Songs skipped before they came ──

  /// The parts on their way from the phone for the page's player, by the
  /// copy's cache key: completing one calls it off.
  final _coming = <String, Set<Completer<void>>>{};

  /// The songs [prepare] works on now, by reference.
  final _preparing = <String, Set<Completer<void>>>{};

  static Future<T> _tracked<T>(
    Map<String, Set<Completer<void>>> among,
    String key,
    Future<T> Function(Completer<void> drop) work,
  ) async {
    final drop = Completer<void>();
    final all = among.putIfAbsent(key, () => {})..add(drop);
    try {
      return await work(drop);
    } finally {
      all.remove(drop);
      if (all.isEmpty && identical(among[key], all)) among.remove(key);
    }
  }

  Future<T> _droppable<T>(
    String key,
    Future<T> Function(Future<void> drop) fetch,
  ) => _tracked(_coming, key, (drop) => fetch(drop.future));

  static void _callOff(Set<Completer<void>>? all) {
    for (final d in [...?all]) {
      if (!d.isCompleted) d.complete();
    }
  }

  /// The page's player went on without [refs]: what is still coming for them
  /// is called off, on the phone too. On a slow link they held back the song
  /// now wanted, and the phone converted each before the next one. What
  /// already came stays in the cache; the copying ahead is left alone.
  void drop(List<String> refs) {
    for (final ref in refs) {
      _callOff(_preparing[ref]);
      final sid = songOf(ref);
      if (sid == null) continue;
      for (final c in copiesOf(_cat, sid, here: _me)) {
        if (c.here) continue;
        final key = streamKey(c);
        for (final MapEntry(key: k, value: st) in _streams.entries) {
          if (k == key || k.startsWith('$key.')) st.halt();
        }
        if (!_keepInfo.containsKey(key)) _callOff(_coming[key]);
      }
    }
  }

  /// Phones streamed from since the start, by uid.
  final _phones = <String>{};

  /// Song parts come from the phone too slowly to play (5.3).
  bool get phoneWeak => _phones.any((uid) => LinkPace.of(uid).weak);

  // A pull may already be waiting for a sleeping phone when iOS delivers
  // the same range. Unblock that reader without waiting for the RPC timeout.
  final _readers = <void Function(String, CacheEntry)>{};

  Future<({Uint8List bytes, int total})> _phoneOrUpload(
    SongCopy c,
    int start,
    int length, {
    bool background = false,
  }) async {
    final key = streamKey(c);
    final pushed = Completer<({Uint8List bytes, int total})>();
    void ready(String changed, CacheEntry entry) {
      if (key != changed || pushed.isCompleted || start >= entry.total) return;
      final end = (start + length).clamp(start, entry.total);
      if ((entry.heldUntil(start) ?? 0) < end) return;
      pushed.complete(
        entry.read(start, end).then((b) => (bytes: b, total: entry.total)),
      );
    }

    _readers.add(ready);
    try {
      Future<({List<int> bytes, int total, String? sha})> ask([
        Future<void>? drop,
      ]) => phoneRange(
        sha: c.sha,
        loc: c.locationUid,
        path: c.path,
        start: start,
        length: length,
        keep: _keepInfo[key],
        background: background,
        drop: drop,
      );
      // A fill's part is nobody's to skip.
      final pull = background ? ask() : _droppable(key, ask);
      return await Future.any([
        pushed.future,
        pull.then((r) => (bytes: _bytes(r.bytes), total: r.total)),
      ]);
    } finally {
      _readers.remove(ready);
    }
  }

  static Uint8List _bytes(List<int> b) =>
      b is Uint8List ? b : Uint8List.fromList(b);

  StreamPlan _plan(
    List<SongCopy> all,
    Set<String> can, {
    SongCopy? pin,
    bool original = false,
  }) => planStream(
    [
      for (final c in all)
        if (!c.here) c,
    ],
    devices: _devices(all),
    exists: (_) => false,
    can: ffmpeg == null ? can : null,
    pin: pin,
    original: original,
    prefer: prefer?.call(),
  );

  /// The copies of [ref] the page's quality button offers (5.0 D2.7):
  /// this computer's own that are there, and those on devices it reaches
  /// now, best first; the rest greyed with why. [loc] and [path] name the
  /// copy playing, which is ticked.
  List<CopyChoice> choices(
    String ref,
    Set<String> can, {
    String? loc,
    String? path,
    String here = 'This computer',
  }) {
    final sid = songOf(ref);
    if (sid == null) return const [];
    final all = copiesOf(_cat, sid, here: _me);
    final devs = _devices(all);
    final pick = pickCopy(
      all,
      reachable: {
        for (final d in devs)
          if (d.connected) d.uid,
      },
      can: ffmpeg == null ? can : null,
      present: present,
    );
    return copyChoices(
      pick,
      playing: _named(all, loc, path),
      here: here,
      // 5.3 R8: the route, when it limits what streams.
      routes: {
        for (final d in devs)
          if (d.cap case final c? when d.connected)
            d.uid: 'as ${StreamQuality.words(c)}',
      },
    );
  }

  static SongCopy? _named(List<SongCopy> all, String? loc, String? path) {
    if (loc == null || path == null) return null;
    for (final c in all) {
      if (c.locationUid == loc && c.path == path) return c;
    }
    return null;
  }

  /// Opens the stream of [ref] (the copy [resolve] chose) and answers
  /// where the page's player gets it (`{url}`) or `{error}`. A format the browser can't decode ([can]) is fetched whole
  /// and converted.
  Future<Map<String, Object?>> prepare(
    String ref, {
    Set<String> can = const {},
    String? loc,
    String? path,
  }) async {
    final sw = Stopwatch()..start();
    final r = await _tracked(
      _preparing,
      ref,
      (drop) => _prepare(ref, can: can, loc: loc, path: path, drop: drop),
    ).whenComplete(() => _stages.remove(ref));
    if (r['dropped'] != true) _logPrepared(ref, r, sw.elapsedMilliseconds);
    return r;
  }

  /// What [prepare] answered, in the log (5.3 R9): files of this computer's
  /// own aren't worth a line.
  void _logPrepared(String ref, Map<String, Object?> r, int ms) {
    final l = log;
    if (l == null || r['from'] == 'mac') return;
    final sid = songOf(ref);
    final t = (sid == null ? null : _cat.song(sid)?['title']) ?? ref;
    final from = r['from'] ?? r['device'];
    if (r['error'] != null) {
      l(
        'Couldn\'t stream "$t"${from == null ? '' : ' from $from'}: ${r['error']}',
      );
    } else if (r['url'] != null) {
      final label = r['label'] == null ? '' : ' (${r['label']})';
      l('Streaming "$t" from ${from ?? 'cache'}$label, ready in $ms ms');
    }
  }

  static const _dropped = {'error': 'Skipped', 'dropped': true};

  // ── What the page's player says of a streamed song (5.3) ──

  /// The songs being opened, by reference, and what each waits for.
  final _stages = <String, StreamStatus>{};

  /// The stream each song was last opened as, by reference.
  final _openedAs = <String, StreamPlan>{};

  void _opens(String ref, StreamPlan plan) {
    _openedAs
      ..remove(ref)
      ..[ref] = plan;
    if (_openedAs.length > 50) _openedAs.remove(_openedAs.keys.first);
    _stages[ref] = StreamStatus(
      stage: plan.variant == null
          ? StreamStage.starting
          : StreamStage.converting,
      from: plan.sources.firstOrNull?.name ?? plan.copy!.deviceName,
      original: plan.variant == null,
      file: plan.copy?.label,
      into: plan.variant == null ? null : plan.label,
    );
  }

  /// The first part of [copy] is on the way, [got] of [of] bytes here, for
  /// the songs being opened from it: a smaller copy is made then.
  void arrives(SongCopy copy, int got, int of) {
    final key = streamKey(copy);
    for (final ref in _stages.keys.toList()) {
      final from = _openedAs[ref]?.copy;
      if (from != null && streamKey(from) == key) {
        _stages[ref] = _stages[ref]!.arriving(got, of);
      }
    }
  }

  /// How the song [ref] does as the page's player streams it: [at] seconds
  /// in, [waiting] when it stands still. Null: it isn't streamed.
  StreamStatus? status(String ref, {double at = 0, bool waiting = false}) {
    if (_stages[ref] case final s?) return s;
    final plan = _openedAs[ref];
    final st = plan == null ? null : _streams[plan.key];
    return st == null
        ? null
        : StreamStatus.playing(
            st,
            position: at,
            waiting: waiting,
            original: plan!.variant == null,
            file: plan.copy?.label,
          );
  }

  /// The phone's best copy of the song [ref], for the quality menu.
  SongCopy? phoneCopy(String ref) {
    final sid = songOf(ref);
    if (sid == null) return null;
    return copiesOf(
      _cat,
      sid,
      here: _me,
    ).where((c) => !c.here && c.locationKind == 'phone').firstOrNull;
  }

  /// Whether the quality picked in the page's player makes a smaller copy of
  /// the song, which a device can send now.
  bool _smallerPicked(List<SongCopy> all, Set<String> can) {
    if (!(picked?.call()?.transcodes ?? false)) return false;
    try {
      return _plan(all, can).variant != null;
    } on StreamFailed {
      return false;
    }
  }

  Future<Map<String, Object?>> _prepare(
    String ref, {
    required Set<String> can,
    required Completer<void> drop,
    String? loc,
    String? path,
  }) async {
    final sid = songOf(ref);
    if (sid == null) return {'error': 'No such song'};
    final all = copiesOf(_cat, sid, here: _me);
    // A copy chosen on the quality button (5.0 D2.7): one of this
    // computer's own plays from its file; another device's is streamed.
    final pin = _named(all, loc, path);
    if (loc != null && pin == null) return {'error': 'That copy is gone'};
    if (pin != null && pin.here) {
      final q = present(pin) ? null : _quickOf([pin]);
      if (q == null && !present(pin)) {
        return {'error': 'The file isn\'t there now'};
      }
      final fmt = q?.format ?? pin.format,
          direct = can.isEmpty || can.contains(fmt);
      if (!direct && ffmpeg == null) {
        return {'error': 'This browser can\'t play ${fmt.toUpperCase()}'};
      }
      return {
        'url': '/api/play/file?id=${pin.fileId}${direct ? '' : '&as=flac'}',
        'from': 'mac',
        ..._about(pin),
        if (q != null) ...{
          'format': q.format,
          'lossless': q.lossless,
          'label': q.label,
        },
      };
    }
    // A copy kept whole here plays from the cache, whether or not its
    // device is still reachable (the phone locked after a handover).
    // Not over a smaller copy picked in the player: a pick that changes
    // nothing looks broken.
    final kept = pin != null
        ? (_isWhole(pin) ? pin : null)
        : _smallerPicked(all, can)
        ? null
        : _wholeHere(all);
    if (kept != null) {
      final key = streamKey(kept);
      final e = await streamCache.find(key);
      if (e != null && e.done) {
        unawaited(e.touch().catchError((_) {}));
        final fmt = kept.format;
        if (can.isNotEmpty && !can.contains(fmt)) {
          final f = await convert(e.data.path, 'stream-$key');
          if (f == null) {
            return {'error': 'This browser can\'t play ${fmt.toUpperCase()}'};
          }
          return {
            'url': '/api/play/cached?k=${f.uri.pathSegments.last}',
            ..._about(kept),
          };
        }
        return {
          'url': '/api/play/stream?k=$key',
          'from': kept.deviceName,
          ..._about(kept),
        };
      }
    }
    await _wakeIfOnlyOnPhone(ref, all, pin);
    if (drop.isCompleted) return _dropped;
    StreamPlan plan;
    try {
      plan = _plan(all, can, pin: pin);
    } on StreamFailed catch (e) {
      return {'error': e.message};
    }
    final songRow = _cat.song(sid);
    final rawTitle = (songRow?['title'] as String?)?.trim();
    final title = (rawTitle != null && rawTitle.isNotEmpty)
        ? rawTitle
        : plan.copy!.path.split(RegExp(r'[/\\]')).last;
    final artist = songRow?['artist'] as String?;
    Future<SongStream> open(StreamPlan plan) => anew(
      () => _opening[plan.key] ??= _open(
        plan.key,
        plan.copy!,
        plan.sources,
        title: title,
        artist: artist,
        plan: plan,
      ),
      // Skipped, then wanted again before that was through.
      again: (e) => e is StreamDropped && !drop.isCompleted,
    );

    // [refused]: the phone's own setting said no, as it would for the next.
    Map<String, Object?> failed(Object e) => e is StreamDropped
        ? _dropped
        : {'error': '$e', if (StreamRefused.by(e)) 'refused': true};
    SongStream st;
    final away = smaller.noted;
    try {
      _opens(ref, plan);
      try {
        st = await open(plan);
      } catch (e) {
        // The drive with the file is away: the smaller copy of it plays, or
        // another device's, whichever was asked for (5.3).
        if (smaller.noted == away || e is StreamDropped) rethrow;
        plan = _plan(all, can);
        _opens(ref, plan);
        st = await open(plan);
      }
      if (plan.variant != null) onConverted?.call(plan);
    } catch (e) {
      if (plan.variant == null || StreamNotNow.by(e)) return failed(e);
      // The holder couldn't convert it now (the phone's battery is low):
      // the file as it is (5.3).
      log?.call('Converted stream failed, playing the original: $e');
      try {
        plan = _plan(all, can, pin: pin, original: true);
        _opens(ref, plan);
        st = await open(plan);
      } catch (e) {
        return failed(e);
      }
    }
    final c = plan.copy!, key = plan.key;
    // A converted copy has its own format, whatever the file was (5.3).
    final as = variantFormat(plan.variant);
    final fmt = as?.codec?.toLowerCase() ?? c.format;
    if (can.isNotEmpty && !can.contains(fmt)) {
      try {
        await st.fill();
      } catch (e) {
        return {'error': '$e'};
      }
      final f = await convert(st.entry!.data.path, 'stream-$key');
      if (f == null) {
        return {'error': 'This browser can\'t play ${fmt.toUpperCase()}'};
      }
      return {
        'url': '/api/play/cached?k=${f.uri.pathSegments.last}',
        ..._about(c),
      };
    }
    return {
      'url': '/api/play/stream?k=$key',
      'from': st.from?.name,
      ..._about(c),
      // What crosses is the converted copy, not the file (5.3).
      if (as != null) ...{
        'format': fmt,
        'lossless': !as.isLossy,
        'label': plan.label,
        if (plan.optimised) 'optimised': true,
      },
    };
  }

  // ── Keep on this computer from the cache (5.0 D2.8) ──

  /// Whether a copy of song [uid] held elsewhere is whole in the stream
  /// cache.
  bool cachedSong(String uid) {
    final sid = _cat.songIdByUid(uid);
    if (sid == null) return false;
    return _wholeHere(copiesOf(_cat, sid, here: _me)) != null;
  }

  /// 5.3 H3: streams song [uid] whole into the cache from a device that
  /// holds it (the phone or another computer), for the fill, which then
  /// keeps it ([keepCached]). In the background: it gives way to the
  /// page's player, and the phone sends it only on Wi-Fi or the cable.
  /// True when it is whole in the cache; throws [StreamFailed] with why
  /// not. [again]: a better copy than the one kept here (a quality
  /// upgrade), so a file here does not end it.
  ///
  /// [target] is the format it is kept in: a holder that converts (another
  /// computer) sends it converted, so fewer bytes cross; else the original
  /// comes and [keepCached] converts it here.
  Future<bool> fillSong(
    String uid, {
    bool again = false,
    FormatProfile target = FormatProfile.original,
  }) async {
    final sid = _cat.songIdByUid(uid);
    if (sid == null) return false;
    final all = copiesOf(_cat, sid, here: _me);
    if (!again) {
      if (all.any((c) => c.here && present(c))) return false;
      if (_wholeHere(all) != null || _wholeVariant(all, target) != null) {
        return true;
      }
    }
    final devices = _devices(all, background: true);
    final plan = planFill(all, devices: devices, target: target);
    try {
      return await _fillWith(sid, plan);
    } on StreamFailed catch (e) {
      if (plan.variant == null || StreamNotNow.by(e)) rethrow;
      // The holder couldn't convert it: the original comes, and is
      // converted here as it is kept.
      return _fillWith(sid, planFill(all, devices: devices));
    }
  }

  Future<bool> _fillWith(int sid, StreamPlan plan) async {
    final c = plan.copy!;
    final key = plan.key;
    final song = _cat.song(sid);
    final st = await (_opening[key] ??= _open(
      key,
      c,
      plan.sources,
      title: '${song?['title'] ?? c.path.split('/').last}',
      artist: song?['artist'] as String?,
      why: 'fill',
      plan: plan,
    ));
    // The song being heard comes first: the fill stops while the page's
    // player waits on the link and carries on after.
    while (true) {
      while (_playerWaiting) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      if (await st.fill(stop: () => _playerWaiting)) return true;
      if (!_playerWaiting) return _isWholeKey(key);
    }
  }

  /// Streams the very bytes [sha] of song [uid] into the file [dest], from
  /// a device that holds them (a damaged file here is put right with them).
  /// Null when none does, or they didn't come whole. Throws as [fillSong].
  Future<File?> fetchExact(String uid, String sha, String dest) async {
    final sid = _cat.songIdByUid(uid);
    if (sid == null) return null;
    final all = [
      for (final c in copiesOf(_cat, sid, here: _me))
        if (!c.here && c.sha == sha) c,
    ];
    if (all.isEmpty) return null;
    final plan = planFill(all, devices: _devices(all, background: true));
    if (!await _fillWith(sid, plan)) return null;
    return streamCache.take(plan.key, dest);
  }

  // The phone may fill only its own known copy. Keep the player's existing
  // cache key, quota, range locks and hash verification.
  SongCopy? backgroundCopy(String path, String uid, int size) {
    final sid = songOf(path);
    if (sid == null || uid.isEmpty) return null;
    final all = copiesOf(_cat, sid, here: _me);
    if (all.any((c) => c.here && present(c)) || _wholeHere(all) != null)
      return null;
    return all
        .where(
          (c) =>
              !c.here &&
              c.device == uid &&
              c.locationKind == 'phone' &&
              c.path == path &&
              (c.sha == null ||
                  c.sha!.isEmpty ||
                  RegExp(r'^[a-f0-9]{64}$').hasMatch(c.sha!)) &&
              (c.size == null || c.size == size),
        )
        .firstOrNull;
  }

  Future<bool> acceptBackgroundCopy(
    SongCopy copy,
    int size,
    Stream<List<int>> body,
    bool Function() allowed,
  ) async {
    final key = streamKey(copy);
    final entry = await streamCache.open(
      key,
      total: size,
      sha: copy.sha,
      ext: _ext(copy.path),
    );
    var offset = 0;
    await for (final bytes in body) {
      if (!allowed()) return false;
      await entry.write(offset, bytes);
      _uploadBytes += bytes.length;
      _lastUpload = DateTime.now().toUtc();
      offset += bytes.length;
      if (offset < size) {
        for (final reader in _readers) {
          reader(key, entry);
        }
      }
    }
    if (!allowed() || offset != size || !await entry.finish()) return false;
    _uploadCompletions++;
    for (final reader in _readers) {
      reader(key, entry);
    }
    if (!_keeping && _keepRefs.contains(copy.path)) {
      keepAhead(_keepRefs);
    }
    onStreamChange?.call();
    unawaited(streamCache.trim(streamLimit).catchError((_) => 0));
    return true;
  }

  /// Whether copy [c], held elsewhere, is whole in the stream cache.
  bool _isWhole(SongCopy c) => !c.here && _isWholeKey(streamKey(c));

  bool _isWholeKey(String key) {
    final f = File('${streamCache.dir.path}/$key.json');
    try {
      return f.existsSync() && jsonDecode(f.readAsStringSync())['done'] == true;
    } catch (_) {
      return false;
    }
  }

  /// The first of [all] held elsewhere whose copy converted to [f] (5.3
  /// H3: a fill at a smaller quality) is whole in the stream cache.
  SongCopy? _wholeVariant(List<SongCopy> all, FormatProfile f) {
    if (!f.transcodes) return null;
    for (final c in all) {
      if (!c.here && _isWholeKey(fillKey(c, f))) return c;
    }
    return null;
  }

  /// The first of [all] held elsewhere and whole in the stream cache.
  SongCopy? _wholeHere(List<SongCopy> all) {
    for (final c in all) {
      if (_isWhole(c)) return c;
    }
    return null;
  }

  // ── Kept ahead: the queue's phone songs, whole, while it answers ──
  //
  // The page's player streams a song only the phone holds part by part,
  // as it plays. An iPhone stops answering soon after its screen locks, so
  // a queue handed over from it would stop at the first part not fetched.
  // [keepAhead] fetches the queue's songs that only the phone holds whole
  // into the stream cache, the one playing first, while the phone is
  // there; [prepare] and [resolve] then play them from the cache whether
  // or not the phone still answers.

  /// The most songs kept ahead at once, and the most bytes.
  static const keepSongs = 40;
  static const keepBytes = 3 << 30;

  /// Over the remote link: the song playing and the next. A relay gives a
  /// few hundred KB/s; a whole queue copied through it starved the song
  /// being heard, and cost far more than the question said.
  static const keepSongsRemote = 2;

  /// A player fetching within this long has the link to itself.
  static const keepGivesWay = Duration(seconds: 2);

  bool get _playerWaiting {
    final now = DateTime.now();
    return _streams.values.any(
      (s) => s.demandAt != null && now.difference(s.demandAt!) < keepGivesWay,
    );
  }

  /// Waits until no player has fetched for [keepGivesWay]; false when
  /// [run] was replaced meanwhile.
  Future<bool> _playerQuiet(int run) async {
    while (_playerWaiting) {
      if (run != _keepRun) return false;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return run == _keepRun;
  }

  int _keepRun = 0;
  List<String> _keepRefs = const [];
  bool _keeping = false;

  /// Cache keys kept for the page's queue: never trimmed while it holds
  /// them.
  final _keptKeys = <String>{};

  /// The song a `file.range` call fetches for [keepAhead], by cache key:
  /// its place among the songs being fetched, so the phone knows the
  /// computer is copying (and can hold on while its screen is off).
  final _keepInfo = <String, Map<String, Object?>>{};

  /// What [keepAhead] does now, for the page and the phone: `{state:
  /// idle|copying|ready|waiting, songs, done, bytes, total,
  /// title?, why?}`. `songs` counts those only another device holds.
  Map<String, Object?> _keepStatus = const {'state': 'idle'};
  // Per process. Count authenticated upload traffic independently from
  // playback (which can advance on old bytes) and foreground range pulls.
  int _uploadBytes = 0, _uploadCompletions = 0;
  DateTime? _lastUpload;
  Map<String, Object?> get keepStatus => {
    ..._keepStatus,
    if (_lastUpload != null)
      'background': {
        'bytesReceived': _uploadBytes,
        'completed': _uploadCompletions,
        'lastReceivedUtc': _lastUpload!.toIso8601String(),
      },
  };

  /// Fetches [refs] (the page's queue from the song playing on) whole when
  /// only the phone holds them, in order, while it answers. The same list
  /// again carries on; a new one replaces it.
  void keepAhead(List<String> refs, {Set<String> can = const {}}) {
    // A phone that keeps answering while locked: nothing to copy, the
    // songs stream as they play (what is kept is let go).
    if (!(phoneSleeps?.call() ?? true)) refs = const [];
    refs = refs
        .take((phoneRemote?.call() ?? false) ? keepSongsRemote : keepSongs)
        .toList();
    final same =
        refs.length == _keepRefs.length &&
        [
          for (var i = 0; i < refs.length; i++) refs[i] == _keepRefs[i],
        ].every((x) => x);
    if (same && (_keeping || keepStatus['state'] == 'ready')) return;
    final run = ++_keepRun;
    _keepRefs = refs;
    unawaited(_keepLoop(run, refs, can));
  }

  /// Lets go of what [keepAhead] holds (the page stopped).
  void keepNone() => keepAhead(const []);

  void _keepSay(Map<String, Object?> s) {
    _keepStatus = s;
    onStreamChange?.call();
  }

  Future<void> _keepLoop(int run, List<String> refs, Set<String> can) async {
    _keeping = true;
    try {
      final need = <(SongCopy, List<SongCopy>, String)>[];
      final keys = <String>{};
      var total = 0;
      for (final ref in refs) {
        final sid = songOf(ref);
        if (sid == null) continue;
        final all = copiesOf(_cat, sid, here: _me);
        if (all.any((c) => c.here && present(c))) continue;
        final whole = _wholeHere(all);
        if (whole != null) {
          keys.add(streamKey(whole));
          continue;
        }
        final phone = [
          for (final c in all)
            if (!c.here && c.locationKind == 'phone') c,
        ];
        if (phone.isEmpty) continue;
        // The copy streaming would choose, else the phone's best.
        SongCopy c = phone.first;
        try {
          final p = _plan(all, can);
          if (p.copy != null && p.copy!.locationKind == 'phone') c = p.copy!;
        } on StreamFailed {
          // Not reachable now: still listed, so the status says so.
        }
        if (total + (c.size ?? 0) > keepBytes) break;
        total += c.size ?? 0;
        keys.add(streamKey(c));
        final song = _cat.song(sid);
        need.add((c, all, '${song?['title'] ?? c.path.split('/').last}'));
      }
      // What the queue holds stays; what it no longer holds may go.
      if (run != _keepRun) return;
      for (final k in _keptKeys.difference(keys)) {
        if (!_streams.containsKey(k)) streamCache.busy.remove(k);
      }
      _keptKeys
        ..clear()
        ..addAll(keys);
      streamCache.busy.addAll(keys);
      _keepInfo.clear();
      if (need.isEmpty) {
        _keepSay({
          'state': refs.isEmpty ? 'idle' : 'ready',
          'songs': 0,
          'done': 0,
          'bytes': 0,
          'total': 0,
        });
        return;
      }
      var done = 0, bytes = 0;
      Map<String, Object?> status(String state, [String? title, String? why]) =>
          {
            'state': state,
            'songs': need.length,
            'done': done,
            'bytes': bytes,
            'total': total,
            'title': ?title,
            'why': ?why,
          };
      for (var i = 0; i < need.length; i++) {
        if (run != _keepRun) return;
        final (c, all, title) = need[i];
        final key = streamKey(c);
        if (_isWhole(c)) {
          done++;
          bytes += c.size ?? 0;
          continue;
        }
        if (!(phoneLive?.call() ?? false)) {
          _keepSay(
            status('waiting', title, '${c.deviceName} isn\'t reachable'),
          );
          return;
        }
        _keepSay(status('copying', title));
        _keepInfo[key] = {'i': i, 'n': need.length};
        try {
          final plan = _plan(all, can, pin: c);
          final st = await (_opening[key] ??= _open(
            key,
            c,
            plan.sources,
            title: title,
            artist: _cat.song(c.songId)?['artist'] as String?,
          ));
          streamCache.busy.add(key);
          final before = st.fetched;
          // The song being heard comes first: copying stops while the
          // page's player waits on the link and carries on after.
          var whole = false;
          while (await _playerQuiet(run)) {
            whole = await st.fill(
              stop: () => run != _keepRun || _playerWaiting,
            );
            if (whole) break;
          }
          streamed += st.fetched - before;
          if (run != _keepRun) return;
          if (!whole) {
            _keepSay(status('waiting', title, st.lastError));
            return;
          }
          done++;
          bytes += st.total;
        } catch (e) {
          if (run != _keepRun) return;
          _keepSay(status('waiting', title, '$e'));
          return;
        } finally {
          _keepInfo.remove(key);
        }
      }
      _keepSay(status('ready'));
    } finally {
      if (run == _keepRun) _keeping = false;
    }
  }

  /// Moves song [uid]'s cached file into [dir] (the receive folder, its
  /// artist's and album's folders) and joins it to its song with the hash
  /// the cache checked, so it counts at once. [place] says which of this
  /// computer's locations a path is in. The new path, or null.
  Future<String?> keepCached(
    String uid,
    String dir,
    ({int id, String rel})? Function(String path) place, {
    FormatProfile format = FormatProfile.original,
    Ffmpeg? ffmpeg,
    void Function(String)? onNote,
  }) async {
    final sid = _cat.songIdByUid(uid);
    if (sid == null) return null;
    final all = copiesOf(_cat, sid, here: _me);
    // Sent converted to [format] by the computer holding it (5.3 H3): it
    // is kept as it came; the scan joins it to its song.
    if (_wholeVariant(all, format) case final c?) {
      await Directory(dir).create(recursive: true);
      final dest = freeNameFor(dir, convertedCopy(c, format));
      if (place(dest) == null) return null;
      final f = await streamCache.take(fillKey(c, format), dest);
      if (f != null) return f.path;
    }
    final hit = await cachedCopy(streamCache, all);
    if (hit == null) return null;
    await Directory(dir).create(recursive: true);
    final dest = freeNameFor(dir, hit.copy);
    if (format.transcodes) {
      final scratch = await Directory(dir).createTemp('.maian-kept-');
      try {
        final prepared = await prepareCopy(
          source: hit.file.path,
          sourceName: hit.copy.path,
          target: format,
          ffmpeg: ffmpeg,
          sending: false,
          encode: (profile) => ffmpeg!.convert(
            hit.file.path,
            profile,
            '${scratch.path}/audio.${profile.extension}',
          ),
        );
        if (prepared.note case final note?) onNote?.call(note);
        if (prepared.applied != FormatProfile.original) {
          final dot = dest.lastIndexOf('.');
          final stem = dot > dest.lastIndexOf('/')
              ? dest.substring(0, dot)
              : dest;
          final ext = prepared.applied.extension;
          var path = '$stem.$ext';
          for (
            var i = 2;
            FileSystemEntity.typeSync(path, followLinks: false) !=
                FileSystemEntityType.notFound;
            i++
          ) {
            path = '$stem ($i).$ext';
          }
          if (place(path) == null) return null;
          renameFileRetrying(File(prepared.path), path);
          return path;
        }
      } finally {
        await scratch.delete(recursive: true);
      }
    }
    final at = place(dest);
    if (at == null) return null;
    final id = await keepFromCache(
      _cat,
      streamCache,
      hit.copy,
      songUid: uid,
      locationId: at.id,
      rel: at.rel,
      dest: dest,
    );
    return id == null ? null : dest;
  }

  /// What the page's player says of the copy playing.
  static Map<String, Object?> _about(SongCopy c) => {
    'loc': c.locationUid,
    'path': c.path,
    'format': c.format,
    'lossless': c.lossless,
    'label': c.label,
    if (c.here) 'location': c.location else 'device': c.deviceName,
  };

  Future<SongStream> _open(
    String key,
    SongCopy c,
    List<RangeSource> sources, {
    required String title,
    String? artist,
    String? why,
    StreamPlan? plan,
  }) async {
    void onFetched(int bytes, int durMs, RangeSource from, int total) {
      watch?.part(key, bytes, durMs);
      activity.record(
        id: StreamActivity.idFor(key, 'uid:$_me'),
        song: title,
        artist: artist,
        from: from.name,
        to: _deviceName,
        format: plan?.variant == null ? c.label : plan!.label,
        bytes: bytes,
        total: total,
        durationMs: durMs,
      );
      onStreamChange?.call();
    }

    try {
      final known = _streams.remove(key);
      if (known != null) known.onFetched = onFetched;
      SongStream? st = known;
      if (st == null) {
        final first = sources.isEmpty ? null : sources.first;
        final phone = c.locationKind == 'phone';
        watch?.start(key, {
          'song': title,
          'from': first?.name ?? c.deviceName,
          'to': _deviceName,
          'via': phone ? phoneRoute?.call() : 'household computer',
          'quality': plan?.variant == null
              ? c.label
              : '${plan!.label} from ${c.label}',
          if (sources.length > 1) 'sources': sources.length,
          'for': ?why,
        });
        try {
          st = await SongStream.open(
            streamCache,
            key,
            sources: sources,
            durationSeconds: c.duration,
            // A converted copy (5.3 H3) has no hash of its own.
            sha: plan == null ? c.sha : plan.sha,
            ext: plan?.variant == null ? _ext(c.path) : plan!.ext,
            onFetched: onFetched,
          );
        } catch (e) {
          // Skipped: no failure to explain.
          e is StreamDropped ? watch?.end(key) : watch?.fail(key, _why(e));
          rethrow;
        }
        // Already in the cache from an earlier play: nothing moved yet.
        if (st.fetched == 0) watch?.end(key);
      }
      _streams[key] = st;
      streamCache.busy.add(key);
      while (_streams.length > openStreams) {
        final old = _streams.keys.first;
        // A song the queue keeps ahead stays in the cache.
        if (!_keptKeys.contains(old)) streamCache.busy.remove(old);
        _streams.remove(old)?.stopReadAhead();
      }
      unawaited(streamCache.trim(streamLimit).catchError((_) => 0));
      return st;
    } finally {
      _opening.remove(key);
    }
  }

  static String _ext(String path) {
    final dot = path.lastIndexOf('.');
    return dot < 0 ? '' : path.substring(dot + 1).toLowerCase();
  }

  /// Answers the page player's request for stream [key]: the parts it
  /// asks for (`Range`), from the cache or the device holding the file.
  Future<void> serveStream(HttpRequest req, String key) async {
    final st = _streams[key];
    if (st == null) {
      // Opened before a restart: a whole file is still there.
      final e = await streamCache.find(key);
      if (e == null || !e.done) {
        req.response.statusCode = HttpStatus.notFound;
        return req.response.close();
      }
      return serve(req, e.data, type: typeOf('x.${e.ext}'));
    }
    final res = req.response;
    final len = st.total;
    res.headers
      ..set(HttpHeaders.contentTypeHeader, typeOf('x.${st.entry!.ext}'))
      ..set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..set(HttpHeaders.cacheControlHeader, 'no-store');
    var start = 0, end = len - 1;
    final range = parseByteRange(
      req.headers.value(HttpHeaders.rangeHeader),
      len,
    );
    if (range == unsatisfiable) {
      res
        ..statusCode = HttpStatus.requestedRangeNotSatisfiable
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$len');
      return res.close();
    } else if (range != null) {
      (start, end) = (range.start, range.end);
      res
        ..statusCode = HttpStatus.partialContent
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$len');
    } else {
      res.statusCode = HttpStatus.ok;
    }
    res.contentLength = end - start + 1;
    if (req.method == 'HEAD') return res.close();
    final before = st.fetched;
    try {
      await res.addStream(st.read(start, end + 1));
    } on StreamDropped {
      watch?.end(key);
    } on StreamFailed catch (e) {
      // No device could send the rest: the player says it stopped, the
      // log says why (5.3).
      watch?.fail(key, _why(e));
    } catch (_) {
      // The page moved on.
    }
    streamed += st.fetched - before;
    try {
      await res.close();
    } catch (_) {}
  }

  /// Bytes to report to the Network page and paired devices. The cache may
  /// be unavailable while the Companion is otherwise ready to answer.
  Future<int?> streamUsage() async {
    try {
      return await streamCache.usage();
    } on FileSystemException {
      return null;
    }
  }

  /// Empties the stream cache but for the songs open now.
  Future<int> clearStreams() => streamCache.clear();

  /// A converted file in the cache, by the name [prepare] gave.
  File? cached(String name) {
    if (!RegExp(r'^[A-Za-z0-9_-][A-Za-z0-9._-]*$').hasMatch(name)) return null;
    final f = File('${cacheDir.path}/$name');
    return f.existsSync() ? f : null;
  }

  /// The file [ref] plays from here: this computer's best copy, else a
  /// streamed copy once whole.
  Future<File?> sourceOf(String ref) async {
    final sid = songOf(ref);
    if (sid == null) return null;
    for (final f in copies(sid)) {
      final p = safePathAt(f.root!, f.path);
      if (p != null && File(p).existsSync()) return File(p);
    }
    for (final c in copiesOf(_cat, sid, here: _me)) {
      if (c.here) continue;
      final e = await streamCache.find(streamKey(c));
      if (e != null && e.done) return e.data;
    }
    return null;
  }

  /// The file to serve for catalogue file [id]: the file itself, or a FLAC
  /// copy when [asFlac]. Null when it isn't one of this Mac's files, or it
  /// has gone.
  Future<File?> fileFor(int id, {bool asFlac = false}) async {
    final r = _cat.db.select(
      'SELECT f.path, f.size, f.mtime, l.root, l.kind, l.uid AS loc '
      'FROM files f '
      'JOIN locations l ON l.id = f.location_id WHERE f.id = ?',
      [id],
    );
    if (r.isEmpty || r.first['kind'] == 'phone' || r.first['root'] == null) {
      return null;
    }
    final at = safePathAt(r.first['root'] as String, r.first['path'] as String);
    if (at == null) return null;
    var src = File(at);
    if (!src.existsSync()) {
      final c = ownFile(
        _cat,
        here: _me,
        loc: r.first['loc'] as String?,
        path: r.first['path'] as String,
      );
      final near = c == null ? null : quick?.call(c);
      if (near == null) return null;
      src = near.file;
    }
    if (!asFlac) return src;
    final st = src.statSync();
    final key = '$id-${st.size}-${st.modified.millisecondsSinceEpoch}';
    return convert(src.path, key);
  }

  final _converting = <String, Future<File?>>{};

  /// [src] converted to FLAC under [key], once.
  Future<File?> convert(String src, String key) {
    final ff = ffmpeg;
    if (ff == null) return Future.value(null);
    final out = File('${cacheDir.path}/$key.flac');
    if (out.existsSync()) {
      out.setLastModifiedSync(DateTime.now());
      return Future.value(out);
    }
    final busy = _converting[key];
    if (busy != null) return busy;
    final fut = () async {
      try {
        cacheDir.createSync(recursive: true);
        final tmp = File('${cacheDir.path}/.$key.flac');
        final r = await Process.run(ff.path, [
          '-hide_banner',
          '-loglevel',
          'error',
          '-y',
          '-i',
          src,
          '-map',
          '0:a:0',
          '-c:a',
          'flac',
          tmp.path,
        ]);
        if (r.exitCode != 0 || !tmp.existsSync()) {
          if (tmp.existsSync()) tmp.deleteSync();
          return null;
        }
        tmp.renameSync(out.path);
        _trim();
        return out;
      } catch (_) {
        return null;
      }
    }();
    _converting[key] = fut;
    // Forgotten once done, so a failed conversion can be tried again.
    fut.whenComplete(() {
      if (identical(_converting[key], fut)) _converting.remove(key);
    });
    return fut;
  }

  void _trim() {
    final files =
        cacheDir
            .listSync()
            .whereType<File>()
            .where((f) => !f.uri.pathSegments.last.startsWith('.'))
            .toList()
          ..sort(
            (a, b) => b.statSync().modified.compareTo(a.statSync().modified),
          );
    for (final f in files.skip(maxCached)) {
      try {
        f.deleteSync();
      } catch (_) {}
    }
  }

  static const _types = {
    'flac': 'audio/flac',
    'mp3': 'audio/mpeg',
    'm4a': 'audio/mp4',
    'mp4': 'audio/mp4',
    'aac': 'audio/aac',
    'ogg': 'audio/ogg',
    'oga': 'audio/ogg',
    'opus': 'audio/ogg',
    'wav': 'audio/wav',
    'aiff': 'audio/aiff',
    'aif': 'audio/aiff',
  };

  static String typeOf(String path) =>
      _types[path.substring(path.lastIndexOf('.') + 1).toLowerCase()] ??
      'application/octet-stream';

  /// Sends [f] to [req], honouring a byte range (Safari's player asks for
  /// ranges and won't play without them). [onChunk] fires with each sent
  /// chunk's size and elapsed ms (for D2.10's live stream speed).
  static Future<void> serve(
    HttpRequest req,
    File f, {
    String? type,
    void Function(int bytes, int durationMs)? onChunk,
    int? size,
  }) async {
    final res = req.response;
    final len = size ?? f.lengthSync();
    res.headers
      ..set(HttpHeaders.contentTypeHeader, type ?? typeOf(f.path))
      ..set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..set(HttpHeaders.cacheControlHeader, 'no-store');
    var start = 0, end = len - 1;
    final range = parseByteRange(
      req.headers.value(HttpHeaders.rangeHeader),
      len,
    );
    if (range == unsatisfiable) {
      res
        ..statusCode = HttpStatus.requestedRangeNotSatisfiable
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$len');
      return res.close();
    } else if (range != null) {
      (start, end) = (range.start, range.end);
      res
        ..statusCode = HttpStatus.partialContent
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$len');
    } else {
      res.statusCode = HttpStatus.ok;
    }
    res.contentLength = end - start + 1;
    if (req.method == 'HEAD') return res.close();
    try {
      if (onChunk == null) {
        await res.addStream(f.openRead(start, end + 1));
      } else {
        final sw = Stopwatch()..start();
        var last = 0;
        await res.addStream(
          f.openRead(start, end + 1).map((chunk) {
            final now = sw.elapsedMilliseconds;
            onChunk(chunk.length, now - last);
            last = now;
            return chunk;
          }),
        );
      }
    } catch (_) {
      // The page moved on (seeked, skipped): nothing to tell.
    }
    try {
      await res.close();
    } catch (_) {}
  }
}

/// A stream's failure in words.
String _why(Object e) => e is StreamFailed ? e.message : '$e';
