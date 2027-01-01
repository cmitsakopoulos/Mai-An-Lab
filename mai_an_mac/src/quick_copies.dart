import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';

import 'disk_room.dart';
import 'ffmpeg.dart';
import 'lite_copies.dart';

/// A small copy of every song of this computer, on its own disk (5.3):
/// what plays while the drive with the music is unplugged or asleep. The
/// drive then holds the lossless files, and is asked for them only when
/// they are what is wanted. A song whose file is no larger than that anyway
/// is copied as it is.
///
/// They are made in the household's default format, one at a time, giving
/// way to songs being played, and go once their song's file is gone from the
/// library. When the default changes, each is made again, and the one before
/// goes only then.
class QuickCopies {
  QuickCopies(
    this._cat, {
    required this.dir,
    required this.here,
    required this.on,
    this.turnOff,
    this.otherDisk,
    required this.room,
    required this.away,
    FormatProfile Function()? format,
    this.ffmpeg,
    this.turn,
    this.onChange,
    this.log,
  }) : _wantedFormat = format ?? (() => FormatProfile.opus192);

  final Catalogue _cat;
  final Directory dir;

  /// This computer's id in the catalogue.
  final String Function() here;

  /// Whether they are wanted ([setting]): only where they were kept before
  /// each drive had a rule of its own.
  final bool? Function() on;
  final void Function()? turnOff;

  /// Whether some music here is on another disk than this computer's own.
  final bool Function()? otherDisk;
  final DiskRoom room;

  /// Whether location `id`'s drive is away.
  final bool Function(int id) away;
  final Ffmpeg? ffmpeg;

  /// Waits while a song is being sent or converted for a listener.
  final Future<void> Function()? turn;
  final void Function()? onChange;
  final void Function(String line)? log;

  static const setting = 'quick_copies';

  final FormatProfile Function() _wantedFormat;

  /// What they are made in.
  FormatProfile get format => _wantedFormat();

  late final LiteCopies _small = LiteCopies(dir, capBytes: null);

  /// Why nothing is made now, or null.
  String? waits;

  /// Whether they are of use here: as [otherDisk] last said while the
  /// drive was there.
  bool offered = false;

  /// Songs with one, of how many, and their bytes, at the last round.
  int done = 0, songs = 0, bytes = 0;

  /// About what all of them take.
  int needs = 0;

  bool get makes => ffmpeg?.probe != null && ffmpeg!.makes(format);

  /// The files that couldn't be copied, until a restart.
  final _cant = <String>{};
  bool _running = false, _stopped = false;
  DateTime _last = DateTime(0);

  /// Called every few seconds: a round each minute.
  void tick() {
    if (_running || DateTime.now().difference(_last).inSeconds < 60) return;
    unawaited(run().catchError((Object e) => log?.call('Quick copies: $e')));
  }

  /// The next [tick] makes a round.
  void soon() => _last = DateTime(0);

  void stop() => _stopped = true;

  /// What plays for copy [c] of this computer while its drive is away: its
  /// small copy, in `as` (the format before, until the new one is made), or
  /// the very file, `as` null, when it was small already. Null: neither is
  /// here.
  ({File file, FormatProfile? as})? of(SongCopy c) {
    final key = streamKey(c);
    if (_small.ready(key, format) case final f?) return (file: f, as: format);
    final f = _asIs(key, c.path);
    if (f.existsSync()) return (file: f, as: null);
    for (final as in FormatProfile.smallerFormats) {
      if (_small.ready(key, as) case final f?) return (file: f, as: as);
    }
    return null;
  }

  /// Whether the copy of [c] is here as it is wanted now.
  bool _made(SongCopy c) => switch (of(c)) {
    null => false,
    // As it is: only while nothing smaller is wanted.
    final q => q.as == format || (q.as == null && !copyAbove(c, format)),
  };

  File _asIs(String key, String path) {
    final dot = path.lastIndexOf('.');
    final ext = dot < 0 ? '' : path.substring(dot).toLowerCase();
    return File('${dir.path}/$key.is$ext');
  }

  /// One file of each song here, the lossless one when there is one. Known
  /// by its hash, so one not hashed yet waits.
  List<SongCopy> wanted() {
    final me = here();
    final best = <int, SongCopy>{};
    for (final r in _cat.db.select(
      'SELECT f.*, ? AS dev, l.kind, l.uid AS loc_uid, l.root FROM files f '
      'JOIN locations l ON l.id = f.location_id '
      "WHERE l.kind != 'phone' AND l.root IS NOT NULL ORDER BY f.id",
      [me],
    )) {
      final c = SongCopy.fromRow(r, here: me);
      _locationOf[c.fileId] = r['location_id'] as int;
      final had = best[c.songId];
      if (had == null || copyTier(c) > copyTier(had)) best[c.songId] = c;
    }
    return best.values.toList();
  }

