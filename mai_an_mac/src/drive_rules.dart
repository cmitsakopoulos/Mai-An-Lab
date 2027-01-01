import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/tinytag.dart';
import 'package:path/path.dart' as p;

import 'home.dart';
import 'layout_here.dart';
import 'locations.dart';
import 'os/os.dart';

/// A disk of this computer with the library's folders on it. Two folders on
/// one disk come and go together, and share one rule.
class MusicDrive {
  MusicDrive(this.at, {required this.own, required this.drive});

  /// Where it is mounted.
  final String at;

  /// This computer's own disk: there always, and first.
  final bool own;
  final bool drive;
  bool here = true;

  /// Its folders in the catalogue, the oldest first.
  final ids = <int>[];
  final uids = <String>[], folders = <String>[];

  /// The drive's name; null for the own disk, which goes by its computer's.
  String? name;

  static const ownKey = 'own';

  /// What its rule is kept under: never its mount path, which can change.
  String get key => own ? ownKey : uids.first;

  bool holds(String path) =>
      folders.any((f) => isInside(f, path, orSame: true));
}

/// The drives of this computer, and what each holds (5.3): which songs, and
/// in which quality. The drive new songs are saved on keeps its rule where
/// this computer's choice always was ([LibraryLayout]); the others have
/// theirs in [_rules].
class DriveRules {
  DriveRules(
    this._home,
    this._settings,
    this._locations, {
    required this.layout,
    required this.receiveDir,
  });

  final MaiAnHome _home;
  final Settings _settings;
  final MacLocations _locations;
  final LibraryLayout Function() layout;

  /// The folder new songs are saved in.
  final String Function() receiveDir;

  static const _rules = 'drive_rules', _fixed = 'drive_fixed';

  static String _nameKey(String mount) => 'disk_name_$mount';

  /// The drives now, this computer's own disk first.
  List<MusicDrive> list() {
    final os = HostOs.current, own = os.mountOf(_home.root.path) ?? '';
    final all = <String, MusicDrive>{
      own: MusicDrive(own, own: true, drive: false),
    };
    for (final l in _home.catalogue.locations()) {
      final root = l['root'] as String?;
      if (root == null || l['kind'] == 'phone') continue;
      final id = l['id'] as int, here = !_locations.away(id);
      final drive = l['kind'] == 'drive';
      // Where it was mounted, for a drive that is away: its folder is then
      // on this computer's own disk, or nowhere.
      var at =
          (here ? os.mountOf(root) : _locations.mountedAt(id)) ??
          (drive ? _driveOf(root) : own);
      // Never the computer's own disk: that one is always there.
      if (!here && drive && at == own) at = _driveOf(root);
      final d = all.putIfAbsent(
        at,
        () => MusicDrive(at, own: false, drive: drive),
      );
      if (!here && !d.own) d.here = false;
      d.ids.add(id);
      d.uids.add(l['uid'] as String);
      d.folders.add(root);
    }
    for (final d in all.values) {
      if (!d.own) d.name = _nameOf(d);
    }
    return all.values.toList();
  }

  /// A Mac says no mount: `/Volumes/One Touch` of a folder in it.
  static String _driveOf(String root) {
    final parts = p.split(root);
    return parts.length > 3 && parts[1] == 'Volumes'
        ? p.joinAll(parts.take(3))
        : p.dirname(root);
  }

  /// The drive's own name, "One Touch", remembered for while it is away.
  String _nameOf(MusicDrive d) {
    final key = _nameKey(d.at), known = _home.store.value('meta', key);
    if (d.here && Directory(d.at).existsSync()) {
      final name = HostOs.current.diskName(d.at);
      if (name != null) {
        if (name != known) _home.store.setValue('meta', key, name);
        return name;
      }
    }
    return known is String ? known : p.basename(d.at);
  }

  /// The one new songs are saved on.
  MusicDrive receiving(List<MusicDrive> all) {
    final dir = receiveDir();
    return all.where((d) => d.holds(dir)).firstOrNull ?? all.first;
  }

  Map<String, Object?> get _fixes =>
      ((_settings.get(_fixed) as Map?) ?? const {}).cast();

  /// What [d] takes while it is Immutable; null: it isn't.
  KeepFixed? fixedOf(MusicDrive d) {
    final s = _fixes;
    return s.isEmpty
        ? null
        : KeepFixed.parse(
            [d.key, ...d.uids].map((k) => s[k]).nonNulls.firstOrNull,
          );
  }

  /// Makes [d] Immutable, or lets it change again. The own disk takes every
  /// song: those with no lossless file need a place to go.
  void setFixed(MusicDrive d, KeepFixed? to) {
    if (d.own && to == KeepFixed.lossless) {
      throw ArgumentError(
        "This computer's own disk takes the songs that have no lossless file",
      );
    }
    final s = {..._fixes}
      ..removeWhere((k, _) => k == d.key || d.uids.contains(k));
    if (to != null) s[d.key] = to.name;
    _settings.set(_fixed, s.isEmpty ? null : s);
  }

