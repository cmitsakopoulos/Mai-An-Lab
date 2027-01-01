import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mai_an_core/catalogue.dart';

import 'sync_manager.dart';

/// What [DriveHere] needs of the library; LibraryController is the app's.
abstract interface class DriveLibrary {
  /// The music files of this phone; null while the library can't be changed.
  Future<List<DriveFile>?> driveFiles();

  /// The ones another device has the song of too, the longest unplayed
  /// first, without the songs in [keep].
  Future<List<String>> freeUpOrder(Set<String> keep);

  /// What the other devices hold of the song of the file at [path].
  Future<CopiesElsewhere?> lastCopy(String path);

  Future<String?> keepFileHashes(Map<String, String> hashes);

  /// Deletes files another device holds the very same of, each checked once
  /// more; see LibraryController.
  Future<({int bytes, int files, int kept, String? failed})> freeUp(
    int bytes, {
    Set<String> keep,
    void Function(String path)? release,
    Set<String>? only,
  });

  /// Deletes the files at [paths], and what the library says of them; how
  /// many went.
  Future<int> removeHere(
    List<String> paths, {
    void Function(String path)? release,
  });
}

/// This phone as a drive (5.3): it says what it holds and does what it is
/// asked in the words a drive of a computer does (the Companion's
/// `DriveControl`), so its own page and the computer's show the same card.
/// Throws [StateError] or [ArgumentError] with what to tell a person.
class DriveHere extends ChangeNotifier {
  DriveHere(this.sync, this.library, {this.release});

  final CompanionSyncManager sync;

  /// Null: it can't look through its files.
  final DriveLibrary? library;

  /// Lets the player go of a file before it is deleted.
  final void Function(String path)? release;

  static const key = 'phone';
  static const checkPref = 'drive_check';

  ({int free, int total})? _room;
  Map<String, int> _types = const {};
  DriveLook? _check, _clean;

  /// The paths the last Clean up found.
  Set<String> _could = const {};
  bool _acting = false, _gone = false;

  @override
  void dispose() {
    _gone = true;
    _stop();
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (!_gone) super.notifyListeners();
  }

  bool get _looking => (_check?.running ?? false) || (_clean?.running ?? false);

  // ── What is said of it ──

  /// Asks how full the phone is, and what its files are. An iPhone doesn't
  /// say how full it is.
  Future<void> look() async {
    // Songs chosen one by one keep their file (5.3): only a mirror makes
    // its copies again.
    if (sync.keepHere.swap && sync.keepHere.rule.from == KeepFrom.chosen) {
      await sync.setSwap(false);
    }
    try {
      final r = await const MethodChannel(
        'mai_an/app',
      ).invokeMapMethod<String, Object?>('diskRoom');
      final free = r?['free'], total = r?['total'];
      if (free is int && total is int && total > 0) {
        _room = (free: free, total: total);
      }
    } on MissingPluginException catch (_) {
    } on PlatformException catch (_) {}
    try {
      final types = <String, int>{};
      for (final f in await library?.driveFiles() ?? const <DriveFile>[]) {
        if (f.type != '') types[f.type] = (types[f.type] ?? 0) + 1;
      }
      _types = types;
    } catch (e) {
      debugPrint('The files here: $e');
    }
    notifyListeners();
  }

