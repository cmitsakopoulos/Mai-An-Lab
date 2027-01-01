import 'catalogue.dart';
import 'copies.dart';

/// What one device keeps of the shared library (5.0 D.3). Each device has
/// its own, kept on the device (not synced).
///
/// Since 5.3 (H2) each device's *Sync this device* comes down to these:
/// both Mirrors are [KeepMode.all] (Mirror at lower res adds the device's
/// keep format), Independent is [KeepMode.picked]. [KeepMode.own] is from
/// before 5.3, and reads as [KeepMode.picked].
enum KeepMode {
  /// Only what is put on this device; nothing comes on its own.
  own,

  /// The songs marked "Keep on this device" come on their own.
  picked,

  /// Every song comes on its own.
  all;

  static KeepMode parse(Object? v) => switch (v) {
    'all' => all,
    'picked' => picked,
    _ => own,
  };
}

/// Up to [limit] songs this device should hold under [mode] but has no
/// file of, that another device does hold (so they can come): song uids,
/// oldest added first. [device] is this device's catalogue id; [keep] the
/// songs marked to keep here.
///
/// Under [KeepMode.all], a song that looks like one this device already
/// holds waits until the two are joined or told apart ([Catalogue.twinOn]):
/// its file would be a second copy of the same recording, and with both
/// files on both devices nothing would ever join them. A song marked by
/// hand comes as asked; so does [keep] under [KeepMode.picked], but for the
/// songs not in [marked], when that is given: those a rule asks for, such as
/// what another drive holds (5.3).
List<String> wantedHere(
  Catalogue cat, {
  required String device,
  required KeepMode mode,
  Set<String> keep = const {},
  Set<String>? marked,
  int limit = 200,
}) {
  if (mode == KeepMode.own) return const [];
  if (mode == KeepMode.picked && keep.isEmpty) return const [];
  const here =
      'EXISTS (SELECT 1 FROM files f JOIN locations l ON l.id = f.location_id '
      'WHERE f.song_id = s.id AND COALESCE(l.device, l.uid) = ?)';
  const there =
      'EXISTS (SELECT 1 FROM files f JOIN locations l ON l.id = f.location_id '
      'WHERE f.song_id = s.id AND COALESCE(l.device, l.uid) != ?)';
  final out = <String>[];
  if (mode == KeepMode.all) {
    final rows = cat.db.select(
      'SELECT s.id, s.uid FROM songs s WHERE NOT $here AND $there '
      'ORDER BY s.created, s.id',
      [device, device],
    );
    if (rows.isEmpty) return out;
    final coming = <int>{};
    final twin = cat.twinOn(device, also: coming);
    for (final r in rows) {
      if (out.length >= limit) break;
      final id = r['id'] as int;
      if (twin(id)) continue;
      coming.add(id);
      out.add(r['uid'] as String);
    }
    return out;
  }
  final uids = keep.toList();
  final coming = <int>{};
  final twin = marked == null ? null : cat.twinOn(device, also: coming);
  for (var i = 0; i < uids.length && out.length < limit; i += 500) {
    final part = uids.sublist(i, (i + 500).clamp(0, uids.length));
    for (final r in cat.db.select(
      'SELECT s.id, s.uid FROM songs s WHERE s.uid IN '
      '(${List.filled(part.length, '?').join(',')}) '
      'AND NOT $here AND $there ORDER BY s.created, s.id LIMIT ?',
      [...part, device, device, twin == null ? limit - out.length : -1],
    )) {
      if (out.length >= limit) break;
      final uid = r['uid'] as String, id = r['id'] as int;
      if (twin != null && !marked!.contains(uid) && twin(id)) continue;
      coming.add(id);
      out.add(uid);
    }
  }
  return out;
}

/// The last-copy rule (5.0 D.4): what the other devices hold of a song,
/// beside a file here, by device name. A file here may go only when
/// [same] is not empty: another device holds these exact bytes. A copy Mai An
/// made smaller may go too while the lossless file it can be made from again
/// is there ([source]).
class CopiesElsewhere {
  const CopiesElsewhere({
    this.same = const [],
    this.source = const [],
    this.unchecked = const [],
    this.other = const [],
  });

  /// Devices holding a file with the same hash.
  final List<String> same;

  /// Devices and drives holding a lossless file of the song; only looked at
  /// for a smaller copy Mai An made.
  final List<String> source;

