import 'dart:async';
import 'dart:io';

import '../notices.dart';
import 'os.dart';

/// The notification helper in the app bundle, when there is one.
final MacNotifyHelper? _helper = MacNotifyHelper.find();

/// macOS: AppleScript pickers and banners, a LaunchAgent, `caffeinate`,
/// `route`/`ifconfig`, `diskutil`, `open`.
class MacOs extends HostOs {
  const MacOs();

  @override
  String get id => 'macos';

  @override
  String get name => 'macOS';

  /// "15.6".
  @override
  String? version() => RegExp(
    r'Version (\d+(?:\.\d+)*)',
  ).firstMatch(Platform.operatingSystemVersion)?.group(1);

  @override
  String defaultDataFolder(Map<String, String> env) {
    final home = env['HOME'] ?? Directory.systemTemp.path;
    return '$home/Library/Application Support/MaiAn';
  }

  @override
  Future<String> computerName() async {
    try {
      final r = await Process.run('/usr/sbin/scutil', [
        '--get',
        'ComputerName',
      ]);
      final n = '${r.stdout}'.trim();
      if (r.exitCode == 0 && n.isNotEmpty) return n;
    } catch (_) {}
    return Platform.localHostname;
  }

  // ── login item: a LaunchAgent ──

  static const _label = 'lab.maian.companion';

  File _agentFile() {
    final home = Platform.environment['HOME'] ?? '';
    return File('$home/Library/LaunchAgents/$_label.plist');
  }

  /// `…/Mai An Companion.app` when this binary runs from inside the app
  /// bundle, else null (a bare `maian` from the build folder).
  static String? appBundlePath() {
    final exe = Platform.resolvedExecutable;
    final i = exe.indexOf('.app/Contents/');
    return i < 0 ? null : exe.substring(0, i + 4);
  }

  @override
  bool get inApp => appBundlePath() != null;

  @override
  bool get hasDesktop => true;

  @override
  String? get fileManager => 'Finder';

  @override
  String installHint(String tool) => 'brew install $tool';

  @override
  String sharedLib(String base) => 'lib$base.dylib';

  /// Bundled in the .app, else Homebrew's (Apple silicon, Intel) or
  /// MacPorts'.
  @override
  List<String> libusbPaths(String exeDir) => [
    '$exeDir/libusb-1.0.0.dylib',
    '/opt/homebrew/lib/libusb-1.0.0.dylib',
    '/usr/local/lib/libusb-1.0.0.dylib',
    '/opt/local/lib/libusb-1.0.0.dylib',
  ];

  @override
  bool loginItemEnabled() => _agentFile().existsSync();

  /// Through the app bundle when there is one, so macOS attributes network
  /// access to it.
  @override
  Future<void> setLoginItem(bool on, {bool server = false}) async {
    final f = _agentFile();
    // Ends the watch below; it never holds this process in the app.
    if (inApp) await _run('/bin/launchctl', ['bootout', 'gui/$_uid/$_label']);
    if (!on) {
      try {
        f.deleteSync();
      } catch (_) {}
      return;
    }
    final app = appBundlePath();
    final args = app == null
        ? [Platform.resolvedExecutable, 'serve', '--no-open']
        : server
        ? ['/bin/sh', '-c', serverWatch, 'maian-watch', app, _stopped.path]
        : ['/usr/bin/open', '-g', '-a', app, '--args', '--no-open'];
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(launchAgentPlist(_label, args, again: server));
    // Watching starts now, not at the next login.
    if (server && app != null) {
      await _run('/bin/launchctl', ['bootstrap', 'gui/$_uid', f.path]);
    }
  }

  /// Opens the app $1 at login and, checked each minute, whenever it is
  /// gone without the user having ended it ($2). `open` returns at once, so
  /// launchd itself would not see a crash.
  static const serverWatch =
      r'rm -f "$2"; while :; do '
      r'pgrep -xq -U "$(id -u)" maian || [ -e "$2" ] || '
      r'/usr/bin/open -g -a "$1" --args --no-open; '
      r'sleep 60; done';

  static String get _uid {
    try {
      return '${Process.runSync('/usr/bin/id', ['-u']).stdout}'.trim();
    } catch (_) {
      return '';
    }
  }

  File get _stopped =>
      File('${defaultDataFolder(Platform.environment)}/stopped');

  @override
  void noteStopped(bool stopped) {
    try {
      stopped ? _stopped.writeAsStringSync('') : _stopped.deleteSync();
    } on FileSystemException catch (_) {}
  }

  // ── stay awake ──

  /// `caffeinate -i -w <pid>`: it also ends when this process does.
  @override
  Future<Process?> stayAwake() async {
    try {
      return await Process.start('/usr/bin/caffeinate', ['-i', '-w', '$pid']);
    } catch (_) {
      return null;
    }
  }

  /// `-s`: the whole computer stays awake, on mains power only.
  @override
  Future<Process?> standAwake() async {
    try {
      return await Process.start('/usr/bin/caffeinate', ['-s', '-w', '$pid']);
    } catch (_) {
      return null;
    }
  }

  // ── network ──

  @override
  Future<({String? iface, String? gateway})> defaultRoute() async {
    try {
      final r = await Process.run('/sbin/route', ['-n', 'get', 'default']);
      return parseRouteGet('${r.stdout}');
    } catch (_) {
      return (iface: null, gateway: null);
    }
  }

