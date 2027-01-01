import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';

import 'drive_copies.dart';
import 'drive_rules.dart';
import 'file_check.dart';
import 'home.dart';
import 'layout_here.dart';
import 'locations.dart';

/// Clean up and Check this drive (5.3). Each goes over a drive's files first,
/// one drive at a time and whether or not anybody watches, and changes
/// nothing. What it found is put right only when asked ([clean], [mend]).
class DriveLooks {
  DriveLooks(
    this._home,
    this._settings,
    this._locations, {
    required this.rules,
    required this.copies,
    required this.layout,
    required this.learn,
    required this.fileCheck,
    required this.onChange,
  });

  final MaiAnHome _home;
  final Settings _settings;
  final MacLocations _locations;
  final DriveRules rules;
  final DriveCopies copies;
  final LibraryLayout Function() layout;

  /// The phone's hashes of these songs, asked now.
  final Future<Map<int, Map<String, Set<String>>>> Function(Set<int> songs)
  learn;
  final FileCheck Function() fileCheck;
  final void Function() onChange;

  Catalogue get _cat => _home.catalogue;
  String get _me => _home.sync.deviceUid;

  static const _checks = 'drive_checks';

  /// The lookups of this run, by drive: the one under way, and the last of
  /// each kind.
  final _looks = <String, Map<String, DriveLook>>{};
  bool _acting = false;

  // ── Looking ──

  DriveLook? get _running => [
    for (final l in _looks.values) ...l.values,
  ].where((l) => l.running).firstOrNull;

  /// What the page shows of [d]: a lookup under way, or what the last ones
  /// found, `{clean, check}`.
  Map<String, Object?> stateOf(MusicDrive d) {
    final all = rules.list();
    final check = _looks[d.key]?['check']?.toJson() ?? _kept(d);
    final exc = exceptionsOf(d, all);
    Map<String, Object?>? mergedCheck = check;
    if (mergedCheck != null && mergedCheck['running'] != true) {
      final res = (mergedCheck['result'] as Map?)?.cast<String, Object?>();
      if (res != null) {
        final next = {...res};
        if (exc != null) {
          next['exceptions'] = exc;
        } else {
          next.remove('exceptions');
        }
        mergedCheck = {...mergedCheck, 'result': next};
      }
    }
    return {
      'check': ?_page(mergedCheck),
      'clean': ?_page(_looks[d.key]?['clean']?.toJson()),
      if (exc != null) 'exceptions': _pageExc(exc),
    };
  }

  static Map<String, Object?> _pageExc(Map<String, Object?> exc) => {
    for (final e in exc.entries)
      if (e.key != 'ids') e.key: e.value,
  };

  /// Songs sitting on mirror drive [d] that aren't on the drive it mirrors
  /// (e.g., files on the internal disk not yet on One Touch). Null when [d]
  /// isn't mirroring another drive or has no exceptions.
  Map<String, Object?>? exceptionsOf(MusicDrive d, List<MusicDrive> all) {
    final rule = rules.ruleOf(d, all);
    if (rule.from != KeepFrom.same || rule.of == null || d.ids.isEmpty) {
      return null;
    }
    final src = all
        .where((o) => o.uids.map(KeepRule.place).contains(rule.of))
        .firstOrNull;
    if (src == null || src.key == d.key) return null;
    final srcSongs = src.ids.isEmpty
        ? const <int>{}
        : {
            for (final r in _cat.db.select(
              'SELECT DISTINCT song_id FROM files '
              'WHERE location_id IN (${src.ids.join(',')})',
            ))
              r['song_id'] as int,
          };
    final files = driveFiles(_cat, d.ids.toSet());
    final songByFile = {
      for (final r in _cat.db.select(
        'SELECT id, song_id FROM files WHERE location_id IN (${d.ids.join(',')})',
      ))
        r['id'] as int: r['song_id'] as int,
    };
    final losslessOnly = rules.fixedOf(src) == KeepFixed.lossless;
    final excFiles = <DriveFile>[];
    for (final f in files) {
      final sid = songByFile[f.id];
      if (sid != null && !srcSongs.contains(sid)) excFiles.add(f);
    }
    if (excFiles.isEmpty) return null;
    var movable = 0, lossyOnly = 0, bytes = 0;
    final songs = <Map<String, Object?>>[];
    for (final f in excFiles) {
      bytes += f.size ?? 0;
      final canMove = src.here && (!losslessOnly || f.lossless);
      if (canMove) movable++;
      if (losslessOnly && !f.lossless) lossyOnly++;
      if (songs.length < DriveLook.named) {
        songs.add({
          ...DriveLook.song(f),
          'can_move': canMove,
          'only_here': f.elsewhere == null,
          'why': !src.here
              ? 'source_away'
              : (losslessOnly && !f.lossless)
              ? 'lossy_for_lossless'
              : 'not_on_source',
        });
      }
    }
    return {
      'n': excFiles.length,
      'of': rule.of,
      'drive_key': d.key,
      'drive_name': d.name,
      'source_key': src.key,
      'source_name': src.name ?? 'the mirrored drive',
      'source_here': src.here,
      'source_lossless_only': losslessOnly,
      'movable': movable,
      'lossy_only': lossyOnly,
      'bytes': bytes,
      'ids': [for (final f in excFiles) f.id],
      'songs': songs,
    };
  }