  /// Devices holding a file not hashed yet (none of theirs matches).
  final List<String> unchecked;

  /// Devices holding only other bytes: another version, or tags written
  /// there.
  final List<String> other;

  /// The file here may go.
  bool get safe => same.isNotEmpty || source.isNotEmpty;

  /// No other device holds any file of the song.
  bool get only => same.isEmpty && unchecked.isEmpty && other.isEmpty;

  factory CopiesElsewhere.fromJson(Map<String, Object?> j) {
    List<String> names(Object? v) => [
      if (v is List)
        for (final n in v)
          if (n is String) n,
    ];
    return CopiesElsewhere(
      same: names(j['same']),
      source: names(j['source']),
      unchecked: names(j['unchecked']),
      other: names(j['other']),
    );
  }

  Map<String, Object?> toJson() => {
    'safe': safe,
    'only': only,
    'same': same,
    if (source.isNotEmpty) 'source': source,
    'unchecked': unchecked,
    'other': other,
  };
}

/// The other devices' files of song [songId], weighed against the bytes of
/// the file here ([sha256]; null when it couldn't be read, so nothing is
/// the same). [device] is this device's catalogue id. [known] adds hashes
/// learnt just now, by device id, for files whose hash hasn't come by sync
/// yet (a phone asked over the link).
///
/// Under 5.2 C7, a lossy copy on another device never counts as a copy of a
/// lossless file for the last-copy rule: when the local file is lossless
/// ([lossless], or inferred from this device's file rows), remote files with
/// a lossy codec are never treated as [CopiesElsewhere.same] or
/// [CopiesElsewhere.unchecked].
///
/// [drives] are the other drives of this device that are connected now, by
/// location id: what they hold counts as elsewhere, each by its own name
/// (5.3). [made]: the file is a smaller copy Mai An made.
CopiesElsewhere copiesElsewhere(
  Catalogue cat,
  int songId,
  String? sha256, {
  required String device,
  Map<String, Set<String>> known = const {},
  bool? lossless,
  Set<int> drives = const {},
  bool made = false,
}) {
  final localLossless =
      lossless ?? _localFileIsLossless(cat, songId, sha256, device: device);
  final byDevice =
      <
        String,
        ({
          String name,
          List<({String? sha, bool knownLossy, bool lossless})> files,
        })
      >{};
  for (final r in cat.db.select(
    "SELECT CASE WHEN COALESCE(l.device, l.uid) = ? THEN 'loc:' || l.id "
    'ELSE COALESCE(l.device, l.uid) END AS dev, '
    'CASE WHEN COALESCE(l.device, l.uid) = ? THEN l.name '
    'ELSE COALESCE(d.name, l.name) END AS name, f.sha256 AS sha, '
    'f.codec AS codec, f.bit_depth AS bit_depth '
    'FROM files f JOIN locations l ON l.id = f.location_id '
    'LEFT JOIN devices d ON d.uid = l.device '
    'WHERE f.song_id = ? AND (COALESCE(l.device, l.uid) != ? '
    'OR l.id IN (${drives.join(',')})) '
    'ORDER BY name, dev',
    [device, device, songId, device],
  )) {
    final dev = r['dev'] as String;
    final codec = '${r['codec'] ?? ''}'.trim();
    final knownLossy = codec.isNotEmpty && !isLosslessFile(r);
    byDevice
        .putIfAbsent(dev, () => (name: r['name'] as String, files: []))
        .files
        .add((
          sha: r['sha'] as String?,
          knownLossy: knownLossy,
          lossless: isLosslessFile(r),
        ));
  }
  final same = <String>[], unchecked = <String>[], other = <String>[];
  final source = <String>[];
  for (final MapEntry(key: dev, value: v) in byDevice.entries) {
    if (made && !localLossless && v.files.any((f) => f.lossless)) {
      source.add(v.name);
    }
    final eligible = localLossless
        ? [
            for (final f in v.files)
              if (!f.knownLossy) f,
          ]
        : v.files;
    if (eligible.isEmpty) {
      other.add(v.name);
      continue;
    }
    final learnt = known[dev] ?? const <String>{};
    final shas = [for (final f in eligible) f.sha];
    if (sha256 != null && (shas.contains(sha256) || learnt.contains(sha256))) {
      same.add(v.name);
    } else if (shas.contains(null) && learnt.isEmpty) {
      unchecked.add(v.name);
    } else {
      other.add(v.name);
    }
  }
  return CopiesElsewhere(
    same: same,
    source: source,
    unchecked: unchecked,
    other: other,
  );
}

