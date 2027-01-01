import 'dart:async';

import 'package:mai_an_core/catalogue.dart';

import 'home.dart';
import 'peer_fetch.dart';

/// What this computer keeps of the shared library (5.0 D.3): its
/// [KeepMode], the songs marked "Download to this computer", and the round that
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
  final void Function()? onChange;
  final void Function(FormatProfile format)? onFormatChange;

  static const _mode = 'layout', _keep = 'keep', _quality = 'keep_quality';
  static const _of = 'layout_of', _lists = 'layout_playlists';
  static const _perDrive = 'layout_per_drive';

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

  /// What this computer keeps (5.3 H2): `mirror` (every song) or
  /// `independent` (what is added here and the songs marked). In which
  /// quality is asked apart: [format].
  String get choice => mode == KeepMode.all ? 'mirror' : 'independent';

  static const choices = ['mirror', 'independent'];
  static const pickOne = 'Pick Mirror or Independent';
  static const pickQuality = 'Pick a quality this computer can keep';

  /// The quality songs are kept in here (5.2 C7); Original leaves every
  /// file as it is. Songs already here stay as they are when it changes.
  FormatProfile get format => fixed?.call() == KeepFixed.lossless
      ? FormatProfile.original
      : formatIn(settings);

  /// What the drive new songs are saved on takes while it is Immutable: its
  /// quality can't be changed then.
  KeepFixed? Function()? fixed;

  void _mayChange(FormatProfile? f) {
    if (f != null && f != format && fixed?.call() != null) {
      throw StateError('Turn off Immutable first');
    }
  }

  static FormatProfile formatIn(Settings settings) {
    if (settings.get(_quality) case final v?) return parseDeviceKeepFormat(v);
    // Before it was asked apart, only a mirror had one of its own.
    return settings.get(_mode) == KeepMode.all.name
        ? parseDeviceKeepFormat(settings.get('keep_format'))
        : FormatProfile.original;
  }

  set format(FormatProfile f) {
    _mayChange(f);
    settings.set(_quality, parseDeviceKeepFormat(f).wire);
    _changed();
  }

  /// The quality [v] names, or null when no device keeps songs in it.
  static FormatProfile? quality(Object? v) {
    final f = FormatProfile.tryParse(v);
    return FormatProfile.deviceFormats.contains(f) ? f : null;
  }

  /// Whether a choice was ever made here. A server without one asks, on
  /// its control page or in the terminal (5.3 H2).
  bool get chosen => chosenIn(settings);
  static bool chosenIn(Settings settings) => settings.get(_mode) != null;

  /// Sets [choice], and [quality] when given. Nothing is deleted: Free up
  /// space does that.
  void setChoice(String choice, {FormatProfile? quality}) {
    _mayChange(quality);
    store(settings, choice, quality: quality);
    _changed();
  }

  /// Saves [choice] without telling anyone: the command line, before the
  /// server starts. Throws [ArgumentError] on a choice it doesn't know.
  static void store(
    Settings settings,
    String choice, {
    FormatProfile? quality,
  }) {
    if (!choices.contains(choice)) throw ArgumentError(pickOne);
    settings.set(_quality, (quality ?? formatIn(settings)).wire);
    settings.set(_of, null);
    settings.set(
      _mode,
      (choice == 'mirror' ? KeepMode.all : KeepMode.picked).name,
    );
  }

  /// The same choice as a rule (5.3): the one of the drive new songs are
  /// saved on.
  KeepRule get rule {
    final all = mode == KeepMode.all, of = settings.get(_of);
    return KeepRule(
      from: all
          ? KeepFrom.all
          : of is String
          ? KeepFrom.same
          : KeepFrom.chosen,
      of: all ? null : of as String?,
      playlists: {
        for (final p in (settings.get(_lists) as List?) ?? const []) '$p',
      },
      format: format,
    );
  }

  set rule(KeepRule r) {
    settings
      ..set(_of, r.of)
      ..set(_lists, r.playlists.isEmpty ? null : ([...r.playlists]..sort()))
      ..set(_perDrive, true)
      ..set(_quality, r.format.wire)
      ..set(
        _mode,
        (r.from == KeepFrom.all ? KeepMode.all : KeepMode.picked).name,
      );
    _changed();
  }

  /// Whether the choice was made for a drive, not for the computer as a
  /// whole. One made before keeps its meaning: every song comes that no
  /// drive here has, and nothing is copied from one drive to another.
  bool get perDrive => settings.get(_perDrive) == true;
  set perDrive(bool on) => settings.set(_perDrive, on ? true : null);

  /// The songs the rule asks for beside every one: marked, in a playlist, or
  /// held by what it follows.
  Set<String> get _asked =>
      songsOfRule(cat, rule, marked: keep, folders: folders) ?? const {};

  /// The folders of the drive a rule follows, when it is one of this
  /// computer's.
  Iterable<String>? Function(String of)? folders;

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
    // Not wanted any more: one on its way doesn't come after all.
    if (!on && mode != KeepMode.all) fetches.cancel(uids.toSet());
    return n;
  }

  /// Cancels the songs still to come: their marks go, or the next round
  /// would bring them again. Returns how many. A mirror has no marks and
  /// brings every song, so there is nothing to cancel there.
  int cancelComing() => mode == KeepMode.all
      ? 0
      : mark([
          for (final u in keep)
            if (!fetches.hasHere(u)) u,
        ], on: false);

  int _rev = 0;
  int get rev => _rev;

  /// At the last round: songs wanted here and missing; kept here below
  /// the quality asked for, with a better copy elsewhere ([better]); kept
  /// here lossless above a smaller quality, which Convert copies makes
  /// smaller ([above], never on its own).
  int missing = 0, better = 0, above = 0;

  /// What the choice comes to (songs, room, a size for each quality), as
  /// of the last round.
  KeepLook look = const KeepLook();

  /// Whether [look] was worked out since the start: until then it says
  /// nothing, not that there is no music.
  bool _looked = false;
  bool _filling = false;
  DateTime _last = DateTime(0);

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
      final picked = mode == KeepMode.picked ? _asked : const <String>{};
      final want = fillWanted(
        cat,
        device: dev,
        mode: mode,
        keep: picked,
        marked: keep,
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
      final (bytes, coming) = (look.bytes, look.coming);
      final first = !_looked;
      _looked = true;
      look = keepLook(
        cat,
        device: dev,
        mode: mode,
        keep: mode == KeepMode.all ? keep : picked,
        target: format,
      );
      if (first ||
          (missing, better, above) != was ||
          (look.bytes, look.coming) != (bytes, coming)) {
        onChange?.call();
      }
      if (want.isEmpty) return 0;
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
    'formats': [
      for (final f in FormatProfile.deviceFormats)
        {
          'wire': f.wire,
          'label': f.shortLabel,
          'subtitle': f.subtitle,
          if (f == FormatProfile.suggested()) 'suggested': true,
        },
    ],
    'kept': keep.length,
    'missing': missing,
    'better': better,
    'above': above,
    'look': {
      ...look.toJson(),
      if (!_looked && mode != KeepMode.own) 'counting': true,
    }..remove('swap'),
    'waiting': ?fetches.waitingNow,
    'rev': _rev,
  };
}
