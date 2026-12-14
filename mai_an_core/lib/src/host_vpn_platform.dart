import 'dart:convert';
import 'dart:io';

import 'host_vpn_routes.dart';

typedef VpnPath = ({String name, int index, String address, String dns});

Future<String> _run(String tool, List<String> args) async {
  final process = await Process.start(tool, args);
  final out = process.stdout.transform(utf8.decoder).join();
  final err = process.stderr.drain<void>();
  try {
    if (await process.exitCode.timeout(const Duration(seconds: 4)) != 0) {
      throw StateError('Could not inspect VPN state with $tool.');
    }
    await err;
    return await out;
  } finally {
    process.kill(ProcessSignal.sigkill);
  }
}

List<HostRoute> macRoutes(String table, String device) {
  final rows = table.split('\n');
  final header = rows.indexWhere((row) => row.startsWith('Destination '));
  if (header < 0) throw const FormatException('Missing IPv4 route table.');
  final routes = <HostRoute>[];
  for (final row in rows.skip(header + 1).where((r) => r.trim().isNotEmpty)) {
    final fields = row.trim().split(RegExp(r'\s+'));
    final flags = fields[2], iface = fields[3];
    // IFSCOPE routes on another interface cannot select unscoped traffic
    // or a socket scoped to this VPN.
    if (flags.contains('I') && iface != device) continue;
    final dest = fields.first;
    String cidr = '0.0.0.0/0';
    if (dest != 'default') {
      final parts = dest.split('/');
      if (parts.length > 2) throw FormatException('Invalid IPv4 route $dest.');
      final octets = parts.first.split('.');
      final prefix = parts.length == 2
          ? int.parse(parts.last)
          : octets.length * 8;
      while (octets.length < 4) {
        octets.add('0');
      }
      cidr = '${octets.join('.')}/$prefix';
    }
    routes.add(
      HostRoute(
        cidr,
        flags.contains('U') && !flags.contains('R') && !flags.contains('B')
            ? iface
            : '',
      ),
    );
  }
  return routes;
}

List<String> macDns(String listing, String device) {
  final unscoped = listing
      .split('DNS configuration (for scoped queries)')
      .first;
  final servers = <String>{};
  for (final resolver in unscoped.split(RegExp(r'resolver #\d+'))) {
    final addresses = RegExp(
      r'nameserver\[\d+\]\s*:\s*(\S+)',
    ).allMatches(resolver).map((m) => m[1]!).toList();
    if (addresses.isEmpty) continue;
    final iface = RegExp(
      r'if_index\s*:\s*\d+\s+\(([^)]+)\)',
    ).firstMatch(resolver);
    if (iface != null && iface[1] != device) {
      throw StateError('A DNS resolver uses ${iface[1]} outside the VPN.');
    }
    servers.addAll(addresses);
  }
  return servers.toList();
}

Future<VpnPath> inspectHostVpn() async {
  if (Platform.isMacOS) {
    final values = await Future.wait([
      _run('/sbin/ifconfig', ['-a']),
      _run('/usr/sbin/netstat', ['-rn', '-f', 'inet']),
      _run('/usr/sbin/scutil', ['--dns']),
    ]);
    final candidates = <String, String>{};
    for (final block in values.first.split(RegExp(r'\n(?=\S)'))) {
      final header = RegExp(
        r'^(utun\d+): flags=\w+<([^>]+)>',
      ).firstMatch(block);
      final ip = RegExp(r'\n\s+inet (\S+) -->').firstMatch(block);
      if (header == null || ip == null) continue;
      final flags = header[2]!.split(',').toSet();
      if (flags.containsAll(['UP', 'RUNNING', 'POINTOPOINT'])) {
        candidates[header[1]!] = ip[1]!;
      }
    }
    final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
    String reason = 'No active IPv4 VPN interface.';
    for (final iface in ifaces.where((i) => candidates.containsKey(i.name))) {
      try {
        final dns = macDns(values[2], iface.name);
        // The host's unscoped routes and this socket's scoped routes must
        // both satisfy the policy. Scoped /1s cannot mask an ordinary LAN default.
        verifyCoverage(macRoutes(values[1], ''), iface.name, dns);
        verifyCoverage(macRoutes(values[1], iface.name), iface.name, dns);
        return (
          name: iface.name,
          index: iface.index,
          address: candidates[iface.name]!,
          dns: dns.first,
        );
      } on StateError catch (e) {
        reason = e.message;
      }
    }
    throw StateError(reason);
  }
  if (!Platform.isLinux) {
    throw UnsupportedError('Host VPN requires Linux or macOS.');
  }
  final ip = ['/usr/sbin/ip', '/sbin/ip', '/usr/bin/ip'].firstWhere(
    (p) => File(p).existsSync(),
    orElse: () => throw StateError('iproute2 is required to verify the VPN.'),
  );
  Future<List> read(List<String> args) async =>
      jsonDecode(await _run(ip, ['-j', ...args])) as List;
  final data = await Future.wait([
    read(['-d', 'link', 'show']),
    read(['-4', 'addr', 'show']),
    read(['-4', 'rule', 'show']),
    read(['-4', 'route', 'show', 'table', 'all']),
  ]);
  final routes = linuxRoutes(data[2], data[3]);
  final resolv = await File('/etc/resolv.conf').readAsString();
  final resolvers = RegExp(
    r'^\s*nameserver\s+(\S+)',
    multiLine: true,
  ).allMatches(resolv).map((m) => m[1]!).toList();
  String reason = 'No active IPv4 VPN interface.';
  for (final link in data[0]) {
    if (!(link['flags'] as List).contains('UP') ||
        link['operstate'] == 'DOWN') {
      continue;
    }
    final info = link['linkinfo'];
    if (info?['info_kind'] != 'wireguard' &&
        !(info?['info_kind'] == 'tun' &&
            info?['info_data']?['type'] == 'tun')) {
      continue;
    }
    final name = link['ifname'] as String;
    final addrs = data[1]
        .where((a) => a['ifindex'] == link['ifindex'])
        .expand((a) => a['addr_info'] as List)
        .where((a) => a['family'] == 'inet');
    if (addrs.isEmpty) continue;
    try {
      var dns = resolvers;
      if (dns.isNotEmpty &&
          dns.every((s) => s == '127.0.0.53' || s == '127.0.0.54')) {
        final result = await _run('/usr/bin/resolvectl', ['dns', name]);
        final match = RegExp(
          r'^Link \d+ \([^)]+\):\s*(.*)$',
        ).firstMatch(result.trim());
        dns = match == null ? [] : match[1]!.split(RegExp(r'\s+'));
      }
      verifyCoverage(routes, name, dns);
      return (
        name: name,
        index: link['ifindex'] as int,
        address: addrs.first['local'] as String,
        dns: dns.first,
      );
    } on StateError catch (e) {
      reason = e.message;
    }
  }
  throw StateError(reason);
}

