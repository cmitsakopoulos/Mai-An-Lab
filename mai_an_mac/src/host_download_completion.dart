import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/file_names.dart';
import 'package:mai_an_core/formats.dart' show effectiveDownloadFormat;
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

  /// Takes the saved file into the library; its path when it went to another
  /// drive.
  final String? Function(String file) catalogue;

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
    finalPath = catalogue(finalPath) ?? finalPath;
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
