import 'dart:convert';

import 'catalogue.dart';
import 'formats.dart';
import 'roles.dart';
import 'song_match/art.dart' show coversChecked;

/// What a device can do for the others (5.0 D2.2).
abstract final class DeviceCan {
  /// Songs play on it (never on a server).
  static const play = 'play';

  /// It sends its files to the others (to keep, or to stream).
  static const send = 'send';

  /// It downloads from the music services for the household (stage E).
  static const download = 'download';

  /// It analyses songs for the household (DSP).
  static const analyse = 'analyse';

  /// It finds out and fills in what songs lack, for the household (5.3).
  /// Said only while that is switched on.
  static const facts = 'facts';

  /// The same, switched off there: the household doesn't want it, so its
  /// phones don't start doing it instead.
  static const factsOff = 'facts-off';

  /// The covers its music files have are in the library (5.3): what is still
  /// missing may be looked up online. [sayWhoIAm] says it by itself.
  static const covers = 'covers';
}

/// One device of the household as it says it is (5.0 D2.2): kept in the
/// catalogue's `devices` table, so every device holds every record and
/// passes it on at each sync. A device writes only its own. Keys are never
/// here: they stay in each device's settings.
class DeviceRecord {
  const DeviceRecord({
    required this.uid,
    required this.name,
    required this.kind,
    required this.role,
    this.addrs = const [],
    this.remote,
    this.seen,
    this.can = const {},
    this.keepFormat = FormatProfile.original,
  });

  factory DeviceRecord.fromRow(Map<String, Object?> r) {
    final kind = '${r['kind'] ?? ''}';
    return DeviceRecord(
      uid: '${r['uid']}',
      name: '${r['name'] ?? ''}',
      kind: kind,
      role: kind == 'phone'
          ? DeviceRole.phone
          : DeviceRole.parse(r['role'], fallback: DeviceRole.companion),
      addrs: _strings(r['addrs']),
      remote: r['remote'] is String && (r['remote'] as String).isNotEmpty
          ? r['remote'] as String
          : null,
      seen: r['seen'] is num
          ? DateTime.fromMillisecondsSinceEpoch(
              ((r['seen'] as num) * 1000).round(),
            )
          : null,
      can: _strings(r['can']).toSet(),
      keepFormat: parseDeviceKeepFormat(r['keep_format']),
    );
  }

  factory DeviceRecord.fromJson(Map<String, Object?> j) =>
      DeviceRecord.fromRow({
        ...j,
        'addrs': j['addrs'] is List ? jsonEncode(j['addrs']) : j['addrs'],
        'can': j['can'] is List ? jsonEncode(j['can']) : j['can'],
        'seen': j['seen'] is num ? (j['seen'] as num) / 1000 : null,
      });

  /// Its catalogue id.
  final String uid;
  final String name;

  /// `phone`, or `mac` for a computer (the 4.5 word).
  final String kind;
  final DeviceRole role;

  /// Where it was last reached on its own network: `host:port`.
  final List<String> addrs;

  /// Its remote-link id, when it has one.
  final String? remote;

  /// When it last said this.
  final DateTime? seen;
  final Set<String> can;

  /// What format this device keeps its music files in (5.2 C7).
  /// Defaults to [FormatProfile.original] for existing installations.
  final FormatProfile keepFormat;

  bool get isPhone => role == DeviceRole.phone;
  bool get plays => role.plays && can.contains(DeviceCan.play);

  Map<String, Object?> toJson() => {
    'uid': uid,
    'name': name,
    'kind': kind,
    'role': role.name,
    'addrs': addrs,
    'remote': ?remote,
    'seen': seen?.millisecondsSinceEpoch,
    'can': can.toList()..sort(),
    'keep_format': keepFormat.wire,
  };

  static List<String> _strings(Object? v) {
    if (v is String && v.isNotEmpty) {
      try {
        v = jsonDecode(v);
      } catch (_) {
        return const [];
      }
    }
    return v is List
        ? [
            for (final e in v)
              if (e is String) e,
          ]
        : const [];
  }
}

/// What a device of [role] can do: the default for its record.
Set<String> canFor(DeviceRole role) => switch (role) {
  DeviceRole.phone => {DeviceCan.play, DeviceCan.send},
  DeviceRole.companion => {DeviceCan.play, DeviceCan.send, DeviceCan.analyse},
  DeviceRole.server => {DeviceCan.send, DeviceCan.analyse},
};

