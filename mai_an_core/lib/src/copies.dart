import 'catalogue.dart';
import 'household.dart';
import 'roles.dart';

/// Which copy of a song plays (5.0 D2.3): one rule for every device.
///
/// A song may have files on several devices: the phone, a Companion, the
/// server. [copiesOf] lists them all from the catalogue (every device
/// holds every file row); [pickCopy] chooses one for the device that
/// plays, by a [CopyRule], and says why each other copy was passed over.

const _lossless = {'FLAC', 'WAV', 'AIFF', 'AIF', 'ALAC', 'APE', 'WV'};

/// The format a player has to decode, by the names the players use
/// (`flac`, `mp3`, `aac`, `alac`, `ogg`, `opus`, `wav`, `aiff`).
String audioFormatOf(Map<String, Object?> f) {
  final c = '${f['codec'] ?? ''}'.toUpperCase();
  return switch (c) {
    'FLAC' => 'flac',
    'MP3' => 'mp3',
    'M4A' ||
    'MP4' ||
    'AAC' ||
    'ALAC' => f['bit_depth'] != null || c == 'ALAC' ? 'alac' : 'aac',
    'OGG' || 'OGA' => 'ogg',
    'OPUS' => 'opus',
    'WAV' => 'wav',
    'AIFF' || 'AIF' => 'aiff',
    _ => c.toLowerCase(),
  };
}

bool isLosslessFile(Map<String, Object?> f) =>
    _lossless.contains('${f['codec'] ?? ''}'.toUpperCase()) ||
    audioFormatOf(f) == 'alac';

/// Best first: lossless, then bitrate, then sample rate.
int qualityRank(Map<String, Object?> f) =>
    (isLosslessFile(f) ? 1 << 30 : 0) +
    (((f['bitrate'] as num?)?.toInt() ?? 0) << 8) +
    (((f['sample_rate'] as num?)?.toInt() ?? 0) >> 10);

/// A short name for a copy's quality: "FLAC 24/96", "MP3 320".
String qualityLabel(Map<String, Object?> f) {
  final fmt = audioFormatOf(f).toUpperCase();
  if (isLosslessFile(f)) {
    final bits = (f['bit_depth'] as num?)?.toInt();
    final rate = (f['sample_rate'] as num?)?.toInt();
    if (bits != null && rate != null) {
      final k = rate / 1000;
      final ks = k == k.roundToDouble() ? '${k.round()}' : k.toStringAsFixed(1);
      return '$fmt $bits/$ks';
    }
    return fmt;
  }
  final kbps = (f['bitrate'] as num?)?.toInt();
  final name = fmt == 'OPUS' ? 'Opus' : fmt;
  return kbps == null || kbps <= 0 ? name : '$name $kbps';
}

/// One file of a song, on one device.
class SongCopy {
  const SongCopy({
    required this.fileId,
    required this.songId,
    required this.device,
    required this.deviceName,
    required this.path,
    required this.location,
    required this.locationKind,
    this.locationUid = '',
    this.root,
    this.codec,
    this.bitrate,
    this.sampleRate,
    this.bitDepth,
    this.size,
    this.duration,
    this.sha,
    this.here = false,
  });

  factory SongCopy.fromRow(Map<String, Object?> r, {required String here}) =>
      SongCopy(
        fileId: r['id'] as int,
        songId: r['song_id'] as int,
        device: '${r['dev']}',
        deviceName: '${r['device_name'] ?? r['location'] ?? ''}',
        path: r['path'] as String,
        location: '${r['location'] ?? ''}',
        locationKind: '${r['kind'] ?? ''}',
        locationUid: '${r['loc_uid'] ?? ''}',
        root: r['root'] as String?,
        codec: r['codec'] as String?,
        bitrate: (r['bitrate'] as num?)?.toInt(),
        sampleRate: (r['sample_rate'] as num?)?.toInt(),
        bitDepth: (r['bit_depth'] as num?)?.toInt(),
        size: (r['size'] as num?)?.toInt(),
        duration: (r['duration'] as num?)?.toDouble(),
        sha: r['sha256'] as String?,
        here: '${r['dev']}' == here,
      );

