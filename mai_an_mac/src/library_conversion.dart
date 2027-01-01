import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/download_jobs.dart';
import 'package:mai_an_core/search_result.dart';
import 'package:path/path.dart' as p;

import 'addressed_download_runner.dart';
import 'ffmpeg.dart';
import 'locations.dart';

/// Only a confirmed request from this Companion's UI or a paired phone
/// authorises replacement. Replicated job records alone never do.
class LibraryConversion {
  LibraryConversion(
    this.catalogue,
    this.locations,
    this.ffmpeg,
    this.deviceName, {
    this.turn,
    this.onSmaller,
    this.fixed,
  });
  final Catalogue catalogue;
  final MacLocations locations;
  final Ffmpeg ffmpeg;
  final String deviceName;

  /// Waited for before each song: songs being heard go first (5.3).
  final Future<void> Function()? turn;

  /// The file at a path in a location was made smaller, while a lossless
  /// one is elsewhere (5.3).
  final void Function(int location, String path, FormatProfile format)?
  onSmaller;

  /// The name of the Immutable drive location `id` is on, or null (5.3).
  final String? Function(int id)? fixed;

  static String _stays(String drive) =>
      '$drive is Immutable: files there keep their quality.';

  /// Whether file [fileId] is the last lossless one of song [id]: no other
  /// device holds one, and no other file here is there to be read.
  bool _last(int id, int fileId) {
    final all = copiesOf(catalogue, id, here: _here);
    return all.any((c) => c.fileId == fileId && c.lossless) &&
        !all.any(
          (c) =>
              c.lossless &&
              c.fileId != fileId &&
              (!c.here || _there(c.root, c.path)),
        );
  }

  static bool _there(String? root, String path) {
    final at = root == null ? null : safePathAt(root, path);
    return at != null && File(at).existsSync();
  }

  final _approved = <String, Map<String, _ApprovedCopy>>{};

  void clear(String uid) => _approved.remove(uid);

  String get _here => catalogue.sync!.deviceUid;
  Map<String, Object?> request(
    Iterable<String> songs,
    Object? quality, {
    bool confirm = false,
    Set<String> allowLast = const {},
    Set<int>? at,
  }) {
    final format = FormatProfile.tryParse(quality);
    if (format == null || !FormatProfile.convertsHere(format)) {
      throw ArgumentError('Choose a conversion format.');
    }
    final items = <SearchResult>[];
    final files = <String, _ApprovedCopy>{};
    final last = <String>[];
    // Files that lose a second time: said before it is confirmed.
    var again = 0;
    String? kept;
    for (final uid in songs.toSet()) {
      final id = catalogue.songIdByUid(uid);
      if (id == null) continue;
      final local = locations.filesOf(id).where((f) {
        final l = locations.placeOf(f.path)?.id;
        if (at != null && !at.contains(l) ||
            FileSystemEntity.typeSync(f.path, followLinks: false) !=
                FileSystemEntityType.file) {
          return false;
        }
        final on = l == null ? null : fixed?.call(l);
        kept ??= on;
        return on == null;
      }).firstOrNull;
      if (local == null) continue;
      if (format.isLossy && _last(id, local.fileId)) last.add(uid);
      final copy = copiesOf(
        catalogue,
        id,
        here: _here,
      ).where((c) => c.fileId == local.fileId).firstOrNull;
      if (format.isLossy && copy != null && !copy.lossless) again++;
      items.add(
        SearchResult(
          source: 'library',
          kind: SearchKind.track,
          id: uid,
          title: '${catalogue.song(id)?['title'] ?? 'Song'}',
        ),
      );
      files[uid] = (
        fileId: local.fileId,
        path: local.path,
        canonicalPath: File(local.path).resolveSymbolicLinksSync(),
        stat: FileStat.statSync(local.path),
        allowLast: allowLast.contains(uid),
      );
    }
    if (items.isEmpty) {
      throw StateError(
        kept == null
            ? 'There are no local files to convert on $deviceName.'
            : _stays(kept!),
      );
    }
    if (!confirm || !allowLast.containsAll(last)) {
      return {
        'count': items.length,
        'last': last.length,
        'lastSongs': last,
        'again': again,
      };
    }
    final job = DownloadJobs(catalogue).enqueue(
      source: 'library',
      targetDevice: _here,
      tier: format.wire,
      items: items,
    );
    _approved[job.uid] = files;
    return {'jobId': job.uid, 'count': items.length};
  }

