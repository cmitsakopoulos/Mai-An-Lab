import 'dart:async';

import 'package:mai_an_core/catalogue.dart';

import 'home.dart';
import 'peer_fetch.dart';

/// What this computer keeps of the shared library (5.0 D.3): its
/// [KeepMode], the songs marked "Keep on this computer", and the round that
/// brings what that wants and is missing, or holds only below the quality
/// it asks for (5.3 H3): streamed whole from a device that holds it (another
/// computer, or the phone while it is connected) and kept from the cache.
class LibraryLayout {
  LibraryLayout({
    required this.settings,
    required this.cat,
    required this.device,
    required this.fetches,
    this.kept,
    this.waits,
    this.onChange,
    this.onFormatChange,
  });

  final Settings settings;
  final Catalogue cat;
  final String Function() device;
  final PeerFetch fetches;

  /// Where this computer keeps what it got (its receive folder), when
  /// that is a folder of its own: the kept copies there below [format]
  /// are got again at a better quality (5.3 H3). Null: none are.
  final KeptArea? Function()? kept;

  /// While true (low power, 5.3), Mirror at lower res waits: its copies
  /// have to be converted. Original files still come.
  final bool Function()? waits;
  final void Function()? onChange;
  final void Function(FormatProfile format)? onFormatChange;

  static const _mode = 'layout', _keep = 'keep', _format = 'keep_format';

  /// Unset reads as What I mark: Independent is the default. The old Only
  /// what I add (Streamed) folds into it (5.3 H2).
  KeepMode get mode {
    final v = settings.get(_mode);
    final m = v == null ? KeepMode.picked : KeepMode.parse(v);
    return m == KeepMode.own ? KeepMode.picked : m;
  }

  set mode(KeepMode m) {
    settings.set(_mode, m.name);
    _changed();
  }

  /// The keep format as stored: the lower-res quality, or Original.
  FormatProfile get storedFormat =>
      parseDeviceKeepFormat(settings.get(_format));

  /// Sync this computer (5.3 H2): `mirror` (every song, originals),
  /// `lower` (every song, converted to [storedFormat]) or `independent`
  /// (what is added here and the songs marked, originals).
  String get choice => mode != KeepMode.all
      ? 'independent'
      : storedFormat == FormatProfile.original
      ? 'mirror'
      : 'lower';

  static const choices = ['mirror', 'lower', 'independent'];

  /// The qualities Mirror at lower res offers, smallest last.
  static const lowerFormats = [
    FormatProfile.cd,
    FormatProfile.high,
    FormatProfile.aac256,
    FormatProfile.aac192,
  ];

  /// The format files are kept here in (5.2 C7, 5.3 H2): the chosen
  /// quality under Mirror at lower res, otherwise the original file.
  FormatProfile get format =>
      choice == 'lower' ? storedFormat : FormatProfile.original;

  /// Stores the lower-res quality; it applies while every song is kept.
  set format(FormatProfile f) {
    settings.set(_format, parseDeviceKeepFormat(f).wire);
    _changed();
  }

  /// The quality Mirror at lower res uses: the one chosen last, AAC 256 at
  /// first.
  FormatProfile get lowerFormat => storedFormat == FormatProfile.original
      ? FormatProfile.aac256
      : storedFormat;

  /// Whether a choice was ever made here. A server without one asks, on
  /// its control page or in the terminal (5.3 H2).
  bool get chosen => chosenIn(settings);
  static bool chosenIn(Settings settings) => settings.get(_mode) != null;

  /// Sets [choice]; [lower] is the quality for `lower` (the last one when
  /// null). Nothing is deleted: Free up space does that.
  void setChoice(String choice, {FormatProfile? lower}) {
    store(settings, choice, lower: lower ?? lowerFormat);
    _changed();
  }

  /// Saves [choice] without telling anyone: the command line, before the
  /// server starts. Throws [ArgumentError] on a choice it doesn't know, or
  /// `lower` with Original.
  static void store(
    Settings settings,
    String choice, {
    FormatProfile lower = FormatProfile.aac256,
  }) {
    switch (choice) {
      case 'mirror':
        settings.set(_format, FormatProfile.original.wire);
        settings.set(_mode, KeepMode.all.name);
      case 'lower':
        final f = parseDeviceKeepFormat(lower);
        if (f == FormatProfile.original) {
          throw ArgumentError('Pick a lower quality');
        }
        settings.set(_format, f.wire);
        settings.set(_mode, KeepMode.all.name);
      case 'independent':
        settings.set(_mode, KeepMode.picked.name);
      default:
        throw ArgumentError('Pick Mirror, Mirror at lower res or Independent');
    }
  }

  FormatProfile? _saidFormat;
  void _changed() {
    _rev++;
    final f = format;
    if (f != _saidFormat) {
      _saidFormat = f;
      onFormatChange?.call(f);
    }
    onChange?.call();
    unawaited(fill());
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

  /// At the last round: songs wanted here and missing; kept here below
  /// the quality asked for, with a better copy elsewhere ([better]); kept
  /// here above a lower-res choice, which Convert copies makes smaller
  /// ([above], never on its own).
  int missing = 0, better = 0, above = 0;
  bool _filling = false;
  DateTime _last = DateTime(0);

  /// Whether the songs to come wait for low power to go off.
  bool get waiting => choice == 'lower' && (waits?.call() ?? false);

  /// Called every few seconds: a round each minute.
  void tick() {
    if (mode == KeepMode.own) return;
    if (DateTime.now().difference(_last) >= const Duration(minutes: 1)) {
      unawaited(fill());
    }
  }

  /// Brings what [mode] wants and this computer lacks or holds only below
  /// [format]; returns how many were queued.
  Future<int> fill() async {
    if (_filling) return 0;
    _filling = true;
    _last = DateTime.now();
    try {
      final area = kept?.call();
      final dev = device();
      final picked = mode == KeepMode.picked ? keep : const <String>{};
      final want = fillWanted(
        cat,
        device: dev,
        mode: mode,
        keep: picked,
        target: format,
        kept: area,
        limit: 500,
      );
      final was = (missing, better, above);
      missing = want.where((w) => w.why == FillWhy.missing).length;
      better = want.length - missing;
      above = area == null || mode == KeepMode.own
          ? 0
          : keptAbove(cat, device: dev, kept: area, target: format);
      if ((missing, better, above) != was) onChange?.call();
      if (want.isEmpty || waiting) return 0;
      return fetches.add(
        [for (final w in want) w.uid],
        replaces: {
          for (final w in want)
            if (w.why == FillWhy.better) w.uid: w.replaces,
        },
      );
    } finally {
      _filling = false;
    }
  }

  Map<String, Object?> toPage() => {
    'mode': mode.name,
    'choice': choice,
    'format': format.wire,
    'format_label': format.shortLabel,
    'lower': lowerFormat.wire,
    'lower_formats': [
      for (final f in lowerFormats)
        {'wire': f.wire, 'label': f.shortLabel, 'subtitle': f.subtitle},
    ],
    'kept': keep.length,
    'missing': missing,
    'better': better,
    'above': above,
    'waiting': ?fetches.waitingNow,
    'low_power': waiting,
    'rev': _rev,
  };
}
