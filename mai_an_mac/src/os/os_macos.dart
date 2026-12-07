import 'dart:io';

import 'os.dart';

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
  bool loginItemEnabled() => _agentFile().existsSync();

  /// Through the app bundle when there is one, so macOS attributes network
  /// access to it.
  @override
  Future<void> setLoginItem(bool on) async {
    final f = _agentFile();
    if (!on) {
      try {
        f.deleteSync();
      } catch (_) {}
      return;
    }
    final app = appBundlePath();
    final args = app != null
        ? ['/usr/bin/open', '-g', '-a', app, '--args', '--no-open']
        : [Platform.resolvedExecutable, 'serve', '--no-open'];
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(launchAgentPlist(_label, args));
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

  /// A Notification Center banner, through AppleScript (no entitlement, no
  /// helper app).
  @override
  void notify(String title, String body) {
    Process.start('/usr/bin/osascript', [
      '-e',
      'display notification ${_q(body)} with title ${_q('Mai An Companion')} '
          'subtitle ${_q(title)}',
    ]).then((p) => p.exitCode, onError: (_) => 0);
  }

  @override
  bool get hasNativePickers => true;

  /// Finder's "choose file" dialog. [extensions] limits the choice.
  @override
  Future<List<String>> chooseFiles({
    String prompt = 'Choose files',
    List<String> extensions = const [],
    bool multiple = true,
  }) async {
    final types = extensions.isEmpty
        ? ''
        : ' of type {${extensions.map(_q).join(', ')}}';
    final script = [
      'set picked to choose file with prompt ${_q(prompt)}$types'
          '${multiple ? ' with multiple selections allowed' : ''}',
      if (multiple) ...[
        'set out to ""',
        'repeat with f in picked',
        'set out to out & POSIX path of f & linefeed',
        'end repeat',
        'return out',
      ] else
        'return POSIX path of picked',
    ];
    return nonEmptyLines(await _osascript(script));
  }

  /// Finder's "choose folder" dialog.
  @override
  Future<String?> chooseFolder({String prompt = 'Choose a folder'}) async {
    final out = nonEmptyLines(
      await _osascript([
        'return POSIX path of (choose folder with prompt ${_q(prompt)})',
      ]),
    );
    if (out.isEmpty) return null;
    final p = out.first;
    return p.length > 1 && p.endsWith('/') ? p.substring(0, p.length - 1) : p;
  }

  /// `activate` (osascript itself, so no Automation permission prompt)
  /// brings the dialog in front of the browser.
  static Future<String> _osascript(List<String> lines) async {
    final args = <String>[
      '-e',
      'activate',
      for (final l in lines) ...['-e', l],
    ];
    try {
      final r = await Process.run('/usr/bin/osascript', args);
      return r.exitCode == 0 ? '${r.stdout}' : '';
    } catch (_) {
      return '';
    }
  }

  static String _q(String s) =>
      '"${s.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"';
}

Future<void> _run(String exe, List<String> args) async {
  try {
    await Process.run(exe, args);
  } catch (_) {}
}

/// The LaunchAgent that starts [args] at login.
String launchAgentPlist(String label, List<String> args) {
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
  <key>RunAtLoad</key><true/>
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
