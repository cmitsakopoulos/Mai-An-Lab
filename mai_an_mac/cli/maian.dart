import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart' show DeviceRole;
import 'package:mai_an_core/host_vpn.dart' show HostVpnGuard;

import '../src/backup.dart' show applyPendingRestore;
import '../src/beacon.dart' show udpPort;
import '../src/builder.dart' show guessFlutterProject;
import '../src/ffmpeg.dart';
import '../src/home.dart';
import '../src/layout_here.dart' show LibraryLayout;
import '../src/mcp_bridge.dart';
import '../src/net.dart';
import '../src/notices.dart';
import '../src/os/os.dart';
import '../src/self_update.dart';
import '../src/server.dart';
import '../src/server_mode.dart';
import '../src/stop_guard.dart';
import '../src/ui_server.dart';
import '../src/updates.dart' show guessEngineDir;

const _usage = '''
maian: Mai An Companion

  maian [serve]            Pair the phone, offload analysis, move files.
                           Opens the control page in your browser.
  maian open               Open the page, starting the Companion if needed.
                           Started this way it stops when the page is
                           closed (what the app icon on Linux runs).
  maian send FILE...       Queue audio files for the phone (while serve runs).
  maian status             What serve is doing right now.
  maian pin                The PIN that pairs a device with this computer.
                           --new: another one. That also opens pairing
                           again after too many wrong PINs.
  maian publish APP.apk    Offer this build of the phone app (or its Soulseek
                           engine) to the phone.
  maian build              Build the phone app here and offer it to the
                           phone (the Updates page's Build button), then
                           follow it until the phone has it installed.
                           --bump / --no-bump: raise +N or not (default:
                           the page's switch). --no-wait: stop once offered.
  maian quit               Stop a running serve.
  maian server on|off      Make this computer the server, or a Companion
                           again: nothing plays here, it starts with the
                           computer, stays awake on mains power and comes
                           back after a crash.
  maian service on|off     Start serve with the computer (a systemd user
                           service on Linux, a login item on a Mac), or not.
  maian page-link          A sign-in link for opening the control page in a
                           browser on another device (works once, 5 minutes).
  maian version            Which Companion this is.
  maian mcp                Let an MCP client (Claude Desktop, Claude Code…)
                           use your library, through the running serve. Turn
                           it on first in Settings → Other apps.

serve options
  --port N          Phone-facing port (default 8945)
  --ui-port N       Control page port (default 8946)
  --pin NNNN        Use this pairing PIN (4 digits) instead of a random
                    one; MAIAN_PIN does the same
  --receive-dir D   Where tracks sent from the phone are saved
  --home D          Where maian keeps its files
  --no-open         Don't open the browser
  --sync C          What this computer keeps: mirror (every song) |
                    independent (what is added here and the songs marked).
                    A server started from a terminal without one asks there;
                    otherwise its control page asks
  --sync-quality Q  The quality it keeps them in: original (at first) |
                    flac_16 | opus_256k | opus_192k | opus_160k | aac_320k |
                    aac_256k | aac_192k
  --quit-with-page  Stop once the last open page is closed (on a Linux desktop
                    also without it, unless started from a terminal, with
                    --headless or as the service)
  --headless        Run as a server: no browser, no desktop notifications,
                    no file-manager buttons (on by default without a desktop)
  --no-announce     Don't broadcast to the network (still answers queries)
  --no-notify       No desktop notifications this run
  --no-usb          Leave USB alone (no phone over the cable)
  --no-remote       No remote link: the phone reaches this computer only on Wi-Fi or USB
  --udp-port N      Discovery port to listen on (default 54545)
  --watch-apk D     Offer each new D/app-release.apk to the phone
  --default-watch-apk D
                    The same, unless a folder (or none) was chosen before
  --watch-engine D  Offer each new Soulseek engine build found under D
                    (com.maian.soulseek_engine-Signed.apk) with the app
  --default-watch-engine D
                    The same, unless a folder (or none) was chosen before
  --flutter-project D
                    Build the phone app from D (the page's Build button)
  --default-flutter-project D
                    The same, unless a project was chosen before

send options
  --quality Q       original | aac_256k | aac_vbr_max   (default: original, up to what the phone keeps)
  --no-dsp          Skip analysing the tracks first
''';