/// Every device of the household, as the catalogue knows them, by name.
List<DeviceRecord> householdDevices(Catalogue cat) => [
  for (final r in cat.db.select('SELECT * FROM devices ORDER BY name, uid'))
    DeviceRecord.fromRow(r),
];

/// The record of [uid], if the catalogue has one.
DeviceRecord? deviceRecord(Catalogue cat, String uid) {
  final r = cat.db.select('SELECT * FROM devices WHERE uid = ?', [uid]);
  return r.isEmpty ? null : DeviceRecord.fromRow(r.first);
}

/// Effective per-device storage format for [deviceUid] (5.2 C7).
/// Returns [FormatProfile.original] when the device is unknown or has not
/// selected a format.
FormatProfile keepFormatFor(Catalogue cat, String deviceUid) =>
    deviceRecord(cat, deviceUid)?.keepFormat ?? FormatProfile.defaultDevice;

/// Updates this device's own `keep_format` preference in the catalogue
/// (5.2 C7). Logs a sync change only when the effective choice changed.
/// Returns true if the row was updated.
bool setDeviceKeepFormat(
  Catalogue cat, {
  required String uid,
  required FormatProfile format,
  DateTime? now,
}) {
  final wire = parseDeviceKeepFormat(format).wire;
  final old = cat.db.select('SELECT keep_format FROM devices WHERE uid = ?', [
    uid,
  ]);
  if (old.isEmpty) return false;
  final existing = old.first['keep_format'];
  if (existing == wire ||
      (existing == null && wire == FormatProfile.defaultDevice.wire)) {
    return false;
  }
  final t = (now ?? DateTime.now()).millisecondsSinceEpoch / 1000;
  cat.db.execute('UPDATE devices SET keep_format = ?, seen = ? WHERE uid = ?', [
    wire,
    t,
    uid,
  ]);
  return true;
}

/// Writes this device's own record ([uid] must be this catalogue's device):
/// only what changed, so a record that says the same thing logs nothing.
/// `seen` is refreshed when anything else changed, or when it is older
/// than [refresh]. When [keepFormat] is omitted (`null`), an existing saved
/// `keep_format` is preserved untouched. Returns whether anything was written
/// (and so syncs).
bool sayWhoIAm(
  Catalogue cat, {
  required String uid,
  required String name,
  required String kind,
  required DeviceRole role,
  List<String> addrs = const [],
  String? remote,
  Set<String>? can,
  FormatProfile? keepFormat,
  DateTime? now,
  Duration refresh = const Duration(hours: 1),
}) {
  final t = (now ?? DateTime.now()).millisecondsSinceEpoch / 1000;
  final formatWire = keepFormat == null
      ? null
      : parseDeviceKeepFormat(keepFormat).wire;
  final want = <String, Object?>{
    'name': name,
    'kind': kind,
    'role': role.name,
    'addrs': jsonEncode(addrs),
    'remote': remote,
    'can': jsonEncode(
      {
        ...(can ?? canFor(role)),
        if (coversChecked(cat.db)) DeviceCan.covers,
      }.toList()..sort(),
    ),
    'keep_format': ?formatWire,
  };
  final old = cat.db.select('SELECT * FROM devices WHERE uid = ?', [uid]);
  if (old.isEmpty) {
    cat.db.execute(
      'INSERT INTO devices (uid, name, kind, created, role, addrs, remote, '
      'seen, can, keep_format) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        uid,
        name,
        kind,
        t,
        want['role'],
        want['addrs'],
        remote,
        t,
        want['can'],
        formatWire,
      ],
    );
    return true;
  }
  final o = old.first;
  final diff = [
    for (final e in want.entries)
      if (o[e.key] != e.value) e.key,
  ];
  final seen = o['seen'];
  final stale = seen is! num || t - seen >= refresh.inMilliseconds / 1000;
  if (diff.isEmpty && !stale) return false;
  cat.db.execute(
    'UPDATE devices SET ${[for (final k in diff) '$k = ?', 'seen = ?'].join(', ')} '
    'WHERE uid = ?',
    [for (final k in diff) want[k], t, uid],
  );
  return true;
}
