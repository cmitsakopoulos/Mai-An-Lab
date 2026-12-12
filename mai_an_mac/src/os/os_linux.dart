import 'dart:convert';
import 'dart:io';

import '../notices.dart';
import 'os.dart';

/// Linux: the XDG data folder, a systemd user unit, `systemd-inhibit`,
/// `ip -j`, `findmnt`, `xdg-open`, `notify-send`. A headless server has no
/// desktop: opening, revealing and notifying then quietly do nothing.
class LinuxOs extends HostOs {
  const LinuxOs();

  @override
  String get id => 'linux';

  @override
  String get name => 'Linux';

  /// The distribution's name and version ("Ubuntu 24.04"), from os-release.
  @override
  String? version() {
    for (final p in ['/etc/os-release', '/usr/lib/os-release']) {
      try {
        final v = parseOsRelease(File(p).readAsStringSync());
        if (v != null) return v;
      } catch (_) {}
    }
    return null;
  }

  /// `~/.maian` when a build before 5.0 made it; else
  /// `$XDG_DATA_HOME/maian` (`~/.local/share/maian`).
  @override
  String defaultDataFolder(Map<String, String> env) {
    final home = env['HOME'] ?? Directory.systemTemp.path;
    final old = '$home/.maian';
    if (Directory(old).existsSync()) return old;
    return linuxDataFolder(env);
  }

  /// The "pretty" hostname people set, else the hostname.
  @override
  Future<String> computerName() async {
    try {
      final r = await Process.run('hostnamectl', ['--pretty']);
      final n = '${r.stdout}'.trim();
      if (r.exitCode == 0 && n.isNotEmpty) return n;
    } catch (_) {}
    return Platform.localHostname;
  }

  // ── login item: a systemd user unit ──

  static const unitName = 'maian.service';

  String _unitDir() {
    final env = Platform.environment;
    final config = env['XDG_CONFIG_HOME'] ?? '${env['HOME'] ?? ''}/.config';
    return '$config/systemd/user';
  }

  @override
  bool loginItemEnabled() =>
      File('${_unitDir()}/default.target.wants/$unitName').existsSync();

  @override
  Future<void> setLoginItem(bool on) async {
    final unit = File('${_unitDir()}/$unitName');
    if (!on) {
      await _systemctl(['disable', unitName]);
      try {
        unit.deleteSync();
      } catch (_) {}
      await _systemctl(['daemon-reload']);
      return;
    }
    unit.parent.createSync(recursive: true);
    unit.writeAsStringSync(
      systemdUserUnit([Platform.resolvedExecutable, 'serve', '--no-open']),
    );
    await _systemctl(['daemon-reload']);
    await _systemctl(['enable', unitName]);
  }

  static Future<void> _systemctl(List<String> args) async {
    try {
      await Process.run('systemctl', ['--user', ...args]);
    } catch (_) {}
  }

  // ── stay awake ──

  /// `systemd-inhibit` holding a sleep lock for as long as a `tail` that
  /// ends with this process.
  @override
  Future<Process?> stayAwake() async {
    try {
      final p = await Process.start('systemd-inhibit', [
        '--what=sleep:idle',
        '--who=Mai An',
        '--why=Working on your music',
        '--mode=block',
        'tail',
        '--pid=$pid',
        '-f',
        '/dev/null',
      ]);
      // A missing systemd (a container) fails at once: treat as no lock.
      final quick = await p.exitCode
          .timeout(const Duration(milliseconds: 300))
          .then<int?>((c) => c, onError: (_) => null);
      return quick == null ? p : null;
    } catch (_) {
      return null;
    }
  }

  // ── network ──

  @override
  Future<({String? iface, String? gateway})> defaultRoute() async {
    try {
      final r = await Process.run('ip', ['-j', 'route', 'show', 'default']);
      if (r.exitCode != 0) return (iface: null, gateway: null);
      return parseIpRoute('${r.stdout}');
    } catch (_) {
      return (iface: null, gateway: null);
    }
  }

