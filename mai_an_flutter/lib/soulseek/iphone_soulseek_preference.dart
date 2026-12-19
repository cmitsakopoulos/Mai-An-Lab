import 'dart:io';
import 'soulseek_session.dart';

/// Stored only in this app's sandbox, independently of shared config.toml.
class IPhoneSoulseekPreference {
  IPhoneSoulseekPreference(String dataDir)
    : file = File('$dataDir/iphone-soulseek-mode'),
      _keepMacSession = File('$dataDir/iphone-soulseek-keep-mac-session'),
      _skipConfirmation = File(
        '$dataDir/iphone-soulseek-skip-download-confirmation',
      ),
      _continueOverVpn = File('$dataDir/iphone-soulseek-continue-over-vpn');
  final File file;
  final File _skipConfirmation;
  final File _keepMacSession;

  bool get keepMacSession => _keepMacSession.existsSync();

  void saveKeepMacSession(bool keep) {
    if (keep) {
      _keepMacSession.createSync();
    } else if (_keepMacSession.existsSync()) {
      _keepMacSession.deleteSync();
    }
  }

  final File _continueOverVpn;

  // A missing marker disconnects when leaving: continuing needs an explicit choice.
  DirectLeavePolicy get directLeavePolicy => _continueOverVpn.existsSync()
      ? DirectLeavePolicy.continueOverVpn
      : DirectLeavePolicy.disconnect;

  void saveDirectLeavePolicy(DirectLeavePolicy policy) {
    if (policy == DirectLeavePolicy.continueOverVpn) {
      _continueOverVpn.createSync();
    } else if (_continueOverVpn.existsSync()) {
      _continueOverVpn.deleteSync();
    }
  }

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