List<HostRoute> linuxRoutes(List rules, List rows) {
  // Recognize the standard RPDB and wg-quick's full-tunnel rule pair.
  // Unknown selectors/tables may override any prefix and must fail closed.
  String? wireguardTable;
  final tables = <String>[];
  for (final rule in rules) {
    if ((rule as Map).keys.any(
          (k) => ![
            'priority',
            'src',
            'table',
            'protocol',
            'suppress_prefixlength',
            'not',
            'fwmark',
            'fwmask',
          ].contains(k),
        ) ||
        rule['src'] != 'all') {
      throw StateError('Unsupported VPN routing policy.');
    }
    final table = rule['table'].toString();
    if (rule.containsKey('suppress_prefixlength')) {
      if (table != 'main' ||
          rule['suppress_prefixlength'] != 0 ||
          rule.containsKey('fwmark') ||
          rule.containsKey('not')) {
        throw StateError('Unsupported VPN route suppression.');
      }
      tables.add('main-specific');
    } else if (rule.containsKey('fwmark') ||
        rule.containsKey('not') ||
        rule.containsKey('fwmask')) {
      if (rule['not'] != true ||
          int.tryParse(rule['fwmark'].toString()) != int.tryParse(table) ||
          int.tryParse(table) == null ||
          int.parse(table) <= 0 ||
          rule.containsKey('fwmask')) {
        throw StateError('Unsupported VPN firewall-mark policy.');
      }
      wireguardTable = table;
      tables.add('vpn');
    } else {
      tables.add(table);
    }
  }
  final order = tables.join(',');
  if (order != 'local,main,default' &&
      order != 'local,main-specific,vpn,main,default') {
    throw StateError('Unverified order of VPN routing policies.');
  }
  final routes = <HostRoute>[];
  var wgDefault = false;
  for (final row in rows) {
    final table = (row['table'] ?? 'main').toString();
    if (!['local', 'main', 'default', wireguardTable].contains(table)) continue;
    if (table == 'default' ||
        row['nexthops'] != null ||
        row['nhid'] != null ||
        (row as Map).keys.any(
          (k) => ![
            'table',
            'dst',
            'dev',
            'gateway',
            'protocol',
            'scope',
            'prefsrc',
            'metric',
            'flags',
            'type',
          ].contains(k),
        )) {
      throw StateError('Unsupported VPN route attributes.');
    }
    final dst = row['dst'] as String;
    // The local table precedes main regardless of prefix/metric. Only the
    // kernel's ordinary host routes and its reserved loopback range can be
    // represented safely alongside the main table's longest-prefix routes.
    if (table == 'local' &&
        (!['local', 'broadcast'].contains(row['type']) ||
            (dst.contains('/') &&
                !dst.endsWith('/32') &&
                dst != '127.0.0.0/8'))) {
      throw StateError('Unsupported local routing policy.');
    }
    if (wireguardTable != null) {
      if (table == 'main' && dst == 'default') continue;
      if (wireguardTable == table) {
        if (dst != 'default') {
          throw StateError('Unsupported policy-table route.');
        }
        wgDefault = true;
      }
    }
    routes.add(
      HostRoute(
        dst == 'default' ? '0.0.0.0/0' : dst,
        (row['flags'] as List? ?? []).isEmpty &&
                (row['type'] ?? 'unicast') == 'unicast'
            ? row['dev'] as String? ?? ''
            : '',
        metric: table == 'local' ? -1 : row['metric'] as int? ?? 0,
      ),
    );
  }
  if (wireguardTable != null && !wgDefault) {
    throw StateError('Missing VPN policy default route.');
  }
  return routes;
}