  final _locationOf = <int, int>{};

  /// Makes what is missing, and removes what no song has any more.
  Future<void> run() async {
    if (_running) return;
    _running = true;
    try {
      await _round();
    } finally {
      _running = false;
      _last = DateTime.now();
    }
  }

  Future<void> _round() async {
    offered = (otherDisk?.call() ?? false) || (offered && on() == true);
    if (on() != true) {
      // Only when they were turned off: a drive that is away says nothing.
      if (on() == false && dir.existsSync()) {
        dir.deleteSync(recursive: true);
        log?.call('Quick copies are off: the ones here were removed');
      }
      return _say(null, done: 0, songs: 0, bytes: 0, needs: 0);
    }
    final all = wanted();
    final missing = <SongCopy>[];
    var need = 0, have = 0, size = 0;
    for (final c in all) {
      final f = _made(c) ? of(c)!.file : null;
      final n = f?.lengthSync() ?? _about(c);
      need += n;
      if (f == null) {
        missing.add(c);
      } else {
        have++;
        size += n;
      }
    }
    _say(waits, done: have, songs: all.length, bytes: size, needs: need);
    _prune(all);
    final off = <int>{}, asked = format;
    for (final c in missing) {
      if (_stopped || on() != true) return;
      // Another was chosen meanwhile: the next round makes that.
      if (format != asked) return soon();
      final key = streamKey(c), at = _locationOf[c.fileId]!;
      if (c.sha == null || _cant.contains(key) || off.contains(at)) continue;
      if (away(at)) {
        off.add(at);
        continue;
      }
      final free = await room.lacks(dir.path, _about(c));
      if (free != null) {
        return _say('The disk is nearly full (${DiskRoom.say(free)} free)');
      }
      await turn?.call();
      final path = safePathAt(c.root!, c.path);
      if (path == null) continue;
      try {
        final f = await _make(c, key, path);
        if (f == null) continue;
        have++;
        size += f.lengthSync();
        _say(null, done: have, bytes: size);
      } catch (e) {
        if (away(at)) continue; // Unplugged meanwhile.
        _cant.add(key);
        log?.call('No quick copy of "${c.path.split('/').last}": $e');
      }
    }
    _say(off.isEmpty ? null : "The drive with the music isn't connected");
  }

  Future<File?> _make(SongCopy c, String key, String path) async {
    if (!copyAbove(c, format)) {
      final to = _asIs(key, c.path);
      dir.createSync(recursive: true);
      final part = File('${to.path}.part');
      await File(path).copy(part.path);
      return part.rename(to.path);
    }
    if (!makes) {
      waits = 'Making them needs ffmpeg with ${format.family.label}';
      return null;
    }
    final as = format;
    final copy = await _small.stream(key, path, ffmpeg!.background, format: as);
    await copy.done;
    _small.dropOthers(key, as);
    final before = _asIs(key, c.path);
    if (before.existsSync()) before.deleteSync();
    return copy.file;
  }

  /// About what the copy of [c] takes.
  int _about(SongCopy c) => copyAbove(c, format)
      ? ((c.duration ?? 240) * format.bitrateKbps! * 125).round()
      : c.size ?? 0;

  /// Removes the copies of files the library no longer lists. A drive that
  /// is away keeps its files listed, so theirs stay.
  void _prune(List<SongCopy> all) {
    if (all.isEmpty || !dir.existsSync()) return;
    final keys = {for (final c in all) streamKey(c)};
    for (final f in dir.listSync()) {
      final name = f.uri.pathSegments.last;
      if (f is! File || keys.contains(name.split('.').first)) continue;
      try {
        f.deleteSync();
      } on FileSystemException {
        // Next round.
      }
    }
  }

  void _say(String? why, {int? done, int? songs, int? bytes, int? needs}) {
    final was = (waits, this.done, this.songs, this.bytes);
    waits = why;
    this.done = done ?? this.done;
    this.songs = songs ?? this.songs;
    this.bytes = bytes ?? this.bytes;
    this.needs = needs ?? this.needs;
    if ((waits, this.done, this.songs, this.bytes) != was) onChange?.call();
  }

  /// The copies here are music files of this computer now ([QuickMove]): what
  /// is left goes, and no more are made.
  void leave() {
    turnOff?.call();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    offered = false;
    _say(null, done: 0, songs: 0, bytes: 0, needs: 0);
  }

  Map<String, Object?> toPage() => {
    'on': on() == true,
    'offered': offered || on() == true,
    'can': makes,
    'as': format.transferLabel,
    'done': done,
    'songs': songs,
    'bytes': bytes,
    'needs': needs,
    'waits': ?waits,
  };
}
