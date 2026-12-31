// A Companion of its own for trying the Linux window with real songs:
//
//   dart run tool/window_trial.dart <folder of songs> <home> [ui-port]
//
// It shares nothing with the one installed here: its own home and ports, no
// USB, no remote link, and it announces itself to nobody. Give it copies of
// songs. Ctrl-C ends it; the home stays for the next time.
import 'dart:io';

import '../src/ffmpeg.dart';
import '../src/home.dart';
import '../src/server.dart';
import '../src/ui_server.dart';

Future<void> main(List<String> args) async {
  if (args.length < 2) {
    stderr.writeln('window_trial.dart <folder of songs> <home> [ui-port]');
    exit(64);
  }
  final music = Directory(args[0]).absolute;
  final home = MaiAnHome(Directory(args[1]).absolute.path);
  final settings = Settings.load(home)
    ..set('role', 'companion')
    ..set('receive_dir', '${home.root.path}/received')
    ..set('companion_update_check', false);
  final srv = CompanionServer(
    home: home,
    settings: settings,
    ffmpeg: await Ffmpeg.find(),
    port: 0,
    deviceName: 'Window trial',
    usb: false,
    p2p: false,
    beaconUdpPort: 0,
    beaconTargets: const [],
  )..notifier = (_, _) {};
  await srv.start();
  srv.finishFirstRun();
  if (!srv.home.catalogue.locations().any((l) => l['root'] == music.path)) {
    srv.locations.add(music.path);
  }
  final ui = UiServer(srv, port: args.length > 2 ? int.parse(args[2]) : 8970);
  await ui.start();
  print('Trial page: ${ui.url}');
  Future<void> end(ProcessSignal _) async {
    await ui.stop();
    await srv.stop();
    exit(0);
  }

  ProcessSignal.sigint.watch().listen(end);
  ProcessSignal.sigterm.watch().listen(end);
}