  final int fileId, songId;

  /// The catalogue id of the device holding it, and its name.
  final String device, deviceName;

  /// Its path in its location, the location's name and kind (`phone`,
  /// `folder`, `drive`), and the location's root on its own device.
  final String path, location, locationKind;

  /// Its location's catalogue id: with [path], the file's name on every
  /// device (how another device asks for it, D2.4).
  final String locationUid;
  final String? root;
  final String? codec;
  final int? bitrate, sampleRate, bitDepth, size;
  final double? duration;
  final String? sha;

  /// Whether it is on the device asking.
  final bool here;

  Map<String, Object?> get _q => {
    'codec': codec,
    'bitrate': bitrate,
    'sample_rate': sampleRate,
    'bit_depth': bitDepth,
  };

  String get format => audioFormatOf(_q);
  bool get lossless => isLosslessFile(_q);
  int get rank => qualityRank(_q);
  String get label => qualityLabel(_q);

  Map<String, Object?> toJson() => {
    'file': fileId,
    'song': songId,
    'device': device,
    'device_name': deviceName,
    'location': location,
    'kind': locationKind,
    'loc': locationUid,
    'path': path,
    'format': format,
    'label': label,
    'lossless': lossless,
    'bit_depth': ?bitDepth,
    'sample_rate': ?sampleRate,
    'bitrate': ?bitrate,
    'size': ?size,
    'sha': ?sha,
    'here': here,
  };
}

/// Every file of [songId] on every device, best quality first. [here] is
/// the asking device's catalogue id.
List<SongCopy> copiesOf(Catalogue cat, int songId, {required String here}) {
  final out = [
    for (final r in cat.db.select(
      'SELECT f.*, COALESCE(l.device, l.uid) AS dev, ${Catalogue.locationName} AS location, '
      'l.kind, l.root, l.uid AS loc_uid, d.name AS device_name '
      'FROM files f JOIN locations l ON l.id = f.location_id '
      'LEFT JOIN devices d ON d.uid = COALESCE(l.device, l.uid) '
      'WHERE f.song_id = ? ORDER BY f.id',
      [songId],
    ))
      SongCopy.fromRow(r, here: here),
  ];
  out.sort((a, b) => b.rank.compareTo(a.rank));
  return out;
}

/// Lossless copies of [songId] held by devices other than [here] (5.2 C7: a
/// lossy copy never counts as a copy of a lossless file for the last-copy
/// rule).
List<SongCopy> losslessCopiesElsewhere(
  Catalogue cat,
  int songId, {
  required String here,
}) => [
  for (final c in copiesOf(cat, songId, here: here))
    if (!c.here && c.lossless) c,
];

/// True when another device holds at least one lossless copy of [songId].
bool hasLosslessCopyElsewhere(
  Catalogue cat,
  int songId, {
  required String here,
}) => losslessCopiesElsewhere(cat, songId, here: here).isNotEmpty;

/// True when [here] holds a lossless copy of [songId] and no other device
/// holds a lossless copy (5.2 C5 / C7).
bool isOnlyLosslessCopy(Catalogue cat, int songId, {required String here}) {
  final all = copiesOf(cat, songId, here: here);
  final losslessHere = all.any((c) => c.here && c.lossless);
  if (!losslessHere) return false;
  return !all.any((c) => !c.here && c.lossless);
}

/// Whether [candidate] on another device can satisfy the last-copy rule for
/// [source] (5.2 C7): a lossy candidate never satisfies last-copy protection
/// for a lossless source, and byte-exact equality ([SongCopy.sha]) is still
/// required for removal.
bool copySatisfiesLastCopy({
  required SongCopy source,
  required SongCopy candidate,
}) {
  if (source.lossless && !candidate.lossless) return false;
  final s = source.sha, c = candidate.sha;
  return s != null && s.isNotEmpty && c == s;
}

/// How a copy is chosen.
enum CopyRule {
  /// The best quality any reachable device holds (the default).
  best,

  /// This device's own copy when it has one, else the best elsewhere.
  here,

  /// The fewest bytes to fetch: this device's own, else the smallest
  /// (on mobile data).
  smallest,
}

