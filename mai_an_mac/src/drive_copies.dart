import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/file_names.dart';
import 'package:path/path.dart' as p;

import 'disk_room.dart';
import 'drive_rules.dart';
import 'ffmpeg.dart';
import 'home.dart';
import 'locations.dart';

/// A one-time copy under way: a list of songs for one drive.
typedef CopyJob = ({
  int id,
  String to,
  String title,
  FormatProfile format,
  List<String> songs,
});

/// What is still to come on a drive, as the page says it.
class DriveWork {
  /// Songs its rule asks for and it lacks, and songs to make again in the
  /// quality asked for.
  int left = 0;

  /// Songs that could not be copied (until a restart).
  int failed = 0;

  /// Songs an Immutable drive doesn't take: there is no lossless file of them.
  int passed = 0;

  /// Why nothing moves now, or null.
  String? waits;

  Map<String, Object?> toJson() => {
    'left': left,
    if (failed > 0) 'failed': failed,
    if (passed > 0) 'passed': passed,
    'waits': ?waits,
  };
}

/// Brings each drive of this computer what its rule asks for (5.3): a song
/// another connected drive holds is copied, or converted, from there; one
/// only another device holds is fetched ([fetch]). One song at a time, giving
/// way to songs being played.
///
/// The copies are normal music files, in the same folders as their source.
/// Which ones Mai An put there is kept in `drive_copies`: only those are ever
/// made again in another quality, or removed, and removed only once their
/// song was deleted from the library.
class DriveCopies {
  DriveCopies(
    this._home,
    this._locations, {
    required this.rules,
    required this.room,
    this.ffmpeg,
    this.turn,
    this.fetch,
    this.unfetch,
    this.onChange,
    this.onJobDone,
    this.log,
  });

  final MaiAnHome _home;
  final MacLocations _locations;
  final DriveRules rules;
  final DiskRoom room;
  final Ffmpeg? ffmpeg;
  final Future<void> Function()? turn;

  /// Gets songs from the other devices, each onto the drive [fetchTo] says.
  final void Function(List<String> uids)? fetch;

  /// Lets go of songs asked of [fetch].
  final void Function(Set<String> uids)? unfetch;
  final void Function()? onChange;

  /// A one-time copy has ended: how many songs came, and how many couldn't.
  final void Function(CopyJob job, int done, int failed)? onJobDone;
  final void Function(String line)? log;

  Catalogue get _cat => _home.catalogue;
  String get _me => _home.sync.deviceUid;

  /// Where a song asked of another device goes, and in which quality.
  final fetchTo =
      <
        String,
        ({String drive, String root, FormatProfile format, bool once})
      >{};

  /// By the drive's key.
  Map<String, DriveWork> work = {};

  /// Songs that couldn't be copied to a drive: `drive uid`.
  final _cant = <String>{};
  bool _running = false, _stopped = false, _again = false;
  DateTime _last = DateTime(0);

  /// How often a round looks for what is missing.
  static const every = Duration(seconds: 60);

  void tick() {
    if (_running || DateTime.now().difference(_last) < every) return;
    unawaited(run().catchError((Object e) => log?.call('Copies: $e')));
  }

  /// Something was asked for: a round now, or once more after this one.
  void soon() {
    _again = true;
    _last = DateTime(0);
  }

  void stop() => _stopped = true;

  // ── The files Mai An made ──

  ({FormatProfile format, bool once, int at})? madeAt(String loc, String path) {
    final r = _home.store.db.select(
      'SELECT fmt, once, at FROM drive_copies WHERE loc = ? AND path = ?',
      [loc, path],
    );
    if (r.isEmpty) return null;
    return (
      format: FormatProfile.tryParse(r.first['fmt']) ?? FormatProfile.original,
      once: r.first['once'] == 1,
      at: r.first['at'] as int,
    );
  }

  /// The file at [path] in the folder [loc] was put there by Mai An.
  void note(
    String loc,
    String path,
    FormatProfile format, {
    bool once = false,
  }) => _home.store.db.execute(
    'INSERT OR REPLACE INTO drive_copies (loc, path, fmt, once, at) '
    'VALUES (?, ?, ?, ?, ?)',
    [loc, path, format.wire, once ? 1 : 0, _now()],
  );

  void _forget(String loc, String path) => _home.store.db.execute(
    'DELETE FROM drive_copies WHERE loc = ? AND path = ?',
    [loc, path],
  );

