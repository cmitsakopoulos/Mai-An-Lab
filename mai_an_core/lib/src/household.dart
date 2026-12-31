import 'dart:convert';
import 'dart:math';

import 'package:sqlite3/sqlite3.dart';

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

  /// It can be picked to do it ([pickFacts]): it knows what that is.
  static const factsAble = 'facts-able';

  /// It lets in a device another one of the household was paired with (5.3
  /// H2, `Introductions`), without its own PIN. Computers only.
  static const joins = 'joins';

  /// It lets the household's computers in over the remote link (5.3): said by
  /// the server, whose [DeviceRecord.remote] is the key to dial.
  static const links = 'links';

  /// `link:<key>`: the public key a computer dials with. Here and not in a
  /// column of its own, so that every version passes it on.
  static const linkAs = 'link:';

  /// `relay:<url>`: the server's own relay, when it doesn't use n0's.
  static const relayAt = 'relay:';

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

  /// Whether another computer may reach it over the remote link.
  bool get takesLinks => remote != null && can.contains(DeviceCan.links);

  /// The public key it dials the server with, and the server's own relay.
  String? get linkKey => _after(DeviceCan.linkAs);
  String? get relay => _after(DeviceCan.relayAt);

  String? _after(String word) {
    for (final c in can) {
      if (c.startsWith(word) && c.length > word.length) {
        return c.substring(word.length);
      }
    }
    return null;
  }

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
  final old = cat.db.select('SELECT * FROM devices WHERE uid = ?', [uid]);
  final said = old.isEmpty ? const <String>{} : _canOf(old.first['can']);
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
        // Said elsewhere: [pickFacts], and by a phone [sayFacts].
        for (final c in said)
          if (c.startsWith(_factsBy) || can == null && _factsWords.contains(c))
            c,
      }.toList()..sort(),
    ),
    'keep_format': ?formatWire,
  };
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

// ── Who fills in what songs lack (5.3) ──

/// In a device's own record: "somebody said here, at this time (ms), that this
/// device does it" (`facts-by:<ms>:<uid>`, no uid: whichever fits). The newest
/// of all records holds, so it can be said on any device, with any other away.
const _factsBy = 'facts-by:';
const _factsWords = {DeviceCan.facts, DeviceCan.factsOff, DeviceCan.factsAble};

Set<String> _canOf(Object? json) => DeviceRecord._strings(json).toSet();

/// The device picked to look songs up for the household and when (ms) that was
/// said. No uid: nobody was picked, or a device that is gone since.
({String? uid, int at}) factsPick(Database db) {
  final uids = <String>{};
  String? uid;
  var at = 0;
  for (final r in db.select('SELECT uid, can FROM devices ORDER BY uid')) {
    uids.add('${r['uid']}');
    for (final c in _canOf(r['can'])) {
      if (!c.startsWith(_factsBy)) continue;
      final rest = c.substring(_factsBy.length), i = rest.indexOf(':');
      final t = i < 0 ? null : int.tryParse(rest.substring(0, i));
      if (t == null || t <= at) continue;
      at = t;
      uid = rest.substring(i + 1);
    }
  }
  return (uid: uids.contains(uid) ? uid : null, at: at);
}

/// Says on [self] that [uid] looks songs up for the household from now on;
/// null leaves it to whichever fits (`fillsInstead`).
bool pickFacts(
  Catalogue cat, {
  required String self,
  String? uid,
  DateTime? now,
}) {
  final was = factsPick(cat.db);
  if (was.uid == uid) return false;
  // After what was said before, also where another device's clock is ahead.
  final t = max((now ?? DateTime.now()).millisecondsSinceEpoch, was.at + 1);
  return _sayCan(
    cat,
    self,
    drop: (c) => c.startsWith(_factsBy),
    add: {'$_factsBy$t:${uid ?? ''}'},
  );
}

/// What a phone's record says of it: that it can be picked, and, when it was,
/// whether it is switched [on] there. (A computer says so in [sayWhoIAm].)
bool sayFacts(Catalogue cat, {required String self, required bool on}) =>
    _sayCan(
      cat,
      self,
      drop: _factsWords.contains,
      add: {
        DeviceCan.factsAble,
        if (factsPick(cat.db).uid == self)
          on ? DeviceCan.facts : DeviceCan.factsOff,
      },
    );

bool _sayCan(
  Catalogue cat,
  String uid, {
  required bool Function(String c) drop,
  required Set<String> add,
}) {
  final r = cat.db.select('SELECT can FROM devices WHERE uid = ?', [uid]);
  if (r.isEmpty) return false;
  final old = _canOf(r.first['can']);
  final now = {...old.where((c) => !drop(c)), ...add};
  if (now.length == old.length && now.containsAll(old)) return false;
  cat.db.execute('UPDATE devices SET can = ? WHERE uid = ?', [
    jsonEncode(now.toList()..sort()),
    uid,
  ]);
  return true;
}

/// Who may be picked, by name, [self] first, and who is (`pick`, null:
/// whichever fits), as the page and the phone show it.
Map<String, Object?> factsWho(Database db, {required String self}) {
  final pick = factsPick(db);
  final all = [
    for (final r in db.select('SELECT * FROM devices ORDER BY name, uid'))
      DeviceRecord.fromRow(r),
  ];
  return {
    'self': self,
    'pick': pick.uid,
    'at': pick.at,
    'devices': [
      for (final d in [
        ...all.where((d) => d.uid == self),
        ...all.where((d) => d.uid != self),
      ])
        if (d.can.contains(DeviceCan.factsAble) || d.uid == pick.uid)
          {'uid': d.uid, 'name': d.name, 'phone': d.role == DeviceRole.phone},
    ],
  };
}
