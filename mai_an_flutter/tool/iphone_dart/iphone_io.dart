/// dart:io on an iPhone, as far as `Platform` goes. test.sh puts it in the
/// place of dart:io in a copy of the app, because Platform.isIOS can't be
/// set in a test.
library;

import 'dart:io' as io;

export 'dart:io' hide Platform;

abstract final class Platform {
  static const isIOS = true;
  static const isAndroid = false, isMacOS = false, isLinux = false;
  static const isWindows = false, isFuchsia = false;
  static const operatingSystem = 'ios';
  static String get operatingSystemVersion =>
      io.Platform.operatingSystemVersion;
  static String get pathSeparator => io.Platform.pathSeparator;
  static Map<String, String> get environment => io.Platform.environment;
  static int get numberOfProcessors => io.Platform.numberOfProcessors;
  static String get localHostname => io.Platform.localHostname;
  static String get localeName => io.Platform.localeName;
  static String get executable => io.Platform.executable;
  static String get resolvedExecutable => io.Platform.resolvedExecutable;
  static String get version => io.Platform.version;
}