  static int _now() => DateTime.now().millisecondsSinceEpoch;

  /// Whether the catalogue's file [fileId] is one Mai An made smaller.
  bool smallerMade(int fileId) {
    final r = _cat.db.select(
      'SELECT l.uid, f.path FROM files f '
      'JOIN locations l ON l.id = f.location_id WHERE f.id = ?',
      [fileId],
    );
    return r.isNotEmpty &&
        (madeAt(
              r.first['uid'] as String,
              r.first['path'] as String,
            )?.format.transcodes ??
            false);
  }

  /// Whether [d] takes a copy of [c]: an Immutable drive may take only
  /// lossless files.
  bool takes(MusicDrive d, SongCopy c) =>
      c.lossless || rules.fixedOf(d) != KeepFixed.lossless;

  /// What plays in place of copy [c] while its drive is away or asleep: a
  /// file of the same song on another drive, the very same one (`as` null)
  /// or a smaller one made from it.
  ({File file, FormatProfile? as})? near(SongCopy c) {
    ({File file, FormatProfile? as})? made;
    for (final o in copiesOf(_cat, c.songId, here: _me)) {
      if (!o.here || o.root == null || o.locationUid == c.locationUid) continue;
      final same = c.sha != null && o.sha == c.sha;
      final as = same || o.lossless
          ? null
          : madeAt(o.locationUid, o.path)?.format;
      if (!same && (as == null || !as.isLossy)) continue;
      final path = safePathAt(o.root!, o.path);
      if (path == null || !File(path).existsSync()) continue;
      if (same) return (file: File(path), as: null);
      made ??= (file: File(path), as: as);
    }
    return made;
  }

  // ── One-time copies ──

  List<CopyJob> jobs() => [
    for (final r in _home.store.db.select(
      'SELECT * FROM copy_jobs ORDER BY id',
    ))
      (
        id: r['id'] as int,
        to: r['to_drive'] as String,
        title: r['title'] as String,
        format: parseDeviceKeepFormat(r['fmt']),
        songs: (jsonDecode(r['songs'] as String) as List).cast(),
      ),
  ];

  /// Copies [songs] to [to] once, in [format].
  void once(
    MusicDrive to, {
    required String title,
    required List<String> songs,
    required FormatProfile format,
  }) {
    _home.store.db.execute(
      'INSERT INTO copy_jobs (to_drive, title, fmt, songs, at) '
      'VALUES (?, ?, ?, ?, ?)',
      [to.key, title, format.wire, jsonEncode(songs), _now()],
    );
    _cant.removeWhere((k) => k.startsWith('${to.key} '));
    soon();
    onChange?.call();
  }

  void cancel(int id) {
    _home.store.db.execute('DELETE FROM copy_jobs WHERE id = ?', [id]);
    final gone = {
      for (final e in fetchTo.entries)
        if (e.value.once) e.key,
    };
    if (gone.isNotEmpty) unfetch?.call(gone);
    gone.forEach(fetchTo.remove);
    soon();
    onChange?.call();
  }

  /// How many songs of [job] are still to come.
  int leftOf(CopyJob job, MusicDrive d) {
    final there = _uidsOn(d);
    return job.songs
        .where((u) => !there.contains(u) && _cat.songIdByUid(u) != null)
        .length;
  }

  // ── A round ──

  Future<void> run() async {
    if (_running || !_home.catalogueOpen) return;
    _running = true;
    try {
      do {
        _again = false;
        await _round();
      } while (_again && !_stopped);
    } finally {
      _running = false;
      _last = DateTime.now();
    }
  }

  /// The songs [d] holds, by uid.
  Set<String> _uidsOn(MusicDrive d) => d.ids.isEmpty
      ? {}
      : {
          for (final r in _cat.db.select(
            'SELECT DISTINCT s.uid FROM files f JOIN songs s ON s.id = f.song_id '
            'WHERE f.location_id IN (${d.ids.join(',')})',
          ))
            r['uid'] as String,
        };

  /// The drives whose rule asks for any of the songs [uids], by name:
  /// removed here, those would only come back.
  List<String> askedOn(Set<String> uids) {
    final all = rules.list();
    return [
      for (final d in all)
        if ((d.key == rules.receiving(all).key &&
                rules.ruleOf(d, all).from == KeepFrom.all) ||
            wantedOn(d, all).any(uids.contains))
          d.name ?? "this computer's own disk",
    ];
  }