  /// Mirror exceptions across all drives of this computer, for Library health
  /// and Diagnostics.
  List<Map<String, Object?>> allExceptions() {
    final all = rules.list();
    return [
      for (final d in all)
        if (exceptionsOf(d, all) case final exc?) _pageExc(exc),
    ];
  }

  /// The last check, kept across restarts.
  Map<String, Object?>? _kept(MusicDrive d) =>
      ((_settings.get(_checks) as Map?)?[d.key] as Map?)?.cast();

  /// Without the files behind it, which only [mend] and [clean] need.
  static Map<String, Object?>? _page(Map<String, Object?>? look) {
    final r = look?['result'];
    if (look == null || r is! Map) return look;
    return {
      ...look,
      'result': {
        for (final MapEntry(:key, :value) in r.entries)
          if (key != 'ids')
            '$key': value is Map
                ? {
                    for (final e in value.entries)
                      if (e.key != 'ids') '${e.key}': e.value,
                  }
                : value,
      },
    };
  }

  /// Starts going over [d] for [what], `clean` or `check`.
  void start(MusicDrive d, String what) {
    if (!d.here) throw StateError("${d.name} isn't connected");
    if (what == 'clean') _mayClean(d, rules.list());
    if (_running != null || _acting) {
      throw StateError('One drive at a time: a check is still running');
    }
    final look = DriveLook(what);
    (_looks[d.key] ??= {})[what] = look;
    unawaited(
      (what == 'clean' ? _lookClean(look, d) : _lookCheck(look, d))
          .catchError((Object e) {
            look.end(null, why: 'It stopped: $e');
          })
          .whenComplete(onChange),
    );
  }

  /// Stops what goes over [d]. What was found before stays.
  void stop(MusicDrive d) {
    final all = _looks[d.key];
    all?.removeWhere((_, l) {
      if (!l.running) return false;
      l.stopped = true;
      return true;
    });
  }

  void stopAll() {
    for (final l in _looks.values) {
      for (final look in l.values) {
        look.stopped = true;
      }
    }
  }

  String? _pathOf(DriveFile f) {
    final root = _cat
        .locations()
        .where((l) => l['id'] == f.loc)
        .firstOrNull?['root'];
    return root is String ? safePathAt(root, f.path) : null;
  }

  bool _isHere(MusicDrive d) => d.own || !d.ids.any(_locations.away);

  Future<void> _lookCheck(DriveLook look, MusicDrive d) async {
    final check = fileCheck();
    final files = driveFiles(_cat, d.ids.toSet());
    // Its hash was taken back when it was found damaged.
    String? shaOf(DriveFile f) => check.shaOf(f.id) ?? f.sha;
    await checkDrive(
      look,
      files,
      pathOf: _pathOf,
      shaOf: shaOf,
      here: () => _isHere(d),
      learnt: (f, sha) async => _cat.setFileHash(f.id, sha),
      away: '${d.name ?? 'The drive'} was disconnected',
    );
    final found = look.result;
    if (found == null) return;
    final bad = {
      ...?((found['damaged'] as Map?)?['ids'] as List?)?.cast<int>(),
    };
    for (final f in files) {
      if (bad.contains(f.id)) {
        if (shaOf(f) case final sha?) check.report(f.id, f.uid, sha);
      } else if (check.shaOf(f.id) != null) {
        check.clear(f.id);
      }
    }
    final exc = exceptionsOf(d, rules.list());
    if (exc != null) found['exceptions'] = exc;
    _keep(d, look.toJson());
  }

