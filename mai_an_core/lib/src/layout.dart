import 'catalogue.dart';

/// Where your music lives (5.0 D.3): what one device keeps of the shared
/// library. Each device has its own, kept on the device (not synced).
///
/// The household choices in Settings come down to these: *Everywhere* is
/// [KeepMode.all] on every device; *On the server, and what I pick here* is
/// [KeepMode.all] on the server and [KeepMode.picked] elsewhere; *Each
/// device its own* is [KeepMode.own] everywhere (4.5's way, the default).
enum KeepMode {
  /// Only what is put on this device; nothing comes on its own.
  own,

  /// The songs marked "Keep on this device" come on their own.
  picked,

  /// Every song comes on its own.
  all;

  static KeepMode parse(Object? v) => switch (v) {
    'all' => all,
    'picked' => picked,
    _ => own,
  };
}

/// Up to [limit] songs this device should hold under [mode] but has no
/// file of, that another device does hold (so they can come): song uids,
/// oldest added first. [device] is this device's catalogue id; [keep] the
/// songs marked to keep here.
List<String> wantedHere(
  Catalogue cat, {
  required String device,
  required KeepMode mode,
  Set<String> keep = const {},
  int limit = 200,
}) {
  if (mode == KeepMode.own) return const [];
  if (mode == KeepMode.picked && keep.isEmpty) return const [];
  const here =
      'EXISTS (SELECT 1 FROM files f JOIN locations l ON l.id = f.location_id '
      'WHERE f.song_id = s.id AND COALESCE(l.device, l.uid) = ?)';
  const there =
      'EXISTS (SELECT 1 FROM files f JOIN locations l ON l.id = f.location_id '
      'WHERE f.song_id = s.id AND COALESCE(l.device, l.uid) != ?)';
  final out = <String>[];
  if (mode == KeepMode.all) {
    for (final r in cat.db.select(
      'SELECT s.uid FROM songs s WHERE NOT $here AND $there '
      'ORDER BY s.created, s.id LIMIT ?',
      [device, device, limit],
    )) {
      out.add(r['uid'] as String);
    }
    return out;
  }
  final uids = keep.toList();
  for (var i = 0; i < uids.length && out.length < limit; i += 500) {
    final part = uids.sublist(i, (i + 500).clamp(0, uids.length));
    for (final r in cat.db.select(
      'SELECT s.uid FROM songs s WHERE s.uid IN '
      '(${List.filled(part.length, '?').join(',')}) '
      'AND NOT $here AND $there ORDER BY s.created, s.id LIMIT ?',
      [...part, device, device, limit - out.length],
    )) {
      out.add(r['uid'] as String);
    }
  }
  return out;
}
