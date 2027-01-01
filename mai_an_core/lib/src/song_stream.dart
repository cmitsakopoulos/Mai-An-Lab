import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'catalogue.dart';
import 'copies.dart';
import 'fill.dart';
import 'formats.dart';
import 'link_pace.dart';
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
  const RangeSource(
    this.device,
    this.name,
    this.fetch, {
    this.direct = false,
    this.converts = false,
  });
  final String device;
  final String name;
  final RangeFetch fetch;

  /// As [StreamDevice.direct].
  final bool direct;

  /// The device converts the song before it sends the first part, so that
  /// part's time says nothing of the link.
  final bool converts;
}

/// The device is linked, but the part didn't come in the time allowed
/// (5.3): the link is too weak for it, and a smaller part may come.
class PartTimedOut implements TimeoutException {
  const PartTimedOut(this.message, [this.duration]);
  @override
  final String message;
  @override
  final Duration? duration;
  @override
  String toString() => message;
}

/// No device could send the part asked for.
class StreamFailed implements Exception {
  const StreamFailed(this.message, {this.cause});
  final String message;

  /// The last source's own failure, when every source failed: a question
  /// a source asks (the phone over a costly link) reaches whoever waits on
  /// the stream, whichever caller opened it (5.3).
  final Object? cause;
  @override
  String toString() => message;
}

/// Nothing can send it now: no device that holds it is reachable (5.3
/// H3). Not a failure for a fill, which asks again on its next round;
/// nothing is reported.
class StreamNotNow extends StreamFailed {
  const StreamNotNow(super.message);

  /// Whether [e] is one, or a failure whose cause was one.
  static bool by(Object? e) =>
      e is StreamNotNow || (e is StreamFailed && e.cause is StreamNotNow);
}

/// A device said no for now (the phone on mobile data, 5.3): not a
/// failure. A fill waits and asks again later; nothing is reported.
class StreamRefused extends StreamNotNow {
  const StreamRefused(super.message);

  /// Whether [e] is a refusal, or a failure whose cause was one.
  static bool by(Object? e) =>
      e is StreamRefused || (e is StreamFailed && e.cause is StreamRefused);
}

/// The device can't send the file itself now: the drive it is on is
/// unplugged or waking up (it answers [kFileAway]). It may hold a smaller
/// copy on its own disk, which plays meanwhile ([SmallerFor]).
class StreamSmaller extends StreamNotNow {
  const StreamSmaller(super.message);

  /// Whether [e] is one, or a failure whose cause was one.
  static bool by(Object? e) =>
      e is StreamSmaller || (e is StreamFailed && e.cause is StreamSmaller);
}

/// The status a computer answers a request for a file with whose drive is
/// away.
const kFileAway = 423;

/// The devices that lately said [StreamSmaller]: for a while they are asked
/// for their smaller copies only.
class SmallerFor {
  SmallerFor({DateTime Function()? now}) : _now = now ?? DateTime.now;
  final DateTime Function() _now;
  static const lasts = Duration(minutes: 1);
  final _until = <String, DateTime>{};

  /// How often a device has said so: when it went up while a song was being
  /// opened, planning the song again finds the smaller copy.
  int noted = 0;

  void note(String device) {
    noted++;
    _until[device] = _now().add(lasts);
  }

  List<StreamDevice> of(List<StreamDevice> all) => [
    for (final d in all)
      if (_until[d.uid]?.isAfter(_now()) ?? false) d.smaller() else d,
  ];
}

/// Nobody waits for it any more: the player went on to another song. Not a
/// failure: the device isn't asked again, and the next one isn't tried.
class StreamDropped extends StreamNotNow {
  const StreamDropped() : super('Skipped');
}

/// Called whenever a range is fetched over the network from [from].
typedef RangeFetched =
    void Function(int bytes, int durationMs, RangeSource from, int total);

/// One file streamed from other devices (5.0 D2.5, D2.6: the phone and
/// the computer alike): the parts the player
/// asks for come from the cache when they are there, else from the first
/// source that answers, and go into the cache as they come. When a source
/// fails the next one (a copy with the same hash) carries on from the same
/// byte. Once every byte is there the file is checked against its hash.
class SongStream {
  /// The pauses before asking a source again after it failed with no
  /// answer (a lost link), before moving on to the next (5.1 N2).
  static List<Duration> retryPauses = const [
    Duration(seconds: 1),
    Duration(seconds: 3),
  ];

