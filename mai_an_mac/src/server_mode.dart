import 'dart:io';

import 'home.dart';
import 'os/os.dart';

/// Server mode is one switch (5.3). The role says nothing plays here; this
/// makes the computer itself a server: Mai An starts with it, comes back
/// after a crash, and keeps running without its page. `CompanionServer`
/// does the rest (staying awake, songs first).
class ServerMode {
  ServerMode({
    required this.settings,
    required this.quit,
    this.installed = true,
    void Function(String)? log,
  }) : _log = log ?? ((_) {});

  final Settings settings;

  /// Stops this process; the service takes over ([handOver]).
  final void Function() quit;

  /// False for a run with options of its own (a developer's, a test's) or
  /// in a container: the service would start something else.
  final bool installed;
  final void Function(String) _log;

  /// The service should start once this process has ended.
  bool handOver = false;

  /// Turning server mode on set up the start-up service, so turning it off
  /// removes it. One the user had switched on already stays.
  static const _mine = 'server_login';

  /// Whether server mode was set up once here: a start-up service switched
  /// off by hand after that stays off.
  static const _done = 'server_ready';

  bool get done => settings.get(_done) == true;

  Future<void> on({bool takeOver = true}) async {
    if (!installed) return;
    final os = HostOs.current;
    if (!os.loginItemEnabled()) settings.set(_mine, true);
    await os.setLoginItem(true, server: true);
    settings.set(_done, true);
    if (!os.loginItemEnabled()) {
      _log("Couldn't set Mai An to start with this computer");
      return;
    }
    if (takeOver && !os.isService && await os.canStartService()) {
      _log('Server mode: Mai An carries on as a service');
      handOver = true;
      quit();
    }
  }

  Future<void> off() async {
    settings.set(_done, false);
    if (!installed || settings.get(_mine) != true) return;
    settings.set(_mine, false);
    await HostOs.current.setLoginItem(false);
  }

  /// Whether `maian` runs the way the service would run it.
  static bool runsAsInstalled({required bool ownOptions}) =>
      !ownOptions &&
      Platform.resolvedExecutable.endsWith('/maian') &&
      !Platform.environment.containsKey('MAIAN_HOME') &&
      !Platform.environment.containsKey('MAIAN_CONTAINER');
}