bool _localFileIsLossless(
  Catalogue cat,
  int songId,
  String? sha256, {
  required String device,
}) {
  final rows = cat.db.select(
    'SELECT f.sha256, f.codec, f.bit_depth FROM files f '
    'JOIN locations l ON l.id = f.location_id '
    'WHERE f.song_id = ? AND COALESCE(l.device, l.uid) = ?',
    [songId, device],
  );
  if (rows.isEmpty) return false;
  if (sha256 != null) {
    final matched = [
      for (final r in rows)
        if (r['sha256'] == sha256) r,
    ];
    if (matched.isNotEmpty) return matched.any(isLosslessFile);
  }
  return rows.any(isLosslessFile);
}

const _sqlLosslessRow =
    "(UPPER(COALESCE({r}.codec, '')) IN ('FLAC', 'WAV', 'AIFF', 'AIF', 'ALAC', 'APE', 'WV') "
    "OR (UPPER(COALESCE({r}.codec, '')) IN ('M4A', 'MP4') AND {r}.bit_depth IS NOT NULL))";

String _sqlNotKnownLossy(String r) =>
    "(COALESCE(TRIM($r.codec), '') = '' OR ${_sqlLosslessRow.replaceAll('{r}', r)})";

/// One of this device's files, as Free up space (5.0 D.5) would take it.
typedef FreeUpFile = ({
  int songId,
  String uid,
  int fileId,
  String path,
  int size,
});

/// Free up space (5.0 D.5): this device's files of songs another device
/// also holds, in the order they would go: the song played longest ago
/// first (a play on any device counts; a song never played goes by when
/// its file came here). Songs in [keep] (marked "Keep on this device") are
/// passed over. Lossless files here are skipped when other devices only hold
/// lossy copies (5.2 C7). Whether a file may really go is the last-copy
/// rule's ([copiesElsewhere]), asked file by file when it is removed.
/// [device] is this device's catalogue id; at most [limit] files.
///
/// For one drive of it (5.3): its folders' location ids are [at], and the
/// other drives connected now are [drives], which count as elsewhere.
List<FreeUpFile> freeUpOrder(
  Catalogue cat, {
  required String device,
  Set<String> keep = const {},
  int limit = 2000,
  Set<int>? at,
  Set<int> drives = const {},
}) => [
  for (final r in cat.db.select(
    'SELECT f.id, f.song_id, f.path, COALESCE(f.size, 0) AS size, s.uid, '
    'COALESCE((SELECT MAX(p.at) FROM plays p WHERE p.song_id = f.song_id), '
    'f.added) AS last '
    'FROM files f JOIN locations l ON l.id = f.location_id '
    'JOIN songs s ON s.id = f.song_id '
    'WHERE COALESCE(l.device, l.uid) = ? '
    '${at == null ? '' : 'AND l.id IN (${at.join(',')}) '}AND EXISTS ('
    'SELECT 1 FROM files g JOIN locations m ON m.id = g.location_id '
    'WHERE g.song_id = f.song_id AND (COALESCE(m.device, m.uid) != ? '
    'OR m.id IN (${drives.join(',')})) '
    'AND (NOT ${_sqlLosslessRow.replaceAll('{r}', 'f')} OR ${_sqlNotKnownLossy('g')})) '
    'ORDER BY last, f.id LIMIT ?',
    [device, device, limit + keep.length],
  ))
    if (!keep.contains(r['uid']))
      (
        songId: r['song_id'] as int,
        uid: r['uid'] as String,
        fileId: r['id'] as int,
        path: r['path'] as String,
        size: r['size'] as int,
      ),
].take(limit).toList();

/// How much music this device holds (bytes, files), for Free up space.
({int bytes, int files}) musicHere(Catalogue cat, {required String device}) {
  final r = cat.db.select(
    'SELECT COALESCE(SUM(f.size), 0) AS b, COUNT(*) AS n FROM files f '
    'JOIN locations l ON l.id = f.location_id '
    'WHERE COALESCE(l.device, l.uid) = ?',
    [device],
  ).first;
  return (bytes: r['b'] as int, files: r['n'] as int);
}
