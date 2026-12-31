/// Single source of truth for the Flutter app's displayed version.
///
/// Kept in lockstep with `pubspec.yaml` (`version: $kAppVersion+$kAppBuildNumber`)
/// and enforced by `test/app_version_test.dart`.
///
/// SemVer 2.0.0, Git tags `vMAJOR.MINOR.PATCH` (no dot after `v`). The
/// first public release of the Dart app is `3.0.0`, after the Python/Flet
/// releases `v.1.0.0`–`v.2.0.0`; `0.1.0`–`0.3.0` were the rewrite's
/// unreleased milestones.
///
/// The build number is the Android versionCode: it only ever goes up.
const String kAppVersion = '5.3.0';
const int kAppBuildNumber = 102;
