import 'dart:convert';
import 'dart:io' show Platform;

import 'package:mai_an_core/catalogue.dart'
    show FormatProfile, KeepMode, StreamQuality, parseDeviceKeepFormat;

/// What this device keeps (5.3 H2); in which quality is asked apart
/// ([KeepHere.format]). Whether the rest streams, and on mobile data, is
/// Stream songs alone.
enum SyncChoice {
  /// What most phones want, with nothing to pick: the songs downloaded
  /// here, in the suggested quality; the rest streams.
  automatic(
    'automatic',
    'Automatic',
    'The songs you download, in a quality that saves space. The rest streams.',
  ),
  mirror('mirror', 'Every song', 'The whole library is kept here.'),
  independent(
    'independent',
    'Songs I choose',
    'The songs you download. The rest streams.',
  );

  /// The choices of a computer or a server, which has no Automatic.
  static const ofComputers = [mirror, independent];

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
/// [SyncChoice], stored as a keep mode (`all` for Every song, `picked` for
/// Songs I choose) or Automatic, the quality songs that come are kept in, and the songs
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
  static const autoPref = 'library_auto';
  static const keepPref = 'library_keep';
  static const qualityPref = 'library_quality';

  /// The quality of Mirror at lower res, which is Mirror with a quality now.
  static const _oldFormatPref = 'library_keep_format';

  /// Whether what is kept, and in which quality, is left to the app. So it
  /// is on a phone where neither was ever picked; one that picked keeps what
  /// it picked. Deletes nothing and swaps nothing.
  bool get automatic => switch (_read(autoPref)) {
    'on' => true,
    'off' => false,
    _ =>
      _read(modePref) == null &&
          _read(qualityPref) == null &&
          _read(_oldFormatPref) == null,
  };

  /// Leaves it to the app. What was picked before goes with it: a later
  /// pick must not bring back Every song, or a swap that was on.
  Future<void> setAutomatic() async {
    await _write(swapPref, 'off');
    await _write(modePref, KeepMode.picked.name);
    await _write(autoPref, 'on');
  }

  /// The quality Automatic takes: the household's default.
  FormatProfile get automaticFormat => FormatProfile.smaller(
    _read(StreamQuality.smallerPref),
    iphone: Platform.isIOS,
  );

  /// Unset reads as What I mark. The old Only what I add (Streamed) folds
  /// into it (5.3 H2): with nothing marked the two hold the same.
  KeepMode get mode {
    if (automatic) return KeepMode.picked;
    final v = _read(modePref);
    final m = v == null ? KeepMode.picked : KeepMode.parse(v);
    return m == KeepMode.own ? KeepMode.picked : m;
  }

  Future<void> setMode(KeepMode m) async {
    // The quality in use stays in use.
    if (automatic) await setFormat(format);
    await _write(modePref, m.name);
  }

  /// What this device holds (5.3 H2).
  SyncChoice get choice => automatic
      ? SyncChoice.automatic
      : mode == KeepMode.all
      ? SyncChoice.mirror
      : SyncChoice.independent;

  /// The quality the songs that come here are kept in, from their lossless
  /// files; an MP3 or AAC stays as it is. Files here already aren't touched
  /// ([swapPref] does that, when asked).
  FormatProfile get format {
    if (automatic) return automaticFormat;
    final v = _read(qualityPref);
    if (v is String && v.isNotEmpty) return parseDeviceKeepFormat(v);
    return mode == KeepMode.all
        ? parseDeviceKeepFormat(_read(_oldFormatPref))
        : FormatProfile.original;
  }

  /// The quality for a song this phone downloads itself, from Soulseek or a
  /// shop: under Automatic the file as it is. It may be the only lossless
  /// one there is, and making it smaller would lose that.
  FormatProfile get ownFormat => automatic ? FormatProfile.original : format;

  /// Whether the quality is settled, by a pick or by Automatic. Until then
  /// the first download asks: a library of lossless files is ten times the
  /// size of its copies.
  bool get qualityPicked =>
      automatic ||
      switch (_read(qualityPref)) {
        final String v => v.isNotEmpty,
        _ => false,
      };

  /// Picks a quality; that ends Automatic.
  Future<void> setFormat(FormatProfile f) async {
    await _write(qualityPref, parseDeviceKeepFormat(f).wire);
    await _write(autoPref, 'off');
  }

  static const swapPref = 'library_swap';

  /// Whether larger files here give way to copies in [format]. Off until
  /// it is turned on.
  bool get swap => !automatic && _read(swapPref) == 'on';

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

  static const pickedPref = 'library_song_quality';

  /// The songs downloaded in a quality picked for them alone, by uid, as the
  /// wire of it. It goes before [format], now and in every later round.
  Map<String, String> get picked {
    final v = _read(pickedPref);
    if (v is! String || v.isEmpty) return const {};
    try {
      final m = jsonDecode(v);
      return m is Map
          ? {for (final e in m.entries) '${e.key}': '${e.value}'}
          : const {};
    } catch (_) {
      return const {};
    }
  }

  /// The quality the song [uid] is kept in.
  FormatProfile formatOf(String? uid) => switch (picked[uid]) {
    final v? => parseDeviceKeepFormat(v),
    _ => format,
  };

  /// Keeps [uids] in [f]; null, or the quality all songs have: as the rest.
  Future<void> pick(Iterable<String> uids, FormatProfile? f) async {
    final all = {...picked};
    final own = f != null && !(qualityPicked && f == format);
    var changed = false;
    for (final u in uids) {
      if (own) {
        changed |= all[u] != f.wire;
        all[u] = f.wire;
      } else {
        changed |= all.remove(u) != null;
      }
    }
    if (changed) await _write(pickedPref, jsonEncode(all));
  }

  /// Marks [uids], or unmarks them, which ends a quality of their own; how
  /// many changed.
  Future<int> mark(Iterable<String> uids, {required bool on}) async {
    if (!on) await pick(uids, null);
    final k = keep;
    var n = 0;
    for (final u in uids) {
      if (on ? k.add(u) : k.remove(u)) n++;
    }
    if (n > 0) await _write(keepPref, jsonEncode(k.toList()..sort()));
    return n;
  }
}