  SongStream._(
    this.entry,
    this.sources,
    this.chunk,
    this._duration,
    this._aheadSeconds, {
    this.onFetched,
  });

  /// Opens [key] in [cache]. When the cache doesn't know the file yet the
  /// first part is fetched to learn its size. When [durationSeconds] is
  /// known, [readAheadSeconds] sets the background window from the current
  /// byte position, using the file's average bitrate. Zero disables it.
  static Future<SongStream> open(
    StreamCache cache,
    String key, {
    required List<RangeSource> sources,
    String? sha,
    String ext = '',
    int chunk = 512 << 10,
    double? durationSeconds,
    int readAheadSeconds = const int.fromEnvironment(
      'MAIAN_READ_AHEAD_SECONDS',
    ),
    RangeFetched? onFetched,
  }) async {
    final known = await cache.find(key);
    if (known != null && (known.sha == sha || known.done)) {
      return SongStream._(
        known,
        sources,
        chunk,
        durationSeconds,
        readAheadSeconds,
        onFetched: onFetched,
      ).._touch();
    }
    final s = SongStream._(
      null,
      sources,
      chunk,
      durationSeconds,
      readAheadSeconds,
      onFetched: onFetched,
    );
    final first = await s._fetch(0, s._opening);
    s.entry = await cache.open(key, total: first.total, sha: sha, ext: ext);
    await s.entry!.write(0, first.bytes);
    await s._finishIfWhole();
    return s;
  }

  CacheEntry? entry;
  final List<RangeSource> sources;

  /// The most asked for at once; a slow link gets less ([LinkPace]).
  final int chunk;
  RangeFetched? onFetched;
  int _at = 0;
  final double? _duration;
  final int _aheadSeconds;
  late final int _aheadBytes =
      _duration != null &&
          _duration.isFinite &&
          _duration > 0 &&
          _aheadSeconds > 0
      ? (total / _duration * _aheadSeconds).clamp(0, 8 << 20).ceil()
      : 0;

  // Speculative data stays in a bounded window. A foreground read commits
  // a range to the cache when it uses it, under the usual entry lock.
  final _ahead = <_AheadRange>[];
  Future<Uint8List?>? _loadingAhead;
  int _reader = 0, _revision = 0;

  /// Discard spare bytes when playback moves on. An issued HTTP request
  /// can finish, but no further ranges are scheduled for that position.
  void stopReadAhead() {
    _reader++;
    _revision++;
    _ahead.clear();
  }

  int _halts = 0;

  /// Ends every [read] going on: the player skipped this song, and what it
  /// still asks for would only slow the next one. A later read starts anew.
  void halt() {
    _halts++;
    stopReadAhead();
  }

  /// How much to ask the device sending now for.
  int get _part => switch (from) {
    final s? => math.min(chunk, LinkPace.of(s.device).part),
    null => chunk,
  };

  /// How much of a new song to ask for first.
  int get _opening => switch (from) {
    final s? => math.min(chunk, LinkPace.of(s.device).opening),
    null => chunk,
  };

  /// How far the song is here from the byte [at] on without a gap, what
  /// was fetched ahead included; [at] itself when that byte isn't.
  int readyUntil(int at) {
    if (entry == null) return at;
    while (at < total) {
      final held = _e.heldUntil(at);
      final r = held == null ? _covering(at) : null;
      if (held == null && !(r?.here ?? false)) break;
      at = held ?? r!.end;
    }
    return at;
  }

  /// How many seconds of the song are here from [position] (seconds) on.
  /// Null when its length isn't known.
  double? readyAhead(double position) {
    final d = _duration;
    if (d == null || !d.isFinite || d <= 0 || entry == null) return null;
    if (done) return math.max(0, d - position);
    final at = (position / d * total).floor().clamp(0, total);
    return (readyUntil(at) - at) / total * d;
  }

  /// Where that ends, as a fraction of the song.
  double? readyFraction(double position) {
    final ahead = readyAhead(position);
    return ahead == null
        ? null
        : ((position + ahead) / _duration!).clamp(0.0, 1.0);
  }

  /// What the song takes to play, in kbit/s. Null when its length isn't
  /// known.
  int? get kbps {
    final d = _duration;
    return d == null || !d.isFinite || d <= 0 || entry == null
        ? null
        : (total * 8 / d / 1000).round();
  }

  _AheadRange? _covering(int at) {
    for (final r in _ahead) {
      if (r.start <= at && at < r.end) return r;
    }
    return null;
  }

