import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import '../scan/library_scanner.dart' show kScanExtensions;
import 'soulseek_models.dart';

bool indexesSoulseekFile(SoulseekFile file) =>
    kScanExtensions.contains('.${file.extension}');

Future<Directory> iphoneFileRoot(SoulseekFile file, Directory music) async {
  if (indexesSoulseekFile(file)) return music;
  final documents = Platform.isIOS
      ? await getApplicationDocumentsDirectory()
      : music.parent;
  return Directory('${documents.path}/Downloads');
}

const _app = MethodChannel('mai_an/app');

Future<bool> isPlayableDownload(String path) async =>
    !Platform.isIOS ||
    await _app.invokeMethod<bool>('isPlayableDownload', path) == true;

Future<void> checkIPhoneStorage(Directory directory, int size) async {
  if (!Platform.isIOS) return;
  final free = await _app.invokeMethod<int>(
    'availableDownloadBytes',
    directory.path,
  );
  if (free != null && size > free) {
    throw const FileSystemException(
      'There is not enough free storage on this iPhone.',
    );
  }
}

Future<void> shareSavedFile(String path) =>
    _app.invokeMethod<void>('shareSavedDownload', path);