Future<void> main(List<String> args) async {
  // Before anything else: `maian --help` used to fall through to serve.
  if (args.any((a) => a == '--help' || a == '-h')) {
    stdout.write(_usage);
    return;
  }
  if (args.length == 1 &&
      (args.first == '--version' || args.first == 'version')) {
    stdout.writeln('maian $appVersion');
    return;
  }
  final cmd = args.isNotEmpty && !args.first.startsWith('-')
      ? args.first
      : 'serve';
  final rest = args.isNotEmpty && !args.first.startsWith('-')
      ? args.sublist(1)
      : args;
  switch (cmd) {
    case 'serve':
      // A client that hangs up while its connection waits to be accepted
      // makes dart:io's HttpServer throw OSError (EINVAL) from setOption,
      // outside any handler, which used to stop the whole Companion. Such
      // socket errors are only logged; anything else still stops it.
      await runZonedGuarded(() => _exitWith(() => _serve(_Args(rest))), _stray);
    case 'open':
      await runZonedGuarded(() => _exitWith(() => _open(rest)), _stray);
    case 'send':
      exit(await _send(_Args(rest)));
    case 'status':
      exit(await _status(_Args(rest)));
    case 'publish':
      exit(await _publish(_Args(rest)));
    case 'build':
      exit(await _build(_Args(rest)));
    case 'quit' || 'stop':
      exit(await _quit(_Args(rest)));
    case 'mcp':
      final a = _Args(rest);
      exit(
        await mcpBridge(
          MaiAnHome.resolve(a.opts['home']),
          port: a.intOpt('ui-port'),
        ),
      );
    case 'service':
      exit(await _service(rest));
    case 'server':
      exit(await _serverMode(rest));
    case 'pin':
      exit(await _pin(_Args(rest)));
    case 'page-link':
      exit(await _pageLink(_Args(rest)));
    case 'help':
      stdout.write(_usage);
    default:
      stderr.write('Unknown command "$cmd".\n$_usage');
      exit(64);
  }
}

/// Socket errors outside any handler are only logged; others stop it.
void _stray(Object e, StackTrace st) {
  if (e is OSError || e is SocketException) {
    stderr.writeln('Ignored a socket error: $e');
    return;
  }
  stderr
    ..writeln('Unhandled exception:')
    ..writeln(e)
    ..writeln(st);
  exit(255);
}

/// Whether a terminal started this (Linux). Dart takes /dev/null, what an
/// icon or systemd gives, for a terminal too.
bool _inTerminal() {
  try {
    return RegExp(
      r'^/dev/(pts/|tty|console)',
    ).hasMatch(Link('/proc/self/fd/0').targetSync());
  } on FileSystemException {
    return false;
  }
}

/// How long a running Companion gets to answer before it counts as stuck.
const _answers = Duration(seconds: 5);

/// Ends with what [run] returns, and with 1 when it throws: a start that
/// fails half-way must not leave the other half running.
Future<void> _exitWith(Future<int> Function() run) async {
  final int code;
  try {
    code = await run();
  } catch (e, st) {
    stderr.writeln('Stopped: $e\n$st');
    exit(1);
  }
  exit(code);
}

class _Args {
  _Args(List<String> raw) {
    for (var i = 0; i < raw.length; i++) {
      final a = raw[i];
      if (a.startsWith('--')) {
        final eq = a.indexOf('=');
        final key = eq < 0 ? a.substring(2) : a.substring(2, eq);
        if (eq >= 0) {
          opts[key] = a.substring(eq + 1);
        } else if (_flags.contains(key)) {
          flags.add(key);
        } else if (i + 1 < raw.length) {
          opts[key] = raw[++i];
        } else {
          opts[key] = '';
        }
      } else {
        positional.add(a);
      }
    }
  }
  static const _flags = {
    'new',
    'no-open',
    'no-dsp',
    'help',
    'no-announce',
    'no-usb',
    'no-remote',
    'no-trust-loopback',
    'no-notify',
    'headless',
    'bump',
    'no-bump',
    'no-wait',
    'quit-with-page',
  };
  final opts = <String, String>{};
  final flags = <String>{};
  final positional = <String>[];
  int? intOpt(String k) => opts[k] == null ? null : int.tryParse(opts[k]!);
}

String _stamp() {
  final t = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
}

/// Under systemd (it sets INVOCATION_ID) the journal stamps each line itself.
final _underSystemd = Platform.environment.containsKey('INVOCATION_ID');

void _log(String m) => stdout.writeln(_underSystemd ? m : '[${_stamp()}] $m');