  void _focus(int at) {
    _revision++;
    _ahead.removeWhere((r) => r.end <= at || r.start >= at + _aheadBytes);
  }

  int _nextFetchEnd(int at, int end) {
    var next = math.min(end, math.min(at + _part, _e.nextHeld(at)));
    for (final other in _ahead) {
      if (other.start > at) next = math.min(next, other.start);
    }
    return next;
  }

  int _demandFetches = 0;

  /// When a player last waited on the network for this stream (a fetch
  /// started or ended), so background copying can give way to it.
  DateTime? demandAt;

  Future<void> _fillAhead(int at, int revision) async {
    if (_restRuns > 0) return; // [fetchRest] brings it all
    final end = math.min(total, at + _aheadBytes);
    while (at < end && revision == _revision) {
      final held = _e.heldUntil(at);
      if (held != null) {
        at = held;
        continue;
      }
      var r = _covering(at);
      if (r == null) {
        // A seek can start its foreground request immediately. Only one
        // speculative request per stream may use the link at a time.
        if (_loadingAhead case final pending?) {
          await pending;
          continue;
        }
        if (_demandFetches > 0) return;
        final next = _nextFetchEnd(at, end);
        // Small browser probes can move the budget by just a few bytes.
        // Leave that trailing fraction for the next window update.
        if (next == end &&
            end < total &&
            next - at < math.min(_part, _aheadBytes) ~/ 2) {
          return;
        }
        final bytes = _loadingAhead = _speculate(
          at,
          next - at,
        ).whenComplete(() => _loadingAhead = null);
        final range = r = _AheadRange(at, next, bytes);
        unawaited(bytes.then((b) => range.here = b != null));
        _ahead.add(r);
      }
      if (await r.bytes == null) {
        _ahead.remove(r);
        return;
      }
      at = r.end;
    }
  }

  Future<Uint8List?> _speculate(int start, int length) async {
    try {
      final got = await _fetch(start, length, speculative: true);
      return got.bytes.length == length ? got.bytes : null;
    } catch (_) {
      // The next actual read can retry or fail over normally.
      return null;
    }
  }

  /// Bytes fetched from other devices by this stream.
  int fetched = 0;

  /// The device sending now.
  RangeSource? get from => _at < sources.length ? sources[_at] : null;

  /// Why the last source was dropped, when one was.
  String? lastError;

  /// The device that failed so.
  RangeSource? lastFrom;

  /// The failure [lastError] says.
  Object? lastCause;

  CacheEntry get _e => entry!;
  int get total => _e.total;
  bool get done => _e.done;

  void _touch() => unawaited(_e.touch());

  /// The bytes `[start, end)`, as they come.
  Stream<List<int>> read(int start, int end) async* {
    end = math.min(end, total);
    final ahead = _aheadBytes > 0;
    final reader = ahead ? ++_reader : 0;
    if (ahead) _focus(start);
    var at = start;
    final halts = _halts;
    while (at < end) {
      if (halts != _halts) throw const StreamDropped();
      _readAt = at;
      final held = _e.heldUntil(at);
      final bytes = held == null
          ? await _readMissing(at, end, ahead)
          : await _e.read(at, math.min(held, end));
      if (bytes.isEmpty) {
        throw const StreamFailed('The cached range is missing');
      }
      at += bytes.length;
      if (ahead && reader == _reader) {
        _focus(at);
        unawaited(_fillAhead(at, _revision));
      }
      yield bytes;
    }
    await _finishIfWhole();
  }

  Future<Uint8List> _readMissing(int at, int end, bool ahead) async {
    // On its way already: not asked for twice.
    if (_restPart case final r? when r.start <= at && at < r.end) {
      await r.here;
      final held = _e.heldUntil(at);
      if (held != null) return _e.read(at, math.min(held, end));
    }
    final pending = ahead ? _covering(at) : null;
    final ready = pending == null ? null : await pending.bytes;
    if (pending != null && ready != null) {
      await _e.write(pending.start, ready);
      return Uint8List.sublistView(
        ready,
        at - pending.start,
        math.min(end, pending.end) - pending.start,
      );
    } else {
      final want = ahead
          ? _nextFetchEnd(at, total) - at
          : math.min(_part, _e.nextHeld(at) - at);
      _demandFetches++;
      demandAt = DateTime.now();
      try {
        final got = await _fetch(at, want);
        await _e.write(at, got.bytes);
        return Uint8List.sublistView(
          got.bytes,
          0,
          math.min(got.bytes.length, end - at),
        );
      } finally {
        _demandFetches--;
        demandAt = DateTime.now();
      }
    }
  }