  Map<String, Object?> facts() {
    final keep = sync.keepHere, look = sync.keepLook;
    final rule = keep.rule, room = _room;
    final left = look?.coming ?? 0;
    return {
      'key': key,
      'here': true,
      'phone': true,
      // How a mirror's songs get here.
      'comes': sync.iphone
          ? 'Wi-Fi or with the computer on your Personal Hotspot'
          : 'Wi-Fi or the cable',
      // The songs this phone gets come here.
      'into': true,
      if (look == null) 'looking': true,
      if (library != null) 'tools': true,
      'songs': look == null ? 0 : look.songs - look.coming,
      'bytes': look?.bytes ?? 0,
      'types': {
        for (final e
            in _types.entries.toList()
              ..sort((a, b) => b.value.compareTo(a.value)))
          e.key: e.value,
      },
      if (room != null) ...{
        'free': room.free ~/ 100000000 * 100000000,
        'total': room.total,
      },
      'rule': rule.toJson(),
      'rule_label': switch (rule.from) {
        KeepFrom.chosen => 'Independent',
        KeepFrom.all => 'Mirror of the whole library',
        KeepFrom.same => 'Mirror of ${keep.sameAs?.name ?? 'another drive'}',
      },
      'format_label': keep.format.shortLabel,
      'fixed': ?(keep.fixed ? KeepFixed.quality.name : null),
      'accepts': [KeepFixed.quality.name],
      'work': {
        'left': left,
        if (left > 0) 'waits': ?_waits(),
        if (sync.coming.failed.isNotEmpty) 'failed': sync.coming.failed.length,
      },
    };
  }

  /// Why the songs to come don't come now, or null.
  String? _waits() => sync.coming.paused
      ? 'Downloads are paused'
      : switch (sync.keepWhen) {
          KeepWhen.now => null,
          KeepWhen.inReach => 'The computer isn’t connected',
          KeepWhen.freePath =>
            sync.iphone
                ? 'They come on Wi-Fi'
                : 'They come on Wi-Fi or the cable',
        };

  /// The places this phone can follow or copy from: the computer's drives
  /// with songs, and the one it follows while that computer is away.
  List<({String of, String name, int songs, List<String> folders})>
  get _sources {
    final c = sync.computerPlaces, same = sync.keepHere.sameAs;
    final out = [
      if (c != null)
        for (final p in c.places)
          if ((p['songs'] as num? ?? 0) > 0)
            if (p['locs'] case [final String first, ...])
              (
                of: KeepRule.place(first),
                name:
                    p['name'] as String? ??
                    (c.places.length > 1 ? '${c.name}’s own disk' : c.name),
                songs: (p['songs']! as num).toInt(),
                folders: [for (final l in p['locs']! as List) '$l'],
              ),
    ];
    return [
      ...out,
      if (same != null && !out.any((s) => s.of == same.of))
        (of: same.of, name: same.name, songs: 0, folders: same.folders),
    ];
  }

  // ── What can be asked ──

  Future<Map<String, Object?>> ask(Map<String, Object?> b) async =>
      switch (b['do']) {
        null => facts(),
        'options' => await _options(),
        'rule' => await _rule(b),
        'fixed' => await _fix(b['accepts']),
        'once' => await _once(b),
        'look' => await _start(b['what']),
        'looked' => _looks(),
        'stop' => _stop(),
        'clean' => await _cleanUp(),
        'mend' => await _mend(b['what']),
        _ => throw ArgumentError('Not something a phone can do'),
      };

  Future<Map<String, Object?>> _options() async {
    final all = await sync.lookAt(const KeepRule(from: KeepFrom.all));
    return {
      'sources': [
        for (final s in _sources)
          {'of': s.of, 'name': s.name, 'songs': s.songs},
      ],
      'library': all?.songs ?? 0,
      'look': _looks(),
      'playlists': [
        for (final l in await sync.keepablePlaylists())
          {
            'uid': l.uid,
            'name': l.name,
            'songs': l.songs,
            if (sync.keepHere.rule.playlists.contains(l.uid)) 'on': true,
          },
      ],
      'formats': [
        for (final f in FormatProfile.keepable(iphone: sync.iphone)) f.wire,
      ],
      'usual': sync.keepHere.automaticFormat.wire,
    };
  }

