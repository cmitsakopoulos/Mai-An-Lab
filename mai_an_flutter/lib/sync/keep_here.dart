import 'dart:convert';

import 'package:mai_an_core/catalogue.dart' show KeepMode;

/// What this phone keeps of the shared library (5.0 D.3): its mode and the
/// songs marked "Keep on this phone", in two prefs on the phone (each
/// device chooses for itself; nothing here is synced).
class KeepHere {
  KeepHere(this._read, this._write);

  final Object? Function(String key) _read;
  final Future<void> Function(String key, Object? value) _write;

  static const modePref = 'library_keep_mode';
  static const keepPref = 'library_keep';

  KeepMode get mode => KeepMode.parse(_read(modePref));
  Future<void> setMode(KeepMode m) => _write(modePref, m.name);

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