  /// What the rule of [d] asks for, by uid. Marks are not among them: a song
  /// marked is wanted on this computer, on whichever drive.
  List<String> wantedOn(MusicDrive d, List<MusicDrive> all) {
    final rule = rules.ruleOf(d, all);
    if (rule.idle) return const [];
    // A choice made for the whole computer copies nothing between drives.
    if (rule.from == KeepFrom.all &&
        d.key == rules.receiving(all).key &&
        !rules.layout().perDrive) {
      return const [];
    }
    final asked = songsOfRule(
      _cat,
      rule,
      folders: (of) => rules.foldersOf(of, all),
    );
    return [
      for (final r in _cat.db.select(
        'SELECT uid FROM songs ORDER BY created, id',
      ))
        if (asked == null || asked.contains(r['uid'])) r['uid'] as String,
    ];
  }

  /// The songs passed over in this round, as [_cant] has them.
  final _passed = <String>{};

  Future<void> _round() async {
    _prune();
    _passed.clear();
    final all = rules.list();
    final next = <String, DriveWork>{};
    final fetches = <String>{};
    fetchTo.removeWhere((u, _) => _cat.songIdByUid(u) == null);
    for (final d in all) {
      final jobs = [
        for (final j in this.jobs())
          if (j.to == d.key) j,
      ];
      final wanted = wantedOn(d, all);
      if (wanted.isEmpty && jobs.isEmpty) continue;
      final w = next[d.key] = DriveWork();
      work = {...work, d.key: w};
      if (!d.here) {
        w.waits = '${d.name} isn\'t connected';
        w.left = wanted.toSet().difference(_uidsOn(d)).length;
        continue;
      }
      await _fill(
        d,
        all,
        w,
        wanted,
        rules.ruleOf(d, all).format,
        once: false,
        fetches: fetches,
      );
      for (final j in jobs) {
        await _fill(d, all, w, j.songs, j.format, once: true, fetches: fetches);
        if (_stopped) return;
        if (_again) break;
        final there = _uidsOn(d);
        final open = j.songs.where(
          (u) => !there.contains(u) && _cat.songIdByUid(u) != null,
        );
        bool over(String u) {
          final at = '${d.key} $u';
          return _cant.contains(at) || _passed.contains(at);
        }

        if (!open.every(over)) continue;
        _home.store.db.execute('DELETE FROM copy_jobs WHERE id = ?', [j.id]);
        onJobDone?.call(j, j.songs.where(there.contains).length, open.length);
      }
      if (_stopped) return;
      if (_again) break;
    }
    if (!_again) {
      work = next;
      // What came meanwhile, or isn't wanted any more.
      fetchTo.removeWhere((u, _) => !fetches.contains(u));
    }
    if (fetches.isNotEmpty) fetch?.call(fetches.toList());
    onChange?.call();
  }