  Future<Map<String, Object?>> _rule(Map<String, Object?> b) async {
    final keep = sync.keepHere, was = keep.rule, old = keep.format;
    final format = b['format'] == null
        ? null
        : FormatProfile.tryParse(b['format']);
    if (b['format'] != null && format == null) {
      throw ArgumentError('Pick a quality');
    }
    if (format != null && format != old && keep.fixed) {
      throw StateError('Turn off Immutable first');
    }
    if (b['from'] case final Object name) {
      final from = KeepFrom.values.where((f) => f.name == name).firstOrNull;
      final s = _sources.where((s) => s.of == b['of']).firstOrNull;
      if (from == null || (from == KeepFrom.same && s == null)) {
        throw ArgumentError('Pick what to mirror');
      }
      await sync.setKeepFrom(
        from,
        drive: from == KeepFrom.same
            ? (of: s!.of, name: s.name, folders: s.folders)
            : null,
        format: format,
      );
    } else if (format != null) {
      await sync.pickKeepFormat(format);
    }
    final now = keep.rule;
    if (now.from == KeepFrom.chosen) {
      if (keep.swap) await sync.setSwap(false);
    } else if (was.from != KeepFrom.chosen &&
        keep.format != old &&
        !sync.iphone &&
        keep.format.transcodes) {
      // A mirror in another quality: the copies it made are made again.
      await sync.setSwap(true);
    }
    notifyListeners();
    return facts();
  }

  Future<Map<String, Object?>> _fix(Object? accepts) async {
    if (accepts == KeepFixed.lossless.name) {
      throw ArgumentError('This phone takes songs that have no lossless file');
    }
    await sync.setFixed(accepts != null);
    notifyListeners();
    return facts();
  }

  Future<Map<String, Object?>> _once(Map<String, Object?> b) async {
    final keep = sync.keepHere, what = '${b['what']}';
    final format = keep.fixed
        ? keep.format
        : FormatProfile.tryParse(b['format']);
    if (format == null) throw ArgumentError('Pick a quality');
    final s = _sources.where((s) => s.of == what).firstOrNull;
    final rule = what == 'all'
        ? KeepRule(from: KeepFrom.all, format: format)
        : what.startsWith('list:')
        ? KeepRule(playlists: {what.substring(5)}, format: format)
        : s != null
        ? KeepRule(from: KeepFrom.same, of: s.of, format: format)
        : throw ArgumentError('Pick what to copy');
    final folders = s?.folders ?? const <String>[];
    if (b['check'] != true) {
      return {'songs': await sync.copyOnce(rule, folders: folders)};
    }
    final look = await sync.lookAt(rule, folders: folders);
    if (look == null) throw StateError('The library isn’t open yet');
    final bytes = look.comes[format.wire] ?? 0, free = _room?.free;
    return {
      'songs': look.coming,
      'have': look.songs - look.coming,
      'bytes': bytes,
      'free': ?free,
      if (free != null && bytes > free) 'full': true,
    };
  }

  // ── Clean up and Check this drive ──

  Map<String, Object?> _looks() => {
    'check': ?_page(_check?.toJson() ?? _kept()),
    'clean': ?_page(_clean?.toJson()),
  };

  /// The last check, kept while the app was closed.
  Map<String, Object?>? _kept() {
    try {
      final j = jsonDecode('${sync.readPref(checkPref) ?? ''}');
      return j is Map ? j.cast() : null;
    } on FormatException {
      return null;
    }
  }

  /// Without the files behind it, which only this phone needs.
  static Map<String, Object?>? _page(Map<String, Object?>? look) {
    final r = look?['result'];
    if (look == null || r is! Map) return look;
    return {
      ...look,
      'result': {
        for (final MapEntry(:key, :value) in r.entries)
          '$key': value is Map
              ? {
                  for (final e in value.entries)
                    if (e.key != 'ids') '${e.key}': e.value,
                }
              : value,
      },
    };
  }

