/// The phone ↔ Mac link protocol: one whole number both sides agree on.
///
/// The app version (3.0.0, 3.1.0, …) says what was released; this number
/// says what the two programs can say to each other. Bump [kLinkProtocol]
/// when a change to the endpoints or the live link would confuse the other
/// side's older build, and raise [kMinMacLink] when this app can no longer
/// work with an older Mac at all. The Mac has the mirror pair
/// (`linkProtocol`, `minPhoneLink` in mai_an_mac/src/server.dart).
///
/// Builds before this check (3.0.0) send nothing and count as protocol 1.
///
/// On a mismatch the two stay paired and keep pinging, so the Mac can still
/// offer the phone update, but nothing else is exchanged until one of them
/// is updated. See docs/RELEASING.md.
library;

/// What this app speaks (2: RPC on the live link; 3: the library sync, 4.5).
const kLinkProtocol = 3;

/// The oldest Mac Companion protocol this app still works with (3: before it,
/// the Mac copied the library with snapshots, and 4.5 no longer does).
const kMinMacLink = 3;

/// Requests that work across any mismatch: finding and pairing with the Mac,
/// and the update path that fixes the mismatch.
const kLinkAlwaysOpen = {
  '/api/v1/ping',
  '/api/v1/pair',
  '/api/v1/app/apk',
  '/api/v1/app/engine.apk',
  '/api/v1/app/status',
  '/api/v1/report',
};

/// Why this phone and the Mac that sent [ping] can't work together, or null
/// when they can. A missing field is protocol 1 (a 3.0.0 Mac).
String? linkMismatch(Map<String, Object?> ping) {
  final mac = _int(ping['link']) ?? 1;
  final minPhone = _int(ping['min_phone_link']) ?? 1;
  if (mac < kMinMacLink) {
    final v = ping['companion_version'];
    return 'The Mai An Companion${v is String && v.isNotEmpty ? ' ($v)' : ''} '
        'is too old for this app. Update it on the computer';
  }
  if (kLinkProtocol < minPhone) {
    return 'This app is too old for the Mai An Companion. '
        'Install the update the computer offers';
  }
  return null;
}

int? _int(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}');

/// A request refused because the phone and the Mac need [linkMismatch]
/// fixed first.
class CompanionLinkMismatch implements Exception {
  const CompanionLinkMismatch(this.message);
  final String message;
  @override
  String toString() => message;
}
