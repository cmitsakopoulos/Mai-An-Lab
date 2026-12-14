import 'dart:convert';

import 'package:mai_an_core/catalogue.dart'
    show FormatProfile, KeepMode, parseDeviceKeepFormat;

/// What this phone keeps of the shared library (5.0 D.3, 5.2 C7): its mode,
/// the songs marked "Keep on this phone", and the per-device storage format
/// ("Keep files here as", synced through the phone's device record).
class KeepHere {
  KeepHere(this._read, this._write);

  final Object? Function(String key) _read;
  final Future<void> Function(String key, Object? value) _write;

  static const modePref = 'library_keep_mode';
  static const keepPref = 'library_keep';
  static const formatPref = 'library_keep_format';

  KeepMode get mode => KeepMode.parse(_read(modePref));
  Future<void> setMode(KeepMode m) => _write(modePref, m.name);

  /// What format this phone keeps its music files in (5.2 C7).
  /// Defaults to [FormatProfile.original] for existing installations.
  FormatProfile get format => parseDeviceKeepFormat(_read(formatPref));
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
