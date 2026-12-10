/// What a device is in the household (5.0 D2.1).
///
/// A computer is set to one of two roles: a *Companion* is a full player,
/// like a bigger phone; *the server* keeps music, sends it and does work
/// for the others, but nothing ever plays on it. A phone is always a
/// player. The role travels with a device's entry in the household (the
/// ping, the beacon, pairing, `/api/v1/network`), so every device knows
/// where songs may play.
enum DeviceRole {
  phone,
  companion,
  server;

  /// [v] as sent on the wire; anything unknown (an older computer sends
  /// nothing) is [fallback], a Companion by default: before 5.0 every
  /// computer played.
  static DeviceRole parse(Object? v, {DeviceRole fallback = companion}) =>
      switch (v) {
        'phone' => phone,
        'companion' => companion,
        'server' => server,
        _ => fallback,
      };

  /// Whether songs may play on it: never on a server.
  bool get plays => this != server;

  /// The word the screens use.
  String get label => switch (this) {
    phone => 'Phone',
    companion => 'Companion',
    server => 'Server',
  };
}