  Future<void> run(ActiveDownload work) async {
    final job = work.request;
    final files = _approved.remove(job.uid);
    if (files == null || job.requestedBy != _here)
      throw const DownloadFailure(
        'confirmation',
        'Confirm the conversion again on this device.',
      );
    final profile = FormatProfile.tryParse(job.tier)!;
    for (final (i, item) in job.items.indexed) {
      if (turn?.call() case final wait?) {
        await Future.any([wait, work.whenStopped]);
      }
      if (work.stopped) return;
      final spec = files[item.id]!;
      final src = File(spec.path);
      final place = locations.placeOf(src.path);
      if (place == null)
        throw const DownloadFailure(
          'missing',
          'The original is no longer in this library.',
        );
      void check({bool losslessToLossy = false}) {
        // Turned on since.
        if (fixed?.call(place.id) case final on?) {
          throw DownloadFailure('immutable', _stays(on));
        }
        final stat = src.statSync();
        final old = catalogue.fileAt(place.id, place.rel);
        if (old == null ||
            old.fileId != spec.fileId ||
            stat.size != spec.stat.size ||
            stat.modified != spec.stat.modified ||
            src.resolveSymbolicLinksSync() != spec.canonicalPath ||
            FileSystemEntity.isLinkSync(src.path)) {
          throw const DownloadFailure(
            'changed',
            'The original changed. Check the file and try again.',
          );
        }
        if (losslessToLossy &&
            !spec.allowLast &&
            _last(old.songId, old.fileId)) {
          throw const DownloadFailure(
            'lastCopy',
            'Confirm before replacing the only lossless copy.',
          );
        }
      }

      check();
      work.transferring(i);
      final probe = await ffmpeg.probeAudio(src.path);
      if (probe == null)
        throw const DownloadFailure(
          'invalid',
          'Cannot read the original audio.',
        );
      final quality = probe.toAudioQuality(src.path);
      if (!profile.smallerByHand(quality)) {
        work.complete(
          i,
          quality.label.isEmpty ? 'Original' : quality.label,
          deviceName,
        );
        continue;
      }
      final losslessToLossy = quality.lossless && profile.isLossy;
      check(losslessToLossy: losslessToLossy);
      final only = _last(
        catalogue.fileAt(place.id, place.rel)!.songId,
        spec.fileId,
      );
      final scratch = await src.parent.createTemp('.maian-convert-');
      try {
        final result = await ffmpeg.convert(
          src.path,
          profile,
          p.join(scratch.path, 'output.${profile.extension}'),
        );
        final output = await ffmpeg.probeAudio(result);
        if (output == null)
          throw const DownloadFailure(
            'invalid',
            'Cannot read the converted audio.',
          );
        if (work.stopped) return;
        check(losslessToLossy: losslessToLossy);
        final stem = p.withoutExtension(src.path);
        var destination = '$stem.${profile.extension}';
        for (
          var n = 2;
          FileSystemEntity.typeSync(destination, followLinks: false) !=
              FileSystemEntityType.notFound;
          n++
        ) {
          destination = '$stem ($n).${profile.extension}';
        }
        final rel = locations.placeOf(destination);
        if (rel == null || rel.id != place.id)
          throw StateError('Invalid output location');
        final published = File(result).renameSync(destination);
        try {
          catalogue.replaceAudioCopy(
            locationId: place.id,
            oldPath: place.rel,
            newPath: rel.rel,
            songUid: item.id,
            facts: FileFacts(
              codec: output.codec,
              bitrate: output.bitRate == null ? null : output.bitRate! ~/ 1000,
              bitDepth: output.bitDepth,
              sampleRate: output.sampleRate,
              channels: output.channels,
              size: published.lengthSync(),
              duration: output.durationSeconds,
              mtime: published.lastModifiedSync().millisecondsSinceEpoch / 1000,
            ),
          );
        } catch (_) {
          published.deleteSync();
          rethrow;
        }
        src.deleteSync();
        if (losslessToLossy && !only) onSmaller?.call(rel.id, rel.rel, profile);
        work.complete(i, profile.label, deviceName);
      } finally {
        await scratch.delete(recursive: true);
      }
    }
  }
}

typedef _ApprovedCopy = ({
  int fileId,
  String path,
  String canonicalPath,
  FileStat stat,
  bool allowLast,
});