  void _keep(MusicDrive d, Map<String, Object?> look) {
    final there = {for (final o in rules.list()) o.key};
    _settings.set(_checks, {
      for (final e in ((_settings.get(_checks) as Map?) ?? const {}).entries)
        if (there.contains(e.key)) '${e.key}': e.value,
      d.key: look,
    });
  }

  // ── Clean up ──

  void _mayClean(MusicDrive d, List<MusicDrive> all) {
    if (rules.ruleOf(d, all).from != KeepFrom.chosen) {
      throw StateError('A mirror would copy back what was cleaned up');
    }
  }

  /// The other drives connected now, by their folders' location ids.
  Set<int> _others(MusicDrive d, List<MusicDrive> all) => {
    for (final o in all)
      if (o.key != d.key && o.here) ...o.ids,
  };

  /// The songs a playlist kept here, or a mark, would only bring back.
  Set<String> _stays(MusicDrive d, List<MusicDrive> all) => {
    if (d.key == rules.receiving(all).key) ...layout().keep,
    ...playlistSongs(_cat, rules.ruleOf(d, all).playlists),
  };

  /// Goes over the songs another drive or device also has: a file may go
  /// when its very bytes are there too, and a smaller copy Mai An made when
  /// the lossless file is.
  Future<void> _lookClean(DriveLook look, MusicDrive d) async {
    final all = rules.list(), others = _others(d, all);
    // A drive goes by its own name, not its folder's.
    final names = {
      for (final l in _cat.locations())
        if (others.contains(l['id']))
          '${l['name']}':
              all.firstWhere((o) => o.ids.contains(l['id'])).name ??
              "This computer's own disk",
    };
    final order = d.ids.isEmpty
        ? const <FreeUpFile>[]
        : freeUpOrder(
            _cat,
            device: _me,
            keep: _stays(d, all),
            limit: 100000,
            at: d.ids.toSet(),
            drives: others,
          );
    look.total = order.length;
    final titles = {for (final f in driveFiles(_cat, d.ids.toSet())) f.id: f};
    final where = <String, int>{}, ids = <int>[];
    final songs = <Map<String, Object?>>[];
    var bytes = 0, unsure = 0;
    for (var i = 0; i < order.length; i += 50) {
      final batch = order.skip(i).take(50);
      final known = await learn({for (final f in batch) f.songId});
      for (final f in batch) {
        if (look.stopped) return look.end(null);
        // Its bytes are not the song's: nothing to compare.
        if (fileCheck().shaOf(f.fileId) != null) {
          look.done++;
          continue;
        }
        final row = titles[f.fileId];
        final path = row == null ? null : _pathOf(row);
        if (!_isHere(d)) {
          return look.end(null, why: '${d.name} was disconnected');
        }
        final sha = path == null
            ? null
            : await _locations.hashFor(f.fileId, path);
        final c = copiesElsewhere(
          _cat,
          f.songId,
          sha,
          device: _me,
          known: known[f.songId] ?? const {},
          drives: others,
          made: copies.smallerMade(f.fileId),
        );
        final has = {
          for (final n in [...c.same, ...c.source]) names[n] ?? n,
        };
        final not = {
          for (final n in [...c.unchecked, ...c.other]) names[n] ?? n,
        }.difference(has);
        look.row((
          title: row?.title ?? '',
          artist: row?.artist ?? '',
          marks: [
            for (final n in has) (name: n, ok: true),
            for (final n in not) (name: n, ok: false),
          ],
        ));
        if (!c.safe) {
          if (c.unchecked.isNotEmpty) unsure++;
          continue;
        }
        ids.add(f.fileId);
        bytes += f.size;
        for (final n in has) {
          where[n] = (where[n] ?? 0) + 1;
        }
        if (songs.length < DriveLook.named && row != null) {
          songs.add(DriveLook.song(row));
        }
      }
      // Rows come by while nothing waits on the disk or the phone.
      await Future<void>.delayed(Duration.zero);
    }
    look.end({
      'files': ids.length,
      'bytes': bytes,
      'where': where,
      if (unsure > 0) 'unsure': unsure,
      'songs': songs,
      'ids': ids,
    });
  }

