import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mai_an_core/formats.dart';
import 'package:path_provider/path_provider.dart';
import 'package:mai_an_core/search_result.dart';

import '../convert/convert.dart';
import '../core/progress_notify.dart';
import '../data/library_repository.dart';
import '../downloads/app_download_host.dart';
import '../downloads/companion_download.dart' show JobCancelled;
import '../downloads/completion_pipeline.dart';
import '../sync/companion_client.dart';
import '../ui/choice_menu.dart';
import 'library_controller.dart';

/// Replace a copy on the chosen device, keeping the original until its
/// verified replacement is in the catalogue.
class ConvertCopies {
  ConvertCopies(this.library, this.say, {this.fixed});

  final LibraryController library;
  final void Function(String) say;

  /// Whether this phone is Immutable: files here keep their quality.
  final bool Function()? fixed;
  bool _working = false;

  Future<void> show(
    BuildContext context,
    List<Track> tracks, {
    CompanionClient? host,
    String? hostName,
  }) async {
    final repo = library.repository;
    if (repo == null || !repo.writable || _working) return;
    if (host == null && (fixed?.call() ?? false)) {
      say('This phone is Immutable: files here keep their quality.');
      return;
    }
    final songs = <String, Track>{};
    for (final track in tracks) {
      final uid = track.songUid ?? await repo.songUidAt(track.path);
      if (uid != null) songs.putIfAbsent(uid, () => track);
    }
    if (!context.mounted) return;
    if (songs.isEmpty) {
      say('There are no library songs to convert.');
      return;
    }

    final local =
        isLocalPhoneTranscoderSupported && songs.values.any((t) => t.onPhone);
    if (!local && host == null) return;
    final on = hostName ?? 'Connected computer';
    await showChoiceMenu(
      context,
      title: 'Convert copies',
      entries: [
        if (local)
          ChoiceEntry(
            title: 'This phone',
            icon: Icons.phone_android_rounded,
            onChoose: () => _format(context, repo, songs, 'this phone'),
          ),
        if (host != null)
          ChoiceEntry(
            title: on,
            icon: Icons.computer_rounded,
            onChoose: () => _format(context, repo, songs, on, host: host),
          ),
      ],
    );
  }

  Future<void> _format(
    BuildContext context,
    LibraryRepository repo,
    Map<String, Track> songs,
    String device, {
    CompanionClient? host,
  }) => showChoiceMenu(
    context,
    title: 'Convert on $device',
    entries: [
      for (final format in FormatProfile.conversionProfiles)
        ChoiceEntry(
          title: format.shortLabel,
          detail: format.subtitle,
          why: TranscodeCapabilities.forPlatform().libraryConversionWhy(
            format,
            hasHost: host != null,
          ),
          onChoose: () => _request(context, repo, songs, device, format, host),
        ),
    ],
  );