  Future<void> _fill(
    MusicDrive d,
    List<MusicDrive> all,
    DriveWork w,
    List<String> wanted,
    FormatProfile format, {
    required bool once,
    required Set<String> fetches,
  }) async {
    final fixed = rules.fixedOf(d);
    // Asked for before the drive was made Immutable.
    if (fixed != null) {
      format = fixed == KeepFixed.lossless
          ? FormatProfile.original
          : rules.ruleOf(d, all).format;
    }
    final there = _uidsOn(d);
    final missing = [
      for (final u in wanted)
        if (!there.contains(u)) u,
    ];
    final again = once
        ? const <_Again>[]
        : _toRemake(d, wanted.toSet(), format);
    w.left += missing.length + again.length;
    if (missing.isEmpty && again.isEmpty) return;
    onChange?.call();
    final old = {for (final a in again) a.uid: a};
    var said = DateTime.now();
    var made = false;
    try {
      for (final uid in [...missing, ...old.keys]) {
        if (_stopped || _again) return;
        if (_cant.contains('${d.key} $uid')) {
          w.failed++;
          w.left--;
          continue;
        }
        final id = _cat.songIdByUid(uid);
        if (id == null) {
          w.left--;
          continue;
        }
        final from = _source(id, d, all);
        if (from.waits case final name?) {
          w.waits ??= '$name isn\'t connected';
          continue;
        }
        final c = from.copy;
        if (c == null) {
          // Another device has it, or nobody. What the drive new songs are
          // saved on doesn't take goes to the own disk as it comes.
          if (fixed == KeepFixed.lossless &&
              d.key != rules.receiving(all).key &&
              !copiesOf(_cat, id, here: _me).any((c) => c.lossless)) {
            w
              ..passed += 1
              ..left -= 1;
            _passed.add('${d.key} $uid');
            continue;
          }
          if (old[uid] == null && !from.here) {
            final t = fetchTo[uid];
            // Two drives want it: it comes in the better quality, and the
            // other drive copies it from there.
            if (t == null || formatTier(format) > formatTier(t.format)) {
              fetchTo[uid] = (
                drive: d.key,
                root: _rootOf(d, all),
                format: format,
                once: once,
              );
            }
            fetches.add(uid);
          }
          continue;
        }
        // The lossless file it would be made from is not there any more.
        if ((old[uid]?.lossless ?? false) && !c.lossless) {
          w.left--;
          continue;
        }
        if (!takes(d, c)) {
          w
            ..passed += 1
            ..left -= 1;
          _passed.add('${d.key} $uid');
          continue;
        }
        final need = keptBytes(_facts(c), format);
        if (await room.lacks(d.own ? _home.root.path : d.at, need)
            case final free?) {
          w.waits =
              '${d.name ?? 'The disk'} is nearly full (${DiskRoom.say(free)} free)';
          return;
        }
        if (format.transcodes &&
            copyAbove(c, format) &&
            !(ffmpeg?.probe != null && ffmpeg!.makes(format))) {
          w.waits = 'Converting needs ffmpeg with ${format.family.label}';
          return;
        }
        await turn?.call();
        if (_stopped || _again) return;
        try {
          if (!await _make(c, uid, d, all, format, once: once, old: old[uid])) {
            // Its drive went while it was copied.
            w.waits ??= 'A drive was disconnected';
            return;
          }
          w.left--;
          made = true;
        } catch (e) {
          _cant.add('${d.key} $uid');
          w
            ..failed += 1
            ..left -= 1;
          log?.call('Couldn\'t copy "${p.basename(c.path)}": $e');
        }
        if (DateTime.now().difference(said) > const Duration(seconds: 2)) {
          said = DateTime.now();
          _locations.landed();
        }
      }
    } finally {
      if (made) _locations.landed();
    }
  }

  static Map<String, Object?> _facts(SongCopy c) => {
    'codec': c.codec,
    'bitrate': c.bitrate,
    'sample_rate': c.sampleRate,
    'bit_depth': c.bitDepth,
    'size': c.size,
    'duration': c.duration,
  };

  /// The best file of song [id] on another connected drive of this computer.
  /// [waits]: the drive that is away with a better one, so a copy isn't made
  /// from a smaller file meanwhile. [here]: this computer has the song.
  ({SongCopy? copy, String? waits, bool here}) _source(
    int id,
    MusicDrive to,
    List<MusicDrive> all,
  ) {
    SongCopy? best, away;
    String? where;
    var here = false;
    for (final c in copiesOf(_cat, id, here: _me)) {
      if (!c.here || c.root == null || to.uids.contains(c.locationUid)) {
        continue;
      }
      here = true;
      final d = all.where((d) => d.uids.contains(c.locationUid)).firstOrNull;
      if (d == null) continue;
      if (!d.here) {
        if (away == null || copyTier(c) > copyTier(away)) {
          away = c;
          where = d.name;
        }
        continue;
      }
      final path = safePathAt(c.root!, c.path);
      if (path == null || !File(path).existsSync()) continue;
      if (best == null || copyTier(c) > copyTier(best)) best = c;
    }
    final better =
        away != null &&
        (best == null || clearlyAbove(copyTier(away), copyTier(best)));
    return better
        ? (copy: null, waits: where ?? 'A drive', here: true)
        : (copy: best, waits: null, here: here);
  }