  /// Deletes what the last lookup found (or only [only] when specified), each
  /// file checked once more.
  Future<Map<String, Object?>> clean(MusicDrive d, {Set<int>? only}) =>
      _act(() async {
        final all = rules.list();
        _mayClean(d, all);
        if (!d.here) throw StateError("${d.name} isn't connected");
        final res = _looks[d.key]?['clean']?.result;
        final rawIds = res?['ids'];
        if (rawIds is! List || rawIds.isEmpty) throw StateError('Look first');
        final allIds = rawIds.cast<int>().toSet();
        final pick = only == null ? allIds : allIds.intersection(only);
        if (pick.isEmpty) throw ArgumentError('Pick at least one song');
        final r = await _locations.freeUp(
          1 << 62,
          device: _me,
          keep: _stays(d, all),
          learn: learn,
          at: d.ids.toSet(),
          drives: _others(d, all),
          made: copies.smallerMade,
          only: pick,
        );
        final remain = allIds.difference(pick);
        if (remain.isEmpty) {
          _looks[d.key]!.remove('clean');
        } else if (res != null) {
          final prevSongs = (res['songs'] as List?)?.cast<Map>() ?? const [];
          final leftSongs = [
            for (final s in prevSongs)
              if (remain.contains(s['id'])) s,
          ];
          final leftBytes = ((res['bytes'] as int? ?? 0) - r.bytes).clamp(
            0,
            1 << 62,
          );
          _looks[d.key]!['clean']!.result = {
            ...res,
            'files': remain.length,
            'bytes': leftBytes,
            'ids': remain.toList(),
            'songs': leftSongs,
          };
        }
        return {
          'files': r.files,
          'bytes': r.bytes,
          'kept': r.kept,
          'failed': r.failed,
        };
      });

  /// Deletes specific files [ids] from drive [d] (from Check/Exceptions/Lossy
  /// selection). Updates any cached check result on [d].
  Future<Map<String, Object?>> deleteFiles(
    MusicDrive d,
    Set<int> ids,
  ) => _act(() async {
    if (!d.here) throw StateError("${d.name ?? 'That drive'} isn't connected");
    if (ids.isEmpty) throw ArgumentError('Pick at least one song');
    final onDrive = {for (final f in driveFiles(_cat, d.ids.toSet())) f.id: f};
    final go = [
      for (final id in ids)
        if (onDrive[id] case final f?) f,
    ];
    if (go.isEmpty) throw StateError('None of those files are on this drive');
    final bytes = go.fold<int>(0, (n, f) => n + (f.size ?? 0));
    final done = _locations.dropReplaced(go.map((f) => f.id), (_) => true);
    _dropFromCachedCheck(d, {for (final f in go) f.id});
    return {'done': done, 'bytes': bytes};
  });