  @override
  Future<String?> gatewayMac(String gateway) async {
    try {
      final r = await Process.run('/usr/sbin/arp', ['-n', gateway]);
      if (r.exitCode != 0) return null;
      return parseMacArp('${r.stdout}');
    } catch (_) {
      return null;
    }
  }

  /// From ifconfig: the only place the real netmask and broadcast live.
  @override
  Future<List<Iface>?> interfaces() async {
    try {
      final r = await Process.run('/sbin/ifconfig', const []);
      return parseIfconfig('${r.stdout}');
    } catch (_) {
      return null;
    }
  }

  // ── drives ──

  @override
  bool isDrivePath(String path) => path.startsWith('/Volumes/');

  /// The volume UUID (`diskutil`).
  @override
  String? volumeId(String path) {
    try {
      final r = Process.runSync('/usr/sbin/diskutil', ['info', '-plist', path]);
      if (r.exitCode != 0) return null;
      return RegExp(
        r'<key>VolumeUUID</key>\s*<string>([^<]+)</string>',
      ).firstMatch('${r.stdout}')?.group(1);
    } catch (_) {
      return null;
    }
  }

  // ── the desktop ──

  @override
  Future<void> open(String target) => _run('/usr/bin/open', [target]);

  @override
  Future<void> reveal(String path) => _run('/usr/bin/open', ['-R', path]);

  /// A Notification Center notification: through the app's `MaiAnNotify`
  /// helper (the Companion's name and icon, buttons, clicks), else
  /// AppleScript (shown as Script Editor, no buttons; `maian` run from a
  /// terminal, or a build without the helper).
  @override
  void notify(Notice n) {
    if (_helper?.post(n) ?? false) return;
    Process.start('/usr/bin/osascript', [
      '-e',
      'display notification ${_q(n.body)} with title ${_q('Mai An Companion')} '
          'subtitle ${_q(n.title)}',
    ]).then((p) => p.exitCode, onError: (_) => 0);
  }

  @override
  void unnotify(String id) => _helper?.remove(id);

  @override
  bool? get notificationsAllowed => switch (_helper) {
    final h? when h.usable => h.allowed,
    _ => null,
  };

  @override
  void checkNotifications([void Function()? changed]) {
    if (_helper case final h? when h.usable) unawaited(h.checkStatus(changed));
  }

  @override
  Future<void> openNotificationSettings() => _run('/usr/bin/open', [
    'x-apple.systempreferences:com.apple.Notifications-Settings.extension',
  ]);

  /// What is mounted under `/Volumes`, but the startup disk (a link to
  /// `/` there).
  @override
  List<({String name, String path})> drives() => mountsIn('/Volumes');

  static String _q(String s) =>
      '"${s.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"';
}

Future<void> _run(String exe, List<String> args) async {
  try {
    await Process.run(exe, args);
  } catch (_) {}
}

/// The LaunchAgent that starts [args] at login and, with [again], whenever
/// they end badly.
String launchAgentPlist(String label, List<String> args, {bool again = false}) {
  String esc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
  return '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key>
  <array>
${args.map((a) => '    <string>${esc(a)}</string>').join('\n')}
  </array>
  <key>RunAtLoad</key><true/>${again ? '\n  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>' : ''}
  <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict>
</plist>
''';
}

/// `route -n get default` → its interface and gateway.
({String? iface, String? gateway}) parseRouteGet(String out) {
  String? iface, gw;
  for (final line in out.split('\n')) {
    final t = line.trim();
    if (t.startsWith('interface:')) iface = t.substring(10).trim();
    if (t.startsWith('gateway:')) gw = t.substring(8).trim();
  }
  return (iface: iface, gateway: gw);
}

/// `arp -n <gateway>` → normalised MAC address, or null when incomplete.
String? parseMacArp(String out) {
  final m = RegExp(
    r'\bat\s+([0-9a-fA-F]{1,2}(?::[0-9a-fA-F]{1,2}){5})\b',
  ).firstMatch(out);
  return normalizeMac(m?.group(1));
}

/// `ifconfig` → IPv4 interfaces, without loopback and link-local.
List<Iface> parseIfconfig(String out) {
  final list = <Iface>[];
  var name = '';
  for (final line in out.split('\n')) {
    if (line.isNotEmpty && line[0] != ' ' && line[0] != '\t') {
      name = line.split(':').first;
      continue;
    }
    final parts = line.trim().split(RegExp(r'\s+'));
    if (parts.length < 2 || parts[0] != 'inet') continue;
    final ip = parts[1];
    if (ip.startsWith('127.') || ip.startsWith('169.254.')) continue;
    var prefix = 24;
    String? bcast;
    final ni = parts.indexOf('netmask');
    if (ni >= 0 && ni + 1 < parts.length) {
      final m = int.tryParse(parts[ni + 1].replaceFirst('0x', ''), radix: 16);
      if (m != null) prefix = m.toRadixString(2).replaceAll('0', '').length;
    }
    final bi = parts.indexOf('broadcast');
    if (bi >= 0 && bi + 1 < parts.length) bcast = parts[bi + 1];
    list.add(Iface(name, ip, prefix, bcast, isVpnName(name)));
  }
  return list;
}
