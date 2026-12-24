import 'dart:io';
import 'dart:typed_data';

import 'catalogue.dart';
import 'fs_retry.dart';
import 'metadata_objects.dart';
import 'safe_path.dart';
import 'tagger.dart';
import 'tinytag.dart';

/// Tag projection (Library 4.0 step 2.7): a file's tags are written from
/// its song by the device that holds the file. The song is the only truth;
/// the file shows it.

/// The tag fields a projection of [song] owns (see [kOwnableTagFields]):
/// all of them, except what was found online, which stays in the library
/// ([Catalogue.leavesTag]).
Set<String> projectedFields(Map<String, Object?> song) => {
  for (final f in kOwnableTagFields)
    if (!Catalogue.leavesTag(song, _songField[f] ?? f)) f,
};

/// The song's names of tag fields that are called otherwise.
const _songField = {
  'albumartist': 'album_artist',
  'tracknumber': 'track_no',
  'discnumber': 'disc_no',
};

/// [song] as the tagger takes it. Totals (the song has none) are the file's
/// own: [trackTotal], [discTotal].
TrackMetadata trackFromSong(
  Map<String, Object?> song, {
  int trackTotal = 0,
  int discTotal = 0,
}) {
  Object? v(String k) => Catalogue.tagOf(song, k);
  String t(String k) => v(k)?.toString() ?? '';
  final genre = t('genre');
  int n(String k) => (v(k) as num?)?.toInt() ?? 0;
  return TrackMetadata(
    id: '',
    title: t('title'),
    artist: t('artist'),
    album: AlbumMetadata(
      id: '',
      album: t('album'),
      artist: t('album_artist'),
      year: t('year'),
      tracktotal: trackTotal,
      disctotal: discTotal,
      genres: genre.isEmpty ? null : [genre],
    ),
    tracknumber: n('track_no'),
    discnumber: n('disc_no'),
    isrc: v('isrc') as String?,
    composer: song['composer'] as String?,
    lyrics: song['lyrics'] as String?,
  );
}

/// Writes [song]'s tags (and optional [coverPath] or [removeCover]) into the
/// file at [path], keeping everything else it holds (artwork unless replaced
/// or removed, ReplayGain, …). The new file is read back before it replaces
/// the old one: if its length or title don't survive, the file is left as it
/// was and [FormatException] says why. Returns the file's new size and
/// modification time.
///
/// Throws [UnsupportedError] for a format the tagger can't write (OGG,
/// Opus, WAV, AIFF, WMA).
({int size, double mtime}) projectFile(
  String path,
  Map<String, Object?> song, {
  String? coverPath,
  bool removeCover = false,
}) {
  final c = containerForPath(path);
  if (c == null) throw UnsupportedError("Tags can't be written to this format");
  final f = File(path);
  final input = f.readAsBytesSync();
  Uint8List? coverBytes;
  if (coverPath != null && coverPath.isNotEmpty) {
    final cf = File(coverPath);
    if (cf.existsSync()) {
      final raw = cf.readAsBytesSync();
      if (raw.isNotEmpty) coverBytes = raw;
    }
  }
  TinyTag? before;
  try {
    before = TinyTag.fromBytes(input, filename: path);
  } catch (_) {}
  final meta = trackFromSong(
    song,
    trackTotal: before?.trackTotal ?? 0,
    discTotal: before?.discTotal ?? 0,
  );
  final owns = projectedFields(song);
  // The file says which song it is, so any device finding it knows.
  final uid = song['uid'] as String?;
  final dropCover = removeCover && coverBytes == null;
  final out = switch (c) {
    TagContainer.flac => tagFlacBytes(
      input,
      meta,
      owns: owns,
      songUid: uid,
      coverBytes: coverBytes,
      removeCover: dropCover,
    ),
    TagContainer.mp3 => tagMp3Bytes(
      input,
      meta,
      owns: owns,
      songUid: uid,
      coverBytes: coverBytes,
      removeCover: dropCover,
    ),
    TagContainer.aac => tagMp4Bytes(
      input,
      meta,
      owns: owns,
      songUid: uid,
      coverBytes: coverBytes,
      removeCover: dropCover,
    ),
  };
  if (identical(out, input)) {
    throw const FormatException('Not a file of its kind');
  }
  final TinyTag after;
  try {
    after = TinyTag.fromBytes(out, filename: path);
  } catch (e) {
    throw FormatException("The rewritten file didn't read back: $e");
  }
  final d0 = before?.duration, d1 = after.duration;
  if (d0 != null && d0 > 0 && (d1 == null || (d1 - d0).abs() > 0.5)) {
    throw const FormatException("The rewritten file's length changed");
  }
  if (meta.title.isNotEmpty && after.title != meta.title) {
    throw const FormatException("The rewritten file's title didn't read back");
  }
  // Beside the file (one disk, so the rename is atomic), hidden from scans.
  final slash = path.lastIndexOf('/');
  final tmp = File(
    '${path.substring(0, slash + 1)}.${path.substring(slash + 1)}.maian-tags',
  );
  try {
    tmp.writeAsBytesSync(out, flush: true);
    renameFileRetrying(tmp, path);
  } catch (_) {
    if (tmp.existsSync()) tmp.deleteSync();
    rethrow;
  }
  final st = f.statSync();
  return (size: st.size, mtime: st.modified.millisecondsSinceEpoch / 1000);
}