  /// Files the rule put on [d] in another quality than it asks for now, or
  /// whose song has become longer or shorter since (a better version took
  /// the source's place). A lossless one is made smaller only while another
  /// drive has the song lossless, and from that file.
  List<_Again> _toRemake(
    MusicDrive d,
    Set<String> wanted,
    FormatProfile format,
  ) {
    if (d.ids.isEmpty) return const [];
    final made = _home.store.db.select(
      'SELECT loc, path, fmt FROM drive_copies WHERE once = 0 AND '
      'loc IN (${List.filled(d.uids.length, '?').join(',')})',
      d.uids,
    );
    if (made.isEmpty) return const [];
    final here = <(String, String), Map<String, Object?>>{};
    final best = <int, Map<String, Object?>>{};
    for (final f in _cat.db.select(
      'SELECT f.id, f.song_id, f.path, f.codec, f.bitrate, f.sample_rate, '
      'f.bit_depth, f.duration, f.sha256, l.id AS l, l.uid AS loc, s.uid '
      'FROM files f JOIN locations l ON l.id = f.location_id '
      'JOIN songs s ON s.id = f.song_id '
      "WHERE l.kind != 'phone' AND l.root IS NOT NULL",
    )) {
      if (d.ids.contains(f['l'])) {
        here[(f['loc'] as String, f['path'] as String)] = f;
        continue;
      }
      final song = f['song_id'] as int, had = best[song];
      if (had == null || fileTier(f) > fileTier(had)) best[song] = f;
    }
    final out = <_Again>[];
    for (final m in made) {
      final loc = m['loc'] as String, path = m['path'] as String;
      final f = here[(loc, path)];
      if (f == null || !wanted.contains(f['uid'])) continue;
      final from = best[f['song_id']];
      // The files of an Immutable drive keep their quality.
      final same = m['fmt'] == format.wire || rules.fixedOf(d) != null;
      // Nothing to make it from.
      if (from == null) continue;
      final lossless = isLosslessFile(f);
      if (!same &&
          lossless &&
          format.isLossy &&
          !(isLosslessFile(from) && fileTier(from) >= fileTier(f))) {
        continue;
      }
      final was = f['duration'] as num?, now = from['duration'] as num?;
      final other = was != null && now != null && (was - now).abs() > 2;
      if (same && !other) continue;
      if (!other) {
        if (from['sha256'] != null &&
            from['sha256'] == f['sha256'] &&
            !aboveFormat(from, format)) {
          // It would come out as it is.
          note(loc, path, format);
          continue;
        }
        // Never one smaller copy from another.
        if (!isLosslessFile(from) &&
            !clearlyAbove(fileTier(from), fileTier(f))) {
          continue;
        }
      }
      out.add((
        uid: f['uid'] as String,
        location: f['l'] as int,
        loc: loc,
        path: path,
        lossless: lossless,
      ));
    }
    return out;
  }

  /// The folder on [d] that copies go in.
  String _rootOf(MusicDrive d, List<MusicDrive> all) {
    if (d.key == rules.receiving(all).key) return rules.receiveDir();
    return d.folders.firstOrNull ?? _home.defaultReceiveDir;
  }

  /// The place of [c]'s file under [root], in the same folders as its source.
  /// A name one disk allows may not be one on another.
  static String _placeFor(SongCopy c, String root, String ext) {
    String clean(String s) {
      final n = cleanFilename(s, maxBytes: 200);
      return isPlainName(n) ? n : '_';
    }

    final parts = c.path.split(RegExp(r'[/\\]'));
    return p.joinAll([
      root,
      for (final d in parts.take(parts.length - 1)) clean(d),
      '${clean(p.basenameWithoutExtension(parts.last))}$ext',
    ]);
  }

  /// Copies a specific local file [fileId] onto [to] in [format] (default:
  /// [to]'s own rule format), verifying the write and registering it in the
  /// catalogue. Returns true when copied (or already present on [to]).
  Future<bool> copyFileToDrive(
    int fileId, {
    required MusicDrive to,
    required List<MusicDrive> all,
    FormatProfile? format,
    bool once = true,
  }) async {
    if (!to.here)
      throw StateError("${to.name ?? 'That drive'} isn't connected");
    final rows = _cat.db.select(
      'SELECT f.*, ? AS dev, l.kind, l.uid AS loc_uid, l.root, s.uid AS suid '
      'FROM files f JOIN locations l ON l.id = f.location_id '
      'JOIN songs s ON s.id = f.song_id WHERE f.id = ?',
      [_me, fileId],
    );
    if (rows.isEmpty) return false;
    final r = rows.first;
    final c = SongCopy.fromRow(r, here: _me);
    if (c.root == null) return false;
    final uid = r['suid'] as String;
    if (!takes(to, c)) {
      throw StateError("${to.name ?? 'That drive'} takes lossless files only");
    }
    final targetFmt = format ?? rules.ruleOf(to, all).format;
    final need = keptBytes(_facts(c), targetFmt);
    if (await room.lacks(to.own ? _home.root.path : to.at, need)
        case final free?) {
      throw StateError(
        '${to.name ?? 'The disk'} is nearly full (${DiskRoom.say(free)} free)',
      );
    }
    final ok = await _make(c, uid, to, all, targetFmt, once: once);
    if (ok) _locations.landed();
    return ok;
  }

