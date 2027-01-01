/// The settings that are the person's and not a device's (5.3): chosen on
/// any phone or Companion, the same on every one.
///
/// Each is a cell in the catalogue's sync log (entity `household_setting`),
/// so it travels with every sync round and the newest choice wins, as the
/// household's logins do. A device that doesn't know the entity passes it on
/// and does nothing with it. What depends on the device (what it keeps, how
/// it streams, vibration, light or dark) is not here.
///
/// A device may keep a choice of its own beside the household's
/// ([DeviceChoices]); [settingsAcross] says who uses what, for the devices'
/// icons beside a setting.
library;

import 'formats.dart' show FormatProfile;

import 'src/catalogue.dart';
import 'src/friends/cells.dart';
import 'src/household.dart' show DeviceRecord, householdDevices;
import 'src/roles.dart' show DeviceRole;

/// One shared setting: what it is when nobody chose, and what it may be.
enum SharedSetting {
  /// The accent colour, `#RRGGBB`.
  accent('accent', '#FFD60A'),

  /// How the library's songs are sorted at first.
  librarySort('library_sort', 'date', {'date', 'artist', 'album', 'track'}),

  /// The quality a download asks for; `''` asks every time.
  defaultQuality('default_quality', '', {'', 'mp3', 'cd', 'hires'}),

  /// What a smaller copy is, for downloads and streaming, where nobody
  /// picks another: the wire of one of [FormatProfile.smallerFormats].
  smallerFormat('smaller_format', 'opus_192k', {
    ...['opus_160k', 'opus_192k', 'opus_256k'],
    ...['aac_192k', 'aac_256k', 'aac_320k'],
    ...['mp3_192k', 'mp3_256k', 'mp3_320k'],
  }),

  /// Whether the app's colours lean towards the accent.
  colorStyle('color_style', 'multi', {'harmonised', 'multi'}, true),

  /// The Library's pages that are shown, in this order; a computer has room
  /// for all of them.
  libraryViews('library_views', 'tracks,artists,genres,playlists', {
    ...['tracks', 'albums', 'artists', 'genres', 'playlists'],
  }, true),

  /// What Search shows before anything is typed.
  searchLanding(
    'search_landing',
    'most_listened,top_artists,top_genres,library_stats',
    {
      ...['new_releases', 'most_listened', 'top_artists', 'top_genres'],
      'library_stats',
    },
    true,
  ),

  /// Jarvis: whether it is on, its Gemini model, and what it is told.
  jarvis('jarvis', 'on', {'on', 'off'}, true),
  jarvisModel('jarvis_model', '', null, true),
  jarvisInstructions('jarvis_instructions', '', null, true);

  const SharedSetting(
    this.key,
    this.initial, [
    this.choices,
    this.phonesOnly = false,
  ]);

  final String key, initial;
  final Set<String>? choices;

  /// Computers have nothing it would change.
  final bool phonesOnly;

  /// Several of [choices] at once, separated by commas.
  bool get several => this == libraryViews || this == searchLanding;

  static SharedSetting? of(Object? key) =>
      values.where((s) => s.key == key).firstOrNull;

  static final _hex = RegExp(r'^#[0-9A-F]{6}$');

  /// [v] as it is kept, or null when it isn't one of the choices.
  String? parse(Object? v) {
    if (v is! String) return null;
    if (this == jarvisModel || this == jarvisInstructions) {
      final text = v.trim();
      return text.length > 8000 ? null : text;
    }
    final c = choices;
    if (several) {
      final on = {
        for (final x in v.split(','))
          if (x.trim().isNotEmpty) x.trim(),
      };
      // One this version doesn't know: left as it is, not cut short.
      if (!on.every(c!.contains)) return null;
      return c.where(on.contains).join(',');
    }
    if (c != null) return c.contains(v) ? v : null;
    final up = v.trim().toUpperCase();
    return _hex.hasMatch(up) ? up : null;
  }
}

/// The accent colours offered, on the phone and on the Companion.
const kAccentChoices = [
  ('Red', '#FF453A'),
  ('Coral', '#FF7A59'),
  ('Orange', '#FF9F0A'),
  ('Yellow', '#FFD60A'),
  ('Lime', '#B4E33D'),
  ('Green', '#30D158'),
  ('Emerald', '#25E89B'),
  ('Teal', '#2EC4B6'),
  ('Mint', '#63E6E2'),
  ('Cyan', '#64D2FF'),
  ('Blue', '#0A84FF'),
  ('Periwinkle', '#8E9BFF'),
  ('Indigo', '#5E5CE6'),
  ('Purple', '#BF5AF2'),
  ('Lavender', '#D0BCFF'),
  ('Orchid', '#E07BE0'),
  ('Pink', '#FF375F'),
  ('Rose', '#FF8FB1'),
  ('Sand', '#E3CBA5'),
  ('Silver', '#C7C7CC'),
];

