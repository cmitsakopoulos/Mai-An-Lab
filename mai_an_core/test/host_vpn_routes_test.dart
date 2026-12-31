import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/src/host_vpn_platform.dart';
import 'package:mai_an_core/src/host_vpn_routes.dart';
import 'package:test/test.dart';

class _Interface implements NetworkInterface {
  _Interface(this.name, this.index, String address)
    : addresses = [InternetAddress(address)];
  @override
  final String name;
  @override
  final int index;
  @override
  final List<InternetAddress> addresses;
}

void main() {
  test('all public route edges including competing equal-cost paths', () {
    final routes = [
      HostRoute('0.0.0.0/1', 'vpn'),
      HostRoute('128.0.0.0/1', 'vpn'),
      HostRoute('192.168.0.0/16', 'lan'),
    ];
    verifyCoverage(routes, 'vpn', ['10.0.0.1']);
    expect(
      () => verifyCoverage(routes, 'vpn', ['192.168.1.1']),
      throwsStateError,
    );
    expect(() => verifyCoverage(routes, 'vpn', ['::1']), throwsStateError);
    routes.addAll([
      HostRoute('8.8.8.0/24', 'lan'),
      HostRoute('8.8.8.0/25', 'vpn'),
    ]);
    expect(
      () => verifyCoverage(routes, 'vpn', ['10.0.0.1']),
      throwsA(predicate((e) => '$e'.contains('8.8.8.128'))),
    );
    routes.add(HostRoute('8.8.8.128/25', 'vpn'));
    verifyCoverage(routes, 'vpn', ['10.0.0.1']);
    routes.add(HostRoute('8.8.8.128/25', 'other'));
    expect(() => verifyCoverage(routes, 'vpn', ['10.0.0.1']), throwsStateError);
  });
  test('Darwin distinguishes interface-scoped and unscoped defaults', () {
    const table =
        'Destination Gateway Flags Netif Expire\ndefault 10.0.0.1 UGScg utun1\ndefault 192.168.0.1 UGScIg en0\n192.168 link#1 UCS en0';
    final routes = macRoutes(table, 'utun1');
    verifyCoverage(routes, 'utun1', ['10.0.0.1']);
    expect(
      () => verifyCoverage(
        macRoutes('$table\n1.1.1.1 192.168.0.1 UGH en0', 'utun1'),
        'utun1',
        ['10.0.0.1'],
      ),
      throwsStateError,
    );
    expect(
      macDns(
        'resolver #1\nnameserver[0] : 10.0.0.1\nif_index : 8 (utun1)\nDNS configuration (for scoped queries)\nresolver #1\nnameserver[0] : 192.168.0.1',
        'utun1',
      ),
      ['10.0.0.1'],
    );
  });
  test('Linux handles wg-quick policy and refuses unknown overrides', () {
    final rules = [
      {'src': 'all', 'table': 'local'},
      {'src': 'all', 'table': 'main', 'suppress_prefixlen': 0},
      {'src': 'all', 'table': '51820', 'not': null, 'fwmark': '0xca6c'},
      {'src': 'all', 'table': 'main'},
      {'src': 'all', 'table': 'default'},
    ];
    final rows = [
      {'dst': 'default', 'dev': 'eth0'},
      {'dst': 'default', 'table': 51820, 'dev': 'wg0'},
      {'dst': '10.0.0.0/8', 'dev': 'eth0'},
    ];
    verifyCoverage(linuxRoutes(rules, rows), 'wg0', ['1.1.1.1']);
    expect(
      () => verifyCoverage(linuxRoutes(rules, rows), 'wg0', ['10.0.0.1']),
      throwsStateError,
    );
    expect(
      () => linuxRoutes([
        ...rules,
        {'src': 'all', 'table': 'other'},
      ], rows),
      throwsStateError,
    );
    expect(
      () => linuxRoutes(rules, [
        ...rows,
        {'dst': 'default', 'nexthops': []},
      ]),
      throwsStateError,
    );
  });
  test('Linux takes Proton as `ip -j` really writes it', () {
    final rules =
        jsonDecode(
              '[{"priority":0,"src":"all","table":"local"},'
              '{"priority":31650,"src":"all","table":"main","suppress_prefixlen":0},'
              '{"priority":31651,"not":null,"src":"all","fwmark":"0xea13b2c","table":"245447468"},'
              '{"priority":32766,"src":"all","table":"main"},'
              '{"priority":32767,"src":"all","table":"default"}]',
            )
            as List;
    final rows =
        jsonDecode(
              '[{"dst":"default","dev":"proton0","table":"245447468","protocol":"static","scope":"link","metric":50,"flags":[]},'
              '{"dst":"default","gateway":"192.168.50.1","dev":"eth0","protocol":"dhcp","prefsrc":"192.168.50.20","metric":100,"flags":[]},'
              '{"dst":"192.168.50.0/24","dev":"eth0","protocol":"kernel","scope":"link","prefsrc":"192.168.50.20","metric":100,"flags":[]},'
              '{"type":"local","dst":"10.2.0.2","dev":"proton0","table":"local","protocol":"kernel","scope":"host","prefsrc":"10.2.0.2","flags":[]}]',
            )
            as List;
    final dns = ipv4Servers('10.2.0.1 2001:db8::1');
    expect(dns, ['10.2.0.1']);
    verifyCoverage(linuxRoutes(rules, rows), 'proton0', dns);
    // Still refused: the same rule not negated, a mark for another table, a
    // public route beside the VPN, and no VPN default at all.
    for (final bad in [
      {...rules[2] as Map}..remove('not'),
      {...rules[2] as Map, 'not': false},
      {...rules[2] as Map, 'fwmark': '0x1'},
    ]) {
      expect(() => linuxRoutes([...rules]..[2] = bad, rows), throwsStateError);
    }
    expect(
      () => verifyCoverage(
        linuxRoutes(rules, [
          ...rows,
          {'dst': '1.1.1.0/24', 'dev': 'eth0'},
        ]),
        'proton0',
        dns,
      ),
      throwsStateError,
    );
    expect(() => linuxRoutes(rules, rows.sublist(1)), throwsStateError);
  });
  group('Darwin VPN server route (non-Network-Extension VPN apps)', () {
    // Made-up addresses (documentation and private ranges) in the shape of a
    // full-tunnel OpenVPN-style app on macOS: the default goes through
    // utun8, Wi-Fi's default is interface-scoped, and one static host route
    // sends the VPN server itself through the Wi-Fi router.
    const header =
        'Routing tables\n\nInternet:\n'
        'Destination        Gateway            Flags               Netif Expire\n';
    const base =
        '${header}default            10.8.0.1           UGScg               utun8\n'
        'default            192.168.50.1       UGScIg              en0\n'
        '10.8.0.1           10.8.0.2           UHr                 utun8\n'
        '127                127.0.0.1          UCS                 lo0\n'
        '127.0.0.1          127.0.0.1          UH                  lo0\n'
        '169.254            link#11            UCS                 en0\n'
        '192.168.50         link#11            UCS                 en0\n'
        '192.168.50.1/32    link#11            UCS                 en0\n'
        '224.0.0/4          link#30            UmCS                utun8\n'
        '224.0.0/4          link#11            UmCSI               en0\n';
    const server =
        '198.51.100.7       192.168.50.1       UGHS                en0\n';
    const dns = ['203.0.113.53', '203.0.113.54'];
    const addresses = {
      'en0': ['192.168.50.20'],
      'utun8': ['10.8.0.2'],
    };
    const netstatHeader =
        'Active Internet connections (including servers)\n'
        'Proto Recv-Q Send-Q  Local Address          Foreign Address        '
        '(state)          rxbytes      txbytes  rhiwat  shiwat          '
        'process:pid    state  options           gencnt    flags   flags1 '
        'usecnt rtncnt fltrs\n';
    String udp(String local, String foreign, String owner) =>
        'udp4       0      0  $local    $foreign                     00100'
        '        00200  786896    9216    $owner    00102 00020000 '
        '0000000000000001 00100001 84280900      1      0 000002\n';
    String tcp(String local, String foreign, String state, String owner) =>
        'tcp4       0      0  $local   $foreign     $state        00300'
        '         0400  131072  131600 $owner    00182 00000000 '
        '0000000000000002 00000081 04000900      2      0 000000\n';
    final transport = udp(
      '192.168.50.20.61000',
      '198.51.100.7.1194',
      'fixture:640',
    );
    const uids = '  640     0\n 4242   501\n 7777     0\n';
    const scoped =
        '   route to: 198.51.100.7\ndestination: default\n'
        '       mask: default\n    gateway: 10.8.0.1\n  interface: utun8\n'
        '      flags: <UP,GATEWAY,DONE,STATIC,PRCLONING,GLOBAL>\n';
    const controlHeader =
        'Active kernel control sockets\n'
        'Proto Recv-Q Send-Q rxbytes txbytes rhiwat shiwat process:pid '
        'state options gencnt flags flags1 usecnt rtncnt fltrs unit id name\n';
    String control(int owner, int unit) =>
        'kctl 0 0 300 200 65536 65536 daemon:$owner 00102 00000000 '
        '0000000000000123 00000000 00000000 1 0 000000 $unit 3 '
        'com.apple.net.utun_control\n';
    MacEndpointEvidence evidence({
      String? controls,
      String? sockets,
      String uidList = uids,
      String lookup = scoped,
    }) => (
      sockets: netstatHeader + (sockets ?? transport),
      uids: uidList,
      controls: controlHeader + (controls ?? control(640, 9)),
      scopedLookup: lookup,
    );
    String verify(
      String table, {
      MacEndpointEvidence? proof,
      List<String> servers = dns,
      int ownPid = 4242,
      Map<String, List<String>> interfaces = addresses,
    }) => verifyMacPath(
      table: table,
      device: 'utun8',
      dns: servers,
      addresses: interfaces,
      evidence: proof,
      ownPid: ownPid,
    );
    final ipv4 = RegExp(r'\d+\.\d+\.\d+\.\d+');
    Matcher unconfirmed(String detail) => throwsA(
      predicate(
        (e) =>
            e is StateError &&
            e.message.contains('A VPN is on (utun8)') &&
            e.message.contains("can't confirm it covers all public traffic") &&
            e.message.contains(detail) &&
            !ipv4.hasMatch(e.message),
        'coverage unconfirmed: $detail, without addresses',
      ),
    );

    test('no server route: unchanged, nothing exempt', () {
      expect(verify(base), '');
      expect(verify(base, proof: evidence()), '');
    });
    test('synthetic route with current evidence: only that address', () {
      expect(
        macBypassRoutes(base + server, 'utun8').single.address,
        '198.51.100.7',
      );
      expect(verify(base + server, proof: evidence()), '198.51.100.7');
      // A connected TCP transport owned by root counts too.
      expect(
        verify(
          base + server,
          proof: evidence(
            sockets: tcp(
              '192.168.50.20.53162',
              '198.51.100.7.443',
              'ESTABLISHED',
              'com.vpn.helper:7777',
            ),
            controls: control(7777, 9),
          ),
        ),
        '198.51.100.7',
      );
    });
    test('an unrelated root daemon cannot vouch for this tunnel', () {
      for (final controls in [
        '',
        control(7777, 9), // Different root process, same tunnel.
        control(640, 8), // Same process, wrong tunnel.
        control(640, 9) + control(640, 8), // Shared across tunnels.
        control(640, 9) + control(7777, 9), // Conflicting owners.
        control(640, 9).replaceFirst('utun_control', 'other_control'),
        control(640, 9).replaceFirst('00102', '00100'),
        control(640, 9).replaceFirst('daemon:640', 'daemon:640x'),
        control(640, 9).replaceFirst(' 9 3 ', ' 3 9 '),
        control(640, 9).replaceFirst(' 9 3 ', ' malformed 3 '),
      ]) {
        expect(
          () => verify(base + server, proof: evidence(controls: controls)),
          unconfirmed('tunnel'),
        );
      }
      // A connection to another destination by the actual tunnel process
      // must not legitimize the unrelated root connection to the bypass.
      expect(
        () => verify(
          base + server,
          proof: evidence(
            sockets:
                transport +
                udp('192.168.50.20.61001', '198.51.100.8.1194', 'fixture:7777'),
            controls: control(7777, 9),
          ),
        ),
        unconfirmed('tunnel'),
      );
    });
    test('ambiguous transport or scoped lookup is refused', () {
      for (final proof in [
        evidence(
          sockets:
              transport +
              udp('192.168.50.20.61001', '198.51.100.8.1194', 'fixture:640'),
        ),
        evidence(sockets: transport.replaceFirst('00102', '00100')),
        evidence(sockets: transport.replaceFirst('1194', '*')),
        evidence(lookup: '${scoped}interface: en0\n'),
        evidence(lookup: scoped.replaceFirst('198.51.100.7', '198.51.100.8')),
      ]) {
        expect(() => verify(base + server, proof: proof), unconfirmed(''));
      }
    });

    final other = udp('192.168.50.20.61001', '198.51.100.8.1194', 'daemon:640');
    String sameHost(String pid) =>
        udp('192.168.50.20.61001', '198.51.100.7.1194', 'daemon:$pid');
    for (final entry in <String, MacEndpointEvidence>{
      'truncated second destination': evidence(
        sockets: transport + other.replaceFirst('000002\n', '\n'),
      ),
      'wide filter column': evidence(
        sockets: transport + other.replaceFirst('000002\n', '1000002\n'),
      ),
      'second root controller': evidence(
        sockets: transport + sameHost('7777'),
        controls: control(640, 9) + control(7777, 8),
      ),
      'second non-root owner': evidence(
        sockets: transport + sameHost('4243'),
        uidList: '${uids}4243 501\n',
      ),
      'rejecting scoped route': evidence(
        lookup: scoped.replaceFirst('UP,', 'UP,REJECT,'),
      ),
      'contradictory flow state': evidence(
        sockets: transport.replaceFirst('00102', '02102'),
      ),
      'contradictory control state': evidence(
        controls: control(640, 9).replaceFirst('00102', '02102'),
      ),
    }.entries) {
      test('review rejects ${entry.key}', () {
        expect(
          () => verify(base + server, proof: entry.value),
          unconfirmed(''),
        );
      });
    }
    test('review rejects a shared uplink address', () {
      expect(
        () => verify(
          base + server,
          proof: evidence(),
          interfaces: {...addresses, 'en1': addresses['en0']!},
        ),
        unconfirmed(''),
      );
    });
    for (final entry in <String, String>{
      'matching link placeholders': (base + server).replaceAll(
        '192.168.50.1 ',
        'link#11 ',
      ),
      'rejecting uplink default':
          base.replaceFirst('UGScIg', 'UGSRcIg') + server,
      'dynamic static host': base + server.replaceFirst('UGHS', 'UGHDS'),
    }.entries) {
      test('review rejects ${entry.key}', () {
        expect(() => verify(entry.value, proof: evidence()), throwsStateError);
      });
    }

    test('normal unrelated records do not invalidate a unique transport', () {
      final unrelated =
          'tcp4 0 0 *.443 *.* LISTEN\n'
          'tcp46 0 0 *.443 *.* LISTEN\n'
          'udp4 0 0 *.5222 *.*\n'
          'tcp6 0 0 2001:db8::1.54321 2001:db8::2.443 ESTABLISHED\n'
          'udp6 0 0 *.5353 *.*\n'
          'tcp4 0 0 192.168.50.20.1234 198.51.100.7.443 TIME_WAIT\n'
          'udp4 0 0 127.0.0.1.5000 127.0.0.1.5001\n'
          '${other.replaceFirst("daemon:640", "other app:7777")}';
      expect(
        verify(
          base + server,
          proof: evidence(
            sockets: unrelated + transport,
            controls: control(7777, 8) + control(640, 9),
            lookup: scoped.replaceAll('default', '128.0.0.0'),
          ),
        ),
        '198.51.100.7',
      );
    });

    test('ambiguous or partial public flows block either protocol', () {
      final secondTcp = tcp(
        '192.168.50.20.54321',
        '198.51.100.7.443',
        'ESTABLISHED',
        'other:7777',
      );
      for (final extra in [
        sameHost('640'),
        sameHost('9999'),
        sameHost('640').replaceFirst('udp4', 'udp46'),
        sameHost('7777').replaceFirst('192.168.50.20', '10.8.0.2'),
        secondTcp,
        secondTcp.replaceFirst('000000\n', '\n'),
        other.replaceFirst('daemon:640', 'unattributed'),
        other.replaceFirst('61001', '*'),
        other.replaceFirst('1194', '65536'),
        other.replaceFirst('00102', '0010a'),
        'udp4 0 0 192.168.50.20.5555\n',
      ]) {
        expect(
          () => verify(
            base + server,
            proof: evidence(sockets: transport + extra),
          ),
          unconfirmed(''),
        );
      }
    });

    test('router must be a usable unicast gateway on one live default', () {
      for (final gateway in [
        '0.0.0.0',
        '127.0.0.1',
        '224.0.0.1',
        '255.255.255.255',
        '192.168.50.20',
        '198.51.100.7',
        '2001:db8::1',
      ]) {
        expect(
          () => verify(
            (base + server).replaceAll('192.168.50.1 ', '$gateway '),
            proof: evidence(),
          ),
          unconfirmed('router'),
        );
      }
      for (final flags in [
        'GScIg',
        'UScIg',
        'UGSBcIg',
        'UGSDcIg',
        'UGHScIg',
        'UGScIgX',
      ]) {
        expect(
          () => verify(
            base.replaceFirst('UGScIg', flags) + server,
            proof: evidence(),
          ),
          unconfirmed('router'),
        );
      }
      expect(
        () => verify(
          '${base}default 192.168.50.1 UGScIg en0\n$server',
          proof: evidence(),
        ),
        unconfirmed('router'),
      );
    });

    test('scoped lookup must return one usable route covering the target', () {
      for (final lookup in [
        scoped.split('flags:').first,
        '${scoped}flags: <UP,GATEWAY,REJECT>\n',
        scoped.replaceFirst('UP,', ''),
        scoped.replaceFirst('UP,', 'UP,BLACKHOLE,'),
        scoped.replaceFirst('UP,', 'UP,UP,'),
        scoped.replaceFirst('UP,', 'UP,DYNAMIC,'),
        scoped.replaceFirst('gateway: 10.8.0.1', 'gateway: link#1'),
        scoped.replaceFirst('gateway: 10.8.0.1', 'gateway: 192.168.50.1'),
        scoped.replaceFirst('gateway: 10.8.0.1', ''),
        scoped
            .replaceFirst('destination: default', 'destination: 0.0.0.0')
            .replaceFirst('mask: default', 'mask: 128.0.0.0'),
        scoped.replaceFirst('mask: default', 'mask: 255.0.255.0'),
      ]) {
        expect(
          () => verify(base + server, proof: evidence(lookup: lookup)),
          unconfirmed(''),
        );
      }
    });

    // Run the real selection and evidence pipeline with synthetic command
    // output. Only utun8 has coverage. Fail it alone, then fail utun7
    // in front of it and require utun8 to succeed.
    Future<VpnPath> inspect({
      required String Function(String tool, List<String> args) fail,
      required bool fallback,
      required String failTool,
      String scopedDns = '',
      String? listing,
    }) {
      var attempt = 0;
      return inspectMacVpn(
        interfaces: () async => [
          _Interface('en0', 1, '192.168.50.20'),
          if (fallback) _Interface('utun7', 17, '10.7.0.2'),
          _Interface('utun8', 18, '10.8.0.2'),
        ],
        run: (tool, args) async {
          if (tool == '/sbin/ifconfig') {
            return 'utun7: flags=8051<UP,POINTOPOINT,RUNNING>\n'
                '  inet 10.7.0.2 --> 10.7.0.1\n'
                'utun8: flags=8051<UP,POINTOPOINT,RUNNING>\n'
                '  inet 10.8.0.2 --> 10.8.0.1\n';
          }
          if (tool == '/usr/sbin/scutil') {
            return listing ??
                'resolver #1\nnameserver[0] : ${dns.first}\n$scopedDns';
          }
          if (args.first == '-rn') return base + server;
          if (tool == failTool && attempt++ == 0) return fail(tool, args);
          if (tool == '/sbin/route') return scoped;
          if (tool == '/bin/ps') return uids;
          if (args.last == 'kctl') return controlHeader + control(640, 9);
          if (args.last == 'udp') return netstatHeader + transport;
          return netstatHeader;
        },
      );
    }

    Future<VpnPath> withDns(String listing) => inspect(
      fail: (_, _) => throw StateError('unexpected command'),
      failTool: '',
      fallback: false,
      listing: listing,
    );

    const primary = 'resolver #1\n  nameserver[0] : 10.8.0.1\n';
    const secondary = 'resolver #2\n  nameserver[0] : 10.9.9.9\n';
    for (final entry in {
      'empty first':
          'resolver #1\n$secondary  flags : Supplemental, Request A records\n',
      'domain only': '$primary  domain   : corp.invalid\n',
      'supplemental': '$primary  flags : Supplemental, Request A records\n',
      'scoped': '$primary  flags : Scoped, Request A records\n',
      'no number one': secondary,
      'empty then unrestricted': 'resolver #1\n$secondary',
      'malformed second header':
          primary + secondary.replaceFirst('#2', '#2bad'),
      'mdns': '$primary  options : mdns\n',
      'two defaults': primary + secondary,
      'duplicate first': primary + primary,
      'scoped section only': 'DNS configuration (for scoped queries)\n$primary',
      'multicast': 'resolver #1\n  nameserver[0] : 224.0.0.1\n',
    }.entries) {
      test('no general DNS from ${entry.key}', () async {
        await expectLater(withDns(entry.value), throwsStateError);
      });
    }

    test('secondary DNS is verified and tracked but never selected', () async {
      const mixed =
          '$primary  search domain[0] : lan\n$secondary  domain : corp.invalid\n';
      final path = await withDns(mixed);
      expect(path.dns, '10.8.0.1');
      expect(
        await withDns(mixed.replaceFirst('10.9.9.9', '10.9.9.8')),
        isNot(path),
      );
      await expectLater(
        withDns('$mixed  if_index : 1 (en0)\n'),
        throwsStateError,
      );
    });

    test('a scoped resolver cannot be the exempt address', () async {
      Future<VpnPath> withResolver(String server) => inspect(
        fail: (_, _) => throw StateError('unexpected command'),
        failTool: '',
        fallback: false,
        scopedDns:
            'DNS configuration (for scoped queries)\n'
            'resolver #2\nnameserver[0] : $server\nif_index : 1 (en0)\n',
      );
      expect((await withResolver('192.168.50.1')).dns, dns.first);
      await expectLater(
        withResolver('198.51.100.7'),
        unconfirmed('DNS server'),
      );
    });

    for (final (failure, tool) in [
      ('spawn', '/sbin/route'),
      ('timeout', '/sbin/route'),
      ('decode', '/usr/sbin/netstat'),
      ('missing TCP listing', '/usr/sbin/netstat'),
      ('truncated TCP row', '/usr/sbin/netstat'),
      ('parse', '/sbin/route'),
      ('PID overflow', '/bin/ps'),
    ]) {
      test('$failure failure is private and local to one candidate', () async {
        var calls = 0;
        String fail(String tool, List<String> args) {
          calls++;
          final secret = 'SENSITIVE $tool ${args.join(" ")}';
          switch (failure) {
            case 'spawn':
              throw ProcessException(tool, args, secret);
            case 'timeout':
              throw TimeoutException(secret);
            case 'decode':
              throw FormatException(secret);
            case 'truncated TCP row':
              return '${netstatHeader}tcp4 0 0 192.168.50.20.51234 198.51.100.7.443 ESTABLISHED $secret\n';
            case 'PID overflow':
              return '${uids}9999999999999999999999999999999 0\n';
            default:
              return secret;
          }
        }

        await expectLater(
          inspect(fail: fail, failTool: tool, fallback: false),
          throwsA(
            predicate(
              (e) =>
                  e is StateError &&
                  e.message.contains("can't confirm") &&
                  !ipv4.hasMatch(e.message) &&
                  !e.message.contains('SENSITIVE') &&
                  !e.message.contains('/sbin/') &&
                  !e.message.contains('-ifscope'),
            ),
          ),
        );
        final path = await inspect(fail: fail, failTool: tool, fallback: true);
        expect(calls, 2);
        expect(path.name, 'utun8');
        expect(path.endpoint, '198.51.100.7');
      });
    }
    test('the route alone is never enough', () {
      expect(() => verify(base + server), unconfirmed('was not checked'));
    });
    test('missing or stale evidence stays closed', () {
      final cases = <String, MacEndpointEvidence>{
        'no connection to it was found': evidence(sockets: ''),
        'no connection to it was found ': evidence(
          sockets: udp(
            '192.168.50.20.61000',
            '198.51.100.8.1194',
            'fixture:640',
          ),
        ),
        // Unconnected UDP and lines without an owner are not evidence.
        'evidence could not be parsed': evidence(
          sockets:
              'udp4       0      0  192.168.50.20.61000    *.*   '
              '                  0 0 786896 9216    fixture:640    00102 '
              '00020000 0000000000000001 00100001 84280900 1 0 000002\n'
              'udp4       0      0  192.168.50.20.61000    '
              '198.51.100.7.1194\n',
        ),
        'does not uniquely identify the uplink': evidence(
          sockets: udp('10.8.0.2.61000', '198.51.100.7.1194', 'fixture:640'),
        ),
        'no connection to it was found  ': evidence(
          sockets: ['SYN_SENT', 'TIME_WAIT', 'CLOSE_WAIT', 'CLOSED']
              .map(
                (st) => tcp(
                  '192.168.50.20.53162',
                  '198.51.100.7.443',
                  st,
                  'com.vpn.helper:7777',
                ),
              )
              .join(),
        ),
        'does not belong to a system process': evidence(
          sockets: udp(
            '192.168.50.20.61000',
            '198.51.100.7.1194',
            'someapp:4243',
          ),
          uidList: '4243   501\n',
        ),
        'does not belong to a system process ': evidence(uidList: ''),
        'does not belong to a system process  ': evidence(
          uidList: '640 501\n$uids',
        ),
        'would not stay in it': evidence(
          lookup: scoped.replaceFirst('interface: utun8', 'interface: en0'),
        ),
        'would not stay in it ': evidence(lookup: ''),
      };
      for (final MapEntry(:key, :value) in cases.entries) {
        expect(
          () => verify(base + server, proof: value),
          unconfirmed(key.trim()),
          reason: key,
        );
      }
      // This process's own socket is not the VPN's, even if listed as root.
      expect(
        () => verify(base + server, proof: evidence(), ownPid: 640),
        unconfirmed('does not belong to a system process'),
      );
    });
    test('matching false positives are not VPN server routes', () {
      // Not the exact static gateway host shape: the old failure stands.
      for (final row in [
        '198.51.100.7       192.168.50.1       UGH                 en0\n',
        '198.51.100.7       192.168.50.1       UGHSR               en0\n',
        '198.51.100        192.168.50.1       UGS                 en0\n',
        '198.51.100.7/31    192.168.50.1       UGS                 en0\n',
      ]) {
        expect(macBypassRoutes(base + row, 'utun8'), isEmpty, reason: row);
        expect(
          () => verify(base + row, proof: evidence()),
          throwsA(
            predicate((e) => '$e'.contains('does not cover public address')),
          ),
          reason: row,
        );
      }
      // Not through Wi-Fi's own router, or a second route for the address.
      expect(
        () => verify(
          base + server.replaceFirst('192.168.50.1 ', '192.168.50.9 '),
          proof: evidence(),
        ),
        unconfirmed("doesn't go through the uplink router"),
      );
      expect(
        () => verify(
          '$base${server}198.51.100.7       link#12            UGHSI               en13\n',
          proof: evidence(),
        ),
        unconfirmed('it has more than one route'),
      );
      // A host route on the VPN itself or to a private address is no bypass.
      expect(
        macBypassRoutes(
          '${base}198.51.100.7  10.8.0.1  UGHS  utun8\n'
              '10.9.9.9  192.168.50.1  UGHS  en0\n',
          'utun8',
        ),
        isEmpty,
      );
    });
    test('additional bypasses stay refused', () {
      expect(
        () => verify(
          '$base$server'
          '198.51.100.9       192.168.50.1       UGHS                en0\n',
          proof: evidence(),
        ),
        unconfirmed('more than one public address is routed around it'),
      );
      expect(
        () => verify(
          '$base${server}203.0.113.0/24     192.168.50.1       UGS     en0\n',
          proof: evidence(),
        ),
        throwsA(predicate((e) => '$e'.contains('203.0.113.0'))),
      );
      // Split tunnel: no VPN default at all, only the server exempt.
      expect(
        () => verify(
          base.replaceFirst(
                'default            10.8.0.1           UGScg               utun8\n',
                '0/1                10.8.0.1           UGSc                utun8\n',
              ) +
              server,
          proof: evidence(),
        ),
        throwsA(predicate((e) => '$e'.contains('does not cover public'))),
      );
    });
    test('DNS stays inside the VPN', () {
      expect(
        () =>
            verify(base + server, proof: evidence(), servers: ['198.51.100.7']),
        unconfirmed("it is the VPN's DNS server"),
      );
      expect(
        () =>
            verify(base + server, proof: evidence(), servers: ['192.168.50.1']),
        throwsA(predicate((e) => '$e'.contains('outside the verified VPN'))),
      );
      expect(
        () => macDns(
          'resolver #1\nnameserver[0] : 192.168.50.1\nif_index : 11 (en0)\n',
          'utun8',
        ),
        throwsStateError,
      );
    });
    test('IPv6 sockets are never evidence', () {
      final v6 =
          'tcp6       0      0  2001:db8::20.53044 2001:db8:7::7.443 '
          'ESTABLISHED 13670 5181 131072 131072 fixture:640    00102 '
          '00000000 0000000000000002 00000081 04000900 2 0 000000\n';
      expect(macSockets(netstatHeader + v6), isEmpty);
      expect(
        () => verify(base + server, proof: evidence(sockets: v6)),
        unconfirmed('no connection to it was found'),
      );
    });
  });
}