  /// Takes [ready], the small copy of [c] made earlier, onto [to] as a music
  /// file, without encoding it again: in [as] with the tags and the cover of
  /// [c]'s file, or the very file when [as] is null.
  Future<bool> adopt(
    SongCopy c,
    File ready, {
    required FormatProfile? as,
    required MusicDrive to,
    required List<MusicDrive> all,
  }) {
    final uid = _cat.song(c.songId)?['uid'] as String;
    return _make(
      c,
      uid,
      to,
      all,
      as ?? rules.ruleOf(to, all).format,
      once: false,
      ready: (file: ready, converted: as != null),
    );
  }

  /// The song being put in place: one at a time, whoever asks.
  Future<void> _turn = Future.value();

  /// Puts copy [c] of song [uid] on [d]. False when a drive went meanwhile.
  Future<bool> _make(
    SongCopy c,
    String uid,
    MusicDrive d,
    List<MusicDrive> all,
    FormatProfile format, {
    required bool once,
    _Again? old,
    ({File file, bool converted})? ready,
  }) {
    final made = _turn.then(
      (_) => _put(c, uid, d, all, format, once: once, old: old, ready: ready),
    );
    _turn = made.then((_) {}, onError: (_) {});
    return made;
  }

  Future<bool> _put(
    SongCopy c,
    String uid,
    MusicDrive d,
    List<MusicDrive> all,
    FormatProfile format, {
    required bool once,
    _Again? old,
    ({File file, bool converted})? ready,
  }) async {
    final src = File(safePathAt(c.root!, c.path)!);
    final root = old == null
        ? _rootOf(d, all)
        : d.folders[d.ids.indexOf(old.location)];
    // The drive's own folder is never made again: without it, it is away.
    if (d.own) Directory(root).createSync(recursive: true);
    if (!Directory(root).existsSync()) return false;
    _locations.ensureFolder(root);
    final converts =
        ready?.converted ?? (format.transcodes && copyAbove(c, format));
    if (rules.fixedOf(d) == KeepFixed.lossless && (converts || !c.lossless)) {
      throw StateError('That drive is Immutable');
    }
    final ext = converts
        ? '.${format.extension}'
        : p.extension(c.path).toLowerCase();
    // Hidden, so a scan doesn't take a file half written for a song.
    final work = Directory(p.join(root, '.maian-copy'));
    final tmp = File(p.join(work.path, 'song$ext'));
    try {
      if (work.existsSync()) work.deleteSync(recursive: true);
      work.createSync();
      if (ready != null) {
        converts
            ? await ffmpeg!.background.tagged(
                ready.file.path,
                src.path,
                tmp.path,
                format,
              )
            : await ready.file.copy(tmp.path);
      } else if (converts) {
        await ffmpeg!.background.convert(
          src.path,
          format,
          tmp.path,
          verify: false,
        );
      } else {
        await src.copy(tmp.path);
      }
      final probe = converts ? await ffmpeg!.probeAudio(tmp.path) : null;
      if (converts
          ? probe?.durationSeconds == null ||
                c.duration != null &&
                    (probe!.durationSeconds! - c.duration!).abs() > 2
          : tmp.lengthSync() != src.lengthSync()) {
        throw const FileSystemException('It came out incomplete');
      }
      final dest = _freeName(_placeFor(c, root, ext), old, root);
      final at = _locations.placeOf(dest);
      if (at == null) throw FileSystemException('Not in the library', dest);
      File(dest).parent.createSync(recursive: true);
      tmp.renameSync(dest);
      final st = File(dest).statSync();
      final facts = FileFacts(
        codec: converts ? format.codec : c.codec,
        bitrate: converts
            ? (probe!.bitRate == null
                  ? format.bitrateKbps
                  : probe.bitRate! ~/ 1000)
            : c.bitrate,
        sampleRate: converts ? probe!.sampleRate : c.sampleRate,
        bitDepth: converts ? probe!.bitDepth : c.bitDepth,
        channels: converts ? probe!.channels : null,
        size: st.size,
        mtime: st.modified.millisecondsSinceEpoch / 1000,
        duration: converts ? probe!.durationSeconds : c.duration,
      );
      final loc = d.uids.isEmpty || !d.ids.contains(at.id)
          ? _uidOf(at.id)
          : d.uids[d.ids.indexOf(at.id)];
      if (old != null) {
        _cat.replaceAudioCopy(
          locationId: old.location,
          oldPath: old.path,
          newPath: at.rel,
          songUid: uid,
          facts: facts,
        );
        if (at.rel != old.path) {
          _forget(old.loc, old.path);
          final f = File(p.join(root, old.path));
          if (f.existsSync()) deleteRetrying(f);
        }
      } else {
        _cat.addFile(at.id, at.rel, songUid: uid, facts: facts);
      }
      if (!converts && c.sha != null) {
        if (_cat.fileAt(at.id, at.rel) case final f?) {
          _cat.setFileHash(f.fileId, c.sha!);
        }
      }
      note(loc, at.rel, format, once: once);
      return true;
    } catch (_) {
      if (!src.existsSync() || !Directory(root).existsSync()) return false;
      rethrow;
    } finally {
      try {
        if (work.existsSync()) work.deleteSync(recursive: true);
      } on FileSystemException {
        // The next song clears it.
      }
    }
  }