/// The shared settings as this device's catalogue has them.
class SharedSettings {
  SharedSettings(Catalogue catalogue) : _cells = FriendCells(catalogue);

  static const entity = 'household_setting';

  final FriendCells _cells;

  /// What the household chose, or null while nobody has (or a newer version
  /// chose something this one doesn't know).
  String? read(SharedSetting s) => s.parse(_cells.read(entity, s.key)?['v']);

  /// When it was last chosen, on any device. Null: never.
  String? clockOf(SharedSetting s) => _cells.clockOf(entity, s.key);

  /// Chooses [value] for the household. False when it is that already.
  bool write(SharedSetting s, String value) {
    final v = s.parse(value);
    if (v == null) throw FormatException('Not a ${s.key}', value);
    return _cells.write(entity, s.key, {'v': v});
  }
}

/// What one device uses where that is its own (5.3): a [SharedSetting] it
/// keeps for itself, or one of the [deviceKeys]. In the sync log as the
/// shared ones are, so the others can show it. A device writes only its own.
class DeviceChoices {
  DeviceChoices(Catalogue catalogue) : _cells = FriendCells(catalogue);

  static const entity = 'device_setting';

  /// Settings every device has for itself: how it keeps songs (from its
  /// record), and how it streams on Wi-Fi and on a metered network.
  static const keep = 'keep_quality',
      wifi = 'stream_wifi',
      metered = 'stream_metered';
  static const deviceKeys = {keep, wifi, metered};

  final FriendCells _cells;

  String get me => _cells.deviceUid;

  /// What this device keeps for itself, or null where it goes with the
  /// household.
  String? own(SharedSetting s) =>
      s.parse(_cells.read(entity, '$me/${s.key}')?['v']);

  bool isOwn(SharedSetting s) => _cells.read(entity, '$me/${s.key}') != null;

  /// Keeps [value] here alone; null goes back to the household's.
  bool keepOwn(SharedSetting s, String? value) {
    final v = value == null ? null : s.parse(value);
    if (value != null && v == null) throw FormatException('Not a ${s.key}');
    return _cells.write(entity, '$me/${s.key}', v == null ? null : {'v': v});
  }

  /// Tells the others what this device uses for one of [deviceKeys].
  bool tell(String key, String? value) => !deviceKeys.contains(key)
      ? throw ArgumentError(key)
      : _cells.write(entity, '$me/$key', value == null ? null : {'v': value});

  /// By device, then by key.
  Map<String, Map<String, String>> all() {
    final out = <String, Map<String, String>>{};
    for (final e in _cells.all(entity).entries) {
      final cut = e.key.lastIndexOf('/');
      if (cut < 1 || e.value['v'] is! String) continue;
      (out[e.key.substring(0, cut)] ??= {})[e.key.substring(cut + 1)] =
          e.value['v']! as String;
    }
    return out;
  }
}

/// The icons a device can have, on the phone and on the Companion. The first
/// three are what a device has when nobody picked one.
const kDeviceIcons = [
  ('phone', 'Phone'),
  ('computer', 'Computer'),
  ('server', 'Server'),
  ('laptop', 'Laptop'),
  ('tablet', 'Tablet'),
  ('tv', 'TV'),
  ('speaker', 'Speaker'),
  ('headphones', 'Headphones'),
  ('car', 'Car'),
  ('home', 'Home'),
  ('work', 'Work'),
  ('star', 'Star'),
  ('heart', 'Heart'),
  ('bolt', 'Bolt'),
  ('moon', 'Moon'),
  ('music', 'Music'),
];

/// The icon picked for a device, on any of them, for all of them.
class DeviceIcons {
  DeviceIcons(Catalogue catalogue) : _cells = FriendCells(catalogue);

  static const entity = 'device_icon';

  final FriendCells _cells;

  static bool knows(Object? icon) => kDeviceIcons.any((i) => i.$1 == icon);

  static String usual(DeviceRecord d) => d.isPhone
      ? 'phone'
      : d.role == DeviceRole.server
      ? 'server'
      : 'computer';

  String of(DeviceRecord d) {
    final v = _cells.read(entity, d.uid)?['v'];
    return knows(v) ? v! as String : usual(d);
  }

  /// Null: back to the usual one.
  bool pick(String uid, String? icon) {
    if (icon != null && !knows(icon)) throw FormatException('No icon', icon);
    return _cells.write(entity, uid, icon == null ? null : {'v': icon});
  }
}

/// One device and what it uses, for the icons beside a setting.
class DeviceStand {
  const DeviceStand({
    required this.uid,
    required this.name,
    required this.icon,
    required this.phone,
    this.own = const {},
  });

  factory DeviceStand.fromJson(Map<String, Object?> j) => DeviceStand(
    uid: '${j['uid']}',
    name: '${j['name']}',
    icon: '${j['icon']}',
    phone: j['phone'] == true,
    own: (j['own']! as Map).cast<String, String>(),
  );