  /// Where the player reads.
  int _readAt = 0;

  /// The part [fetchRest] is fetching, and how many of it run.
  ({int start, int end, Future<void> here})? _restPart;
  int _restRuns = 0;

  /// Fetches all that is missing of the song playing, in one go: from where
  /// the player reads to the end, then what is left before. What the player
  /// asks for goes first. A part that fails ends it, for the player's own
  /// reads to deal with; true once the song is whole. [onBad]: all came, and
  /// it isn't the file it should be.
  Future<bool> fetchRest({
    bool Function()? stop,
    void Function()? onBad,
  }) async {
    _restRuns++;
    try {
      while (!_e.whole) {
        if (stop?.call() ?? false) return false;
        if (_demandFetches > 0) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          continue;
        }
        var at = math.min(_readAt, total);
        for (int? h; at < total && (h = _e.heldUntil(at)) != null;) {
          at = h!;
        }
        if (at >= total) {
          at = 0;
          for (int? h; (h = _e.heldUntil(at)) != null;) {
            at = h!;
          }
        }
        // Read ahead before this began: kept, not asked for again.
        final had = _covering(at);
        final done = Completer<void>();
        final to = had?.end ?? _nextFetchEnd(at, total);
        _restPart = (start: at, end: to, here: done.future);
        try {
          final bytes = had == null
              ? (await _fetch(at, to - at, speculative: true)).bytes
              : await had.bytes;
          if (bytes == null) {
            _ahead.remove(had);
          } else {
            await _e.write(had?.start ?? at, bytes);
          }
        } finally {
          _restPart = null;
          done.complete();
        }
      }
      final ok = await _finishIfWhole();
      if (!ok) onBad?.call();
      return ok;
    } catch (_) {
      return false;
    } finally {
      _restRuns--;
    }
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
      final want = math.min(_part, _e.nextHeld(at) - at);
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

  Future<({Uint8List bytes, int total})> _fetch(
    int start,
    int length, {
    bool speculative = false,
  }) async {
    var again = 0;
    while (_at < sources.length) {
      final s = sources[_at];
      final pace = LinkPace.of(s.device);
      final timed = !(s.converts && start == 0);
      // Asked again after a timeout it is smaller: what comes is kept, and
      // the next part carries on from there.
      final ask = speculative ? length : math.min(length, _part);
      try {
        final sw = Stopwatch()..start();
        final r = await s.fetch(start, ask);
        sw.stop();
        if (timed) pace.moved(r.bytes.length, sw.elapsedMilliseconds);
        if (entry != null && r.total != total) {
          throw StreamFailed('${s.name} has a different file');
        }
        if (r.bytes.isEmpty) throw StreamFailed('${s.name} sent nothing');
        fetched += r.bytes.length;
        onFetched?.call(
          r.bytes.length,
          sw.elapsedMilliseconds,
          s,
          entry?.total ?? r.total,
        );
        return r;
      } catch (e) {
        if (timed && e is TimeoutException) pace.gaveUp(ask);
        if (speculative || e is StreamDropped) rethrow;
        lastError = '$e';
        lastFrom = s;
        lastCause = e;
        // 5.1 N2: a dropped link (not a "no") is asked again, on whatever
        // path it uses now, before the next device is tried.
        if (e is! StreamFailed && again < retryPauses.length) {
          await Future<void>.delayed(retryPauses[again++]);
          continue;
        }
        again = 0;
        if (_at < sources.length && identical(sources[_at], s)) _at++;
      }
    }
    throw StreamFailed(_failure, cause: lastCause);
  }

  String get _failure {
    if (sources.isEmpty) return 'No device that has it is reachable';
    final by = lastFrom;
    if (by != null &&
        lastCause is TimeoutException &&
        LinkPace.of(by.device).weak) {
      return 'Connected ${by.direct ? 'directly ' : ''}to ${by.name}, but '
          'the connection is weak: the song didn\'t arrive in time';
    }
    return 'No device could send it${lastError == null ? '' : ' ($lastError)'}';
  }
}

class _AheadRange {
  _AheadRange(this.start, this.end, this.bytes);
  final int start, end;
  final Future<Uint8List?> bytes;