  Future<Map<String, Object?>> _start(Object? what) async {
    if (what != 'clean' && what != 'check') {
      throw ArgumentError('Pick what to look for');
    }
    if (_looking || _acting) throw StateError('A check is still running');
    if (what == 'clean') _mayClean();
    final look = DriveLook('$what');
    what == 'clean' ? _clean = look : _check = look;
    unawaited(
      (what == 'clean' ? _lookClean(look) : _lookCheck(look))
          .catchError((Object e) {
            look.end(null, why: 'It stopped: $e');
          })
          .whenComplete(notifyListeners),
    );
    notifyListeners();
    return _looks();
  }

  Map<String, Object?> _stop() {
    for (final l in [_check, _clean]) {
      if (l?.running ?? false) l!.stopped = true;
    }
    if (_check?.stopped ?? false) _check = null;
    if (_clean?.stopped ?? false) _clean = null;
    notifyListeners();
    return _looks();
  }

  /// The bytes of the files found damaged, by file: theirs are not the
  /// songs' any more.
  Map<int, String> get _was => {
    if ((_kept()?['was'] as Map?) case final m?)
      for (final e in m.entries) int.parse('${e.key}'): '${e.value}',
  };

  Future<void> _lookCheck(DriveLook look) async {
    final files = await library?.driveFiles();
    if (files == null) return look.end(null, why: 'The library is read-only');
    final was = _was;
    await checkDrive(
      look,
      files,
      pathOf: (f) => f.path,
      here: () => true,
      shaOf: (f) => was[f.id] ?? f.sha,
      learnt: (f, sha) async => library?.keepFileHashes({f.path: sha}),
    );
    final found = look.result;
    if (found == null) return;
    final bad = {
      ...?((found['damaged'] as Map?)?['ids'] as List?)?.cast<int>(),
    };
    await _keep({
      ...look.toJson(),
      if (bad.isNotEmpty)
        'was': {
          for (final f in files)
            if (bad.contains(f.id)) '${f.id}': ?(was[f.id] ?? f.sha),
        },
    });
  }

  Future<void> _keep(Map<String, Object?> look) =>
      sync.writePref(checkPref, jsonEncode(look));

  void _mayClean() {
    if (sync.keepHere.rule.from != KeepFrom.chosen) {
      throw StateError('A mirror would copy back what was cleaned up');
    }
  }

  Future<void> _lookClean(DriveLook look) async {
    final files = await library?.driveFiles();
    if (files == null) return look.end(null, why: 'The library is read-only');
    final order = await library?.freeUpOrder(sync.held) ?? const [];
    final byPath = {for (final f in files) f.path: f}, bad = _was;
    look.total = order.length;
    final could = <String>{}, where = <String, int>{};
    final songs = <Map<String, Object?>>[];
    var bytes = 0, unsure = 0;
    for (final path in order) {
      if (look.stopped) return look.end(null);
      final f = byPath[path];
      final c = f == null || bad.containsKey(f.id)
          ? null
          : await library?.lastCopy(path);
      if (f == null || c == null) {
        look.done++;
        continue;
      }
      look.row((
        title: f.title,
        artist: f.artist,
        marks: [
          for (final n in c.same) (name: n, ok: true),
          for (final n in {...c.unchecked, ...c.other}) (name: n, ok: false),
        ],
      ));
      if (!c.safe) {
        if (c.unchecked.isNotEmpty) unsure++;
        continue;
      }
      could.add(path);
      bytes += f.size ?? 0;
      for (final n in c.same) {
        where[n] = (where[n] ?? 0) + 1;
      }
      if (songs.length < DriveLook.named) songs.add(DriveLook.song(f));
    }
    _could = could;
    look.end({
      'files': could.length,
      'bytes': bytes,
      'where': where,
      if (unsure > 0) 'unsure': unsure,
      'songs': songs,
    });
  }

  Future<T> _act<T>(Future<T> Function() act) async {
    if (_acting || _looking) throw StateError('A check is still running');
    _acting = true;
    try {
      return await act();
    } finally {
      _acting = false;
      unawaited(sync.lookAgain());
      unawaited(look());
    }
  }

