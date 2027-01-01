import 'dart:io';

import '../notices.dart';
import 'os_linux.dart';
import 'os_macos.dart';

/// One IPv4 interface of this computer.
class Iface {
  const Iface(this.name, this.ip, this.prefix, this.broadcast, this.vpn);
  final String name;
  final String ip;
  final int prefix;
  final String? broadcast;
  final bool vpn;
}

/// Interface names of tunnels: a phone can't reach us through them.
const vpnPrefixes = [
  'utun',
  'ipsec',
  'ppp',
  'tun',
  'tap',
  'wg',
  'gpd',
  'tailscale',
  'nordlynx',
  'proton',
];

bool isVpnName(String name) => vpnPrefixes.any(name.startsWith);

/// Normalises a 6-octet hardware address (`aa:bb:cc:dd:ee:ff`), padding
/// single-digit octets macOS `arp -n` omits. Null for broadcast, all-zero,
/// or malformed strings.
String? normalizeMac(String? raw) {
  if (raw == null) return null;
  final parts = raw.trim().toLowerCase().split(RegExp(r'[:\-]'));
  if (parts.length != 6) return null;
  final out = <String>[];
  for (final p in parts) {
    if (p.isEmpty || p.length > 2) return null;
    final n = int.tryParse(p, radix: 16);
    if (n == null) return null;
    out.add(n.toRadixString(16).padLeft(2, '0'));
  }
  final mac = out.join(':');
  if (mac == '00:00:00:00:00:00' || mac == 'ff:ff:ff:ff:ff:ff') return null;
  return mac;
}

/// Everything the Companion asks of the operating system, in one place.
///
/// The rest of `maian` never checks `Platform.is…`: it asks [HostOs.current].
/// Each method answers with "nothing" (null, empty, false, a no-op) where the
/// OS has no such thing, so a missing tool never crashes the program.
abstract class HostOs {
  const HostOs();

  /// The OS `maian` runs on. Tests may replace it.
  static HostOs current = detect();

  /// The layer for this machine's OS.
  static HostOs detect() {
    if (Platform.isMacOS) return const MacOs();
    if (Platform.isLinux) return const LinuxOs();
    return const OtherOs();
  }

  /// `macos`, `linux`, … (as `Platform.operatingSystem`).
  String get id;

  /// The OS's name for people: "macOS", "Linux".
  String get name;

  /// The OS's version ("15.6", "Ubuntu 24.04"), or null.
  String? version();

  /// The data folder when `$MAIAN_HOME` is not set.
  String defaultDataFolder(Map<String, String> env);

  /// The name people gave this computer.
  Future<String> computerName() async => Platform.localHostname;

  // ── start at login ──

  bool loginItemEnabled() => false;

  /// Start `maian` at login, quietly (no browser tab). For a [server] also
  /// without anyone logging in, where the OS can, and again after a crash.
  Future<void> setLoginItem(bool on, {bool server = false}) async {}

  /// Whether this process is the one [setLoginItem] starts.
  bool get isService => false;

  /// Whether [startService] would work: the service can take over from a
  /// `maian` started another way.
  Future<bool> canStartService() async => false;

  /// Starts what [setLoginItem] set up, now. It waits for this process.
  Future<bool> startService() async => false;

  /// [stopped]: the user ended `maian`, so nothing starts it again before
  /// the next login. False once it runs.
  void noteStopped(bool stopped) {}

  /// Whether this binary runs from inside an installed app (the Mac's
  /// `.app`), as opposed to a bare build.
  bool get inApp => false;

  // ── stay awake ──

  /// Starts whatever keeps the computer from sleeping while this process
  /// lives; kill the returned process to let it sleep. Null when the OS has
  /// no way (or the tool is missing).
  Future<Process?> stayAwake() async => null;

  /// The same for a server on standby: all day, but only [onMains].
  Future<Process?> standAwake() => stayAwake();

  /// Whether this computer runs on mains power. True without a battery, and
  /// where [standAwake] itself only holds on mains.
  bool get onMains => true;

  // ── network ──

  /// The default route's interface and gateway.
  Future<({String? iface, String? gateway})> defaultRoute() async =>
      (iface: null, gateway: null);

  /// The default gateway's hardware (MAC) address, normalised, or null when
  /// unknown. Used to tell private/home networks apart from public Wi-Fi
  /// without needing Location permissions or relying on ISP public IPs.
  Future<String?> gatewayMac(String gateway) async => null;