  /// It came.
  bool here = false;
}

/// A device copies can come from, and how to ask it for a part of one.
class StreamDevice {
  const StreamDevice({
    required this.uid,
    required this.name,
    required this.fetch,
    this.connected = false,
    this.direct = false,
    bool slow = false,
    FormatProfile? cap,
    this.optimised = FormatProfile.aac256,
    this.sends,
    this.fetchConverted,
  }) : cap = cap ?? (slow ? optimised : null);
  final String uid;
  final String name;

  /// The highest quality streamed from it ([StreamQuality.capFor]). Null:
  /// the original. A copy above it streams converted when the device can
  /// make one ([fetchConverted]). `slow: true` is shorthand for [optimised].
  final FormatProfile? cap;

  /// The smaller copy it has or makes of any song, for when it can't send
  /// the file itself ([smaller]).
  final FormatProfile optimised;

  /// What it sends for [cap] when it doesn't make that: a phone makes one
  /// Opus, a computer without Opus makes AAC. Null: [cap] itself.
  final FormatProfile? sends;

  /// This device, asked for nothing above its smaller copy.
  StreamDevice smaller() => StreamDevice(
    uid: uid,
    name: name,
    fetch: fetch,
    connected: connected,
    direct: direct,
    cap: optimised,
    optimised: optimised,
    fetchConverted: fetchConverted,
  );

  /// The format it makes for [cap].
  FormatProfile? get makes => cap == null ? null : sends ?? cap;

  /// The way to it is limited ([cap] set): the quality menu says so.
  bool get slow => cap != null;

  /// Asks for a part of [copy] converted to [as] (a format's [streamAs])
  /// by the device holding it. Null: it can't convert.
  final Future<({Uint8List bytes, int total})> Function(
    SongCopy copy,
    int start,
    int length,
    String as,
  )?
  fetchConverted;

  /// In touch now (the computer in use): the copy chosen comes from one of
  /// these. The others are only tried when it stops answering.
  final bool connected;

  /// Reached over the internet with no relay between: said when the link
  /// turns out weak (5.3).
  final bool direct;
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
  const StreamPlan({
    this.copy,
    this.localPath,
    this.sources = const [],
    this.variant,
    this.toKeep = false,
  });
  final SongCopy? copy;
  final String? localPath;
  final List<RangeSource> sources;

  /// The converted form streamed instead of [copy]'s own bytes:
  /// a format's wire (`aac256` for AAC 256, 5.3 R7), for a listener or for
  /// a fill at a smaller quality (5.3 H3), or null for the file as it is.
  final String? variant;

  /// Fetched to be kept as a file ([planFill]): such a converted copy
  /// carries the tags and the cover, one made for a listener doesn't.
  final bool toKeep;

  /// The cache's name for the file: its hash, else its location and path;
  /// a converted copy has its own, and one more when it is to be kept.
  String get key => variant == null
      ? streamKey(copy!)
      : '${streamKey(copy!)}.$variant${toKeep ? '.keep' : ''}';

  /// The extension of what streams.
  String get ext => variant == null
      ? copy!.format
      : switch (variantFormat(variant)) {
          final f? when f.isOpus => 'mp4',
          final f? when !f.isLossy => 'flac',
          final f? when f.isMp3 => 'mp3',
          _ => 'aac',
        };

  /// Streams as a smaller copy.
  bool get optimised => variantFormat(variant)?.isLossy ?? false;

  /// The quality shown: "Opus 192" for a converted copy.
  String get label => variant == null
      ? copy!.label
      : variantFormat(variant)?.transferLabel ?? 'Converted';

  /// The hash to check the whole file against (none for a converted copy:
  /// its bytes differ per encoder).
  String? get sha => variant == null ? copy!.sha : null;
}

/// Whether a copy is worth converting before it streams over a thin link:
/// lossless, or lossy above 320 kbps (5.3 R7). Kept for `as=aac256` from
/// phones before the 5.3 quality choice.
bool worthConverting(SongCopy c) => c.lossless || (c.bitrate ?? 0) > 320;

/// Whether copy [c] is clearly above what [f] makes: streaming it within
/// [f] means converting it. Never true for the original (no limit).
bool copyAbove(SongCopy c, FormatProfile f) => aboveFormat({
  'codec': c.codec,
  'bitrate': c.bitrate,
  'sample_rate': c.sampleRate,
  'bit_depth': c.bitDepth,
}, f);

