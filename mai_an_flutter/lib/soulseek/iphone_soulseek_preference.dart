import 'dart:io';
import 'soulseek_session.dart';

/// Stored only in this app's sandbox, independently of shared config.toml.
class IPhoneSoulseekPreference {
  IPhoneSoulseekPreference(String dataDir)
    : file = File('$dataDir/iphone-soulseek-mode'),
      _skipConfirmation = File(
        '$dataDir/iphone-soulseek-skip-download-confirmation',
      );
  final File file;
  final File _skipConfirmation;

  // A missing marker asks on both new installs and upgrades from build 25.
  bool get askBeforeDownloading => !_skipConfirmation.existsSync();

  void saveAskBeforeDownloading(bool ask) {
    if (ask) {
      if (_skipConfirmation.existsSync()) _skipConfirmation.deleteSync();
    } else {
      _skipConfirmation.createSync();
    }
  }

  Future<IPhoneSoulseekMode?> read() async {
    if (!await file.exists()) return null;
    final value = (await file.readAsString()).trim();
    return IPhoneSoulseekMode.values.where((m) => m.name == value).firstOrNull;
  }

  Future<void> save(IPhoneSoulseekMode? mode) async {
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(mode?.name ?? 'off', flush: true);
    await tmp.rename(file.path);
  }
}
