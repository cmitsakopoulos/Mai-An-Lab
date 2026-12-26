import 'dart:io';

/// IPv4 longest-prefix coverage, using the same public intervals as RouteCoverage.cs.
class HostRoute {
  HostRoute(String cidr, this.device, {this.metric = 0}) {
    final parts = cidr.split('/');
    if (parts.length > 2) throw FormatException('Invalid route $cidr');
    prefix = parts.length == 2 ? int.parse(parts.last) : 32;
    if (prefix < 0 || prefix > 32) throw FormatException('Invalid route $cidr');
    final size = 1 << (32 - prefix);
    start = ipv4Number(parts.first) ~/ size * size;
    end = start + size;
  }

  final String device;
  final int metric;
  late final int prefix, start, end;

  bool contains(int n) => n >= start && n < end;
}

int ipv4Number(String ip) {
  final addr = InternetAddress.tryParse(ip);
  if (addr == null || addr.type != InternetAddressType.IPv4) {
    throw FormatException('Expected IPv4 address: $ip');
  }
  return addr.rawAddress.fold(0, (a, b) => (a << 8) + b);
}

final _nonPublic = [
  '0.0.0.0/8',
  '10.0.0.0/8',
  '100.64.0.0/10',
  '127.0.0.0/8',
  '169.254.0.0/16',
  '172.16.0.0/12',
  '192.0.0.0/24',
  '192.168.0.0/16',
  '198.18.0.0/15',
  '224.0.0.0/3',
].map((net) => HostRoute(net, '')).toList();

bool _covered(int n, List<HostRoute> routes, String device) {
  HostRoute? best;
  bool safe = false;
  for (final r in routes) {
    if (!r.contains(n)) continue;
    if (best == null ||
        r.prefix > best.prefix ||
        (r.prefix == best.prefix && r.metric < best.metric)) {
      best = r;
      safe = r.device == device;
    } else if (r.prefix == best.prefix && r.metric == best.metric) {
      safe &= r.device == device;
    }
  }
  return safe;
}

void verifyCoverage(List<HostRoute> routes, String device, List<String> dns) {
  final edges = {
    0,
    for (final r in [...routes, ..._nonPublic]) ...[r.start, r.end],
  };
  for (final n in edges) {
    if (n == 1 << 32 || _nonPublic.any((r) => r.contains(n))) continue;
    if (!_covered(n, routes, device)) {
      final ip = [24, 16, 8, 0].map((shift) => (n >> shift) & 255).join('.');
      throw StateError('The VPN does not cover public address $ip.');
    }
  }
  if (dns.isEmpty) throw StateError('The VPN has no IPv4 DNS server.');
  for (final ip in dns) {
    final addr = InternetAddress(ip);
    if (addr.type != InternetAddressType.IPv4 ||
        addr.isLoopback ||
        addr.isMulticast ||
        addr.isLinkLocal ||
        addr.address == '0.0.0.0' ||
        !_covered(ipv4Number(ip), routes, device)) {
      throw StateError('DNS server $ip is outside the verified VPN.');
    }
  }
}

/// Not in any of the non-public ranges the coverage check skips.
bool isPublicIPv4(String ip) {
  final n = ipv4Number(ip);
  return !_nonPublic.any((r) => r.contains(n));
}