  /// The IPv4 interfaces with their real prefix and broadcast, or null to
  /// fall back to dart:io's list (which knows neither).
  Future<List<Iface>?> interfaces() async => null;

  // ── drives ──

  /// Whether [path] is on a drive that comes and goes (not the system's).
  bool isDrivePath(String path) => false;

  /// A stable id of the drive (volume) holding [path], or null.
  String? volumeId(String path) => null;

  /// Where the disk holding [path] is mounted, or null when the OS takes a
  /// drive's folder away with the drive (macOS).
  String? mountOf(String path) => null;

  /// What the disk mounted at [mount] is called, "One Touch"; null when it
  /// has no name.
  String? diskName(String mount) => null;

  /// Free and total bytes on the volume holding [path], or null.
  Future<({int free, int total})?> diskSpace(String path) async {
    try {
      final r = await Process.run('df', ['-kP', path]);
      if (r.exitCode != 0) return null;
      return parseDf('${r.stdout}');
    } catch (_) {
      return null;
    }
  }

  /// The disks a server's music can go on, but the system's own.
  List<({String name, String path})> musicDisks() => drives();

  /// Whether this user may write in the folder [path]. True when it can't
  /// be told.
  Future<bool> canWrite(String path) async {
    try {
      return (await Process.run('test', ['-w', path])).exitCode == 0;
    } on ProcessException {
      return true;
    }
  }

  // ── the desktop ──

  /// Open [target] (a folder, a file or a URL) the way the desktop would.
  Future<void> open(String target) async {}

  /// Open the Companion's own page at [url]: in its own window where this
  /// computer can ([bundle] is the installed folder, [dataDir] what the
  /// window keeps), else in the browser.
  Future<void> openPage(
    String url, {
    Directory? bundle,
    required String dataDir,
  }) => open(url);

  /// Show [path] selected in the file manager (its folder where the file
  /// manager can't select).
  Future<void> reveal(String path) async {}

  /// A desktop notification. Fire and forget. Clicks and button presses,
  /// where the desktop reports them, arrive on [noticeEvents].
  void notify(Notice n) {}

  /// Takes a posted notice away (a confirmation after its time), where the
  /// desktop can.
  void unnotify(String id) {}

  /// Whether this desktop lets the Companion's notifications show, as last
  /// heard: false when turned off, null when it can't tell.
  bool? get notificationsAllowed => null;

  /// Asks again; [changed] runs when the answer arrives.
  void checkNotifications([void Function()? changed]) {}

  /// Opens where the user turns the Companion's notifications on.
  Future<void> openNotificationSettings() async {}

  /// Whether this computer has a desktop session: a screen to open the page
  /// on, notifications someone sees, a file manager. False on a server.
  bool get hasDesktop => false;

  /// Whether one can log in to a desktop here, even if this process started
  /// before anyone did (a service).
  bool get desktopInstalled => hasDesktop;

  /// The file manager's name, for "Show in Finder"; null for "Show in
  /// folder".
  String? get fileManager => null;

  /// The command that installs [tool] (`ffmpeg`, `libusb`, `chromaprint`)
  /// here, for the page's hints.
  String installHint(String tool) => 'install $tool';

  /// The file name of the shared library [base] ("maian_p2p" →
  /// "libmaian_p2p.so", or ".dylib" on a Mac).
  String sharedLib(String base) => 'lib$base.so';

  /// Where libusb may be, in order, for a binary in [exeDir]: the bundle's
  /// own copy first, then the system's. A bare name is left to the loader.
  List<String> libusbPaths(String exeDir) => const [];

  /// Where the page's folder chooser offers to start: home and its usual
  /// folders, the drives plugged in, and the whole computer.
  List<({String name, String path})> places(String home) => [
    (name: 'Home', path: home),
    for (final (name, sub) in const [
      ('Music', 'Music'),
      ('Downloads', 'Downloads'),
      ('Desktop', 'Desktop'),
    ])
      if (Directory('$home/$sub').existsSync())
        (name: name, path: '$home/$sub'),
    ...drives(),
    (name: 'This computer', path: '/'),
  ];

  /// The drives plugged in now, by name.
  List<({String name, String path})> drives() => const [];

