import 'catalogue.dart';
import 'copies.dart';
import 'formats.dart';
import 'layout.dart';
import 'song_stream.dart';

// ── One fill loop on the stream path (5.3 H3) ──
//
// Each device fills what its Sync choice wants by streaming each song
// whole into its stream cache and keeping it from there. What it wants:
// the songs it has no file of, and the songs it holds only as a kept copy
// below the quality the choice asks for (a copy kept at AAC 192, then the
// choice went to AAC 256 or to Mirror). A copy above the choice is not
// made smaller on its own: that lets go of bytes, so it is the Convert
// copies action, with its own question.

/// Why a song is filled.
enum FillWhy {
  /// This device has no file of it.
  missing,

  /// This device holds it only as a kept copy below what its choice asks
  /// for, and another device holds a better one.
  better,
}

/// A song to fill, and the kept copies here the new one replaces once it
/// is in ([replaces]: file ids).
class FillWant {
  const FillWant(this.uid, this.why, {this.replaces = const []});
  final String uid;
  final FillWhy why;
  final List<int> replaces;

  @override
  String toString() => 'FillWant($uid, ${why.name}, $replaces)';
}

/// Where this device keeps the songs it got from the others: the files of
/// [location] whose path starts with [prefix] (the phone's download
/// folder, the computer's receive folder). Only those are replaced for
/// quality; the device's own files never are.
class KeptArea {
  const KeptArea(this.location, [this.prefix = '']);
  final int location;
  final String prefix;
}

/// A comparable quality number for a file's facts: lossy files by their
/// kbps, Opus as the AAC it sounds like, lossless ones above every lossy
/// one, by bit depth then sample rate.
int fileTier(Map<String, Object?> q) {
  if (isLosslessFile(q)) {
    return _lossless(
      (q['bit_depth'] as num?)?.toInt() ?? 16,
      (q['sample_rate'] as num?)?.toInt() ?? 44100,
    );
  }
  final kbps = (q['bitrate'] as num?)?.toInt() ?? 0;
  return audioFormatOf(q) == 'opus' ? _likeAac(kbps) : kbps;
}

/// Opus 192 sounds about like AAC at 256.
int _likeAac(int opusKbps) => opusKbps * 4 ~/ 3;

/// [fileTier] of copy [c].
int copyTier(SongCopy c) => fileTier({
  'codec': c.codec,
  'bitrate': c.bitrate,
  'sample_rate': c.sampleRate,
  'bit_depth': c.bitDepth,
});

/// [fileTier] of what format [f] makes; the original is above everything.
int formatTier(FormatProfile f) {
  if (!f.transcodes) return 1 << 40;
  if (f.isOpus) return _likeAac(f.bitrateKbps!);
  if (f.isLossy) return f.bitrateKbps ?? 256;
  return _lossless(f.bitDepth ?? 16, f.sampleRate ?? f.maxSampleRate ?? 44100);
}

/// The [fileTier] every lossless file is at or above.
const losslessTier = 1 << 30;

int _lossless(int bits, int rate) => (1 << 30) + bits * 100000 + rate ~/ 10;

/// Whether quality [a] is clearly above [b]: lossy bitrates within 15% are
/// the same (encoders land near their target).
bool clearlyAbove(int a, int b) {
  if (a >= 1 << 30 || b >= 1 << 30) return a > b;
  return a > b * 1.15;
}

/// Whether converting a file with facts [q] to [f] makes it smaller:
/// [f] converts, and the file is clearly above what [f] makes, whatever its
/// type. The quality chosen is the most that is sent: an MP3 of 320 kbps is
/// twice the data of the Opus 160 somebody asked for. A file at or under it
/// goes as it is, for a conversion would only lose.
/// A lossless file whose bit depth or sample rate isn't known yet counts
/// as above a lossless [f]: converting one that wasn't costs time, not
/// quality.
bool aboveFormat(Map<String, Object?> q, FormatProfile f) {
  if (!f.transcodes) return false;
  if (!f.isLossy &&
      isLosslessFile(q) &&
      (q['bit_depth'] == null || q['sample_rate'] == null)) {
    return true;
  }
  return clearlyAbove(fileTier(q), formatTier(f));
}

/// Whether a device that keeps its songs as [f] has a file with facts [q]
/// converted: one above [f], as when it streams. The device it comes from
/// keeps its own.
bool convertsToKeep(Map<String, Object?> q, FormatProfile f) =>
    aboveFormat(q, f);

