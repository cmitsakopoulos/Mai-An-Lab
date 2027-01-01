/// The settings that are the person's and not a device's (5.3): chosen on
/// any phone or Companion, the same on every one.
///
/// Each is a cell in the catalogue's sync log (entity `household_setting`),
/// so it travels with every sync round and the newest choice wins, as the
/// household's logins do. A device that doesn't know the entity passes it on
/// and does nothing with it. What depends on the device (what it keeps, how
/// it streams, vibration, light or dark) is not here.
library;

import 'formats.dart' show FormatProfile;
import 'src/catalogue.dart';
import 'src/friends/cells.dart';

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
  });

  const SharedSetting(this.key, this.initial, [this.choices]);

  final String key, initial;
  final Set<String>? choices;

  static SharedSetting? of(Object? key) =>
      values.where((s) => s.key == key).firstOrNull;

  static final _hex = RegExp(r'^#[0-9A-F]{6}$');

  /// [v] as it is kept, or null when it isn't one of the choices.
  String? parse(Object? v) {
    if (v is! String) return null;
    final c = choices;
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