  // ── processes and files ──

  /// Whether SIGTERM can be watched (every POSIX OS).
  bool get watchesSigterm => true;

  /// Make [file] readable by its owner only.
  void restrictToOwner(File file) {
    try {
      Process.runSync('chmod', ['600', file.path]);
    } catch (_) {}
  }
}

/// An OS with no layer of its own: dart:io only.
class OtherOs extends HostOs {
  const OtherOs();

  @override
  String get id => Platform.operatingSystem;

  @override
  String get name => Platform.operatingSystem;

  @override
  String? version() => null;

  @override
  String defaultDataFolder(Map<String, String> env) {
    final home = env['HOME'] ?? env['USERPROFILE'] ?? Directory.systemTemp.path;
    return '$home/.maian';
  }

  @override
  bool get watchesSigterm => !Platform.isWindows;

  @override
  void restrictToOwner(File file) {
    if (!Platform.isWindows) super.restrictToOwner(file);
  }
}

/// `df -kP` output → free and total bytes, or null.
({int free, int total})? parseDf(String out) {
  final lines = out.trim().split('\n');
  if (lines.length < 2) return null;
  final f = lines.last.trim().split(RegExp(r'\s+'));
  if (f.length < 4) return null;
  final total = int.tryParse(f[1]), avail = int.tryParse(f[3]);
  if (total == null || avail == null) return null;
  return (free: avail * 1024, total: total * 1024);
}

/// The folders in [root] (not links, not hidden), by name: where drives
/// are mounted.
List<({String name, String path})> mountsIn(String root) {
  try {
    final out = [
      for (final e in Directory(root).listSync(followLinks: false))
        if (e is Directory && !e.path.split('/').last.startsWith('.'))
          (name: e.path.split('/').last, path: e.path),
    ];
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  } catch (_) {
    return const [];
  }
}

/// The disks in [mountinfo] (`/proc/self/mountinfo`) that can hold music,
/// wherever they are mounted: not the system's, not read only, each once.
List<({String name, String path})> disksIn(String mountinfo) {
  final seen = <String>{};
  final out = <({String name, String path})>[];
  for (final line in mountinfo.split('\n')) {
    final halves = line.split(' - ');
    if (halves.length < 2) continue;
    final f = halves.first.split(' '), g = halves[1].split(' ');
    if (f.length < 6 || g.length < 2) continue;
    final at = _unescape(f[4]);
    if (!_diskTypes.contains(g[0]) ||
        g[1].startsWith('/dev/loop') ||
        f[5].split(',').contains('ro') ||
        _systemPath.hasMatch(at) && !_mediaPath.hasMatch(at) ||
        // The same folder of the same disk, mounted twice.
        !seen.add('${f[2]} ${f[3]}')) {
      continue;
    }
    out.add((name: at.split('/').last, path: at));
  }
  return out..sort((a, b) => a.path.compareTo(b.path));
}

const _diskTypes = {
  'ext2', 'ext3', 'ext4', 'xfs', 'btrfs', 'zfs', 'f2fs', 'jfs', //
  'bcachefs', 'ntfs', 'ntfs3', 'fuseblk', 'exfat', 'vfat', 'hfsplus',
  'nfs', 'nfs4', 'cifs', 'smb3', 'fuse.mergerfs', 'virtiofs', '9p',
};
final _systemPath = RegExp(
  r'^/(home)?$|^/(boot|dev|efi|etc|nix|opt|proc|root|run|snap|sys|tmp|usr|var)(/|$)',
);
final _mediaPath = RegExp(r'^/(run/media|var/mnt)/');

/// Spaces, tabs and backslashes are written as octal in mountinfo.
String _unescape(String s) => s.replaceAllMapped(
  RegExp(r'\\([0-7]{3})'),
  (m) => String.fromCharCode(int.parse(m[1]!, radix: 8)),
);

/// The mount point in [mountinfo] (`/proc/self/mountinfo`) that holds
/// [path], or null.
String? mountHolding(String mountinfo, String path) {
  String? best;
  for (final line in mountinfo.split('\n')) {
    final f = line.split(' ');
    if (f.length < 5) continue;
    final at = _unescape(f[4]);
    if (best != null && at.length < best.length) continue;
    if (at == '/' || path == at || path.startsWith('$at/')) best = at;
  }
  return best;
}
