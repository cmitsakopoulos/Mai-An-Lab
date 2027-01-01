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
  Future<void> setLoginItem(bool on, {bool server = false}) async {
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
    // Runs without anyone logged in. Allowed for one's own account when
    // logged in here; over SSH it may need sudo (install.sh asks).
    if (server) {
      try {
        await Process.run('loginctl', ['--no-ask-password', 'enable-linger']);
      } catch (_) {}
    }
  }

  static Future<bool> _systemctl(List<String> args) async {
    try {
      final r = await Process.run('systemctl', ['--user', ...args]);
      return r.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  @override
  bool get isService {
    try {
      return File(
        '/proc/self/cgroup',
      ).readAsStringSync().contains('/$unitName');
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> canStartService() => _systemctl(['is-enabled', unitName]);

  @override
  Future<bool> startService() =>
      _systemctl(['restart', '--no-block', unitName]);

  // ── stay awake ──

  /// `systemd-inhibit` holding a sleep lock for as long as a `tail` that
  /// ends with this process.
  @override
  Future<Process?> stayAwake() =>
      _inhibit('sleep:idle', 'Working on your music');

  /// A service that started before anyone logged in may not block sleep
  /// itself, only sleep for being idle.
  @override
  Future<Process?> standAwake() async =>
      await _inhibit('sleep:idle', 'Serving your music') ??
      await _inhibit('idle', 'Serving your music');

  @override
  bool get onMains => mainsPower('/sys/class/power_supply');

  static Future<Process?> _inhibit(String what, String why) async {
    try {
      final p = await Process.start('systemd-inhibit', [
        '--what=$what',
        '--who=Mai An',
        '--why=$why',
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
  Future<String?> gatewayMac(String gateway) async {
    try {
      return parseProcArp(await File('/proc/net/arp').readAsString(), gateway);
    } catch (_) {
      return null;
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

  @override
  List<({String name, String path})> musicDisks() {
    try {
      return [
        for (final d in disksIn(
          File('/proc/self/mountinfo').readAsStringSync(),
        ))
          // A container mounts single files too.
          if (Directory(d.path).existsSync()) d,
      ];
    } on FileSystemException {
      return drives();
    }
  }

  /// The filesystem UUID of the mount holding [path] (`findmnt`).
  @override
  String? volumeId(String path) => _findmnt('UUID', path);

  @override
  String? diskName(String mount) => _findmnt('LABEL', mount);

  static String? _findmnt(String column, String path) {
    try {
      final r = Process.runSync('findmnt', [
        '-n',
        '-o',
        column,
        '--target',
        path,
      ]);
      if (r.exitCode != 0) return null;
      // A drive mounted twice at one place says it twice.
      final id = '${r.stdout}'.trim().split('\n').first.trim();
      return id.isEmpty ? null : id;
    } catch (_) {
      return null;
    }
  }

  @override
  String? mountOf(String path) {
    try {
      return mountHolding(
        File('/proc/self/mountinfo').readAsStringSync(),
        Directory(path).resolveSymbolicLinksSync(),
      );
    } on FileSystemException {
      return null;
    }
  }

  // ── the desktop ──

  @override
  Future<void> open(String target) => _xdgOpen(target);

  /// The window is a gjs script over WebKitGTK (tool/linux/window). GNOME
  /// desktops have both; where either is missing, `--check` fails and the
  /// browser opens instead.
  @override
  Future<void> openPage(
    String url, {
    Directory? bundle,
    required String dataDir,
  }) async {
    if (!_hasDesktop) return;
    final script = File('${bundle?.path}/share/window/main.js');
    if (bundle == null || !script.existsSync()) return _xdgOpen(url);
    try {
      final can = await Process.run('gjs', [
        '-m',
        script.path,
        '--check',
      ]).timeout(const Duration(seconds: 10));
      if (can.exitCode != 0) return _xdgOpen(url);
      final cmd = windowCommand(
        script.path,
        url,
        dataDir,
        fromService: Platform.environment.containsKey('INVOCATION_ID'),
      );
      await Process.start(
        cmd.first,
        cmd.sublist(1),
        mode: ProcessStartMode.detached,
      );
    } catch (_) {
      await _xdgOpen(url);
    }
  }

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

  @override
  bool get desktopInstalled =>
      _hasDesktop ||
      ['/usr/share/wayland-sessions', '/usr/share/xsessions'].any((d) {
        try {
          return Directory(
            d,
          ).listSync().any((e) => e.path.endsWith('.desktop'));
        } on FileSystemException {
          return false;
        }
      });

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

/// What opens the window. Opened by the service (a click on a notice), it
/// gets a place of its own, or it would close when the service restarts.
List<String> windowCommand(
  String script,
  String url,
  String dataDir, {
  required bool fromService,
}) => [
  if (fromService) ...['systemd-run', '--user', '--scope', '--quiet'],
  'gjs',
  '-m',
  script,
  url,
  dataDir,
];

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

/// Whether the supplies under [root] (`/sys/class/power_supply`) say mains:
/// one is plugged in, or there is no battery but a mouse's or the like.
bool mainsPower(String root) {
  String read(String dir, String name) {
    try {
      return File('$dir/$name').readAsStringSync().trim();
    } on FileSystemException {
      return '';
    }
  }

  var battery = false;
  try {
    for (final e in Directory(root).listSync()) {
      final battered = read(e.path, 'type') == 'Battery';
      if (!battered && read(e.path, 'online') == '1') return true;
      if (battered && read(e.path, 'scope') != 'Device') battery = true;
    }
  } on FileSystemException {
    return true;
  }
  return !battery;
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

/// `/proc/net/arp` → normalised MAC of [gateway], or null when incomplete.
String? parseProcArp(String text, String gateway) {
  for (final line in const LineSplitter().convert(text).skip(1)) {
    final parts = line.trim().split(RegExp(r'\s+'));
    if (parts.length < 4 || parts[0] != gateway) continue;
    if (parts[2] == '0x0') continue;
    final mac = normalizeMac(parts[3]);
    if (mac != null) return mac;
  }
  return null;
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
