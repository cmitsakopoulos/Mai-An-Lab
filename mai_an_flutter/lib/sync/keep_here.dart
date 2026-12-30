import 'dart:convert';

import 'package:mai_an_core/catalogue.dart'
    show FormatProfile, KeepMode, parseDeviceKeepFormat;

/// What this device keeps (5.3 H2); in which quality is asked apart
/// ([KeepHere.format]). Whether the rest streams, and on mobile data, is
/// Stream songs alone.
enum SyncChoice {
  mirror('mirror', 'Mirror', 'Every song in the library is kept here.'),
  independent(
    'independent',
    'Independent',
    'What you add here and the songs you mark. The rest is grey and streams.',
  );

  const SyncChoice(this.wire, this.label, this.line);

  /// The name on the wire, as the Companion's (`mirror`, `independent`).
  final String wire;
  final String label;
  final String line;

  static SyncChoice parse(Object? v) => values.firstWhere(
    (c) => c.wire == v,
    orElse: () => throw ArgumentError.value(v, 'choice'),
  );
}

/// What this phone keeps of the shared library (5.0 D.3, 5.3 H2): its
/// [SyncChoice], stored as a keep mode (`all` for Mirror, `picked` for
/// Independent), the quality songs that come are kept in, and the songs
/// marked "Keep on this phone". The quality syncs through the phone's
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
  static const qualityPref = 'library_quality';

  /// The quality of Mirror at lower res, which is Mirror with a quality now.
  static const _oldFormatPref = 'library_keep_format';

  /// Unset reads as What I mark: Independent is the default. The old Only
  /// what I add (Streamed) folds into it (5.3 H2): with nothing marked the
  /// two hold the same.
  KeepMode get mode {
    final v = _read(modePref);
    final m = v == null ? KeepMode.picked : KeepMode.parse(v);
    return m == KeepMode.own ? KeepMode.picked : m;
  }

  Future<void> setMode(KeepMode m) => _write(modePref, m.name);

  /// What this device holds (5.3 H2).
  SyncChoice get choice =>
      mode == KeepMode.all ? SyncChoice.mirror : SyncChoice.independent;

  /// The quality the songs that come here are kept in, from their lossless
  /// files; an MP3 or AAC stays as it is. Files here already aren't touched
  /// ([swapPref] does that, when asked).
  FormatProfile get format {
    final v = _read(qualityPref);
    if (v is String && v.isNotEmpty) return parseDeviceKeepFormat(v);
    return mode == KeepMode.all
        ? parseDeviceKeepFormat(_read(_oldFormatPref))
        : FormatProfile.original;
  }

  /// Whether a quality was ever picked here. Until then the first download
  /// asks: a library of lossless files is ten times the size of its copies.
  bool get qualityPicked => switch (_read(qualityPref)) {
    final String v => v.isNotEmpty,
    _ => false,
  };

  Future<void> setFormat(FormatProfile f) =>
      _write(qualityPref, parseDeviceKeepFormat(f).wire);

  static const swapPref = 'library_swap';

  /// Whether larger files here give way to copies in [format]. Off until
  /// it is turned on.
  bool get swap => _read(swapPref) == 'on';

  Future<void> setSwap(bool on) => _write(swapPref, on ? 'on' : 'off');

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