  Future<Map<String, Object?>> _cleanUp() => _act(() async {
    _mayClean();
    if (_clean?.result == null || _could.isEmpty) {
      throw StateError('Look first');
    }
    final r = await library!.freeUp(
      1 << 62,
      keep: sync.held,
      release: release,
      only: _could,
    );
    _clean = null;
    _could = const {};
    return {
      'files': r.files,
      'bytes': r.bytes,
      'kept': r.kept,
      'failed': [?r.failed],
    };
  });

  /// Puts right what the last check found of [what]: a damaged or missing
  /// song comes again from a device that has it, and of two files of a song
  /// the lesser goes.
  Future<Map<String, Object?>> _mend(Object? what) => _act(() async {
    final kind = DriveTrouble.values
        .where((t) => t.name == what && t != DriveTrouble.lossy)
        .firstOrNull;
    final look = _kept();
    final found = (look?['result'] as Map?)?[kind?.name] as Map?;
    final files = await library?.driveFiles();
    if (kind == null || look == null || found == null || files == null) {
      throw StateError('Check this phone first');
    }
    final ids = {for (final i in found['ids']! as List) i as int};
    final mine = [
      for (final f in files)
        if (ids.contains(f.id)) f,
    ];
    final said = <String, Object?>{};
    var left = <DriveFile>[];
    if (kind == DriveTrouble.doubles) {
      final others = <String, DriveFile>{};
      for (final f in files) {
        if (ids.contains(f.id)) continue;
        final st = File(f.path).statSync();
        if (st.type == FileSystemEntityType.file &&
            st.size == f.size &&
            f.tier > (others[f.uid]?.tier ?? -1)) {
          others[f.uid] = f;
        }
      }
      // The better one is looked for again: it may have left since.
      final go = [
        for (final f in mine)
          if (others[f.uid] case final b? when b.tier >= f.tier) f,
      ];
      left = [
        for (final f in mine)
          if (!go.contains(f)) f,
      ];
      said['done'] = await library!.removeHere([
        for (final f in go) f.path,
      ], release: release);
      said['bytes'] = go.fold<int>(0, (n, f) => n + (f.size ?? 0));
    } else {
      final damaged = kind == DriveTrouble.damaged;
      final come = [
        for (final f in mine)
          if (comesAgain(f, damaged: damaged)) f,
      ];
      if (damaged) {
        left = [
          for (final f in mine)
            if (!come.contains(f)) f,
        ];
        // The file here still plays in part: it goes once another can come.
        if (come.isNotEmpty && !sync.isConnected) {
          throw StateError('Connect to the computer that has them first');
        }
      }
      await library?.removeHere([
        for (final f in damaged ? come : mine) f.path,
      ], release: release);
      final lossless = {
        for (final f in come)
          if (damaged && f.tier >= losslessTier) f.uid,
      };
      final rest = {for (final f in come) f.uid}.difference(lossless);
      if (lossless.isNotEmpty) {
        await sync.keepSongs(lossless.toList(), as: FormatProfile.original);
      }
      if (rest.isNotEmpty) await sync.keepSongs(rest.toList());
      said['coming'] = lossless.length + rest.length;
      if (!damaged) said['nowhere'] = mine.length - come.length;
    }
    final result = {...(look['result']! as Map).cast<String, Object?>()};
    if (left.isEmpty) {
      result.remove(kind.name);
    } else {
      result[kind.name] = {
        'n': left.length,
        'ids': [for (final f in left) f.id],
        if (kind == DriveTrouble.damaged) 'nowhere': left.length,
        'songs': [
          for (final f in left.take(DriveLook.named)) DriveLook.song(f),
        ],
      };
    }
    _check = null;
    await _keep({...look, 'result': result});
    return said;
  });
}