/// What [pickCopy] chose, and why each other copy was passed over.
class CopyPick {
  const CopyPick(this.copy, this.order, this.skipped);

  /// The copy that plays, or null when none can.
  final SongCopy? copy;

  /// Every usable copy, in the rule's order (the first is [copy]); copies
  /// with the same hash count once.
  final List<SongCopy> order;

  /// The copies that can't play here, each with a plain reason.
  final List<({SongCopy copy, String why})> skipped;

  /// Why nothing can play, when [copy] is null.
  String? get why => copy != null
      ? null
      : skipped.isEmpty
      ? 'No copy of it is anywhere'
      : skipped.first.why;
}

/// Picks the copy that plays on the device asking.
///
/// [reachable] are the other devices it can fetch from now (their ids);
/// [can] the formats its player decodes (null: any, it converts); [present]
/// whether one of its own files is there now (a drive may be away);
/// [plays] false when the device asking is a server: nothing plays there,
/// so nothing is picked. Copies with the same hash count once, the one
/// that costs least kept.
CopyPick pickCopy(
  List<SongCopy> copies, {
  Set<String> reachable = const {},
  Set<String>? can,
  bool Function(SongCopy)? present,
  CopyRule rule = CopyRule.best,
  bool plays = true,
}) {
  final skipped = <({SongCopy copy, String why})>[];
  if (!plays) {
    return CopyPick(null, const [], [
      for (final c in copies) (copy: c, why: 'Nothing plays on the server'),
    ]);
  }
  final ok = <SongCopy>[];
  for (final c in copies) {
    final name = c.deviceName;
    if (!c.here && !reachable.contains(c.device)) {
      skipped.add((
        copy: c,
        why: '${name.isEmpty ? 'Its device' : name} isn\'t reachable',
      ));
    } else if (c.here && present != null && !present(c)) {
      skipped.add((copy: c, why: 'The file isn\'t there now'));
    } else if (can != null && !can.contains(c.format)) {
      skipped.add((copy: c, why: 'Can\'t play ${c.format.toUpperCase()} here'));
    } else {
      ok.add(c);
    }
  }
  int cost(SongCopy c) => c.here ? 0 : 1;
  int size(SongCopy c) => c.size ?? 1 << 40;
  ok.sort(
    (a, b) => switch (rule) {
      CopyRule.best => _chain([
        b.rank.compareTo(a.rank),
        cost(a).compareTo(cost(b)),
        size(a).compareTo(size(b)),
      ]),
      CopyRule.here => _chain([
        cost(a).compareTo(cost(b)),
        b.rank.compareTo(a.rank),
      ]),
      CopyRule.smallest => _chain([
        cost(a).compareTo(cost(b)),
        size(a).compareTo(size(b)),
        b.rank.compareTo(a.rank),
      ]),
    },
  );
  final seen = <String>{};
  final order = [
    for (final c in ok)
      if (c.sha == null || seen.add(c.sha!)) c,
  ];
  return CopyPick(order.firstOrNull, order, skipped);
}

/// Whether [a] and [b] are the same file: one location, one path.
bool sameFile(SongCopy a, SongCopy b) =>
    a.locationUid == b.locationUid && a.path == b.path;

/// One entry of the quality menu (5.0 D2.7): a copy, what it is ("FLAC
/// 24/96"), where it is ("112 MB · Studio Mac · streams"), whether it is
/// the one playing, and why it can't play here when it can't.
class CopyChoice {
  const CopyChoice(this.copy, this.title, this.detail, this.chosen, this.why);
  final SongCopy copy;
  final String title, detail;
  final bool chosen;
  final String? why;
  bool get playable => why == null;

  Map<String, Object?> toJson() => {
    ...copy.toJson(),
    'title': title,
    'detail': detail,
    'chosen': chosen,
    'why': ?why,
  };
}