  /// Copies (or moves when [move] is true) selected files [ids] from [d] onto
  /// [targetKey] (defaulting to the drive [d] mirrors). When [move] is true,
  /// each file is removed from [d] only after it has been verified on the
  /// target drive, and [copies.soon] triggers the mirror rule afterwards.
  Future<Map<String, Object?>> sendToSource(
    MusicDrive d,
    Set<int> ids, {
    String? targetKey,
    bool move = false,
  }) => _act(() async {
    if (!d.here) throw StateError("${d.name ?? 'That drive'} isn't connected");
    if (ids.isEmpty) throw ArgumentError('Pick at least one song');
    final all = rules.list();
    MusicDrive? target;
    if (targetKey != null && targetKey.isNotEmpty) {
      target = all.where((o) => o.key == targetKey).firstOrNull;
    } else {
      final of = rules.ruleOf(d, all).of;
      if (of != null) {
        target = all
            .where((o) => o.uids.map(KeepRule.place).contains(of))
            .firstOrNull;
      }
    }
    if (target == null || target.key == d.key) {
      throw ArgumentError('Pick a drive to copy to');
    }
    if (!target.here) {
      throw StateError("${target.name ?? 'That drive'} isn't connected");
    }
    final onDrive = {for (final f in driveFiles(_cat, d.ids.toSet())) f.id: f};
    var copied = 0, moved = 0, skipped = 0;
    final errors = <String>[];
    final movedIds = <int>{};
    for (final id in ids) {
      final f = onDrive[id];
      if (f == null) continue;
      if (rules.fixedOf(target) == KeepFixed.lossless && !f.lossless) {
        skipped++;
        continue;
      }
      try {
        final ok = await copies.copyFileToDrive(
          f.id,
          to: target,
          all: all,
          once: !move,
        );
        if (!ok) {
          errors.add('${f.title}: could not copy');
          continue;
        }
        copied++;
        if (move) {
          final removed = _locations.dropReplaced([f.id], (_) => true);
          if (removed > 0) {
            moved++;
            movedIds.add(f.id);
          }
        }
      } catch (e) {
        errors.add('${f.title}: $e');
      }
    }
    if (movedIds.isNotEmpty) {
      _dropFromCachedCheck(d, movedIds);
      copies.soon();
    }
    return {
      'copied': copied,
      'moved': moved,
      'skipped': skipped,
      'target': target.name ?? 'the other drive',
      if (errors.isNotEmpty) 'errors': errors.take(5).toList(),
    };
  });

  void _dropFromCachedCheck(MusicDrive d, Set<int> removed) {
    final look = _looks[d.key]?['check']?.toJson() ?? _kept(d);
    if (look == null || look['result'] is! Map) return;
    final res = {...(look['result']! as Map).cast<String, Object?>()};
    var changed = false;
    for (final kind in const ['damaged', 'missing', 'doubles', 'lossy']) {
      final entry = res[kind];
      if (entry is! Map) continue;
      final ids = (entry['ids'] as List?)?.cast<int>();
      final songs = (entry['songs'] as List?)?.cast<Map>();
      if (ids == null && songs == null) continue;
      final nextIds = ids?.where((i) => !removed.contains(i)).toList();
      final nextSongs = songs
          ?.where((s) => !removed.contains(s['id']))
          .toList();
      if (nextIds != null && nextIds.length != ids!.length) {
        changed = true;
        if (nextIds.isEmpty) {
          res.remove(kind);
        } else {
          res[kind] = {
            ...entry.cast<String, Object?>(),
            'n': nextIds.length,
            'ids': nextIds,
            if (nextSongs != null) 'songs': nextSongs,
          };
        }
      } else if (nextSongs != null && nextSongs.length != songs!.length) {
        changed = true;
        if (nextSongs.isEmpty) {
          res.remove(kind);
        } else {
          res[kind] = {
            ...entry.cast<String, Object?>(),
            'n': nextSongs.length,
            'songs': nextSongs,
          };
        }
      }
    }
    if (!changed) return;
    _looks[d.key]?.remove('check');
    _keep(d, {...look, 'result': res});
  }

  Future<T> _act<T>(Future<T> Function() act) async {
    if (_acting || _running != null) {
      throw StateError('Wait until the drive was gone over');
    }
    _acting = true;
    try {
      return await act();
    } finally {
      _acting = false;
      onChange();
    }
  }

  // ── What a check found ──