/// Sync this computer (5.3 H2) from the command line: `--sync` answers it,
/// and a server started from a terminal with no answer yet asks there
/// (Mirror first, as a server usually holds everything; the user picks).
/// False on a choice or quality it doesn't know.
bool _syncChoice(_Args a, Settings settings, {required bool server}) {
  if (a.opts['sync'] case final given?) {
    final q = a.opts['sync-quality'];
    final quality = LibraryLayout.quality(q);
    if (q != null && quality == null) {
      stderr.writeln(
        'Unknown --sync-quality "$q": '
        '${FormatProfile.deviceFormats.map((f) => f.wire).join(', ')}.',
      );
      return false;
    }
    try {
      LibraryLayout.store(settings, given, quality: quality);
    } on ArgumentError {
      stderr.writeln('Unknown --sync "$given": mirror or independent.');
      return false;
    }
    _log('Sync this computer: $given');
    return true;
  }
  if (!server || LibraryLayout.chosenIn(settings) || !stdin.hasTerminal) {
    return true;
  }
  stdout.write('''
What does this server keep? Every device sees every song; this decides which
files the server holds, as the original files. Settings can change it later.
  1  Mirror       every song; new ones come here by themselves
  2  Independent  what is added here and the songs marked; the rest streams
Choose 1 or 2 (Enter for Mirror): ''');
  final pick = switch (stdin.readLineSync()?.trim()) {
    '' || '1' => 'mirror',
    '2' => 'independent',
    _ => null,
  };
  if (pick == null) {
    stdout.writeln('Not answered: your phone or the control page will ask.');
    return true;
  }
  LibraryLayout.store(settings, pick);
  _log('Sync this computer: $pick');
  return true;
}

/// Opens the page of the Companion running here, or starts one that ends
/// with its page (5.3: the app icon on Linux).
Future<int> _open(List<String> rest) async {
  if (!HostOs.current.hasDesktop) {
    stderr.writeln('No desktop here: use maian serve.');
    return 1;
  }
  final a = _Args(rest);
  try {
    await _call(a, 'POST', '/api/page/expect', timeout: _answers);
  } on StateError {
    return _serve(_Args([...rest, '--quit-with-page']));
  }
  final home = MaiAnHome.resolve(a.opts['home']);
  final port = a.intOpt('ui-port') ?? home.uiPortFile.readAsStringSync().trim();
  await openPage(home, 'http://localhost:$port/');
  return 0;
}