  Future<void> _request(
    BuildContext context,
    LibraryRepository repo,
    Map<String, Track> songs,
    String device,
    FormatProfile format,
    CompanionClient? host,
  ) async {
    if (_working) return;
    _working = true;
    try {
      final local = <String, Track>{};
      final last = <String>{};
      // MP3s and AACs, which lose a second time.
      var again = 0;
      final int count;
      if (host == null) {
        // Replacing a Files provider original is outside the scope of a
        // phone conversion. Resolve symlinks before comparing the paths.
        final root = Platform.isIOS
            ? await (await getApplicationDocumentsDirectory())
                  .resolveSymbolicLinks()
            : null;
        var external = 0;
        for (final entry in songs.entries) {
          if (!entry.value.onPhone || entry.value.path.isEmpty) continue;
          if (root != null &&
              !(await File(
                entry.value.path,
              ).resolveSymbolicLinks()).startsWith('$root/')) {
            external++;
            continue;
          }
          final copies = await repo.songCopies(entry.key);
          final copy = copies
              .where((c) => c.here && c.path == entry.value.path)
              .firstOrNull;
          if (copy == null ||
              !format.smallerByHand(
                AudioQuality.fromExtension(
                  copy.format,
                  bitRate: copy.bitrate,
                  bitDepth: copy.bitDepth,
                  sampleRate: copy.sampleRate,
                ),
              )) {
            continue;
          }
          local[entry.key] = entry.value;
          if (!copy.lossless) again++;
          if (format.isLossy &&
              copy.lossless &&
              !copies.any((c) => !c.here && c.lossless)) {
            last.add(entry.key);
          }
        }
        if (external > 0) {
          say(
            'Skipped $external external copies. Import them into Mai An to convert them here.',
          );
          if (local.isEmpty) return;
        }
        count = local.length;
      } else {
        final preview = await host.convertLibrary(
          songs.keys.toList(),
          format.wire,
        );
        last.addAll(
          (preview['lastSongs'] as List? ?? const []).whereType<String>(),
        );
        count = (preview['count'] as int?) ?? 0;
        again = (preview['again'] as int?) ?? 0;
      }
      if (count == 0) {
        say('There are no copies to convert on $device.');
        return;
      }
      if (!context.mounted) return;
      final okay = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text('Convert $count ${count == 1 ? 'song' : 'songs'}?'),
          content: Text(
            'Replace the copies on $device with ${format.shortLabel} after checking each conversion.'
            '${again == 0 ? '' : '\n\n${again == count ? (count == 1 ? 'It is an MP3 or AAC' : 'They are MP3s or AACs') : '$again of them ${again == 1 ? 'is an MP3 or AAC' : 'are MP3s or AACs'}'} already: converting again loses quality a second time. A copy made from a lossless file sounds better.'}'
            '${last.isEmpty ? '' : '\n\nThis removes the only lossless copy of ${last.length} ${last.length == 1 ? 'song' : 'songs'}.'}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Convert'),
            ),
          ],
        ),
      );
      if (okay != true) return;
      if (host != null) {
        final result = await host.convertLibrary(
          songs.keys.toList(),
          format.wire,
          confirm: true,
          allowLast: last.toList(),
        );
        say(
          result['jobId'] != null
              ? 'Conversion queued on $device.'
              : 'The library changed. Review the copies again.',
        );
      } else {
        await _replaceLocal(repo, local, format, last);
      }
    } on Exception catch (e) {
      say('Conversion failed. $e');
    } on StateError catch (e) {
      say('Conversion failed. ${e.message}');
    } finally {
      _working = false;
    }
  }

  Future<void> _replaceLocal(
    LibraryRepository repo,
    Map<String, Track> songs,
    FormatProfile format,
    Set<String> last,
  ) async {
    final cancel = TranscodeCancel();
    final notifier = ProgressNotifier(
      'library-conversion',
      'Converting songs',
      onCancel: cancel.cancel,
      onTimeout: cancel.cancel,
    );
    final completion = DownloadCompletionPipeline(
      mediaScan: Platform.isAndroid ? AppDownloadHost.mediaScan : null,
    );
    var converted = 0;
    String? failure;
    try {
      for (final entry in songs.entries) {
        if (cancel.isCancelled) break;
        final track = entry.value;
        notifier.stage('Checking ${track.title}…');
        try {
          await completion.complete(
            DownloadCompletionRequest(
              sourcePath: track.path,
              source: 'library',
              targetDir: File(track.path).parent.path,
              requestedTier: format,
              cancel: cancel,
              replaceCopy: (output, input) => repo.replaceConverted(
                entry.key,
                track.path,
                output,
                losslessToLossy: input.lossless && format.isLossy,
                allowLast: last.contains(entry.key),
              ),
              onProgress: (_, percent, detail) {
                if (percent == null) {
                  notifier.stage('${track.title} · $detail');
                } else {
                  notifier.update(percent, 100, '${track.title} · $detail');
                }
              },
            ),
          );
          converted++;
        } on JobCancelled {
          break;
        } on DownloadCompletionException catch (e) {
          if (e.code == 'unchanged') continue;
          rethrow;
        }
      }
    } catch (e) {
      failure = 'Conversion stopped. $e';
    } finally {
      final result = '$converted of ${songs.length} converted.';
      final summary = failure == null ? result : '$result $failure';
      notifier.finish(summary, null, null, failure != null);
      say(summary);
      if (converted > 0) {
        await library.reload();
        await library.refreshDspCoverage();
      }
    }
  }
}
