import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/download_jobs.dart';
import 'package:mai_an_core/formats.dart';
import 'package:mai_an_core/metadata_objects.dart';
import 'package:mai_an_core/soulseek.dart' show SoulseekFile;
import 'package:path/path.dart' as p;

import 'addressed_download_runner.dart';
import 'download_credentials.dart';
import 'mac_soulseek.dart';
import 'provider_download_runner.dart';

/// A Soulseek job on this Companion: the files of one album from one peer,
/// through the Companion's one session ([MacSoulseek], 5.2 F8).
class SoulseekDownloadRunner {
  const SoulseekDownloadRunner({
    required this.credentials,
    required this.completion,
    required this.deviceName,
    required this.soulseek,
    this.selfDevice,
  });
  final DownloadCredentials credentials;
  final HostDownloadCompletion completion;
  final String deviceName;
  final MacSoulseek soulseek;

  /// This Mac's device id: a job it asked of itself (5.2 F9, its own
  /// Search page) uses the login any paired phone handed it.
  final String? selfDevice;

  Future<void> run(ActiveDownload work) async {
    final job = work.request;
    final login = credentials.read(
      'soulseek',
      requester: job.requestedBy == selfDevice ? null : job.requestedBy,
    );
    if (login == null)
      throw const DownloadFailure(
        'credentialsMissing',
        'Pair the phone and share the Soulseek login again.',
      );
    final files = await hostShares(Directory(soulseek.shareFolder));
    if (files.isEmpty)
      throw DownloadFailure(
        'emptyShare',
        'Put music in Soulseek Share on $deviceName before downloading.',
      );
    if (work.stopped) return;
    await soulseek.useLogin(login);
    soulseek.jobStarted();
    try {
      for (final (index, item) in job.items.indexed) {
        if (job.progress.items[index].state == DownloadItemState.done) continue;
        if (work.stopped) return;
        work.transferring(index, total: item.size);
        final path = await soulseek.fetch(
          item.peer!.username,
          SoulseekFile(filename: item.filename, size: item.size),
          progress: (count) {
            if (count >= 0 && count <= item.size)
              work.transferring(index, received: count, total: item.size);
          },
          stopped: work.whenStopped,
        );
        if (work.stopped) return;
        if (!await soulseek.wrote(path) ||
            await File(path).length() != item.size) {
          throw const DownloadFailure(
            'incomplete',
            'The peer sent an incomplete file. Try someone else.',
          );
        }
        final tags = await completion.encoder.tags(path);
        int number(String key) =>
            int.tryParse((tags[key] ?? '').split('/').first) ?? 1;
        final artist = tags['artist'] ?? item.artist;
        final metadata = TrackMetadata(
          id: item.id,
          title:
              tags['title'] ??
              (item.title.isEmpty
                  ? p.basenameWithoutExtension(path)
                  : item.title),
          artist: artist,
          tracknumber: number('track'),
          discnumber: number('disc'),
          album: AlbumMetadata(
            id: item.album,
            album: tags['album'] ?? item.album,
            artist: tags['album_artist'] ?? artist,
            year: tags['date'] ?? item.year,
            tracktotal: job.items.length,
            disctotal: number('disctotal'),
          ),
        );
        final result = await completion.publish(
          path,
          metadata,
          null,
          FormatProfile.tryParseTier(job.tier)!,
          cancelled: () => work.stopped,
        );
        work.complete(index, result.format, deviceName);
      }
    } finally {
      await soulseek.jobDone();
    }
  }
}