/// The `as=` a stream asks for to get [f]: `aac256` stays as 5.3 R7 sent
/// it (every computer since then knows it), the others are the format's
/// wire (known since 5.3 H3).
String streamAs(FormatProfile f) =>
    f == FormatProfile.aac256 ? 'aac256' : f.wire;

/// One quality of a [QualityMenu]: [chosen] while it is in use, [usual] when
/// it is the household's default.
typedef QualityPick = ({
  FormatProfile quality,
  String title,
  String? detail,
  bool chosen,
  bool usual,
});

/// The player's streaming quality list (5.3): the original and the smaller
/// copies; [yours] when the player's pick holds. [auto] is what the app
/// would use here by itself, [setting] that with why.
typedef QualityMenu = ({
  List<QualityPick> picks,
  bool yours,
  String auto,
  String setting,
});

/// The menu as it goes between the phone and a computer's page.
extension QualityMenuJson on QualityMenu {
  Map<String, Object?> toJson() => {
    'yours': yours,
    'auto': auto,
    'setting': setting,
    'picks': [
      for (final e in picks)
        {
          'value': e.quality.wire,
          'title': e.title,
          'detail': e.detail,
          'chosen': e.chosen,
          if (e.usual) 'default': true,
        },
    ],
  };

  /// What [toJson] wrote; null for anything else.
  static QualityMenu? read(Object? v) {
    if (v is! Map) return null;
    String text(Object? v) => v is String ? v : '';
    return (
      picks: [
        for (final e in v['picks'] as List? ?? const [])
          if (e is Map)
            if (StreamQuality.pickOf(e['value']) case final f?)
              (
                quality: f,
                title: text(e['title']),
                detail: e['detail'] as String?,
                chosen: e['chosen'] == true,
                usual: e['default'] == true,
              ),
      ],
      yours: v['yours'] == true,
      auto: text(v['auto']),
      setting: text(v['setting']),
    );
  }
}

/// What the person chose for streaming (5.3 stream quality), the same on
/// the phone and the computer: the file as it is, or a smaller copy made as
/// it streams, of a type and bitrate. One choice for networks without a data
/// limit ([unmetered]), one for the others ([onMetered]).
///
/// A path left with only the relay never streams originals. A quality picked
/// in the player ([pick]) is used instead until it is cleared.
class StreamQuality {
  const StreamQuality({
    this.smaller = optimised,
    this.unmetered = FormatProfile.original,
    this.onMetered,
    this.pick,
  });

  /// The household's default for a smaller copy
  /// ([SharedSetting.smallerFormat]), as this device plays it.
  final FormatProfile smaller;

  /// On Wi-Fi: [FormatProfile.original] unless another was chosen.
  final FormatProfile unmetered;

  /// On mobile data. Null: [smaller], whatever that becomes.
  final FormatProfile? onMetered;

  /// The player's choice, kept for the songs that follow. Null: the setting.
  final FormatProfile? pick;

  /// A smaller copy where nobody chose a default, and the one Opus a phone
  /// makes of its own songs.
  static const optimised = FormatProfile.opus192;

  static const unmeteredPref = 'stream_format';
  static const meteredPref = 'stream_format_metered';
  static const pickPref = 'stream_quality_override';

  /// Where a device keeps the household's default, by its shared name.
  static const smallerPref = 'smaller_format';

  /// What [meteredPref] holds while it follows the household's default.
  static const follows = 'default';

  /// Before the type was chosen: one switch, and before that On slow
  /// connections, `small` or `original`.
  static const originalsPref = 'stream_originals_metered';
  static const legacyPref = 'stream_slow';

  /// Read from settings, [pref] giving a stored value or null.
  factory StreamQuality.read(
    Object? Function(String key) pref, {
    bool iphone = false,
  }) {
    final on = '${pref(originalsPref) ?? ''}', set = pref(meteredPref);
    final before = on.isEmpty
        ? pref(legacyPref) == 'original'
        : on == 'true' || on == '1';
    return StreamQuality(
      smaller: FormatProfile.smaller(pref(smallerPref), iphone: iphone),
      unmetered: pickOf(pref(unmeteredPref)) ?? FormatProfile.original,
      onMetered: set is String && set.isNotEmpty
          ? pickOf(set)
          : before
          ? FormatProfile.original
          : null,
      pick: pickOf(pref(pickPref)),
    );
  }

