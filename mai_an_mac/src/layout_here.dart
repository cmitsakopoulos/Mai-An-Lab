import 'dart:async';

import 'package:mai_an_core/catalogue.dart';

import 'home.dart';
import 'peer_fetch.dart';

/// What this computer keeps of the shared library (5.0 D.3): its
/// [KeepMode], the songs marked "Keep on this computer", and the round that
/// brings what that wants and is missing: from another computer, or from
/// the phone while it is connected.
class LibraryLayout {
  LibraryLayout({
    required this.settings,
    required this.cat,
    required this.device,
    required this.fetches,
    this.phonePaths,
    this.askPhone,
    this.onChange,
    this.onFormatChange,
  });

  final Settings settings;
  final Catalogue cat;
  final String Function() device;
  final PeerFetch fetches;

  /// The phone's paths of these songs (by uid), when the phone is live.
  final Map<String, String> Function(List<String> uids)? phonePaths;

  /// Asks the phone to send these paths here (`library.send_to_mac`).
  final Future<bool> Function(List<String> paths)? askPhone;
  final void Function()? onChange;
  final void Function(FormatProfile format)? onFormatChange;

  static const _mode = 'layout', _keep = 'keep', _format = 'keep_format';

  KeepMode get mode => KeepMode.parse(settings.get(_mode));
  set mode(KeepMode m) {
    settings.set(_mode, m.name);
    _rev++;
    onChange?.call();
    unawaited(fill());
  }

  /// What format this computer keeps its files in (5.2 C7). Defaults to
  /// [FormatProfile.original] for existing installations.
  FormatProfile get format => parseDeviceKeepFormat(settings.get(_format));
  set format(FormatProfile f) {
    final clean = parseDeviceKeepFormat(f);
    settings.set(_format, clean.wire);
    _rev++;
    onFormatChange?.call(clean);
    onChange?.call();
  }

  Set<String> get keep => {
    for (final u in (settings.get(_keep) as List?) ?? const []) '$u',
  };

  /// Marks [uids] to keep here, or unmarks them; how many changed.
  int mark(Iterable<String> uids, {required bool on}) {
    final k = keep;
    var n = 0;
    for (final u in uids) {
      if (on ? k.add(u) : k.remove(u)) n++;
    }
    if (n > 0) {
      settings.set(_keep, k.toList()..sort());
      _rev++;
      onChange?.call();
      if (on) unawaited(fill());
    }
    return n;
  }

  int _rev = 0;
  int get rev => _rev;

  /// Songs wanted here and missing at the last round; asked of the phone
  /// this session (it sends each once).
  int missing = 0;
  final _asked = <String>{};
  bool _filling = false;
  DateTime _last = DateTime(0);

  /// Called every few seconds: a round each minute.
  void tick() {
    if (mode == KeepMode.own) return;
    if (DateTime.now().difference(_last) >= const Duration(minutes: 1)) {
      unawaited(fill());
    }
  }

  /// Brings what [mode] wants and this computer lacks; returns how many
  /// were asked for.
  Future<int> fill() async {
    if (_filling) return 0;
    _filling = true;
    _last = DateTime.now();
    try {
      final want = wantedHere(
        cat,
        device: device(),
        mode: mode,
        keep: mode == KeepMode.picked ? keep : const {},
        limit: 500,
      );
      final was = missing;
      missing = want.length;
      if (missing != was) onChange?.call();
      if (want.isEmpty) return 0;
      var n = fetches.add(want);
      // What no computer holds may be on the phone.
      final rest = [
        for (final u in want)
          if (!_asked.contains(u) &&
              fetches.holders(u).isEmpty &&
              !fetches.isCached(u))
            u,
      ];
      final paths = rest.isEmpty
          ? const <String, String>{}
          : phonePaths?.call(rest) ?? const {};
      if (paths.isNotEmpty && askPhone != null) {
        final batch = paths.entries.take(50).toList();
        if (await askPhone!([for (final e in batch) e.value])) {
          _asked.addAll([for (final e in batch) e.key]);
          n += batch.length;
        }
      }
      return n;
    } finally {
      _filling = false;
    }
  }

  Map<String, Object?> toPage() => {
    'mode': mode.name,
    'format': format.wire,
    'format_label': format.shortLabel,
    'formats': [
      for (final f in FormatProfile.deviceFormats)
        {'wire': f.wire, 'label': f.shortLabel, 'subtitle': f.subtitle},
    ],
    'kept': keep.length,
    'missing': missing,
    'rev': _rev,
  };
}