/// Whether a kept file with facts [old], which the fill just replaced by a
/// better copy kept as [keptAs], may be deleted: a lossy one may; a
/// lossless one only when what is kept now is clearly above it, so the
/// song never loses its lossless copy here.
bool mayDropReplaced(Map<String, Object?> old, FormatProfile keptAs) =>
    !isLosslessFile(old) || clearlyAbove(formatTier(keptAs), fileTier(old));

/// The format a streamed variant names (`as=`): a device format's wire,
/// or `aac256` (5.3 R7). Null for none or one that doesn't convert.
FormatProfile? variantFormat(String? as) {
  if (as == null || as.isEmpty) return null;
  final f = as == 'aac256' ? FormatProfile.aac256 : FormatProfile.tryParse(as);
  return f != null && f.transcodes ? f : null;
}

/// What this device should fill under [mode] (5.0 D.3) with its keep
/// format [target] (5.3 H2: original unless Mirror at lower res): first
/// the songs it has no file of ([wantedHere]), then, when [kept] says
/// where its kept copies are, the songs it holds only as kept copies
/// clearly below the goal (the target, or the best another device holds
/// when that is lower). [picked] are the songs with a quality of their own,
/// which goes before [target]. At most [limit].
List<FillWant> fillWanted(
  Catalogue cat, {
  required String device,
  required KeepMode mode,
  Set<String> keep = const {},
  FormatProfile target = FormatProfile.original,
  Map<String, FormatProfile> picked = const {},
  Set<String>? marked,
  KeptArea? kept,
  int limit = 200,
}) {
  final out = [
    for (final u in wantedHere(
      cat,
      device: device,
      mode: mode,
      keep: keep,
      marked: marked,
      limit: limit,
    ))
      FillWant(u, FillWhy.missing),
  ];
  if (kept == null || out.length >= limit) return out;
  if (mode == KeepMode.own) return out;
  if (mode == KeepMode.picked && keep.isEmpty) return out;
  final like = '${_escapeLike(kept.prefix)}%';
  final rows = cat.db.select(
    'SELECT s.uid, f.id, f.location_id, f.path, f.codec, f.bitrate, '
    'f.sample_rate, f.bit_depth, COALESCE(l.device, l.uid) AS d '
    'FROM files f JOIN songs s ON s.id = f.song_id '
    'JOIN locations l ON l.id = f.location_id '
    'WHERE f.song_id IN (SELECT k.song_id FROM files k '
    "WHERE k.location_id = ? AND k.path LIKE ? ESCAPE '\\') "
    'ORDER BY s.created, s.id',
    [kept.location, like],
  );
  final bySong = <String, List<Map<String, Object?>>>{};
  for (final r in rows) {
    (bySong[r['uid'] as String] ??= []).add(r);
  }
  for (final MapEntry(key: uid, value: files) in bySong.entries) {
    if (out.length >= limit) break;
    if (mode == KeepMode.picked && !keep.contains(uid)) continue;
    var hereTier = -1, thereTier = -1;
    final replaces = <int>[];
    var own = false;
    for (final f in files) {
      final t = fileTier(f);
      if (f['d'] == device) {
        final isKept =
            f['location_id'] == kept.location &&
            (f['path'] as String).startsWith(kept.prefix);
        if (!isKept) {
          own = true;
          break;
        }
        replaces.add(f['id'] as int);
        if (t > hereTier) hereTier = t;
      } else if (t > thereTier) {
        thereTier = t;
      }
    }
    // The device's own file stays as it is; nothing better elsewhere: done.
    if (own || replaces.isEmpty || thereTier < 0) continue;
    final goalCap = formatTier(picked[uid] ?? target);
    final goal = thereTier < goalCap ? thereTier : goalCap;
    if (clearlyAbove(goal, hereTier)) {
      out.add(FillWant(uid, FillWhy.better, replaces: replaces));
    }
  }
  return out;
}

/// How many songs this device holds only as lossless kept copies clearly
/// above [target]: what Convert copies would make smaller (5.3 H3). Zero when
/// [target] keeps the original.
int keptAbove(
  Catalogue cat, {
  required String device,
  required KeptArea kept,
  required FormatProfile target,
}) {
  if (!target.transcodes) return 0;
  final like = '${_escapeLike(kept.prefix)}%';
  var n = 0;
  final seen = <int>{};
  for (final f in cat.db.select(
    'SELECT f.song_id, f.codec, f.bitrate, f.sample_rate, f.bit_depth '
    'FROM files f JOIN locations l ON l.id = f.location_id '
    "WHERE f.location_id = ? AND f.path LIKE ? ESCAPE '\\' "
    'AND COALESCE(l.device, l.uid) = ?',
    [kept.location, like, device],
  )) {
    if (isLosslessFile(f) &&
        convertsToKeep(f, target) &&
        seen.add(f['song_id'] as int)) {
      n++;
    }
  }
  return n;
}

