import 'catalogue.dart';
import 'copies.dart';
import 'fill.dart';
import 'formats.dart';
import 'layout.dart';

// ── What a device's choice comes to, in songs and bytes ──
//
// The choice of what a device keeps, and in which quality, says beforehand
// how much room each quality takes, and afterwards how far it is. A song
// already on the device in a larger file is only counted here; swapping it
// for a smaller copy is asked for apart, and needs a computer that holds
// the lossless file the copy is made from.

/// A file on this device that a smaller copy can take the place of: made
/// from the lossless file ([from]) a computer holds of the same song.
class SwapWant {
  const SwapWant({
    required this.uid,
    required this.path,
    required this.size,
    required this.duration,
    required this.from,
  });

  final String uid, path;
  final int size;
  final double duration;

  /// The devices holding a lossless file of it.
  final List<String> from;

  Map<String, Object?> toJson() => {
    'uid': uid,
    'path': path,
    'size': size,
    'duration': duration,
    'from': from,
  };

  factory SwapWant.fromJson(Map<String, Object?> j) => SwapWant(
    uid: j['uid']! as String,
    path: j['path']! as String,
    size: j['size']! as int,
    duration: (j['duration']! as num).toDouble(),
    from: [for (final d in j['from']! as List) '$d'],
  );
}

/// What a device holds and what its choice asks for.
class KeepLook {
  const KeepLook({
    this.songs = 0,
    this.bytes = 0,
    this.done = 0,
    this.stays = 0,
    this.coming = 0,
    this.swap = const [],
    this.saves = 0,
    this.sizes = const {},
    this.comes = const {},
  });

  /// The songs the choice covers: every one, or those here and marked.
  final int songs;

  /// What the files here take.
  final int bytes;

  /// Songs here at the quality chosen, or smaller already.
  final int done;

  /// Songs here in a larger file that stays: no computer holds a lossless
  /// file of the same recording.
  final int stays;

  /// Songs wanted here that another device has yet to send.
  final int coming;

  /// Songs here in a larger file that a smaller copy can replace, the ones
  /// that free the most first, and about how many bytes that frees.
  final List<SwapWant> swap;
  final int saves;

  /// About what the songs take in each quality, by its wire. A song whose
  /// best file is at or under it counts as that file.
  final Map<String, int> sizes;

  /// The same for the songs [coming] alone: the room they will take.
  final Map<String, int> comes;

  Map<String, Object?> toJson() => {
    'songs': songs,
    'bytes': bytes,
    'done': done,
    'stays': stays,
    'coming': coming,
    'swap': [for (final w in swap) w.toJson()],
    'saves': saves,
    'sizes': sizes,
    'comes': comes,
  };

  factory KeepLook.fromJson(Map<String, Object?> j) => KeepLook(
    songs: j['songs'] as int? ?? 0,
    bytes: j['bytes'] as int? ?? 0,
    done: j['done'] as int? ?? 0,
    stays: j['stays'] as int? ?? 0,
    coming: j['coming'] as int? ?? 0,
    swap: [
      for (final w in j['swap'] as List? ?? const [])
        SwapWant.fromJson((w as Map).cast()),
    ],
    saves: j['saves'] as int? ?? 0,
    sizes: {
      for (final e in (j['sizes'] as Map? ?? const {}).entries)
        '${e.key}': e.value as int,
    },
    comes: {
      for (final e in (j['comes'] as Map? ?? const {}).entries)
        '${e.key}': e.value as int,
    },
  );
}

/// Two files of the same recording are this close in length, in seconds.
const _sameLength = 2.0;

/// A smaller copy is worth it when it takes less than this of the file.
const _worthIt = .85;

/// 16-bit FLAC, on average.
const _cdKbps = 900;

int? _bytesAs(FormatProfile f, double? seconds) => seconds == null
    ? null
    : (seconds * (f.isLossy ? f.bitrateKbps ?? 256 : _cdKbps) * 125).round();

