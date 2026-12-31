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
    this.locked,
  });
  final Catalogue catalogue;
  final MacLocations locations;
  final Ffmpeg ffmpeg;
  final String deviceName;

  /// Waited for before each song: songs being heard go first (5.3).
  final Future<void> Function()? turn;

  /// Whether this computer keeps its files as they came: the server does.
  /// Smaller copies are for the devices that play them.
  final bool Function()? locked;
  static const lockedSaid =
      'The server keeps its files as they are. Pick a smaller quality on the '
      'device that plays them.';
  final _approved = <String, Map<String, _ApprovedCopy>>{};

  void clear(String uid) => _approved.remove(uid);

  String get _here => catalogue.sync!.deviceUid;
  Map<String, Object?> request(
    Iterable<String> songs,
    Object? quality, {
    bool confirm = false,
    Set<String> allowLast = const {},
  }) {
    if (locked?.call() ?? false) throw StateError(lockedSaid);
    final format = FormatProfile.tryParse(quality);
    if (format == null || !FormatProfile.conversionProfiles.contains(format)) {
      throw ArgumentError('Choose a conversion format.');
    }
    final items = <SearchResult>[];
    final files = <String, _ApprovedCopy>{};
    final last = <String>[];
    // Files that lose a second time: said before it is confirmed.
    var again = 0;
    for (final uid in songs.toSet()) {
      final id = catalogue.songIdByUid(uid);
      if (id == null) continue;
      final local = locations
          .filesOf(id)
          .where(
            (f) =>
                FileSystemEntity.typeSync(f.path, followLinks: false) ==
                FileSystemEntityType.file,
          )
          .firstOrNull;
      if (local == null) continue;
      if (format.isLossy && isOnlyLosslessCopy(catalogue, id, here: _here))
        last.add(uid);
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
    if (items.isEmpty)
      throw StateError('There are no local files to convert on $deviceName.');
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
    if (locked?.call() ?? false)
      throw const DownloadFailure('locked', lockedSaid);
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
            !hasLosslessCopyElsewhere(catalogue, old.songId, here: _here)) {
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
