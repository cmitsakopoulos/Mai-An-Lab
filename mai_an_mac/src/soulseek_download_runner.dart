import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/download_jobs.dart';
import 'package:mai_an_core/formats.dart';
import 'package:mai_an_core/host_vpn.dart';
import 'package:mai_an_core/metadata_objects.dart';
import 'package:mai_an_core/soulseek_shares.dart';
import 'package:path/path.dart' as p;

import 'addressed_download_runner.dart';
import 'download_credentials.dart';
import 'host_engine_package.dart';
import 'host_soulseek.dart';
import 'provider_download_runner.dart';

Future<List<ShareEntry>> hostShares(Directory directory) async {
  final root = directory.absolute.path;
  if (await FileSystemEntity.type(root, followLinks: false) !=
      FileSystemEntityType.directory)
    return [];
  final files = <ShareEntry>[];
  await for (final file in directory.absolute.list(
    recursive: true,
    followLinks: false,
  )) {
    if (file is! File ||
        !kShareExtensions.contains(p.extension(file.path).toLowerCase()))
      continue;
    final virtual = virtualPathFor(root, file.path);
    if (virtual == null) continue;
    final size = await file.length();
    if (size > 0)
      files.add(ShareEntry(virtualPath: virtual, path: file.path, size: size));
    if (files.length >= kMaxSharedFiles) break;
  }
  return files;
}

class SoulseekDownloadRunner {
  const SoulseekDownloadRunner({
    required this.credentials,
    required this.completion,
    required this.deviceName,
    required this.engine,
    required this.minimumVersion,
    required this.rememberVersion,
  });
  final DownloadCredentials credentials;
  final HostDownloadCompletion completion;
  final String deviceName;
  final HostEnginePackage engine;
  final int Function() minimumVersion;
  final void Function(int) rememberVersion;

  Future<void> run(ActiveDownload work) async {
    final job = work.request;
    final login = credentials.read('soulseek', requester: job.requestedBy);
    if (login == null)
      throw const DownloadFailure(
        'credentialsMissing',
        'Pair the phone and share the Soulseek login again.',
      );
    final package = await engine.verify(minimumVersion: minimumVersion());
    rememberVersion(package.version);
    final root = Directory(completion.root()).absolute;
    final share = Directory(defaultShareFolder(root.path));
    final files = await hostShares(share);
    if (files.isEmpty)
      throw DownloadFailure(
        'emptyShare',
        'Put music in Soulseek Share on $deviceName before downloading.',
      );
    final guard = HostVpnGuard();
    final scratch = await root.createTemp('.maian-peer-');
    HostSoulseek? controller;
    try {
      if (!(await guard.check()).ok)
        throw DownloadFailure(
          'vpnRequired',
          'Check the VPN on $deviceName before downloading.',
        );
      if (work.stopped) return;
      final client = controller = await HostSoulseek.start(
        package.binary,
        scratch,
        package.version,
      );
      unawaited(
        work.whenStopped.then((_) {
          client.abort(const DownloadFailure('stopped', 'Download stopped.'));
        }),
      );
      if (work.stopped) return;
      await client.login(guard, login, shareParts(share.path, files));
      for (final (index, item) in job.items.indexed) {
        if (job.progress.items[index].state == DownloadItemState.done) continue;
        if (work.stopped) return;
        work.transferring(index, total: item.size);
        final path = await client.getFile(item, (count) {
          if (count >= 0 && count <= item.size)
            work.transferring(index, received: count, total: item.size);
        });
        if (index == job.items.length - 1) {
          await client.close();
          controller = null;
        }
        if (work.stopped) return;
        final file = File(path);
        if (!p.isWithin(
              await scratch.resolveSymbolicLinks(),
              await file.resolveSymbolicLinks(),
            ) ||
            await file.length() != item.size) {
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
          cancelled: () => work.stopped || (controller?.failed ?? false),
        );
        work.complete(index, result.format, deviceName);
      }
    } finally {
      try {
        await controller?.close();
      } finally {
        await guard.close();
        await scratch.delete(recursive: true);
      }
    }
  }
}