/// About how many bytes a file with facts [q] (codec, bitrate, sample_rate,
/// bit_depth, size, duration) takes on a device that keeps its songs as [f]:
/// its own size when it is kept as it is. 0 when nobody knows.
int keptBytes(Map<String, Object?> q, FormatProfile f) {
  final size = q['size'] as int? ?? 0;
  final as = convertsToKeep(q, f)
      ? _bytesAs(f, (q['duration'] as num?)?.toDouble())
      : null;
  // An estimate is never above the file it is made from.
  return as == null || (size > 0 && as > size) ? size : as;
}

/// Whether a file with facts [q] is clearly larger than the copy [f] makes
/// of its song.
bool _larger(Map<String, Object?> q, FormatProfile f) {
  if (!f.transcodes) return false;
  if (isLosslessFile(q)) return aboveFormat(q, f);
  if (!f.isLossy) return false;
  final size = q['size'] as int?;
  final as = _bytesAs(f, (q['duration'] as num?)?.toDouble());
  return size != null && as != null && as < size * _worthIt;
}

/// The [KeepLook] of [device] (its catalogue id) keeping [mode] and [keep]
/// as [target], with a size for each of [formats].
KeepLook keepLook(
  Catalogue cat, {
  required String device,
  required KeepMode mode,
  Set<String> keep = const {},
  FormatProfile target = FormatProfile.original,
  List<FormatProfile> formats = FormatProfile.deviceFormats,
}) {
  var songs = 0, bytes = 0, done = 0, stays = 0, coming = 0, saves = 0;
  final swap = <(int, SwapWant)>[];
  final sizes = {for (final f in formats) f: 0};
  final comes = {for (final f in formats) f: 0};

  void song(String uid, List<Map<String, Object?>> files) {
    final here = [
      for (final f in files)
        if (f['d'] == device) f,
    ];
    if (mode != KeepMode.all && here.isEmpty && !keep.contains(uid)) return;
    songs++;
    for (final f in here) {
      bytes += f['size'] as int? ?? 0;
    }
    final best = files.reduce((a, b) => fileTier(b) > fileTier(a) ? b : a);
    for (final f in formats) {
      final n = keptBytes(best, f);
      sizes[f] = sizes[f]! + n;
      if (here.isEmpty) comes[f] = comes[f]! + n;
    }
    if (here.isEmpty) {
      coming++;
      return;
    }
    if (!here.any((f) => _larger(f, target))) {
      done++;
      return;
    }
    final mine = here.first;
    final length = (mine['duration'] as num?)?.toDouble();
    final from = {
      if (here.length == 1 && length != null)
        for (final f in files)
          if (f['d'] != device &&
              f['kind'] != 'phone' &&
              isLosslessFile(f) &&
              convertsToKeep(f, target) &&
              f['duration'] != null &&
              ((f['duration']! as num) - length).abs() <= _sameLength)
            '${f['d']}',
    };
    if (from.isEmpty) {
      stays++;
      return;
    }
    final was = mine['size'] as int? ?? 0;
    final frees = was - (_bytesAs(target, length) ?? was);
    if (frees > 0) saves += frees;
    swap.add((
      frees,
      SwapWant(
        uid: uid,
        path: mine['path']! as String,
        size: was,
        duration: length!,
        from: from.toList(),
      ),
    ));
  }

  String? now;
  var files = <Map<String, Object?>>[];
  for (final r in cat.db.select(
    'SELECT s.uid, f.path, f.codec, f.bitrate, f.sample_rate, f.bit_depth, '
    'f.size, f.duration, l.kind, COALESCE(l.device, l.uid) AS d '
    'FROM files f JOIN songs s ON s.id = f.song_id '
    'JOIN locations l ON l.id = f.location_id ORDER BY f.song_id, f.id',
  )) {
    final uid = r['uid'] as String;
    if (uid != now) {
      if (now != null) song(now, files);
      now = uid;
      files = [];
    }
    files.add(r);
  }
  if (now != null) song(now, files);

  swap.sort((a, b) => b.$1.compareTo(a.$1));
  return KeepLook(
    songs: songs,
    bytes: bytes,
    done: done,
    stays: stays,
    coming: coming,
    swap: [for (final (_, w) in swap) w],
    saves: saves,
    sizes: {for (final e in sizes.entries) e.key.wire: e.value},
    comes: {for (final e in comes.entries) e.key.wire: e.value},
  );
}
