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
  return kbps == null || kbps <= 0 ? fmt : '$fmt $kbps';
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
      'SELECT f.*, COALESCE(l.device, l.uid) AS dev, l.name AS location, '
      'l.kind, l.root, d.name AS device_name '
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

int _chain(List<int> cmps) => cmps.firstWhere((c) => c != 0, orElse: () => 0);

/// Whether songs may play on [uid]: every device but the server, which is
/// a source, never a target (pass this as [pickCopy]'s `plays`).
bool devicePlays(Catalogue cat, String uid) =>
    deviceRecord(cat, uid)?.role != DeviceRole.server;