  /// A quality songs stream in, from its wire: the original or one of
  /// [FormatProfile.smallerFormats]. Null for anything else.
  static FormatProfile? pickOf(Object? v) =>
      switch (FormatProfile.tryParse(v)) {
        FormatProfile.original => FormatProfile.original,
        final f? when FormatProfile.smallerFormats.contains(f) => f,
        _ => null,
      };

  /// This without the player's [pick].
  StreamQuality get settings => StreamQuality(
    smaller: smaller,
    unmetered: unmetered,
    onMetered: onMetered,
  );

  static FormatProfile? _cap(FormatProfile f) => f.transcodes ? f : null;

  /// What the setting alone gives on a network: null for originals.
  FormatProfile? setting({required bool metered}) =>
      _cap(metered ? onMetered ?? smaller : unmetered);

  /// The cap for a path ([StreamDevice.cap]): null streams originals.
  FormatProfile? capFor({required bool relayed, required bool metered}) =>
      switch (pick) {
        final p? => _cap(p),
        null =>
          relayed
              ? setting(metered: true) ?? smaller
              : setting(metered: metered),
      };

  /// The player's list (5.3) on a network: the original, then what the
  /// device that has the song makes of it ([offers]), the one in use ticked
  /// (none while a copy is [pinned]). [copy], when known, is the file it is
  /// about, so each says what it means for this song; an MP3 or AAC has only
  /// itself. [sends] is what comes for the quality in use, where the device
  /// makes another.
  QualityMenu menu({
    required bool relayed,
    required bool metered,
    bool pinned = false,
    SongCopy? copy,
    List<FormatProfile> offers = FormatProfile.smallerFormats,
    FormatProfile? sends,
  }) {
    final set = settings.capFor(relayed: relayed, metered: metered);
    final now = capFor(relayed: relayed, metered: metered);
    final asIs = now == null || (copy != null && !copyAbove(copy, now));
    return (
      picks: [
        (
          quality: FormatProfile.original,
          title: words(null),
          detail: copy == null
              ? null
              : fileSays(copy),
          chosen: !pinned && asIs,
          usual: false,
        ),
        if (copy == null || copy.lossless)
          for (final f in offers)
            (
              quality: f,
              title: words(f),
              detail: switch (copy?.duration) {
                final d? when d > 0 =>
                  '~${megabytes((d * f.bitrateKbps! * 125).round())}',
                _ => null,
              },
              chosen: !pinned && !asIs && f == (sends ?? now),
              usual: f == smaller,
            ),
      ],
      yours: pick != null,
      auto: words(set),
      setting: '${words(set)}: ${_because(relayed: relayed, metered: metered)}',
    );
  }

  String _because({required bool relayed, required bool metered}) {
    if (relayed) return 'only the relay connects the two now';
    return metered ? 'your setting for mobile data' : 'your setting for Wi-Fi';
  }

  /// What file [c] is: "FLAC 16/44.1 · 950 kbps · 24 MB".
  static String fileSays(SongCopy c) => [
    c.label,
    if ((c.size, c.duration) case (final n?, final d?)
        when c.lossless && n > 0 && d > 0)
      '${(n / d / 125).round()} kbps',
    if (c.size case final n? when n > 0) megabytes(n),
  ].join(' · ');

  /// "7 MB".
  static String megabytes(int bytes) =>
      '${math.max(1, (bytes / 1e6).round())} MB';

  /// A quality in words, for menus: "Original", or "Opus 192".
  static String words(FormatProfile? f) =>
      f == null || !f.transcodes ? 'Original' : f.transferLabel;
}

