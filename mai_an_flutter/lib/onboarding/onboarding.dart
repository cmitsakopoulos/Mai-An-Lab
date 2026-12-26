import 'dart:io';

import 'package:flutter/widgets.dart';

import '../core/app_config.dart';
import '../player/queue_store.dart' show Prefs;
import '../scan/ios_folders.dart';
import '../scan/library_folder.dart' show resolveFolders;
import '../scan/storage_paths.dart';
import '../settings/config_controller.dart';

/// The first run's state and its finish, without the UI: the `.onboarded`
/// marker, the config.toml update, the folder prefs and the tab to land on.
/// The flow itself is `first_run.dart` (docs/archive/PLAN_ONBOARDING.md).

/// `ACCENT_OPTIONS`.
const kOnboardingAccents = [
  ('#FFD60A', 'Gold'),
  ('#64D2FF', 'Cyan'),
  ('#BF5AF2', 'Violet'),
  ('#FF375F', 'Rose'),
  ('#30D158', 'Mint'),
];

/// The start pages (config key, label). "Jarvis" is the Hub tab's key.
const kOnboardingStartups = [
  ('Library', 'Library'),
  ('Search', 'Search'),
  ('Jarvis', 'Hub'),
];

/// Opens the wizard; (startup page, saved folder) once finished.
typedef OnboardingFlow =
    Future<(String, String)?> Function(BuildContext context);

const kOnboardingWelcome = "You're all set.";

/// What the marker holds once this first run is done. Installs from before
/// 5.3.0 hold "1", so everyone sees the 5.3.0 first run once (D3).
const kFirstRunMark = '5.3';

String onboardedMarkerPath(String dataDir) =>
    '$dataDir${Platform.pathSeparator}.onboarded';

/// No marker (a fresh install), or one from before 5.3.0. A state-bundle
/// restore writes the current mark, so a restored install skips it.
Future<bool> needsOnboarding(String dataDir) async {
  try {
    final f = File(onboardedMarkerPath(dataDir));
    if (!await f.exists()) return true;
    return (await f.readAsString()).trim() != kFirstRunMark;
  } catch (e) {
    debugPrint('Onboarding check failed: $e');
    return false;
  }
}

/// The first run's choices.
class OnboardingChoices {
  const OnboardingChoices({
    this.accent = '#FFD60A',
    this.startup = 'Library',
    required this.folder,
  });

  final String accent;
  final String startup;
  final String folder;
}

/// The suggested library folder: the public Music folder's `Streamrip`,
/// else the Music folder itself (`__init__`; not the app's sandbox).
String suggestedMusicDir(StoragePaths sp) {
  final music = sp.defaultMusicDir();
  final candidate = '$music/Streamrip';
  return Directory(candidate).existsSync() ? candidate : music;
}

/// What config.toml gets: only what the first run asks for. The views keep
/// their values (the template's on a fresh install, the user's own on an
/// update). [folder] is the already-checked one.
Map<String, Map<String, Object?>> onboardingConfigUpdate(
  OnboardingChoices c,
  String folder,
) {
  return <String, Map<String, Object?>>{
    'appearance': {'accent_color': c.accent},
    'general': {'startup_page': c.startup},
    'downloads': {'folder': folder},
  };
}

/// Resolves the storage paths, saved folder value (preserving an iOS
/// `ios-files:` reference), display label, and optional error for first start.
/// Never throws if a saved external Files folder was moved or is unavailable.
Future<
  ({
    StoragePaths storage,
    String folder,
    String folderDisplay,
    String? folderError,
  })
>
resolveOnboardingFolder(
  String dataDir, {
  Future<(String, String, StoragePaths)> Function(String)? resolve,
}) async {
  final (library, _, paths) = await (resolve ?? resolveFolders)(dataDir);
  if (paths.platform.documentsDir != null) {
    final prefs = Prefs(dataDir);
    await prefs.load();
    final rawLib = prefs.getString('library_path', '').trim();
    final config = await AppConfig.load(dataDir);
    final rawDl = config.downloadsFolder.trim();
    final rawRef = IosFolders.isReference(rawLib)
        ? rawLib
        : IosFolders.isReference(rawDl)
        ? rawDl
        : null;
    if (rawRef != null) {
      final resolved = paths.selectedFolders[rawRef];
      if (resolved != null) {
        return (
          storage: paths,
          folder: rawRef,
          folderDisplay: resolved,
          folderError: null,
        );
      }
      return (
        storage: paths,
        folder: rawRef,
        folderDisplay: 'Unavailable folder in Files',
        folderError: IosFolders.unavailable,
      );
    }
    if (IosFolders.isReference(library)) {
      return (
        storage: paths,
        folder: library,
        folderDisplay: 'Unavailable folder in Files',
        folderError: IosFolders.unavailable,
      );
    }
  }
  return (
    storage: paths,
    folder: library,
    folderDisplay: library,
    folderError: null,
  );
}

/// The marker, then the choices saved. Returns the
/// folder actually saved (a sandboxed or relative path falls back to the
/// public Music folder: it would strand every download).
Future<String> finishOnboarding({
  required String dataDir,
  required ConfigController config,
  required StoragePaths storage,
  required OnboardingChoices choices,
}) async {
  try {
    final marker = File(onboardedMarkerPath(dataDir));
    await marker.parent.create(recursive: true);
    await marker.writeAsString(kFirstRunMark);
  } catch (e) {
    debugPrint("Onboarding: couldn't write the marker: $e");
  }
  final folder =
      (storage.platform.documentsDir != null &&
              IosFolders.isReference(choices.folder)) ||
          storage.usable(choices.folder)
      ? choices.folder
      : storage.defaultMusicDir();
  await config.update(onboardingConfigUpdate(choices, folder));
  final prefs = Prefs(dataDir);
  await prefs.load();
  await prefs.set('folder_path', folder);
  await prefs.set('library_path', folder);
  await prefs.flush();
  return folder;
}