  @override
  Future<List<Iface>?> interfaces() async {
    try {
      final r = await Process.run('ip', ['-j', '-4', 'addr', 'show']);
      if (r.exitCode != 0) return null;
      return parseIpAddr('${r.stdout}');
    } catch (_) {
      return null;
    }
  }

  // ── drives ──

  /// Where desktops (udisks) and people mount drives.
  @override
  bool isDrivePath(String path) =>
      path.startsWith('/media/') ||
      path.startsWith('/run/media/') ||
      path.startsWith('/mnt/');

  /// What desktops mount for the user (`/media/<user>`, `/run/media/<user>`)
  /// and what people mount by hand (`/mnt`, `/media`).
  @override
  List<({String name, String path})> drives() {
    final user = Platform.environment['USER'] ?? '';
    final seen = <String>{};
    return [
      for (final root in [
        if (user.isNotEmpty) '/media/$user',
        if (user.isNotEmpty) '/run/media/$user',
        '/media',
        '/mnt',
      ])
        for (final d in mountsIn(root))
          if (d.path != '/media/$user' && seen.add(d.path)) d,
    ];
  }

  /// The filesystem UUID of the mount holding [path] (`findmnt`).
  @override
  String? volumeId(String path) {
    try {
      final r = Process.runSync('findmnt', [
        '-n',
        '-o',
        'UUID',
        '--target',
        path,
      ]);
      if (r.exitCode != 0) return null;
      final id = '${r.stdout}'.trim();
      return id.isEmpty ? null : id;
    } catch (_) {
      return null;
    }
  }

  // ── the desktop ──

  @override
  Future<void> open(String target) => _xdgOpen(target);

  /// File managers differ in how to select a file; open its folder.
  @override
  Future<void> reveal(String path) async {
    final dir = FileSystemEntity.isDirectorySync(path)
        ? path
        : File(path).parent.path;
    await _xdgOpen(dir);
  }

  static Future<void> _xdgOpen(String target) async {
    if (!_hasDesktop) return;
    try {
      await Process.start('xdg-open', [
        target,
      ], mode: ProcessStartMode.detached);
    } catch (_) {}
  }

  /// `notify-send`: urgency by kind, a confirmation's timeout, and buttons
  /// where libnotify has `--action` (0.7.9+), whose answer comes back on
  /// its output; an older one is asked again without them.
  @override
  void notify(Notice n) {
    if (!_hasDesktop) return;
    final args = [
      '--app-name=Mai An Companion',
      '--urgency=${n.kind == NoticeKind.confirm ? 'low' : 'normal'}',
      if (n.timeout > Duration.zero)
        '--expire-time=${n.timeout.inMilliseconds}',
      n.title,
      n.body,
    ];
    if (n.buttons.isEmpty) {
      Process.start(
        'notify-send',
        args,
      ).then((p) => p.exitCode, onError: (_) => 0);
      return;
    }
    Process.run('notify-send', [
      for (final b in n.buttons) '--action=${b.id}=${b.label}',
      ...args,
    ]).then((r) {
      final pressed = '${r.stdout}'.trim();
      if (r.exitCode != 0) {
        Process.start(
          'notify-send',
          args,
        ).then((p) => p.exitCode, onError: (_) => 0);
      } else if (n.buttons.any((b) => b.id == pressed)) {
        noticeEvents.add((id: n.id, route: n.route, button: pressed));
      }
    }, onError: (_) => null);
  }

  @override
  bool get hasDesktop => _hasDesktop;

  /// Debian and Ubuntu's package names (the commonest server systems).
  @override
  String installHint(String tool) =>
      'sudo apt install ${const {'libusb': 'libusb-1.0-0', 'chromaprint': 'libchromaprint-tools'}[tool] ?? tool}';