String _escapeLike(String s) =>
    s.replaceAll('\\', '\\\\').replaceAll('%', '\\%').replaceAll('_', '\\_');

/// The facts of [c] once converted to [f]: no hash (each encoder's bytes
/// differ), the format's codec and rate, the path's extension changed.
SongCopy convertedCopy(SongCopy c, FormatProfile f) {
  final dot = c.path.lastIndexOf('.');
  final stem = dot > c.path.lastIndexOf('/')
      ? c.path.substring(0, dot)
      : c.path;
  final rate = c.sampleRate;
  final cap = f.sampleRate ?? f.maxSampleRate;
  return SongCopy(
    fileId: c.fileId,
    songId: c.songId,
    device: c.device,
    deviceName: c.deviceName,
    path: '$stem.${f.extension ?? 'm4a'}',
    location: c.location,
    locationKind: c.locationKind,
    locationUid: c.locationUid,
    root: c.root,
    codec: f.codec ?? 'FLAC',
    bitrate: f.isLossy ? f.bitrateKbps : null,
    sampleRate: f.isOpus || rate == null || cap == null || rate <= cap
        ? (f.isOpus ? cap : rate)
        : cap,
    bitDepth: f.isLossy ? null : f.bitDepth,
    duration: c.duration,
    here: c.here,
  );
}

/// [StreamPlan.key] of a fill's copy of [c] converted to [f].
String fillKey(SongCopy c, FormatProfile f) =>
    StreamPlan(copy: c, variant: f.wire, toKeep: true).key;

/// How one song is filled (5.3 H3): the best copy a connected device
/// holds; when [target] would make that copy smaller and its device can
/// convert, that device's converted copy (fewer bytes over the link),
/// else the copy as it is from every device with those bytes (the
/// receiver converts when it keeps it). Throws [StreamFailed] when no
/// connected device holds one.
StreamPlan planFill(
  List<SongCopy> copies, {
  required List<StreamDevice> devices,
  FormatProfile target = FormatProfile.original,
  Set<String>? can,
}) {
  final elsewhere = [
    for (final c in copies)
      if (!c.here) c,
  ];
  final connected = {
    for (final d in devices)
      if (d.connected) d.uid,
  };
  final pick = pickCopy(
    elsewhere,
    reachable: connected,
    can: can,
    present: (_) => false,
  );
  final c = pick.copy;
  if (c == null) {
    if (elsewhere.isEmpty) {
      throw const StreamFailed('No other device has a file of this song');
    }
    // Held elsewhere but out of reach now: the next round asks again.
    throw StreamNotNow(pick.why ?? 'No device that has it is reachable now');
  }
  final byUid = {for (final d in devices) d.uid: d};
  final holder = byUid[c.device];
  final q = {
    'codec': c.codec,
    'bitrate': c.bitrate,
    'sample_rate': c.sampleRate,
    'bit_depth': c.bitDepth,
  };
  if (holder?.fetchConverted case final conv? when convertsToKeep(q, target)) {
    return StreamPlan(
      copy: c,
      variant: target.wire,
      toKeep: true,
      sources: [
        RangeSource(
          holder!.uid,
          holder.name,
          (s, n) => conv(c, s, n, target.wire),
          converts: true,
        ),
      ],
    );
  }
  final same = [
    c,
    if (c.sha case final sha? when sha.isNotEmpty)
      for (final o in elsewhere)
        if (o != c && o.sha == sha && byUid.containsKey(o.device)) o,
  ];
  final tail = same.skip(1).toList()
    ..sort(
      (a, b) =>
          (byUid[b.device]!.connected ? 1 : 0) -
          (byUid[a.device]!.connected ? 1 : 0),
    );
  return StreamPlan(
    copy: c,
    sources: [
      for (final o in [c, ...tail])
        if (byUid[o.device] case final d?)
          RangeSource(d.uid, d.name, (s, n) => d.fetch(o, s, n)),
    ],
  );
}