  final String uid, name, icon;
  final bool phone;

  /// What it keeps for itself, by key.
  final Map<String, String> own;

  Map<String, Object?> toJson() => {
    'uid': uid,
    'name': name,
    'icon': icon,
    'phone': phone,
    'own': own,
  };
}

/// Who uses what in the household. Crosses isolates and goes to the page as
/// JSON.
class SettingsAcross {
  const SettingsAcross({
    this.me = '',
    this.devices = const [],
    this.household = const {},
  });

  factory SettingsAcross.fromJson(Map<String, Object?> j) => SettingsAcross(
    me: '${j['me']}',
    devices: [
      for (final d in j['devices']! as List)
        DeviceStand.fromJson((d as Map).cast<String, Object?>()),
    ],
    household: (j['household']! as Map).cast<String, String>(),
  );

  final String me;

  /// This device first.
  final List<DeviceStand> devices;

  /// What the household chose, by key.
  final Map<String, String> household;

  DeviceStand? get here => devices.where((d) => d.uid == me).firstOrNull;

  static bool _has(DeviceStand d, String key) =>
      d.phone || SharedSetting.of(key)?.phonesOnly != true;

  /// What [d] uses for [key]; null when that isn't known.
  String? valueOf(DeviceStand d, String key) => !_has(d, key)
      ? null
      : d.own[key] ??
            (DeviceChoices.deviceKeys.contains(key)
                ? null
                : household[key] ?? SharedSetting.of(key)?.initial);

  /// Whether this device keeps its own [key].
  bool isOwn(String key) =>
      SharedSetting.of(key) != null && (here?.own.containsKey(key) ?? false);

  /// The devices that have what the household has for [key]; this one alone
  /// when it keeps its own.
  List<DeviceStand> together(String key) => isOwn(key)
      ? [here!]
      : [
          for (final d in devices)
            if (_has(d, key) &&
                (d.own[key] ?? household[key]) == household[key])
              d,
        ];

  /// The others whose [key] isn't [value], what this device shows.
  List<(DeviceStand, String)> apart(String key, String value) => [
    for (final d in devices)
      if (d.uid != me)
        if (valueOf(d, key) case final v? when v != value) (d, v),
  ];

  Map<String, Object?> toJson() => {
    'me': me,
    'devices': [for (final d in devices) d.toJson()],
    'household': household,
  };
}

/// Devices last heard of longer ago have no icon beside a setting: an old
/// phone in a drawer differs in everything.
const settingsAcrossDays = 30;

/// [SettingsAcross] as this device's catalogue has it.
SettingsAcross settingsAcross(Catalogue cat, {DateTime? now}) {
  final shared = SharedSettings(cat), choices = DeviceChoices(cat);
  final icons = DeviceIcons(cat), own = choices.all(), me = choices.me;
  final since = (now ?? DateTime.now()).subtract(
    const Duration(days: settingsAcrossDays),
  );
  final devices = [
    for (final d in householdDevices(cat))
      if (d.uid == me || (d.seen?.isAfter(since) ?? false))
        DeviceStand(
          uid: d.uid,
          name: d.name,
          icon: icons.of(d),
          phone: d.isPhone,
          own: {...?own[d.uid], DeviceChoices.keep: d.keepFormat.wire},
        ),
  ];
  return SettingsAcross(
    me: me,
    devices: [
      // A computer says who it is at once; a phone, when it first syncs.
      devices.where((d) => d.uid == me).firstOrNull ??
          DeviceStand(
            uid: me,
            name: 'This phone',
            icon: 'phone',
            phone: true,
            own: {...?own[me]},
          ),
      ...devices.where((d) => d.uid != me),
    ],
    household: {for (final s in SharedSetting.values) s.key: ?shared.read(s)},
  );
}

/// What a device with settings of its own (a phone) last agreed on with the
/// household for one setting: the value, and the clock of that choice.
typedef SharedMark = ({String value, String? clock});

enum SharedStep { nothing, publish, apply }

/// A choice made here goes out; a newer one from elsewhere comes in. The
/// first time the household's wins; when it has none, what was chosen here
/// becomes it, but never a value nobody chose ([SharedSetting.initial]): a
/// new phone takes the household's settings and doesn't reset them.
SharedStep sharedSettingStep(
  SharedSetting s, {
  required String here,
  required SharedMark? last,
  required String? household,
  required String? clock,
}) {
  if (clock != null && household == null) return SharedStep.nothing;
  if (here == household) return SharedStep.nothing;
  if (last == null) {
    if (household != null) return SharedStep.apply;
    return here == s.initial ? SharedStep.nothing : SharedStep.publish;
  }
  if (here != last.value) return SharedStep.publish;
  return household != null && clock != last.clock
      ? SharedStep.apply
      : household == null
      ? SharedStep.publish
      : SharedStep.nothing;
}