/// Makes this the one Companion on [home]. One that is starting or stopping
/// gets 10 s to finish; false as soon as one answers there.
Future<bool> _claim(MaiAnHome home) async {
  final until = DateTime.now().add(const Duration(seconds: 10));
  while (!home.claim()) {
    try {
      await _call(
        _Args(['--home', home.root.path]),
        'GET',
        '/api/state',
        timeout: _answers,
      );
      return false;
    } on StateError {
      if (DateTime.now().isAfter(until)) return false;
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  return true;
}

/// The environment's [name], or null when it is unset or empty.
String? _env(String name) {
  final v = Platform.environment[name]?.trim() ?? '';
  return v.isEmpty ? null : v;
}

Future<int> _serve(_Args a) async {
  final pin = a.opts['pin'] ?? _env('MAIAN_PIN');
  if (pin != null && !RegExp(r'^[0-9]{4}$').hasMatch(pin)) {
    stderr.writeln('The pairing PIN is 4 digits, such as 4821.');
    return 64;
  }
  final home = MaiAnHome.resolve(a.opts['home']);
  if (!await _claim(home)) {
    stderr.writeln('Mai An Companion is already running on ${home.root.path}.');
    // Clicked twice: show the one that runs. A service fails instead, so
    // systemd tries again and takes over once the other has stopped.
    if (a.flags.contains('no-open') ||
        a.flags.contains('headless') ||
        !HostOs.current.hasDesktop ||
        !home.uiPortFile.existsSync()) {
      return 1;
    }
    final port = home.uiPortFile.readAsStringSync().trim();
    await openPage(home, 'http://localhost:$port/');
    return 0;
  }
  final guard = await StopGuard.start();
  // From here on, so a stop during the start isn't missed.
  final quit = Completer<void>();
  void onSignal(ProcessSignal _) {
    if (!quit.isCompleted) quit.complete();
  }

  ProcessSignal.sigint.watch().listen(onSignal);
  if (HostOs.current.watchesSigterm) {
    ProcessSignal.sigterm.watch().listen(onSignal);
  }
  // `killall maian` and the system monitor see its name, not "dart:maian".
  if (Platform.isLinux) {
    try {
      File('/proc/self/comm').writeAsStringSync('maian');
    } catch (_) {}
  }
  // A restore chosen on the page is put back before anything opens.
  final restored = applyPendingRestore(home);
  if (restored != null) _log(restored);
  final settings = Settings.load(home);
  if (a.opts['receive-dir'] case final d? when d.isNotEmpty) {
    settings.set('receive_dir', d);
  }
  final ffmpeg = await Ffmpeg.find();
  // A server with no screen (or --headless): nothing to open or notify on.
  final headless = a.flags.contains('headless') || !HostOs.current.hasDesktop;
  // On a Linux desktop nothing runs out of sight: without a terminal to end
  // it from, and not the service the user switched on, it goes with its page
  // however it was started (an icon from an older version).
  // A server never does.
  // As CompanionServer.role decides it, before the server exists.
  final role = settings.get('role');
  final withPage =
      role != 'server' &&
      (a.flags.contains('quit-with-page') ||
          (Platform.isLinux &&
              !headless &&
              !_inTerminal() &&
              !HostOs.current.loginItemEnabled()));
  final asServer =
      role == 'server' ||
      (headless && (Platform.isLinux || role != 'companion'));
  if (!_syncChoice(a, settings, server: asServer)) return 64;
  final server = CompanionServer(
    headless: headless,
    home: home,
    settings: settings,
    ffmpeg: ffmpeg,
    port: a.intOpt('port') ?? defaultPort,
    pin: pin,
    deviceName: await HostOs.current.computerName(),
    // Hidden, for tests: pairing by PIN even over loopback.
    trustLoopback: !a.flags.contains('no-trust-loopback'),
    // The phone over a USB cable; --no-usb leaves the computer's USB bus alone.
    usb: !a.flags.contains('no-usb'),
    // The remote link (iroh); --no-remote keeps the computer LAN/USB-only.
    p2p: !a.flags.contains('no-remote'),
    beaconUdpPort: a.intOpt('udp-port') ?? udpPort,
    beaconTargets: a.flags.contains('no-announce') ? const [] : null,
    // Linux without a desktop is the server, always (5.2 D17); with one it
    // is a Companion like a Mac (5.3 fixes N3), also when the service
    // started before anyone logged in.
    serverOnly:
        Platform.isLinux &&
        headless &&
        (a.flags.contains('headless') || !HostOs.current.desktopInstalled),
    vpnCheck:
        Platform.isMacOS ||
        (Platform.isLinux && File(HostVpnGuard.helper).existsSync()),
    log: _log,
  );
  if (a.flags.contains('no-notify')) server.notifier = (_, _) {};
  HostOs.current.noteStopped(false);
  void stop() {
    if (!quit.isCompleted) quit.complete();
  }

  final mode = ServerMode(
    settings: settings,
    // The page that asked gets its answer first.
    quit: () => Timer(const Duration(seconds: 1), stop),
    installed: ServerMode.runsAsInstalled(
      ownOptions: a.opts.keys.any(
        (k) => !k.startsWith('default-') && !k.startsWith('sync'),
      ),
    ),
    log: _log,
  );
  server
    ..standby = true
    ..onRole = (role) =>
        unawaited(role == DeviceRole.server ? mode.on() : mode.off());
  final int port;
  try {
    port = await server.start();
  } catch (e) {
    stderr.writeln('Could not start: $e');
    return 1;
  }
  server.startFacts();
  if (a.opts['watch-apk'] case final d? when d.isNotEmpty) {
    server.updates.setWatchDir(d);
  } else if (a.opts['default-watch-apk'] case final d?
      when d.isNotEmpty && settings.get('apk_watch_dir') == null) {
    server.updates.setWatchDir(d);
  }
  if (a.opts['watch-engine'] case final d? when d.isNotEmpty) {
    server.updates.setEngineWatchDir(d);
  } else if (settings.get('engine_watch_dir') == null) {
    // The project may not exist yet: watching it costs nothing, and the
    // first build is offered without a trip to the page.
    final d =
        a.opts['default-watch-engine'] ??
        guessEngineDir(Directory.current.path);
    if (d != null && d.isNotEmpty) server.updates.setEngineWatchDir(d);
  }
  if (a.opts['flutter-project'] case final d? when d.isNotEmpty) {
    server.builder.setProject(d);
  } else if (settings.get('flutter_project') == null) {
    final d =
        a.opts['default-flutter-project'] ??
        guessFlutterProject(Directory.current.path);
    if (d != null && File('$d/pubspec.yaml').existsSync()) {
      server.builder.setProject(d);
    }
  }
  // A server from before 5.3: set up once, and it carries on as it runs.
  if (role == 'server' && !server.serverOnly && !mode.done) {
    unawaited(mode.on(takeOver: false));
  }
  final ui = UiServer(
    server,
    port: a.intOpt('ui-port') ?? defaultUiPort,
    log: _log,
    onQuit: () {
      HostOs.current.noteStopped(true);
      stop();
    },
  );
  await ui.start();
  home.uiPortFile.writeAsStringSync('${ui.port}');
  // Its own updates from GitHub (4.3). A developer build (watching a
  // checkout) and a bare `dart run` only check.
  server.selfUpdate = SelfUpdate(
    home: home,
    settings: settings,
    version: appVersion,
    bundle: SelfUpdate.bundleOf(Platform.resolvedExecutable),
    devBuild: a.opts['default-watch-apk'] != null,
    endsWithPage: withPage,
    log: _log,
    onChange: server.changed,
    onAvailable: (v) => server.post(
      Notice('Mai An Companion', '$v is out: update from Settings'),
    ),
    quit: () {
      HostOs.current.noteStopped(true);
      stop();
    },
  )..start();

  final ips = [
    for (final i in await localInterfaces())
      if (!i.vpn) i.ip,
  ];
  stdout.writeln('''

  Mai An Companion ${appVersion}

  Phone address   ${ips.isEmpty ? 'no network' : ips.map((i) => '$i:$port').join('  ')}
  Pairing PIN     ${server.pin}
  Control page    ${ui.url}
  Received into   ${server.receiveDir}
  Files kept in   ${home.root.path}
  ffmpeg          ${ffmpeg?.path ?? 'NOT FOUND (${HostOs.current.installHint('ffmpeg')}): offload and AAC need it'}
  Discovery       UDP ${server.beaconPort}
  Phone app from  ${server.builder.project ?? 'no Flutter project chosen'}
  App updates     ${server.updates.watchDir == null ? 'drop an APK on the control page' : 'watching ${server.updates.watchDir}'}
  Soulseek engine ${server.updates.engineWatchDir == null ? 'drop its APK on the control page' : 'watching ${server.updates.engineWatchDir}'}
''');
  if (headless) {
    stdout.writeln(
      server.setup.due
          ? '''
  A new server. On your phone: Hub → Devices & Sync → Add a computer → Find it
  nearby, then the PIN above. The phone asks the rest.
'''
          : ui.remoteOn
          ? '''
  Running as a server. Its page opens from your phone (Hub → Devices & Sync), or
  in another computer's browser with the link that this gives:
    maian page-link
'''
          : '''
  Running as a server. Its page is closed to other devices.
''',
    );
  }
  final wanted = a.intOpt('port') ?? defaultPort;
  if (wanted != 0 && port != wanted) {
    _log('Port $wanted was busy: the phone needs $port');
  }
  _log('Waiting for the phone. Ctrl-C to stop.');
  if (withPage) {
    server.endWithPages(() {
      if (!quit.isCompleted) quit.complete();
    });
  }
  if (!headless && !a.flags.contains('no-open')) {
    unawaited(openPage(home, ui.url));
  }

  final done = Completer<void>();
  var stopping = false;
  Future<void> shutdown() async {
    if (stopping) return;
    stopping = true;
    guard.stopping();
    _log('Stopping');
    try {
      home.uiPortFile.deleteSync();
    } catch (_) {}
    try {
      await ui.stop();
      await server.stop();
    } catch (e) {
      _log('While stopping: $e');
    }
    done.complete();
  }

  unawaited(quit.future.then((_) => shutdown()));
  await done.future;
  if (mode.handOver && !await HostOs.current.startService()) {
    stderr.writeln('The service did not start: maian service status');
    return 1;
  }
  return 0;
}

/// Talk to the running `maian serve` through its control port.
/// With a [timeout], one that doesn't answer in time counts as not running.
Future<Map<String, Object?>> _call(
  _Args a,
  String method,
  String path, {
  Object? body,
  Duration? timeout,
}) async {
  final home = MaiAnHome.resolve(a.opts['home']);
  var port = a.intOpt('ui-port');
  if (port == null) {
    try {
      port = int.parse(home.uiPortFile.readAsStringSync().trim());
    } catch (_) {
      throw StateError('maian serve is not running. Start it first.');
    }
  }
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 3);
  // Closing the client ends whatever it waits for.
  final late = timeout == null
      ? null
      : Timer(timeout, () => http.close(force: true));
  try {
    final req = await http.openUrl(
      method,
      Uri.parse('http://127.0.0.1:$port$path'),
    );
    req.headers.set('x-maian', '1');
    if (body != null) {
      final bytes = utf8.encode(jsonEncode(body));
      req.headers.contentType = ContentType.json;
      req.contentLength = bytes.length;
      req.add(bytes);
    }
    final resp = await req.close();
    final text = await utf8.decodeStream(resp);
    final v = jsonDecode(text);
    if (resp.statusCode != 200) {
      throw StateError(v is Map ? '${v['error']}' : 'HTTP ${resp.statusCode}');
    }
    return v as Map<String, Object?>;
  } on SocketException {
    throw StateError('maian serve is not running. Start it first.');
  } on HttpException catch (e) {
    throw StateError('maian serve did not answer: ${e.message}');
  } on FormatException {
    throw StateError('Something else answers on port $port.');
  } finally {
    late?.cancel();
    http.close(force: true);
  }
}

Future<int> _send(_Args a) async {
  if (a.positional.isEmpty) {
    stderr.write('Give at least one file.\n$_usage');
    return 64;
  }
  final paths = <String>[];
  for (final p in a.positional) {
    final f = File(p);
    if (!f.existsSync()) {
      stderr.writeln('Not found: $p');
      return 66;
    }
    paths.add(f.absolute.path);
  }
  try {
    stdout.writeln(
      'Preparing ${paths.length} file${paths.length == 1 ? '' : 's'}…',
    );
    final r = await _call(
      a,
      'POST',
      '/api/send',
      body: {
        'paths': paths,
        'wait': true,
        'dsp': !a.flags.contains('no-dsp'),
        if (a.opts['quality'] != null) 'quality': a.opts['quality'],
      },
    );
    stdout.writeln(
      'Queued ${r['queued']}. The phone picks them up when connected.',
    );
    return 0;
  } on StateError catch (e) {
    stderr.writeln(e.message);
    return 1;
  }
}

Future<int> _publish(_Args a) async {
  if (a.positional.length != 1) {
    stderr.write('Give one .apk file.\n$_usage');
    return 64;
  }
  final f = File(a.positional.first);
  if (!f.existsSync()) {
    stderr.writeln('Not found: ${f.path}');
    return 66;
  }
  try {
    final r = await _call(
      a,
      'POST',
      '/api/update/publish',
      body: {'path': f.absolute.path},
    );
    final u = r['update'] as Map<String, Object?>;
    stdout.writeln(
      'Offering Mai An ${u['version_name']} (${u['version_code']}) to the phone.',
    );
    return 0;
  } on StateError catch (e) {
    stderr.writeln(e.message);
    return 1;
  }
}

/// Build, offer, and follow the phone until it has installed the build.
Future<int> _build(_Args a) async {
  try {
    final r = await _call(
      a,
      'POST',
      '/api/build/start',
      body: {
        if (a.flags.contains('bump')) 'bump': true,
        if (a.flags.contains('no-bump')) 'bump': false,
      },
    );
    if (r['started'] == false) {
      stdout.writeln('A build is already running; following it.');
    }
    // Build lines as they come (the state carries the last 150).
    var seen = 0;
    String? startedAt;
    Map<String, Object?> build;
    while (true) {
      await Future<void>.delayed(const Duration(seconds: 1));
      final s = await _call(a, 'GET', '/api/state');
      build = (s['build'] as Map).cast<String, Object?>();
      final lines = (build['lines'] as List? ?? const []);
      final total = (build['line_count'] as num?)?.toInt() ?? lines.length;
      if ('${build['started_at']}' != startedAt) {
        startedAt = '${build['started_at']}';
        seen = 0;
      }
      final first = total - lines.length;
      for (
        var i = (seen - first).clamp(0, lines.length);
        i < lines.length;
        i++
      ) {
        stdout.writeln('  ${lines[i]}');
      }
      seen = total;
      final phase = build['phase'];
      if (phase == 'done' || phase == 'failed' || phase == 'cancelled') break;
    }
    switch (build['phase']) {
      case 'failed':
        stderr.writeln('Build failed: ${build['error']}');
        return 1;
      case 'cancelled':
        stderr.writeln('Build cancelled.');
        return 1;
    }
    stdout.writeln('Built ${build['built']}: offered to the phone.');
    if (a.flags.contains('no-wait')) return 0;
    stdout.writeln('Waiting for the phone (open Mai An if it sleeps)…');
    final since = DateTime.now().millisecondsSinceEpoch - 5000;
    final until = DateTime.now().add(const Duration(minutes: 15));
    String? last;
    while (DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(seconds: 2));
      final s = await _call(a, 'GET', '/api/state');
      final u = (s['update'] as Map?)?.cast<String, Object?>();
      final ph = (u?['phone'] as Map?)?.cast<String, Object?>();
      if (ph == null || ((ph['at'] as num?) ?? 0) < since) continue;
      final st = '${ph['state']}';
      if (st != last) {
        last = st;
        final pct = ph['progress'] is num
            ? ' ${((ph['progress'] as num) * 100).round()}%'
            : '';
        stdout.writeln('  phone: $st$pct');
      }
      if (st == 'installed') {
        stdout.writeln('Installed on ${ph['device'] ?? 'the phone'}.');
        return 0;
      }
      if (st == 'failed' || st == 'declined') {
        stderr.writeln(
          'The phone ${st == 'failed' ? 'could not install it' : 'declined it'}'
          '${ph['error'] != null ? ': ${ph['error']}' : '.'}',
        );
        return 1;
      }
    }
    stderr.writeln(
      'The phone has not installed it yet; it stays offered on the Mac.',
    );
    return 2;
  } on StateError catch (e) {
    stderr.writeln(e.message);
    return 1;
  }
}

