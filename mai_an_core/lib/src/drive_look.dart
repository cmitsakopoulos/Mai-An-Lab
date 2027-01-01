import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart' show sha256;

import 'catalogue.dart';
import 'copies.dart';
import 'fill.dart';

/// A music file of a drive, as Check this drive goes over it (5.3).
typedef DriveFile = ({
  int id,
  String uid,
  int loc,
  String path,
  int? size,
  double? mtime,
  String? sha,
  double? duration,

  /// What it is, "FLAC", and how good ([fileTier]).
  String type,
  int tier,

  /// Whether the song has a lossless file on any device.
  bool lossless,

  /// The [fileTier] of the best file the song has anywhere but on this drive;
  /// null: none.
  int? elsewhere,
  String title,
  String artist,
});

/// The files in the locations [at] of this device, which are one drive.
List<DriveFile> driveFiles(Catalogue cat, Set<int> at) {
  final lossless = <int>{}, elsewhere = <int, int>{};
  for (final f in cat.db.select(
    'SELECT song_id, location_id, path, codec, bitrate, sample_rate, '
    'bit_depth FROM files',
  )) {
    // One that was never read is not said to be lossy.
    if (isLosslessFile(f) || f['codec'] == null) {
      lossless.add(f['song_id'] as int);
    }
    if (!at.contains(f['location_id'])) {
      final song = f['song_id'] as int, tier = fileTier(f);
      if (tier > (elsewhere[song] ?? -1)) elsewhere[song] = tier;
    }
  }
  return [
    for (final f in cat.db.select(
      'SELECT f.*, s.uid, s.title, s.artist, s.duration AS length '
      'FROM files f JOIN songs s ON s.id = f.song_id '
      'WHERE f.location_id IN (${at.join(',')}) ORDER BY f.path, f.id',
    ))
      (
        id: f['id'] as int,
        uid: f['uid'] as String,
        loc: f['location_id'] as int,
        path: f['path'] as String,
        size: f['size'] as int?,
        mtime: (f['mtime'] as num?)?.toDouble(),
        sha: f['sha256'] as String?,
        duration: (f['duration'] as num?)?.toDouble(),
        type: audioFormatOf(f).toUpperCase(),
        tier: fileTier(f),
        lossless: lossless.contains(f['song_id']),
        elsewhere: elsewhere[f['song_id']],
        title: '${f['title'] ?? ''}',
        artist: '${f['artist'] ?? ''}',
      ),
  ];
}

/// Whether another drive or device has a copy to put [f] right with: any for
/// a missing one, for a damaged one a copy no worse.
bool comesAgain(DriveFile f, {required bool damaged}) => switch (f.elsewhere) {
  null => false,
  final t => !damaged || !clearlyAbove(f.tier, t),
};

/// What reading a file again came to.
enum FileRead { good, damaged, missing }

/// Reads the file at [path] whole. It is damaged when its bytes are not
/// those of [sha] though its [size] and time are the ones known, or when the
/// disk can't read it any more. Changed in both, it was written since, and
/// nothing is known to be wrong with it.
///
/// [sha] null: the hash it has comes back, to be kept.
Future<({FileRead how, String? sha})> readAgain(
  String path, {
  int? size,
  double? mtime,
  String? sha,
}) => Isolate.run(() async {
  final f = File(path);
  bool same() {
    final st = f.statSync();
    return st.type == FileSystemEntityType.file &&
        (size == null || st.size == size) &&
        (mtime == null || st.modified.millisecondsSinceEpoch / 1000 == mtime);
  }

  if (f.statSync().type != FileSystemEntityType.file) {
    return (how: FileRead.missing, sha: null);
  }
  final was = same();
  String? now;
  try {
    now = (await sha256.bind(f.openRead()).first).toString();
  } on FileSystemException catch (e) {
    // EIO: the disk itself fails to read it. Anything else (no permission)
    // says nothing about the bytes.
    if (e.osError?.errorCode != 5) return (how: FileRead.good, sha: null);
  }
  if (!was || !same()) return (how: FileRead.good, sha: null);
  if (now == null || (sha != null && now != sha)) {
    return (how: FileRead.damaged, sha: null);
  }
  return (how: FileRead.good, sha: sha == null ? now : null);
});

/// What Check this drive can find.
enum DriveTrouble { damaged, missing, doubles, lossy }

/// What the [files] of a drive come to once each was read: the [damaged]
/// and [missing] ones by id, songs it has more than one file of, and songs
/// no device has a lossless file of.
Map<DriveTrouble, List<DriveFile>> driveTroubles(
  List<DriveFile> files, {
  required Set<int> damaged,
  required Set<int> missing,
}) {
  final good = <String, List<DriveFile>>{};
  for (final f in files) {
    if (damaged.contains(f.id) || missing.contains(f.id)) continue;
    (good[f.uid] ??= []).add(f);
  }
  final doubles = <DriveFile>[];
  for (final of in good.values) {
    if (of.length < 2) continue;
    of.sort(
      (a, b) => a.tier != b.tier
          ? b.tier.compareTo(a.tier)
          : a.size != b.size
          ? (b.size ?? 0).compareTo(a.size ?? 0)
          : a.id.compareTo(b.id),
    );
    final best = of.first;
    for (final f in of.skip(1)) {
      // Another length is another version of it: that one is no double.
      if (best.duration case final a? when f.duration != null) {
        if ((a - f.duration!).abs() <= 2) doubles.add(f);
      }
    }
  }
  final seen = <String>{};
  return {
    DriveTrouble.damaged: [
      for (final f in files)
        if (damaged.contains(f.id)) f,
    ],
    DriveTrouble.missing: [
      for (final f in files)
        if (missing.contains(f.id)) f,
    ],
    DriveTrouble.doubles: doubles,
    DriveTrouble.lossy: [
      for (final f in files)
        if (!f.lossless && seen.add(f.uid)) f,
    ],
  };
}