/// How a projection pass went.
class ProjectionResult {
  /// Files rewritten from their songs.
  int written = 0;

  /// Files in a format whose tags can't be written; they stay stale.
  int unsupported = 0;

  /// Files that couldn't be rewritten, by path, with why (left as they
  /// were; tried again on the next pass).
  final failed = <String, String>{};

  /// The location doesn't take tags ([Catalogue.setWriteTags]).
  bool disabled = false;

  Map<String, Object?> toJson() => {
    'written': written,
    'unsupported': unsupported,
    'failed': failed.length,
    if (failed.isNotEmpty)
      'errors': failed.entries
          .take(20)
          .map((e) => '${e.key}: ${e.value}')
          .toList(),
    'disabled': disabled,
  };
}

/// Rewrites the stale files at location [locationId] from their songs:
/// those whose `written_rev` is behind the song's `meta_rev` (an edit, a
/// merge, a turned-down proposal). [fullPath] turns a stored path into one
void _projectOne(
  Catalogue cat,
  int fileId,
  int songId,
  String rel,
  String path,
  ProjectionResult out, {
  String? coverPath,
  bool removeCover = false,
}) {
  if (containerForPath(path) == null) {
    out.unsupported++;
    return;
  }
  final song = cat.song(songId);
  if (song == null) return;
  try {
    final w = projectFile(
      path,
      song,
      coverPath: coverPath,
      removeCover: removeCover,
    );
    cat.markWritten(
      fileId,
      song['meta_rev'] as int,
      size: w.size,
      mtime: w.mtime,
    );
    out.written++;
  } on FileSystemException catch (e) {
    out.failed[rel] = e.osError?.message ?? e.message;
  } catch (e) {
    out.failed[rel] = e is FormatException ? e.message : '$e';
  }
}

/// Rewrites the stale files at location [locationId] from their songs:
/// those whose `written_rev` is behind the song's `meta_rev` (an edit, a
/// merge, a turned-down proposal). [fullPath] turns a stored path into one
/// on disk. Each file is marked written at the revision it got, with its
/// new size and time, so the next scan doesn't take the rewrite for an
/// outside edit.
///
/// Nothing is written when the location doesn't take tags. [cancelled] is
/// checked between files. Must not be called inside a transaction.
ProjectionResult projectStale(
  Catalogue cat,
  int locationId, {
  required String Function(String path) fullPath,
  bool Function()? cancelled,
  void Function(int done, int total)? onProgress,
}) {
  final out = ProjectionResult();
  final loc = cat.db.select('SELECT write_tags FROM locations WHERE id = ?', [
    locationId,
  ]);
  if (loc.isEmpty || loc.first['write_tags'] != 1) {
    out.disabled = true;
    return out;
  }
  final total = cat.staleCount(locationId: locationId);
  var after = 0, done = 0;
  while (true) {
    final batch = cat.staleFiles(
      locationId: locationId,
      afterId: after,
      limit: 200,
    );
    if (batch.isEmpty) break;
    for (final r in batch) {
      after = r['id'] as int;
      if (cancelled?.call() ?? false) return out;
      onProgress?.call(done++, total);
      final rel = r['path'] as String;
      _projectOne(cat, after, r['song_id'] as int, rel, fullPath(rel), out);
    }
  }
  onProgress?.call(done, total);
  return out;
}

/// Injects [coverPath] (or removes embedded art when [removeCover]) into every
/// local writable audio file for [songIds] in locations with `write_tags = 1`.
ProjectionResult projectSongsArtwork(
  Catalogue cat,
  List<int> songIds, {
  String? coverPath,
  bool removeCover = false,
}) {
  final out = ProjectionResult();
  if (songIds.isEmpty) return out;
  final uniq = songIds.toSet().toList();
  final placeholders = List.filled(uniq.length, '?').join(',');
  final rows = cat.db.select(
    'SELECT f.id AS file_id, f.song_id, f.path AS rel, l.root '
    'FROM files f JOIN locations l ON l.id = f.location_id '
    "WHERE f.song_id IN ($placeholders) AND l.kind <> 'phone' "
    'AND l.root IS NOT NULL AND l.write_tags = 1',
    uniq,
  );
  for (final r in rows) {
    final root = r['root'] as String?;
    final rel = r['rel'] as String;
    final path = root == null ? null : safePathAt(root, rel);
    if (path == null || !File(path).existsSync()) continue;
    _projectOne(
      cat,
      r['file_id'] as int,
      r['song_id'] as int,
      rel,
      path,
      out,
      coverPath: coverPath,
      removeCover: removeCover,
    );
  }
  return out;
}
