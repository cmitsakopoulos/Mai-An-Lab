import 'dart:io';

import 'os/os.dart';

export 'os/os.dart' show Iface, normalizeMac;

/// The slash-24 broadcast address of [ip], or null for loopback/unspecified.
String? slash24Broadcast(String ip) {
  final p = ip.split('.');
  if (p.length == 4 && p[0] != '127' && p[0] != '0') {
    return '${p[0]}.${p[1]}.${p[2]}.255';
  }
  return null;
}

/// The default route's interface and gateway. On a phone's hotspot the
/// gateway IS the phone.
Future<({String? iface, String? gateway})> defaultRoute() =>
    HostOs.current.defaultRoute();

DateTime _gwCacheAt = DateTime.fromMillisecondsSinceEpoch(0);
String? _gwCache;

/// The default gateway's normalised MAC address, cached for 10 s. Null when
/// offline, on a point-to-point tunnel, or when the OS has no ARP entry.
Future<String?> gatewayMac({bool fresh = false}) async {
  if (!fresh && DateTime.now().difference(_gwCacheAt).inSeconds < 10) {
    return _gwCache;
  }
  final route = await defaultRoute();
  final gw = route.gateway;
  final mac =
      gw == null ||
          gw.isEmpty ||
          (route.iface != null && isVpnName(route.iface!))
      ? null
      : await HostOs.current.gatewayMac(gw);
  _gwCache = mac;
  _gwCacheAt = DateTime.now();
  return mac;
}

DateTime _cacheAt = DateTime.fromMillisecondsSinceEpoch(0);
List<Iface> _cache = const [];

/// This computer's IPv4 interfaces, the default-route one first, as the OS
/// layer reads them (with the real netmask and broadcast); else dart:io's
/// list with an assumed /24. Cached for 10 s.
Future<List<Iface>> localInterfaces({bool fresh = false}) async {
  if (!fresh && DateTime.now().difference(_cacheAt).inSeconds < 10) {
    return _cache;
  }
  final out = <Iface>[...?await HostOs.current.interfaces()];
  if (out.isEmpty) {
    try {
      for (final i in await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      )) {
        for (final a in i.addresses) {
          if (a.isLoopback || a.address.startsWith('169.254.')) continue;
          out.add(
            Iface(
              i.name,
              a.address,
              24,
              slash24Broadcast(a.address),
              isVpnName(i.name),
            ),
          );
        }
      }
    } catch (_) {}
  }
  final route = await defaultRoute();
  out.sort((a, b) {
    int rank(Iface i) => (i.name == route.iface ? 0 : 1) + (i.vpn ? 2 : 0);
    return rank(a).compareTo(rank(b));
  });
  _cache = out;
  _cacheAt = DateTime.now();
  return out;
}

/// The address a phone on the same network should use: the default-route
/// address unless that is a tunnel.
Future<String> lanIp() async {
  for (final i in await localInterfaces()) {
    if (!i.vpn) return i.ip;
  }
  return '127.0.0.1';
}
