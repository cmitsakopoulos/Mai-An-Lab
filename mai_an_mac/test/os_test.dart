import 'dart:io';

import 'package:test/test.dart';

import '../src/os/os.dart';
import '../src/os/os_linux.dart';
import '../src/os/os_macos.dart';
import '../src/usb_host.dart';

void main() {
  group('macOS', () {
    test('ifconfig: real prefix and broadcast, tunnels marked', () {
      const out = '''lo0: flags=8049<UP,LOOPBACK,RUNNING,MULTICAST> mtu 16384
	inet 127.0.0.1 netmask 0xff000000
en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
	ether 11:22:33:44:55:66
	inet 192.168.1.20 netmask 0xfffffe00 broadcast 192.168.1.255
utun4: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1380
	inet 10.2.0.2 --> 10.2.0.2 netmask 0xffffffff
en5: flags=8863<UP> mtu 1500
	inet 169.254.3.4 netmask 0xffff0000 broadcast 169.254.255.255
''';
      final l = parseIfconfig(out);
      expect(l.map((i) => i.name), ['en0', 'utun4']);
      expect(l[0].ip, '192.168.1.20');
      expect(l[0].prefix, 23);
      expect(l[0].broadcast, '192.168.1.255');
      expect(l[0].vpn, isFalse);
      expect(l[1].vpn, isTrue);
      expect(l[1].prefix, 32);
    });

    test('route -n get default', () {
      const out = '''   route to: default
destination: default
       mask: default
    gateway: 192.168.1.1
  interface: en0
''';
      final r = parseRouteGet(out);
      expect(r.iface, 'en0');
      expect(r.gateway, '192.168.1.1');
    });

    test('the LaunchAgent escapes its arguments', () {
      final p = launchAgentPlist('lab.x', ['/a b/M&A.app', '--no-open']);
      expect(p, contains('<string>/a b/M&amp;A.app</string>'));
      expect(p, contains('<key>RunAtLoad</key><true/>'));
    });

    test('data folder', () {
      expect(
        const MacOs().defaultDataFolder({'HOME': '/Users/x'}),
        '/Users/x/Library/Application Support/MaiAn',
      );
    });
  });

  group('Linux', () {
    test('the window: outside the service when the service opens it', () {
      expect(
        windowCommand(
          '/b/main.js',
          'http://localhost:1/',
          '/d',
          fromService: false,
        ),
        ['gjs', '-m', '/b/main.js', 'http://localhost:1/', '/d'],
      );
      expect(
        windowCommand('/b/main.js', 'u', '/d', fromService: true).take(5),
        ['systemd-run', '--user', '--scope', '--quiet', 'gjs'],
      );
    });

    test('ip -j addr: real prefix and broadcast, tunnels marked', () {
      const json = '''[
 {"ifindex":1,"ifname":"lo","addr_info":[{"family":"inet","local":"127.0.0.1","prefixlen":8}]},
 {"ifindex":2,"ifname":"eth0","addr_info":[{"family":"inet","local":"10.0.0.7","prefixlen":22,"broadcast":"10.0.3.255"}]},
 {"ifindex":3,"ifname":"wg0","addr_info":[{"family":"inet","local":"10.8.0.2","prefixlen":32}]},
 {"ifindex":4,"ifname":"tailscale0","addr_info":[{"family":"inet","local":"100.64.1.2","prefixlen":32}]}
]''';
      final l = parseIpAddr(json);
      expect(l.map((i) => i.name), ['eth0', 'wg0', 'tailscale0']);
      expect(l[0].prefix, 22);
      expect(l[0].broadcast, '10.0.3.255');
      expect(l[0].vpn, isFalse);
      expect(l[1].vpn, isTrue);
      expect(l[2].vpn, isTrue);
    });

    test('ip -j addr: garbage gives nothing', () {
      expect(parseIpAddr('not json'), isEmpty);
      expect(parseIpAddr('{}'), isEmpty);
    });

    test('ip -j route show default', () {
      final r = parseIpRoute(
        '[{"dst":"default","gateway":"192.168.0.1","dev":"wlan0",'
        '"protocol":"dhcp","flags":[]}]',
      );
      expect(r.iface, 'wlan0');
      expect(r.gateway, '192.168.0.1');
      expect(parseIpRoute('[]').iface, isNull);
    });

    test('os-release', () {
      expect(
        parseOsRelease('NAME="Ubuntu"\nVERSION_ID="24.04"\nID=ubuntu\n'),
        'Ubuntu 24.04',
      );
      expect(
        parseOsRelease('PRETTY_NAME="Debian GNU/Linux trixie/sid"\n'),
        'Debian GNU/Linux trixie/sid',
      );
      expect(parseOsRelease(''), isNull);
    });

    test('data folder follows XDG', () {
      expect(
        linuxDataFolder({'HOME': '/home/x'}),
        '/home/x/.local/share/maian',
      );
      expect(
        linuxDataFolder({'HOME': '/home/x', 'XDG_DATA_HOME': '/data'}),
        '/data/maian',
      );
      // A relative XDG path is invalid by the spec and ignored.
      expect(
        linuxDataFolder({'HOME': '/home/x', 'XDG_DATA_HOME': 'rel'}),
        '/home/x/.local/share/maian',
      );
    });

    test('the systemd unit quotes its command', () {
      final u = systemdUserUnit(['/opt/Mai An/maian', 'serve', '--no-open']);
      expect(u, contains('ExecStart="/opt/Mai An/maian" "serve" "--no-open"'));
      expect(u, contains('WantedBy=default.target'));
      expect(u, contains('Restart=on-failure'));
    });
  });

  test('df -kP', () {
    const out =
        '''Filesystem     1024-blocks      Used Available Capacity Mounted on
/dev/disk3s5     971350180 500000000 400000000      56% /System/Volumes/Data
''';
    final d = parseDf(out)!;
    expect(d.total, 971350180 * 1024);
    expect(d.free, 400000000 * 1024);
    expect(parseDf('nothing'), isNull);
  });

  test('this machine has a layer', () {
    final os = HostOs.current;
    expect(os.name, isNotEmpty);
    expect(os.defaultDataFolder({'HOME': '/h'}), startsWith('/h/'));
  });

  test('install hints name each system\'s package', () {
    expect(const MacOs().installHint('ffmpeg'), 'brew install ffmpeg');
    expect(const LinuxOs().installHint('ffmpeg'), 'sudo apt install ffmpeg');
    expect(
      const LinuxOs().installHint('libusb'),
      'sudo apt install libusb-1.0-0',
    );
    expect(
      const LinuxOs().installHint('chromaprint'),
      'sudo apt install libchromaprint-tools',
    );
    expect(const MacOs().fileManager, 'Finder');
    expect(const LinuxOs().fileManager, isNull);
    expect(const MacOs().hasDesktop, isTrue);
  });

  test('native libraries by system', () {
    expect(const MacOs().sharedLib('maian_p2p'), 'libmaian_p2p.dylib');
    expect(const LinuxOs().sharedLib('maian_p2p'), 'libmaian_p2p.so');
    final linux = const LinuxOs().libusbPaths('/opt/maian');
    // The bundle's own copy first, the loader's search last.
    expect(linux.first, '/opt/maian/../lib/libusb-1.0.so.0');
    expect(linux.last, 'libusb-1.0.so.0');
    expect(const MacOs().libusbPaths('/A').first, '/A/libusb-1.0.0.dylib');
  });

  test('the udev rule lets in every vendor the Companion probes', () {
    final rules = File('tool/linux/70-maian-phone.rules').readAsStringSync();
    final listed = {
      for (final m in RegExp(
        r'^SUBSYSTEM=="usb", ATTR\{idVendor\}=="([0-9a-f]{4})"',
        multiLine: true,
      ).allMatches(rules))
        int.parse(m[1]!, radix: 16),
    };
    expect(listed, androidVendorIds);
  });

  test(
    'the window opens the page, not its own file name',
    () async {
      // GTK puts the program's name first in what a start asks for.
      final out = await Process.run('gjs', [
        '-c',
        "import('file://${Directory.current.path}/tool/linux/window/args.js')"
            '.then(m => print(JSON.stringify(['
            "m.pageIn(['/x/window/main.js', 'http://localhost:8946/']),"
            "m.pageIn(['http://localhost:8946/#library']),"
            "m.pageIn(['/x/window/main.js'])])));",
      ]);
      expect(
        '${out.stdout}'.trim(),
        '["http://localhost:8946/","http://localhost:8946/#library",null]',
        reason: '${out.stderr}',
      );
    },
    skip: _hasGjs ? false : 'needs gjs',
  );

  test('the mount that holds a path', () {
    const info =
        '44 1 259:6 / / rw,relatime shared:1 - ext4 /dev/sda1 rw\n'
        '50 44 8:1 / /mnt/music rw - ext4 /dev/sdb1 rw\n'
        '51 44 8:2 / /media/ana/My\\040Drive rw - vfat /dev/sdc1 rw\n';
    expect(mountHolding(info, '/mnt/music'), '/mnt/music');
    expect(mountHolding(info, '/mnt/music/Post'), '/mnt/music');
    expect(mountHolding(info, '/mnt/music2'), '/');
    expect(mountHolding(info, '/media/ana/My Drive/a'), '/media/ana/My Drive');
    expect(mountHolding('', '/mnt'), isNull);
  });

  test('gateway MAC normalisation and ARP parsing', () {
    expect(normalizeMac('0:a:b:C:d:e'), '00:0a:0b:0c:0d:0e');
    expect(normalizeMac('AA-BB-CC-DD-EE-FF'), 'aa:bb:cc:dd:ee:ff');
    expect(normalizeMac('00:00:00:00:00:00'), isNull);
    expect(normalizeMac('ff:ff:ff:ff:ff:ff'), isNull);
    expect(normalizeMac('(incomplete)'), isNull);

    const linuxArp =
        'IP address       HW type     Flags       HW address            Mask     Device\n'
        '192.168.1.1      0x1         0x2         aa:bb:cc:11:22:33     *        wlan0\n'
        '192.168.1.2      0x1         0x0         00:00:00:00:00:00     *        wlan0\n';
    expect(parseProcArp(linuxArp, '192.168.1.1'), 'aa:bb:cc:11:22:33');
    expect(parseProcArp(linuxArp, '192.168.1.2'), isNull);
    expect(parseProcArp(linuxArp, '10.0.0.1'), isNull);

    expect(
      parseMacArp('? (192.168.1.1) at 0:a:1f:2:3:4 on en0 ifscope [ethernet]'),
      '00:0a:1f:02:03:04',
    );
    expect(parseMacArp('? (192.168.1.1) at (incomplete) on en0'), isNull);
  });

  test('the disks a server\'s music can go on', () {
    const info =
        '44 1 259:6 / / rw,relatime shared:1 - ext4 /dev/sda1 rw\n'
        '45 44 259:1 / /boot/efi rw - vfat /dev/sda2 rw\n'
        '46 44 259:7 / /home rw - ext4 /dev/sda3 rw\n'
        '47 44 7:1 / /snap/core/1 ro - squashfs /dev/loop1 ro\n'
        '48 44 0:22 / /run/user/1000 rw - tmpfs tmpfs rw\n'
        '50 44 8:1 / /srv/music rw - ext4 /dev/sdb1 rw\n'
        '51 44 8:1 / /mnt/again rw - ext4 /dev/sdb1 rw\n'
        '52 44 8:2 / /run/media/ana/My\\040Drive rw - exfat /dev/sdc1 rw\n'
        '53 44 8:3 / /mnt/readonly ro - ext4 /dev/sdd1 ro\n'
        '54 44 0:50 / /mnt/nas rw master:3 - nfs4 nas:/export rw\n'
        '55 44 259:6 /var/lib/docker/hosts /etc/hosts rw - ext4 /dev/sda1 rw\n';
    expect(disksIn(info), [
      (name: 'nas', path: '/mnt/nas'),
      (name: 'My Drive', path: '/run/media/ana/My Drive'),
      (name: 'music', path: '/srv/music'),
    ]);
    expect(disksIn(''), isEmpty);
  });
}

final _hasGjs =
    Platform.isLinux &&
    Process.runSync('sh', ['-c', 'command -v gjs']).exitCode == 0;