  /// The Immutable drive the files of location [id] are on, or null.
  MusicDrive? fixedAt(int id) => _fixes.isEmpty
      ? null
      : list()
            .where((d) => d.ids.contains(id) && fixedOf(d) != null)
            .firstOrNull;

  /// What the drive new songs are saved on takes while it is Immutable.
  KeepFixed? get receivingFixed =>
      _fixes.isEmpty ? null : fixedOf(receiving(list()));

  /// A file just saved at [path]: where it belongs, when the drive it is on
  /// doesn't take it. Null: where it is.
  String? _elsewhere(String path) {
    if (_fixes.isEmpty) return null;
    final d = list().where((d) => d.holds(path)).firstOrNull;
    if (d == null || fixedOf(d) != KeepFixed.lossless) return null;
    final FileFacts f;
    try {
      f = fileFactsOf(
        TinyTag.get(path),
        codec: p.extension(path).replaceFirst('.', '').toUpperCase(),
      );
    } catch (_) {
      return null;
    }
    if (isLosslessFile({
      'path': path,
      'codec': f.codec,
      'bitrate': f.bitrate,
      'bit_depth': f.bitDepth,
    })) {
      return null;
    }
    final root = [
      receiveDir(),
      ...d.folders,
    ].firstWhere((r) => isInside(r, path));
    return p.join(_home.defaultReceiveDir, p.relative(path, from: root));
  }

  /// Song file [path] was just saved: an Immutable drive that takes lossless
  /// files only passes another on to this computer's own disk. Its path now.
  String settle(String path, {void Function(String line)? log}) {
    final to = _elsewhere(path);
    if (to == null) return path;
    try {
      final ext = p.extension(to), stem = p.withoutExtension(to);
      var dest = File(to);
      final bytes = File(path).readAsBytesSync();
      for (var i = 2; dest.existsSync(); i++) {
        if (dest.lengthSync() == bytes.length &&
            sha256.convert(dest.readAsBytesSync()) == sha256.convert(bytes)) {
          deleteRetrying(File(path));
          return dest.path;
        }
        dest = File('$stem ($i)$ext');
      }
      dest.parent.createSync(recursive: true);
      final part = File('${dest.path}.part');
      File(path).copySync(part.path);
      if (part.lengthSync() != File(path).lengthSync()) {
        part.deleteSync();
        throw FileSystemException('Copied only in part', dest.path);
      }
      part.renameSync(dest.path);
      deleteRetrying(File(path));
      _locations.ensureFolder(_home.defaultReceiveDir);
      return dest.path;
    } on FileSystemException catch (e) {
      // It isn't lost: it stays where it was saved.
      log?.call(
        'Couldn\'t move ${p.basename(path)} to the own disk: ${e.message}',
      );
      return path;
    }
  }

  Map<String, Object?> get _stored =>
      ((_settings.get(_rules) as Map?) ?? const {}).cast();

  KeepRule ruleOf(MusicDrive d, List<MusicDrive> all) =>
      d.key == receiving(all).key
      ? layout().rule
      : KeepRule.fromJson(_storedOf(d)).copyWith(
          format: fixedOf(d) == KeepFixed.lossless
              ? FormatProfile.original
              : null,
        );

  Object? _storedOf(MusicDrive d) {
    final s = _stored;
    // The folder it was kept under may have left the library since.
    return [d.key, ...d.uids].map((k) => s[k]).nonNulls.firstOrNull;
  }

  void _store(MusicDrive d, KeepRule? rule) {
    final s = {..._stored}
      ..removeWhere((k, _) => k == d.key || d.uids.contains(k));
    if (rule != null) s[d.key] = rule.toJson();
    _settings.set(_rules, s.isEmpty ? null : s);
  }

  void setRule(MusicDrive d, List<MusicDrive> all, KeepRule rule) {
    if (rule.of case final of? when d.uids.map(KeepRule.place).contains(of)) {
      throw ArgumentError('A drive can\'t be the same as itself');
    }
    if (d.key == receiving(all).key) {
      layout().rule = rule;
    } else {
      _store(d, rule);
    }
  }

  /// New songs are saved on [d] from now on. Each drive keeps its own rule.
  void receiveOn(MusicDrive d, List<MusicDrive> all) {
    final was = receiving(all);
    if (was.key == d.key) return;
    final old = layout().rule;
    // "Every song no drive here has" is a choice of the drive that receives:
    // it moves along, and asks for nothing on the one before.
    final whole = old.from == KeepFrom.all && !layout().perDrive;
    final next = KeepRule.fromJson(_storedOf(d));
    _settings.set(
      'receive_dir',
      d.folders.firstOrNull ?? _home.defaultReceiveDir,
    );
    _store(was, whole ? old.copyWith(from: KeepFrom.chosen) : old);
    _store(d, null);
    if (whole && next.idle) {
      layout().rule = next.copyWith(from: KeepFrom.all);
      layout().perDrive = false;
    } else {
      layout().rule = next;
    }
  }

  /// The folders that make up the drive a rule names, for [songsOfRule].
  Iterable<String>? foldersOf(String of, List<MusicDrive> all) => all
      .where((d) => d.uids.map(KeepRule.place).contains(of))
      .firstOrNull
      ?.uids;
}
