import 'package:mai_an_core/catalogue.dart' show DeviceRole;

/// A new server's two questions (H2), as it asks them (`GET /api/v1/setup`):
/// how it syncs, and which disk its music goes on. Nobody sits at a server,
/// so the phone that was paired with it answers.
class ServerSetup {
  const ServerSetup({
    required this.name,
    required this.due,
    this.places = const [],
  });

  factory ServerSetup.fromJson(Map<String, Object?> j) => ServerSetup(
    name: '${j['name'] ?? 'the server'}',
    due: j['due'] == true,
    places: [
      if (j['places'] case final List<Object?> l)
        for (final p in l)
          if (p is Map) ServerPlace.fromJson(p.cast()),
    ],
  );

  final String name;

  /// Not answered yet, here or on its page.
  final bool due;
  final List<ServerPlace> places;
}

/// A folder the server's music can go in.
class ServerPlace {
  const ServerPlace({
    required this.path,
    required this.name,
    this.free,
    this.total,
    this.writable = true,
    this.now = false,
  });

  factory ServerPlace.fromJson(Map<String, Object?> j) => ServerPlace(
    path: '${j['path'] ?? ''}',
    name: '${j['name'] ?? ''}',
    free: (j['free'] as num?)?.toInt(),
    total: (j['total'] as num?)?.toInt(),
    writable: j['writable'] != false,
    now: j['now'] == true,
  );

  final String path, name;
  final int? free, total;

  /// Whether Mai An may save there; [now], where it saves until told.
  final bool writable, now;
}

/// A computer heard on this network that this phone isn't paired with.
class NearbyComputer {
  const NearbyComputer({
    required this.name,
    required this.host,
    required this.port,
    this.os,
    this.role = DeviceRole.companion,
    this.isNew = false,
  });

  final String name, host;
  final int port;
  final String? os;
  final DeviceRole role;

  /// A server nobody has set up yet.
  final bool isNew;

  String get what => role == DeviceRole.server
      ? (isNew ? 'New server' : 'Server')
      : (os ?? 'Computer');
}
