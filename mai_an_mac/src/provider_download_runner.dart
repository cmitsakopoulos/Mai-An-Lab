import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/file_names.dart';
import 'package:mai_an_core/formats.dart' show effectiveDownloadFormat;
import 'package:mai_an_core/host_vpn.dart';
import 'package:mai_an_core/sources.dart';
import 'package:mai_an_core/tagger.dart';
import 'package:path/path.dart' as p;

import 'addressed_download_runner.dart';
import 'ffmpeg.dart';

class HostDownloadCompletion {
  const HostDownloadCompletion({
    required this.root,
    required this.encoder,
    required this.deviceFormat,
    required this.catalogue,
  });

  final String Function() root;
  final Ffmpeg encoder;
  final FormatProfile Function() deviceFormat;
  final void Function(String file) catalogue;

  Future<({String path, String format})> publish(
    String rawPath,
    TrackMetadata metadata,
    String? cover,
    FormatProfile tier, {
    required bool Function() cancelled,
  }) async {
    final probe = await encoder.probeAudio(rawPath);
    if (probe == null || (probe.durationSeconds ?? 0) <= 0) {
      throw const DownloadFailure(
        'unreadableAudio',
        'The downloaded audio could not be read.',
      );
    }
    final input = probe.toAudioQuality(rawPath);
    final format = effectiveDownloadFormat(
      deviceFormat: deviceFormat(),
      requestedTier: tier,
      source: input,
    );
    final output = format.needsConversion(input)
        ? await encoder.convert(
            rawPath,
            format,
            '$rawPath.converted.${format.extension}',
          )
        : rawPath;
    await tagFile(output, metadata, cover);
    final ext = p.extension(output);
    final folder = Directory(
      p.join(
        root(),
        _component(metadata.album.artist, 'Unknown Artist'),
        _component(metadata.album.album, 'Unknown Album'),
      ),
    );
    await folder.create(recursive: true);
    final title = _component(metadata.title, 'Track');
    final number = metadata.tracknumber.toString().padLeft(2, '0');
    final disc = metadata.album.disctotal > 1 ? '${metadata.discnumber}-' : '';
    final stem = '$disc$number. $title';
    var id = 1;
    var finalPath = p.join(folder.path, '$stem$ext');
    if (cancelled()) throw const JobCancelled();
    while (FileSystemEntity.typeSync(finalPath, followLinks: false) !=
        FileSystemEntityType.notFound) {
      finalPath = p.join(folder.path, '$stem (${++id})$ext');
    }
    File(output).renameSync(finalPath);
    catalogue(finalPath);
    final label = output == rawPath ? input.label : format.label;
    return (path: finalPath, format: label.isEmpty ? 'Audio' : label);
  }

  static String _component(String value, String fallback) {
    final safe = cleanFilename(
      value.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ''),
    );
    if (safe.isEmpty || safe == '.' || safe == '..') return fallback;
    // Leave room for the disc/track number, extension and collision suffix.
    return String.fromCharCodes(safe.runes.take(54));
  }
}

class ProviderDownloadRunner {
  const ProviderDownloadRunner({
    required this.credentials,
    required this.completion,
    required this.deviceName,
    this.vpn = HostVpnGuard.new,
    this.clientFactory,
  });

  final Map<String, Object?>? Function(String, {String? requester}) credentials;
  final HostDownloadCompletion completion;
  final String deviceName;
  final HostVpnGuard Function() vpn;
  final SourceClientFactory? clientFactory;

  Future<void> run(ActiveDownload work) async {
    final job = work.request;
    final login = credentials(job.source, requester: job.requestedBy);
    if (login == null) {
      throw const DownloadFailure(
        'credentialsMissing',
        'Add this service\'s login in Settings (on any phone or computer).',
      );
    }
    final config = SourceConfig.fromTomlMap({job.source: login});
    final guard = vpn();
    final onCancel = work.whenStopped.then((_) => guard.close());
    unawaited(onCancel);
    String? vpnFailure;
    final events = guard.verdicts.listen((verdict) {
      if (!verdict.ok) vpnFailure = verdict.reason;
    });
    try {
      final verdict = await guard.check();
      if (!verdict.ok) {
        throw DownloadFailure(
          'vpnRequired',
          "$deviceName can't download now: its VPN is off or incomplete.",
        );
      }
      final target = Directory(completion.root());
      await target.create(recursive: true);
      // Keep acquisition and verified output on the same filesystem so
      // the final rename never exposes a partially-written library file.
      final scratch = await target.createTemp('.maian-download-');
      try {
        for (final (index, sourceItem) in job.items.indexed) {
          if (work.stopped || vpnFailure != null) throw const JobCancelled();
          work.transferring(index);
          final dir = await scratch.createTemp('item-');
          final tier = FormatProfile.tryParseTier(job.tier)!;
          final formats = <String>{};
          final paths = await downloadFromSource(
            item: ParsedSourceUrl(
              mediaType: sourceItem.kind.wire,
              id: sourceItem.id,
              source: job.source,
            ),
            downloadDir: dir.path,
            config: config,
            quality: _quality(job.source, job.tier),
            tempDir: scratch,
            clientFactory:
                clientFactory ??
                (source, config) => buildSourceClient(
                  source,
                  config,
                  http: IoSourceHttpClient(
                    clientFactory: guard.createBoundClient,
                  ),
                ),
            isCancelled: () => work.stopped || vpnFailure != null,
            byteProgress: (received, total) {
              if (!work.stopped && vpnFailure == null) {
                work.transferring(index, received: received, total: total);
              }
            },
            completeTrack: (path, metadata, cover) async {
              final result = await completion.publish(
                path,
                metadata,
                cover,
                tier,
                cancelled: () => work.stopped || vpnFailure != null,
              );
              formats.add(result.format);
              return result.path;
            },
          );
          if (paths.isEmpty) {
            throw const DownloadFailure(
              'noFiles',
              'This result contained no downloadable songs.',
            );
          }
          work.complete(index, formats.join(' / '), deviceName);
        }
      } finally {
        await scratch.delete(recursive: true);
      }
    } catch (_) {
      if (vpnFailure != null && !work.stopped) {
        throw DownloadFailure(
          'vpnLost',
          "$deviceName stopped downloading because its VPN changed.",
        );
      }
      rethrow;
    } finally {
      await events.cancel();
      await guard.close();
    }
  }

  static int _quality(String source, String tier) => switch ((source, tier)) {
    ('qobuz', 'hires') => 4,
    (_, 'mp3') => 1,
    _ => 2,
  };
}