/// The quality menu for a song: the copies [pick] can play, best first in
/// its order, then those it can't, each with its reason. [playing] is the
/// copy playing now (ticked; the pick's own choice when null); [here]
/// names the device asking ("This phone"). [routes]: how a device's
/// copies arrive when it isn't plain ("via Studio · slow link", 5.3 R8),
/// by device uid.
List<CopyChoice> copyChoices(
  CopyPick pick, {
  SongCopy? playing,
  String here = 'Here',
  Map<String, String> routes = const {},
}) {
  final now = playing ?? pick.copy;
  bool chosen(SongCopy c) =>
      now != null &&
      (sameFile(c, now) ||
          (now.sha != null && now.sha!.isNotEmpty && c.sha == now.sha));
  String detail(SongCopy c) => [
    if (c.size case final n? when n > 0) sizeLabel(n),
    if (c.here) here else (c.deviceName.isEmpty ? 'Elsewhere' : c.deviceName),
    if (!c.here) 'streams',
    if (!c.here) ?routes[c.device],
  ].join(' · ');
  final out = <CopyChoice>[];
  var ticked = false;
  for (final c in pick.order) {
    final t = !ticked && chosen(c);
    ticked |= t;
    out.add(CopyChoice(c, c.label, detail(c), t, null));
  }
  for (final s in pick.skipped) {
    out.add(CopyChoice(s.copy, s.copy.label, detail(s.copy), false, s.why));
  }
  return out;
}

/// "112 MB", "1.4 GB", "820 kB".
String sizeLabel(int bytes) {
  if (bytes >= 1000000000) return '${(bytes / 1e9).toStringAsFixed(1)} GB';
  if (bytes >= 1000000) return '${(bytes / 1e6).round()} MB';
  return '${(bytes / 1e3).ceil()} kB';
}

int _chain(List<int> cmps) => cmps.firstWhere((c) => c != 0, orElse: () => 0);

/// Whether songs may play on [uid]: every device but the server, which is
/// a source, never a target (pass this as [pickCopy]'s `plays`).
bool devicePlays(Catalogue cat, String uid) =>
    deviceRecord(cat, uid)?.role != DeviceRole.server;

/// One of [here]'s own files, named the way another device asks for it
/// (5.0 D2.4): by its hash [sha], or by its location's id [loc] and its
/// [path] there. Null when this device holds no such file. Only files of
/// this device's own locations are ever answered.
SongCopy? ownFile(
  Catalogue cat, {
  required String here,
  String? sha,
  String? loc,
  String? path,
}) {
  final bySha = sha != null && sha.isNotEmpty;
  if (!bySha && (loc == null || loc.isEmpty || path == null)) return null;
  final rows = cat.db.select(
    'SELECT f.*, COALESCE(l.device, l.uid) AS dev, ${Catalogue.locationName} AS location, '
    'l.kind, l.root, l.uid AS loc_uid, d.name AS device_name '
    'FROM files f JOIN locations l ON l.id = f.location_id '
    'LEFT JOIN devices d ON d.uid = COALESCE(l.device, l.uid) '
    'WHERE COALESCE(l.device, l.uid) = ? AND '
    '${bySha ? 'f.sha256 = ?' : 'l.uid = ? AND f.path = ?'} '
    'ORDER BY f.id',
    [
      here,
      if (bySha) sha else ...[loc, path],
    ],
  );
  return rows.isEmpty ? null : SongCopy.fromRow(rows.first, here: here);
}

/// The most one ranged request carries between devices (5.0 D2.4): a
/// player asks again for the rest.
const maxRangeBytes = 4 << 20;

/// A `Range: bytes=…` header against a file of [size] bytes: null for the
/// whole file (no header, or one this doesn't read), `(start, end)`
/// inclusive, or [unsatisfiable].
({int start, int end})? parseByteRange(String? header, int size) {
  final m = header == null
      ? null
      : RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header.trim());
  if (m == null) return null;
  final a = m[1]!, b = m[2]!;
  if (a.isEmpty && b.isEmpty) return null;
  var start = 0, end = size - 1;
  if (a.isEmpty) {
    start = size - int.parse(b);
    if (start < 0) start = 0;
  } else {
    start = int.parse(a);
    if (b.isNotEmpty) end = int.parse(b);
  }
  if (end >= size) end = size - 1;
  if (start > end || start >= size) return unsatisfiable;
  return (start: start, end: end);
}

/// What [parseByteRange] says for a range outside the file.
const unsatisfiable = (start: -1, end: -1);