/// Says "Stopped." only once the process is gone: asks it, then signals it,
/// then ends it, so one that hangs or lost its port file stops too.
Future<int> _quit(_Args a) async {
  final home = MaiAnHome.resolve(a.opts['home']);
  var asked = true;
  try {
    await _call(a, 'POST', '/api/quit', timeout: _answers);
  } on StateError {
    asked = false;
  }
  Future<bool> gone(Duration within) async {
    final until = DateTime.now().add(within);
    while (!home.claim()) {
      if (DateTime.now().isAfter(until)) return false;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return true;
  }

  if (!asked && home.claim()) {
    stderr.writeln('Mai An Companion is not running.');
    return 1;
  }
  const patience = Duration(seconds: 12); // StopGuard.grace and a little
  var ended = asked && await gone(patience);
  for (final s in [ProcessSignal.sigterm, ProcessSignal.sigkill]) {
    if (ended) break;
    // Read each time, while it holds the files: never someone else's id.
    final p = home.holder;
    if (p == null) break;
    stdout.writeln('It does not answer: ending process $p…');
    Process.killPid(p, s);
    // One paused with Ctrl-Z hears the signal only once it runs again.
    if (s == ProcessSignal.sigterm) Process.killPid(p, ProcessSignal.sigcont);
    ended = await gone(patience);
  }
  if (!ended) {
    stderr.writeln('It is still running. End "maian" in the system monitor.');
    return 1;
  }
  stdout.writeln('Stopped.');
  return 0;
}

Future<int> _status(_Args a) async {
  try {
    final s = await _call(a, 'GET', '/api/state');
    final clients = (s['clients'] as List).cast<Map<String, Object?>>();
    final live = clients.where((c) => (c['ago'] as int) < 45).toList();
    stdout.writeln(
      live.isEmpty
          ? 'Phone: not connected (PIN ${s['pin']}, port ${s['port']})'
          : 'Phone: ${live.first['name']} at ${live.first['ip']}',
    );
    final o = s['offload'] as Map<String, Object?>;
    stdout.writeln(
      (o['total'] as int) == 0
          ? 'Offload: idle (${s['cached_tracks']} tracks cached)'
          : 'Offload: ${o['done']}/${o['total']}'
                '${o['active'] == true ? ' (running)' : ''}, ${o['failed']} failed',
    );
    stdout.writeln(
      'Waiting for the phone: ${(s['pending'] as List).length} tracks',
    );
    final up = (s['update'] as Map<String, Object?>)['current'] as Map?;
    stdout.writeln(
      up == null
          ? 'App update: none offered'
          : 'App update: offering ${up['version_name']} (${up['version_code']})',
    );
    stdout.writeln(
      'Received: ${(s['received'] as List).length} recent tracks in ${s['receive_dir']}',
    );
    return 0;
  } on StateError catch (e) {
    stderr.writeln(e.message);
    return 1;
  }
}

/// `maian pin`: what a new device asks for, once serve runs. The service was
/// often started a moment ago (install.sh), so it waits a little for it.
Future<int> _pin(_Args a) async {
  final until = DateTime.now().add(const Duration(seconds: 10));
  while (true) {
    try {
      if (a.flags.contains('new')) await _call(a, 'POST', '/api/rotate-pin');
      final s = await _call(a, 'GET', '/api/state');
      final ips = (s['ips'] as List? ?? const []).join(', ');
      stdout.writeln('PIN ${s['pin']}  (${ips.isEmpty ? 'no network' : ips})');
      if (s['pin_paused'] case final String why) stdout.writeln(why);
      return 0;
    } on StateError catch (e) {
      if (DateTime.now().isAfter(until)) {
        stderr.writeln(e.message);
        return 1;
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
  }
}

/// `maian page-link`: a sign-in link for a browser on another device
/// (5.0 B2), for a computer reached over SSH. The code in it works once,
/// for five minutes.
Future<int> _pageLink(_Args a) async {
  try {
    final info = await _call(a, 'GET', '/api/page');
    if (info['on'] != true) {
      stderr.writeln(
        'The page is closed to other devices. Open it in Settings → Other '
        'devices on this computer\'s page first.',
      );
      return 1;
    }
    final r = await _call(a, 'POST', '/api/page/code');
    final code = '${r['code']}';
    final urls = (info['urls'] as List? ?? const []).cast<String>();
    stdout.writeln(
      'Sign-in code: ${code.substring(0, 4)} ${code.substring(4)}',
    );
    stdout.writeln(
      'It works once, within ${r['minutes']} minutes. On the other device, open:',
    );
    for (final u in urls) {
      stdout.writeln('  $u/signin?code=$code');
    }
    if (urls.isEmpty) stdout.writeln('  (no network address found)');
    return 0;
  } on StateError catch (e) {
    stderr.writeln(e.message);
    return 1;
  }
}

/// `maian service on|off|status`: what the page's "Open at login" (on a
/// server, "Start with the computer") switch does, for install.sh and for a
/// computer with no browser at hand.
/// Server mode from the command line: the page's switch when Mai An runs
/// here, else set for the start that follows.
Future<int> _serverMode(List<String> rest) async {
  final on = switch (rest.firstOrNull) {
    'on' => true,
    'off' => false,
    _ => null,
  };
  if (on == null) {
    stderr.writeln('maian server on | off');
    return 64;
  }
  final role = on ? DeviceRole.server : DeviceRole.companion;
  final home = MaiAnHome.resolve(null);
  if (home.claim()) {
    final settings = Settings.load(home)..set('role', role.name);
    final mode = ServerMode(
      settings: settings,
      quit: () {},
      installed: ServerMode.runsAsInstalled(ownOptions: false),
      log: _log,
    );
    if (on) {
      settings.set('svc_awake', true);
      await mode.on();
      if (mode.handOver) await HostOs.current.startService();
    } else {
      await mode.off();
    }
  } else {
    try {
      await _call(
        _Args(const []),
        'POST',
        '/api/role',
        body: {'role': role.name},
      );
    } on StateError catch (e) {
      stderr.writeln(e.message);
      return 1;
    }
  }
  stdout.writeln(
    on
        ? 'This computer is the server: it starts on its own and stays awake.'
        : 'This computer is a Companion.',
  );
  return 0;
}

Future<int> _service(List<String> rest) async {
  final os = HostOs.current;
  switch (rest.firstOrNull) {
    case 'on':
      await os.setLoginItem(true);
    case 'off':
      await os.setLoginItem(false);
    case 'status' || null:
      break;
    default:
      stderr.writeln('maian service on | off | status');
      return 64;
  }
  final on = os.loginItemEnabled();
  stdout.writeln(
    on
        ? 'Mai An Companion starts with this computer.'
        : 'Mai An Companion does not start on its own.',
  );
  return rest.firstOrNull == 'on' && !on ? 1 : 0;
}
