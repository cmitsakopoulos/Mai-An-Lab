import 'package:mai_an_core/src/host_vpn_platform.dart';
import 'package:mai_an_core/src/host_vpn_routes.dart';
import 'package:test/test.dart';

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
      {'src': 'all', 'table': 'main', 'suppress_prefixlength': 0},
      {'src': 'all', 'table': '51820', 'not': true, 'fwmark': '0xca6c'},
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
}
