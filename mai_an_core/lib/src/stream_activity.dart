import 'dart:collection';
import 'dart:math' as math;

/// One active stream shown on the Network pages (5.0 D2.10): which song,
/// from which device to which, how much has moved and how fast.
class ActiveStream {
  const ActiveStream({
    required this.id,
    required this.song,
    this.artist,
    required this.from,
    required this.to,
    this.format,
    required this.bytes,
    this.total,
    required this.rate,
    required this.at,
  });

  factory ActiveStream.fromJson(Map<String, Object?> j) => ActiveStream(
    id: '${j['id'] ?? ''}',
    song: '${j['song'] ?? ''}',
    artist: j['artist'] as String?,
    from: '${j['from'] ?? ''}',
    to: '${j['to'] ?? ''}',
    format: j['format'] as String?,
    bytes: (j['bytes'] as num?)?.toInt() ?? 0,
    total: (j['total'] as num?)?.toInt(),
    rate: (j['rate'] as num?)?.toInt() ?? 0,
    at: (j['at'] as num?)?.toInt() ?? 0,
  );

  final String id;
  final String song;
  final String? artist;
  final String from;
  final String to;
  final String? format;

  /// Bytes moved over the network for this stream.
  final int bytes;

  /// File size in bytes, when known.
  final int? total;

  /// Transfer speed in bytes per second.
  final int rate;

  /// When bytes last moved (epoch ms).
  final int at;

  Map<String, Object?> toJson() => {
    'id': id,
    'song': song,
    'artist': ?artist,
    'from': from,
    'to': to,
    'format': ?format,
    'bytes': bytes,
    'total': ?total,
    'rate': rate,
    'at': at,
  };
}

/// Tracks songs streaming between devices right now (5.0 D2.10): each
/// stream keeps a rolling rate over [window] and stays listed for [hold]
/// after its last chunk so bursty range reads don't flicker away between
/// chunks.
class StreamActivity {
  StreamActivity({
    this.window = const Duration(seconds: 5),
    this.hold = const Duration(seconds: 15),
    int Function()? now,
  }) : _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// Both ends of the same transfer report the same id.
  static String idFor(String key, String destination) => '$key:$destination';

  final Duration window;
  final Duration hold;
  final int Function() _now;
  final _entries = <String, _ActiveEntry>{};

  /// Records [bytes] moved for stream [id]. [durationMs] is how long that
  /// chunk took, used so even a single burst reports a real speed.
  void record({
    required String id,
    required String song,
    String? artist,
    required String from,
    required String to,
    String? format,
    required int bytes,
    int? total,
    int? durationMs,
  }) {
    if (bytes <= 0) return;
    final t = _now();
    _prune(t);
    var e = _entries[id];
    if (e == null) {
      e = _entries[id] = _ActiveEntry(
        id: id,
        song: song,
        artist: artist,
        from: from,
        to: to,
        format: format,
        total: total,
        at: t,
      );
    } else {
      if (song.isNotEmpty) e.song = song;
      if (artist != null && artist.isNotEmpty) e.artist = artist;
      if (from.isNotEmpty) e.from = from;
      if (to.isNotEmpty) e.to = to;
      if (format != null && format.isNotEmpty) e.format = format;
      if (total != null && total > 0) e.total = total;
      e.at = t;
    }
    e.bytes += bytes;
    final cutoff = t - window.inMilliseconds;
    e.pruneSamples(cutoff);
    e.samples.add((at: t, bytes: bytes, durMs: math.max(durationMs ?? 0, 1)));
  }

  /// Streams that moved bytes within [hold], newest first.
  List<ActiveStream> active() {
    final t = _now();
    _prune(t);
    final list = [
      for (final e in _entries.values) e.snapshot(t, t - window.inMilliseconds),
    ];
    list.sort((a, b) {
      final byTime = b.at.compareTo(a.at);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    });
    return list;
  }

  void _prune(int t) {
    final cutoff = t - hold.inMilliseconds;
    _entries.removeWhere((_, e) => e.at < cutoff);
  }
}

class _ActiveEntry {
  _ActiveEntry({
    required this.id,
    required this.song,
    required this.artist,
    required this.from,
    required this.to,
    required this.format,
    required this.total,
    required this.at,
  });

  final String id;
  String song;
  String? artist;
  String from;
  String to;
  String? format;
  int bytes = 0;
  int at;
  int? total;
  final samples = Queue<({int at, int bytes, int durMs})>();

  void pruneSamples(int cutoff) {
    while (samples.isNotEmpty && samples.first.at < cutoff) {
      samples.removeFirst();
    }
  }

  ActiveStream snapshot(int now, int cutoff) {
    pruneSamples(cutoff);
    final transferred = samples.fold<int>(0, (n, s) => n + s.bytes);
    final span = samples.isEmpty
        ? 1
        : math.max(1, now - samples.first.at + samples.first.durMs);
    return ActiveStream(
      id: id,
      song: song,
      artist: artist,
      from: from,
      to: to,
      format: format,
      bytes: bytes,
      total: total,
      rate: (transferred * 1000 / span).round(),
      at: at,
    );
  }
}