  /// Puts right what the last check of [d] found of [what] (or only [only]
  /// when specified): damaged files get their bytes again, missing songs come
  /// again, and of two files of a song the lesser goes.
  Future<Map<String, Object?>> mend(
    MusicDrive d,
    Object? what, {
    Set<int>? only,
  }) => _act(() async {
    if (!d.here) throw StateError("${d.name} isn't connected");
    final kind = DriveTrouble.values
        .where((t) => t.name == what && t != DriveTrouble.lossy)
        .firstOrNull;
    final look = _looks[d.key]?['check']?.toJson() ?? _kept(d);
    final found = ((look?['result'] as Map?)?[kind?.name] as Map?);
    if (kind == null || look == null || found == null) {
      throw StateError('Check this drive first');
    }
    final allIds = {for (final i in found['ids']! as List) i as int};
    final pickIds = only == null ? allIds : allIds.intersection(only);
    if (pickIds.isEmpty) throw ArgumentError('Pick at least one song');
    final allFound = [
      for (final f in driveFiles(_cat, d.ids.toSet()))
        if (allIds.contains(f.id)) f,
    ];
    final files = [
      for (final f in allFound)
        if (pickIds.contains(f.id)) f,
    ];
    final untouched = [
      for (final f in allFound)
        if (!pickIds.contains(f.id)) f,
    ];
    final said = switch (kind) {
      DriveTrouble.damaged => await _repair(files),
      DriveTrouble.missing => await _getAgain(d, files),
      _ => _dropDoubles(d, files),
    };
    // What was done is no trouble any more; untouched + failed stay.
    final left = {...(look['result']! as Map).cast<String, Object?>()};
    final failedLeft = (said.remove('left') as List<DriveFile>?) ?? const [];
    final remaining = [...untouched, ...failedLeft];
    if (remaining.isNotEmpty) {
      left[kind.name] = {
        ...found.cast<String, Object?>(),
        'n': remaining.length,
        'ids': [for (final f in remaining) f.id],
        if (found['nowhere'] != null)
          'nowhere': remaining
              .where(
                (f) => !comesAgain(f, damaged: kind == DriveTrouble.damaged),
              )
              .length,
        if (kind == DriveTrouble.doubles)
          'bytes': remaining.fold<int>(0, (n, f) => n + (f.size ?? 0)),
        'songs': [
          for (final f in remaining.take(DriveLook.named)) DriveLook.song(f),
        ],
      };
    } else {
      left.remove(kind.name);
    }
    _looks[d.key]?.remove('check');
    _keep(d, {...look, 'result': left});
    return said;
  });

  Future<Map<String, Object?>> _repair(List<DriveFile> files) async {
    final check = fileCheck();
    final how = await check.mendNow({for (final f in files) f.id});
    int of(Mend m) => how.values.where((h) => h == m).length;
    return {
      'done': of(Mend.done),
      'coming': of(Mend.coming),
      'left': [
        for (final f in files)
          if (how[f.id] == Mend.later || how[f.id] == Mend.none) f,
      ],
    };
  }

  Future<Map<String, Object?>> _getAgain(
    MusicDrive d,
    List<DriveFile> files,
  ) async {
    // Moved or renamed: found where it is now.
    for (final id in {for (final f in files) f.loc}) {
      await _locations.scan(id);
    }
    for (final f in files) {
      final path = _pathOf(f);
      if (path != null && !File(path).existsSync() && _isHere(d)) {
        _cat.removeFile(f.id);
      }
    }
    final all = rules.list(), rule = rules.ruleOf(d, all);
    final there = {for (final f in driveFiles(_cat, d.ids.toSet())) f.uid};
    final gone = [
      for (final f in files)
        if (!there.contains(f.uid)) f,
    ];
    final asked = copies.wantedOn(d, all).toSet();
    final come = {
      for (final f in gone)
        if (f.elsewhere != null) f.uid,
    };
    final once = come.difference(asked).toList();
    if (once.isNotEmpty) {
      copies.once(d, title: 'Missing songs', songs: once, format: rule.format);
    }
    copies.soon();
    return {
      'done': files.length - gone.length,
      'coming': come.length,
      'nowhere': gone.length - come.length,
    };
  }

  Map<String, Object?> _dropDoubles(MusicDrive d, List<DriveFile> files) {
    final going = {for (final f in files) f.id};
    final best = <String, DriveFile>{};
    for (final f in driveFiles(_cat, d.ids.toSet())) {
      if (going.contains(f.id)) continue;
      final path = _pathOf(f);
      final st = path == null ? null : File(path).statSync();
      if (st?.type != FileSystemEntityType.file || st!.size != f.size) continue;
      if (f.tier > (best[f.uid]?.tier ?? -1)) best[f.uid] = f;
    }
    // The better one is asked for again: it may have left since.
    final go = [
      for (final f in files)
        if (best[f.uid] case final b? when b.tier >= f.tier) f,
    ];
    final n = _locations.dropReplaced(go.map((f) => f.id), (_) => true);
    return {
      'done': n,
      'bytes': go.fold<int>(0, (n, f) => n + (f.size ?? 0)),
      'left': [
        for (final f in files)
          if (!go.contains(f)) f,
      ],
    };
  }
}