/// Chooses the copy a streamed song plays from (D2.3's rule, with the 5.3
/// stream quality): the device's own file when it is there ([exists]),
/// else, from the connected devices, in this order:
///
/// 1. the best copy that fits the quality its device streams at
///    ([StreamDevice.cap]) and isn't clearly below it: no conversion;
/// 2. else the best copy converted down to that quality by the device
///    holding it;
/// 3. else the best copy that fits, however far below;
/// 4. else the fewest bytes (it may pause).
///
/// A device with no cap fits every copy, so a device on a free path beats
/// a better copy behind a limited one (5.3 R8). [can]: the formats the
/// player decodes (null: any). [pin]: the copy the listener chose in the
/// quality menu (5.0 D2.7), for this play only, as it is; copies with its
/// hash still carry on when its device drops. [original]: no cap at all
/// (the listener asked for the original). [prefer]: the device to stream
/// from first when it is connected and holds a copy that fits ("Stream
/// from first", 5.3 R10). Throws [StreamFailed] with the reason when none
/// can play.
StreamPlan planStream(
  List<SongCopy> copies, {
  required List<StreamDevice> devices,
  bool Function(SongCopy)? exists,
  Set<String>? can,
  SongCopy? pin,
  bool original = false,
  String? prefer,
}) {
  final on = exists ?? (c) => File(c.path).existsSync();
  final pinned = pin == null
      ? null
      : [
          for (final c in copies)
            if (sameFile(c, pin)) c,
        ];
  final from = pinned != null && pinned.isNotEmpty ? pinned : copies;
  final byUid = {for (final d in devices) d.uid: d};
  final connected = {
    for (final d in devices)
      if (d.connected) d.uid,
  };
  CopyPick choose(Iterable<SongCopy> list, CopyRule rule, [Set<String>? r]) =>
      pickCopy(
        list.toList(),
        reachable: r ?? connected,
        can: can,
        present: on,
        rule: rule,
      );
  FormatProfile? capOf(SongCopy c) =>
      original || pin != null || c.here ? null : byUid[c.device]?.cap;
  bool fits(SongCopy c) {
    final f = capOf(c);
    return f == null || !copyAbove(c, f);
  }

  bool near(SongCopy c) {
    final f = capOf(c);
    return f == null || !clearlyAbove(formatTier(f), copyTier(c));
  }

  bool decodes(FormatProfile f) =>
      can == null ||
      (f.isOpus
          ? can.contains('opus')
          : f.isMp3
          ? can.contains('mp3')
          : f.isLossy
          ? can.contains('m4a') || can.contains('aac')
          : can.contains('flac'));
  // Only a copy above the cap converts: never up from one below it.
  bool converts(SongCopy c) {
    final f = capOf(c), holder = byUid[c.device];
    return f != null &&
        copyAbove(c, f) &&
        holder?.fetchConverted != null &&
        decodes(holder!.makes!);
  }

  // 1. Fits and isn't far below (the phone's own file always does); the
  // preferred device first unless the phone has its own file.
  final good = from.where((c) => fits(c) && near(c));
  var pick = choose(good, CopyRule.here);
  if (prefer != null &&
      pin == null &&
      connected.contains(prefer) &&
      pick.copy != null &&
      !pick.copy!.here &&
      pick.copy!.device != prefer) {
    final p = choose(good, CopyRule.here, {prefer});
    if (p.copy != null) pick = p;
  }
  // 2. Converted down by the device holding it (5.3 R7).
  if (pick.copy == null) {
    final conv = choose(from.where(converts), CopyRule.here).copy;
    if (conv != null) {
      final holder = byUid[conv.device]!;
      final as = streamAs(holder.makes!);
      final fetch = holder.fetchConverted!;
      return StreamPlan(
        copy: conv,
        variant: as,
        sources: [
          RangeSource(
            holder.uid,
            holder.name,
            (s, n) => fetch(conv, s, n, as),
            direct: holder.direct,
            converts: true,
          ),
        ],
      );
    }
  }
  // 3. Fits, however far below; 4. the fewest bytes.
  if (pick.copy == null) pick = choose(from.where(fits), CopyRule.here);
  if (pick.copy == null) pick = choose(from, CopyRule.smallest);
  final c = pick.copy;
  if (c == null) {
    throw StreamFailed(
      copies.isEmpty ? 'No device has a file of this song' : pick.why!,
    );
  }
  if (c.here) return StreamPlan(copy: c, localPath: c.path);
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
          RangeSource(
            d.uid,
            d.name,
            (s, n) => d.fetch(o, s, n),
            direct: d.direct,
          ),
    ],
  );
}

// ── Keep on this device from the cache (5.0 D2.8) ──

/// The best of [copies] held elsewhere that is whole in [cache], with its
/// file; null when none is. Best by quality (5.3 H3: an upgrade must not
/// keep a lower copy streamed earlier).
Future<({SongCopy copy, File file})?> cachedCopy(
  StreamCache cache,
  List<SongCopy> copies,
) async {
  ({SongCopy copy, File file})? best;
  var bestTier = -1;
  for (final c in copies) {
    if (c.here) continue;
    final f = await cache.finished(streamKey(c));
    if (f == null) continue;
    final t = copyTier(c);
    if (t > bestTier) {
      best = (copy: c, file: f);
      bestTier = t;
    }
  }
  return best;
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