/// A song a lookup went over, and what it found of it at each place.
typedef LookRow = ({
  String title,
  String artist,
  List<({String name, bool ok})> marks,
});

/// Clean up or Check this drive at work (5.3): how far it is, the songs it
/// went over last, and in the end what it found. Every device shows it the
/// same, from [toJson].
class DriveLook {
  DriveLook(this.what);

  /// `clean` or `check`.
  final String what;
  int done = 0, total = 0;
  bool running = true;

  /// Asked to stop: it ends without a result.
  bool stopped = false;

  /// Why it ended without a result.
  String? failed;

  /// What it found, and when.
  Map<String, Object?>? result;
  int? at;

  final _rows = <LookRow>[];

  /// How many songs are shown of those it went over.
  static const shown = 4;

  /// The most songs named under what was found.
  static const named = 100;

  void row(LookRow r) {
    done++;
    _rows.add(r);
    if (_rows.length > shown) _rows.removeAt(0);
  }

  void end(Map<String, Object?>? found, {String? why}) {
    running = false;
    _rows.clear();
    if (stopped) return;
    result = found;
    failed = why;
    at = DateTime.now().millisecondsSinceEpoch;
  }

  static Map<String, Object?> song(DriveFile f) => {
    'id': f.id,
    'uid': f.uid,
    'title': f.title,
    'artist': f.artist,
    'type': f.type,
    if (f.size != null) 'size': f.size,
    'lossless': f.lossless,
    'elsewhere': f.elsewhere != null,
  };

  /// What [found] says, with the files each thing found can be put right by.
  static Map<String, Object?> found(
    Map<DriveTrouble, List<DriveFile>> found, {
    required int seen,
  }) => {
    'seen': seen,
    for (final MapEntry(:key, value: l) in found.entries)
      if (l.isNotEmpty)
        key.name: {
          'n': l.length,
          'ids': [for (final f in l) f.id],
          if (key == DriveTrouble.missing || key == DriveTrouble.damaged)
            'nowhere': [
              for (final f in l)
                if (!comesAgain(f, damaged: key == DriveTrouble.damaged)) f,
            ].length,
          if (key == DriveTrouble.doubles)
            'bytes': l.fold<int>(0, (n, f) => n + (f.size ?? 0)),
          'songs': [for (final f in l.take(named)) song(f)],
        },
  };

  Map<String, Object?> toJson() => {
    'what': what,
    if (running) ...{
      'running': true,
      'done': done,
      'total': total,
      'rows': [
        for (final r in _rows)
          {
            'title': r.title,
            'artist': r.artist,
            'marks': [
              for (final m in r.marks) {'name': m.name, 'ok': m.ok},
            ],
          },
      ],
    },
    'failed': ?failed,
    'result': ?result,
    'at': ?at,
  };
}

/// Check this drive: reads each of [files] again. [pathOf] says where one is
/// on disk, [here] whether the drive still is, and [learnt] keeps the hash of
/// a file that had none. [shaOf]: the bytes one should have, when that is not
/// what the catalogue says (it was found damaged before).
Future<void> checkDrive(
  DriveLook look,
  List<DriveFile> files, {
  required String? Function(DriveFile f) pathOf,
  required bool Function() here,
  required Future<void> Function(DriveFile f, String sha) learnt,
  String? Function(DriveFile f)? shaOf,
  String away = 'The drive was disconnected',
}) async {
  look.total = files.length;
  final damaged = <int>{}, missing = <int>{};
  for (final f in files) {
    if (look.stopped) return look.end(null);
    final path = pathOf(f);
    final r = path == null
        ? (how: FileRead.missing, sha: null)
        : await readAgain(
            path,
            size: f.size,
            mtime: f.mtime,
            sha: shaOf == null ? f.sha : shaOf(f),
          );
    // Everything on it would be missing.
    if (r.how != FileRead.good && !here()) return look.end(null, why: away);
    if (r.how == FileRead.damaged) damaged.add(f.id);
    if (r.how == FileRead.missing) missing.add(f.id);
    if (r.sha case final sha?) await learnt(f, sha);
    look.row((
      title: f.title,
      artist: f.artist,
      marks: [
        (
          name: switch (r.how) {
            FileRead.good => 'Plays',
            FileRead.damaged => 'Damaged',
            FileRead.missing => 'Missing',
          },
          ok: r.how == FileRead.good,
        ),
      ],
    ));
  }
  look.end(
    DriveLook.found(
      driveTroubles(files, damaged: damaged, missing: missing),
      seen: files.length,
    ),
  );
}