  /// The bundle's lib/ (beside bin/) first, then the distribution's (Debian and Ubuntu
  /// keep it under the architecture's triplet, Fedora under lib64), then
  /// whatever the loader finds.
  @override
  List<String> libusbPaths(String exeDir) => [
    '$exeDir/../lib/libusb-1.0.so.0',
    '$exeDir/libusb-1.0.so.0',
    '/usr/lib/x86_64-linux-gnu/libusb-1.0.so.0',
    '/usr/lib/aarch64-linux-gnu/libusb-1.0.so.0',
    '/usr/lib/arm-linux-gnueabihf/libusb-1.0.so.0',
    '/usr/lib64/libusb-1.0.so.0',
    '/usr/lib/libusb-1.0.so.0',
    '/usr/local/lib/libusb-1.0.so.0',
    'libusb-1.0.so.0',
  ];

  static bool get _hasDesktop {
    final env = Platform.environment;
    return (env['DISPLAY'] ?? '').isNotEmpty ||
        (env['WAYLAND_DISPLAY'] ?? '').isNotEmpty;
  }
}

/// `$XDG_DATA_HOME/maian`, or `~/.local/share/maian`.
String linuxDataFolder(Map<String, String> env) {
  final xdg = env['XDG_DATA_HOME'];
  if (xdg != null && xdg.startsWith('/')) return '$xdg/maian';
  return '${env['HOME'] ?? Directory.systemTemp.path}/.local/share/maian';
}

/// The systemd user unit that runs [args], restarted if it stops.
String systemdUserUnit(List<String> args) {
  // systemd splits ExecStart on spaces; quote each word.
  String q(String s) =>
      '"${s.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"';
  return '''[Unit]
Description=Mai An Companion
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=${args.map(q).join(' ')}
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
''';
}

/// os-release → "NAME VERSION_ID" (PRETTY_NAME when those are missing).
String? parseOsRelease(String text) {
  final kv = <String, String>{};
  for (final line in const LineSplitter().convert(text)) {
    final i = line.indexOf('=');
    if (i <= 0 || line.startsWith('#')) continue;
    var v = line.substring(i + 1).trim();
    if (v.length >= 2 &&
        (v.startsWith('"') && v.endsWith('"') ||
            v.startsWith("'") && v.endsWith("'"))) {
      v = v.substring(1, v.length - 1);
    }
    kv[line.substring(0, i).trim()] = v;
  }
  final name = kv['NAME'], ver = kv['VERSION_ID'];
  if (name != null && ver != null) return '$name $ver';
  return kv['PRETTY_NAME'] ?? name;
}

/// `ip -j route show default` → the first default route.
({String? iface, String? gateway}) parseIpRoute(String json) {
  try {
    final list = jsonDecode(json);
    if (list is List) {
      for (final r in list) {
        if (r is Map && r['dst'] == 'default') {
          return (iface: r['dev'] as String?, gateway: r['gateway'] as String?);
        }
      }
    }
  } catch (_) {}
  return (iface: null, gateway: null);
}

/// `ip -j -4 addr show` → IPv4 interfaces, without loopback and link-local.
List<Iface> parseIpAddr(String json) {
  final out = <Iface>[];
  try {
    final list = jsonDecode(json);
    if (list is! List) return out;
    for (final i in list) {
      if (i is! Map) continue;
      final name = '${i['ifname'] ?? ''}';
      for (final a in (i['addr_info'] as List?) ?? const []) {
        if (a is! Map || a['family'] != 'inet') continue;
        final ip = a['local'];
        if (ip is! String) continue;
        if (ip.startsWith('127.') || ip.startsWith('169.254.')) continue;
        final prefix = a['prefixlen'] is int ? a['prefixlen'] as int : 24;
        out.add(
          Iface(name, ip, prefix, a['broadcast'] as String?, isVpnName(name)),
        );
      }
    }
  } catch (_) {}
  return out;
}