  String _uidOf(int location) =>
      _cat.db.select('SELECT uid FROM locations WHERE id = ?', [
            location,
          ]).single['uid']
          as String;

  /// [path], or one beside it when another file has that name. The file it
  /// takes the place of ([old]) doesn't count.
  String _freeName(String path, _Again? old, String root) {
    final ext = p.extension(path), stem = p.withoutExtension(path);
    final mine = old == null ? null : p.normalize(p.join(root, old.path));
    var out = path;
    for (var n = 2; File(out).existsSync() && p.normalize(out) != mine; n++) {
      out = '$stem ($n)$ext';
    }
    return out;
  }

  // ── Songs deleted from the library ──

  /// Removes the files Mai An made whose song was deleted from the library,
  /// and forgets those that left the drive some other way.
  void _prune() {
    final made = _home.store.db.select(
      'SELECT loc, path, at FROM drive_copies',
    );
    if (made.isEmpty) return;
    final listed = {
      for (final r in _cat.db.select(
        'SELECT l.uid, f.path FROM files f '
        'JOIN locations l ON l.id = f.location_id '
        "WHERE l.kind != 'phone' AND l.root IS NOT NULL",
      ))
        (r['uid'], r['path']),
    };
    List<MusicDrive>? drives;
    for (final m in made) {
      final loc = m['loc'] as String, path = m['path'] as String;
      if (listed.contains((loc, path))) continue;
      final r = _cat.db.select(
        'SELECT l.id, l.root, g.size AS size, g.mtime AS mtime, '
        'g.song_uid AS gone FROM locations l '
        'LEFT JOIN ignored_files g ON g.location_id = l.id AND g.path = ? '
        'WHERE l.uid = ? AND l.root IS NOT NULL',
        [path, loc],
      );
      if (r.isEmpty) {
        _forget(loc, path);
        continue;
      }
      final l = r.first;
      final d = (drives ??= rules.list())
          .where((d) => d.uids.contains(loc))
          .firstOrNull;
      if (d == null || !d.here) continue;
      final at = safePathAt(l['root'] as String, path);
      final f = at == null ? null : File(at);
      if (l['gone'] != null && f != null && f.existsSync()) {
        final st = f.statSync();
        final same = Catalogue.sameIgnored(
          (size: l['size'] as int?, mtime: (l['mtime'] as num?)?.toDouble()),
          size: st.size,
          mtime: st.modified.millisecondsSinceEpoch / 1000,
        );
        // Changed since: no longer the copy that was made.
        if (same) {
          try {
            deleteRetrying(f);
            _cat.unignore(l['id'] as int, [path]);
            log?.call('Removed ${p.basename(path)}: deleted from the library');
          } on FileSystemException {
            continue;
          }
        }
      } else if (_now() - (m['at'] as int) < 600000) {
        // Just fetched: the scan that reads it is still to come.
        continue;
      }
      _forget(loc, path);
    }
  }
}

typedef _Again = ({
  String uid,
  int location,
  String loc,
  String path,
  bool lossless,
});
