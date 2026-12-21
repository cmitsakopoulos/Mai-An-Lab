import 'dart:convert';

import 'package:mai_an_core/catalogue.dart'
    show FormatProfile, KeepMode, parseDeviceKeepFormat;

/// Sync this device (5.3 H2): the one choice of what a device holds.
/// Whether the rest streams, and on mobile data, is Stream songs alone.
enum SyncChoice {
  mirror(
    'mirror',
    'Mirror',
    'Every song in the library, kept here as the original file.',
  ),
  mirrorLower(
    'lower',
    'Mirror at lower res',
    'Every song in the library, kept here converted smaller.',
  ),
  independent(
    'independent',
    'Independent',
    'What you add here and the songs you mark. The rest is grey and streams.',
  );

  const SyncChoice(this.wire, this.label, this.line);

  /// The name on the wire, as the Companion's (`mirror`, `lower`,
  /// `independent`).
  final String wire;
  final String label;
  final String line;

  static SyncChoice parse(Object? v) => values.firstWhere(
    (c) => c.wire == v,
    orElse: () => throw ArgumentError.value(v, 'choice'),
  );

  /// The qualities Mirror at lower res offers, smallest last.
  static const lowerFormats = [
    FormatProfile.cd,
    FormatProfile.high,
    FormatProfile.aac256,
    FormatProfile.aac192,
  ];
}

/// What this phone keeps of the shared library (5.0 D.3, 5.3 H2): its
/// [SyncChoice], stored as a keep mode (`all` for both Mirrors, `picked`
/// for Independent) and a keep format (the lower-res quality), and the
/// songs marked "Keep on this phone". The format syncs through the phone's
/// device record.
class KeepHere {
  KeepHere(this._read, this._write);

  /// Reads only, for code that needs [format] and never changes it.
  KeepHere.reading(Object? Function(String key) read) : this(read, _readOnly);

  static Future<void> _readOnly(String key, Object? value) =>
      throw UnsupportedError('KeepHere.reading');

  final Object? Function(String key) _read;
  final Future<void> Function(String key, Object? value) _write;

  static const modePref = 'library_keep_mode';
  static const keepPref = 'library_keep';
  static const formatPref = 'library_keep_format';

  /// Unset reads as What I mark: Independent is the default. The old Only
  /// what I add (Streamed) folds into it (5.3 H2): with nothing marked the
  /// two hold the same.
  KeepMode get mode {
    final v = _read(modePref);
    final m = v == null ? KeepMode.picked : KeepMode.parse(v);
    return m == KeepMode.own ? KeepMode.picked : m;
  }

  Future<void> setMode(KeepMode m) => _write(modePref, m.name);

  /// The keep format as stored: the lower-res quality, or Original.
  FormatProfile get storedFormat => parseDeviceKeepFormat(_read(formatPref));

  /// What this device holds (5.3 H2). An old Hybrid with a smaller format
  /// reads as Independent: its files stay as they are.
  SyncChoice get choice => mode != KeepMode.all
      ? SyncChoice.independent
      : storedFormat == FormatProfile.original
      ? SyncChoice.mirror
      : SyncChoice.mirrorLower;

  /// The format songs are kept here in: the chosen quality under Mirror at
  /// lower res, otherwise the original file.
  FormatProfile get format => choice == SyncChoice.mirrorLower
      ? storedFormat
      : FormatProfile.original;

  /// The quality Mirror at lower res uses: the one chosen last, AAC 256 at
  /// first.
  FormatProfile get lowerFormat => storedFormat == FormatProfile.original
      ? FormatProfile.aac256
      : storedFormat;

  Future<void> setFormat(FormatProfile f) =>
      _write(formatPref, parseDeviceKeepFormat(f).wire);

  Set<String> get keep {
    final v = _read(keepPref);
    if (v is! String || v.isEmpty) return {};
    try {
      final l = jsonDecode(v);
      return l is List ? {for (final u in l) '$u'} : {};
    } catch (_) {
      return {};
    }
  }

  bool isKept(String? uid) => uid != null && keep.contains(uid);

  /// Marks [uids], or unmarks them; how many changed.
  Future<int> mark(Iterable<String> uids, {required bool on}) async {
    final k = keep;
    var n = 0;
    for (final u in uids) {
      if (on ? k.add(u) : k.remove(u)) n++;
    }
    if (n > 0) await _write(keepPref, jsonEncode(k.toList()..sort()));
    return n;
  }
}
