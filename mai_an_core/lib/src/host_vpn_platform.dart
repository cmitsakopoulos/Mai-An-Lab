import 'dart:convert';
import 'dart:io';

import 'host_vpn_routes.dart';

/// [dns] is the verified resolvers a lookup may ask, in order, separated by
/// commas. [verifiedDns] also tracks unscoped servers used only for specific
/// domains. A change to either address list revokes the path.
/// [endpoint] is the single corroborated tunnel transport candidate outside
/// the tunnel (macOS, [verifyMacPath]); empty when every public address
/// goes through it.
typedef VpnPath = ({
  String name,
  int index,
  String address,
  String dns,
  String verifiedDns,
  String endpoint,
});

Future<String> _run(String tool, List<String> args) async {
  final process = await Process.start(tool, args);
  try {
    // Observe stream failures immediately, even while waiting for exit or
    // killing a timed-out process. Decoder errors may include raw output.
    final (out, _, code) = await (
      process.stdout.transform(utf8.decoder).join(),
      process.stderr.drain<void>(),
      process.exitCode,
    ).wait.timeout(const Duration(seconds: 4));
    if (code != 0) {
      throw StateError('Could not inspect VPN state with $tool.');
    }
    return out;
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

final _nameServer = RegExp(r'nameserver\[\d+\]\s*:\s*(\S+)');

List<String> macDns(String listing, String device) {
  final unscoped = listing
      .split('DNS configuration (for scoped queries)')
      .first;
  final servers = <String>{};
  for (final resolver in unscoped.split(RegExp(r'resolver #\d+'))) {
    final addresses = _nameServer
        .allMatches(resolver)
        .map((m) => m[1]!)
        .toList();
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

/// Only an unambiguous default (#1) can answer arbitrary names. Never
/// promote the next resolver when the first is empty or domain-specific.
/// [macDns] and [verifyCoverage] still check every unscoped nameserver.
String macLookupDns(String listing) {
  final unscoped = listing
      .split('DNS configuration (for scoped queries)')
      .first;
  final header = RegExp(r'^[ \t]*resolver #(\d+)[ \t]*$', multiLine: true);
  final groups = header.allMatches(unscoped).toList();
  final restricted = RegExp(
    r'^\s*(?:domain\s*:|flags\s*:[^\n]*\b(?:Supplemental|Scoped)\b|options\s*:\s*mdns\b)',
    multiLine: true,
    caseSensitive: false,
  );
  const error = 'No unambiguous default DNS resolver.';
  if (groups.isEmpty ||
      groups.first[1] != '1' ||
      groups.length != 'resolver #'.allMatches(unscoped).length ||
      _nameServer.hasMatch(unscoped.substring(0, groups.first.start))) {
    throw StateError(error);
  }
  String? selected;
  for (var i = 0; i < groups.length; i++) {
    final group = groups[i];
    final end = i + 1 < groups.length ? groups[i + 1].start : unscoped.length;
    final body = unscoped.substring(group.end, end);
    if (i != 0 && group[1] == '1') throw StateError(error);
    if (restricted.hasMatch(body)) continue;
    final servers = _nameServer.allMatches(body).map((m) => m[1]!).toSet();
    if (servers.isEmpty) continue;
    if (i != 0) throw StateError(error);
    selected = servers.join(',');
  }
  return selected ?? (throw StateError(error));
}

/// A public IPv4 host route that leaves through another interface's router.
/// VPN apps that are not Network Extensions (OpenVPN-based ones, for example)
/// add one so their own encrypted connection reaches the VPN server. The
/// shape proves nothing: [verifyMacPath] keeps it a coverage failure unless
/// current evidence links its connection to this tunnel.
typedef MacBypassRoute = ({
  String row,
  String address,
  String gateway,
  String iface,
});

/// Exactly static gateway host routes (`UGHS`) that are not interface-scoped
/// clones, rejects, blackholes or link-layer entries.
List<MacBypassRoute> macBypassRoutes(String table, String device) {
  final rows = table.split('\n');
  final header = rows.indexWhere((row) => row.startsWith('Destination '));
  if (header < 0) throw const FormatException('Missing IPv4 route table.');
  final found = <MacBypassRoute>[];
  for (final row in rows.skip(header + 1).where((r) => r.trim().isNotEmpty)) {
    final fields = row.trim().split(RegExp(r'\s+'));
    if (fields.length < 4 || fields[3] == device) continue;
    if (fields[2] != 'UGHS') continue;
    final dest = _hostDestination(fields.first);
    if (dest == null || !isPublicIPv4(dest)) continue;
    found.add((row: row, address: dest, gateway: fields[1], iface: fields[3]));
  }
  return found;
}

String? _hostDestination(String dest) {
  if (dest.endsWith('/32')) dest = dest.substring(0, dest.length - 3);
  final ip = InternetAddress.tryParse(dest);
  return ip != null &&
          ip.type == InternetAddressType.IPv4 &&
          dest.split('.').length == 4
      ? ip.address
      : null;
}

/// One IPv4 TCP or UDP socket from `netstat -anv`: its addresses, whether it
/// is connected now (TCP ESTABLISHED; UDP with a remote address) and owner.
typedef MacSocket = ({String local, String foreign, bool connected, int pid});

// Match the fixed tail of a verbose socket row. Process names can contain
// spaces and colons. Never infer a PID from text inside a process name.
final _socketOwner = RegExp(
  r':([1-9]\d*)\s+([0-9a-fA-F]{5})\s+[0-9a-fA-F]{8}'
  r'\s+[0-9a-fA-F]{16}(?:\s+[0-9a-fA-F]{8}){2}\s+\d+\s+\d+\s+[0-9a-fA-F]{6}$',
);

// Accept only the connected state plus the 0x80 / 0x100 bits in the
// supported listings. In particular, simultaneous disconnect flags fail.
bool _connected(RegExpMatch owner) =>
    (int.parse(owner[2]!, radix: 16) & ~0x180) == 0x2;

/// XNU names the interface `utun<control unit - 1>`. The unit is neither
/// the interface index nor the kernel control registration ID. Require one
/// connected control socket for this unit, with no other utun for its PID.
/// netstat reports so_last_pid. Matching it corroborates a process link,
/// but cannot attest to socket ownership or the contents of the traffic.
int? _tunnelPid(String listing, String device) {
  final lines = listing.split('\n');
  final start = lines.indexOf('Active kernel control sockets');
  if (start < 0 ||
      start + 1 >= lines.length ||
      !RegExp(
        r'process:pid\s+state\s+options\s+gencnt\s+flags\s+flags1\s+usecnt\s+rtncnt\s+fltrs\s+unit\s+id\s+name\s*$',
      ).hasMatch(lines[start + 1])) {
    return null;
  }
  final owners = <int, int>{};
  for (final line in lines.skip(start + 2)) {
    if (line.trim().isEmpty) continue;
    final fields = line.trim().split(RegExp(r'\s+'));
    if (fields.first != 'kctl' || fields.length < 19) return null;
    if (fields.last != 'com.apple.net.utun_control') continue;
    final unit = int.tryParse(fields[fields.length - 3]);
    final owner = _socketOwner.firstMatch(
      fields.take(fields.length - 3).join(' '),
    );
    if (unit == null ||
        unit <= 0 ||
        owners.containsKey(unit) ||
        owner == null ||
        !_connected(owner)) {
      return null;
    }
    owners[unit] = int.parse(owner[1]!);
  }
  final number = RegExp(r'^utun(\d+)$').firstMatch(device)?[1];
  if (number == null) return null;
  final pid = owners[int.parse(number) + 1];
  return pid != null && owners.values.where((p) => p == pid).length == 1
      ? pid
      : null;
}

// A partial public flow could hide the controller's second destination
// or a second user of the bypass. Never infer uniqueness by dropping it.
List<MacSocket> macSockets(String listing) {
  final sockets = <MacSocket>[];
  for (final line in listing.split('\n')) {
    final fields = line.trim().split(RegExp(r'\s+'));
    final tcp = fields.first == 'tcp4';
    if (!tcp && fields.first != 'udp4') {
      // Dual-stack listeners have wildcard peers. An IPv4 peer in an
      // unsupported layout could hide a competing transport.
      if ((fields.first == 'tcp46' || fields.first == 'udp46') &&
          fields.length > 4 &&
          _socketHost(fields[4]) != null) {
        throw const FormatException('Ambiguous dual-stack flow.');
      }
      continue;
    }
    if (fields.length < 5) throw const FormatException('Incomplete flow.');
    // Listeners, unconnected datagrams and completed TCP connections
    // commonly lack an attributable PID. None has an active remote flow.
    if (fields[4] == '*.*') continue;
    if (tcp &&
        fields.length > 5 &&
        const {
          'CLOSED',
          'TIME_WAIT',
          'CLOSE_WAIT',
          'LAST_ACK',
          'CLOSING',
          'FIN_WAIT_1',
          'FIN_WAIT_2',
          'SYN_SENT',
          'SYN_RECEIVED',
        }.contains(fields[5])) {
      continue;
    }
    final foreign = _socketHost(fields[4]);
    if (foreign == null) throw const FormatException('Invalid remote flow.');
    if (!isPublicIPv4(foreign)) continue;
    final local = _socketHost(fields[3]);
    final owner = _socketOwner.firstMatch(line.trimRight());
    if (local == null ||
        owner == null ||
        fields.length < (tcp ? 19 : 18) ||
        (tcp && fields[5] != 'ESTABLISHED')) {
      throw const FormatException('Incomplete public flow.');
    }
    sockets.add((
      local: local,
      foreign: foreign,
      connected: _connected(owner),
      pid: int.parse(owner[1]!),
    ));
  }
  return sockets;
}

String? _socketHost(String endpoint) {
  final dot = endpoint.lastIndexOf('.');
  if (dot <= 0) return null;
  final port = int.tryParse(endpoint.substring(dot + 1), radix: 10);
  if (port == null ||
      port < 1 ||
      port > 65535 ||
      port.toString() != endpoint.substring(dot + 1)) {
    return null;
  }
  final ip = InternetAddress.tryParse(endpoint.substring(0, dot));
  return ip != null && ip.type == InternetAddressType.IPv4 ? ip.address : null;
}

/// `ps -axo pid=,uid=` as pid → uid.
Map<int, int> macProcessUids(String listing) {
  final uids = <int, int>{};
  final row = RegExp(r'^\s*(\d+)\s+(\d+)\s*$');
  for (final line in listing.split('\n')) {
    if (line.trim().isEmpty) continue;
    final fields = row.firstMatch(line);
    if (fields == null) return {};
    final pid = int.parse(fields[1]!);
    if (uids.containsKey(pid)) return {};
    uids[pid] = int.parse(fields[2]!);
  }
  return uids;
}

/// What `netstat -anv`, `ps` and the kernel's lookup scoped to the VPN
/// (`route -n get -ifscope <vpn> <address>`) said, read for this check.
typedef MacEndpointEvidence = ({
  String sockets,
  String uids,
  String scopedLookup,
  String controls,
});

typedef MacVpnCommand = Future<String> Function(String, List<String>);

Future<MacEndpointEvidence> _macEvidence(
  String device,
  String address,
  MacVpnCommand run,
) async {
  try {
    final out = await Future.wait([
      run('/usr/sbin/netstat', ['-anv', '-p', 'tcp']),
      run('/usr/sbin/netstat', ['-anv', '-p', 'udp']),
      run('/bin/ps', ['-axo', 'pid=,uid=']),
      run('/sbin/route', ['-n', 'get', '-ifscope', device, address]),
      run('/usr/sbin/netstat', ['-anv', '-p', 'kctl']),
    ]);
    // A failed listing of one protocol must not make the other look like
    // the only public destination of the tunnel process.
    final header = RegExp(
      r'^Proto\s+Recv-Q\s+Send-Q\s+Local Address\s+Foreign Address\s+.*process:pid\s+state\s+options\s+',
      multiLine: true,
    );
    if (!header.hasMatch(out[0]) || !header.hasMatch(out[1])) {
      throw const FormatException('Missing socket columns.');
    }
    return (
      sockets: '${out[0]}\n${out[1]}',
      uids: out[2],
      scopedLookup: out[3],
      controls: out[4],
    );
  } catch (_) {
    throw _MacPathFailure(
      _unconfirmed(
        device,
        'one public address is routed around it and its connection '
        'could not be checked',
      ),
    );
  }
}

// Only locally constructed diagnostics may cross the inspection boundary.
class _MacPathFailure extends StateError {
  _MacPathFailure(super.message);
}

String _unconfirmed(String device, String detail) =>
    "A VPN is on ($device), but this Mac can't confirm it covers all public "
    'traffic: $detail. Nothing goes online until it can.';

/// Verifies that [device] carries every public IPv4 route and the DNS, for
/// unscoped traffic and for sockets bound to it, exactly as before, with one
/// possible exception: a single [macBypassRoutes] entry that current
/// [evidence] links to the process controlling this tunnel. Returns that
/// address ('' when there is none).
///
/// The exception needs all of: one such route only, its address is no DNS
/// server and has no other route, it goes through its interface's own
/// router, a connected socket from that interface's address to it owned by
/// the root process controlling only this tunnel, and the kernel's
/// lookup scoped to [device] keeping that address in [device], which is
/// where the engine's bound sockets go. Anything missing fails closed with a
/// reason that says the VPN is on but its coverage is unconfirmed.
String verifyMacPath({
  required String table,
  required String device,
  required List<String> dns,
  required Map<String, List<String>> addresses,
  required MacEndpointEvidence? evidence,
  required int ownPid,
}) {
  var verified = table;
  var endpoint = '';
  final bypass = macBypassRoutes(table, device);
  if (bypass.length > 1) {
    throw _MacPathFailure(
      _unconfirmed(device, 'more than one public address is routed around it'),
    );
  }
  if (bypass.length == 1) {
    final route = bypass.single;
    String? problem;
    try {
      problem = _endpointProblem(
        route,
        table,
        device,
        dns,
        addresses,
        evidence,
        ownPid,
      );
    } catch (_) {
      problem = 'its connection evidence could not be parsed';
    }
    if (problem != null) {
      throw _MacPathFailure(
        _unconfirmed(
          device,
          'one public address is routed around it and $problem',
        ),
      );
    }
    final rows = table.split('\n')..remove(route.row);
    verified = rows.join('\n');
    endpoint = route.address;
  }
  // The host's unscoped routes and this socket's scoped routes must
  // both satisfy the policy. Scoped /1s cannot mask an ordinary LAN default.
  verifyCoverage(macRoutes(verified, ''), device, dns);
  verifyCoverage(macRoutes(verified, device), device, dns);
  return endpoint;
}

String? _endpointProblem(
  MacBypassRoute route,
  String table,
  String device,
  List<String> dns,
  Map<String, List<String>> addresses,
  MacEndpointEvidence? evidence,
  int ownPid,
) {
  if (dns.contains(route.address)) return "it is the VPN's DNS server";
  final rows = [
    for (final row in table.split('\n'))
      if (row.trim().split(RegExp(r'\s+')) case final f when f.length >= 4) f,
  ];
  if (rows.where((f) => _hostDestination(f.first) == route.address).length !=
      1) {
    return 'it has more than one route';
  }
  final defaults = rows.where(
    (f) => f.first == 'default' && f[3] == route.iface,
  );
  if (defaults.length != 1 ||
      !RegExp(r'^UGS?c?I?g?$').hasMatch(defaults.single[2]) ||
      defaults.single[1] != route.gateway ||
      !_usableUnicast(route.gateway) ||
      route.gateway == route.address ||
      addresses.values.any(
        (ips) => ips.contains(route.gateway) || ips.contains(route.address),
      )) {
    return "it doesn't go through the uplink router";
  }
  if (evidence == null) return 'its connection was not checked';
  final uids = macProcessUids(evidence.uids);
  final sockets = macSockets(evidence.sockets);
  final toIt = sockets.where((s) => s.foreign == route.address).toList();
  if (toIt.isEmpty) return 'no connection to it was found';
  if (toIt.length != 1) return 'its destination has multiple flows';
  final flow = toIt.single;
  final sources = addresses.entries.where((e) => e.value.contains(flow.local));
  if (!_usableUnicast(flow.local) ||
      sources.length != 1 ||
      sources.single.key != route.iface) {
    return 'its connection does not uniquely identify the uplink';
  }
  if (!flow.connected) return 'its connection is no longer open';
  if (flow.pid == ownPid || uids[flow.pid] != 0) {
    return 'its connection does not belong to a system process';
  }
  final owner = _tunnelPid(evidence.controls, device);
  if (owner != flow.pid) {
    return 'its connection could not be linked to this tunnel';
  }
  if (sockets.any((s) => s.pid == owner && s.foreign != route.address)) {
    return 'the tunnel process has multiple public destinations';
  }
  if (!_usableScopedRoute(evidence.scopedLookup, route, device)) {
    return 'sockets bound to $device would not stay in it for that address';
  }
  return null;
}

bool _usableUnicast(String value) {
  final ip = InternetAddress.tryParse(value);
  return ip != null &&
      ip.type == InternetAddressType.IPv4 &&
      ip.address == value &&
      !ip.isLoopback &&
      !ip.isLinkLocal &&
      ip.rawAddress.first > 0 &&
      ip.rawAddress.first < 224;
}

// Read each named field at most once. A matching interface alone can
// accompany a reject, a blackhole, or a route for a different prefix.
bool _usableScopedRoute(String lookup, MacBypassRoute route, String device) {
  final fields = <String, String>{};
  for (final line in lookup.split('\n')) {
    final colon = line.indexOf(':');
    if (colon < 0) continue;
    final key = line.substring(0, colon).trim();
    if (fields.containsKey(key)) return false;
    fields[key] = line.substring(colon + 1).trim();
  }
  if (fields['route to'] != route.address || fields['interface'] != device) {
    return false;
  }
  final flags = RegExp(
    r'^<([A-Z_,]+)>$',
  ).firstMatch(fields['flags'] ?? '')?[1]?.split(',');
  const allowed = {
    'UP',
    'GATEWAY',
    'HOST',
    'DONE',
    'STATIC',
    'CLONING',
    'PRCLONING',
    'WASCLONED',
    'IFSCOPE',
    'IFREF',
    'GLOBAL',
  };
  if (flags == null ||
      !flags.contains('UP') ||
      !allowed.containsAll(flags) ||
      flags.toSet().length != flags.length) {
    return false;
  }
  final gateway = fields['gateway'];
  if (flags.contains('GATEWAY') != (gateway != null) ||
      gateway != null &&
          (!_usableUnicast(gateway) ||
              gateway == route.gateway ||
              gateway == route.address)) {
    return false;
  }
  final dest = fields['destination'];
  final mask = fields['mask'];
  if (flags.contains('HOST')) {
    return dest == route.address && (mask == null || mask == '255.255.255.255');
  }
  if (dest == 'default') return mask == 'default' || mask == '0.0.0.0';
  if (dest == null || mask == null) return false;
  final bits = ipv4Number(mask);
  final inverse = 0xffffffff ^ bits;
  return (inverse & (inverse + 1)) == 0 &&
      (ipv4Number(route.address) & bits) == ipv4Number(dest);
}

Future<VpnPath> inspectMacVpn({
  required MacVpnCommand run,
  required Future<List<NetworkInterface>> Function() interfaces,
}) async {
  late final List<String> values;
  late final List<NetworkInterface> ifaces;
  try {
    values = await Future.wait([
      run('/sbin/ifconfig', ['-a']),
      run('/usr/sbin/netstat', ['-rn', '-f', 'inet']),
      run('/usr/sbin/scutil', ['--dns']),
    ]);
    ifaces = await interfaces();
  } catch (_) {
    throw StateError('Could not read the Mac VPN network state.');
  }
  final candidates = <String, String>{};
  for (final block in values.first.split(RegExp(r'\n(?=\S)'))) {
    final header = RegExp(r'^(utun\d+): flags=\w+<([^>]+)>').firstMatch(block);
    final ip = RegExp(r'\n\s+inet (\S+) -->').firstMatch(block);
    if (header == null || ip == null) continue;
    final flags = header[2]!.split(',').toSet();
    if (flags.containsAll(['UP', 'RUNNING', 'POINTOPOINT'])) {
      candidates[header[1]!] = ip[1]!;
    }
  }
  String reason = 'No active IPv4 VPN interface.';
  for (final iface in ifaces.where((i) => candidates.containsKey(i.name))) {
    try {
      final dns = macDns(values[2], iface.name);
      final bypass = macBypassRoutes(values[1], iface.name);
      // Only unscoped resolvers are eligible for the helper. Even a
      // scoped resolver must not be the one address exempted here.
      if (bypass.length == 1 &&
          _nameServer
              .allMatches(values[2])
              .any((m) => m[1] == bypass.single.address)) {
        throw _MacPathFailure(
          _unconfirmed(iface.name, 'a DNS server is routed around the VPN'),
        );
      }
      final endpoint = verifyMacPath(
        table: values[1],
        device: iface.name,
        dns: dns,
        addresses: {
          for (final i in ifaces)
            i.name: [for (final a in i.addresses) a.address],
        },
        evidence: bypass.length == 1
            ? await _macEvidence(iface.name, bypass.single.address, run)
            : null,
        ownPid: pid,
      );
      return (
        name: iface.name,
        index: iface.index,
        address: candidates[iface.name]!,
        dns: macLookupDns(values[2]),
        verifiedDns: dns.join(','),
        endpoint: endpoint,
      );
    } on _MacPathFailure catch (e) {
      reason = e.message;
    } catch (_) {
      // A malformed row, resolver, PID or lookup can contain addresses
      // or command arguments. Discard it and still try the next tunnel.
      reason = _unconfirmed(
        iface.name,
        'routing, DNS or connection evidence could not be verified',
      );
    }
  }
  throw StateError(reason);
}

Future<VpnPath> inspectHostVpn() async {
  if (Platform.isMacOS) {
    return inspectMacVpn(
      run: _run,
      interfaces: () => NetworkInterface.list(type: InternetAddressType.IPv4),
    );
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
        // systemd-resolved asks a link's own servers through that link only,
        // and our helper asks IPv4 ones: a VPN's IPv6 server is no way out.
        dns = match == null ? [] : ipv4Servers(match[1]!);
      }
      verifyCoverage(routes, name, dns);
      return (
        name: name,
        index: link['ifindex'] as int,
        address: addrs.first['local'] as String,
        dns: dns.toSet().join(','),
        verifiedDns: dns.toSet().join(','),
        endpoint: '',
      );
    } on StateError catch (e) {
      reason = e.message;
    }
  }
  throw StateError(reason);
}

/// The IPv4 servers in one line of `resolvectl dns`; anything that is no
/// address stays in, for the coverage check to refuse.
List<String> ipv4Servers(String line) => [
  for (final s in line.trim().split(RegExp(r'\s+')))
    if (s.isNotEmpty &&
        InternetAddress.tryParse(s)?.type != InternetAddressType.IPv6)
      s,
];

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
            // iproute2's JSON name; its plain text says suppress_prefixlength.
            'suppress_prefixlen',
            'not',
            'fwmark',
            'fwmask',
          ].contains(k),
        ) ||
        rule['src'] != 'all') {
      throw StateError('Unsupported VPN routing policy.');
    }
    final table = rule['table'].toString();
    if (rule.containsKey('suppress_prefixlen')) {
      if (table != 'main' ||
          rule['suppress_prefixlen'] != 0 ||
          rule.containsKey('fwmark') ||
          rule.containsKey('not')) {
        throw StateError('Unsupported VPN route suppression.');
      }
      tables.add('main-specific');
    } else if (rule.containsKey('fwmark') ||
        rule.containsKey('not') ||
        rule.containsKey('fwmask')) {
      // iproute2 writes a negated rule as `"not": null`.
      if (!rule.containsKey('not') ||
          rule['not'] != null ||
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
